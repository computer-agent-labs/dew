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

  static func capture(_ window: NSWindow) -> CGImage? {
    guard let fn else { return nil }
    // kCGWindowListOptionIncludingWindow = 1<<3, kCGWindowImageBoundsIgnoreFraming = 1
    return fn(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue()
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
