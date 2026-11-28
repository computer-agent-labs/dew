#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A state change with no animation, and no implicit one taking over: the twin's `TwinMotion.withoutAnimations`, as
/// today's E2EStill+SwiftUI.swift is SwiftUI's `withTransaction` with `disablesAnimations`.
@MainActor
enum E2EStill {
  static func run(_ body: () -> Void) {
    TwinMotion.withoutAnimations(body)
  }
}
