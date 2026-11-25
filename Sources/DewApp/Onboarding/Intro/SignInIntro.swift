import AppKit
import ImageIO
import Metal
import Observation
import os
import DewCore
import Security
import SwiftUI
import UniformTypeIdentifiers

/// The sign-in card's moment in the intro, for its views (`SignInIntroScope`).
@MainActor
@Observable
final class SignInIntroModel {
  var reveal = SignInCardReveal(frame: .hidden)
  /// Get started, pressed: the welcome plays on to the sign-in.
  @ObservationIgnored var resume: (() -> Void)?
  /// The ring wiping the glass's dew, in the card's points: when it starts (the story's seconds), how fast it grows (a
  /// second) and its soft edge; nil: none. Observed, so a card laid out before it was set redraws with it (it's set once
  /// or twice, never per frame).
  var ring: (start: Double, speed: Double, soft: Double)?
}

/// The card's views under the intro's clock: they read it from the environment (`signInReveal`), so only they redraw on
/// each frame.
struct SignInIntroScope<Content: View>: View {
  let model: SignInIntroModel?
  @ViewBuilder let content: Content

  var body: some View {
    content.environment(\.signInReveal, model?.reveal ?? .shown).environment(\.signInIntroModel, model)
      .environment(\.signInIntroPlaying, model.map { !$0.reveal.isComplete } ?? false)
  }
}

/// The card's shadow in the intro (`GlassPanelShadow`, as the mock's `GlassShadow`), coming in with its glass.
private struct SignInIntroShadow: View {
  let model: SignInIntroModel
  let size: CGSize
  let cornerRadius: CGFloat

