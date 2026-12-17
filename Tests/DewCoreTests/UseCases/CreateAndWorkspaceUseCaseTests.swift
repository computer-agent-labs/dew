import XCTest
@testable import DewCore

// Use-case tests (CreateTab, CreateWorkspace, MoveWorkspace, WorkspaceArchival,
// OpenInWorkspace) and the TabLockedUrl and UserDataTabs model tests.

@MainActor
final class CreateTabUseCaseTests: XCTestCase {
  private var library: BrowserLibrary!
  private var workspace: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    workspace = Fixture.workspace("W", in: library)
  }

  private func make(_ host: String) -> BrowserTab { Fixture.tab("https://\(host)", in: workspace) }

  private func newUnplacedTab(parent: BrowserTab? = nil) -> BrowserTab {
    let t = BrowserTab(url: nil)
    t.parent = parent
    return t
  }

  private func index(_ tab: BrowserTab, belowTab: BrowserTab? = nil, placement: CreateTabUseCase.Placement = .nextToOpener,
                     newPagePosition: NewPagePosition = .top) -> Int {
    CreateTabUseCase.insertionIndex(for: tab, in: workspace, belowTab: belowTab, placement: placement,
                                    newPagePosition: newPagePosition)
  }

  func testEmptyWorkspace_noPrimaryTab_insertsAtZero() {
    XCTAssertEqual(index(newUnplacedTab()), 0)
  }

  func testTopLevel_insertsAfterPrimaryTab() {
    let a = make("a"); _ = make("b")
    workspace.primaryTab = a
    XCTAssertEqual(index(newUnplacedTab()), 1)
  }

  func testTopLevel_belowTab_insertsAfterThatTabsSubtree() {
    _ = make("a"); let b = make("b"); _ = make("c")
    XCTAssertEqual(index(newUnplacedTab(), belowTab: b), 2)
  }

  func testTopLevel_end_appends() {
    _ = make("a"); _ = make("b"); let c = make("c")
    workspace.primaryTab = c
    XCTAssertEqual(index(newUnplacedTab(), placement: .end), 3)
  }

  /// A New Page (⌘T, the button) goes first under the hairline: before every unpinned page, after the Pinned section.
  func testTopLevel_sectionTop_isTheFirstPlaceUnderThePinnedSection() {
    let a = make("a"); _ = make("b"); let c = make("c")
    workspace.primaryTab = c
    XCTAssertEqual(index(newUnplacedTab(), placement: .sectionTop), 0, "no locked page: the list's top")
    a.pinned = true
    XCTAssertEqual(index(newUnplacedTab(), placement: .sectionTop), 1, "after the locked page")
    let a1 = make("a1"); workspace.insertIntoTabs(a1, at: 1); a1.parent = a
    XCTAssertEqual(index(newUnplacedTab(), placement: .sectionTop), 2, "and its subpages")
  }

  func testTopLevel_sectionTop_inTheSplitScreenIsBeforeItsFirstPage() {
    _ = make("a"); let s1 = make("s1"); s1.displayInSideView = true; _ = make("b")
    let side = newUnplacedTab(); side.displayInSideView = true
    XCTAssertEqual(index(side, placement: .sectionTop), 1)
    XCTAssertEqual(index(newUnplacedTab(), placement: .sectionTop), 0, "Main's is still the list's top")
  }

  /// `.sectionEdge` follows `newPagePosition`: `.top` is first under the hairline / first in Side, `.bottom` is after
  /// the section's last page (including its subpages), even when Main and Side pages are interleaved.
  func testTopLevel_sectionEdge_respectsTopAndBottomInMainAndSide() {
    let p = make("p"); p.pinned = true
    let a = make("a")
    let s1 = make("s1"); s1.displayInSideView = true
    let b = make("b")
    let b1 = make("b1"); b1.parent = b
    let s2 = make("s2"); s2.displayInSideView = true
    let s2Sub = make("s2Sub"); s2Sub.displayInSideView = true; s2Sub.parent = s2
    workspace.primaryTab = a

    XCTAssertEqual(index(newUnplacedTab(), placement: .sectionEdge, newPagePosition: .top), 1, "Main top: under pinned")
    XCTAssertEqual(index(newUnplacedTab(), placement: .sectionEdge, newPagePosition: .bottom), 5, "Main bottom: after b and its subpage")

    let side = newUnplacedTab(); side.displayInSideView = true
    XCTAssertEqual(index(side, placement: .sectionEdge, newPagePosition: .top), 2, "Side top: before s1")
    XCTAssertEqual(index(side, placement: .sectionEdge, newPagePosition: .bottom), 7, "Side bottom: after s2 and its subpage")
  }

  /// When `.nextToOpener` can't place next to its opener (pinned opener or no opener in the section), it falls back to
  /// `newPagePosition` (`.top` under hairline or `.bottom` at the section's end).
  func testTopLevel_nextToOpenerFallback_respectsNewPagePosition() {
    let a = make("a"); a.pinned = true
    let b = make("b")
    let c = make("c")
    workspace.primaryTab = a
    XCTAssertEqual(index(newUnplacedTab(), belowTab: a, newPagePosition: .bottom), 3, "pinned belowTab -> bottom")
    XCTAssertEqual(index(newUnplacedTab(), newPagePosition: .bottom), 3, "pinned primaryTab -> bottom")
    workspace.primaryTab = nil
    XCTAssertEqual(index(newUnplacedTab(), newPagePosition: .bottom), 3, "no primaryTab -> bottom")
    XCTAssertEqual(index(newUnplacedTab(), newPagePosition: .top), 1, "no primaryTab -> top under pinned")
    XCTAssertEqual(index(newUnplacedTab(), belowTab: b, newPagePosition: .bottom), 2, "unpinned opener stays next to opener")
    _ = c
  }

  func testSubtab_insertsRightAfterParent() {
    let a = make("a"); _ = make("b")
    XCTAssertEqual(index(newUnplacedTab(parent: a)), 1)
  }

  func testSubtab_insertsAfterExistingSiblings() {
    let a = make("a"); let existing = make("a-child"); existing.parent = a; _ = make("b")
    XCTAssertEqual(index(newUnplacedTab(parent: a)), 2)
  }

  func testSubtab_pendingDeletionSiblingsAreNotCounted() {
    let a = make("a"); let deleted = make("a-child"); deleted.parent = a
    deleted.liveState.pendingDeletion = true
    _ = make("b")
    XCTAssertEqual(index(newUnplacedTab(parent: a)), 1)
  }

  /// A page opened from a pinned one (Open as Page, Duplicate, the page shown) isn't pinned: it goes under the hairline,
  /// first there, not next to its opener.
  func testTopLevel_fromAPinnedPage_goesUnderThePinnedSection() {
    let a = make("a"); a.pinned = true
    let b = make("b"); b.pinned = true
    let c = make("c")
    XCTAssertEqual(index(newUnplacedTab(), belowTab: a), 2)
    workspace.primaryTab = b
    XCTAssertEqual(index(newUnplacedTab()), 2)
    XCTAssertEqual(index(newUnplacedTab(), belowTab: c), 3, "from an unlocked page: next to it")
  }

  func testAppliedIndex_landsSubtabImmediatelyAfterParent() {
    let a = make("a"); let b = make("b")
    let new = newUnplacedTab(parent: a)
    workspace.insertIntoTabs(new, at: index(new))
    XCTAssertEqual(workspace.tabsArray, [a, new, b])
  }

  private func request(url: URL = URL(string: "https://x")!, title: String = "T", overriddenTitle: String? = nil,
                       displayInSideView: Bool = false, parent: BrowserTab? = nil) -> CreateTabUseCase.Request {
    .init(workspace: workspace, url: url, title: title, overriddenTitle: overriddenTitle,
          displayInSideView: displayInSideView, parent: parent)
  }

  func testExecute_setsCorePropertiesAndAttachesToWorkspace() {
    let tab = CreateTabUseCase().execute(request(url: URL(string: "https://example.com")!, title: "Example",
                                                 overriddenTitle: "Pinned", displayInSideView: true))
    XCTAssertEqual(tab.url, URL(string: "https://example.com")!)
    XCTAssertEqual(tab.title, "Example")
    XCTAssertEqual(tab.overriddenTitle, "Pinned")
    XCTAssertTrue(tab.displayInSideView)
    XCTAssertTrue(workspace.tabsArray.contains(tab))
    XCTAssertTrue(tab.workspace === workspace)
  }

  func testExecute_subtab_flattensParentToRootAncestor() {
    let root = make("root"); let child = make("child"); child.parent = root
    let tab = CreateTabUseCase().execute(request(parent: child))
    XCTAssertEqual(tab.parent, root)
  }
}

