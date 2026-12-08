import CoreGraphics
import XCTest
@testable import DewCore

/// The New Page row kept in view, anchored to the top of the page list, with the line right above it anchored too:
/// where the rows are, and
/// where the unit's copy sits while its rows are out of view.
@MainActor
final class StickyCreatePageRowTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
  }

  @discardableResult
  private func tab(_ n: String, side: Bool = false, pinned: Bool = false) -> BrowserTab {
    let t = Fixture.tab("https://\(n).com", title: n, in: ws)
    t.displayInSideView = side
    t.pinned = pinned
    return t
  }

  private func rows(drag: TabDragSession? = nil) -> [SidebarRow] {
    SidebarRowsBuilder.rows(for: ws, drag: drag)
  }

  private func kinds(_ rows: [SidebarRow]) -> [String] {
    rows.map { $0.debugID.hasPrefix("tab.") ? "tab" : $0.debugID }
  }

  // MARK: Where the rows are

  func testTheButtonIsTheFirstRowOfThePagesRightUnderTheHairline() {
    tab("a"); tab("b")
    let rows = rows()
    XCTAssertEqual(kinds(rows), ["actions", "create.main", "tab", "tab"])
    XCTAssertEqual(StickyCreatePageRow.anchors(in: rows), [.init(section: .main, row: 0, count: 2)], "the hairline and the button, one unit")
  }

  /// The person hid the New Page row (`ButtonLayout.Part.newPageRow`, through Dew Agent): no New Page rows in either section,
  /// so nothing pins; the tour's step keeps its own.
  func testTheNewPageRowHiddenLeavesNoButton() {
    tab("a"); tab("s1", side: true)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: nil, hidesCreatePage: true)
    XCTAssertEqual(kinds(rows), ["header.main", "actions", "tab", "header.side", "tab"])
    XCTAssertEqual(StickyCreatePageRow.anchors(in: rows), [])
    ws.liveState.showsSections = true
    XCTAssertTrue(kinds(SidebarRowsBuilder.rows(for: ws, drag: nil, hidesCreatePage: true)).contains("create.main"), "the tour's step")
  }

  func testThePinnedSectionIsAboveTheHairlineAndTheButtonUnderIt() {
    tab("a"); let l = tab("l", pinned: true); tab("b")
    let rows = rows()
    XCTAssertEqual(kinds(rows), ["tab", "actions", "create.main", "tab", "tab"])
    XCTAssertEqual(rows.first?.tab, l, "the locked page first, wherever it is in the list")
    XCTAssertEqual(StickyCreatePageRow.anchors(in: rows), [.init(section: .main, row: 1, count: 2)])
  }

  /// Next to a Side section each list has its label again: without them the two lists are hard to tell apart.
  func testEachSectionHasItsLabelThenItsButton() {
    tab("a"); tab("b"); tab("s1", side: true); tab("s2", side: true)
    let rows = rows()
    XCTAssertEqual(kinds(rows), ["header.main", "actions", "create.main", "tab", "tab", "header.side", "create.side", "tab", "tab"])
    XCTAssertEqual(SidebarRowsBuilder.sideSectionStart(in: rows), 5)
    XCTAssertEqual(StickyCreatePageRow.anchors(in: Array(rows[..<5])), [.init(section: .main, row: 1, count: 2)])
    XCTAssertEqual(StickyCreatePageRow.anchors(in: Array(rows[5...])), [.init(section: .side, row: 1)], "the Side section has no line")
  }

  /// The Side section has no line (nothing is pinned there, `PinnedSection.canPin`): a side page still pinned from a Mac
  /// on an earlier build shows in its place among the others, under the button, which is anchored alone.
  func testTheSideSectionHasNoLineEvenWithAPinnedSidePage() {
    tab("a"); tab("s1", side: true); let l = tab("s2", side: true, pinned: true)
    let rows = rows()
    XCTAssertEqual(kinds(rows), ["header.main", "actions", "create.main", "tab", "header.side", "create.side", "tab", "tab"])
    XCTAssertEqual(rows[7].tab, l, "in its place")
    XCTAssertEqual(StickyCreatePageRow.anchors(in: Array(rows[4...])), [.init(section: .side, row: 1)])
  }

  func testWhileDraggingTheLabelsShowAndAnEmptySideSectionIsItsDropArea() {
    let a = tab("a"); tab("b")
    let rows = rows(drag: TabDragSession(draggingTab: a))
    XCTAssertEqual(kinds(rows), ["header.main", "lockDrop", "actions", "create.main", "tab", "tab", "header.side", "empty.side"])
    XCTAssertEqual(StickyCreatePageRow.anchors(in: rows), [.init(section: .main, row: 2, count: 2)])
    XCTAssertEqual(SidebarRowsBuilder.sideSectionStart(in: rows), 6)
  }

  /// "Drop here to lock" shows for a page that isn't above the hairline, not for one that is.
  func testThePinDropAreaShowsForAPageUnderTheHairlineOnly() {
    tab("a"); let l = tab("l", pinned: true)
    XCTAssertFalse(kinds(rows(drag: TabDragSession(draggingTab: l))).contains("lockDrop"))
    XCTAssertFalse(kinds(rows()).contains("lockDrop"), "nor without a drag once a page is locked")
  }

  /// With a pinned page there's no "Drop here to lock" in a drag (2026-12-06): a page shown in the Pinned section stands
  /// among the pinned rows, and no area or room comes and goes to move the hairline. With nothing pinned the area shows,
  /// and with no pinned page to place a slot by it's where the page lands.
  func testWithAPinnedPageAPageShownInThePinnedSectionStandsAmongThemAndNoAreaShows() {
    let l = tab("l", pinned: true); let a = tab("a"); tab("b")
    let drag = TabDragSession(draggingTab: a)
    drag.enterPinnedSection(in: ws)
    var shown = rows(drag: drag)
    XCTAssertEqual(kinds(shown), ["header.main", "tab", "tab", "actions", "create.main", "tab", "header.side", "empty.side"])
    XCTAssertEqual(shown[2].tab, a, "the page at the Pinned section's end")
    XCTAssertEqual(drag.hoveredTarget, .pinnedSection)

    // Among the pinned pages, the same.
    XCTAssertTrue(drag.updateVertical(over: l, fractionY: 0.2))
    shown = rows(drag: drag)
    XCTAssertEqual(kinds(shown).prefix(4), ["header.main", "tab", "tab", "actions"])
    XCTAssertEqual(shown[1].tab, a)

    // Under the hairline again: still no area.
    drag.enterCreatePage(section: .main, in: ws)
    XCTAssertEqual(kinds(rows(drag: drag)).prefix(4), ["header.main", "tab", "actions", "create.main"])

    l.pinned = false
    let alone = TabDragSession(draggingTab: a)
    alone.enterPinnedSection(in: ws)
    XCTAssertNil(alone.draggedPosition, "no pinned page to place a slot by")
    XCTAssertTrue(kinds(rows(drag: alone)).contains("lockDrop"), "nothing pinned: the area shows and is the target")
  }

  /// A workspace without pages has only the button: an empty workspace doesn't need the line.
  func testAnEmptyWorkspaceHasOnlyTheButton() {
    XCTAssertEqual(kinds(rows()), ["create.main"])
    XCTAssertEqual(StickyCreatePageRow.anchors(in: rows()), [.init(section: .main, row: 0)])
    tab("a")
    XCTAssertEqual(kinds(rows()), ["actions", "create.main", "tab"])
  }

  // MARK: Where the copy sits on the bottom edge (40 pt row, 400 pt part)

  private func sticky(_ naturalTop: CGFloat, viewport: CGFloat = 400) -> CGFloat? {
    StickyCreatePageRow.stickyTop(naturalTop: naturalTop, height: 40, viewport: viewport)
  }

  func testInViewOrScrolledPastItIsNotPinnedOnTheBottomEdge() {
    XCTAssertNil(sticky(300), "above the bottom edge")
    XCTAssertNil(sticky(360), "exactly on the bottom edge")
    XCTAssertNil(sticky(360.4), "within half a point")
    XCTAssertNil(sticky(-100), "scrolled past at the top: the top edge's copy (StickySectionHeader)")
  }

  func testBelowTheBottomEdgeItsCopySitsThere() {
    XCTAssertEqual(sticky(361), 360, "cut by a point")
    XCTAssertEqual(sticky(5000), 360, "far below, under a long Locked section")
    XCTAssertNil(sticky(500, viewport: 40), "no room above the row")
  }

  /// Scrolling a list of 20 pinned pages and 30 others through a 500 pt part, a point at a time: the hairline and the
  /// button (34 + 40 pt), or their copy on the bottom edge and then on the top edge, never jump and are always in view.
  func testScrollingThroughALongPinnedSectionKeepsTheButtonInView() {
    for i in 0..<20 { tab("l\(i)", pinned: true) }
    for i in 0..<30 { tab("m\(i)") }
    let rows = rows()
    let heights: [CGFloat] = rows.map { if case .actions = $0.kind { return 34 } else { return 40 } }
    var tops: [CGFloat] = [0]
    for h in heights { tops.append(tops.last! + h) }
    let viewport: CGFloat = 500
    let anchor = try! XCTUnwrap(StickyCreatePageRow.anchors(in: rows).first)
    XCTAssertEqual(anchor.row, 20, "the hairline's row: the unit's first")
    XCTAssertEqual(anchor.count, 2)
    var previous: CGFloat?
    for offset in stride(from: CGFloat(0), through: tops.last! - viewport, by: 1) {
      let natural = tops[anchor.row] - offset
      let bottom = StickyCreatePageRow.stickyTop(naturalTop: natural, height: 74, viewport: viewport)
      let top = StickySectionHeader.sticky(headers: [(index: anchor.row, top: tops[anchor.row])], height: 74, offset: offset)
      XCTAssertFalse(bottom != nil && top != nil, "one copy at a time, offset \(offset)")
      let shown = bottom ?? top?.top ?? natural
      XCTAssertGreaterThanOrEqual(shown, 0, "in view, offset \(offset)")
      XCTAssertLessThanOrEqual(shown, viewport - 74 + 0.5, "in view, offset \(offset)")
      if let previous { XCTAssertLessThanOrEqual(abs(shown - previous), 1.001, "jumped at offset \(offset)") }
      previous = shown
    }
  }
}
