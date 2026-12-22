import CoreGraphics
import XCTest
@testable import DewCore

/// While a page is dragged the Side section shows a drop area only when it's empty, as Main does: the size of Main's, and
/// only once Main fills the list does it grow over Main's pages, with room for the split screen's icon above its text.
/// (Where the section sits: `SidebarSectionSharesTests`.)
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

  // MARK: The drop area

  /// In an 888 pt list, an empty Side section's label and its drop area as tall as its text needs (112 pt) under Main's
  /// rows: it grows only once the two no longer fit.
  func testTheDropAreaGrowsOnlyOnceMainFillsTheList() {
    func grows(main: CGFloat) -> Bool { SideSectionPlacement.dropAreaGrows(mainHeight: main, sideHeight: 112, listHeight: 888) }
    XCTAssertFalse(grows(main: 154))
    XCTAssertFalse(grows(main: 888 - 112), "it just fits under Main")
    XCTAssertTrue(grows(main: 888 - 112 + 1), "one point too tall")
  }

  func testAGrownDropAreaFillsTheRestOfTheSideSection() {
    // On the bottom edge (146 pt to the footer), under the header: its text and the icon.
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 146, others: 34), 78 + 34)
    // In a short window, a little less: the icon no longer fits (`EmptyTabsDropAreaView`).
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 137.5, others: 34), 103)
    // Less room still: never smaller than its text needs.
    XCTAssertEqual(SideSectionPlacement.dropAreaHeight(natural: 78, sideHeight: 100, others: 34), 78)
  }

  // MARK: The Side section's rows

  func testTheSideSectionStartsAtItsLabel() {
    tab("a"); tab("s", side: true)
    let built = SidebarRowsBuilder.rows(for: ws, drag: nil)
    XCTAssertEqual(SidebarRowsBuilder.sideSectionStart(in: built), 4,
                   "Main's label, the hairline, New Main Page, a, then the Side label")
  }

  func testWithoutADragTheSideSectionIsItsLabelItsNewPageRowAndItsPages() {
    tab("a"); tab("s", side: true)
    XCTAssertEqual(rows(), ["header.main", "actions", "create.main", "tab", "header.side", "create.side", "tab"])
  }

  func testWhileDraggingASideSectionWithPagesHasNoDropAreaAsMain() {
    let a = tab("a"); tab("b"); tab("s1", side: true); tab("s2", side: true)
    XCTAssertEqual(rows(drag: TabDragSession(draggingTab: a)),
                   ["header.main", "lockDrop", "create.main", "tab", "tab", "header.side", "create.side", "tab", "tab"])
  }
}