@MainActor
final class CreateWorkspaceUseCaseTests: XCTestCase {
  private var library: BrowserLibrary!

  override func setUp() async throws { library = Fixture.library() }

  private func request(title: String = "W", tabs: [BrowserTab] = [], icon: String = "🛠", ownProfile: Bool = false,
                       isPrivate: Bool = false, closesWhenEmpty: Bool = false) -> CreateWorkspaceUseCase.Request {
    .init(library: library, title: title, tabs: tabs, icon: icon, ownProfile: ownProfile, isPrivate: isPrivate, closesWhenEmpty: closesWhenEmpty)
  }

  func testExecute_setsPropertiesAndAttachesToUser() {
    let ws = CreateWorkspaceUseCase().execute(request(title: "Work", icon: "💼", isPrivate: true, closesWhenEmpty: true))
    XCTAssertEqual(ws.title, "Work")
    XCTAssertEqual(ws.icon, "💼")
    XCTAssertTrue(ws.isPrivate)
    XCTAssertTrue(ws.closesWhenEmpty)
    XCTAssertTrue(library.workspacesArray.contains(ws))
    XCTAssertNil(ws.persistentProfile, "a private workspace keeps nothing")
    let page = UUID()
    XCTAssertEqual(ws.profileKind(forPage: page), .incognito(id: page.uuidString), "each private page has its own context")
    XCTAssertNotEqual(ws.profileKind(forPage: page), ws.profileKind(forPage: UUID()))
  }

