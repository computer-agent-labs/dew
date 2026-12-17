import XCTest
@testable import DewCore

/// The sidebar's strip at the top (`SidebarStripItems`; docs/sidebar-placement.md): one pill per page with its subpages
/// and one per folder in the list's order, the pinned pages first as icons, the Side section's pages last; and how wide
/// the pills are.
@MainActor
final class SidebarStripItemsTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
  }

  @discardableResult
  private func tab(_ n: String, parent: BrowserTab? = nil, pinned: Bool = false, side: Bool = false) -> BrowserTab {
    let t = Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent)
    t.displayInSideView = side
    if pinned { t.pinned = true; t.pinnedURL = t.url }
    return t
  }

  /// "page(a: a1 a2)", "[F] b | -D(c)", "pinned(l)", "side(s: s1)".
  private var shown: [String] {
    SidebarStripItems.items(for: ws).map { item in
      @MainActor func names(_ tabs: [BrowserTab]) -> String { tabs.map { $0.title ?? "" }.joined(separator: " ") }
      switch item {
      case .pinned(let t, let subs): return subs.isEmpty ? "pinned(\(t.title ?? ""))" : "pinned(\(t.title ?? ""): \(names(subs)))"
      case .page(let t, let subs): return subs.isEmpty ? "page(\(t.title ?? ""))" : "page(\(t.title ?? ""): \(names(subs)))"
      case .side(let t, let subs): return subs.isEmpty ? "side(\(t.title ?? ""))" : "side(\(t.title ?? ""): \(names(subs)))"
      case .folder(let f, let sections):
        let contents = sections.map { section in
          let pages = names(section.families.flatMap(\.tabs))
          return section.divider.map { "-\($0.name)(\(pages))" } ?? pages
        }
        return "[\(f.name)] " + contents.joined(separator: " | ")
      }
    }
  }

  func testOnePillPerPageWithItsSubpagesThenFoldersWhereTheyShowPinnedFirstSideLast() {
    let a = tab("a"); tab("a1", parent: a); tab("a2", parent: a)
    let b = tab("b"); let c = tab("c"); tab("d")
    tab("l", pinned: true)
    let s = tab("s", side: true); tab("s1", parent: s, side: true)
    let f = PageFolder(name: "F")
    ws.insertFolder(f)
    f.insertDivider(PageDivider(name: "D"), at: 0)
    b.setMembership(FolderMembership(folderID: f.id, dividerID: nil))
    c.setMembership(FolderMembership(folderID: f.id, dividerID: f.dividers[0].id))
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["pinned(l)", "page(a: a1 a2)", "[F] b | -D(c)", "page(d)", "side(s: s1)"])

    let items = SidebarStripItems.items(for: ws)
    XCTAssertEqual(SidebarStripItems.item(holding: c, in: items)?.id, f.id, "a page in a folder is in the folder's pill")
    XCTAssertFalse(items[3].hasDropDown, "a page without subpages has no drop-down")
    XCTAssertTrue(items[1].hasDropDown)
  }

  /// A pinned page's subpages go with it, never in no pill, drop-down or ☰ list.
  func testAPinnedPagesSubpagesAreItsOwn() {
    let l = tab("l", pinned: true); let l1 = tab("l1", parent: l)
    tab("a")
    XCTAssertEqual(shown, ["pinned(l: l1)", "page(a)"])
    let items = SidebarStripItems.items(for: ws)
    XCTAssertEqual(SidebarStripItems.item(holding: l1, in: items)?.id, l.id, "its pill lights up on it")
    XCTAssertTrue(items[0].hasDropDown)
  }

  func testAnEmptyFolderStillHasItsPill() {
    tab("a")
    ws.insertFolder(PageFolder(name: "Empty"))
    XCTAssertTrue(shown.contains("[Empty] "), "\(shown)")
  }

  func testPillsShrinkEvenlyThenGoToTheirIconsButTheShownOne() {
    XCTAssertEqual(SidebarStripItems.pillWidths(count: 3, selected: 0, room: 1000), [180, 180, 180], "the ideal width with room")
    XCTAssertEqual(SidebarStripItems.pillWidths(count: 4, selected: 1, room: 500), [122, 122, 122, 122], "shrunk evenly")
    XCTAssertEqual(SidebarStripItems.pillWidths(count: 10, selected: 2, room: 500),
                   [39, 39, 112, 39, 39, 39, 39, 39, 39, 39], "past the least, the shown one keeps it, the others go on shrinking")
    XCTAssertEqual(SidebarStripItems.pillWidths(count: 6, selected: 0, room: 500), [112, 73, 73, 73, 73, 73],
                   "no jump to icons: they shrink evenly as Chrome's tabs do")
    XCTAssertEqual(SidebarStripItems.pillWidths(count: 20, selected: 0, room: 500).dropFirst().allSatisfy { $0 == 36 }, true,
                   "never under the icon: the row scrolls past that")
    XCTAssertEqual(SidebarStripItems.pillWidths(count: 6, selected: nil, room: 500), [80, 80, 80, 80, 80, 80], "no shown one: all alike")
    XCTAssertEqual(SidebarStripItems.pillWidths(count: 3, selected: 0, room: 1000, cap: 150), [150, 150, 150],
                   "held after a close under the pointer: they don't grow")
    XCTAssertEqual(SidebarStripItems.pillWidths(count: 0, selected: nil, room: 500), [])

    // `pillWidthPair` matches `pillWidths` across every sizing regime without array allocation.
    for (count, hasSelected, room, cap) in [
      (1, true, CGFloat(500), nil as CGFloat?),
      (3, true, CGFloat(1000), CGFloat(150)),
      (6, true, CGFloat(500), nil),
      (6, false, CGFloat(500), nil),
      (10, true, CGFloat(500), nil),
      (40, true, CGFloat(500), nil),
    ] {
      let pair = SidebarStripItems.pillWidthPair(count: count, hasSelected: hasSelected, room: room, cap: cap)
      let array = SidebarStripItems.pillWidths(count: count, selected: hasSelected ? 0 : nil, room: room, cap: cap)
      XCTAssertEqual(pair.selected, array[0])
      XCTAssertEqual(pair.even, count > 1 ? array[1] : array[0])
    }
  }

  func testSideSubpagesGroupedInOrderAcrossManySideRoots() {
    let s1 = tab("s1", side: true)
    let s2 = tab("s2", side: true)
    let s3 = tab("s3", side: true)
    tab("s1a", parent: s1, side: true)
    tab("s2a", parent: s2, side: true)
    tab("s1b", parent: s1, side: true)
    tab("s2b", parent: s2, side: true)
    XCTAssertEqual(shown, ["side(s1: s1a s1b)", "side(s2: s2a s2b)", "side(s3)"])
  }

  func testViewportVisibleRangeMatchesLinearIntersectionWithOverscanAndLiftedSlots() {
    XCTAssertEqual(SidebarStripViewport.visibleRange(in: [], visibleMin: 0, visibleMax: 500, overscan: 100), 0..<0)

    // 100 pills of width 36 spaced 4 apart (pitch 40), with a zero-width lifted slot at index 10.
    var spans: [SidebarStripViewport.Span] = []
    var x: CGFloat = 0
    for i in 0..<100 {
      if i == 10 {
        spans.append(SidebarStripViewport.Span(min: x, max: x))
      } else {
        spans.append(SidebarStripViewport.Span(min: x, max: x + 36))
        x += 40
      }
    }

    for (vMin, vMax, overscan) in [
      (CGFloat(0), CGFloat(200), CGFloat(0)),
      (CGFloat(350), CGFloat(550), CGFloat(80)),
      (CGFloat(390), CGFloat(410), CGFloat(0)),
      (CGFloat(3500), CGFloat(4000), CGFloat(320)),
      (CGFloat(-500), CGFloat(-100), CGFloat(0)),
      (CGFloat(5000), CGFloat(5500), CGFloat(100)),
    ] {
      let got = SidebarStripViewport.visibleRange(in: spans, visibleMin: vMin, visibleMax: vMax, overscan: overscan)
      let lo = vMin - overscan
      let hi = vMax + overscan
      let expected = spans.indices.filter { spans[$0].max >= lo && spans[$0].min <= hi }
      XCTAssertEqual(Array(got), expected, "range mismatch for [\(vMin), \(vMax)] overscan \(overscan)")
    }
  }
}
