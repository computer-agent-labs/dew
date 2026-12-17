import XCTest
@testable import DewCore

// Use-case tests (MoveTab, Subtab, PinnedTabOrdering, TabRemovalSelection, TabRemoval,
// TabLocking).

@MainActor
final class MoveTabUseCaseTests: XCTestCase {
  private var library: BrowserLibrary!
  private var workspace: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    workspace = Fixture.workspace("W", in: library)
  }

  @discardableResult
  private func tab(_ host: String, parent: BrowserTab? = nil) -> BrowserTab {
    Fixture.tab("https://\(host)", in: workspace, parent: parent)
  }

  /// As `BrowserActions` applies a plan (`Workspace.place`).
  private func apply(_ plan: MoveTabUseCase.Plan) {
    workspace.place(plan.tab, after: plan.anchor, above: plan.above)
  }

  func testMoveUp_swapsWithTabAbove() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.planMoveUp(b)))
    XCTAssertEqual(workspace.tabsArray, [b, a, c])
  }

  func testMoveDown_swapsWithTabBelow() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.planMoveDown(b)))
    XCTAssertEqual(workspace.tabsArray, [a, c, b])
  }

  func testMoveUp_firstTab_isNoOp() {
    let a = tab("a"); tab("b")
    XCTAssertNil(MoveTabUseCase.planMoveUp(a))
  }

  func testMoveDown_lastTab_isNoOp() {
    tab("a"); let b = tab("b")
    XCTAssertNil(MoveTabUseCase.planMoveDown(b))
  }

  func testMoveUp_carriesChildrenWithTheParent() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b)
    apply(try XCTUnwrap(MoveTabUseCase.planMoveUp(b)))
    XCTAssertEqual(workspace.tabsArray, [b, b1, a])
  }

  func testMoveDown_carriesChildrenBelowTheNextTab() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.planMoveDown(b)))
    XCTAssertEqual(workspace.tabsArray, [a, c, b, b1])
  }

  /// A page of the other section inside a run (a subpage sent to Side left it there): a move by index plus a count of
  /// subpages put the block inside another page's run, or left a subpage behind.
  func testMovesKeepSubpagesTogetherPastAPageOfTheOtherSection() throws {
    func sentToSide(_ tab: BrowserTab) { tab.parent = nil; tab.displayInSideView = true }
    // ⌥K past a page whose run has a side page in it.
    let t = tab("t"); let x = tab("x"); let x0 = tab("x0", parent: x); tab("x1", parent: x)
    sentToSide(x0)
    apply(try XCTUnwrap(MoveTabUseCase.planMoveDown(t)))
    assertRuns(workspace, "⌥K t past x")
    // ⌥J with a side page in its own run.
    workspace.tabs.forEach { workspace.removeFromTabs($0) }
    tab("y"); let u = tab("u"); let u0 = tab("u0", parent: u); tab("u1", parent: u)
    sentToSide(u0)
    apply(try XCTUnwrap(MoveTabUseCase.planMoveUp(u)))
    assertRuns(workspace, "⌥J u")
    // Dragged down with a side page in its own run.
    workspace.tabs.forEach { workspace.removeFromTabs($0) }
    let v = tab("v"); let v0 = tab("v0", parent: v); tab("v1", parent: v); tab("a"); let b = tab("b")
    sentToSide(v0)
    apply(try XCTUnwrap(MoveTabUseCase.plan(moving: v, relativeTo: b, isAbove: true, in: workspace)))
    assertRuns(workspace, "v dragged above b")
  }

  func testPlanRelative_movingAboveALaterTab() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.plan(moving: a, relativeTo: c, isAbove: true, in: workspace)))
    XCTAssertEqual(workspace.tabsArray, [b, a, c])
  }

  func testPlanRelative_movingBelowAnEarlierTab() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.plan(moving: c, relativeTo: a, isAbove: false, in: workspace)))
    XCTAssertEqual(workspace.tabsArray, [a, c, b])
  }

  func testPlanRelative_carriesSubtree() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.plan(moving: b, relativeTo: c, isAbove: false, in: workspace)))
    XCTAssertEqual(workspace.tabsArray, [a, c, b, b1])
  }

  func testPlanRelative_tabNotInWorkspace_isNil() {
    let a = tab("a")
    let orphan = BrowserTab(url: nil)
    XCTAssertNil(MoveTabUseCase.plan(moving: orphan, relativeTo: a, isAbove: true, in: workspace))
  }

  func testPlanRelative_sameTabOrItsSubpage_isNil() {
    let a = tab("a"); let a1 = tab("a1", parent: a)
    XCTAssertNil(MoveTabUseCase.plan(moving: a, relativeTo: a, isAbove: true, in: workspace))
    XCTAssertNil(MoveTabUseCase.plan(moving: a, relativeTo: a1, isAbove: false, in: workspace))
  }
}