  /// Only an incognito workspace closes when emptied.
  func testExecute_closesWhenEmptyOnlyWhenPrivate() {
    XCTAssertFalse(CreateWorkspaceUseCase().execute(request(isPrivate: false, closesWhenEmpty: true)).closesWhenEmpty)
  }

  /// A new workspace goes after the person's last one, before Dew's own (Junk drawer, then Agent hub).
  func testExecute_aNewWorkspaceGoesBeforeBuiltIns() {
    let first = CreateWorkspaceUseCase().execute(request(title: "A"))
    library.ensureAgents()
    library.ensureQuick()
    let made = CreateWorkspaceUseCase().execute(request(title: "B"))
    XCTAssertEqual(library.workspaces.map(\.title), ["A", "B", Workspace.quickTitle, Workspace.agentsTitle])
    XCTAssertTrue(library.workspaces.first === first && library.workspaces[1] === made)
  }

  func testExecute_ownProfileIsForcedOffWhenPrivate() {
    XCTAssertFalse(CreateWorkspaceUseCase().execute(request(ownProfile: true, isPrivate: true)).profileID != nil)
    let isolated = CreateWorkspaceUseCase().execute(request(ownProfile: true, isPrivate: false))
    XCTAssertTrue(isolated.profileID != nil)
    XCTAssertEqual(isolated.persistentProfile, .isolated(id: isolated.id.uuidString))
    XCTAssertEqual(isolated.profileKind(forPage: UUID()), .isolated(id: isolated.id.uuidString), "one profile for the workspace's pages")
    XCTAssertFalse(CreateWorkspaceUseCase().execute(request(ownProfile: false, isPrivate: false)).profileID != nil)
  }

  func testExecute_insertsProvidedTabs() {
    let temp = Fixture.workspace("tmp", in: library)
    let t1 = Fixture.tab("https://1", in: temp)
    let t2 = Fixture.tab("https://2", in: temp)
    let ws = CreateWorkspaceUseCase().execute(request(tabs: [t1, t2]))
    XCTAssertEqual(Set(ws.tabsArray), [t1, t2])
    XCTAssertTrue(temp.tabsArray.isEmpty, "a tab lives in exactly one workspace")
  }

  func testInsertionIndex_emptyUser_isZero() {
    XCTAssertEqual(CreateWorkspaceUseCase.insertionIndex(in: library), 0)
  }

  func testInsertionIndex_afterLastRegularVisibleWorkspace() {
    Fixture.workspace("A", in: library); Fixture.workspace("B", in: library)
    XCTAssertEqual(CreateWorkspaceUseCase.insertionIndex(in: library), 2)
  }

  func testInsertionIndex_keepsRegularsBeforeSpecialWorkspaces() {
    let a = Fixture.workspace("A", in: library)
    let special = library.ensureQuick()
    XCTAssertEqual(CreateWorkspaceUseCase.insertionIndex(in: library), 1)
    XCTAssertEqual(library.workspacesArray, [a, special])
  }

