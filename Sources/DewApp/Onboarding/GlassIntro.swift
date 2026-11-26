import AppKit
import Metal
import MetalKit
import os
import DewCore

/// First launch, before the onboarding window shows: over the desktop, which dims, the app's glass sheet comes up
/// exactly where the window is about to open; a sunrise lights it from below and a drop's ring clears the dew on it;
/// then the dimming lifts and the window takes the glass's place.
/// `GlassIntroShader` draws it into a transparent window above everything, whose alpha darkens the real desktop (no
/// screenshot or screen-recording permission). It can't be skipped: keys and clicks do nothing while it plays, but ⌘
/// shortcuts work (⌘Q quits).
///
/// Signed out, the sign-in card plays it instead (`SignInIntro`, `play(limit:follow:)`, the look `SignInIntroShader`): the
/// card shows at once above the glass and builds on it, on the glass's clock.
///
/// Both start only once macOS's own prompts are answered, and clear the desk as the screen starts to darken (`IntroStage`).
@MainActor
final class GlassIntro: NSObject, MTKViewDelegate {
  /// A look: its Metal source and what the app needs to know of its timing (each look's generated shader file gives
  /// them).
  struct Look {
    let source: String
    /// When the screen starts to darken (seconds): the other windows slide aside then (`IntroStage`).
    let asideAt: CFTimeInterval
    /// When the glow behind the window is gone (seconds); 0: it goes with the sheet.
    let glowEnd: CFTimeInterval
    /// The ring from the glass's middle that wipes its dew: when it starts (seconds), how fast it grows and its soft edge
    /// (screen heights a second, screen heights); nil: none.
    var ring: (start: CFTimeInterval, speed: Double, soft: Double)?

    static let firstLaunch = Look(source: GlassIntroShader.source, asideAt: GlassIntroShader.asideAt, glowEnd: GlassIntroShader.glowEnd)
    static let signIn = Look(source: SignInIntroShader.source, asideAt: SignInIntroShader.asideAt, glowEnd: SignInIntroShader.glowEnd,
                             ring: SignInIntroShader.ringSpeed > 0
                               ? (SignInIntroShader.ringStart, SignInIntroShader.ringSpeed, SignInIntroShader.ringSoft) : nil)
  }

  /// The look's length: the drop lands at 2.4 s, the desktop is back by 6 s.
  static let duration: CFTimeInterval = 6
  /// When the window shows under the glass, and how long the glass then takes to fade off it.
  private static let revealTime: CFTimeInterval = 5.4
  private static let fadeTime: CFTimeInterval = 0.6
  private static let log = Logger(subsystem: "com.dewbrowser.macos", category: "glass-intro")

  /// Only with animations on (the app's preference and the system's Reduce Motion) and a GPU.
  static var canPlay: Bool {
    AnimationPolicy.app.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      && MTLCreateSystemDefaultDevice() != nil
  }

  private let overlay: IntroWindow
  private let view: MTKView
  private let device: MTLDevice
  private let queue: MTLCommandQueue
  /// The look (`GlassIntroShader`, or the sign-in card's `SignInIntroShader`).
  private let look: Look
  /// Set once the shader has compiled.
  private var pipeline: MTLComputePipelineState?
  /// The shader's (unused here) desktop texture.
  private let blank: MTLTexture
  /// A look with branches' shadows draws them first, once a frame, into `leaves` (`autumnLeaves`), which the main pass
  /// reads: worked out for every pixel they'd cost more than a frame has.
  private var leavesPipeline: MTLComputePipelineState?
  private let leaves: MTLTexture
  private static let leavesSize = (width: 768, height: 542)
  /// What the shader takes at run time: the glass's half size, centre and corner radius, in screen heights from the
  /// screen's centre (y up), how much of the sheet shows, and the clock (seconds since the first frame, on through a
  /// held welcome: what keeps moving while the story waits, as the branches' sway), as in the look's header.
  private var glass: [Float]
  private var onReveal: (() -> Void)?
  private var onDone: (() -> Void)?
  /// Played on its own to its reveal (not cut short: no shader, no frames, a skip).
  private(set) var playedThrough = false
  private var start: CFTimeInterval = 0
  private var frame = 0
  private var revealed = false
  /// Under a window that's already showing (`play(limit:follow:)`): each frame gets the clock and gives the sheet's
  /// opacity and the story's time; at 0 (and the glow behind the window gone) the glass is done.
  private var follow: ((CFTimeInterval) -> Follow)?
  /// When it's cut short if it hasn't ended (`limit` from the first frame on screen, pushed on while a welcome waits).
  private var deadline = CFTimeInterval.infinity
  /// A frame-stepped capture's time (`step(to:)`), instead of the clock.
  private var steppedTime: CFTimeInterval?
  /// How long it may play at most.
  private var limit = duration + 2
  /// Called once, as the screen starts to darken.
  var onAside: (() -> Void)?

