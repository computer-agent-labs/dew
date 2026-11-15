import Foundation

// The twin's Workspaces sheet (TwinWorkspaceOverview.swift) still asks for the card to raise as `highlightCard`: the
// card the keys are on; and a page row's click and its menu's Open still pass the page's id to `open`.

extension WorkspaceOverviewState {
  /// The card the keys are on (`highlight`).
  var highlightCard: UUID? { highlight }

  /// A page row's click or Open: its workspace shows as it was left (`open(_:)`).
  func open(_ id: UUID) {
    if let workspace = app.library.tab(withID: id)?.workspace { open(workspace) }
  }
}
