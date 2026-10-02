import CoreGraphics

/// The applets' grid above the pages (`AppletsSectionView`): places (applets, then a "+" or a page's drop slot) in rows
/// of three, row by row. Four places share one row of four instead of three and one on a row of its own
/// (2026-10-01), while each tile stays at least as wide as it is tall; a narrower sidebar keeps three and one. Five or six
/// go back to rows of three. The outer tiles sit on a selected page's edges: `width` is the grid's, and the columns
/// share what's left after the tiles (`columnSpacing`).
public enum AppletGrid {
  public static let tileHeight: CGFloat = 42
  /// Between the rows.
  public static let rowSpacing: CGFloat = 6
  /// The narrowest a tile gets in a row of four (as wide as it is tall).
  public static let minFourTileWidth: CGFloat = tileHeight

  /// Between the columns: `rowSpacing` plus the favicons' inset at both ends of the row, shared by its gaps (16 pt for
  /// three columns, 12.7 for four).
  public static func columnSpacing(columns: Int) -> CGFloat {
    rowSpacing + 2 * Metrics.tabContentInset / CGFloat(max(1, columns - 1))
  }

  public static func tileWidth(columns: Int, width: CGFloat) -> CGFloat {
    (width - CGFloat(columns - 1) * columnSpacing(columns: columns)) / CGFloat(columns)
  }

  /// Four tiles fit in one row `width` wide.
  public static func fitsFourInARow(width: CGFloat) -> Bool {
    tileWidth(columns: 4, width: width) >= minFourTileWidth
  }

  public static func columns(places: Int, width: CGFloat) -> Int {
    places == 4 && fitsFourInARow(width: width) ? 4 : 3
  }

  public static func rows(places: Int, width: CGFloat) -> Int {
    let columns = columns(places: places, width: width)
    return (max(1, places) + columns - 1) / columns
  }

  public static func height(places: Int, width: CGFloat) -> CGFloat {
    let rows = rows(places: places, width: width)
    return CGFloat(rows) * tileHeight + CGFloat(rows - 1) * rowSpacing
  }

  /// Each place's frame in the grid (origin at its top-left), row by row.
  public static func frames(places: Int, width: CGFloat) -> [CGRect] {
    let columns = columns(places: places, width: width)
    let tile = tileWidth(columns: columns, width: width)
    let gap = columnSpacing(columns: columns)
    return (0..<places).map { i in
      CGRect(x: CGFloat(i % columns) * (tile + gap), y: CGFloat(i / columns) * (tileHeight + rowSpacing), width: tile, height: tileHeight)
    }
  }

  /// The place whose tile contains `point` (grid coordinates, top-left origin); nil in a gap or outside. The places stay
  /// put while the tiles change order, so a dragged tile's target doesn't depend on where the tiles were last drawn.
  public static func place(at point: CGPoint, places: Int, width: CGFloat) -> Int? {
    frames(places: places, width: width).firstIndex { $0.contains(point) }
  }

  /// A page dragged over `applets` applets takes the next place when that doesn't add a row (a new row would move the
  /// list under the pointer; the tiles' outline is the drop zone then): a free place in the last row, or a fourth beside
  /// three when four fit in a row.
  public static func dropSlotKeepsRows(applets: Int, width: CGFloat) -> Bool {
    rows(places: applets + 1, width: width) == rows(places: applets, width: width)
  }
}