@MainActor
final class SubtabUseCaseTests: XCTestCase {
  private var workspace: Workspace!
  private var library: BrowserLibrary!

  override func setUp() async throws {
    library = Fixture.library()
    workspace = Fixture.workspace("W", in: library)
  }

  @discardableResult
  private func tab(_ host: String, parent: BrowserTab? = nil) -> BrowserTab {
    Fixture.tab("https://\(host)", in: workspace, parent: parent)
  }

  func testAttachmentParent_isTheTabAbove() {
    let a = tab("a"); let b = tab("b")
    XCTAssertEqual(SubtabUseCase.attachmentParent(for: b), a)
  }

  func testAttachmentParent_skipsSubtabsToFindMatchingParentLevel() {
    let a = tab("a"); tab("a1", parent: a); let b = tab("b")
    XCTAssertEqual(SubtabUseCase.attachmentParent(for: b), a)
  }

  func testAttachmentParent_firstTab_isNil() {
    let a = tab("a"); tab("b")
    XCTAssertNil(SubtabUseCase.attachmentParent(for: a))
  }

  func testAttachmentParent_alreadyASubtab_isNil() {
    let a = tab("a"); let a1 = tab("a1", parent: a)
    XCTAssertNil(SubtabUseCase.attachmentParent(for: a1))
  }

  func testDetach_landsAfterItsParentsOtherSubpages() {
    let a = tab("a"); let a1 = tab("a1", parent: a); tab("a2", parent: a); tab("b")
    workspace.detach(a1)
    XCTAssertEqual(workspace.tabsArray.map { $0.url?.host() ?? "" }, ["a", "a2", "a1", "b"])
    XCTAssertNil(a1.parent)
  }

  /// ⌥← with a page of the other section in the run (a subpage sent to Side): out past the run, not into its middle.
  func testDetach_withAPageOfTheOtherSectionInTheRun() {
    let p = tab("p"); let p0 = tab("p0", parent: p); let p1 = tab("p1", parent: p); tab("p2", parent: p)
    p0.parent = nil; p0.displayInSideView = true
    workspace.detach(p1)
    assertRuns(workspace, "⌥← p1")
  }
}

@MainActor
final class TabRemovalUseCaseTests: XCTestCase {
  private var workspace: Workspace!
  private var library: BrowserLibrary!

  override func setUp() async throws {
    library = Fixture.library()
    workspace = Fixture.workspace("W", in: library)
  }

  @discardableResult
  private func tab(_ name: String, parent: BrowserTab? = nil) -> BrowserTab {
    Fixture.tab("https://example.com/\(name)", title: name, in: workspace, parent: parent)
  }

  private var titles: [String] { workspace.tabsArray.map { $0.title ?? "" } }

  private func removeForUndo(_ tab: BrowserTab) -> Int {
    let index = workspace.tabsArray.firstIndex(of: tab)!
    tab.liveState.pendingDeletion = true
    workspace.removeFromTabs(tab)
    return index
  }

