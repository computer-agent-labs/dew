import SwiftUI

// SwiftUI's side of WorkspaceOverviewState (WorkspaceOverviewState.swift): kept apart so the AppKit twin
// compiles the sheet's state without SwiftUI.

extension WorkspaceOverviewState {
  /// The search field's highlighted option (`fieldSetHighlight`).
  var fieldHighlight: Binding<Int> {
    Binding(get: { self.highlightIndex }, set: { self.fieldSetHighlight($0) })
  }
}
