import CoreGraphics
import XCTest
@testable import DewCore

/// The Side section follows Main; under a long Main it sits on the list's bottom edge, as tall as its pages, and grows
/// with them up to 70 % of the window's height. While a page is dragged it shows a drop area only when it's empty, as
/// Main does: the size of Main's, and only once Main fills the list does it grow over Main's pages, on the list's bottom
/// edge with room for the split screen's icon above its text, starting from the line drawn for it.
@MainActor
final class SideSectionPlacementTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
  }

  @discardableResult
  private func tab(_ n: String, side: Bool = false) -> BrowserTab {
    let t = Fixture.tab("https://\(n).com", title: n, in: ws)
    t.displayInSideView = side
    return t
  }

  private func rows(drag: TabDragSession? = nil) -> [String] {
    SidebarRowsBuilder.rows(for: ws, drag: drag).map(\.debugID).map { $0.hasPrefix("tab.") ? "tab" : $0 }
  }

  // MARK: Where the Side section starts

  /// The test window: 1130 pt tall, the list from 199 pt to 1087 pt (888 pt); mark 8 is 791 pt from the window's top.
  /// `side` is the Side section's rows (`dragSide` while a page is dragged and it shows its drop area).
  private func top(main: CGFloat, side: CGFloat, dragging: Bool = false, listTop: CGFloat = 199,
                   listHeight: CGFloat = 888, window: CGFloat = 1130) -> CGFloat {
    SideSectionPlacement.top(mainHeight: main, sideHeight: side, dragging: dragging, listTop: listTop,
                             listHeight: listHeight, windowHeight: window)
  }

  /// The Side section's rows with `pages` side pages: its header, the pages and its New Side Page row.
  private func side(_ pages: Int) -> CGFloat { 34 + CGFloat(pages) * 40 + 40 }

  /// An empty Side section's rows while a page is dragged: its header and its drop area as tall as its text needs (two
  /// lines, 78 pt, the height of Main's).
  private let dragSide: CGFloat = 34 + 78

  private func grows(main: CGFloat, side: CGFloat, listHeight: CGFloat = 888) -> Bool {
    SideSectionPlacement.dropAreaGrows(mainHeight: main, sideHeight: side, listHeight: listHeight)
  }

  /// Mark 8 in the test window, from the list's top edge.
  private let mark: CGFloat = 1130 * 0.7 - 199

  func testAShortMainKeepsTheSideSectionRightUnderIt() {
    XCTAssertEqual(top(main: 154, side: side(2)), 154, "2 pages, the Main header and New Page: where it was")
    XCTAssertEqual(top(main: 154, side: side(20)), 154, "however many side pages")
    XCTAssertEqual(top(main: 0, side: side(1)), 0, "no Main rows")
  }

  /// One side page under a long Main: the Side section 114 pt tall on the list's
  /// bottom edge instead of taking the 296 pt under the mark.
  func testALongMainPutsTheSideSectionOnTheListsBottomEdge() {
    XCTAssertEqual(top(main: 30_000, side: side(1)), 888 - 114, "the header, the page and New Side Page")
    XCTAssertEqual(top(main: 34 + 22 * 40 + 40, side: side(1)), 888 - 114, "the Day starter workspace: Main scrolls above it")
    XCTAssertEqual(top(main: 888 - 114 - 1, side: side(1)), 888 - 114 - 1, "Main just short of it: still right under Main")
    XCTAssertEqual(top(main: 888 - 114, side: side(1)), 888 - 114, "Main's last row on its header")
  }

  func testTheSideSectionGrowsWithItsPagesUpToMark8() {
    XCTAssertEqual(top(main: 30_000, side: side(2)), 888 - 154)
    XCTAssertEqual(top(main: 30_000, side: side(5)), 888 - 274, "5 pages: still under the mark")
    XCTAssertEqual(top(main: 30_000, side: side(6)), mark, "6 pages would reach above it: on the mark")
    XCTAssertEqual(top(main: 30_000, side: side(40)), mark, "the tallest it gets: it scrolls on its own")
    XCTAssertEqual(top(main: mark - 1, side: side(40)), mark - 1, "Main just above the mark: still under Main")
  }

  /// An empty Side section under a short Main while a page is dragged: right under Main, its drop area the size of
  /// Main's, not down to the footer.
  func testWhileDraggingUnderAShortMainTheDropAreaIsTheSizeOfMains() {
    XCTAssertEqual(top(main: 154, side: dragSide, dragging: true), 154, "right under Main")
    XCTAssertFalse(grows(main: 154, side: dragSide), "its drop area as tall as its text needs")
    XCTAssertEqual(top(main: 888 - dragSide, side: dragSide, dragging: true), 888 - dragSide,
                   "Main down to where the Side section with its drop area just fits: still right under Main")
    XCTAssertFalse(grows(main: 888 - dragSide, side: dragSide))
  }

  /// Only once Main fills the list does the drop area grow over Main's pages under it, on the list's bottom edge and
  /// only by the split screen's icon: its top on the line drawn for it, 980 pt from the window's top, not up to the
  /// mark.
  func testWhileDraggingUnderALongMainTheDropAreaGrowsByTheIconOnTheBottomEdge() {
    let grownSide = dragSide + SideSectionPlacement.dropAreaIconRoom
    XCTAssertEqual(top(main: 30_000, side: dragSide, dragging: true), 888 - grownSide, "on the bottom edge, 146 pt tall")
    XCTAssertEqual(199 + 888 - grownSide + 34 + 5, 980, "the drop area's outline from the window's top")
    XCTAssertTrue(grows(main: 30_000, side: dragSide))
    XCTAssertEqual(top(main: 888 - dragSide + 1, side: dragSide, dragging: true), 888 - grownSide,
                   "the Side section with its drop area one point too tall to fit under Main")
    XCTAssertTrue(grows(main: 888 - dragSide + 1, side: dragSide))
    XCTAssertEqual(top(main: 30_000, side: dragSide), 888 - dragSide, "not dragging: no room for the icon")
  }

  /// A window so short that the grown Side section would reach above the mark: on the mark, its drop area what's left
  /// under it (`dropAreaHeight`).
  func testWhileDraggingInAShortWindowTheMarkStopsTheGrownDropArea() {
    // 500 pt window, the list from 199 pt, 258 pt: the mark is 151 pt into the list, the grown section would start at 112.
    XCTAssertEqual(top(main: 30_000, side: dragSide, dragging: true, listHeight: 258, window: 500), 151)
    // 600 pt window, 358 pt list: the mark is 221 pt in, the grown section would start 9 pt above it at 212.
    XCTAssertEqual(top(main: 30_000, side: dragSide, dragging: true, listHeight: 358, window: 600), 221)
    // 700 pt window, 458 pt list: the mark is 291 pt in, the grown section fits under it from 312.
    XCTAssertEqual(top(main: 30_000, side: dragSide, dragging: true, listHeight: 458, window: 700), 458 - 146)
  }

  private func held(_ current: CGFloat, main: CGFloat = 30_000, grows: Bool = true, listHeight: CGFloat = 888,
                    window: CGFloat = 1130) -> CGFloat {
    SideSectionPlacement.heldTop(current: current, mainHeight: main, sideHeight: dragSide, grows: grows, listTop: 199,
                                 listHeight: listHeight, windowHeight: window)
  }

  /// While its drop area is the target the Side section stays where it is, unless the list shrinks under it (the Update
  /// ready card's 49 pt): it rises just enough to fit on the bottom edge as it is.
  func testAHeldSideSectionRisesOnlyWhenTheListShrinksUnderIt() {
    XCTAssertEqual(held(888 - 146), 888 - 146, "on the bottom edge, grown: stays")
    XCTAssertEqual(held(888 - 146, listHeight: 839), 839 - 146, "the card under the pages: up 49 pt, still grown")
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 146, others: 34), 78 + 34,
                   "so its drop area keeps the icon")
    XCTAssertEqual(held(888 - 146, listHeight: 938), 888 - 146, "a taller list: stays, its drop area filling the rest")
    XCTAssertEqual(held(650, listHeight: 839), 650, "already higher than it needs: stays")
    // Not grown, right under a 750 pt Main: up to fit at the height its text needs.
    XCTAssertEqual(held(750, main: 750, grows: false), 750)
    XCTAssertEqual(held(750, main: 750, grows: false, listHeight: 839), 839 - dragSide)
    // A short window: no higher than the mark, as `top` puts it.
    XCTAssertEqual(held(458 - 146, listHeight: 458, window: 700), 458 - 146)
    XCTAssertEqual(held(458 - 146, listHeight: 409, window: 700), 291, accuracy: 0.001, "on the mark")
    XCTAssertEqual(held(458 - 146, listHeight: 409, window: 700),
                   top(main: 30_000, side: dragSide, dragging: true, listHeight: 409, window: 700))
  }

  /// A Side section with pages shows no drop area while a page is dragged: it sits as it does without a drag, and grows
  /// with the slot where the page lands among its pages.
  func testWhileDraggingASideSectionWithPagesSitsAsItsRows() {
    XCTAssertEqual(top(main: 30_000, side: side(2)), 888 - 154, "on the bottom edge, as tall as its rows")
    XCTAssertEqual(top(main: 30_000, side: side(3)), 888 - 194, "a slot among its pages: one row taller")
    XCTAssertEqual(top(main: 154, side: side(3)), 154, "under a short Main: right under it")
  }

  func testTheMarkFollowsTheWindowsHeight() {
    // 800 pt window, same list top: the mark is 560 pt from the window's top.
    XCTAssertEqual(top(main: 2000, side: side(10), listHeight: 558, window: 800), 560 - 199)
    XCTAssertEqual(top(main: 2000, side: side(1), listHeight: 558, window: 800), 558 - 114, "one page: on the bottom edge")
  }

  /// The one place it goes below the mark with more pages than fit: a window so short that the mark is within Main's
  /// first two rows (the 400 pt minimum window with three applet rows puts the list's top at 247 pt and the mark 33 pt
  /// under it). Main keeps its two rows rather than shrinking to a sliver, or to nothing once the mark is above the
  /// list.
  func testTheMarkWithinMainsFirstTwoRowsKeepsThem() {
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 199, listHeight: 158, window: 400), 78,
                   "two applet rows: the mark 81 pt in, but a 158 pt list leaves Main 78 above the New Side Page button and a row")
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 230, listHeight: 300, window: 400), 80,
                   "the mark 50 pt into the list: Main keeps 80")
    XCTAssertEqual(top(main: 2000, side: side(1), listTop: 230, listHeight: 300, window: 400), 300 - 114,
                   "one side page: on the bottom edge, Main keeps the rest")
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 247, listHeight: 110, window: 400), 30,
                   "three applet rows: the mark 33 pt in, but a 110 pt list only leaves Main 30 above the New Side Page button and a row")
  }

  func testAShortWindowKeepsRoomForBothSections() {
    // The mark is above the list's top: Main keeps two rows.
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 300, listHeight: 300, window: 400), SideSectionPlacement.minimumMainHeight)
    // ... unless Main is shorter than that.
    XCTAssertEqual(top(main: 40, side: side(10), listTop: 300, listHeight: 300, window: 400), 40)
    // A list too short for both: the Side section's button and a row stay in it.
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 300, listHeight: 120, window: 400),
                   120 - SideSectionPlacement.minimumSideHeight)
    XCTAssertEqual(top(main: 2000, side: side(1), listTop: 300, listHeight: 120, window: 400),
                   120 - SideSectionPlacement.minimumSideHeight, "one page: its New Side Page button and the page")
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 300, listHeight: 50, window: 400), 0)
  }

  func testAGrownDropAreaFillsTheRestOfTheSideSection() {
    // On the bottom edge (146 pt to the footer), under the header: its text and the icon.
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 146, others: 34), 78 + 34)
    // On the mark in a short window, a little less: the icon no longer fits (`EmptyTabsDropAreaView`).
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 137.5, others: 34), 103)
    // Less room still: never smaller than its text needs.
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 100, others: 34), 78)
  }

  // MARK: The Side section's rows

  func testTheSideSectionStartsAtItsLabel() {
    tab("a"); tab("s", side: true)
    let built = SidebarRowsBuilder.rows(for: ws, drag: nil)
    XCTAssertEqual(SidebarRowsBuilder.sideSectionStart(in: built), 4, "Main's label, the hairline, New Main Page, a, then the Side label")
  }

  func testWithoutADragTheSideSectionIsItsLabelItsNewPageRowAndItsPages() {
    tab("a"); tab("s", side: true)
    XCTAssertEqual(rows(), ["header.main", "actions", "create.main", "tab", "header.side", "create.side", "tab"])
  }

  func testWhileDraggingASideSectionWithPagesHasNoDropAreaAsMain() {
    let a = tab("a"); tab("b"); tab("s1", side: true); tab("s2", side: true)
    XCTAssertEqual(rows(drag: TabDragSession(draggingTab: a)),
                   ["header.main", "lockDrop", "actions", "create.main", "tab", "tab", "header.side", "create.side", "tab", "tab"])
  }

  func testWhileDraggingAnEmptySideSectionIsItsDropArea() {
    let a = tab("a"); tab("b")
    XCTAssertEqual(rows(drag: TabDragSession(draggingTab: a)),
                   ["header.main", "lockDrop", "actions", "create.main", "tab", "tab", "header.side", "empty.side"])
  }
}
