#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// UIYourButtonsTests.swift's one SwiftUI line: kept apart so the AppKit twin compiles the suite
// (UIYourButtonsTests+Twin.swift).

extension UISuites {
  /// The top bar held as a guide holds it (or let go) on a slow linear curve (2.5 s), so a capture catches it mid-reveal.
  @MainActor static func holdTopBarSlowly(_ hold: Bool, app: AppState) {
    withAnimation(.linear(duration: 2.5)) { app.layout.guideHoldsTopBar = hold }
  }
}
