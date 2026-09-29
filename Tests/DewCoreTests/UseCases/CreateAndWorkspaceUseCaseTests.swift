import XCTest
@testable import DewCore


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

  private func index(_ tab: BrowserTab, belowTab: BrowserTab? = nil, createLastTab: Bool = false, orderedLockedTabList: Bool = false) -> Int {
    CreateTabUseCase.insertionIndex(for: tab, in: workspace, belowTab: belowTab, createLastTab: createLastTab, orderedLockedTabList: orderedLockedTabList)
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

  func testTopLevel_createLastTab_appends() {
    _ = make("a"); _ = make("b"); let c = make("c")
    workspace.primaryTab = c
    XCTAssertEqual(index(newUnplacedTab(), createLastTab: true), 3)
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

  func testTopLevel_lockedOrdering_insertsAfterLastLockedRoot() {
    let a = make("a"); a.locked = true
    let b = make("b"); b.locked = true
    _ = make("c")
    XCTAssertEqual(index(newUnplacedTab(), belowTab: a, orderedLockedTabList: true), 2)
    XCTAssertEqual(index(newUnplacedTab(), belowTab: a, orderedLockedTabList: false), 1)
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

  private func request(title: String = "W", tabs: [BrowserTab] = [], icon: String = "🛠", separateCookies: Bool = false,
                       isPrivate: Bool = false, closesWhenEmpty: Bool = false) -> CreateWorkspaceUseCase.Request {
    .init(library: library, title: title, tabs: tabs, icon: icon, separateCookies: separateCookies, isPrivate: isPrivate, closesWhenEmpty: closesWhenEmpty)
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

  /// A new workspace goes after the person's last one, before Dew's own (Quick, then Shared with me).
  func testExecute_aNewWorkspaceGoesBeforeSharedWithMeAndQuick() {
    let first = CreateWorkspaceUseCase().execute(request(title: "A"))
    Fixture.sharedWithMe(in: library).addToTabs(BrowserTab(url: URL(string: "https://shared.example")!, title: "Shared"))
    library.ensureQuick()
    let made = CreateWorkspaceUseCase().execute(request(title: "B"))
    XCTAssertEqual(library.workspaces.map(\.title), ["A", "B", Workspace.quickTitle, "Shared with me"])
    XCTAssertTrue(library.workspaces.first === first && library.workspaces[1] === made)
  }

  func testExecute_separateCookiesIsForcedOffWhenPrivate() {
    XCTAssertFalse(CreateWorkspaceUseCase().execute(request(separateCookies: true, isPrivate: true)).separateCookies)
    let isolated = CreateWorkspaceUseCase().execute(request(separateCookies: true, isPrivate: false))
    XCTAssertTrue(isolated.separateCookies)
    XCTAssertEqual(isolated.persistentProfile, .isolated(id: isolated.id.uuidString))
    XCTAssertEqual(isolated.profileKind(forPage: UUID()), .isolated(id: isolated.id.uuidString), "one profile for the workspace's pages")
    XCTAssertFalse(CreateWorkspaceUseCase().execute(request(separateCookies: false, isPrivate: false)).separateCookies)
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
    let special = Fixture.sharedWithMe(in: library)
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
    let special = Fixture.sharedWithMe(in: library)
    Fixture.tab("https://x", in: special) // non-empty so it's visible, but still special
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
    let special = Fixture.sharedWithMe(in: library)
    library.currentWorkspace = special // special is hidden when empty and not current
    WorkspaceArchivalUseCase.archive(a, in: library)
    WorkspaceArchivalUseCase.unarchive(a, in: library)
    XCTAssertEqual(library.workspacesArray.map(\.title), ["B", "A", "Shared with me"])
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
    Fixture.sharedWithMe(in: library)
    XCTAssertEqual(WorkspaceArchivalUseCase.restoreIndex(forOriginalIndex: 3, in: library), 1)
    XCTAssertEqual(WorkspaceArchivalUseCase.restoreIndex(forOriginalIndex: 0, in: library), 0)
  }

  func testDetachPagePreferences_clearsOnlyReferencesToTheWorkspace() {
    let a = workspace("A"); let b = workspace("B")
    let prefA = PagePreference(host: "a.com"); prefA.openInWorkspace = .workspace(workspaceId: a.id.uuidString)
    let prefB = PagePreference(host: "b.com"); prefB.openInWorkspace = .workspace(workspaceId: b.id.uuidString)
    let prefShared = PagePreference(host: "s.com"); prefShared.openInWorkspace = .sharedWithMe
    [prefA, prefB, prefShared].forEach(library.addPagePreference)
    WorkspaceArchivalUseCase.detachPagePreferences(for: a, in: library)
    XCTAssertNil(prefA.openInWorkspace)
    XCTAssertEqual(prefB.openInWorkspace, .workspace(workspaceId: b.id.uuidString))
    XCTAssertEqual(prefShared.openInWorkspace, .sharedWithMe)
  }

  func testFallbackCurrentWorkspace_isTheSharedWithMeSpecial() {
    workspace("A")
    let special = Fixture.sharedWithMe(in: library)
    XCTAssertEqual(WorkspaceArchivalUseCase.fallbackCurrentWorkspace(in: library), special)
  }

  func testFallbackCurrentWorkspace_nilWithoutSpecials() {
    workspace("A")
    XCTAssertNil(WorkspaceArchivalUseCase.fallbackCurrentWorkspace(in: library))
  }
}

@MainActor
final class OpenInWorkspaceUseCaseTests: XCTestCase {
  private var library: BrowserLibrary!
  override func setUp() async throws { library = Fixture.library() }

  @discardableResult private func workspace(_ title: String) -> Workspace { Fixture.workspace(title, in: library) }
  private func tab(_ url: String, in ws: Workspace) -> BrowserTab { Fixture.tab(url, in: ws) }

  private func pagePreference(host: String, openIn: PagePreference.OpenInWorkspace, popOut: PagePreference.PopOutSetting? = nil) {
    let pref = PagePreference(host: host)
    pref.openInWorkspace = openIn
    if let popOut { pref.popOutSetting = popOut }
    library.addPagePreference(pref)
  }

  func testNoMatchingPreference_defaultsToSharedWithMe() {
    let home = workspace("Home")
    let shared = Fixture.sharedWithMe(in: library)
    let plan = OpenInWorkspaceUseCase.plan(for: tab("https://example.com", in: home), in: library)
    XCTAssertEqual(plan.targetWorkspace, shared)
    XCTAssertFalse(plan.closePopOut)
  }

  func testPreferenceNamesASpecificWorkspace_targetsIt() {
    let home = workspace("Home"); let work = workspace("Work")
    Fixture.sharedWithMe(in: library)
    let t = tab("https://work.com/dashboard", in: home)
    pagePreference(host: "work.com", openIn: .workspace(workspaceId: work.id.uuidString))
    XCTAssertEqual(OpenInWorkspaceUseCase.plan(for: t, in: library).targetWorkspace, work)
  }

  func testPreferenceMatchesIgnoringWwwPrefix() {
    let home = workspace("Home"); let work = workspace("Work")
    let t = tab("https://www.work.com/x", in: home)
    pagePreference(host: "work.com", openIn: .workspace(workspaceId: work.id.uuidString))
    XCTAssertEqual(OpenInWorkspaceUseCase.plan(for: t, in: library).targetWorkspace, work)
  }

  func testPopOutOff_requestsClosingThePopOut() {
    let home = workspace("Home"); let work = workspace("Work")
    let t = tab("https://work.com", in: home)
    pagePreference(host: "work.com", openIn: .workspace(workspaceId: work.id.uuidString), popOut: .off)
    let plan = OpenInWorkspaceUseCase.plan(for: t, in: library)
    XCTAssertTrue(plan.closePopOut)
    XCTAssertEqual(plan.targetWorkspace, work)
  }

  func testUnknownWorkspaceIdInPreference_fallsBackToSharedWithMe() {
    let home = workspace("Home")
    let shared = Fixture.sharedWithMe(in: library)
    let t = tab("https://work.com", in: home)
    pagePreference(host: "work.com", openIn: .workspace(workspaceId: UUID().uuidString))
    XCTAssertEqual(OpenInWorkspaceUseCase.plan(for: t, in: library).targetWorkspace, shared)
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

  private func tab(url: String, locked: Bool, lockedURL: String?) -> BrowserTab {
    let t = Fixture.tab(url, in: workspace)
    t.locked = locked
    t.lockedURL = lockedURL.flatMap { URL(string: $0) }
    return t
  }

  // TabLockedUrlTests (6)
  func testNotLocked_isFalse() { XCTAssertFalse(tab(url: "https://a.com/other", locked: false, lockedURL: "https://a.com/page").canGoBackToLockedURL) }
  func testLockedWithoutLockedUrl_isFalse() { XCTAssertFalse(tab(url: "https://a.com/other", locked: true, lockedURL: nil).canGoBackToLockedURL) }
  func testAtLockedUrl_isFalse() { XCTAssertFalse(tab(url: "https://a.com/page", locked: true, lockedURL: "https://a.com/page").canGoBackToLockedURL) }
  func testNavigatedAwayFromLockedUrl_isTrue() { XCTAssertTrue(tab(url: "https://a.com/other", locked: true, lockedURL: "https://a.com/page").canGoBackToLockedURL) }
  func testDiffersOnlyByFragment_isFalse() { XCTAssertFalse(tab(url: "https://a.com/page#section", locked: true, lockedURL: "https://a.com/page").canGoBackToLockedURL) }
  func testDiffersByQuery_isTrue() { XCTAssertTrue(tab(url: "https://a.com/page?q=1", locked: true, lockedURL: "https://a.com/page").canGoBackToLockedURL) }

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
}
