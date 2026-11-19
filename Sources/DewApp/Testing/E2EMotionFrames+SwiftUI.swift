import AppKit
import SwiftUI

// Today's side of E2EMotionClock (Testing/Core/E2EMotionFrames.swift): SwiftUI's hosting views, each rendered by hand
// at the held clock's steps. The twin's side (no SwiftUI) is Sources/DewTwin/Testing/E2EMotionFrames+Twin.swift.
//
// `_renderForTest(interval:)` is SwiftUI's own test hook (public in the SDK): it moves the view's animation clock on by
// `interval` and renders. Measured (macOS 26.6.2): an animation a
// render by hand takes up stays at that clock's time between renders by hand, whatever the display does, and a linear move
// stepped 0.1 s at a time landed exactly where a Core Animation layer under the held root did (0, 20, 40 … px), the same
// in two runs. One the view's own render takes up (the display link's, layout's) runs in real time until the next render
// by hand, so E2EMotionClock renders right after the action. The clock can't go back ("Test render timestamps must
// monotonically increase"), and letting go needs no more than running on: the view's own renders then add real time again.
extension NSHostingView: E2EMotionRendering {
  /// SwiftUI's `currentTimestamp` (its `Time`'s seconds), read by reflection: E2E drift checks only.
  var e2eMotionClock: Double? {
    var mirror: Mirror? = Mirror(reflecting: self)
    while let m = mirror {
      if let time = m.children.first(where: { $0.label == "currentTimestamp" })?.value {
        return Mirror(reflecting: time).children.first?.value as? Double
      }
      mirror = m.superclassMirror
    }
    return nil
  }
}

extension E2EMotionFrames {
  /// Every SwiftUI hosting view in `window` (frame view down), outermost first.
  static func hostingViews(in window: NSWindow) -> [any E2EMotionRendering] {
    var found: [any E2EMotionRendering] = []
    func walk(_ view: NSView) {
      if let host = view as? any E2EMotionRendering { found.append(host) }
      view.subviews.forEach(walk)
    }
    if let top = window.contentView?.superview ?? window.contentView { walk(top) }
    return found
  }
}
