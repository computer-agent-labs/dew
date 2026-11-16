import AppKit

/// The tests' name for `WindowServerCapture`, with the captures only they use.
typealias E2ECapture = WindowServerCapture

@MainActor
extension WindowServerCapture {
  static var isAvailable: Bool { createImage != nil }

  /// A capture of the screen (not of one of our windows) without the Screen Recording grant makes macOS put up its
  /// request ("… would like to record this computer's screen"), and on a test Mac an empty Dictation window after it;
  /// both stay up and take the keyboard from the tests that follow (seen in ui/mini-window's ⌥⌘N test,
  /// with the twin or any build the Mac sees as new). So the screen captures ask first, without a prompt, and give no
  /// image when there's no grant: every caller treats them as an optional picture.
  static var screenCaptureGranted: Bool { CGPreflightScreenCaptureAccess() }

  /// Captures what's on `screen` (kCGWindowListOptionOnScreenOnly, best resolution). Without Screen Recording permission
  /// the window server leaves other apps' windows out: the desktop picture, the menu bar and our own windows show. None in
  /// background mode: the screen shows the user's desktop there, not the test's.
  static func screenImage(_ screen: NSScreen) -> CGImage? {
    guard !E2EBackground.enabled, screenCaptureGranted, let fn = createImage, let primary = NSScreen.screens.first else { return nil }
    let frame = screen.frame
    // Window-server coordinates: top-left origin on the primary screen.
    let rect = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    let onScreenOnly: UInt32 = 1 << 0
    let bestResolution: UInt32 = 1 << 3
    return fn(rect, onScreenOnly, 0, bestResolution)?.takeRetainedValue()
  }

  /// Captures what's on screen in `rect` (screen points, AppKit's bottom-left origin): every window, child windows
  /// (tooltips) included. None in background mode (the user's desktop is on screen there).
  static func screenImage(in rect: NSRect) -> CGImage? {
    guard !E2EBackground.enabled, screenCaptureGranted, let fn = createImage, let primary = NSScreen.screens.first else { return nil }
    let onScreenOnly: UInt32 = 1 << 0
    let bestResolution: UInt32 = 1 << 3
    let flipped = CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    return fn(flipped, onScreenOnly, 0, bestResolution)?.takeRetainedValue()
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

extension WindowServerCapture.Pixel: CustomStringConvertible {
  var description: String { String(format: "#%02x%02x%02x/%d", r, g, b, a) }
  func close(to other: Self, tolerance: Int = 12) -> Bool {
    abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
  }
  init(hex: String) {
    let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    let v = Int(s, radix: 16) ?? 0
    self.init(r: (v >> 16) & 0xff, g: (v >> 8) & 0xff, b: v & 0xff)
  }
}

@MainActor
extension WindowServerCapture {
  private typealias CreateImageFromArrayFn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?

  /// The windows `ids` (front to back) alone, composed as they are on screen (`CGWindowListCreateImageFromArray`, best resolution, their
  /// frames' union). Another app's window needs Screen Recording, and on macOS 26 its "bypass the system private window
  /// picker" allowed. None in background mode.
  static func windowsImage(_ ids: [CGWindowID]) -> CGImage? {
    guard !E2EBackground.enabled, !ids.isEmpty,
          let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }  // RTLD_DEFAULT
    let fn = unsafeBitCast(sym, to: CreateImageFromArrayFn.self)
    // A CFArray of the ids themselves (not objects), as the window server takes them.
    var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
    guard let array = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
    let bestResolution: UInt32 = 1 << 3
    return fn(.null, array, bestResolution)?.takeRetainedValue()
  }
}
