import XCTest
@testable import DewCore

/// The favorites' grid: four share one row instead of three and one on a row of its own, five go back to
/// rows of three, and a sidebar too narrow for four tiles as wide as they are tall keeps three and one.
final class FavoriteGridTests: XCTestCase {
  /// The grid at the default sidebar width (315 pt): the pills' edges, 247 pt apart.
  let wide: CGFloat = 247
  /// At the narrowest sidebar (180 pt).
  let narrow: CGFloat = 112

  func testFourShareOneRowAndFiveGoBackToRowsOfThree() {
    XCTAssertEqual((1...6).map { FavoriteGrid.columns(places: $0, width: wide) }, [3, 3, 3, 4, 3, 3])
    XCTAssertEqual((1...6).map { FavoriteGrid.rows(places: $0, width: wide) }, [1, 1, 1, 1, 2, 2])
    XCTAssertEqual(FavoriteGrid.height(places: 4, width: wide), 42)
    XCTAssertEqual(FavoriteGrid.height(places: 5, width: wide), 92)
  }

  func testTheOuterTilesStayOnThePillsEdgesInEveryRow() {
    for places in 1...6 {
      let frames = FavoriteGrid.frames(places: places, width: wide)
      XCTAssertEqual(frames.first?.minX, 0)
      let columns = FavoriteGrid.columns(places: places, width: wide)
      XCTAssertEqual(frames[min(places, columns) - 1].maxX, wide, accuracy: 0.001, "\(places) places")
    }
    // Every gap is 8 pt, between the columns of three or four and between the rows.
    let five = FavoriteGrid.frames(places: 5, width: wide)
    XCTAssertEqual(five[1].minX - five[0].maxX, 8, accuracy: 0.001)
    XCTAssertEqual(five[3].minY - five[0].maxY, 8, accuracy: 0.001)
    let four = FavoriteGrid.frames(places: 4, width: wide)
    XCTAssertEqual(four[1].minX - four[0].maxX, 8, accuracy: 0.001)
    XCTAssertEqual(Set(four.map(\.minY)), [0], "one row")
    XCTAssertGreaterThan(four[0].width, 50)
  }

  /// One favorite and the "+": the favorite takes the place of two columns, the "+" stays in the third at
  /// the row's end. Two favorites and the "+" fill the row as before.
  func testOneFavoriteSpansTwoColumnsAndThePlusStaysAtTheEnd() {
    let two = FavoriteGrid.frames(places: 2, width: wide), three = FavoriteGrid.frames(places: 3, width: wide)
    XCTAssertEqual(two[0].minX, 0)
    XCTAssertEqual(two[0].maxX, three[1].maxX, accuracy: 0.001, "over the first two columns")
    XCTAssertEqual(two[1], three[2], "the \"+\" in the third")
    XCTAssertEqual(Set(three.map(\.width)).count, 1, "two applets and the \"+\": one width")
    XCTAssertEqual(FavoriteGrid.frames(places: 1, width: wide)[0], CGRect(x: 0, y: 0, width: wide, height: FavoriteGrid.tileHeight),
                   "a place alone: the whole row")
    XCTAssertEqual(FavoriteGrid.place(at: CGPoint(x: three[1].midX, y: three[1].midY), places: 2, width: wide), 0,
                   "the second column is the applet's")
    XCTAssertEqual(FavoriteGrid.place(at: CGPoint(x: two[1].midX, y: two[1].midY), places: 2, width: wide), 1)
    // Past the narrowest sidebar the "+" hides with the third column and the favorite fills the row.
    for width in [FavoriteGrid.narrowestWidth - 0.5, 84] {
      let frames = FavoriteGrid.frames(places: 2, width: width)
      XCTAssertEqual(frames[0], CGRect(x: 0, y: 0, width: width, height: FavoriteGrid.tileHeight), "at \(width)")
      XCTAssertEqual((0..<2).map { FavoriteGrid.isShown(place: $0, places: 2, width: width) }, [true, false], "at \(width)")
    }
  }

