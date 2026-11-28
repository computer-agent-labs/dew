#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import SwiftUI

/// A state change with no animation, and no implicit one taking over (SwiftUI's `disablesAnimations`), for suites both
/// apps run: the twin's own is in Sources/DewTwin/Testing/E2EStill+Twin.swift.
@MainActor
enum E2EStill {
  static func run(_ body: () -> Void) {
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still, body)
  }
}