  var body: some View {
    GlassPanelShadow(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
      .frame(width: size.width, height: size.height)
      .opacity(model.reveal.frame.glass)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The card at rest (the intro over, or none), for E2E.
struct SignInWelcomeReady: View {
  @Environment(\.signInReveal) private var reveal

  var body: some View {
    if reveal.isComplete { Color.clear.e2eFrame("signin.welcomeReady").allowsHitTesting(false) }
  }
}

/// The first-launch intro on the main window's sign-in card (`FirstLaunchIntro`, `IntroTiming`): the glass intro
/// (`GlassIntro`, the sign-in look `SignInIntroShader`) plays over the desktop just under the card, at 6 s the name and
/// "welcome home" write themselves on its sheet, the card's glass takes over as they glide into place (the sheet at 1 −
/// the card's glass), then the sign-in builds. One clock: the glass's frames drive the card, and once the glass is gone
/// the card's display link runs on from the same start.
///
/// Once per profile, signed out, never under automation, in a dev copy or in a background launch
/// (`FirstLaunchIntro.isHeldBack`, `--intro` to play it there); as the glass intro, not with animations off; Reduce Motion fades
/// the card in instead (`--intro-reduce-motion` forces that, to check it). It counts as played only once it has played to
/// the end and the sign-in card is at rest: quit before then, it plays again at the next launch. Clicks and keys go
/// nowhere while it plays, and it stays above everything: another app's pop-up (a macOS permission ask, say) waits under
/// it while Dew keeps the focus, then comes in front of the card with the focus once it's done. Only pop-ups move: with
/// none, Dew stays in front. Leaving the Space ends it (not counted as played). The card takes clicks and keys again once
/// it's at rest.
///
/// A macOS prompt already up when it starts (a password ask, a permission ask) doesn't hold it back (prompts are
/// held, not waited for; it used to wait for the answer, the card out of sight, up to 30 s):
/// it's held as one that comes while it plays, under the intro with the focus Dew's, then in front of the card. As the
/// screen starts to darken the other windows slide aside, so the light comes back on an empty desktop, and once the card
/// is at rest they slide back (`IntroStage`).
@MainActor
final class SignInIntro: NSObject {
  static let log = Logger(subsystem: "com.dewbrowser.macos", category: "intro")
  /// The card over its shadow over the glass, for the intro only. The glass is a level above `.screenSaver`: macOS's
  /// password prompts (SecurityAgent's) are at `.screenSaver` itself (seen on macOS 27, 2026-11-25), so at that level one
  /// that came while it played landed over the glass; its alerts and dialogs are far below (level 8).
  private static let glassLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
  private static let shadowLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
  private static let cardLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
  /// The room around the card for its shadow.
  private static let shadowRoom: CGFloat = 48

  private let app: AppState
  private let window: NSWindow
  private let store: FirstLaunchIntroStore
  private let model = SignInIntroModel()
  private var clock = FirstLaunchIntroClock()
  /// Held until it's gone (its fade can outlast the card's intro).
  private var glass: GlassIntro?
  /// The card's shadow while it plays (`SignInIntroShadow`).
  private var shadow: NSWindow?
  /// Host time of the glass's first frame on screen: the card's clock once the glass is gone runs on from it.
  private var origin: CFTimeInterval?
  /// The story's time at the last frame (`IntroFrame.rippleTime`: held while the welcome waits).
  private var lastRippleTime = -Double.infinity
  /// The glass's clock at the last frame (seconds since its first frame on screen, on through the wait).
  private var lastClock = -Double.infinity
  private var link: CADisplayLink?
  private var observers: [NSObjectProtocol] = []
  /// Other apps' windows on screen when it began: one there at the end that isn't among them is a pop-up that came while
  /// it played.
  private var windowsAtStart: Set<Int> = []
  private var focusTakeBacks = 0
  /// While the focus goes to a pop-up's app at the end: that app's activation can bring its other windows over the card.
  private var popupActivationObserver: NSObjectProtocol?
  private var frames = 0
  private var intervals: [Double] = []
  private var lastFrameAt: CFTimeInterval = 0
  /// Frame-stepped stills or a frame sequence (`--intro-frames=<dir>`), instead of playing in real time.
  private let capture: SignInIntroCapture?
  private var captureStarted = false
  /// A live run watched from outside (`--intro-watch=<dir>`, a developer switch: `SignInIntroWatch`).
  private let watch: SignInIntroWatch?
  private(set) var isFinished = false
  private var desktopReturned = false
  /// Called once the card is at rest and the glass gone.
  var onFinished: () -> Void = {}

  /// Plays the intro if this launch is one for it, before the window first shows: the glass with the card building on
  /// it (returned, to keep while it plays), Reduce Motion's fade, or nothing.
  static func start(app: AppState, window: NSWindow?, userDataDirectory: URL, heldBack: Bool,
                    arguments: [String] = ProcessInfo.processInfo.arguments) -> SignInIntro? {
    guard let window else { return nil }
    let automated = heldBack || FirstLaunchIntro.isAutomated(arguments: arguments) || AppDelegate.isAutomatedRun
      || AppUpdater.runsTestSuite(arguments: arguments)
    // Short-circuit before disk reads (OnboardingStateStore) and Metal device creation (MTLCreateSystemDefaultDevice).
    guard app.requiresSignIn, !automated, AnimationPolicy.app.enabled else {
      log.notice("first-launch intro: none")
      return nil
    }
    let store = FirstLaunchIntroStore(defaults: app.machineDefaults)
    let capture = SignInIntroCapture(arguments: arguments)
    let setupCompleted = OnboardingStateStore(userDataDirectory: userDataDirectory).load().completed
    let mode = FirstLaunchIntro.mode(
      signedOut: app.requiresSignIn,
      firstLaunch: capture != nil || store.isFirstLaunch(setupCompleted: setupCompleted),
      automated: automated,
      animationsAllowed: AnimationPolicy.app.enabled,
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || arguments.contains("--intro-reduce-motion"),
      canDrawRipple: MTLCreateSystemDefaultDevice() != nil)
    log.notice("first-launch intro: \(String(describing: mode), privacy: .public)")
    switch mode {
    case .none:
      return nil
    case .fade:
      fadeIn(window) { store.markPlayed() }
      return nil
    case .ripple:
      let intro = SignInIntro(app: app, window: window, store: store, capture: capture,
                              watch: capture == nil ? SignInIntroWatch(arguments: arguments) : nil)
      guard intro.begin() else {
        fadeIn(window) { store.markPlayed() }
        return nil
      }
      return intro
    }
  }

  /// Reduce Motion: the card fades in once shown; `done` once it's in.
  private static func fadeIn(_ window: NSWindow, done: @escaping @MainActor () -> Void) {
    window.alphaValue = 0
    DispatchQueue.main.async {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = FirstLaunchIntro.fadeDuration
        window.animator().alphaValue = 1
      } completionHandler: {
        MainActor.assumeIsolated { done() }
      }
    }
  }

  private init(app: AppState, window: NSWindow, store: FirstLaunchIntroStore, capture: SignInIntroCapture?,
               watch: SignInIntroWatch?) {
    self.app = app
    self.window = window
    self.store = store
    self.capture = capture
    self.watch = watch
    super.init()
  }

  /// The window see-through while the intro plays, as `MainWindowController` makes it: the desktop picture under the
  /// frame (`RootView`) is left out until the intro ends, but if it was laid before the intro began it made the window
  /// opaque, which would hide the glass's light behind the card. At the end the picture comes back and makes it opaque.
  private func seeThrough() {
    window.isOpaque = false
    window.backgroundColor = .clear
  }

  /// The ring wiping the glass's dew, in the card's points (its speed and edge are in screen heights), for the name's mask
  /// (`IntroNameMask`): set before the card first lays out under the intro. A look without a ring (a shader exported
  /// with no wipe) gets one that has passed everything from the glass's first frame, so the name isn't left hidden.
  private func setRing() {
    guard let ring = GlassIntro.Look.signIn.ring else {
      model.ring = (0, .infinity, 0)
      return
    }
    guard let height = (window.screen ?? NSScreen.main)?.frame.height else { return }
    model.ring = (ring.start, ring.speed * height, ring.soft * height)
  }

  /// The card hidden from its first frame and raised over the glass, which lines up with it (the window is the card by
  /// now: `MainWindowController` sized and placed it) and plays. False without the glass (no Metal).
  private func begin() -> Bool {
    guard let glass = GlassIntro(over: window, look: .signIn, level: Self.glassLevel, reveal: {},
                                 done: { [weak self] in self?.glassDone() }) else { return false }
    self.glass = glass
    if capture == nil {
      glass.onAside = { [weak self] in
        guard let self, !isFinished else { return }
        IntroStage.slideAside(keeping: [window] + (shadow.map { [$0] } ?? []))
      }
    }
    model.reveal = SignInCardReveal(frame: .hidden)
    model.resume = { [weak self] in self?.resume() }
    setRing()
    app.signInIntro = model
    seeThrough()
    setStoplights(0)
    // The window's own shadow follows its pixels (on while the type is alone on the glass, it traced faint rings around
    // the letters) and switching it on made the card's edge tick: its shadow comes in with its glass, drawn in a window
    // with room around it.
    window.hasShadow = false
    shadow = makeShadowWindow()
    window.level = Self.cardLevel
    // A prompt up already isn't among them: it's a pop-up at the end, as one that comes while it plays.
    windowsAtStart = FirstLaunchIntro.windowsAtStart(Self.otherAppsWindows().map { ($0.number, $0.owner) },
                                                     promptOwners: IntroStage.heldOwners)
    if capture == nil, IntroStage.promptShowing(owners: IntroStage.heldOwners) { holdPromptAtStart() }
    (NSApp as? DewApplication)?.interceptsEvent = { [weak self] event in self?.intercept(event) ?? false }
    observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                       object: nil, queue: .main) { [weak self] note in
      let other = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { self?.keepFocus(from: other) }
    })
    observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                                       queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        IntroStage.spaceChanged()
        self?.skip()
      }
    })
    glass.play(limit: IntroTiming.current.rippleEnd + 4) { [weak self] t in
      self?.glassFrame(t) ?? GlassIntro.Follow(sheet: 0, storyTime: t)
    }
    return true
  }

  /// A frame of the glass at `t` (its clock): the card at the same moment; gives the glass's opacity and the story's time.
  private func glassFrame(_ t: CFTimeInterval) -> GlassIntro.Follow {
    if let capture, !captureStarted {
      captureStarted = true
      capture.run(self)
    }
    if capture == nil {
      let now = CACurrentMediaTime()
      if origin == nil { origin = now - t }
      noteFrame(at: now)
    }
    lastClock = t
    watch?.frame(self, clock: t)
    let frame = clock.frame(rippleTime: t)
    if !frame.isFinished { lastRippleTime = frame.rippleTime }
    show(frame)
    return GlassIntro.Follow(sheet: isFinished ? 0 : frame.sheet, storyTime: clock.storyTime(t), holding: frame.holding)
  }

  /// Get started (its button, or Return): the welcome plays on to the sign-in, from now on the glass's clock.
  func resume(at time: CFTimeInterval? = nil) {
    guard !isFinished, clock.resume(at: time ?? lastClock) else { return }
    watch?.resumed(clock: lastClock)
    Self.log.notice("get started at \(String(format: "%.2f", self.lastClock), privacy: .public) s")
  }

  /// The glass is gone: at its end, the card's clock runs on to its rest; before it (no frames came, or a click on it),
  /// straight to the end.
  private func glassDone() {
    glass = nil
    guard !isFinished else { return finished() }
    guard capture == nil else { return }
    guard lastRippleTime >= IntroTiming.current.rippleEnd - 0.1, origin != nil, let view = window.contentView else { return skip() }
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  @objc private func tick(_ link: CADisplayLink) {
    guard let origin else { return }
    let now = CACurrentMediaTime()
    noteFrame(at: now)
    watch?.frame(self, clock: now - origin)
    show(clock.frame(rippleTime: now - origin))
  }

  private func noteFrame(at now: CFTimeInterval) {
    if lastFrameAt > 0 { intervals.append(now - lastFrameAt) }
    lastFrameAt = now
  }

  /// `frame` on the card.
  fileprivate func show(_ frame: IntroFrame) {
    guard !frame.isFinished else { return finish(playedThrough: true) }
    guard app.requiresSignIn else { return finish() }
    // Until the name starts and the glass comes, nothing on the card changes: no updates (each one redraws it).
    let ringNamesIt = IntroTiming.current.nameByRing > 0 && frame.rippleTime >= (model.ring?.start ?? .infinity)
    if frame.signTime >= 0 || frame.glass > 0 || ringNamesIt || capture != nil {
      model.reveal = SignInCardReveal(frame: frame)
      setStoplights(IntroTiming.current.stoplights(at: frame.signTime))
    }
    frames += 1
  }

  fileprivate var clockForCapture: FirstLaunchIntroClock { clock }
  fileprivate var cardWindow: NSWindow { window }
  fileprivate var glassForCapture: GlassIntro? { glass }

  /// A click or a key while it plays goes nowhere: it can't be skipped, as the glass intro can't. ⌘ shortcuts
  /// still work (⌘Q quits). While the welcome waits, Get started is the one thing that takes a press.
  private func intercept(_ event: NSEvent) -> Bool {
    guard !isFinished, capture == nil, FirstLaunchIntro.isPress(event.type) else { return false }
    if event.type == .keyDown, event.modifierFlags.contains(.command) { return false }
    // Waiting at the welcome: Get started takes its click (nothing else on the card takes one yet: not its hidden
    // stoplights, nor a drag of its title bar off the glass), and Return, Enter or Space press it.
    if model.reveal.frame.holding {
      if event.type == .leftMouseDown, event.window === window, onGetStarted(event.locationInWindow) { return false }
      if event.type == .keyDown, [36, 76, 49].contains(event.keyCode), !event.isARepeat { resume() }
    }
    return true
  }

  /// `point` (in the window) is on Get started.
  private func onGetStarted(_ point: NSPoint) -> Bool {
    guard let view = window.contentView else { return false }
    let local = view.convert(point, from: nil)
    let fromTop = view.isFlipped ? local.y : view.bounds.height - local.y
    let size = SignInWelcomeButton.size
    return abs(local.x - view.bounds.midX) <= size.width / 2 && abs(fromTop - SignInWelcomeButton.centerY) <= size.height / 2
  }

  func skip() {
    guard !isFinished, capture == nil else { return }
    Self.log.notice("skipped at frame \(self.frames)")
    clock.skip()
    finish()
  }

  /// At rest: the card as it is, at its usual level, taking clicks and keys; the glass, if still there, fades off.
  /// `playedThrough`: the intro reached its end (not skipped, not cut short by a sign-in).
  fileprivate func finish(playedThrough: Bool = false) {
    guard !isFinished else { return }
    isFinished = true
    link?.invalidate()
    link = nil
    app.signInIntro = nil
    setStoplights(1)
    window.hasShadow = true
    shadow?.orderOut(nil)
    shadow = nil
    (NSApp as? DewApplication)?.interceptsEvent = nil
    for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observers = []
    // Played to the end, the sign-in card now at rest: only then is it the profile's one intro.
    if playedThrough { store.markPlayed() }
    // Ordering a normal-level card while Show Desktop is still on can itself exit Show Desktop, racing its flip
    // back. Its exit also restores the previous app's focus/order. Lower and focus the card only after the return.
    IntroStage.slideBack { [self] in
      window.level = .normal
      if window.isVisible, window.isOnActiveSpace, !AppActivation.suppressed, IntroStage.mayActivate {
        AppActivation.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      }
      bringPopupsForward()
      Self.followHeldPrompt(window)
      desktopReturned = true
      Self.log.notice("intro handoff: desktop=\(IntroStage.showDesktopOn) key=\(self.window.isKeyWindow) active=\(NSApp.isActive)")
      finished()
    }
    DispatchQueue.main.async { [window] in window.invalidateShadow() }
    logFrameTimes()
    watch?.finished(self, playedThrough: playedThrough, frames: frames)
    glass?.skip()
    finished()
  }

  /// A macOS prompt is up as it begins: it stays under the intro, and Dew takes the focus from it once its window is
  /// shown (a turn later), as it does from one that comes while it plays (`keepFocus`): Return on Get started mustn't
  /// answer a prompt nobody sees.
  private func holdPromptAtStart() {
    Self.log.notice("a macOS prompt is up: held under the intro")
    guard !AppActivation.suppressedAtLaunch else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, !isFinished, window.isOnActiveSpace, IntroStage.mayActivate, !NSApp.isActive else { return }
      AppActivation.activate(ignoringOtherApps: true)
    }
  }

  /// Another app took the focus while it plays (a pop-up, such as a macOS permission ask, now under the intro): its keys
  /// would answer the pop-up unseen, so Dew takes the focus back (keys go nowhere again) until the intro is done. A turn
  /// later and only on the card's Space, so a Space change that came with it ends the intro instead of being pulled back;
  /// not more than a few times, so an app that grabs it back each time doesn't fight it.
  private func keepFocus(from other: NSRunningApplication?) {
    guard !isFinished, capture == nil, !AppActivation.suppressedAtLaunch, let other,
          other.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
    let name = other.bundleIdentifier ?? "another app"
    DispatchQueue.main.async { [weak self] in
      guard let self, !isFinished, window.isOnActiveSpace, IntroStage.mayActivate, focusTakeBacks < 3 else { return }
      focusTakeBacks += 1
      Self.log.notice("\(name, privacy: .public) took the focus during the intro: taking it back")
      AppActivation.activate(ignoringOtherApps: true)
    }
  }

  /// A macOS prompt is still up at the end and has the focus (a password ask keeps it whatever Dew does, and the windows
  /// sliding back come with the app that was in front before): the card comes in front of those windows all the same, the
  /// prompt over it, and takes the focus once the prompt is answered (within 2 minutes; not if the person went to Dew, or
  /// the card left the Space, meanwhile). Seen on macOS 27 (E2E `intro`, 2026-11-25): the card ended behind another app's
  /// window, with no focus after the answer.
  private static func followHeldPrompt(_ window: NSWindow) {
    guard !AppActivation.suppressedAtLaunch, IntroStage.mayActivate, window.isVisible, window.isOnActiveSpace,
          IntroStage.promptShowing(owners: IntroStage.heldOwners) else { return }
    window.orderFrontRegardless()
    guard !NSApp.isActive else { return }
    log.notice("a macOS prompt has the focus at the intro's end: the card takes it once it's answered")
    Task { @MainActor in
      let until = CACurrentMediaTime() + 120
      while CACurrentMediaTime() < until {
        try? await Task.sleep(for: .milliseconds(250))
        guard IntroStage.mayActivate, window.isVisible, window.isOnActiveSpace, !NSApp.isActive else { return }
        if !IntroStage.promptShowing(owners: IntroStage.heldOwners) {
          AppActivation.activate(ignoringOtherApps: true)
          window.makeKeyAndOrderFront(nil)
          log.notice("the macOS prompt is answered: the card has the focus")
          return
        }
      }
    }
  }

  /// Done: pop-ups other apps put up while it played (a macOS permission ask, say), under the card till now, come in front
  /// of it, and the front one's app gets the focus. Only they move: with no pop-up the card stays in front of every
  /// window, and an app that merely had the focus for a moment doesn't come over it with its windows.
  private func bringPopupsForward() {
    guard window.isOnActiveSpace, !NSApp.isHidden, IntroStage.mayActivate else { return }
    // Prompts only (`FirstLaunchIntro.isPopup`): an ordinary app's window that came meanwhile doesn't take the focus.
    let popups = Self.otherAppsWindows().filter { window in
      guard !windowsAtStart.contains(window.number) else { return false }
      let regular = NSRunningApplication(processIdentifier: window.pid)?.activationPolicy == .regular
      return FirstLaunchIntro.isPopup(ownerIsRegularApp: regular, ownerName: window.owner, promptOwners: IntroStage.promptOwners)
    }
    guard let front = popups.first, let lowest = popups.last else {
      // Back at its usual level, the card lands under windows it was over while it played (the app that was in front when
      // Dew opened, say): it stays in front of them.
      if !AppActivation.suppressedAtLaunch { window.orderFront(nil) }
      return
    }
    Self.log.notice("\(popups.count) pop-up(s) came during the intro (\(Set(popups.compactMap(\.owner)).sorted().joined(separator: ", "), privacy: .public)): in front of the card")
    window.order(.below, relativeTo: lowest.number)
    guard !AppActivation.suppressedAtLaunch, let owner = NSRunningApplication(processIdentifier: front.pid), !owner.isTerminated,
          owner.activationPolicy != .prohibited else { return }
    // Its activation brings its main window forward too, over the card: the card goes back under the pop-ups once it's in.
    // These hold the intro (its owner lets go of it once it's done) till the observer goes, 2 s at most.
    popupActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
      let activated = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
      MainActor.assumeIsolated {
        guard activated == front.pid else { return }
        self.endPopupActivation()
        self.window.order(.below, relativeTo: lowest.number)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.window.order(.below, relativeTo: lowest.number) }
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.endPopupActivation() }
    NSApp.yieldActivation(to: owner)
    owner.activate(from: .current, options: [])
  }

  private func endPopupActivation() {
    guard let popupActivationObserver else { return }
    NSWorkspace.shared.notificationCenter.removeObserver(popupActivationObserver)
    self.popupActivationObserver = nil
  }

  /// Other apps' windows on screen at the card's usual level (the windows a pop-up can be), front to back.
  private static func otherAppsWindows() -> [(number: Int, pid: pid_t, owner: String?)] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return [] }
    let me = ProcessInfo.processInfo.processIdentifier
    return list.compactMap { info in
      guard let number = info[kCGWindowNumber as String] as? Int, let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
            info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
            bounds.width > 10, bounds.height > 10 else { return nil }
      return (number, pid, info[kCGWindowOwnerName as String] as? String)
    }
  }

  /// Once the card is at rest and the glass gone.
  private func finished() {
    guard isFinished, desktopReturned, glass == nil else { return }
    onFinished()
  }

  /// The card's shadow in a window just under it, with room around it, in the card's appearance (`RootView`'s for the
  /// sign-in card: the theme's when Light or Dark, else the Mac's).
  private func makeShadowWindow() -> NSWindow {
    let room = Self.shadowRoom
    let shadow = NSWindow(contentRect: window.frame.insetBy(dx: -room, dy: -room), styleMask: .borderless, backing: .buffered,
                          defer: false)
    shadow.isOpaque = false
    shadow.backgroundColor = .clear
    shadow.hasShadow = false
    shadow.ignoresMouseEvents = true
    shadow.isReleasedWhenClosed = false
    shadow.animationBehavior = .none
    shadow.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
    let palette = app.palette
    let dark = palette.setting == .dark || (palette.setting != .light && palette.systemIsDark)
    let host = NSHostingView(rootView: SignInIntroShadow(model: model, size: window.frame.size, cornerRadius: app.layout.windowCornerRadius)
      .environment(\.colorScheme, dark ? .dark : .light))
    host.sizingOptions = []
    shadow.contentView = host
    shadow.level = Self.shadowLevel
    shadow.orderFrontRegardless()
    return shadow
  }

  private func setStoplights(_ alpha: Double) {
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      window.standardWindowButton(kind)?.alphaValue = alpha
    }
  }

  private func logFrameTimes() {
    guard !intervals.isEmpty else { return }
    func ms(_ q: Double) -> Double { intervals.sorted()[Int(Double(intervals.count - 1) * q)] * 1000 }
    let fps = Double(intervals.count) / max(intervals.reduce(0, +), 1e-6)
    let late = intervals.filter { $0 > 1.5 / 60 }.count
    let summary = String(format: "%d frames, %.1f fps, frame p50 %.1f / p95 %.1f ms, %d late", frames, fps, ms(0.5), ms(0.95), late)
    Self.log.notice("played \(summary, privacy: .public)")
  }
}

