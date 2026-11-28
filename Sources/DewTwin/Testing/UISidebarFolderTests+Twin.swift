#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The twin's side of UISidebarFolderTests (today's is UISidebarFolderTests+SwiftUI.swift): the peek's names and room, and
// an emoji drawn whole, without SwiftUI.
extension UISuites {
  /// The name the peek shows for a page (`TwinFolderPeekList.title`, today's `FolderPeekView.title`).
  @MainActor
  static func peekTitle(of page: BrowserTab) -> String { TwinFolderPeekList.title(of: page) }

  /// The peek's room around its bubble for the shadow (`TwinPeekBubble.margin`).
  @MainActor
  static var peekMargin: CGFloat { TwinPeekBubble.margin }

  /// The ink size of `emoji` at `size` pt drawn in a window with room all around it, on `background` (today's draws a
  /// SwiftUI `Text` of the system font at that size, centred; this draws the same string the same way in AppKit).
  @MainActor
  static func wholeEmojiInkSize(_ emoji: String, size: CGFloat, background: E2ECapture.Pixel) -> CGSize? {
    let canvas = CGSize(width: size + 30, height: size + 30)
    let color = NSColor(srgbRed: CGFloat(background.r) / 255, green: CGFloat(background.g) / 255, blue: CGFloat(background.b) / 255, alpha: 1)
    let host = EmojiCanvas(frame: CGRect(origin: .zero, size: canvas))
    host.text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: size)])
    host.background = color
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: canvas), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let image = rep.cgImage else { return nil }
    let repScale = CGFloat(rep.pixelsWide) / canvas.width
    return inkSize(image, area: CGRect(origin: .zero, size: canvas), scale: repScale, background: background)
  }

  private final class EmojiCanvas: NSView {
    var text = NSAttributedString()
    var background = NSColor.clear
    override func draw(_ dirtyRect: NSRect) {
      background.setFill()
      bounds.fill()
      let size = text.size()
      text.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
  }
}