  func testExecute_positionsNewWorkspaceAfterExistingRegulars() {
    let a = Fixture.workspace("A", in: library)
    let ws = CreateWorkspaceUseCase().execute(request(title: "New"))
    XCTAssertEqual(library.workspacesArray, [a, ws])
  }
}

@MainActor
final class MoveWorkspaceUseCaseTests: XCTestCase {
  private var library: BrowserLibrary!
  override func setUp() async throws { library = Fixture.library() }

  @discardableResult private func workspace(_ title: String) -> Workspace { Fixture.workspace(title, in: library) }

  private func moveWorkspace(_ ws: Workspace, to index: Int) {
    library.removeFromWorkspaces(ws)
    library.insertIntoWorkspaces(ws, at: index)
  }

  func testMovingUp_targetsTheSlotOfTheWorkspaceAbove() {
    let a = workspace("A"); let b = workspace("B"); workspace("C")
    let index = MoveWorkspaceUseCase.targetIndexMovingUp(b, in: library)
    XCTAssertEqual(index, library.workspacesArray.firstIndex(of: a))
    moveWorkspace(b, to: index!)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["B", "A", "C"])
  }

  func testMovingUp_firstWorkspace_isNoOp() {
    let a = workspace("A"); workspace("B")
    XCTAssertNil(MoveWorkspaceUseCase.targetIndexMovingUp(a, in: library))
  }

  func testMovingDown_targetsTheSlotOfTheWorkspaceBelow() {
    workspace("A"); let b = workspace("B"); let c = workspace("C")
    let index = MoveWorkspaceUseCase.targetIndexMovingDown(b, in: library)
    XCTAssertEqual(index, library.workspacesArray.firstIndex(of: c))
    moveWorkspace(b, to: index!)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["A", "C", "B"])
  }

  func testMovingDown_lastWorkspace_isNoOp() {
    workspace("A"); let b = workspace("B")
    XCTAssertNil(MoveWorkspaceUseCase.targetIndexMovingDown(b, in: library))
  }

  func testMovingUp_ineligibleSpecialWorkspace_isNoOp() {
    workspace("A")
    let special = library.ensureQuick()
    XCTAssertNil(MoveWorkspaceUseCase.targetIndexMovingUp(special, in: library))
  }

  func testAdjustedIndex_movingAboveALaterWorkspace_decrementsNewIndex() {
    let a = workspace("A"); workspace("B"); let c = workspace("C")
    let result = MoveWorkspaceUseCase.adjustedIndex(moving: a, relativeTo: c, isAbove: true, in: library)
    XCTAssertEqual(result?.oldIndex, 0)
    XCTAssertEqual(result?.newIndex, 1)
    moveWorkspace(a, to: result!.newIndex)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["B", "A", "C"])
  }

  func testAdjustedIndex_movingBelowAnEarlierWorkspace_incrementsNewIndex() {
    let a = workspace("A"); workspace("B"); let c = workspace("C")
    let result = MoveWorkspaceUseCase.adjustedIndex(moving: c, relativeTo: a, isAbove: false, in: library)
    XCTAssertEqual(result?.oldIndex, 2)
    XCTAssertEqual(result?.newIndex, 1)
  }

  func testAdjustedIndex_sameWorkspace_isNil() {
    let a = workspace("A")
    XCTAssertNil(MoveWorkspaceUseCase.adjustedIndex(moving: a, relativeTo: a, isAbove: true, in: library))
  }
}

@MainActor
final class WorkspaceArchivalUseCaseTests: XCTestCase {
  private var library: BrowserLibrary!
  override func setUp() async throws { library = Fixture.library() }

  @discardableResult private func workspace(_ title: String) -> Workspace { Fixture.workspace(title, in: library) }

