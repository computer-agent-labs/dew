import AppKit
import DewCore

// The workspace row's slot plan (moved out of WorkspaceRowContent.swift): SwiftUI-free, so the AppKit twin
// shares it.

/// The workspace row's icons (`WorkspaceRowView` hosts them; Core Animation moves them), every icon in the same 28 pt
/// cell (an emoji and a picture take the same room, so the gaps are even). `WorkspaceGridPlan` places
/// regular workspaces (2026-11-09/10): one line while everything fits, then balanced rows, scrolling past three
/// rows, 12 pt in from every side and 18 pt apart at least. Dew's built-in workspaces (Junk drawer, Agent hub, and
/// External links when non-empty) sit in a column-locked carved well pinned at the bottom of the switcher, while the
/// sidebar's bottom bar holds only All workspaces and "+". Their places are the plan's slots, so their drop frames are
/// worked out natively rather than reported by SwiftUI.
enum WorkspaceRowSlots {
  /// The cell: the selected workspace's chip, the hover's, the drop target's.
  static let cell: CGFloat = WorkspaceGridPlan.cell
  /// From a slot's top to its cell.
  static let insetY: CGFloat = (WorkspaceGridPlan.slotHeight - cell) / 2
  /// The chip's corners (a page row's 10 pt corners less the 4 pt the row once had above the cell).
  static let cellRadius: CGFloat = 6
  /// The workspace's icon in its cell (15 pt).
  static let iconSize: CGFloat = 15
  /// Equal padding on every side of the carved well around Dew's built-in workspace tiles (design rule S2).
  static let specialWellPad: CGFloat = 4
  /// Height of the carved well hugging the 28 pt cells with 4 pt top and bottom padding.
  static let specialWellHeight: CGFloat = cell + 2 * specialWellPad
  /// Concentric corner radius matching `cellRadius` (6 pt) plus `specialWellPad` (4 pt).
  static let specialWellRadius: CGFloat = cellRadius + specialWellPad
  /// Bottom margin below the well (8 pt, matching the well's 8 pt left inset from the card edge).
  static let specialFooterBottomMargin: CGFloat = WorkspaceGridPlan.edge - specialWellPad
  /// Total pinned footer height below the scrolling user rows inside the switcher.
  static let specialFooterHeight: CGFloat = specialWellHeight + specialFooterBottomMargin

  /// The regular workspaces in the row's order (a dragged tile at its projected place).
  @MainActor static func regular(_ app: AppState) -> [Workspace] {
    let regular = app.drawnWorkspaces.filter { !$0.isSpecial }
    return app.sidebar.workspaceDrag?.projected(regular) ?? regular
  }

  /// Dew's built-in workspaces this window draws (Junk drawer, Agent hub, and External links when non-empty):
  /// pinned in a column-locked carved well at the bottom of the workspace switcher.
  @MainActor static func special(_ app: AppState) -> [Workspace] {
    app.drawnWorkspaces.filter(\.isSpecial)
  }

  /// Height of the pinned built-in footer below `scroll` inside `WorkspaceRowView`.
  @MainActor static func footerHeight(_ app: AppState) -> CGFloat {
    special(app).isEmpty ? 0 : specialFooterHeight
  }

  /// Column grid matching the user rows above when they have at least as many columns as built-in tiles.
  /// Falls back when `WorkspaceGridPlan` balances 4 regular workspaces into 2 columns on a narrow sidebar (`across == 3`)
  /// while 3 built-ins are shown, preventing the 3rd built-in icon from overflowing past the card's right edge.
  @MainActor private static func footerGrid(_ app: AppState, width: CGFloat, count: Int) -> (columns: Int, step: CGFloat) {
    let regularPlan = plan(app, width: width)
    if regularPlan.columns >= count && regularPlan.columns > 1 {
      return (regularPlan.columns, regularPlan.step(width: width))
    }
    let cols = max(count, 2)
    let step: CGFloat = cols > 1 ? (width - 2 * WorkspaceGridPlan.edge - cell) / CGFloat(cols - 1) : 0
    return (cols, step)
  }

  /// Cell frames (28x28) of Dew's built-in workspaces inside the pinned footer (footer-local coordinates),
  /// locked to the user grid's leading columns.
  @MainActor static func footerCellFrames(_ app: AppState, width: CGFloat) -> [(UUID, CGRect)] {
    let dew = special(app)
    guard !dew.isEmpty else { return [] }
    let edge = WorkspaceGridPlan.edge
    let grid = footerGrid(app, width: width, count: dew.count)
    return dew.enumerated().map { i, ws in
      let midX = grid.columns > 1 ? edge + cell / 2 + CGFloat(i) * grid.step : width / 2
      return (ws.id, CGRect(x: midX - cell / 2, y: specialWellPad, width: cell, height: cell))
    }
  }

  /// Carved well frame hugging only the filled built-in columns (footer-local coordinates).
  @MainActor static func footerWellFrame(_ app: AppState, width: CGFloat) -> CGRect? {
    let cells = footerCellFrames(app, width: width)
    guard let first = cells.first?.1, let last = cells.last?.1 else { return nil }
    let pad = specialWellPad
    let wellX = first.minX - pad
    let wellW = max(cell + 2 * pad, last.maxX - first.minX + 2 * pad)
    return CGRect(x: wellX, y: 0, width: wellW, height: specialWellHeight)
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
