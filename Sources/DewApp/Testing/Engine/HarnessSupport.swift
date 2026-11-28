#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// In-process capture of our own windows. CGWindowListCreateImage is unavailable in the macOS 15 SDK but
/// still exported; capturing our own windows needs no Screen Recording permission. Web content is only
/// included when Chromium runs with --in-process-gpu (GPU-process layers are not captured otherwise).
@MainActor
enum WindowCapture {
  private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  private static let fn: CreateImage? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    return unsafeBitCast(sym, to: CreateImage.self)
  }()

  /// This app's visible windows alone, composed as the window server shows them (each at the window server's own alpha),
  /// over `window`'s frame: what a person would see of them there, with no other app's windows (a shared test Mac).
  static func captureOwnWindows(over window: NSWindow) -> CGImage? {
    typealias FromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray"),
          let primary = NSScreen.screens.first else { return nil }
    let ids = NSApp.orderedWindows.filter { $0.isVisible && $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) }
    var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
    guard !values.isEmpty, let array = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
    // Global display coordinates: top-left origin of the primary display.
    let f = window.frame
    let rect = CGRect(x: f.minX, y: primary.frame.maxY - f.maxY, width: f.width, height: f.height)
    return unsafeBitCast(sym, to: FromArray.self)(rect, array, 1)?.takeRetainedValue()  // kCGWindowImageBoundsIgnoreFraming
  }

  static func capture(_ window: NSWindow) -> CGImage? {
    guard let fn else { return nil }
    // kCGWindowListOptionIncludingWindow = 1<<3, kCGWindowImageBoundsIgnoreFraming = 1
    return fn(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue()
  }

  private typealias CreateImageFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
  private static let fromArray: CreateImageFromArray? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    return unsafeBitCast(sym, to: CreateImageFromArray.self)
  }()

  /// `window` with its visible child windows and `over` on top (Chromium's dropdowns, bubbles and dialogs are windows
  /// of their own), as they are composed on screen: the union of their frames.
  static func captureWithChildren(_ window: NSWindow, over: [NSWindow] = []) -> CGImage? {
    guard let fromArray else { return capture(window) }
    func tree(_ w: NSWindow) -> [NSWindow] { [w] + (w.childWindows ?? []).filter(\.isVisible).flatMap(tree) }
    var windows = tree(window)
    for w in over where !windows.contains(where: { $0 === w }) { windows.append(w) }
    // Front to back: the last ones over the first.
    var ids = windows.reversed().map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
    guard let array = CFArrayCreate(nil, &ids, ids.count, nil) else { return nil }
    // kCGWindowImageBoundsIgnoreFraming = 1, kCGWindowImageBestResolution = 1 << 3
    return fromArray(.null, array, 1 | (1 << 3))?.takeRetainedValue()
  }

  @discardableResult
  static func write(_ image: CGImage?, to url: URL) -> Bool {
    guard let image else { return false }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? data.write(to: url)) != nil
  }

  /// sRGB colour of the pixel at a point in window coordinates (bottom-left origin).
  static func pixel(_ image: CGImage, in window: NSWindow, at point: NSPoint) -> NSColor? {
    let scale = CGFloat(image.width) / window.frame.width
    let x = Int(point.x * scale)
    let y = Int((window.frame.height - point.y) * scale)
    guard x >= 0, y >= 0, x < image.width, y < image.height else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
  }
}

/// Synthetic input through the real AppKit path. `post` goes through the event queue (local monitors see
/// it); `send` dispatches directly.
@MainActor
enum SyntheticInput {
  static func mouse(_ type: NSEvent.EventType, at p: NSPoint, in window: NSWindow, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = [], post: Bool = false) {
    guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount,
                                     pressure: type == .leftMouseDown || type == .rightMouseDown ? 1 : 0) else { return }
    E2EVirtualPointer.track(e)
    if post { NSApp.postEvent(e, atStart: false) } else { NSApp.sendEvent(e) }
  }

  static func click(at p: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) {
    mouse(.leftMouseDown, at: p, in: window, modifiers: modifiers)
    mouse(.leftMouseUp, at: p, in: window, modifiers: modifiers)
  }

  static func key(_ chars: String, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode) else { continue }
      NSApp.sendEvent(e)
    }
  }

  static func type(_ text: String, in window: NSWindow) {
    for ch in text { key(String(ch), in: window) }
  }
}