  func testArchive_movesWorkspaceToArchivedListAndStamps() {
    let a = workspace("A"); workspace("B")
    let timestamp = Date(timeIntervalSince1970: 1000)
    WorkspaceArchivalUseCase.archive(a, in: library, timestamp: timestamp)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["B"])
    XCTAssertEqual(library.archivedWorkspacesArray, [a])
    XCTAssertEqual(a.archivedTimestamp, timestamp)
  }

  func testUnarchive_restoresAtEndOfRegulars_beforeSpecials() {
    let a = workspace("A"); workspace("B")
    library.ensureQuick()
    WorkspaceArchivalUseCase.archive(a, in: library)
    WorkspaceArchivalUseCase.unarchive(a, in: library)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["B", "A", Workspace.quickTitle])
    XCTAssertTrue(library.archivedWorkspacesArray.isEmpty)
    XCTAssertNil(a.archivedTimestamp)
  }

  func testRemove_activeWorkspace_leavesTheActiveList() {
    let a = workspace("A"); workspace("B")
    WorkspaceArchivalUseCase.remove(a, from: library)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["B"])
    XCTAssertTrue(library.archivedWorkspacesArray.isEmpty)
  }

  func testRemove_archivedWorkspace_leavesTheArchivedList() {
    let a = workspace("A"); workspace("B")
    WorkspaceArchivalUseCase.archive(a, in: library)
    WorkspaceArchivalUseCase.remove(a, from: library)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["B"])
    XCTAssertTrue(library.archivedWorkspacesArray.isEmpty)
  }

  func testRestoreArchived_reinsertsAtOriginalSlot() {
    let a = workspace("A"); workspace("B"); workspace("C")
    let originalIndex = library.workspacesArray.firstIndex(of: a)!
    WorkspaceArchivalUseCase.archive(a, in: library)
    WorkspaceArchivalUseCase.restoreArchived(a, in: library, originalIndex: originalIndex)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["A", "B", "C"])
    XCTAssertTrue(library.archivedWorkspacesArray.isEmpty)
    XCTAssertNil(a.archivedTimestamp)
  }

  func testRestoreIndex_clampsWhenTheListShrank() {
    workspace("A")
    library.ensureQuick()
    XCTAssertEqual(WorkspaceArchivalUseCase.restoreIndex(forOriginalIndex: 3, in: library), 1)
    XCTAssertEqual(WorkspaceArchivalUseCase.restoreIndex(forOriginalIndex: 0, in: library), 0)
  }

  func testDetachPagePreferences_clearsOnlyReferencesToTheWorkspace() {
    let a = workspace("A"); let b = workspace("B")
    let prefA = PagePreference(host: "a.com"); prefA.openInWorkspace = .workspace(workspaceId: a.id.uuidString)
    let prefB = PagePreference(host: "b.com"); prefB.openInWorkspace = .workspace(workspaceId: b.id.uuidString)
    let prefJunkDrawer = PagePreference(host: "s.com"); prefJunkDrawer.openInWorkspace = .junkDrawer
    [prefA, prefB, prefJunkDrawer].forEach(library.addPagePreference)
    WorkspaceArchivalUseCase.detachPagePreferences(for: a, in: library)
    XCTAssertNil(prefA.openInWorkspace)
    XCTAssertEqual(prefB.openInWorkspace, .workspace(workspaceId: b.id.uuidString))
    XCTAssertEqual(prefJunkDrawer.openInWorkspace, .junkDrawer)
  }

  func testFallbackCurrentWorkspace_isJunkDrawer() {
    workspace("A")
    library.ensureAgents()
    let quick = library.ensureQuick()
    XCTAssertTrue(WorkspaceArchivalUseCase.fallbackCurrentWorkspace(in: library) === quick)
  }

  func testFallbackCurrentWorkspace_nilWithoutJunkDrawer() {
    workspace("A")
    library.ensureAgents()
    XCTAssertNil(WorkspaceArchivalUseCase.fallbackCurrentWorkspace(in: library))
  }
}

