import QuartzCore
import SwiftUI

/// E2E: the toast stack's slide-in spring per frame (`motion-length/toast*`). Gets the value SwiftUI hands the stack on
/// each frame of its spring (0 → 1, past 1 with the bounce) and keeps it while `armed`; does nothing visible.
nonisolated struct ToastSlideProbe: ViewModifier, Animatable {
  var progress: Double

  var animatableData: Double {
    get { progress }
    set {
      progress = newValue
      MainActor.assumeIsolated { Self.note(newValue) }
    }
  }

  @MainActor static var armed = false
  @MainActor static var samples: [(t: CFTimeInterval, value: Double)] = []

  @MainActor static func note(_ value: Double) {
    guard armed else { return }
    let now = CACurrentMediaTime()
    // One sample per frame: the setter and the body of the same frame give the same value.
    if let last = samples.last, now - last.t < 0.004, last.value == value { return }
    samples.append((now, value))
  }

  func body(content: Content) -> some View {
    let progress = progress
    MainActor.assumeIsolated { Self.note(progress) }
    // Depends on the value (never visibly: it's 0 to about 1.2), so SwiftUI renders it on each frame of the spring.
    return content.opacity(progress > 10 ? 0.99 : 1)
  }
}
