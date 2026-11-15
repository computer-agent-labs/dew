import AppKit
import DewCore

// The workspace row's slot plan (moved out of WorkspaceRowContent.swift): SwiftUI-free, so the AppKit twin
// shares it.

/// The workspace row's icons (`WorkspaceRowView` hosts them; Core Animation moves them), sized as a page row: 36 pt
/// slots, every icon in the same 28 pt cell (an emoji and a picture take the same room, so the gaps are even). `WorkspaceGridPlan` places them (2026-11-09/10): one line while everything fits, then the workspaces in
/// balanced rows beside the anchored block's column (the special workspaces), the workspaces scrolling past three rows.
/// No "+" in the row (it moved to the sidebar's bottom-right corner, where it opens the create menu,
/// `SidebarCreateButton`). Their places are the plan's slots, so their drop frames are worked out natively rather than
/// reported by SwiftUI.
enum WorkspaceRowSlots {
  /// A tile's own width in its slot (the slot is `WorkspaceGridPlan.pitch(width:)` wide, never less).
  static let pitch: CGFloat = WorkspaceGridPlan.minimumPitch
  /// A slot's height: a page row's pill.
  static let height: CGFloat = WorkspaceGridPlan.slotHeight
  /// The cell: the selected workspace's chip, the hover's, the drop target's.
  static let cell: CGFloat = 28
  /// From a slot's edges to its cell.
  static let insetX: CGFloat = (pitch - cell) / 2
  static let insetY: CGFloat = (height - cell) / 2
  /// The row's 10 pt corners minus the 4 pt above the cell: concentric.
  static let cellRadius: CGFloat = Metrics.tabRowCornerRadius - insetY

  /// The regular workspaces in the row's order (a dragged tile at its projected place).
  @MainActor static func regular(_ app: AppState) -> [Workspace] {
    let regular = app.drawnWorkspaces.filter { !$0.isSpecial }
    return app.sidebar.workspaceDrag?.projected(regular) ?? regular
  }

  @MainActor static func special(_ app: AppState) -> [Workspace] {
    app.drawnWorkspaces.filter(\.isSpecial)
  }

  /// Where the tiles go across `width` (`WorkspaceGridPlan`).
  @MainActor static func plan(_ app: AppState, width: CGFloat) -> WorkspaceGridPlan {
    WorkspaceGridPlan(regular: regular(app).map(\.id), special: special(app).map(\.id), create: false,
                      across: WorkspaceGridPlan.across(width: width))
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
