import AppKit
import SwiftUI

// Today's side of E2EMotionClock (Testing/Core/E2EMotionFrames.swift): SwiftUI's hosting views, each rendered by hand
// at the held clock's steps. The twin's side (no SwiftUI) is Sources/DewTwin/Testing/E2EMotionFrames+Twin.swift.
//
// `_renderForTest(interval:)` is SwiftUI's own test hook (public in the SDK): it moves the view's animation clock on by
// `interval` and renders. Measured (macOS 26.6.2): from the first such render the view's animations
// stay at that clock's time, whatever the display does, until it's moved on again; a linear move stepped 0.1 s at a time
// landed exactly where a Core Animation layer under the held root did (0, 20, 40 … px), the same in two runs.
extension NSHostingView: E2EMotionRendering {}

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
