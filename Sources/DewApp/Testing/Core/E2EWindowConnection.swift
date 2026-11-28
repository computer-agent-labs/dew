#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// Test-only: captures of the app's own windows on a window-server connection of their own (SkyLight's
/// `SLSNewConnection` and `SLSHWCaptureWindowList`, private, looked up at run time like `CGWindowListCreateImage`).
/// The screen sampler's default (`E2EScreenSampler.Method.connection`).
///
/// Why not the other ways:
/// - `CGWindowListCreateImage` in the app uses the app's main connection. A capture of our own window holds that
///   connection's lock while it waits for the app's Core Animation transaction, and the main thread's commit waits for
///   the same lock until SkyLight gives up about 0.5 s later: 6–11 of 36 Workspaces sheet openings stalled.
/// - A capture helper (a second Dew process) captures from another process, so every capture is a
///   Screen Recording check: replayd asks tccd each time, one at a time, and the system tccd looks the app up in root's
///   LaunchServices database: about 9–10 ms a capture on the test Macs on 2026-11-23, 35–39 ms on one while that
///   database held 4,123 stale Dew records (nothing prunes it, so it grows back).
///
/// On a connection of its own, a capture neither takes the main connection's lock nor asks for a permission (it's our own
/// window): about 1.4 ms on both test Macs when idle, 2 ms during an animation. Release leaves this file out, with the
/// rest of `Testing/`.
final class E2EWindowConnection: @unchecked Sendable {
  private typealias NewConnection = @convention(c) (Int32, UnsafeMutablePointer<Int32>) -> Int32
  private typealias CaptureWindowList = @convention(c) (Int32, UnsafeMutablePointer<UInt32>, Int32, UInt32) -> Unmanaged<CFArray>?
  private typealias WindowBounds = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32

  /// Made on first use; nil when the SPI is missing or the window server refuses a connection.
  static let shared: E2EWindowConnection? = E2EWindowConnection()

  private let connection: Int32
  private let captureWindowList: CaptureWindowList
  private let windowBounds: WindowBounds

  private init?() {
    func symbol<T>(_ name: String, as _: T.Type) -> T? {
      dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: T.self) }  // RTLD_DEFAULT
    }
    guard let new = symbol("SLSNewConnection", as: NewConnection.self),
          let capture = symbol("SLSHWCaptureWindowList", as: CaptureWindowList.self),
          let bounds = symbol("SLSGetWindowBounds", as: WindowBounds.self) else { return nil }
    var id: Int32 = 0
    guard new(0, &id) == 0, id != 0 else { return nil }
    connection = id
    captureWindowList = capture
    windowBounds = bounds
  }

  /// `region` (window-server coordinates: points, top-left origin of the primary display) of the window `windowID`, as
  /// the window server has it, at the window's nominal resolution (one pixel a point, as `CGWindowListCreateImage`'s
  /// `kCGWindowImageNominalResolution`). Nil when the window is gone, or the region is off it.
  func capture(_ region: CGRect, of windowID: UInt32) -> CGImage? {
    var window = windowID
    var frame = CGRect.zero
    guard windowBounds(connection, windowID, &frame) == 0, frame.width > 0, frame.height > 0 else { return nil }
    // kCGSCaptureIgnoreGlobalClipShape | kCGSCaptureNominalResolution: the window's own pixels, nothing over it. A
    // hidden or minimized window still gives its last image here, where `CGWindowListCreateImage` gives none.
    guard let image = (captureWindowList(connection, &window, 1, 1 << 11 | 1 << 9)?.takeRetainedValue() as? [CGImage])?.first
    else { return nil }
    // The window's image, cut to the region. The window's frame is read at each capture, so the region stays put on
    // screen as `CGWindowListCreateImage`'s did when the window moves or resizes.
    let scale = CGFloat(image.width) / frame.width
    let crop = CGRect(x: (region.minX - frame.minX) * scale, y: (region.minY - frame.minY) * scale,
                      width: region.width * scale, height: region.height * scale).integral
      .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard !crop.isNull, crop.width >= 1, crop.height >= 1 else { return nil }
    return crop.size == CGSize(width: image.width, height: image.height) ? image : image.cropping(to: crop)
  }
}
