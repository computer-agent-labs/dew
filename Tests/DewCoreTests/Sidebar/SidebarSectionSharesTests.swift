import CoreGraphics
import XCTest
@testable import DewCore

/// The page list shares its height between its sections (Pinned, Main's pages, Side; a fourth is one more entry): each
/// as tall as its rows while they all fit, else short ones keep their height and the long ones split the rest evenly,
/// never below their label and two rows, each ending on a row's edge.
@MainActor
final class SidebarSectionSharesTests: XCTestCase {
  private let pitch: CGFloat = 36

  /// A section of `rows` pages under label rows `chrome` tall.
  private func section(chrome: [CGFloat] = [], rows: Int) -> SidebarSectionShares.Section {
    var ends: [CGFloat] = []
    var y: CGFloat = 0
    for h in chrome { y += h; ends.append(y) }
    for _ in 0..<rows { y += pitch; ends.append(y) }
    return .init(ends: ends, chromeRows: chrome.count)
  }

  private func pinned(_ n: Int) -> SidebarSectionShares.Section { section(rows: n) }
  /// Main's pages under its hairline (30) and New Page (36).
  private func main(_ n: Int) -> SidebarSectionShares.Section { section(chrome: [30, 36], rows: n) }
  /// The Side section's pages under its label (34) and New Side Page (36).
  private func side(_ n: Int) -> SidebarSectionShares.Section { section(chrome: [34, 36], rows: n) }

  private func heights(_ s: [SidebarSectionShares.Section], room: CGFloat) -> [CGFloat] {
    SidebarSectionShares.heights(s, room: room)
  }

  func testSectionsThatFitAreAsTallAsTheirRows() {
    XCTAssertEqual(heights([pinned(3), main(3), side(2)], room: 500), [108, 174, 142])
    XCTAssertEqual(heights([pinned(0), main(0), side(0)], room: 500), [0, 66, 70], "an empty section is its New … row")
  }

  /// An open folder's title is kept with its first page: the share never ends on the title alone.
  func testASectionNeverEndsOnAnOpenFoldersTitle() {
    let plain = pinned(14)
    let folder = SidebarSectionShares.Section(ends: plain.ends, chromeRows: 0, joined: [8])
    XCTAssertEqual(heights([plain, main(3)], room: 500)[0], 324, "9 pinned rows, the 9th a folder's title")
    XCTAssertEqual(heights([folder, main(3)], room: 500)[0], 288, "8 rows: the title waits for room for its first page")
    XCTAssertEqual(heights([folder, main(3)], room: 536)[0], 360, "the title and its first page")
    XCTAssertEqual(SidebarSectionShares.Section(ends: [36, 72], chromeRows: 0, joined: [1]).natural, 72, "the last row ends it")
  }

  func testManyPinnedPagesLeaveRoomForMainsPages() {
    // 14 pinned pages and 3 of Main's in a 500 pt list: Main keeps all 3, the pinned pages scroll in the rest.
    let h = heights([pinned(14), main(3)], room: 500)
    XCTAssertEqual(h[1], 174, "Main's 3 pages in full")
    XCTAssertEqual(h[0], 324, "9 pinned pages, on a row's edge")
  }

  func testLongSectionsSplitTheRestEvenly() {
    let h = heights([pinned(14), main(15), side(10)], room: 500)
    XCTAssertLessThanOrEqual(h.reduce(0, +), 500)
    XCTAssertGreaterThan(h.reduce(0, +), 500 - pitch, "less than a row left over")
    // Each share's pages differ by at most one row.
    let pages = [h[0] / pitch, (h[1] - 66) / pitch, (h[2] - 70) / pitch].map { $0.rounded(.down) }
    XCTAssertLessThanOrEqual((pages.max() ?? 0) - (pages.min() ?? 0), 1, "\(pages)")
  }

  func testEverySectionWithPagesShowsTwoOfThemInAShortList() {
    let h = heights([pinned(14), main(15), side(10)], room: 360)
    XCTAssertGreaterThanOrEqual(h[0], 2 * pitch)
    XCTAssertGreaterThanOrEqual(h[1], 66 + 2 * pitch)
    XCTAssertGreaterThanOrEqual(h[2], 70 + 2 * pitch)
  }