  func testANarrowSidebarKeepsThreeAndOne() {
    XCTAssertFalse(FavoriteGrid.fitsFourInARow(width: narrow))
    XCTAssertEqual(FavoriteGrid.columns(places: 4, width: narrow), 3)
    XCTAssertEqual(FavoriteGrid.rows(places: 4, width: narrow), 2)
    // Four fit while each tile is at least as wide as it is tall.
    let threshold = 4 * FavoriteGrid.tileHeight + 3 * FavoriteGrid.columnSpacing(columns: 4)
    XCTAssertTrue(FavoriteGrid.fitsFourInARow(width: threshold))
    XCTAssertFalse(FavoriteGrid.fitsFourInARow(width: threshold - 0.5))
  }

  func testThePlaceUnderAPointIsTheGridsNotTheTilesLastFrames() {
    let frames = FavoriteGrid.frames(places: 5, width: wide)
    XCTAssertEqual(FavoriteGrid.place(at: CGPoint(x: frames[2].midX, y: frames[2].midY), places: 5, width: wide), 2)
    XCTAssertEqual(FavoriteGrid.place(at: CGPoint(x: frames[4].midX, y: frames[4].midY), places: 5, width: wide), 4)
    XCTAssertNil(FavoriteGrid.place(at: CGPoint(x: frames[0].maxX + 2, y: frames[0].midY), places: 5, width: wide), "the gap between tiles")
    XCTAssertNil(FavoriteGrid.place(at: CGPoint(x: frames[0].midX, y: -3), places: 5, width: wide), "above the grid")
  }

  /// Dragged narrower than the narrowest sidebar (letting go there hides it), the columns whose tiles would be narrower
  /// than there hide (they'd be tall slivers), the first right there, and the rest grow to fill the row; the rows stay.
  func testPastTheNarrowestSidebarTheLastColumnsHideAndTheRestGrow() {
    XCTAssertEqual(FavoriteGrid.narrowestWidth, narrow)
    XCTAssertNil(FavoriteGrid.shownColumns(width: narrow), "all of them at the narrowest sidebar")
    XCTAssertNil(FavoriteGrid.shownColumns(width: wide))
    let tile = FavoriteGrid.minTileWidth, gap = FavoriteGrid.columnSpacing(columns: 3)
    XCTAssertEqual(FavoriteGrid.frames(places: 6, width: narrow)[0].width, tile, accuracy: 0.001)
    XCTAssertEqual(FavoriteGrid.shownColumns(width: narrow - 0.5), 2, "the last column hides where letting go hides the sidebar")
    XCTAssertEqual(FavoriteGrid.shownColumns(width: 2 * tile + gap + 0.5), 2)
    XCTAssertEqual(FavoriteGrid.shownColumns(width: 2 * tile + gap - 0.5), 1)
    XCTAssertEqual(FavoriteGrid.shownColumns(width: tile - 0.5), 0)
    for width in stride(from: CGFloat(10), to: narrow, by: 0.5) {
      let frames = FavoriteGrid.frames(places: 6, width: width)
      XCTAssertEqual(FavoriteGrid.height(places: 6, width: width), 92, "the rows stay")
      let shown = (0..<3).filter { FavoriteGrid.isShown(place: $0, places: 6, width: width) }.map { frames[$0] }
      XCTAssertEqual(shown.count, FavoriteGrid.shownColumns(width: width))
      XCTAssertEqual((3..<6).filter { FavoriteGrid.isShown(place: $0, places: 6, width: width) }.map { frames[$0] },
                     shown.map { $0.offsetBy(dx: 0, dy: FavoriteGrid.tileHeight + FavoriteGrid.rowSpacing) },
                     "the second row's like the first at \(width)")
      guard let first = shown.first, let last = shown.last else { continue }
      XCTAssertEqual(first.minX, 0, accuracy: 0.001)
      XCTAssertEqual(last.maxX, width, accuracy: 0.001, "filling the row at \(width)")
      XCTAssertEqual(Set(shown.map(\.width)).count, 1, "one width at \(width)")
      XCTAssertGreaterThanOrEqual(first.width, tile - 0.001, "never narrower than at the narrowest sidebar, at \(width)")
      if shown.count == 2 { XCTAssertEqual(shown[1].minX - shown[0].maxX, gap, accuracy: 0.001) }
    }
    // Two columns (a 175 pt sidebar), each (107 − 8) / 2 wide; a hidden place takes no drop.
    let frames = FavoriteGrid.frames(places: 6, width: 107)
    XCTAssertEqual((0..<6).filter { FavoriteGrid.isShown(place: $0, places: 6, width: 107) }, [0, 1, 3, 4])
    XCTAssertEqual(frames[0].width, 49.5, accuracy: 0.001)
    XCTAssertEqual(FavoriteGrid.place(at: CGPoint(x: frames[4].midX, y: frames[4].midY), places: 6, width: 107), 4)
    XCTAssertNil(FavoriteGrid.place(at: CGPoint(x: frames[0].midX, y: -3), places: 6, width: 107))
    // About a 132 pt sidebar (a 64 pt grid): one column, the whole row.
    XCTAssertEqual((0..<6).filter { FavoriteGrid.isShown(place: $0, places: 6, width: 64) }, [0, 3])
    XCTAssertEqual(FavoriteGrid.frames(places: 6, width: 64)[0], CGRect(x: 0, y: 0, width: 64, height: FavoriteGrid.tileHeight))
  }

