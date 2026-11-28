#if DEW_E2E
import Foundation
import QuartzCore
import SwiftUI

/// E2E: the toast stack's slide-in spring per frame (`motion-length/toast*`). Gets the value SwiftUI hands the stack on
/// each frame of its spring (0 → 1, past 1 with the bounce) and keeps it while `armed`; does nothing visible. SwiftUI may
/// hand it values off the main thread, so it keeps them behind a lock and never assumes the main actor.
nonisolated struct ToastSlideProbe: ViewModifier, Animatable {
  var progress: Double

  var animatableData: Double {
    get { progress }
    set {
      progress = newValue
      Self.log.note(newValue)
    }
  }

  static let log = ProbeLog()

  func body(content: Content) -> some View {
    Self.log.note(progress)
    // Depends on the value (never visibly: it's 0 to about 1.2), so SwiftUI renders it on each frame of the spring.
    return content.opacity(progress > 10 ? 0.99 : 1)
  }

  /// Samples kept while armed, one per frame, from any thread (`MotionProbeLog`, SwiftUI-free for the AppKit twin).
  typealias ProbeLog = MotionProbeLog
}
#endif