  func testOrderedChildren_areInWorkspaceOrder() {
    let parent = tab("parent")
    let late = tab("late", parent: parent)
    tab("unrelated")
    let early = tab("early", parent: parent)
    workspace.removeFromTabs(early)
    workspace.insertIntoTabs(early, at: workspace.tabsArray.firstIndex(of: late)!)
    XCTAssertEqual(TabRemovalUseCase.orderedChildren(of: parent, in: workspace), [early, late])
  }

  func testOrderedChildren_skipsChildrenOutsideTheWorkspace() {
    let parent = tab("parent")
    let child = tab("child", parent: parent)
    let gone = tab("gone", parent: parent)
    workspace.removeFromTabs(gone)
    XCTAssertEqual(TabRemovalUseCase.orderedChildren(of: parent, in: workspace), [child])
  }

  /// A page back by its neighbors (`PageSpot`): right after the one that was above it, wherever that is now; a subpage
  /// under its parent after the sibling above it; a subpage whose parent is gone, where its parent was.
  func testPutBackByNeighbors() {
    let y = tab("y"); tab("y1", parent: y); let r = tab("r"); let z = tab("z")
    var spot = PageSpot(of: r, in: workspace)
    workspace.removeFromTabs(r)
    workspace.insertIntoTabs(tab("n"), at: 0)
    workspace.put(r, at: spot)
    XCTAssertEqual(titles, ["n", "y", "y1", "r", "z"], "after y's run, not at its old index (inside it now)")
    // Its page above gone too: before the one below.
    workspace.removeFromTabs(r); workspace.removeFromTabs(y)
    workspace.put(r, at: spot)
    XCTAssertEqual(Array(titles.suffix(2)), ["r", "z"])
    // A subpage, its page gone: where its page was.
    workspace.tabs.forEach { workspace.removeFromTabs($0) }
    let p = tab("p"); tab("s1", parent: p); let s2 = tab("s2", parent: p); let q = tab("q"); tab("q1", parent: q); tab("q2", parent: q)
    spot = PageSpot(of: s2, in: workspace)
    workspace.removeFromTabs(s2)
    p.liveState.pendingDeletion = true; workspace.removeFromTabs(p); workspace.removeFromTabs(workspace.tabs[0])
    s2.parent = nil
    workspace.put(s2, at: spot)
    XCTAssertEqual(titles, ["s2", "q", "q1", "q2"])
    _ = z

    // No neighbor left, or it was first: the top of its section, where a new page goes: first under
    // the hairline, the split screen's first (it has no line). With Classic sidebar on: the bottom, or the top when it was first.
    func close(_ pages: BrowserTab...) { for page in pages { page.liveState.pendingDeletion = true; workspace.removeFromTabs(page) } }
    func putBack(_ page: BrowserTab, _ spot: PageSpot) { page.liveState.pendingDeletion = false; workspace.put(page, at: spot) }
    let neighborsClosed = {
      let l = self.tab("L"); l.pinned = true
      let a = self.tab("a"); let b = self.tab("b"); let c = self.tab("c"); self.tab("d")
      let spot = PageSpot(of: b, in: self.workspace)
      close(a, b, c)
      putBack(b, spot)
    }
    let wasFirst = {
      let a = self.tab("a"); let b = self.tab("b")
      let spot = PageSpot(of: a, in: self.workspace)
      close(a, b)
      self.tab("L").pinned = true; self.tab("c")
      putBack(a, spot)
    }
    let rows: [(label: String, classic: Bool, run: () -> Void, expected: [String])] = [
      ("Main, its neighbors closed too: first under the hairline", false, neighborsClosed, ["L", "b", "d"]),
      ("Side, its neighbors closed too: the split screen's first", false, {
        let m = self.tab("m"); self.tab("s0"); let s1 = self.tab("s1"); let s2 = self.tab("s2"); let s3 = self.tab("s3")
        self.tab("s4")
        for page in self.workspace.tabs where page !== m { page.displayInSideView = true }
        let spot = PageSpot(of: s2, in: self.workspace)
        close(s1, s2, s3)
        putBack(s2, spot)
      }, ["m", "s2", "s0", "s4"]),
      ("Main, it was first, a locked page above the hairline since: first under it", false, wasFirst, ["L", "a", "c"]),
      ("Classic sidebar, its neighbors closed too: the bottom", true, neighborsClosed, ["L", "d", "b"]),
      ("Classic sidebar, it was first: the top", true, wasFirst, ["a", "L", "c"]),
    ]
    defer { PinnedSection.isEnabled = true }
    for row in rows {
      workspace.tabs.forEach { workspace.removeFromTabs($0) }
      PinnedSection.isEnabled = !row.classic
      row.run()
      XCTAssertEqual(titles, row.expected, row.label)
    }
  }

