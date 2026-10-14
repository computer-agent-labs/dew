import CoreGraphics

/// The applets' grid above the pages (`AppletsSectionView`): places (applets, then a "+" or a page's drop slot) in rows
/// of three, row by row. Four places share one row of four instead of three and one on a row of its own
/// (2026-10-01), while each tile stays at least as wide as it is tall; a narrower sidebar keeps three and one. Five or six
/// go back to rows of three. The outer tiles sit on a selected page's edges: `width` is the grid's, and the columns
/// share what's left after the tiles (`columnSpacing`). A resize drag past the narrowest sidebar (letting go there hides
/// it) hides the columns that no longer fit and the rest grow to fill the row (`shownColumns`).
public enum AppletGrid {
  public static let tileHeight: CGFloat = 42
  /// Between the rows.
  public static let rowSpacing: CGFloat = 6
  /// The narrowest a tile gets in a row of four (as wide as it is tall).
  public static let minFourTileWidth: CGFloat = tileHeight
  /// The grid at the narrowest sidebar: the sidebar less its workspace column (44 pt) and three 8 pt margins
  /// (`SidebarView`).
  public static let narrowestWidth: CGFloat = Metrics.sidebarMinWidth - Metrics.workspaceTilePitch - 3 * 8
  /// The narrowest a tile gets: in a row of three at the narrowest sidebar (36.7 pt).
  public static let minTileWidth: CGFloat = tileWidth(columns: 3, width: narrowestWidth)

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
    frames(places: places, width: width, shownColumns: shownColumns(width: width))
  }

  /// Each place's frame with `shownColumns` columns shown (the section's, which follows the width a moment later: the
  /// places change with the tiles that show). Past the narrowest sidebar the shown columns share the row, never
  /// narrower than `minTileWidth`; a hidden column's places sit at their narrowest on the row's right edge, where a
  /// column shows again.
  public static func frames(places: Int, width: CGFloat, shownColumns: Int?) -> [CGRect] {
    let columns = columns(places: places, width: width)
    let gap = columnSpacing(columns: columns)
    let shown = min(columns, shownColumns ?? columns)
    let tile = shown > 0 ? max(minTileWidth, (width - CGFloat(shown - 1) * gap) / CGFloat(shown)) : minTileWidth
    return (0..<places).map { i in
      let column = i % columns
      let y = CGFloat(i / columns) * (tileHeight + rowSpacing)
      guard column < shown else { return CGRect(x: max(0, width - minTileWidth), y: y, width: minTileWidth, height: tileHeight) }
      return CGRect(x: CGFloat(column) * (tile + gap), y: y, width: tile, height: tileHeight)
    }
  }

  /// How many columns show in a grid `width` wide: nil (all of them) from the narrowest sidebar up. Narrower, while a
  /// resize drag is on its way to hiding the sidebar, the columns whose tiles would be narrower than `minTileWidth` hide
  /// instead of squeezing into slivers (report, 2026-10-13), the last first, as a page's title does. So the last
  /// column hides right where letting go would hide the sidebar (2026-10-13). The rows stay, so the pages below
  /// don't move.
  public static func shownColumns(width: CGFloat) -> Int? {
    guard width < narrowestWidth else { return nil }
    let gap = columnSpacing(columns: 3)
    // Three need the narrowest width.
    return max(0, min(2, Int(((width + gap) / (minTileWidth + gap)).rounded(.down))))
  }

  /// Whether `place` shows while `shownColumns` columns do (rows of three then).
  public static func isShown(place: Int, shownColumns: Int?) -> Bool {
    shownColumns.map { place % 3 < $0 } ?? true
  }

  /// Whether `place` shows in a grid `width` wide.
  public static func isShown(place: Int, width: CGFloat) -> Bool {
    isShown(place: place, shownColumns: shownColumns(width: width))
  }

  /// The shown place whose tile contains `point` (grid coordinates, top-left origin); nil in a gap or outside. The places
  /// stay put while the tiles change order, so a dragged tile's target doesn't depend on where the tiles were last drawn.
  public static func place(at point: CGPoint, places: Int, width: CGFloat) -> Int? {
    let tiles = frames(places: places, width: width)
    return tiles.indices.first { tiles[$0].contains(point) && isShown(place: $0, width: width) }
  }

  /// A page dragged over `applets` applets takes the next place when that doesn't add a row (a new row would move the
  /// list under the pointer; the tiles' outline is the drop zone then): a free place in the last row, or a fourth beside
  /// three when four fit in a row.
  public static func dropSlotKeepsRows(applets: Int, width: CGFloat) -> Bool {
    rows(places: applets + 1, width: width) == rows(places: applets, width: width)
  }
}
