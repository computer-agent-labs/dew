#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// Out of UIAppletsTests.swift so suites the AppKit twin builds (the floating sidebar's) can use it while that file waits
// (Config/twin-waiting.txt).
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
