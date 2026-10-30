import AppKit
import ImageIO
import Observation
import os
import DewCore
import SwiftUI
import UniformTypeIdentifiers

/// The sign-in card's moment in the intro, for its views (`SignInIntroScope`).
@MainActor
@Observable
final class SignInIntroModel {
  var reveal = SignInCardReveal(frame: .hidden)
}

/// The card's views under the intro's clock: they read it from the environment (`signInReveal`), so only they redraw on
/// each frame.
struct SignInIntroScope<Content: View>: View {
  let model: SignInIntroModel?
  @ViewBuilder let content: Content

  var body: some View {
    content.environment(\.signInReveal, model?.reveal ?? .shown)
  }
}

/// The card at rest (the intro over, or none), for E2E.
struct SignInWelcomeReady: View {
  @Environment(\.signInReveal) private var reveal

  var body: some View {
    if reveal.isComplete { Color.clear.e2eFrame("signin.welcomeReady").allowsHitTesting(false) }
  }
}

/// The first-launch intro on the main window's sign-in card (`FirstLaunchIntro`, `IntroTiming`): the glass ripple plays
/// over the desktop in an overlay window just under the card (`GlassRippleOverlay`), at 6 s the name and "welcome home"
/// write themselves on the ripple's sheet, the card's glass takes over as they glide into place, then the sign-in
/// builds. One clock drives both: the card's display link, which also draws the ripple.
///
/// Once per profile, signed out, never under automation; Reduce Motion fades the card in instead (`--intro-reduce-motion`
/// forces that, to check it). A click or a key skips to the end, and so does leaving the app or the Space. The card takes
/// clicks and keys again once it's at rest.
@MainActor
final class SignInIntro: NSObject {
  static let log = Logger(subsystem: "com.dewbrowser.macos", category: "intro")
  /// The card and the ripple over the desktop's other windows, the menu bar and the Dock, for the intro only.
  private static let rippleLevel = NSWindow.Level.screenSaver
  private static let cardLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

  private let app: AppState
  private let window: NSWindow
  private let renderer: GlassRippleRenderer
  private let model = SignInIntroModel()
  private var clock = FirstLaunchIntroClock()
  private var overlay: GlassRippleOverlay?
  private var parameters: [Float] = []
  private let fadeIndex = GlassRippleParameters.index["fade"] ?? 0
  private var link: CADisplayLink?
  private var observers: [NSObjectProtocol] = []
  private var lastGlass = 0.0
  private var frames = 0
  private var intervals: [Double] = []
  private var lastTimestamp: CFTimeInterval = 0
  /// Frame-stepped stills or a frame sequence (`--intro-frames=<dir>`), instead of playing in real time.
  private let capture: SignInIntroCapture?
  private(set) var isFinished = false
  /// Called once at rest.
  var onFinished: () -> Void = {}

  /// Plays the intro if this launch is one for it, before the window first shows: the ripple (returned, to keep while it
  /// plays), Reduce Motion's fade, or nothing.
  static func start(app: AppState, window: NSWindow?, userDataDirectory: URL,
                    arguments: [String] = ProcessInfo.processInfo.arguments) -> SignInIntro? {
    guard let window else { return nil }
    let store = FirstLaunchIntroStore(defaults: app.defaults)
    let capture = SignInIntroCapture(arguments: arguments)
    let setupCompleted = OnboardingStateStore(userDataDirectory: userDataDirectory).load().completed
    let renderer = GlassRippleRenderer()
    let mode = FirstLaunchIntro.mode(
      signedOut: app.requiresSignIn,
      firstLaunch: capture != nil || store.isFirstLaunch(setupCompleted: setupCompleted),
      automated: FirstLaunchIntro.isAutomated(arguments: arguments) || AppDelegate.isAutomatedRun
        || AppUpdater.runsTestSuite(arguments: arguments),
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || arguments.contains("--intro-reduce-motion"),
      canDrawRipple: renderer != nil)
    log.notice("first-launch intro: \(String(describing: mode), privacy: .public)")
    switch mode {
    case .none:
      return nil
    case .fade:
      store.markPlayed()
      fadeIn(window)
      return nil
    case .ripple:
      guard let renderer else { return nil }
      store.markPlayed()
      let intro = SignInIntro(app: app, window: window, renderer: renderer, capture: capture)
      intro.begin()
      intro.skipAfter(arguments: arguments)
      return intro
    }
  }

