import AppKit
import DewCore
import Observation

// The twin's side of Shell/KeptCheatSheet.swift and CheatSheetModel in Modals/Screens/CommandCheatSheetView.swift
// (both SwiftUI files the twin leaves out): the same names, for the shared AppState (its open runner and
// `keptCheatSheet`) and the `right-panel-open` E2E, with the sheet itself a `TwinCheatSheet`.

/// How the right panel opens (`DEW_RIGHT_PANEL_OPEN_OLD=1`: as before, for comparison). Today's, word for word.
/// - New: the open's width step runs right after the commit carrying its first step (`ScheduledWork.afterCommit`, set by
///   the shared `AppState.init`), not 10 ms later on a timer that fired behind whatever the main thread was doing; the
///   shortcuts cheat sheet is kept built after its first showing (`KeptCheatSheet`), so opening it again doesn't build
///   its rows again.
/// - Old: the 10 ms timer, and a new cheat sheet on every showing.
/// The motion is the same either way: the same width change (0 to the saved width) on the same animation.
@MainActor
enum RightPanelOpen {
  /// Read at every open and every showing of the cheat sheet; a test may flip it between presses.
  static var old = ProcessInfo.processInfo.environment["DEW_RIGHT_PANEL_OPEN_OLD"] == "1"
}

/// The cheat sheet's own choices: the search and the Side Page switch (today's `CheatSheetModel`, word for word). A model
/// rather than the view's own state, so a kept cheat sheet (`KeptCheatSheet`) can be put back to how a new one starts.
@MainActor
@Observable
final class CheatSheetModel {
  var includeSplitScreen = false
  var searchText = ""
  /// Counts resets: a kept sheet's list goes back to its top on each.
  private(set) var resets = 0
  /// Counts showings: a kept sheet's rows are worked out again at each (`TwinSideViews.prepare`).
  private(set) var showings = 0
  /// The keycaps of each command the sheet last drew (by command id), for tests.
  @ObservationIgnored var drawnKeycaps: [String: [String]] = [:]

  /// Back to how a new cheat sheet starts: no search, Side Page off, the list at its top. Only what differs is written,
  /// so the rows are drawn again only if the search or the switch had changed them (as a new sheet would).
  func reset() {
    if includeSplitScreen { includeSplitScreen = false }
    if !searchText.isEmpty { searchText = "" }
    resets += 1
  }

  /// The sheet shows again (put into the side panel).
  func shown() {
    showings += 1
  }
}

/// The shortcuts cheat sheet, kept built after its first showing (today's `KeptCheatSheet`, in AppKit): its own view,
/// kept by the window (`AppState.keptCheatSheet`) while the panel is closed or shows something else, and put back into
/// the side panel (`TwinSideViews`) when the cheat sheet shows again. Its rows stay built, so the open doesn't build them
/// again.
/// - Put back to how a new sheet starts each time it leaves the panel (`TwinSideViews.release`): no search, Side Page
///   off, at the top (`CheatSheetModel.reset()`), and its search field doesn't keep the keyboard (a view out of the
///   window can't).
/// - Shows the current shortcuts and settings: it reads them as before, and redraws on a change, kept or not; its rows are
///   worked out again at each showing, as a new sheet's were (`CheatSheetModel.showings`).
/// - Drawn with the window's palette (`AppState.palette`, one per window, so it never changes under a kept sheet); the
///   appearance is the view's own (`viewDidChangeEffectiveAppearance`).
@MainActor
final class KeptCheatSheet {
  let commands: CommandSystem
  let model: CheatSheetModel
  let host: TwinCheatSheet

  init(commands: CommandSystem, palette: Palette) {
    self.commands = commands
    let model = CheatSheetModel()
    self.model = model
    host = TwinCheatSheet(env: commands.env, palette: palette, kept: model)
  }

  /// This window's kept sheet for `commands` (a new one the first time, or for another command system).
  static func kept(in app: AppState, commands: CommandSystem) -> KeptCheatSheet {
    if let kept = app.keptCheatSheet, kept.commands === commands { return kept }
    let kept = KeptCheatSheet(commands: commands, palette: app.palette)
    app.keptCheatSheet = kept
    return kept
  }
}
