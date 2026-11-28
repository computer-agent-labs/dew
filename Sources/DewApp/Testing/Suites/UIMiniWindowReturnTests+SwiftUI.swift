#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

extension UISuites {
  /// The same emoji drawn on its own, unconstrained, on `background`.
  @MainActor
  static func emojiInk(_ emoji: String, size: CGFloat, background: NSColor) -> Int? {
    let canvas = NSRect(x: 0, y: 0, width: size * 4, height: size * 4)
    let host = NSHostingView(rootView: Text(emoji).font(.system(size: size)).frame(width: canvas.width, height: canvas.height)
      .background(Color(nsColor: background)))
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
}
