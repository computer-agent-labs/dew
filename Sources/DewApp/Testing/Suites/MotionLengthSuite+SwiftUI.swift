#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// Today's side of what the motion-length specs read (MotionLengthSuite.swift); the AppKit twin's is in
// Sources/DewTwin/Testing/MotionLengthSuite+Twin.swift.
extension MotionMeasure {
  /// `fastSnap`'s and `slowSmooth`'s responses as designed (s).
  static var fastSnapResponse: Double { Animation.fastSnapResponse }
  static var slowSmoothResponse: Double { Animation.slowSmoothResponse }

  /// The ⌘T / ⌘K backdrop's opacity on screen now (the render server's, mid-fade); nil before it's made.
  static func backdropOpacity(in w: NSWindow) -> Double? {
    (find(ModalBackdropNSView.self, in: w.contentView?.superview)?.e2eHostOpacity).map { Double($0) }
  }

  /// `view`'s left edge in its window as drawn now: SwiftUI moves the views' frames on each frame of a motion.
  static func onScreenMinX(of view: NSView) -> Double { Double(view.convert(view.bounds, to: nil).minX) }

  /// The toast stack's slide-in, a value per frame (0 → 1, past 1 with its bounce) while armed.
  static var toastSlide: MotionProbeLog { ToastSlideProbe.log }
}
