import AppKit
import DewCore

/// A swipe preview's workspace as the window will show it once current (`WorkspaceColumnPreview`): the split screen is
/// the window's, so it shows the workspace's Side page only while it stays open, and a Side page with the keyboard that
/// it won't show hands the keyboard to Main as the workspace lands.
struct PreviewLook: Equatable {
  var splitShowsSide = false
  /// The pane with the keyboard.
  var focus: FocusedPane?

  init() {}

  @MainActor init(_ app: AppState, _ workspace: Workspace) {
    // The window's reading, written only as the panel opens or closes, not on each step of its width.
    let inputs = RowInputs.of(app)
    inputs?.refreshIfStale()
    let sidePagesShow = inputs?.sidePagesShow ?? RowInputs.sidePagesShow(app)
    splitShowsSide = sidePagesShow && workspace.secondaryTab != nil
    let focus = workspace.liveState.focusedOn
    self.focus = focus == .secondary && !splitShowsSide ? .primary : focus
  }
}