  func testRestoreSubtree_restoresTabAndChildrenInOrder() {
    let removed = tab("removed")
    let spot = PageSpot(of: removed, in: workspace)
    let childA = tab("childA", parent: removed)
    let childB = tab("childB", parent: removed)
    tab("survivor")
    [childA, childB, removed].forEach { _ = removeForUndo($0) }
    TabRemovalUseCase.restoreSubtree([childA, childB], removed: [childA, childB], and: removed, in: workspace, at: spot)
    XCTAssertEqual(titles, ["removed", "childA", "childB", "survivor"])
    XCTAssertFalse(removed.liveState.pendingDeletion)
    XCTAssertFalse(childA.liveState.pendingDeletion)
    XCTAssertFalse(childB.liveState.pendingDeletion)
  }

  func testRestoreSubtree_reattachesPinnedChildAsSubtabWithoutUndeleting() {
    let removed = tab("removed")
    let spot = PageSpot(of: removed, in: workspace)
    let pinnedChild = tab("locked", parent: removed)
    pinnedChild.pinned = true
    pinnedChild.parent = nil
    _ = removeForUndo(removed)
    TabRemovalUseCase.restoreSubtree([pinnedChild], removed: [], and: removed, in: workspace, at: spot)
    XCTAssertEqual(pinnedChild.parent, removed)
    XCTAssertEqual(titles.first, "removed")
    XCTAssertTrue(workspace.tabsArray.contains(pinnedChild))
  }

  /// A detached subpage given subpages of its own since, or gone to the other section, stays a page of its own:
  /// subpages nest one level, in their page's section.
  func testRestoreSubtree_leavesADetachedChildWithSubpagesOrInTheOtherSection() {
    let removed = tab("removed")
    let spot = PageSpot(of: removed, in: workspace)
    let a = tab("a", parent: removed); a.pinned = true; a.parent = nil
    let b = tab("b", parent: removed); b.pinned = true; b.parent = nil
    tab("a1", parent: a)
    b.displayInSideView = true
    _ = removeForUndo(removed)
    TabRemovalUseCase.restoreSubtree([a, b], removed: [], and: removed, in: workspace, at: spot)
    XCTAssertNil(a.parent)
    XCTAssertNil(b.parent)
    assertRuns(workspace, "undo of a close, its detached subpages changed since")
  }

  /// A Side page's Side subpages went with it: they are pages again, not left pending deletion in the list.
  func testRestoreSubtree_restoresSideChildrenThatWentWithTheirPage() {
    let removed = tab("removed"); removed.displayInSideView = true
    let spot = PageSpot(of: removed, in: workspace)
    let child = tab("child", parent: removed); child.displayInSideView = true
    [child, removed].forEach { _ = removeForUndo($0) }
    TabRemovalUseCase.restoreSubtree([child], removed: [child], and: removed, in: workspace, at: spot)
    XCTAssertEqual(titles, ["removed", "child"])
    XCTAssertFalse(child.liveState.pendingDeletion)
    XCTAssertEqual(child.parent, removed)
  }