  /// A developer switch for checking the skip on a real launch (`--intro-skip-after=<seconds>`): a space key-down posted
  /// into the app's event queue then, as a key press would come.
  private func skipAfter(arguments: [String]) {
    guard let seconds = arguments.first(where: { $0.hasPrefix("--intro-skip-after=") }).flatMap({ Double($0.dropFirst(19)) }) else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak window] in
      guard let window, let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: " ",
                                                   charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) else { return }
      NSApp.postEvent(key, atStart: false)
    }
  }

  /// Reduce Motion: the card fades in once shown.
  private static func fadeIn(_ window: NSWindow) {
    window.alphaValue = 0
    DispatchQueue.main.async {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = FirstLaunchIntro.fadeDuration
        window.animator().alphaValue = 1
      }
    }
  }

  private init(app: AppState, window: NSWindow, renderer: GlassRippleRenderer, capture: SignInIntroCapture?) {
    self.app = app
    self.window = window
    self.renderer = renderer
    self.capture = capture
    super.init()
  }

  /// The card hidden from its first frame, raised over the desktop; the ripple's shader compiles, and the clock starts
  /// at its first frame.
  private func begin() {
    model.reveal = SignInCardReveal(frame: .hidden)
    app.signInIntro = model
    setStoplights(0)
    // The window's shadow follows its pixels: on while the type is alone on the ripple, it traced faint rings around the
    // letters. It comes on with the card's glass.
    window.hasShadow = false
    window.level = Self.cardLevel
    (NSApp as? DewApplication)?.interceptsEvent = { [weak self] event in self?.intercept(event) ?? false }
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.skip() }
    })
    observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                                       queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.skip() }
    })
    let started = CACurrentMediaTime()
    renderer.compile { [weak self] compiled in
      Self.log.notice("ripple shader \(compiled ? "ready" : "failed", privacy: .public) in \(Int((CACurrentMediaTime() - started) * 1000)) ms")
      self?.play(compiled)
    }
  }

  private func play(_ compiled: Bool) {
    guard !isFinished else { return }
    guard compiled, let screen = window.screen ?? NSScreen.main else {
      finish()
      Self.fadeIn(window)
      return
    }
    let sheet = GlassRippleSheet(card: window.frame, screen: screen.frame, cornerRadius: app.layout.windowCornerRadius)
    guard let values = try? GlassRippleParameters.values(sheet: sheet) else { return finish() }
    parameters = values
    let overlay = GlassRippleOverlay(screen: screen, device: renderer.device)
    overlay.show(level: Self.rippleLevel)
    self.overlay = overlay
    if let capture {
      capture.run(self)
      return
    }
    guard let view = window.contentView else { return finish() }
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  @objc private func tick(_ link: CADisplayLink) {
    if lastTimestamp > 0 { intervals.append(link.timestamp - lastTimestamp) }
    lastTimestamp = link.timestamp
    show(clock.frame(at: link.targetTimestamp))
  }

  /// `frame` on the card and the ripple's overlay.
  fileprivate func show(_ frame: IntroFrame) {
    guard !frame.isFinished, app.requiresSignIn else { return finish() }
    // Until the name starts and the glass comes, nothing on the card changes: no updates (each one redraws it).
    if frame.signTime >= 0 || frame.glass > 0 || capture != nil {
      model.reveal = SignInCardReveal(frame: frame)
      setStoplights(IntroTiming.current.stoplights(at: frame.signTime))
    }
    if frame.showsRipple, let overlay {
      parameters[fadeIndex] = Float(frame.sheet)
      renderer.draw(into: overlay.layer, time: max(0, frame.rippleTime), parameters: parameters, frame: frames)
    } else if overlay != nil {
      closeOverlay()
    }
    // The window's shadow, drawn from what the window shows: on once the card's glass is in sight, following it in.
    let shadow = frame.glass > 0.05
    if window.hasShadow != shadow { window.hasShadow = shadow }
    if shadow, lastGlass < 1 { window.invalidateShadow() }
    lastGlass = frame.glass
    frames += 1
  }

  fileprivate var clockForCapture: FirstLaunchIntroClock { clock }
  fileprivate var cardWindow: NSWindow { window }

  /// A click or a key, while it plays: straight to the end, and it goes no further.
  private func intercept(_ event: NSEvent) -> Bool {
    guard !isFinished, capture == nil, FirstLaunchIntro.skips(event.type) else { return false }
    skip()
    return true
  }

  func skip() {
    guard !isFinished, capture == nil else { return }
    Self.log.notice("skipped at frame \(self.frames)")
    clock.skip()
    finish()
  }

  /// At rest: the card as it is, at its usual level, taking clicks and keys.
  fileprivate func finish() {
    guard !isFinished else { return }
    isFinished = true
    link?.invalidate()
    link = nil
    closeOverlay()
    app.signInIntro = nil
    setStoplights(1)
    window.hasShadow = true
    window.level = .normal
    (NSApp as? DewApplication)?.interceptsEvent = nil
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    observers = []
    DispatchQueue.main.async { [window] in window.invalidateShadow() }
    logFrameTimes()
    onFinished()
  }

  private func closeOverlay() {
    overlay?.close()
    overlay = nil
  }

  private func setStoplights(_ alpha: Double) {
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      window.standardWindowButton(kind)?.alphaValue = alpha
    }
  }

  private func logFrameTimes() {
    guard !intervals.isEmpty else { return }
    func ms(_ values: [Double], _ q: Double) -> Double {
      let sorted = values.sorted()
      return sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * q)] * 1000
    }
    let fps = Double(intervals.count) / max(intervals.reduce(0, +), 1e-6)
    let late = intervals.filter { $0 > 1.5 / 60 }.count
    let summary = String(format: "%d frames, %.1f fps, frame p50 %.1f / p95 %.1f ms, %d late; ripple GPU p50 %.1f / p95 %.1f ms, "
                           + "drawable wait p95 %.1f ms", frames, fps, ms(intervals, 0.5), ms(intervals, 0.95), late,
                         ms(renderer.gpuTimes, 0.5), ms(renderer.gpuTimes, 0.95), ms(renderer.drawableWaits, 0.95))
    Self.log.notice("played \(summary, privacy: .public)")
  }
}

