#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// The tests' name for `WindowServerCapture`, with the captures only they use.
typealias E2ECapture = WindowServerCapture

@MainActor
extension WindowServerCapture {
  static var isAvailable: Bool { createImage != nil }

  /// Captures of the screen (not of one of our windows) are off unless a run asks for them with the launch argument
  /// `--e2e-screen-capture` (`scripts/run-e2e.sh --screen-capture`, or `DEW_E2E_SCREEN_CAPTURE=1` in run-e2e.sh's
  /// environment), and need the Screen Recording grant even then. `DEW_E2E_SCREEN_CAPTURE=1` in the app's own environment
  /// (`DEW_E2E_APP_ENV`) turns them on too. Every caller treats them as an optional picture.
  /// Why (a test Mac, 2026-11-16): without the grant macOS puts up its Screen Recording request; with it,
  /// macOS 27 asks a person to let the app "bypass the system private window picker" for a whole-screen capture through
  /// this API, and nothing but a click answers that. Either window stays up and takes the keyboard from the tests that
  /// follow. A capture of our own window by its id (`windowImage`) raises neither and is never gated: test 43's emoji
  /// check measures from it. The same holds for every capture that can take in more than our own windows: a screen
  /// region without a window id (`E2EFrameBurst`, the folder drop-in's clip: it raised the prompt in ui/folders,
  /// 2026-11-16) and other apps' windows (`windowsImage`).
  static var screenCaptureAllowed: Bool { screenCaptureSkipReason == nil }

  /// The run asked for screen captures: `--e2e-screen-capture`, or `DEW_E2E_SCREEN_CAPTURE=1` in the app's environment.
  static var screenCaptureRequested: Bool {
    ProcessInfo.processInfo.arguments.contains("--e2e-screen-capture")
      || ProcessInfo.processInfo.environment["DEW_E2E_SCREEN_CAPTURE"] == "1"
  }

  /// How a run turns screen captures on, for messages.
  static let screenCaptureOptIn = "--e2e-screen-capture (run-e2e.sh --screen-capture)"

  /// Why a screen capture is skipped (for the log), or nil when it runs.
  static var screenCaptureSkipReason: String? {
    guard screenCaptureRequested else { return "screen captures are off (\(screenCaptureOptIn) turns them on)" }
    return CGPreflightScreenCaptureAccess() ? nil : "no Screen Recording grant"
  }

  /// Our own window as AppKit draws it, in-process (`cacheDisplay` of its frame view): the whole window at its backing
  /// scale, top-left origin, like `windowImage`. No window server, so no grant and no macOS prompt, ever. It holds the
  /// native views; it misses what the GPU composites: web pages, glass, hosted layers.
  static func drawnWindowImage(_ window: NSWindow) -> CGImage? {
    guard let frameView = window.contentView?.superview ?? window.contentView else { return nil }
    frameView.layoutSubtreeIfNeeded()
    return viewImage(frameView)
  }

  /// Captures what's on `screen` (kCGWindowListOptionOnScreenOnly, best resolution). Without Screen Recording permission
  /// the window server leaves other apps' windows out: the desktop picture, the menu bar and our own windows show. None in
  /// background mode: the screen shows the user's desktop there, not the test's.
  static func screenImage(_ screen: NSScreen) -> CGImage? {
    guard !E2EBackground.enabled, screenCaptureAllowed, let fn = createImage, let primary = NSScreen.screens.first else { return nil }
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
    guard !E2EBackground.enabled, screenCaptureAllowed, let fn = createImage, let primary = NSScreen.screens.first else { return nil }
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
  // Public as its protocol's requirement is: the harness is a module of its own in Debug (an app's module doesn't ask).
  public var description: String { String(format: "#%02x%02x%02x/%d", r, g, b, a) }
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
  /// picker" allowed. None in background mode, or unless the run asks for screen captures (`screenCaptureAllowed`).
  static func windowsImage(_ ids: [CGWindowID]) -> CGImage? {
    guard !E2EBackground.enabled, !ids.isEmpty, screenCaptureAllowed,
          let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }  // RTLD_DEFAULT
    let fn = unsafeBitCast(sym, to: CreateImageFromArrayFn.self)
    // A CFArray of the ids themselves (not objects), as the window server takes them.
    var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
    guard let array = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
    let bestResolution: UInt32 = 1 << 3
    return fn(.null, array, bestResolution)?.takeRetainedValue()
  }
}