/// Frame-stepped captures of the intro for checking it against the mock's renders (`--intro-frames=<dir>`, a developer
/// switch; never with automation's switches, which turn the intro off): the clock set to each time of
/// `--intro-frame-times` (ripple seconds, a list "6.5,8.3" for PNG stills, or "from:to:fps" for a JPEG sequence), the
/// card and what's under it captured as the mock did (the app's own windows: no screen recording), then
/// `--intro-frames-quit` quits. `--intro-frames-desktop=<image>`: a picture in a window under the ripple standing in for
/// the desktop, which the capture can't see (as the mock's backdrop). `--intro-resume-at=<t>`: Get started pressed at
/// ripple second `t` (else the welcome waits through every later frame).
@MainActor
final class SignInIntroCapture {
  let directory: URL
  let times: [Double]
  let sequence: Bool
  let quits: Bool
  let desktop: NSImage?
  let resumeAt: Double?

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
    resumeAt = value("intro-resume-at").flatMap(Double.init)
  }

  func run(_ intro: SignInIntro) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let standIn = desktop.flatMap { image in intro.cardWindow.screen.map { standInDesktop(image, on: $0) } }
    Task { @MainActor in
      // Laid out once with everything in place (the glide reads the words' places), then the frames.
      try? await Task.sleep(for: .seconds(2))
      if let resumeAt { intro.resume(at: resumeAt) }
      for (n, time) in times.enumerated() {
        intro.glassForCapture?.step(to: time)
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

  /// `window` and Dew's windows under it (the ripple's), `margin` points around it: no other app's (no screen recording).
  static func image(around window: NSWindow, margin: CGFloat = 90) -> CGImage? {
    guard let create = createImage, let primary = NSScreen.screens.first else { return nil }
    let frame = window.frame.insetBy(dx: -margin, dy: -margin)
    let rect = CGRect(x: frame.minX, y: primary.frame.height - frame.maxY, width: frame.width, height: frame.height)
    let belowAndIncluding: UInt32 = (1 << 2) | (1 << 3), bestResolution: UInt32 = 1 << 3
    return create(rect, belowAndIncluding, UInt32(window.windowNumber), bestResolution)?.takeRetainedValue()
  }

  /// The 120-point square at the middle of `window`, the window alone with nothing under it: where the intro's mark
  /// first shows.
  static func middleImage(of window: NSWindow) -> CGImage? {
    guard let create = createImage, let primary = NSScreen.screens.first else { return nil }
    let frame = window.frame
    let rect = CGRect(x: frame.midX - 60, y: primary.frame.height - frame.midY - 60, width: 120, height: 120)
    let includingWindow: UInt32 = 1 << 3, bestResolution: UInt32 = 1 << 3
    return create(rect, includingWindow, UInt32(window.windowNumber), bestResolution)?.takeRetainedValue()
  }

  /// The whole of `window`'s screen as it shows, at one pixel a point: every window on it where macOS lets this app see
  /// them (Screen Recording), else Dew's own over the desktop picture.
  static func screenImage(of window: NSWindow) -> CGImage? {
    guard let create = createImage, let primary = NSScreen.screens.first, let frame = (window.screen ?? NSScreen.main)?.frame
    else { return nil }
    let rect = CGRect(x: frame.minX, y: primary.frame.height - frame.maxY, width: frame.width, height: frame.height)
    let onScreenOnly: UInt32 = 1 << 0, nominalResolution: UInt32 = 1 << 4
    return create(rect, onScreenOnly, 0, nominalResolution)?.takeRetainedValue()
  }

  /// The card and the windows under it (the ripple's), 90 points around it.
  private func save(_ window: NSWindow, to url: URL) {
    guard let image = Self.image(around: window),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, (sequence ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, image, sequence ? [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary : nil)
    CGImageDestinationFinalize(destination)
  }
}

/// A live run of the intro watched from outside, for the E2E suite `intro` (`--intro-watch=<dir>`, a developer switch,
/// with `--intro` on a dev copy): the intro plays in real time as at any first launch, and the folder gets
/// - `started.json` at the glass's first frame (this process's id, its windows' numbers),
/// - at each quarter second of the intro's clock (NNNN: hundredths of a second), `m<NNNN>.png`: the middle of the card,
///   the card alone (where the mark first shows), and `s<NNNN>.jpg`: the whole screen as it shows, at a pixel a point
///   (other apps' windows only where macOS lets this app see them),
/// - `done.json` when it ends (played to the end or cut short, its frames), and `srest.jpg` 3 s later, the card at rest.
/// `--intro-watch-press=<t>`: Get started pressed at second `t` of the clock (else the welcome waits for a real press).
/// `--intro-watch-quit`: Dew quits 4 s after the end.
/// `--intro-watch-keychain=<service>@<t>`: at second `t` of the clock this app reads that service's generic-password
/// item from a background thread, as the engine reads its "Safe Storage" key: when the item is another app's, macOS
/// asks for the Keychain password on Dew's behalf (the suite's keychain launches). `keychain.json` once it answers.
/// `resumed.json` when Get started takes (its press, a key, or the switch above).
@MainActor
final class SignInIntroWatch {
  let directory: URL
  let pressAt: Double?
  let quits: Bool
  /// `--intro-watch-no-pictures`: no pictures (a copy under a new bundle id has no Screen Recording grant, and taking
  /// the screen's picture would make macOS ask for one).
  let pictures: Bool
  let keychainAsk: (service: String, at: Double)?
  private var keychainAsked = false
  private var lastQuarter = -1
  private var done = false

  init?(arguments: [String]) {
    func value(_ name: String) -> String? {
      arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }
    guard let dir = value("intro-watch"), !dir.isEmpty else { return nil }
    directory = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
    pressAt = value("intro-watch-press").flatMap(Double.init)
    quits = arguments.contains("--intro-watch-quit")
    pictures = !arguments.contains("--intro-watch-no-pictures")
    keychainAsk = value("intro-watch-keychain").flatMap { ask -> (service: String, at: Double)? in
      guard let mark = ask.lastIndex(of: "@"), mark > ask.startIndex, let time = Double(ask[ask.index(after: mark)...]) else { return nil }
      return (service: String(ask[..<mark]), at: time)
    }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  /// A frame at `clock`: the first one is the start; each quarter second, the picture once this frame is on screen.
  func frame(_ intro: SignInIntro, clock: Double) {
    guard !done, clock >= 0 else { return }
    if lastQuarter < 0 {
      let frame = intro.cardWindow.frame
      write("started.json", ["pid": Int(ProcessInfo.processInfo.processIdentifier), "card": intro.cardWindow.windowNumber,
                             "at": Date().timeIntervalSince1970, "width": Double(frame.width), "height": Double(frame.height)])
    }
    // Pressed again each frame for a while: it takes only once the button is in (`FirstLaunchIntroClock.resume`).
    if let pressAt, clock >= pressAt, clock < pressAt + 3 { intro.resume() }
    if let keychainAsk, !keychainAsked, clock >= keychainAsk.at {
      keychainAsked = true
      Self.readKeychain(service: keychainAsk.service, into: directory)
    }
    let quarter = Int(clock / 0.25)
    guard quarter > lastQuarter else { return }
    lastQuarter = quarter
    let name = String(format: "%04d.jpg", quarter * 25)
    guard pictures else { return }
    DispatchQueue.main.async { [self] in
      save(SignInIntroCapture.middleImage(of: intro.cardWindow), "m" + name.replacingOccurrences(of: ".jpg", with: ".png"))
      save(SignInIntroCapture.screenImage(of: intro.cardWindow), "s" + name)
    }
  }

  /// Get started took, at `clock`.
  func resumed(clock: Double) {
    write("resumed.json", ["clock": clock, "at": Date().timeIntervalSince1970])
  }

  func finished(_ intro: SignInIntro, playedThrough: Bool, frames: Int) {
    guard !done else { return }
    done = true
    write("done.json", ["playedThrough": playedThrough, "frames": frames, "lastQuarter": lastQuarter,
                        "at": Date().timeIntervalSince1970])
    Task { @MainActor [self] in
      try? await Task.sleep(for: .seconds(3))
      if pictures { save(SignInIntroCapture.screenImage(of: intro.cardWindow), "srest.jpg") }
      write("rest.json", ["level": intro.cardWindow.level.rawValue, "visible": intro.cardWindow.isVisible,
                          "frame": NSStringFromRect(intro.cardWindow.frame),
                          "key": intro.cardWindow.isKeyWindow, "active": NSApp.isActive, "at": Date().timeIntervalSince1970])
      try? await Task.sleep(for: .seconds(1))
      if quits { NSApp.terminate(nil) }
    }
  }

  private func write(_ name: String, _ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
    try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
  }

  /// Off the main thread: the read waits for the person's answer (or for this app's end).
  nonisolated private static func readKeychain(service: String, into directory: URL) {
    DispatchQueue.global(qos: .userInitiated).async {
      let asked = Date().timeIntervalSince1970
      let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      let answer: [String: Any] = ["status": Int(status), "asked": asked, "answered": Date().timeIntervalSince1970]
      guard let data = try? JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys]) else { return }
      try? data.write(to: directory.appendingPathComponent("keychain.json"), options: .atomic)
    }
  }

  private func save(_ image: CGImage?, _ name: String) {
    let url = directory.appendingPathComponent(name)
    let type = name.hasSuffix(".png") ? UTType.png : UTType.jpeg
    guard let image, let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(destination)
  }
}