/// Frame-stepped captures of the intro for checking it against the mock's renders (`--intro-frames=<dir>`, a developer
/// switch; never with automation's switches, which turn the intro off): the clock set to each time of
/// `--intro-frame-times` (ripple seconds, a list "6.5,8.3" for PNG stills, or "from:to:fps" for a JPEG sequence), the
/// card and what's under it captured as the mock did (the app's own windows: no screen recording), then
/// `--intro-frames-quit` quits. `--intro-frames-desktop=<image>`: a picture in a window under the ripple standing in for
/// the desktop, which the capture can't see (as the mock's backdrop).
@MainActor
final class SignInIntroCapture {
  let directory: URL
  let times: [Double]
  let sequence: Bool
  let quits: Bool
  let desktop: NSImage?

  init?(arguments: [String]) {
    func value(_ name: String) -> String? {
      arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }
    guard let dir = value("intro-frames"), !dir.isEmpty else { return nil }
    directory = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
    let spec = value("intro-frame-times") ?? "6.5,8.3,8.6,9.0,9.6,10.2"
    let range = spec.split(separator: ":").compactMap { Double($0) }
    if range.count == 3, range[2] > 0 {
      sequence = true
      times = stride(from: range[0], to: range[1], by: 1 / range[2]).map { $0 }
    } else {
      sequence = false
      times = spec.split(separator: ",").compactMap { Double($0) }
    }
    quits = arguments.contains("--intro-frames-quit")
    desktop = value("intro-frames-desktop").flatMap { NSImage(contentsOfFile: ($0 as NSString).expandingTildeInPath) }
  }

  func run(_ intro: SignInIntro) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let standIn = desktop.flatMap { image in intro.cardWindow.screen.map { standInDesktop(image, on: $0) } }
    Task { @MainActor in
      // Laid out once with everything in place (the glide reads the words' places), then the frames.
      try? await Task.sleep(for: .seconds(2))
      for (n, time) in times.enumerated() {
        intro.show(intro.clockForCapture.frame(rippleTime: time))
        try? await Task.sleep(for: .milliseconds(sequence ? 60 : 250))
        let name = sequence ? String(format: "f%04d.jpg", n) : String(format: "t%05.2f.png", time)
        save(intro.cardWindow, to: directory.appendingPathComponent(name))
      }
      SignInIntro.log.notice("captured \(self.times.count) frames into \(self.directory.path, privacy: .public)")
      standIn?.close()
      intro.finish()
      if quits { NSApp.terminate(nil) }
    }
  }

  /// `image` filling the screen, under the ripple's overlay.
  private func standInDesktop(_ image: NSImage, on screen: NSScreen) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: screen.frame.size), styleMask: .borderless, backing: .buffered,
                          defer: false, screen: screen)
    window.isReleasedWhenClosed = false
    window.hasShadow = false
    let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
    view.wantsLayer = true
    view.layer?.contents = image
    view.layer?.contentsGravity = .resizeAspectFill
    window.contentView = view
    window.setFrame(screen.frame, display: true)
    window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
    window.orderFrontRegardless()
    return window
  }

  private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  /// `CGWindowListCreateImage` (unavailable in the SDK since macOS 15, still there): this app's own windows need no
  /// screen recording.
  private static let createImage: CreateImage? = {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    return unsafeBitCast(symbol, to: CreateImage.self)
  }()

  /// The card and the windows under it (the ripple's), 90 points around it.
  private func save(_ window: NSWindow, to url: URL) {
    guard let create = Self.createImage, let primary = NSScreen.screens.first else { return }
    let frame = window.frame.insetBy(dx: -90, dy: -90)
    let rect = CGRect(x: frame.minX, y: primary.frame.height - frame.maxY, width: frame.width, height: frame.height)
    let belowAndIncluding: UInt32 = (1 << 2) | (1 << 3), bestResolution: UInt32 = 1 << 3
    guard let image = create(rect, belowAndIncluding, UInt32(window.windowNumber), bestResolution)?.takeRetainedValue(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, (sequence ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, image, sequence ? [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary : nil)
    CGImageDestinationFinalize(destination)
  }
}