  /// Lines the glass up with `window` (sized and placed, not yet shown), its own window at `level`. Nil without Metal:
  /// show the window at once instead. `reveal` shows the window (under the glass); `done` runs once the glass is gone.
  init?(over window: NSWindow, look: Look = .firstLaunch, level: NSWindow.Level = .screenSaver, reveal: @escaping () -> Void,
        done: @escaping () -> Void) {
    guard let screen = window.screen ?? NSScreen.main, let device = MTLCreateSystemDefaultDevice(),
          let queue = device.makeCommandQueue() else { return nil }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
    let leavesDescriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r16Float, width: Self.leavesSize.width, height: Self.leavesSize.height, mipmapped: false)
    leavesDescriptor.usage = [.shaderRead, .shaderWrite]
    leavesDescriptor.storageMode = .private
    guard let blank = device.makeTexture(descriptor: descriptor),
          let leaves = device.makeTexture(descriptor: leavesDescriptor) else { return nil }
    self.leaves = leaves
    self.device = device
    self.queue = queue
    self.blank = blank
    self.look = look
    let s = screen.frame, f = window.frame, h = s.height
    glass = [f.width / 2 / h, f.height / 2 / h, (f.midX - s.midX) / h, (f.midY - s.midY) / h,
             WindowCorners.radius(of: window) / h, 1, 0].map { Float($0) }
    onReveal = reveal
    onDone = done

    overlay = IntroWindow(contentRect: s, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
    // With `screen:`, the content rect counts from that screen's corner: place it in global coordinates.
    overlay.setFrame(s, display: false)
    overlay.animationBehavior = .none
    overlay.level = level
    overlay.isOpaque = false
    overlay.backgroundColor = .clear
    overlay.hasShadow = false
    overlay.isReleasedWhenClosed = false
    overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    view = MTKView(frame: NSRect(origin: .zero, size: s.size), device: device)
    view.colorPixelFormat = .bgra8Unorm
    view.framebufferOnly = false
    view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    view.layer?.isOpaque = false
    view.preferredFramesPerSecond = 120
    // Its clock starts with the first frame on screen, not while the shader compiles.
    view.isPaused = true
    super.init()
    view.delegate = self
    overlay.contentView = view
  }

