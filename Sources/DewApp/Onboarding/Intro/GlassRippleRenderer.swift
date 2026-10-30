import AppKit
import Metal
import QuartzCore
import DewCore

/// Draws the glass ripple (`GlassRippleShader`, `GlassRippleParameters`) live: one sample per pixel at the screen's full
/// resolution, as the study's `--live --overlay` did, into a transparent overlay over the real desktop. Nothing reads the
/// screen: the desktop shows darkened through the window, and the sheet is opaque.
@MainActor
final class GlassRippleRenderer {
  let device: any MTLDevice
  private let queue: any MTLCommandQueue
  /// The study's desktop screenshot's place (1 × 1): the overlay never reads it.
  private let desktop: any MTLTexture
  private var pipeline: (any MTLComputePipelineState)?
  /// Each frame's wait for a drawable and its GPU time (seconds), for the intro's log.
  private(set) var drawableWaits: [Double] = []
  private(set) var gpuTimes: [Double] = []

  /// Nil without a GPU.
  init?() {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
          let desktop = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false))
    else { return nil }
    self.device = device
    self.queue = queue
    self.desktop = desktop
  }

  /// The shader with its parameter list.
  static var source: String {
    GlassRippleParameters.defaults.enumerated().map { "#define P_\($0.element.name) \($0.offset)" }.joined(separator: "\n")
      + "\n" + GlassRippleShader.source
  }

  /// Compiles the shader off the main thread (the Metal toolchain isn't needed: the OS compiles it).
  func compile(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
    let device = Unchecked(device)
    let source = Self.source
    DispatchQueue.global(qos: .userInteractive).async {
      let options = MTLCompileOptions()
      options.mathMode = .fast
      let pipeline = try? device.value.makeLibrary(source: source, options: options).makeFunction(name: "glassIntro")
        .flatMap { try device.value.makeComputePipelineState(function: $0) }
      let result = Unchecked(pipeline)
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self.pipeline = result.value
          done(result.value != nil)
        }
      }
    }
  }

  /// One frame at `time` (seconds since the ripple's start) into `layer`'s next drawable.
  func draw(into layer: CAMetalLayer, time: Double, parameters: [Float], frame: Int) {
    let asked = CACurrentMediaTime()
    guard let pipeline, let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer(),
          let encoder = commands.makeComputeCommandEncoder() else { return }
    drawableWaits.append(CACurrentMediaTime() - asked)
    let target = drawable.texture
    encoder.setComputePipelineState(pipeline)
    encoder.setTexture(target, index: 0)
    encoder.setTexture(desktop, index: 1)
    parameters.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
    var info = SIMD4<Float>(Float(time), Float(target.width), Float(target.height), Float(frame % 977))
    encoder.setBytes(&info, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
    encoder.dispatchThreadgroups(MTLSize(width: (target.width + 15) / 16, height: (target.height + 15) / 16, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    encoder.endEncoding()
    commands.present(drawable)
    commands.addCompletedHandler { [weak self] done in
      let time = done.gpuEndTime - done.gpuStartTime
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.gpuTimes.append(time) } }
    }
    commands.commit()
  }
}

/// The Metal objects handed back from the compile's thread.
private struct Unchecked<Value>: @unchecked Sendable {
  let value: Value
  init(_ value: Value) { self.value = value }
}

/// The ripple's window: borderless and transparent, the whole of the card's screen (menu bar and Dock too), just under
/// the card (`SignInIntro` raises both above the desktop's other windows for the intro). Clicks on it reach the app, so
/// they skip the intro.
@MainActor
final class GlassRippleOverlay {
  let window: NSWindow
  let layer = CAMetalLayer()

  init(screen: NSScreen, device: any MTLDevice) {
    window = NSWindow(contentRect: NSRect(origin: .zero, size: screen.frame.size), styleMask: .borderless, backing: .buffered,
                      defer: false, screen: screen)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    window.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
    layer.device = device
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = false
    layer.isOpaque = false
    layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    layer.contentsScale = screen.backingScaleFactor
    layer.drawableSize = CGSize(width: screen.frame.width * screen.backingScaleFactor,
                                height: screen.frame.height * screen.backingScaleFactor)
    let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
    view.layer = layer
    view.wantsLayer = true
    window.contentView = view
    window.setFrame(screen.frame, display: false)
  }

  /// In front at `level`, under the card.
  func show(level: NSWindow.Level) {
    window.level = level
    window.orderFrontRegardless()
  }

  func close() {
    window.orderOut(nil)
    window.close()
  }
}
