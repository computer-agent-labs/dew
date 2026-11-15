import AppKit
import DewCore

extension UISuites {
  /// The same emoji drawn on its own, unconstrained, on `background` (UIMiniWindowReturnTests.swift; today draws it with
  /// SwiftUI's `Text`, UIMiniWindowReturnTests+SwiftUI.swift): here AppKit's text, the same system font and size, centred
  /// in a canvas 4 × its size.
  @MainActor
  static func emojiInk(_ emoji: String, size: CGFloat, background: NSColor) -> Int? {
    let canvas = NSRect(x: 0, y: 0, width: size * 4, height: size * 4)
    let host = EmojiCanvas(frame: canvas)
    host.wantsLayer = true
    host.layer?.backgroundColor = background.cgColor
    let label = NSTextField(labelWithString: emoji)
    label.font = .systemFont(ofSize: size)
    label.sizeToFit()
    label.frame.origin = NSPoint(x: ((canvas.width - label.frame.width) / 2).rounded(), y: ((canvas.height - label.frame.height) / 2).rounded())
    host.addSubview(label)
    let window = NSWindow(contentRect: canvas, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    guard let image = E2ECapture.viewImage(host) else { return nil }
    return inkPixels(image, scale: CGFloat(image.width) / canvas.width, flipped: host.isFlipped, viewHeight: canvas.height,
                     column: canvas.insetBy(dx: 2, dy: 2), backgroundAt: NSPoint(x: 1, y: 1))?.pixels
  }

  /// Flipped, as SwiftUI's hosting view is.
  private final class EmojiCanvas: NSView {
    override var isFlipped: Bool { true }
  }
}