  /// Compiles the shader (off the main thread, with macOS's Metal compiler), then plays; if it doesn't compile, shows
  /// the window at once.
  func play() {
    Task { @MainActor [weak self, device, source = look.source] in
      var pipeline: MTLComputePipelineState?
      var leavesPipeline: MTLComputePipelineState?
      do {
        (pipeline, leavesPipeline) = try await Self.pipelines(device, source)
      } catch {
        Self.log.error("The glass intro's shader didn't compile: \(String(describing: error), privacy: .public)")
      }
      // Skipped while it compiled: it doesn't come back.
      guard let self, !revealed else { return }
      guard let pipeline else { return reveal(fading: 0) }
      self.pipeline = pipeline
      self.leavesPipeline = leavesPipeline
      // Under a window, that window stays key.
      if follow == nil { overlay.makeKeyAndOrderFront(nil) } else { overlay.orderFrontRegardless() }
      view.isPaused = steppedTime != nil
      Self.log.info("Glass intro: on screen")
      // Presses go nowhere until it ends, taken at the app's event entry before any window or key handling. Following a
      // window (the sign-in card), the card's intro takes them, for as long as it plays (`SignInIntro`).
      if follow == nil {
        (NSApp as? DewApplication)?.takesPress = { [weak self] event in
          self != nil && !(event.type == .keyDown && event.modifierFlags.contains(.command))
        }
      }
      // Never outstay the intro, even if no frames come (an asleep display draws none).
      deadline = CACurrentMediaTime() + limit
      Task { @MainActor [weak self] in
        while let self, !revealed, steppedTime == nil {
          let left = deadline - CACurrentMediaTime()
          if left <= 0 { return reveal(fading: 0) }
          try? await Task.sleep(for: .seconds(min(left, 1)))
        }
      }
    }
  }

  /// What the window it follows gives for each frame: the sheet's opacity, the story's time (the clock, or held while a
  /// welcome waits for a press), and whether it's waiting.
  struct Follow {
    var sheet: Double
    var storyTime: CFTimeInterval
    var holding = false
  }

  /// Plays under the window it lines up with, which is already showing, above the glass (`SignInIntro` raises it): no
  /// reveal, and the window stays key. Each frame, `follow` gets the clock (seconds since the first frame on screen) and
  /// gives the sheet's opacity and the story's time; the glass is done when that's 0 and the glow behind the window has
  /// gone (the look's `glowEnd`), or after `limit` seconds, not counting a wait for a press (while frames come). `done`
  /// runs once it's gone.
  func play(limit: CFTimeInterval, follow: @escaping (CFTimeInterval) -> Follow) {
    self.follow = follow
    self.limit = max(limit, look.glowEnd + 1)
    onReveal = nil
    play()
  }

  /// Frame-stepped captures (`SignInIntroCapture`): the glass at `time`, drawn now rather than on the clock.
  func step(to time: CFTimeInterval) {
    steppedTime = time
    view.isPaused = true
    view.enableSetNeedsDisplay = false
    if pipeline != nil { view.draw() }
  }

  /// Skips it, as a key or a click on the glass does; `fading`: how long the glass (or the glow left of it) takes to go.
  func skip(fading: CFTimeInterval = 0.3) { reveal(fading: fading) }

  /// A compile started at launch (`compileEarly`), for the intro to pick up.
  private static var early: (source: String, device: MTLDevice, task: Task<(MTLComputePipelineState, MTLComputePipelineState?), Error>)?

  /// Starts compiling `look` off the main thread as the app starts, while its browser engine loads (main.swift, on a
  /// launch that may play it): on a first launch macOS has no compiled copy of a new app's shader yet, and building
  /// it took ~0.45 s that the intro waited for, with the screen still untouched.
  static func compileEarly(_ look: Look) {
    guard early == nil, let device = MTLCreateSystemDefaultDevice() else { return }
    let source = look.source
    early = (source, device, Task.detached(priority: .userInitiated) { try await makePipelines(device, source) })
  }

  /// The early compile if it's this one, else a new one (and the early one, of another look, isn't kept).
  private static func pipelines(_ device: MTLDevice, _ source: String) async throws
    -> (MTLComputePipelineState, MTLComputePipelineState?) {
    let early = Self.early
    Self.early = nil
    if let early, early.source == source, early.device === device {
      log.info("Glass intro: compiled at launch")
      return try await early.task.value
    }
    return try await makePipelines(device, source)
  }

  /// The main pass, and the branches' pass if the look has one.
  private nonisolated static func makePipelines(_ device: MTLDevice, _ source: String) async throws
    -> (MTLComputePipelineState, MTLComputePipelineState?) {
    let library = try compileLibrary(device, source)
    guard let function = library.makeFunction(name: "glassIntro") else { throw MTLLibraryError(.functionNotFound) }
    let main = try await device.makeComputePipelineState(function: function)
    guard let leaves = library.makeFunction(name: "autumnLeaves") else { return (main, nil) }
    return (main, try await device.makeComputePipelineState(function: leaves))
  }

