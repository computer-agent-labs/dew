import AppKit
import DewCore

/// A page row's icon and title ease as the row becomes or stops being the shown page (`TabRow`), only while someone can
/// see it: with a Dew window on screen, or Dew in front. Otherwise the row takes its new look at once.
@MainActor
enum UnseenRowFade {
  /// Whether a row's fade plays now: left out only when Dew isn't the active app and no part of its windows is on screen
  /// (`NSApplication.occlusionState`). Active counts as seen (the occlusion answer comes a little after a ⌘-Tab). E2E
  /// background mode plays it too, so its numbers stay those of a Dew on screen.
  static var plays: Bool {
    TestLaunch.isBackground || NSApplication.shared.isActive || NSApplication.shared.occlusionState.contains(.visible)
  }
}