  /// Down to the shortest window too: whole rows, every section still there, and a page of each as long as they fit.
  func testSharesEndOnRowEdges() {
    for room in stride(from: CGFloat(100), through: 900, by: 7) {
      let s = [pinned(14), main(15), side(10)]
      let h = heights(s, room: room)
      XCTAssertLessThanOrEqual(h.reduce(0, +), room + 0.5, "room \(room)")
      for (share, section) in zip(h, s) {
        XCTAssertTrue(section.ends.contains(share), "room \(room): \(share) is inside a row")
        if room >= pitch + (66 + pitch) + (70 + pitch) {
          XCTAssertGreaterThanOrEqual(share, section.chrome + pitch, "room \(room): a page of each")
        }
      }
    }
  }

  func testAddingAPageMovesTheSplitByAtMostARow() {
    // As pages are added to Main one at a time, no section's share jumps by more than a row.
    var last = heights([pinned(14), main(0), side(10)], room: 600)
    for n in 1...30 {
      let now = heights([pinned(14), main(n), side(10)], room: 600)
      for (a, b) in zip(last, now) { XCTAssertLessThanOrEqual(abs(a - b), pitch + 0.5, "Main \(n): \(last) → \(now)") }
      last = now
    }
  }

  func testAFourthSectionTakesItsShareTheSameWay() {
    let agents = section(chrome: [34, 36], rows: 12)
    let h = heights([pinned(14), main(15), side(10), agents], room: 700)
    XCTAssertEqual(h.count, 4)
    XCTAssertLessThanOrEqual(h.reduce(0, +), 700)
    XCTAssertGreaterThanOrEqual(h[3], 70 + 2 * pitch)
  }

  /// Which of a section's rows are its label rows, not its pages: in Agents the live wall and New chat too, and Classic
  /// sidebar's New Page row after its pages.
  func testASectionsLabelRowsArentItsPages() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let pages = ["a", "b", "c"].map { SidebarRow(kind: .tab(Fixture.tab("https://\($0).com", title: $0, in: ws), section: .main)) }
    func section(_ rows: [SidebarRow]) -> SidebarSectionShares.Section {
      .init(rows: rows, ends: rows.indices.map { CGFloat($0 + 1) * pitch })
    }
    let hub = section([.init(kind: .liveWall), .init(kind: .newChat), .init(kind: .hubHeader(.chats, count: 3))] + pages)
    XCTAssertEqual(hub.floor, 5 * pitch, "the wall, New chat, the label and two chats")
    let classic = section([.init(kind: .header(.main))] + pages + [.init(kind: .createPage(.main))])
    XCTAssertEqual(classic.floor, 4 * pitch, "the label, two pages and New Page's room")
  }

  // MARK: The Pinned part

  func testThePinnedPartEndsAtMainsHairline() throws {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    _ = Fixture.tab("https://b.com", title: "b", in: ws)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: nil)
    XCTAssertEqual(SidebarRowsBuilder.pinnedPartEnd(in: rows), 0, "nothing pinned: the hairline is the first row")
    a.pinned = true
    a.pinnedURL = a.url
    let pinnedRows = SidebarRowsBuilder.rows(for: ws, drag: nil)
    let end = SidebarRowsBuilder.pinnedPartEnd(in: pinnedRows)
    XCTAssertEqual(pinnedRows[end].debugID, "actions", "the part ends at the hairline: \(pinnedRows.map(\.debugID))")
    XCTAssertEqual(pinnedRows[..<end].compactMap(\.tab).map(\.id), [a.id])
    let noButton = SidebarRowsBuilder.rows(for: ws, drag: nil, hidesCreatePage: true)
    XCTAssertEqual(SidebarRowsBuilder.pinnedPartEnd(in: noButton), end, "the same with the New Page button hidden")
    let b = try XCTUnwrap(ws.tabs.first { $0 !== a })
    let dragged = SidebarRowsBuilder.rows(for: ws, drag: TabDragSession(draggingTab: b), hidesCreatePage: true)
    XCTAssertEqual(SidebarRowsBuilder.pinnedPartEnd(in: dragged), end, "and with the Pin target in the hairline's place")
  }
}
