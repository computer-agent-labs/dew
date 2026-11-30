#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A state change with no animation, and no implicit one taking over (`AnimationTransaction.withoutAnimations`).
@MainActor
enum E2EStill {
  static func run(_ body: () -> Void) {
    AnimationTransaction.withoutAnimations(body)
  }
}
