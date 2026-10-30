import AppKit
import Metal
import MetalKit
import os
import DewCore

/// First launch, before the onboarding window shows: over the desktop, which dims, the app's glass sheet comes up
/// exactly where the window is about to open; a sunrise lights it from below and a drop's ring clears the dew on it;
/// then the dimming lifts and the window takes the glass's place.
/// `GlassIntroShader` draws it into a transparent window above everything, whose alpha darkens the real desktop (no
/// screenshot or screen-recording permission). Any key (but ⌘ shortcuts) or mouse button skips it.
///
/// Signed out, the sign-in card plays it instead (`SignInIntro`, `play(limit:follow:)`, the look `SignInIntroShader`): the
/// card shows at once above the glass and builds on it, on the glass's clock.
@MainActor
final class GlassIntro: NSObject, MTKViewDelegate {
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
  /// The look's Metal source (`GlassIntroShader`, or the sign-in card's `SignInIntroShader`).
  private let source: String
  /// Set once the shader has compiled.
  private var pipeline: MTLComputePipelineState?
  /// The shader's (unused here) desktop texture.
  private let blank: MTLTexture
  /// What the shader takes at run time: the glass's half size, centre and corner radius, in screen heights from the
  /// screen's centre (y up), as in `GlassIntroShader`'s header.
  private let glass: [Float]
  private var onReveal: (() -> Void)?
  private var onDone: (() -> Void)?
  private var start: CFTimeInterval = 0
  private var frame = 0
  private var revealed = false
  /// Under a window that's already showing (`play(limit:follow:)`): each frame gets the clock and gives the glass's
  /// opacity; at 0 the glass is done.
  private var follow: ((CFTimeInterval) -> Double)?
  /// A frame-stepped capture's time (`step(to:)`), instead of the clock.
  private var steppedTime: CFTimeInterval?
  /// How long it may play at most.
  private var limit = duration + 2

  /// Lines the glass up with `window` (sized and placed, not yet shown). Nil without Metal: show the window at once
  /// instead. `reveal` shows the window (under the glass); `done` runs once the glass is gone.
  init?(over window: NSWindow, shader: String = GlassIntroShader.source, reveal: @escaping () -> Void,
        done: @escaping () -> Void) {
    guard let screen = window.screen ?? NSScreen.main, let device = MTLCreateSystemDefaultDevice(),
          let queue = device.makeCommandQueue() else { return nil }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
    guard let blank = device.makeTexture(descriptor: descriptor) else { return nil }
    self.device = device
    self.queue = queue
    self.blank = blank
    source = shader
    let s = screen.frame, f = window.frame, h = s.height
    glass = [f.width / 2 / h, f.height / 2 / h, (f.midX - s.midX) / h, (f.midY - s.midY) / h,
             WindowCorners.radius(of: window) / h].map { Float($0) }
    onReveal = reveal
    onDone = done

    overlay = IntroWindow(contentRect: s, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
    // With `screen:`, the content rect counts from that screen's corner: place it in global coordinates.
    overlay.setFrame(s, display: false)
    overlay.animationBehavior = .none
    overlay.level = .screenSaver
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
    Task { @MainActor [weak self, device, source] in
      var pipeline: MTLComputePipelineState?
      do {
        pipeline = try await Self.makePipeline(device, source)
      } catch {
        Self.log.error("The glass intro's shader didn't compile: \(String(describing: error), privacy: .public)")
      }
      guard let self else { return }
      guard let pipeline else { return reveal(fading: 0) }
      self.pipeline = pipeline
      // Under a window, that window stays key.
      if follow == nil { overlay.makeKeyAndOrderFront(nil) } else { overlay.orderFrontRegardless() }
      view.isPaused = steppedTime != nil
      Self.log.info("Glass intro: on screen (app active: \(NSApp.isActive, privacy: .public))")
      // At the app's event entry, before any window: while the app isn't frontmost, a window takes a click only as the
      // one that brings the app forward. Following a window (the sign-in card), the card's intro skips them both
      // (`SignInIntro`, `DewApplication.interceptsEvent`).
      if follow == nil {
        (NSApp as? DewApplication)?.takesPress = { [weak self] event in
          guard let self, !(event.type == .keyDown && event.modifierFlags.contains(.command)) else { return false }
          Self.log.info("Glass intro: skipped (event type \(event.type.rawValue, privacy: .public))")
          reveal(fading: 0.3)
          return true
        }
      }
      // Never outstay the intro, even if no frames come (an asleep display draws none).
      Task { @MainActor [weak self, limit] in
        try? await Task.sleep(for: .seconds(limit))
        if self?.steppedTime == nil { self?.reveal(fading: 0) }
      }
    }
  }

  /// Plays under the window it lines up with, which is already showing, above the glass (`SignInIntro` raises it): no
  /// reveal, and the window stays key. Each frame, `follow` gets the clock (seconds since the first frame on screen) and
  /// gives the glass's opacity; the glass is done when that's 0, or after `limit` seconds. `done` runs once it's gone.
  func play(limit: CFTimeInterval, follow: @escaping (CFTimeInterval) -> Double) {
    self.follow = follow
    self.limit = limit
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

  /// Skips it, as a key or a click on the glass does.
  func skip() { reveal(fading: 0.3) }

  private nonisolated static func makePipeline(_ device: MTLDevice, _ source: String) async throws -> MTLComputePipelineState {
    let library = try compileLibrary(device, source)
    guard let function = library.makeFunction(name: "glassIntro") else { throw MTLLibraryError(.functionNotFound) }
    return try await device.makeComputePipelineState(function: function)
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
    let t = steppedTime ?? now - start
    if let follow, !revealed {
      let opacity = follow(t)
      view.layer?.opacity = Float(opacity)
      if opacity <= 0, steppedTime == nil { return reveal(fading: 0) }
    } else if follow == nil, t >= Self.revealTime {
      reveal(fading: Self.fadeTime)
    }
    guard let pipeline, let drawable = view.currentDrawable, let cmd = queue.makeCommandBuffer(),
          let encoder = cmd.makeComputeCommandEncoder() else { return }
    let target = drawable.texture
    encoder.setComputePipelineState(pipeline)
    encoder.setTexture(target, index: 0)
    encoder.setTexture(blank, index: 1)
    glass.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
    var uniforms = SIMD4<Float>(Float(t), Float(target.width), Float(target.height), Float(frame % 977))
    encoder.setBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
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
