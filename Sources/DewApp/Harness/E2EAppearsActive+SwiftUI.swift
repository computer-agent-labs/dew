#if DEW_E2E
import SwiftUI

// The harness's E2EScreenshotsAppearActive.swift, its SwiftUI half: in the app, whose views draw by it (Harness/, not
// Testing/: the app doesn't call into the harness's bundle). The AppKit twin has no SwiftUI environment to set; its views
// read AppKit's answers, which the switch forces.

/// SwiftUI's `controlActiveState` as in front while `E2EScreenshotsAppearActive` is on; otherwise nothing.
private struct E2EAppearsActiveModifier: ViewModifier {
  func body(content: Content) -> some View {
    if E2EAppearsActive.enabled {
      content.environment(\.controlActiveState, .key)
    } else {
      content
    }
  }
}

extension View {
  /// `controlActiveState` is `.key` in a screenshot run that asks Dew to look as in front (`E2EScreenshotsAppearActive`).
  func e2eAppearsActive() -> some View { modifier(E2EAppearsActiveModifier()) }
}
#endif
