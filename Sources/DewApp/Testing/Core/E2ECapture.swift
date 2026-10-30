import AppKit
import ImageIO
import UniformTypeIdentifiers

/// In-process window capture without Screen Recording permission (our own windows only).
/// `CGWindowListCreateImage` is unavailable to Swift in the macOS 15 SDK, so it is resolved with dlsym.
/// Web content only appears when Chromium's GPU runs in-process (`--in-process-gpu`).
@MainActor
enum E2ECapture {
  private typealias CreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  private static let createImage: CreateImageFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil } // RTLD_DEFAULT
    return unsafeBitCast(sym, to: CreateImageFn.self)
  }()

  static var isAvailable: Bool { createImage != nil }

  /// Captures a single window (kCGWindowListOptionIncludingWindow, best resolution); `framing` keeps the window
  /// server's shadow and border around it.
  static func windowImage(_ window: NSWindow, framing: Bool = false) -> CGImage? {
    guard let fn = createImage, window.windowNumber > 0 else { return nil }
    let includingWindow: UInt32 = 1 << 3
    let boundsIgnoreFraming: UInt32 = framing ? 0 : 1 << 0
    let bestResolution: UInt32 = 1 << 3
    return fn(.null, includingWindow, UInt32(window.windowNumber), boundsIgnoreFraming | bestResolution)?.takeRetainedValue()
  }

  /// Captures what's on `screen` (kCGWindowListOptionOnScreenOnly, best resolution). Without Screen Recording permission
  /// the window server leaves other apps' windows out: the desktop picture, the menu bar and our own windows show. None in
  /// background mode: the screen shows the user's desktop there, not the test's.
  static func screenImage(_ screen: NSScreen) -> CGImage? {
    guard !E2EBackground.enabled, let fn = createImage, let primary = NSScreen.screens.first else { return nil }
    let frame = screen.frame
    // Window-server coordinates: top-left origin on the primary screen.
    let rect = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    let onScreenOnly: UInt32 = 1 << 0
    let bestResolution: UInt32 = 1 << 3
    return fn(rect, onScreenOnly, 0, bestResolution)?.takeRetainedValue()
  }

  /// Captures what's on screen in `rect` (screen points, AppKit's bottom-left origin): every window, child windows
  /// (tooltips) included. None in background mode (the desktop is in use there).
  static func screenImage(in rect: NSRect) -> CGImage? {
    guard !E2EBackground.enabled, let fn = createImage, let primary = NSScreen.screens.first else { return nil }
    let onScreenOnly: UInt32 = 1 << 0
    let bestResolution: UInt32 = 1 << 3
    let flipped = CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    return fn(flipped, onScreenOnly, 0, bestResolution)?.takeRetainedValue()
  }

  static func pngData(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest) ? data as Data : nil
  }

  struct Pixel: Equatable, CustomStringConvertible, Sendable {
    var r: Int, g: Int, b: Int, a: Int
    var description: String { String(format: "#%02x%02x%02x/%d", r, g, b, a) }
    func close(to other: Pixel, tolerance: Int = 12) -> Bool {
      abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
    }
    init(r: Int, g: Int, b: Int, a: Int = 255) { self.r = r; self.g = g; self.b = b; self.a = a }
    init(hex: String) {
      let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
      let v = Int(s, radix: 16) ?? 0
      self.init(r: (v >> 16) & 0xff, g: (v >> 8) & 0xff, b: v & 0xff)
    }
  }

  /// Reads one pixel. `point` is in window points from the TOP-LEFT of the captured image; `scale` = backing scale.
  static func pixel(_ image: CGImage, atTopLeftPoint point: CGPoint, scale: CGFloat) -> Pixel? {
    let x = Int((point.x * scale).rounded(.down)), y = Int((point.y * scale).rounded(.down))
    guard x >= 0, y >= 0, x < image.width, y < image.height, let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
    var buf = [UInt8](repeating: 0, count: 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return Pixel(r: Int(buf[0]), g: Int(buf[1]), b: Int(buf[2]), a: Int(buf[3]))
  }

  /// Pixel at the centre of `view`'s rect `rectInView` (view coordinates), from a capture of the view's window.
  static func pixel(in view: NSView, at pointInView: NSPoint, image: CGImage? = nil) -> Pixel? {
    guard let window = view.window, let img = image ?? windowImage(window) else { return nil }
    let inWindow = view.convert(pointInView, to: nil)
    // Captured image covers the window frame (including title bar); convert to top-left origin.
    let frameHeight = window.frame.height
    let topLeft = CGPoint(x: inWindow.x, y: frameHeight - inWindow.y)
    let scale = CGFloat(img.width) / window.frame.width
    return pixel(img, atTopLeftPoint: topLeft, scale: scale)
  }

  /// Fallback render of an AppKit view hierarchy (no GPU layers; useful for native UI only).
  static func viewImage(_ view: NSView) -> CGImage? {
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep.cgImage
  }
}
