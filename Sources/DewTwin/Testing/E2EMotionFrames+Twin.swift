#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

// The AppKit twin's side of E2EMotionClock (Sources/DewApp/Testing/Core/E2EMotionFrames.swift; today's is
// E2EMotionFrames+SwiftUI.swift): the twin has no SwiftUI, and its motions are Core Animation's (TwinLayerMotion,
// TwinAnimation.caAnimation), which the held root layer steps. Its display-link clocks (the workspace row's drip, the
// swipe) are stepped through their own hold hooks (`also`).
extension E2EMotionFrames {
  /// The AppKit twin (today's file says false): `expectMotion` also reads the fades' opacity here.
  static let isTwin = true

  static func hostingViews(in window: NSWindow) -> [any E2EMotionRendering] { [] }
}