@MainActor
final class TabModelTests: XCTestCase {
  private var library: BrowserLibrary!
  private var workspace: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    workspace = Fixture.workspace("W", in: library)
  }

  private func tab(url: String, pinned: Bool, pinnedURL: String?) -> BrowserTab {
    let t = Fixture.tab(url, in: workspace)
    t.pinned = pinned
    t.pinnedURL = pinnedURL.flatMap { URL(string: $0) }
    return t
  }

  // TabLockedUrlTests (6)
  func testCanGoBackToPinnedURL() {
    let rows: [(String, String, Bool, String?, Bool)] = [
      ("not locked", "https://a.com/other", false, "https://a.com/page", false),
      ("locked without a locked URL", "https://a.com/other", true, nil, false),
      ("at the locked URL", "https://a.com/page", true, "https://a.com/page", false),
      ("navigated away from the locked URL", "https://a.com/other", true, "https://a.com/page", true),
      ("differs only by fragment", "https://a.com/page#section", true, "https://a.com/page", false),
      ("differs by query", "https://a.com/page?q=1", true, "https://a.com/page", true),
    ]
    for (label, url, pinned, pinnedURL, expected) in rows {
      // Each row on its own library and workspace, as the six separate tests had.
      library = Fixture.library()
      workspace = Fixture.workspace("W", in: library)
      XCTAssertEqual(tab(url: url, pinned: pinned, pinnedURL: pinnedURL).canGoBackToPinnedURL, expected, label)
    }
  }

  // UserDataTabsTests (4)
  func testAllTabs_spansWorkspacesInGraphOrder() {
    let ws2 = Fixture.workspace("B", in: library)
    let t1 = Fixture.tab("https://1", in: workspace)
    let t2 = Fixture.tab("https://2", in: workspace)
    let t3 = Fixture.tab("https://3", in: ws2)
    XCTAssertEqual(library.allTabs, [t1, t2, t3])
  }

  func testAllTabs_isScopedToLibrary() {
    let other = Fixture.library()
    let mine = Fixture.tab("https://mine", in: workspace)
    let theirs = Fixture.tab("https://other", in: Fixture.workspace("other", in: other))
    XCTAssertEqual(library.allTabs, [mine])
    XCTAssertFalse(library.allTabs.contains(theirs))
  }

  func testAllTabs_emptyLibrary() {
    XCTAssertTrue(Fixture.library().allTabs.isEmpty)
  }

  func testAllTabs_reflectsLiveGraphMutation() {
    XCTAssertTrue(library.allTabs.isEmpty)
    let t = Fixture.tab("https://x", in: workspace)
    XCTAssertEqual(library.allTabs, [t])
  }

  // Model invariants
  func testRowTitles() {
    let t = Fixture.tab("https://www.google.com/search?q=swift+concurrency", in: workspace)
    t.title = "swift concurrency - Google Search"
    XCTAssertEqual(t.titleForTabRow, "swift concurrency")
    let n = Fixture.tab(BrowserTab.newPageURL.absoluteString, in: workspace)
    XCTAssertEqual(n.titleForTabRow, "New Page")
    let o = Fixture.tab("https://example.com/a", title: "Example", in: workspace)
    o.overriddenTitle = "Mine"
    XCTAssertEqual(o.titleForTabRow, "Mine")
    let u = BrowserTab(url: URL(string: "https://host.dev/x")!)
    XCTAssertEqual(u.titleForTabRow, "host.dev")
    XCTAssertEqual(BrowserTab(url: nil).titleForTabRow, "Unnamed page")
  }

  /// The rename field's placeholder is never empty: an empty page title (loading, no <title>) falls back to the URL.
  func testRenamePlaceholder() {
    XCTAssertEqual(BrowserTab(url: URL(string: "https://example.com/a")!, title: "Example").renamePlaceholder, "Example")
    XCTAssertEqual(BrowserTab(url: URL(string: "https://example.com/a")!, title: "").renamePlaceholder, "https://example.com/a")
    XCTAssertEqual(BrowserTab(url: URL(string: "https://example.com/a")!).renamePlaceholder, "https://example.com/a")
    XCTAssertEqual(BrowserTab(url: nil, title: "").renamePlaceholder, "Page title")
  }

  func testChildrenFollowParentPointer() {
    let a = Fixture.tab("https://a", in: workspace)
    let b = Fixture.tab("https://b", in: workspace, parent: a)
    XCTAssertEqual(a.childTabs, [b])
    b.parent = nil
    XCTAssertTrue(a.childTabs.isEmpty)
  }

  func testMoveWritesOnlyTheMovedTab() {
    let tabs = (0..<20).map { Fixture.tab("https://t\($0)", in: workspace) }
    _ = library.changeLog.drain()
    workspace.removeFromTabs(tabs[15])
    workspace.insertIntoTabs(tabs[15], at: 3)
    let drained = library.changeLog.drain()
    XCTAssertEqual(drained.tabs.map(\.id), [tabs[15].id], "fractional keys: one row rewritten")
    let keys = workspace.tabs.map(\.sortKey)
    XCTAssertEqual(keys, keys.sorted(), "sort keys stay monotonic")
  }

  func testSortKeysRebalanceWhenGapExhausted() {
    let a = Fixture.tab("https://a", in: workspace)
    _ = Fixture.tab("https://b", in: workspace)
    for i in 0..<200 {
      let t = BrowserTab(url: URL(string: "https://n\(i)"))
      workspace.insertIntoTabs(t, at: 1) // always between a and the previous insert
    }
    let keys = workspace.tabs.map(\.sortKey)
    XCTAssertEqual(Set(keys).count, keys.count, "keys unique")
    XCTAssertEqual(keys, keys.sorted())
    XCTAssertTrue(workspace.tabs.first === a)
  }

  func testBatchInsertAtZeroAndMiddleKeepsMonotonicKeysWithoutRespacing() {
    let existing = (0..<100).map { Fixture.tab("https://e\($0)", in: workspace) }
    _ = library.changeLog.drain()

    let front = (0..<150).map { BrowserTab(url: URL(string: "https://f\($0)")) }
    workspace.insertIntoTabs(front, at: 0)
    let drainedFront = library.changeLog.drain()
    XCTAssertEqual(workspace.tabs, front + existing)
    XCTAssertEqual(Set(drainedFront.tabs.map(\.id)), Set(front.map(\.id)),
                   "batch insert at index 0 touches only the inserted tabs, with no full-workspace respace")
    let keysAfterFront = workspace.tabs.map(\.sortKey)
    XCTAssertEqual(Set(keysAfterFront).count, keysAfterFront.count)
    XCTAssertEqual(keysAfterFront, keysAfterFront.sorted())

    let middle = (0..<150).map { BrowserTab(url: URL(string: "https://m\($0)")) }
    workspace.insertIntoTabs(middle, at: 150)
    let drainedMid = library.changeLog.drain()
    XCTAssertEqual(workspace.tabs, front + middle + existing)
    XCTAssertEqual(Set(drainedMid.tabs.map(\.id)), Set(middle.map(\.id)),
                   "batch insert between spaced neighbors interpolates without touching existing tabs")
    let keysAfterMid = workspace.tabs.map(\.sortKey)
    XCTAssertEqual(Set(keysAfterMid).count, keysAfterMid.count)
    XCTAssertEqual(keysAfterMid, keysAfterMid.sorted())

    // Cross-workspace batch move + duplicate dedup (last occurrence wins).
    let other = Fixture.workspace("Other", in: library)
    let moved = (0..<20).map { Fixture.tab("https://o\($0)", in: other) }
    workspace.insertIntoTabs([moved[0], moved[1], moved[0]] + Array(moved.dropFirst(2)), at: 0)
    XCTAssertTrue(other.tabs.isEmpty)
    XCTAssertEqual(Array(workspace.tabs.prefix(20)), [moved[1], moved[0]] + Array(moved.dropFirst(2)))
    let finalKeys = workspace.tabs.map(\.sortKey)
    XCTAssertEqual(Set(finalKeys).count, finalKeys.count)
    XCTAssertEqual(finalKeys, finalKeys.sorted())
  }

  func testReorderTabsTouchesOnlyMovedTabsAndHandlesLargeBlockMoves() {
    let tabs = (0..<250).map { Fixture.tab("https://r\($0)", in: workspace) }
    _ = library.changeLog.drain()

    // Move the last 120 tabs to the front in one reorderTabs call.
    let tail = Array(tabs.suffix(120))
    let head = Array(tabs.prefix(130))
    workspace.reorderTabs(tail + head)
    let drained = library.changeLog.drain()
    XCTAssertEqual(workspace.tabs, tail + head)
    XCTAssertEqual(Set(drained.tabs.map(\.id)), Set(tail.map(\.id)),
                   "only the 120 moved tabs are rekeyed; the 130 in-order tabs stay untouched")
    let keys = workspace.tabs.map(\.sortKey)
    XCTAssertEqual(Set(keys).count, keys.count)
    XCTAssertEqual(keys, keys.sorted())

    // When a gap between kept keys is already exhausted, reorderTabs respaces once cleanly.
    tabs[0].sortKey = 1.0
    tabs[1].sortKey = 1.0 + 1e-13
    workspace.reorderTabs([tabs[0], tabs[2], tabs[1]] + Array(tabs.dropFirst(3)))
    let respaced = workspace.tabs.map(\.sortKey)
    XCTAssertEqual(Set(respaced).count, respaced.count)
    XCTAssertEqual(respaced, respaced.sorted())
  }
}
