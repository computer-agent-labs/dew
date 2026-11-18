import AppKit
import DewCore

/// A page row's icon greys over half a second when its page is freed (and colours again when it loads): today's
/// `UnseenRowFade` (TabRowView.swift, which imports SwiftUI), word for word. Pages are mostly freed while no
/// one looks (the 60 s suspension pass and the memory budget's relief run while Dew is hidden, minimised or covered);
/// then the row takes its new look at once (`TwinTabRow.layoutFaviconLook`). With a Dew window on screen, or Dew in front,
/// the fade plays as before. `DEW_UNSEEN_ROW_FADE_OLD=1` (or `true`, `yes`): the fade always plays. The twin's title
/// takes its loaded look at once already, so only the icon's fade is gated.
@MainActor
enum UnseenRowFade {
  static let old = ["1", "true", "yes"].contains(ProcessInfo.processInfo.environment["DEW_UNSEEN_ROW_FADE_OLD"]?.lowercased() ?? "")
  /// Whether a row's fade plays now: left out only when Dew isn't the active app and no part of its windows is on screen
  /// (`NSApplication.occlusionState`). Active counts as seen (the occlusion answer comes a little after a ⌘-Tab). E2E
  /// background mode plays it too, so its numbers stay those of a Dew on screen.
  static var plays: Bool {
    old || E2EBackground.enabled || NSApplication.shared.isActive || NSApplication.shared.occlusionState.contains(.visible)
  }
}
