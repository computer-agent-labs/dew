#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// Out of UIAppletsTests.swift so the floating sidebar's suites can use it too.
extension UISuites {
  /// Removes the applets a test added (never ones that were there before it).
  @MainActor
  static func removeApplets(_ app: AppState, except kept: Set<UUID>) {
    for tab in app.library.allApplets where !kept.contains(tab.id) {
      app.effects.unload(tab)
      app.library.removeApplet(tab)
    }
  }
}