  /// A child that was only detached and has been marked as done since stays done.
  func testRestoreSubtree_leavesADetachedChildClosedSinceWhereItIs() {
    let removed = tab("removed")
    let spot = PageSpot(of: removed, in: workspace)
    let pinnedChild = tab("locked", parent: removed)
    pinnedChild.pinned = true
    pinnedChild.parent = nil
    _ = removeForUndo(removed)
    _ = removeForUndo(pinnedChild)
    TabRemovalUseCase.restoreSubtree([pinnedChild], removed: [], and: removed, in: workspace, at: spot)
    XCTAssertEqual(titles, ["removed"])
    XCTAssertTrue(pinnedChild.liveState.pendingDeletion)
  }
}

@MainActor
final class TabPinningUseCaseTests: XCTestCase {
  private var workspace: Workspace!
  private var library: BrowserLibrary!

  override func setUp() async throws {
    library = Fixture.library()
    workspace = Fixture.workspace("W", in: library)
  }

  private func tab(_ name: String, parent: BrowserTab? = nil) -> BrowserTab {
    Fixture.tab("https://example.com/\(name)", title: name, in: workspace, parent: parent)
  }

  func testMixedSelection_keepsOnlyTopLevelTabs() {
    let top = tab("top"); let sub = tab("sub", parent: top); let top2 = tab("top2")
    XCTAssertEqual(TabPinningUseCase.selectionToPin(from: [top, sub, top2]), [top, top2])
  }

  func testPureSubtabSelection_isKeptAsIs() {
    let top = tab("top"); let a = tab("subA", parent: top); let b = tab("subB", parent: top)
    XCTAssertEqual(TabPinningUseCase.selectionToPin(from: [a, b]), [a, b])
  }

  func testEmptySelection_staysEmpty() {
    XCTAssertEqual(TabPinningUseCase.selectionToPin(from: []), [])
  }

  func testPinnedFirstOrderGroupsSubtreesKeepsOrphansAndScales() {
    let u1 = tab("u1")
    let u1SubU = tab("u1SubU", parent: u1)
    let u1SubP = tab("u1SubP", parent: u1); u1SubP.pinned = true
    let p1 = tab("p1"); p1.pinned = true
    let p1SubU = tab("p1SubU", parent: p1)
    let p1SubP = tab("p1SubP", parent: p1); p1SubP.pinned = true
    let detachedParent = BrowserTab(url: URL(string: "https://example.com/gone")!, title: "gone")
    let orphan = tab("orphan", parent: detachedParent)

    let ordered = PinnedTabOrdering.pinnedFirstOrder(workspace.tabs)
    XCTAssertEqual(ordered.map(\.title), ["p1", "p1SubP", "p1SubU", "u1", "u1SubP", "u1SubU", "orphan"])
    _ = (u1SubU, p1SubU, orphan)

    // Large workspace parity check.
    var large: [BrowserTab] = []
    large.reserveCapacity(1_000)
    for i in 0..<500 {
      let root = BrowserTab(url: URL(string: "https://example.com/r\(i)")!, title: "r\(i)")
      root.pinned = i.isMultiple(of: 2)
      let child = BrowserTab(url: URL(string: "https://example.com/c\(i)")!, title: "c\(i)")
      child.parent = root
      child.pinned = i.isMultiple(of: 3)
      large.append(root)
      large.append(child)
    }
    let result = PinnedTabOrdering.pinnedFirstOrder(large)
    XCTAssertEqual(result.count, large.count)
    XCTAssertEqual(Set(result.map(ObjectIdentifier.init)).count, large.count)
    // First 250 roots (500 tabs with their children) are all pinned roots.
    for pair in stride(from: 0, to: 500, by: 2) {
      XCTAssertTrue(result[pair].pinned)
      XCTAssertTrue(result[pair + 1].parent === result[pair])
    }
    for pair in stride(from: 500, to: 1_000, by: 2) {
      XCTAssertFalse(result[pair].pinned)
      XCTAssertTrue(result[pair + 1].parent === result[pair])
    }
  }
}