  /// The "+" takes a free place in the favorites' last row, with five too:
  /// never a new row, nor a fourth that would squeeze three into a row of four.
  func testThePlusTakesAFreePlaceInTheLastRow() {
    let six = BrowserLibrary.defaultFavoriteLimit
    XCTAssertEqual((0...6).map { FavoriteGrid.places(favorites: $0, limit: six, width: wide) }, [0, 2, 3, 3, 4, 6, 6],
                   "wide: four in a row of four have none")
    XCTAssertEqual((0...6).map { FavoriteGrid.places(favorites: $0, limit: six, width: narrow) }, [0, 2, 3, 3, 5, 6, 6],
                   "narrow: three and one, and the \"+\" beside that one")
    for width in [wide, narrow] {
      for favorites in 1...BrowserLibrary.favoriteCeiling {
        let places = FavoriteGrid.places(favorites: favorites, limit: BrowserLibrary.favoriteCeiling, width: width)
        XCTAssertEqual(FavoriteGrid.rows(places: places, width: width), FavoriteGrid.rows(places: favorites, width: width),
                       "\(favorites) at \(width)")
        XCTAssertEqual(FavoriteGrid.columns(places: places, width: width), FavoriteGrid.columns(places: favorites, width: width),
                       "\(favorites) at \(width)")
      }
    }
    let plus = FavoriteGrid.frames(places: FavoriteGrid.places(favorites: 5, limit: six, width: wide), width: wide)[5]
    XCTAssertEqual(plus.minY, FavoriteGrid.tileHeight + FavoriteGrid.rowSpacing, "five: the \"+\" in the second row")
    XCTAssertEqual(plus.maxX, wide, accuracy: 0.001, "at its end")
  }

  /// More "Favorite rows": the "+" past six in the last row's free place, never starting a row (six with room for nine
  /// have none, as three with room for six); at the limit none. A set past its limit (the rows went down) keeps every
  /// favorite, in rows of three, with no "+".
  func testMoreRowsGrowTheGridAndFewerKeepEveryFavorite() {
    XCTAssertEqual((6...9).map { FavoriteGrid.places(favorites: $0, limit: 9, width: wide) }, [6, 8, 9, 9])
    XCTAssertEqual((9...12).map { FavoriteGrid.places(favorites: $0, limit: 12, width: wide) }, [9, 11, 12, 12])
    XCTAssertEqual(FavoriteGrid.rows(places: 12, width: wide), 4)
    XCTAssertEqual(FavoriteGrid.height(places: 12, width: wide), 4 * FavoriteGrid.tileHeight + 3 * FavoriteGrid.rowSpacing)
    for favorites in 7...BrowserLibrary.favoriteCeiling {
      XCTAssertEqual(FavoriteGrid.places(favorites: favorites, limit: 6, width: wide), favorites, "\(favorites) past six: all, no \"+\"")
    }
    XCTAssertEqual(FavoriteGrid.rows(places: FavoriteGrid.places(favorites: 8, limit: 6, width: narrow), width: narrow), 3)
  }
}
