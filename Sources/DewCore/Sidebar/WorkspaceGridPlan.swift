import Foundation

/// Where the workspace row's tiles go (2026-11-09/10):
/// the workspaces and the anchored block (the special workspaces: the agent's, Shared with
/// me; then "+") share as few rows as hold them, and the rows are only as wide as fills them, so no row is left half
/// empty and the tiles spread over the panel's width.
///
/// 1. Everything fits across: one line, the block at its right end (the row as it was).
/// 2. Otherwise the block is a column at the right, one tile a row from the top, and the workspaces fill the columns
///    beside it. As few rows as hold everything, three at most; past them the workspaces scroll and the block stays.
/// 3. The block is one straight line, never bent, and never a line of its own on a lower
///    row: a special workspace the rows can't stand in the column yet waits as the last workspace, with no divider,
///    "until the grid allows it to neatly add it to the same block" (the agent's workspace with two rows).
public struct WorkspaceGridPlan: Equatable, Sendable {
  public enum Item: Hashable, Sendable {
    case workspace(UUID)
    case create
  }

  public struct Cell: Equatable, Sendable {
    public let item: Item
    public let column: Int
    public let row: Int
  }

  /// The scrolling part, in its own columns and rows: the regular workspaces, then any special one that waits.
  public var flow: [Cell] = []
  /// The anchored block, in the panel's columns and rows.
  public var block: [Cell] = []
  /// Tiles across the panel, and across the scrolling part.
  public var columns = 1
  public var flowColumns = 1
  /// Rows in view, and all the scrolling part's rows.
  public var rows = 1
  public var flowRows = 1
  /// One line: the block ends it, past a short hairline.
  public var isLine = true

  public var scrolls: Bool { flowRows > rows }

  /// A slot's height (a page row's pill), from one row's top to the next's, how much of the next row shows when the
  /// workspaces scroll, and a tile's narrowest slot.
  public static let slotHeight: CGFloat = Metrics.tabPillHeight
  public static let rowPitch: CGFloat = 40
  public static let peek: CGFloat = 18
  public static let minimumPitch: CGFloat = 48
  public static let maximumRows = 3

  /// The panel's height: one line is a page row's pill.
  public var height: CGFloat { viewportHeight }
  /// The scrolling part's height in view, and its whole height.
  public var viewportHeight: CGFloat { CGFloat(rows - 1) * Self.rowPitch + Self.slotHeight + (scrolls ? Self.peek : 0) }
  public var flowHeight: CGFloat { CGFloat(flowRows - 1) * Self.rowPitch + Self.slotHeight }

  /// How many tiles fit across `width`.
  public static func across(width: CGFloat) -> Int { max(3, Int(width / minimumPitch)) }

  /// - Parameters:
  ///   - regular: the regular workspaces, in the row's order.
  ///   - special: the special ones, in the block's order from its top (the agent's before Shared with me).
  ///   - create: the block ends with "+".
  ///   - across: tiles that fit side by side (`across(width:)`).
  public init(regular: [UUID], special: [UUID], create: Bool, across: Int) {
    let across = max(3, across)
    var flow = regular.map(Item.workspace)
    var block = special.map(Item.workspace) + (create ? [.create] : [])
    let total = flow.count + block.count
    func rowsNeeded(_ count: Int, per: Int) -> Int { max(1, Int((Double(count) / Double(per)).rounded(.up))) }

    if total <= across {
      columns = across
      flowColumns = max(1, across - block.count)
      self.flow = flow.enumerated().map { Cell(item: $1, column: $0, row: 0) }
      self.block = block.enumerated().map { Cell(item: $1, column: across - block.count + $0, row: 0) }
      return
    }
    isLine = false
    guard !block.isEmpty else {
      rows = min(Self.maximumRows, rowsNeeded(total, per: across))
      flowColumns = min(across, rowsNeeded(flow.count, per: rows))
      columns = flowColumns
      flowRows = rowsNeeded(flow.count, per: flowColumns)
      self.flow = flow.enumerated().map { Cell(item: $1, column: $0 % flowColumns, row: $0 / flowColumns) }
      return
    }
    // Beside the column the workspaces are one fewer across.
    func rowsFor(_ flowCount: Int) -> Int {
      min(Self.maximumRows, max(rowsNeeded(total, per: across), rowsNeeded(flowCount, per: across - 1)))
    }
    var count = rowsFor(flow.count)
    // The rows can't stand the whole block: its special workspaces wait as the last workspaces, the first of them first.
    while count < block.count, case .workspace = block[0] {
      flow.append(block.removeFirst())
      count = rowsFor(flow.count)
    }
    rows = max(count, min(block.count, Self.maximumRows))
    flowColumns = min(across - 1, rowsNeeded(flow.count, per: rows))
    columns = flowColumns + 1
    flowRows = rowsNeeded(flow.count, per: flowColumns)
    self.flow = flow.enumerated().map { Cell(item: $1, column: $0 % flowColumns, row: $0 / flowColumns) }
    self.block = block.prefix(Self.maximumRows).enumerated().map { Cell(item: $1, column: flowColumns, row: $0) }
  }

  /// A slot across the panel's `width`: its tile sits in the middle.
  public func pitch(width: CGFloat) -> CGFloat { width / CGFloat(max(1, columns)) }

  /// The scrolling part's width: its columns, or in one line what the block leaves.
  public func flowWidth(width: CGFloat) -> CGFloat { pitch(width: width) * CGFloat(isLine ? columns - block.count : flowColumns) }

  /// The block's frame in the panel (nil without one).
  public func blockFrame(width: CGFloat) -> CGRect? {
    guard !block.isEmpty else { return nil }
    let pitch = pitch(width: width)
    if isLine { return CGRect(x: width - pitch * CGFloat(block.count), y: 0, width: pitch * CGFloat(block.count), height: Self.slotHeight) }
    return CGRect(x: pitch * CGFloat(flowColumns), y: 0, width: pitch, height: CGFloat(block.count - 1) * Self.rowPitch + Self.slotHeight)
  }

  /// A scrolling tile's slot, in the scrolling part's own coordinates.
  public func flowSlot(_ cell: Cell, width: CGFloat) -> CGRect {
    let pitch = pitch(width: width)
    return CGRect(x: CGFloat(cell.column) * pitch, y: CGFloat(cell.row) * Self.rowPitch, width: pitch, height: Self.slotHeight)
  }

  /// A block tile's slot, in the block's own coordinates.
  public func blockSlot(_ cell: Cell, width: CGFloat) -> CGRect {
    let pitch = pitch(width: width)
    if isLine { return CGRect(x: CGFloat(cell.column - (columns - block.count)) * pitch, y: 0, width: pitch, height: Self.slotHeight) }
    return CGRect(x: 0, y: CGFloat(cell.row) * Self.rowPitch, width: pitch, height: Self.slotHeight)
  }

  /// The tiles in reading order: the scrolling ones, then the block's.
  public var order: [Item] { flow.map(\.item) + block.map(\.item) }
}
