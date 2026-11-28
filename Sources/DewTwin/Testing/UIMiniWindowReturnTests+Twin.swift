#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  /// The same emoji drawn on its own, unconstrained, on `background` (UIMiniWindowReturnTests.swift; today draws it with
  /// SwiftUI's `Text`, UIMiniWindowReturnTests+SwiftUI.swift): here AppKit's text drawn in a view, the same system font and
  /// size, centred in a canvas 4 × its size. Not an NSTextField label: a label draws an emoji's ink heavier on a darker
  /// background, so it counted more than SwiftUI's `Text` does (the list's translucent fill reads darker: on 131,120,146 at
  /// 2x, 📖 at 15 pt is 843 px as a label, 788 as `Text`, 789 drawn here and in the twin's row), and the row, drawn whole,
  /// failed the check.
  @MainActor
  static func emojiInk(_ emoji: String, size: CGFloat, background: NSColor) -> Int? {
    let canvas = NSRect(x: 0, y: 0, width: size * 4, height: size * 4)
    let host = EmojiCanvas(frame: canvas)
    host.emoji = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: size)])
    host.background = background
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

  /// Flipped, as SwiftUI's hosting view is: the background, and the emoji centred on whole points.
  private final class EmojiCanvas: NSView {
    var emoji = NSAttributedString()
    var background: NSColor = .clear
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
      background.setFill()
      bounds.fill()
      let size = emoji.size()
      emoji.draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()))
    }
  }
}
