#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// UISidebarFolderTests' SwiftUI side: kept apart so the AppKit twin runs the suite with its own
// (Sources/DewTwin/Testing/UISidebarFolderTests+Twin.swift).
extension UISuites {
  /// The name the peek shows for a page (`FolderPeekView.title`).
  @MainActor
  static func peekTitle(of page: BrowserTab) -> String { FolderPeekView.title(of: page) }

  /// The peek's room around its bubble for the shadow (`FolderPeekBubble.margin`).
  @MainActor
  static var peekMargin: CGFloat { FolderPeekBubble.margin }

  /// The ink size of `emoji` at `size` pt drawn in a window with room all around it, on `background`.
  @MainActor
  static func wholeEmojiInkSize(_ emoji: String, size: CGFloat, background: E2ECapture.Pixel) -> CGSize? {
    let canvas = CGSize(width: size + 30, height: size + 30)
    let color = Color(.sRGB, red: Double(background.r) / 255, green: Double(background.g) / 255, blue: Double(background.b) / 255)
    let host = NSHostingView(rootView: Text(verbatim: emoji).font(.system(size: size)).frame(width: canvas.width, height: canvas.height)
      .background(color))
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
}

// Today's side of UINowPlayingTests' opening check (the AppKit app's is UINowPlayingTests+Twin.swift), here with the
// sidebar's other SwiftUI-only test helpers: the grown player card's title row is a SwiftUI view with no layer of its own
// to read. The motion's captured frames show it.
extension UISuites {
  static let nowPlayingTitleSampled = false

  @MainActor
  static func nowPlayingTitleShown(in window: NSWindow) -> (offFromTop: CGFloat, opacity: CGFloat, overRow: CGFloat, showing: CGFloat)? { nil }
}
