import Foundation

/// Where the workspace row's tiles go, adapting to their number as Apple's grids do: one line while they fit across,
/// then as few rows as hold them, the rows only as wide as fills them, so no row is left half empty and the tiles
/// spread over the panel's width. Three rows at most; past them the workspaces scroll.
///
/// Only the regular workspaces: Dew's built-in workspaces (Junk drawer, Agent hub, and External links when non-empty)
/// sit in a column-locked carved well pinned at the bottom of the workspace switcher, while the sidebar's bottom bar
/// holds only All workspaces and "+".
///
/// The tiles sit `edge` in from the panel's sides, top and bottom alike, and at least `gap` apart (
/// sides, top and bottom match, with more room between the icons). Rows are `gap`
/// apart; across, the columns spread to fill the width.
public struct WorkspaceGridPlan: Equatable, Sendable {
  public struct Cell: Equatable, Sendable {
    public let id: UUID
    public let column: Int
    public let row: Int
  }

  /// The workspaces, in the row's order.
  public var cells: [Cell] = []
  /// Tiles across the panel.
  public var columns = 1
  /// Rows in view, and all of them.
  public var rows = 1
  public var allRows = 1

  public var isLine: Bool { allRows == 1 }
  public var scrolls: Bool { allRows > rows }

  /// A tile's cell (its chip).
  public static let cell: CGFloat = 28
  /// From the panel's edges to the tiles' cells, on every side.
  public static let edge: CGFloat = 12
  /// Between two rows' cells, and the least between two side by side.
  public static let gap: CGFloat = 18
  /// From one row's top to the next's.
  public static let rowPitch: CGFloat = cell + gap
  /// A slot: its cell and half the gap all round, so slots side by side never overlap.
  public static let slotHeight: CGFloat = rowPitch
  /// From the panel's top to the first row's slot (and from the last row's slot to its bottom).
  public static let inset: CGFloat = edge - gap / 2
  /// How much of the next row shows when the workspaces scroll: the gap's half and 10 pt of its tiles.
  public static let peek: CGFloat = gap / 2 + 10
  public static let maximumRows = 3
  /// One line's height.
  public static let lineHeight: CGFloat = 2 * inset + rowPitch

  /// The panel's height: its rows in view, and a peek of the next when they scroll.
  public var height: CGFloat {
    scrolls ? Self.inset + CGFloat(rows) * Self.rowPitch + Self.peek : 2 * Self.inset + CGFloat(rows) * Self.rowPitch
  }
  /// All the rows' height (what scrolls).
  public var contentHeight: CGFloat { 2 * Self.inset + CGFloat(allRows) * Self.rowPitch }

  /// How many tiles fit across `width`, `gap` apart at least.
  public static func across(width: CGFloat) -> Int { max(3, Int((width - 2 * edge + gap) / (cell + gap))) }

  /// - Parameters:
  ///   - workspaces: the regular workspaces, in the row's order.
  ///   - across: tiles that fit side by side (`across(width:)`).
  public init(_ workspaces: [UUID], across: Int) {
    let across = max(3, across)
    func rowsNeeded(_ count: Int, per: Int) -> Int { max(1, Int((Double(count) / Double(per)).rounded(.up))) }
    if workspaces.count <= across {
      columns = across
    } else {
      rows = min(Self.maximumRows, rowsNeeded(workspaces.count, per: across))
      columns = min(across, rowsNeeded(workspaces.count, per: rows))
      allRows = rowsNeeded(workspaces.count, per: columns)
    }
    let perRow = self.columns
    cells = workspaces.enumerated().map { Cell(id: $1, column: $0 % perRow, row: $0 / perRow) }
  }

  /// From one column's cell centre to the next's: the first and last columns' cells `edge` in from the sides.
  public func step(width: CGFloat) -> CGFloat {
    guard columns > 1 else { return width }
    return (width - 2 * Self.edge - Self.cell) / CGFloat(columns - 1)
  }

  /// A tile's slot in the panel (before scrolling): its cell in the middle, half the gap around it, never wider than
  /// it's tall (so the first and last slots stay inside the panel).
  public func slot(_ cell: Cell, width: CGFloat) -> CGRect {
    let step = step(width: width)
    let midX = columns > 1 ? Self.edge + Self.cell / 2 + CGFloat(cell.column) * step : width / 2
    let slotWidth = min(step, Self.slotHeight)
    return CGRect(x: midX - slotWidth / 2, y: Self.inset + CGFloat(cell.row) * Self.rowPitch, width: slotWidth, height: Self.slotHeight)
  }

  /// The workspaces in reading order.
  public var order: [UUID] { cells.map(\.id) }
}