/// Polling helper for async self-tests.
@MainActor
func waitUntil(_ timeout: TimeInterval, interval: TimeInterval = 0.02, _ condition: () -> Bool) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if condition() { return true }
    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
  }
  return condition()
}

@MainActor
func sleepSeconds(_ s: TimeInterval) async {
  try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

/// Counts the app's activations from `start()` until `stop()` (whether something brought Dew forward).
@MainActor
final class ActivationWatch {
  /// SELFTEST_WEBSTORE_FRONT=1: watch with Dew in front (it should stay there) instead of behind.
  let inFront = ProcessInfo.processInfo.environment["SELFTEST_WEBSTORE_FRONT"] == "1"
  /// Whether the app was active once the watch started.
  private(set) var wasActive = false
  private(set) var activations = 0
  /// Whether the app was active when the watch stopped (before `stop()` puts it back in front).
  private(set) var activeAtEnd = false
  private var observer: NSObjectProtocol?
  private var restoreActive = false

  /// Puts Dew where the watch wants it first: behind another app (the Finder given the front, `putBehind`), or in front.
  /// `stop()` puts it back.
  static func start() async -> ActivationWatch {
    let watch = ActivationWatch()
    let startedActive = NSApp.isActive
    if watch.inFront {
      if !NSApp.isActive {
        NSApp.activate(ignoringOtherApps: true)
        _ = await waitUntil(3) { NSApp.isActive }
      }
    } else if NSApp.isActive {
      await putBehind()
    }
    watch.restoreActive = startedActive && !NSApp.isActive
    watch.wasActive = NSApp.isActive
    watch.observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak watch] _ in
      MainActor.assumeIsolated { watch?.activations += 1 }
    }
    return watch
  }

  /// Puts Dew behind another app: the Finder, given the front, rather than whichever app macOS picks next after a plain
  /// deactivate (on a test Mac that can be another run's Dew, which quits and hands the front straight back); a plain
  /// deactivate when `waiting` seconds of that leave Dew active. Returns once Dew is inactive or about 3 s after the
  /// deactivate; callers check `NSApp.isActive`.
  static func putBehind(waiting: TimeInterval = 3) async {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
    _ = await waitUntil(waiting) { !NSApp.isActive }
    if NSApp.isActive {
      NSApp.deactivate()
      _ = await waitUntil(3) { !NSApp.isActive }
    }
    guard !NSApp.isActive else { return }
    behindFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
    behindObserver = behindObserver ?? NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { behindFront = nil }
    }
  }

  /// Dew is behind because `putBehind()` put it there, with the app it gave the front to still in front, and hasn't been
  /// in front since: a foreground run's own doing, not the user taking the front. `E2EInput.hover` moves the real pointer
  /// then too (an inactive app's hover follows the real pointer: its tracking areas, `mouseLocationOutsideOfEventStream`),
  /// as it never does once someone else took it.
  static var isBehindOnPurpose: Bool {
    behindFront != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == behindFront
  }
  /// The app in front once `putBehind()` put Dew behind; nil once Dew was in front again.
  private static var behindFront: pid_t?
  private static var behindObserver: NSObjectProtocol?

  /// Puts Dew back in front after `putBehind()`: `activate(ignoringOtherApps:)`, since a plain `activate()` asks the app
  /// in front to yield and the Finder given the front may not; waits up to 3 s until Dew is active.
  static func bringForward() async {
    guard !NSApp.isActive else { return }
    NSApp.activate(ignoringOtherApps: true)
    _ = await waitUntil(3) { NSApp.isActive }
  }

  private init() {}

  func stop() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    if observer != nil { activeAtEnd = NSApp.isActive }
    observer = nil
    if restoreActive {  // a foreground run: Dew goes back in front for the tests after
      restoreActive = false
      NSApp.activate(ignoringOtherApps: true)
    }
  }
}
