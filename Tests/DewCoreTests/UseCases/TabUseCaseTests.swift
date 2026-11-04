import XCTest
@testable import DewCore

// Use-case tests (MoveTab, Subtab, LockedTabOrdering, TabRemovalSelection, TabRemoval,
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

  /// Mirrors `moveTab(_:to:)` + the wrapper's reparent application.
  private func apply(_ plan: MoveTabUseCase.Plan) {
    if let reparent = plan.reparent { reparent.tab.parent = reparent.newParent }
    for move in plan.moves {
      let i = min(max(0, move.toIndex), workspace.tabsArray.count - 1)
      workspace.removeFromTabs(move.tab)
      workspace.insertIntoTabs(move.tab, at: i)
    }
  }

  func testMoveUp_swapsWithTabAbove() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.planMoveUp(b, ignoreChildren: false)))
    XCTAssertEqual(workspace.tabsArray, [b, a, c])
  }

  func testMoveDown_swapsWithTabBelow() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.planMoveDown(b, ignoreChildren: false)))
    XCTAssertEqual(workspace.tabsArray, [a, c, b])
  }

  func testMoveUp_firstTab_isNoOp() {
    let a = tab("a"); tab("b")
    XCTAssertNil(MoveTabUseCase.planMoveUp(a, ignoreChildren: false))
  }

  func testMoveDown_lastTab_isNoOp() {
    tab("a"); let b = tab("b")
    XCTAssertNil(MoveTabUseCase.planMoveDown(b, ignoreChildren: false))
  }

  func testMoveUp_carriesChildrenWithTheParent() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b)
    apply(try XCTUnwrap(MoveTabUseCase.planMoveUp(b, ignoreChildren: false)))
    XCTAssertEqual(workspace.tabsArray, [b, b1, a])
  }

  func testMoveDown_carriesChildrenBelowTheNextTab() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c")
    apply(try XCTUnwrap(MoveTabUseCase.planMoveDown(b, ignoreChildren: false)))
    XCTAssertEqual(workspace.tabsArray, [a, c, b, b1])
  }

  func testMoveUp_ignoreChildren_promotesChildlessSubtabToTopLevel() throws {
    let a = tab("a")
    let a1 = tab("a1", parent: a)
    let plan = try XCTUnwrap(MoveTabUseCase.planMoveUp(a1, ignoreChildren: true))
    let reparent = try XCTUnwrap(plan.reparent)
    XCTAssertEqual(reparent.tab, a1)
    XCTAssertNil(reparent.newParent)
  }

  private func applyMoves(_ moves: [(tab: BrowserTab, toIndex: Int)]) {
    apply(MoveTabUseCase.Plan(reparent: nil, moves: moves))
  }

  func testPlanRelative_movingAboveALaterTab() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    applyMoves(try XCTUnwrap(MoveTabUseCase.plan(moving: a, relativeTo: c, isAbove: true, in: workspace)))
    XCTAssertEqual(workspace.tabsArray, [b, a, c])
  }

  func testPlanRelative_movingBelowAnEarlierTab() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    applyMoves(try XCTUnwrap(MoveTabUseCase.plan(moving: c, relativeTo: a, isAbove: false, in: workspace)))
    XCTAssertEqual(workspace.tabsArray, [a, c, b])
  }

  func testPlanRelative_carriesSubtree() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c")
    applyMoves(try XCTUnwrap(MoveTabUseCase.plan(moving: b, relativeTo: c, isAbove: false, in: workspace)))
    XCTAssertEqual(workspace.tabsArray, [a, c, b, b1])
  }

  func testPlanRelative_tabNotInWorkspace_isNil() {
    let a = tab("a")
    let orphan = BrowserTab(url: nil)
    XCTAssertNil(MoveTabUseCase.plan(moving: orphan, relativeTo: a, isAbove: true, in: workspace))
  }

  func testPlanRelative_sameTab_isEmptyNoOp() throws {
    let a = tab("a"); tab("b")
    let moves = try XCTUnwrap(MoveTabUseCase.plan(moving: a, relativeTo: a, isAbove: true, in: workspace))
    XCTAssertTrue(moves.isEmpty)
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

  func testPromotionTarget_landsAfterParentsChildren() throws {
    let a = tab("a"); let a1 = tab("a1", parent: a); tab("b")
    let target = try XCTUnwrap(SubtabUseCase.promotionTarget(for: a1))
    XCTAssertEqual(target.newIndex, 1)
    XCTAssertEqual(target.parentDeltaIndex, 1)
  }

  func testPromotionTarget_topLevelTab_isNil() {
    let a = tab("a")
    XCTAssertNil(SubtabUseCase.promotionTarget(for: a))
  }
}

@MainActor
final class LockedTabOrderingTests: XCTestCase {
  private var workspace: Workspace!
  private var library: BrowserLibrary!

  override func setUp() async throws {
    library = Fixture.library()
    workspace = Fixture.workspace("W", in: library)
  }

  @discardableResult
  private func tab(_ host: String, locked: Bool) -> BrowserTab {
    let t = Fixture.tab("https://\(host)", in: workspace)
    t.locked = locked
    return t
  }

  func testOrderingDisabled_isNil() {
    let locked = tab("locked", locked: true)
    XCTAssertNil(LockedTabOrdering.reorderTarget(for: locked, orderedLockedTabList: false))
  }

  func testLockedTab_alreadyAtTop_isNil() {
    let l1 = tab("l1", locked: true); tab("l2", locked: true); tab("u1", locked: false)
    XCTAssertNil(LockedTabOrdering.reorderTarget(for: l1, orderedLockedTabList: true))
  }

