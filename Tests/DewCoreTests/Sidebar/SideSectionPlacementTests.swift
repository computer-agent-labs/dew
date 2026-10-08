import CoreGraphics
import XCTest
@testable import DewCore

/// The Side section follows Main; under a long Main it sits on the list's bottom edge, as tall as its pages, and grows
/// with them up to 70 % of the window's height (mark 8). While a page is dragged it shows a drop area only when it's
/// empty, as Main: the size of Main's, and only once Main fills the list does it grow over Main's pages up to the mark.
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

  /// A real window: 1130 pt tall, the list from 199 pt to 1087 pt (888 pt); mark 8 is 791 pt from the window's top.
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

  /// Mark 8 in that window, from the list's top edge.
  private let mark: CGFloat = 1130 * 0.7 - 199

  func testAShortMainKeepsTheSideSectionRightUnderIt() {
    XCTAssertEqual(top(main: 154, side: side(2)), 154, "2 pages, the Main header and New Page: where it was")
    XCTAssertEqual(top(main: 154, side: side(20)), 154, "however many side pages")
    XCTAssertEqual(top(main: 0, side: side(1)), 0, "no Main rows")
  }

  /// One side page under a long Main: the Side section 114 pt tall on the list's
  /// bottom edge ("start here") instead of taking the 296 pt under the mark.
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
  /// Main's, not down to the footer (2026-10-08).
  func testWhileDraggingUnderAShortMainTheDropAreaIsTheSizeOfMains() {
    XCTAssertEqual(top(main: 154, side: dragSide, dragging: true), 154, "right under Main")
    XCTAssertFalse(grows(main: 154, side: dragSide), "its drop area as tall as its text needs")
    XCTAssertEqual(top(main: 888 - dragSide, side: dragSide, dragging: true), 888 - dragSide,
                   "Main down to where the Side section with its drop area just fits: still right under Main")
    XCTAssertFalse(grows(main: 888 - dragSide, side: dragSide))
  }

  /// Once Main fills the list the drop area grows over Main's pages under it, up to the mark (only once the
  /// main page list fills the visible area).
  func testWhileDraggingUnderALongMainTheDropAreaGrowsToTheMark() {
    XCTAssertEqual(top(main: 30_000, side: dragSide, dragging: true), mark, "its drop area fills the room under the mark")
    XCTAssertTrue(grows(main: 30_000, side: dragSide))
    XCTAssertEqual(top(main: 888 - dragSide + 1, side: dragSide, dragging: true), mark,
                   "the Side section with its drop area one point too tall to fit under Main")
    XCTAssertTrue(grows(main: 888 - dragSide + 1, side: dragSide))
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
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 199, listHeight: 158, window: 400), 81,
                   "two applet rows: on the mark, 81 pt into the list")
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 230, listHeight: 300, window: 400), 80,
                   "the mark 50 pt into the list: Main keeps 80")
    XCTAssertEqual(top(main: 2000, side: side(1), listTop: 230, listHeight: 300, window: 400), 300 - 114,
                   "one side page: on the bottom edge, Main keeps the rest")
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 247, listHeight: 110, window: 400), 36,
                   "three applet rows: the mark 33 pt in, but a 110 pt list only leaves Main 36 above the Side header and a row")
  }

  func testAShortWindowKeepsRoomForBothSections() {
    // The mark is above the list's top: Main keeps two rows.
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 300, listHeight: 300, window: 400), SideSectionPlacement.minimumMainHeight)
    // ... unless Main is shorter than that.
    XCTAssertEqual(top(main: 40, side: side(10), listTop: 300, listHeight: 300, window: 400), 40)
    // A list too short for both: the Side header and a row stay in it.
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 300, listHeight: 120, window: 400),
                   120 - SideSectionPlacement.minimumSideHeight)
    XCTAssertEqual(top(main: 2000, side: side(1), listTop: 300, listHeight: 120, window: 400),
                   120 - SideSectionPlacement.minimumSideHeight, "one page: its header and the page")
    XCTAssertEqual(top(main: 2000, side: side(10), listTop: 300, listHeight: 50, window: 400), 0)
  }

  func testAGrownDropAreaFillsTheRestOfTheSideSection() {
    // On the mark (296 pt to the footer), under the header: 262 pt.
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 296.5, others: 34), 262)
    // A short window with less room under the mark: never smaller than its text needs.
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 100, others: 34), 78)
  }

  // MARK: The Side section's rows

  func testTheSideSectionStartsAtItsHeader() {
    tab("a"); tab("s", side: true)
    let built = SidebarRowsBuilder.rows(for: ws, drag: nil)
    XCTAssertEqual(SidebarRowsBuilder.sideSectionStart(in: built), 3, "Main header, a, New Page, then the Side header")
  }

  func testWithoutADragTheSideSectionEndsWithItsNewPageRow() {
    tab("a"); tab("s", side: true)
    XCTAssertEqual(rows(), ["header.main", "tab", "create.main", "header.side", "tab", "create.side"])
  }

  func testWhileDraggingASideSectionWithPagesHasNoDropAreaAsMain() {
    let a = tab("a"); tab("b"); tab("s1", side: true); tab("s2", side: true)
    XCTAssertEqual(rows(drag: TabDragSession(draggingTab: a)),
                   ["header.main", "tab", "tab", "create.main", "header.side", "tab", "tab", "create.side"])
  }

  func testWhileDraggingAnEmptySideSectionIsItsHeaderAndDropArea() {
    let a = tab("a"); tab("b")
    XCTAssertEqual(rows(drag: TabDragSession(draggingTab: a)), ["header.main", "tab", "tab", "create.main", "header.side", "empty.side"])
  }
}
