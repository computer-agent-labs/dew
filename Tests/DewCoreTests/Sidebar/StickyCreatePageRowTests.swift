import CoreGraphics
import XCTest
@testable import DewCore

/// The New Page row pinned to the list's bottom edge (2026-10-01): which rows pin, and where.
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
  private func tab(_ n: String, side: Bool = false) -> BrowserTab {
    let t = Fixture.tab("https://\(n).com", title: n, in: ws)
    t.displayInSideView = side
    return t
  }

  private func rows(drag: TabDragSession? = nil) -> [SidebarRow] {
    SidebarRowsBuilder.rows(for: ws, drag: drag)
  }

  private func describe(_ anchors: [StickyCreatePageRow.Anchor], in rows: [SidebarRow]) -> [String] {
    anchors.map { "\(rows[$0.row].debugID) from \(rows[$0.contentRow].debugID.split(separator: ".").prefix(1).joined())#\($0.contentRow)" }
  }

  // MARK: Anchors

  func testMainSectionWithoutHeaderStartsAtItsFirstPage() {
    tab("a"); tab("b")
    let rows = rows()
    XCTAssertEqual(rows.map(\.debugID).last, "create.main")
    XCTAssertEqual(StickyCreatePageRow.anchors(in: rows), [.init(section: .main, row: 2, contentRow: 0)])
  }

  func testEachSectionStartsBelowItsHeader() {
    tab("a"); tab("b"); tab("s1", side: true); tab("s2", side: true)
    let rows = rows()
    XCTAssertEqual(rows.map(\.debugID).filter { !$0.hasPrefix("tab.") },
                   ["header.main", "create.main", "header.side", "create.side"])
    XCTAssertEqual(describe(StickyCreatePageRow.anchors(in: rows), in: rows), ["create.main from tab#1", "create.side from tab#5"])
  }

  func testWhileDraggingTheSideSectionEndsWithItsDropAreaInsteadOfItsNewPageRow() {
    let a = tab("a"); tab("b")
    let rows = rows(drag: TabDragSession(draggingTab: a))
    XCTAssertEqual(rows.map(\.debugID).filter { !$0.hasPrefix("tab.") }, ["header.main", "create.main", "header.side", "empty.side"])
    XCTAssertEqual(describe(StickyCreatePageRow.anchors(in: rows), in: rows), ["create.main from tab#1"])
  }

  func testTheEmptyWorkspaceButtonDoesntPin() {
    XCTAssertEqual(rows().map(\.debugID), ["create.empty"])
    XCTAssertEqual(StickyCreatePageRow.anchors(in: rows()), [])
  }

  // MARK: Where it pins (40 pt row, 400 pt list)

  private func pinned(_ naturalTop: CGFloat, content: CGFloat = -1000, viewport: CGFloat = 400) -> CGFloat? {
    StickyCreatePageRow.pinnedTop(naturalTop: naturalTop, contentTop: content, height: 40, viewport: viewport)
  }

  func testInViewOrScrolledPastItStaysInItsPlace() {
    XCTAssertNil(pinned(300), "above the bottom edge")
    XCTAssertNil(pinned(360), "exactly on the bottom edge")
    XCTAssertNil(pinned(360.4), "within half a point")
    XCTAssertNil(pinned(-100, content: -2000), "scrolled past at the top")
  }

  func testBelowTheBottomEdgeItPinsThere() {
    XCTAssertEqual(pinned(361, content: 0), 360, "cut by a point")
    XCTAssertEqual(pinned(5000, content: -3000), 360, "far below")
  }

  func testASectionStartingNearTheBottomCarriesItUnderItsHeader() {
    XCTAssertEqual(pinned(900, content: 380), 380, "hangs below the section's header, partly out of view")
    XCTAssertEqual(pinned(900, content: 399), 399)
    XCTAssertNil(pinned(900, content: 399.6), "the section starts at the bottom edge")
    XCTAssertNil(pinned(900, content: 450), "the section starts below the list")
  }

  func testASectionWithNothingAboveTheRowOrAListTooShortNeverPins() {
    XCTAssertNil(pinned(380, content: 380), "the row is the section's only row")
    XCTAssertNil(pinned(500, viewport: 40), "no room above the row")
  }

  /// Scrolling through a main section of 30 pages and a side section of 10, a point at a time: each New Page row
  /// (pinned or in its place) never jumps and stays on the bottom edge while its section runs past it.
  func testScrollingThroughBothSectionsMovesTheRowsSmoothly() {
    for i in 0..<30 { tab("m\(i)") }
    for i in 0..<10 { tab("s\(i)", side: true) }
    let rows = rows()
    let heights: [CGFloat] = rows.map { if case .header = $0.kind { return 34 } else { return 40 } }
    var tops: [CGFloat] = [0]
    for h in heights { tops.append(tops.last! + h) }
    let viewport: CGFloat = 500
    let anchors = StickyCreatePageRow.anchors(in: rows)
    XCTAssertEqual(anchors.map(\.section), [.main, .side])
    var previous: [TabListSection: CGFloat] = [:]
    for offset in stride(from: CGFloat(0), through: tops.last! - viewport, by: 1) {
      var pins = 0
      for anchor in anchors {
        let natural = tops[anchor.row] - offset
        let content = tops[anchor.contentRow] - offset
        let pin = StickyCreatePageRow.pinnedTop(naturalTop: natural, contentTop: content, height: 40, viewport: viewport)
        // Where the row is drawn, held at the list's edges once it's out of view.
        let shown = min(max(pin ?? natural, -40), viewport)
        if let pin {
          pins += 1
          XCTAssertGreaterThanOrEqual(pin, viewport - 40, "pinned on the bottom edge or below it, offset \(offset)")
          XCTAssertGreaterThanOrEqual(pin, content, "never above its section's first row, offset \(offset)")
        }
        if content < viewport - 40 && natural > viewport - 40 {
          XCTAssertEqual(shown, viewport - 40, "in view while its section is, offset \(offset)")
        }
        if let last = previous[anchor.section] {
          XCTAssertLessThanOrEqual(abs(shown - last), 1.001, "\(anchor.section) jumped at offset \(offset)")
        }
        previous[anchor.section] = shown
      }
      XCTAssertLessThanOrEqual(pins, 1, "one row pinned at a time, offset \(offset)")
    }
  }
}
