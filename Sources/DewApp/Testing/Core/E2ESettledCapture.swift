#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// The pixel stills, settled (an A/A run, 19 Nov 2026): two captures from one commit differed in 139 of
/// 1180 stills, most of them a fade, a list or a key cap caught mid-way, or the text caret's blink. A still is taken
/// once two grabs 0.1 s apart are byte for byte the same (at most `limit` seconds; the last grab otherwise, logged by
/// the caller's name), with every text insertion indicator in the window hidden while it's grabbed. Motion frames (a
/// name with `fNN` or `motion` in it) are grabbed once, as they were: settling would move them on. Test code only.
@MainActor
enum E2ESettledCapture {
  static let limit: TimeInterval = 2
  static let step: TimeInterval = 0.1

  /// Whether `name` is a motion frame, grabbed once (`…/f03-light`, `…/motion-open/…`).
  static func isMotionFrame(_ name: String) -> Bool {
    name.range(of: #"(^|[-/])f\d\d([-/.]|$)"#, options: .regularExpression) != nil || name.contains("motion")
  }

  /// `window`'s pixels once they stop changing (see the type), or a single grab for a motion frame. `settled` says which.
  static func image(_ window: NSWindow, name: String) -> (image: CGImage?, settled: Bool) {
    PixelScreen.grabbed(window, name)   // a 2x test's grab is at 2x
    if isMotionFrame(name) { return (E2ECapture.windowImage(window), true) }
    recomposite(window)
    let carets = hideCarets(in: window)
    defer { restore(carets) }
    var last = E2ECapture.windowImage(window)
    let start = Date()
    while Date().timeIntervalSince(start) < limit {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: step))
      let next = E2ECapture.windowImage(window)
      if let a = last, let b = next, same(a, b) { return (b, true) }
      last = next
    }
    return (last, false)
  }

  /// A window in the background (a background run's, on its hidden desktop) isn't always composited again after its
  /// last change: the window server can hand back an older frame of it for seconds (a modal's dim barely begun, its fade
  /// long over in the app), and two equal grabs of that frame look settled. A change to the window's layers has it
  /// composited as it is now: a clear sublayer added and taken away again.
  static func recomposite(_ window: NSWindow) {
    guard let root = window.contentView?.superview?.layer else { return }
    let touch = CALayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    root.addSublayer(touch)
    CATransaction.commit()
    CATransaction.flush()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    touch.removeFromSuperlayer()
    CATransaction.commit()
    CATransaction.flush()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
  }

  /// Byte-equal pixels (size, row bytes and data).
  static func same(_ a: CGImage, _ b: CGImage) -> Bool {
    guard a.width == b.width, a.height == b.height, a.bytesPerRow == b.bytesPerRow,
          let da = a.dataProvider?.data, let db = b.dataProvider?.data else { return false }
    return (da as Data) == (db as Data)
  }

  /// Every insertion indicator under the window's frame view, hidden; their earlier modes, to put back.
  static func hideCarets(in window: NSWindow) -> [(NSTextInsertionIndicator, NSTextInsertionIndicator.DisplayMode)] {
    var found: [(NSTextInsertionIndicator, NSTextInsertionIndicator.DisplayMode)] = []
    func walk(_ view: NSView) {
      if let indicator = view as? NSTextInsertionIndicator {
        found.append((indicator, indicator.displayMode))
        indicator.displayMode = .hidden
      }
      for sub in view.subviews { walk(sub) }
    }
    if let root = window.contentView?.superview ?? window.contentView { walk(root) }
    if !found.isEmpty { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03)) }
    return found
  }

  static func restore(_ carets: [(NSTextInsertionIndicator, NSTextInsertionIndicator.DisplayMode)]) {
    for (indicator, mode) in carets { indicator.displayMode = mode }
  }
}
