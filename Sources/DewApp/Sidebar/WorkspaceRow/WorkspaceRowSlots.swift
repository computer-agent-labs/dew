import AppKit
import DewCore

// The workspace row's slot plan (moved out of WorkspaceRowContent.swift): SwiftUI-free, so the AppKit twin
// (docs/app-ui.md) shares it.

/// The workspace row's icons (`WorkspaceRowView` hosts them; Core Animation moves them), every icon in the same 28 pt
/// cell (an emoji and a picture take the same room, so the gaps are even). `WorkspaceGridPlan` places
/// them (2026-11-09/10): one line while everything fits, then the workspaces in balanced rows, scrolling past
/// three rows, 12 pt in from every side of the row and 18 pt apart at least (2026-11-16). Only the regular
/// workspaces: Shared with me sits in the sidebar's bottom bar (`SidebarBottomWorkspaceButton`, 2026-11-16), and
/// the "+" in its bottom-right corner (`SidebarCreateButton`, 2026-11-14). Their places are the plan's slots, so
/// their drop frames are worked out from the plan rather than reported by the views.
enum WorkspaceRowSlots {
  /// The cell: the selected workspace's chip, the hover's, the drop target's.
  static let cell: CGFloat = WorkspaceGridPlan.cell
  /// From a slot's top to its cell.
  static let insetY: CGFloat = (WorkspaceGridPlan.slotHeight - cell) / 2
  /// The chip's corners (a page row's 10 pt corners less the 4 pt the row once had above the cell).
  static let cellRadius: CGFloat = 6
  /// The workspace's icon in its cell (15 pt).
  static let iconSize: CGFloat = 15

  /// The regular workspaces in the row's order (a dragged tile at its projected place).
  @MainActor static func regular(_ app: AppState) -> [Workspace] {
    let regular = app.drawnWorkspaces.filter { !$0.isSpecial }
    return app.sidebar.workspaceDrag?.projected(regular) ?? regular
  }

  /// The special workspaces this window draws (Shared with me): the sidebar's bottom bar's, not the row's.
  @MainActor static func special(_ app: AppState) -> [Workspace] {
    app.drawnWorkspaces.filter(\.isSpecial)
  }

  /// Where the tiles go across `width` (`WorkspaceGridPlan`).
  @MainActor static func plan(_ app: AppState, width: CGFloat) -> WorkspaceGridPlan {
    WorkspaceGridPlan(regular(app).map(\.id), across: WorkspaceGridPlan.across(width: width))
  }

  @MainActor static func byID(_ app: AppState) -> [UUID: Workspace] {
    Dictionary(app.drawnWorkspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  /// ⌘1…⌘9 go to the first nine workspaces this window draws, specials included (`numberedWorkspaceIDs`).
  @MainActor static func numbers(_ app: AppState) -> [UUID: Int] {
    var out: [UUID: Int] = [:]
    for (i, ws) in app.drawnWorkspaces.prefix(9).enumerated() { out[ws.id] = i + 1 }
    return out
  }
}