  func testLockedTab_belowAnUnlockedTab_movesAboveIt() throws {
    let u1 = tab("u1", locked: false)
    let l1 = tab("l1", locked: true)
    let target = try XCTUnwrap(LockedTabOrdering.reorderTarget(for: l1, orderedLockedTabList: true))
    XCTAssertEqual(target.tab, u1)
    XCTAssertTrue(target.isAbove)
  }

  func testUnlockedTab_aboveLockedTabs_movesBelowThem() throws {
    let u1 = tab("u1", locked: false); tab("l1", locked: true); let l2 = tab("l2", locked: true)
    let target = try XCTUnwrap(LockedTabOrdering.reorderTarget(for: u1, orderedLockedTabList: true))
    XCTAssertEqual(target.tab, l2)
    XCTAssertFalse(target.isAbove)
  }
}

@MainActor
final class TabRemovalSelectionTests: XCTestCase {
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

  func testTopLevel_lastTab_isLast() {
    tab("a"); let b = tab("b")
    XCTAssertTrue(TabRemovalSelection.removedTabIsLast(b, in: workspace))
  }

  func testTopLevel_notLastTab_isNotLast() {
    let a = tab("a"); tab("b")
    XCTAssertFalse(TabRemovalSelection.removedTabIsLast(a, in: workspace))
  }

  func testSubtab_lastChild_isLast() {
    let a = tab("a"); tab("a1", parent: a); let a2 = tab("a2", parent: a)
    XCTAssertTrue(TabRemovalSelection.removedTabIsLast(a2, in: workspace))
  }

  func testSubtab_notLastChild_isNotLast() {
    let a = tab("a"); let a1 = tab("a1", parent: a); tab("a2", parent: a)
    XCTAssertFalse(TabRemovalSelection.removedTabIsLast(a1, in: workspace))
  }

  func testTopLevel_withCollapsedTrailingChildren_isLast() {
    tab("a"); let b = tab("b"); tab("b1", parent: b); tab("b2", parent: b)
    b.collapseChildren = true
    XCTAssertTrue(TabRemovalSelection.removedTabIsLast(b, in: workspace))
    b.collapseChildren = false
    XCTAssertFalse(TabRemovalSelection.removedTabIsLast(b, in: workspace))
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

  func testUndoRestoreIndex_withoutParent_isTheOriginalSlot() {
    tab("a"); let b = tab("b"); tab("c")
    let index = removeForUndo(b)
    XCTAssertEqual(TabRemovalUseCase.undoRestoreIndex(for: b, in: workspace, removedIndex: index, parentDeltaIndex: nil), 1)
  }

  func testUndoRestoreIndex_withoutParent_clampsToTheShrunkList() {
    tab("a"); let b = tab("b")
    let index = removeForUndo(b)
    XCTAssertEqual(index, 1)
    workspace.tabsArray.forEach { workspace.removeFromTabs($0) }
    XCTAssertEqual(TabRemovalUseCase.undoRestoreIndex(for: b, in: workspace, removedIndex: index, parentDeltaIndex: nil), 0)
  }

  func testUndoRestoreIndex_withLiveParent_clampsDeltaPastSurvivingChildren() {
    let parent = tab("parent")
    tab("sibling", parent: parent)
    let removed = tab("removed", parent: parent)
    let delta = workspace.tabsArray.firstIndex(of: removed)! - workspace.tabsArray.firstIndex(of: parent)!
    _ = removeForUndo(removed)
    XCTAssertEqual(TabRemovalUseCase.undoRestoreIndex(for: removed, in: workspace, removedIndex: 2, parentDeltaIndex: delta), 2)
    XCTAssertEqual(removed.parent, parent)
  }

  func testRestoreSubtree_restoresTabAndChildrenInOrder() {
    let removed = tab("removed")
    let childA = tab("childA", parent: removed)
    let childB = tab("childB", parent: removed)
    tab("survivor")
    [childA, childB, removed].forEach { _ = removeForUndo($0) }
    TabRemovalUseCase.restoreSubtree([childA, childB], and: removed, in: workspace, at: 0)
    XCTAssertEqual(titles, ["removed", "childA", "childB", "survivor"])
    XCTAssertFalse(removed.liveState.pendingDeletion)
    XCTAssertFalse(childA.liveState.pendingDeletion)
    XCTAssertFalse(childB.liveState.pendingDeletion)
  }

  func testRestoreSubtree_reattachesLockedChildAsSubtabWithoutUndeleting() {
    let removed = tab("removed")
    let lockedChild = tab("locked", parent: removed)
    lockedChild.locked = true
    lockedChild.parent = nil
    _ = removeForUndo(removed)
    TabRemovalUseCase.restoreSubtree([lockedChild], and: removed, in: workspace, at: 0)
    XCTAssertEqual(lockedChild.parent, removed)
    XCTAssertEqual(titles.first, "removed")
    XCTAssertTrue(workspace.tabsArray.contains(lockedChild))
  }
}

@MainActor
final class TabLockingUseCaseTests: XCTestCase {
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
    XCTAssertEqual(TabLockingUseCase.selectionToLock(from: [top, sub, top2]), [top, top2])
  }

  func testPureSubtabSelection_isKeptAsIs() {
    let top = tab("top"); let a = tab("subA", parent: top); let b = tab("subB", parent: top)
    XCTAssertEqual(TabLockingUseCase.selectionToLock(from: [a, b]), [a, b])
  }

  func testEmptySelection_staysEmpty() {
    XCTAssertEqual(TabLockingUseCase.selectionToLock(from: []), [])
  }
}