  /// The blocking compile (run off the main actor): it throws only without a library, where the async one also throws
  /// on mere compiler warnings, which would turn the intro off on a macOS whose compiler warns.
  private nonisolated static func compileLibrary(_ device: MTLDevice, _ source: String) throws -> MTLLibrary {
    let options = MTLCompileOptions()
    options.mathMode = .fast
    return try device.makeLibrary(source: source, options: options)
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

  func draw(in view: MTKView) {
    let now = CACurrentMediaTime()
    if start == 0 { start = now }
    let clock = steppedTime ?? now - start
    var t = clock
    if t >= look.asideAt, let onAside, steppedTime == nil {
      self.onAside = nil
      onAside()
    }
    if let follow, !revealed {
      // The sheet fades in the shader, so the glow behind the window can stay on after it.
      let given = follow(clock)
      t = given.storyTime
      let sheet = max(0, given.sheet)
      glass[5] = Float(sheet)
      // A wait for a press isn't playing: the limit counts from where the story is.
      if given.holding, deadline.isFinite { deadline = max(deadline, now + limit - t) }
      if sheet <= 0, t >= look.glowEnd, steppedTime == nil { return reveal(fading: 0) }
    } else if follow == nil, t >= Self.revealTime {
      playedThrough = true
      reveal(fading: Self.fadeTime)
    }
    guard let pipeline, let drawable = view.currentDrawable, let cmd = queue.makeCommandBuffer(),
          let encoder = cmd.makeComputeCommandEncoder() else { return }
    let target = drawable.texture
    glass[6] = Float(clock)
    glass.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
    var uniforms = SIMD4<Float>(Float(t), Float(target.width), Float(target.height), Float(frame % 977))
    encoder.setBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
    // The encoder runs its passes in order, so the main pass reads this frame's branches.
    if let leavesPipeline {
      encoder.setComputePipelineState(leavesPipeline)
      encoder.setTexture(leaves, index: 0)
      encoder.dispatchThreadgroups(
        MTLSize(width: (Self.leavesSize.width + 15) / 16, height: (Self.leavesSize.height + 15) / 16, depth: 1),
        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    }
    encoder.setComputePipelineState(pipeline)
    encoder.setTexture(target, index: 0)
    encoder.setTexture(blank, index: 1)
    encoder.setTexture(leaves, index: 2)
    encoder.dispatchThreadgroups(MTLSize(width: (target.width + 15) / 16, height: (target.height + 15) / 16, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    encoder.endEncoding()
    cmd.present(drawable)
    cmd.commit()
    frame += 1
  }

  /// Shows the window under the glass, then fades the glass off it (once).
  private func reveal(fading duration: CFTimeInterval) {
    guard !revealed else { return }
    revealed = true
    // Not as it fades off (the intro may be over already, the desk put back).
    onAside = nil
    // From here presses and clicks reach the window under the fading glass.
    (NSApp as? DewApplication)?.takesPress = nil
    overlay.ignoresMouseEvents = true
    Self.log.info("Glass intro: showing the window")
    onReveal?()
    onReveal = nil
    // A Core Animation fade, which runs on while the window's first layout keeps the main thread busy (a window alpha
    // animation would stall, then the glass would vanish at once).
    if let layer = view.layer {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = layer.opacity
      fade.toValue = 0
      fade.duration = duration
      layer.opacity = 0
      layer.add(fade, forKey: "fade")
    }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(duration))
      self?.finish()
    }
  }

  private func finish() {
    Self.log.info("Glass intro: done")
    view.isPaused = true
    view.delegate = nil
    overlay.orderOut(nil)
    onDone?()
    onDone = nil
  }
}

/// Borderless and above everything, yet able to be the key window, so keys come to the app while it shows.
private final class IntroWindow: NSWindow {
  override var canBecomeKey: Bool { true }
}
