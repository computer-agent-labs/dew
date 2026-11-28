#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// ScreenshotsAppearActiveSuite+SwiftUI.swift's half in the twin: no SwiftUI view reads a `controlActiveState` here. The
// twin's views read AppKit's answers (NSApp.isActive, the window's key state), which the self-test checks as it is.

extension SelfTestSuites {
  /// Nothing to probe: `isKey` nil, so the self-test's SwiftUI lines are left out in the twin.
  @MainActor static func activeStateProbe(in content: NSView) -> ActiveStateProbe {
    ActiveStateProbe(isKey: { nil }, described: { "none in the twin" }, remove: {})
  }
}
