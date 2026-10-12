import GRDB
import XCTest
@testable import DewCore

/// Nothing of a private workspace is tracked: no history, no Lazy Search suggestions. Private
/// workspaces are never saved, synced or offered outside private workspaces, and their pages don't cross into normal ones.
@MainActor
final class PrivateBrowsingTests: XCTestCase {
  var library: BrowserLibrary!
  var actions: BrowserActions!
  var normal: Workspace!
  var incognito: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    normal = Fixture.workspace("Home", in: library)
    incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    library.currentWorkspace = normal
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "private-\(UUID())")!),
                             effects: RecordingEffects())
  }

  private func ids(_ sql: String, in db: AppDatabase) throws -> [String] {
    try db.writer.read { try String.fetchAll($0, sql: sql) }
  }

  // MARK: Session store

  func testPrivateWorkspacesAndTheirPagesAreNeverWritten() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let kept = Fixture.tab("https://kept.example", in: normal)
    Fixture.tab("https://secret.example", in: incognito)
    library.changeLog.touch(normal)
    library.changeLog.touch(incognito)
    await store.waitForWrites()
    XCTAssertEqual(try ids("SELECT id FROM workspace", in: db), [normal.id.uuidString])
    XCTAssertEqual(try ids("SELECT id FROM tab", in: db), [kept.id.uuidString])
    XCTAssertEqual(try ids("SELECT url FROM tab", in: db), ["https://kept.example"])
  }

  func testTurningPrivateDeletesTheRowsAndTurningNormalWritesThemAgain() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let page = Fixture.tab("https://page.example", in: normal)
    await store.waitForWrites()
    XCTAssertEqual(try ids("SELECT id FROM tab", in: db), [page.id.uuidString])

    actions.editWorkspace(normal, isPrivate: true)
    page.title = "Typed while private"
    await store.waitForWrites()
    XCTAssertTrue(try ids("SELECT id FROM workspace", in: db).isEmpty)
    XCTAssertTrue(try ids("SELECT id FROM tab", in: db).isEmpty)

    actions.editWorkspace(normal, isPrivate: false)
    await store.waitForWrites()
    XCTAssertEqual(try ids("SELECT id FROM workspace", in: db), [normal.id.uuidString])
    XCTAssertEqual(try ids("SELECT id FROM tab", in: db), [page.id.uuidString], "a normal workspace again: saved from then on")
  }

  func testRenamingAPrivateWorkspaceWritesNothing() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let ephemeral = actions.createPrivateWorkspace()
    await store.waitForWrites()
    actions.editWorkspace(ephemeral, title: "Renamed")   // user edit: no longer auto-closing
    XCTAssertFalse(ephemeral.closesWhenEmpty)
    store.flushSynchronously()
    XCTAssertFalse(try ids("SELECT id FROM workspace", in: db).contains(ephemeral.id.uuidString))
  }

  func testTheStoredCurrentWorkspaceIsNeverAPrivateOne() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    func stored() -> String? { store.readAppState(AppStateKey.currentWorkspaceId) }
    library.changeLog.touchLibrary()
    await store.waitForWrites()
    XCTAssertEqual(stored(), normal.id.uuidString)
    library.currentWorkspace = incognito
    await store.waitForWrites()
    XCTAssertEqual(stored(), normal.id.uuidString, "the last normal workspace stays")
    let other = Fixture.workspace("Other", in: library)
    library.currentWorkspace = other
    store.flushSynchronously()
    XCTAssertEqual(stored(), other.id.uuidString)
    library.currentWorkspace = incognito
    store.flushSynchronously()
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).currentWorkspace?.id, other.id)
  }

  func testPrivateRowsFoundAtLaunchAreDiscarded() throws {
    let db = try AppDatabase.inMemory()
    let secret = UUID(), home = UUID(), secretTab = UUID(), homeTab = UUID()
    try db.writer.write { db in
      for (id, title, isPrivate) in [(home, "Home", false), (secret, "Private", true)] {
        try WorkspaceRecord(id: id.uuidString, sortKey: 0, title: title, icon: nil, iconURL: nil, isPrivate: isPrivate, separateCookies: false,
                            autoClosing: false, archivedAt: nil, showBadge: false, pinnedExtensionIds: nil, activeExtensionIds: nil,
                            primaryTabId: nil, secondaryTabId: nil, createdAt: Date()).insert(db)
      }
      for (id, workspace, url) in [(homeTab, home, "https://home.example"), (secretTab, secret, "https://secret.example")] {
        try TabRecord(id: id.uuidString, workspaceId: workspace.uuidString, sortKey: 0, parentId: nil, url: url, title: nil,
                      overriddenTitle: nil, faviconURL: nil, displayInSideView: false, locked: false, lockedURL: nil,
                      collapseChildren: false, lastAccessed: nil, createdAt: Date(),
                      dewAgentReport: nil).insert(db)
      }
      try AppStateRecord(key: AppStateKey.currentWorkspaceId, value: secret.uuidString).upsert(db)
    }
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.map(\.id), [home])
    XCTAssertEqual(restored.currentWorkspace?.id, home)
    XCTAssertEqual(try ids("SELECT id FROM workspace", in: db), [home.uuidString])
    XCTAssertEqual(try ids("SELECT url FROM tab", in: db), ["https://home.example"])
    XCTAssertNil(try db.writer.read { try AppStateRecord.fetchOne($0, key: AppStateKey.currentWorkspaceId) })
  }

  func testTheAppDatabaseOverwritesDeletedRows() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("private-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try AppDatabase.open(at: folder.appendingPathComponent("Dew.sqlite"))
    XCTAssertEqual(try db.writer.read { try Int.fetchOne($0, sql: "PRAGMA secure_delete") }, 1)
  }

  // MARK: Moving and copying pages

  func testPagesDontMoveOrCopyAcrossThePrivateBoundary() {
    let page = Fixture.tab("https://page.example", in: normal)
    let secret = Fixture.tab("https://secret.example", in: incognito)
    actions.moveTab(secret, to: normal)
    actions.moveTab(page, to: incognito)
    XCTAssertTrue(secret.workspace === incognito, "a private page never becomes a saved, synced one")
    XCTAssertTrue(page.workspace === normal, "a shared-profile page never joins a private workspace")
    XCTAssertNil(actions.duplicateTab(secret, in: normal))
    XCTAssertNil(actions.duplicateTab(page, in: incognito))
    XCTAssertEqual(normal.tabs, [page])
    XCTAssertEqual(incognito.tabs, [secret])

    let otherPrivate = actions.createPrivateWorkspace(goTo: false)
    actions.moveTab(secret, to: otherPrivate)
    XCTAssertTrue(secret.workspace === otherPrivate, "between private workspaces as before")
    let work = Fixture.workspace("Work", in: library)
    XCTAssertNotNil(actions.duplicateTab(page, in: work), "between normal workspaces as before")
  }

  func testDropsOnAWorkspaceTileAcrossTheBoundaryAreRefusedAndThePlusMakesAPrivateWorkspace() {
    let secret = Fixture.tab("https://secret.example", in: incognito)
    library.currentWorkspace = incognito
    XCTAssertEqual(TabDropResolver.dropOnWorkspace(normal, session: TabDragSession(draggingTab: secret), actions: actions), .cancelled)
    XCTAssertTrue(secret.workspace === incognito)
    XCTAssertEqual(TabDropResolver.dropOnNewWorkspaceButton(session: TabDragSession(draggingTab: secret), actions: actions), .createdWorkspace)
    XCTAssertEqual(secret.workspace?.isPrivate, true, "\"+\" with a private page makes a private workspace")
    XCTAssertFalse(secret.workspace === incognito)
  }

  // MARK: Closed pages and archiving

  func testAClosedPrivatePageStaysPrivateAndGoesWithItsWorkspace() {
    let keep = Fixture.tab("https://keep.example", in: incognito)
    let secret = Fixture.tab("https://secret.example", in: incognito)
    actions.removeTab(secret)
    XCTAssertNil(secret.workspace)
    XCTAssertFalse(secret.isInPrivateWorkspace)
    XCTAssertTrue(secret.isPrivatePage, "privacy is kept when the page leaves its list")
    XCTAssertEqual(secret.privateWorkspaceID, incognito.id)
    XCTAssertTrue(actions.recentlyClosed.contains(secret))
    let page = Fixture.tab("https://page.example", in: normal)
    actions.removeTab(page)
    XCTAssertFalse(page.isPrivatePage)

    actions.deleteWorkspace(incognito)
    XCTAssertFalse(actions.recentlyClosed.contains(secret), "forgotten with its workspace")
    XCTAssertTrue(actions.recentlyClosed.contains(page))
    _ = keep
  }

  // MARK: Incognito workspaces (⇧W)

  func testANewIncognitoWorkspaceIsCalledIncognitoAndShowsTheHat() {
    let ws = actions.createPrivateWorkspace()
    XCTAssertTrue(ws.isPrivate && ws.closesWhenEmpty)
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertEqual(ws.title, "Incognito")
    XCTAssertEqual(ws.icon, "dew.incognito")
    XCTAssertEqual(SidebarGlyph.resolve(ws.icon ?? ""), .custom(.incognito), "tiles, headers and breadcrumbs draw the symbol")
    XCTAssertEqual(IconTextKind.classify(ws.icon ?? ""), .custom(.incognito))
    let summary = WorkspaceSummary(title: ws.displayTitle, icon: ws.icon ?? "", isPrivate: true)
    XCTAssertEqual(summary.iconSpec, .custom("dew.incognito"), "Lazy Search and the modals draw the symbol")
    XCTAssertEqual(IconText.titleWithIcon(summary), "Incognito", "the symbol's name is never shown as text")
    XCTAssertEqual(ws.titleWithIcon(), "Incognito")
  }

  func testClosingAnIncognitoWorkspacesLastPageRemovesIt() throws {
    // Only ever a New Page: Quick stays, an incognito workspace goes.
    let quickPage = actions.openQuick()
    let quick = try XCTUnwrap(quickPage?.workspace)
    XCTAssertTrue(quick.isQuick)
    quickPage.map { actions.removeTab($0, userInitiated: false) }
    XCTAssertTrue(library.workspaces.contains(quick), "Quick never closes when emptied")

    let quiet = actions.createPrivateWorkspace()
    let newPage = actions.newPage(openCommandBar: false)
    XCTAssertTrue(newPage?.workspace === quiet)
    newPage.map { actions.removeTab($0, userInitiated: false) }
    XCTAssertFalse(library.workspaces.contains(quiet), "its only New Page closed")
    XCTAssertFalse(library.currentWorkspace === quiet)

    // Pages visited, the last one marked as done.
    let visited = actions.createPrivateWorkspace()
    let first = Fixture.tab("https://one.example", in: visited)
    let second = Fixture.tab("https://two.example", in: visited)
    actions.noteNavigation(in: visited)
    actions.removeTab(first)
    XCTAssertTrue(library.workspaces.contains(visited), "a page is left")
    actions.removeTab(second)
    XCTAssertFalse(library.workspaces.contains(visited), "its last page closed")
  }

  func testArchivingAPrivateWorkspaceDeletesIt() {
    Fixture.tab("https://secret.example", in: incognito)
    actions.archiveWorkspace(incognito)
    XCTAssertFalse(library.workspaces.contains(incognito))
    XCTAssertFalse(library.archivedWorkspaces.contains(incognito), "never kept in Archived Workspaces")
  }

  // MARK: History and site settings

  func testSiteSettingsChangedOnAPrivatePageStayInMemoryForPrivatePages() {
    let saved = PagePreference(host: "site.example")
    saved.zoomFactor = 1.5
    library.addPagePreference(saved)
    let editor = SitePreferenceEditor(host: "site.example", store: PrivateSitePreferenceStore(library: library))
    editor.setZoomPercent(80)
    XCTAssertEqual(saved.zoomFactor, 1.5, "the saved row is untouched")
    XCTAssertEqual(library.pagePreferences.count, 1)
    XCTAssertEqual(library.privatePagePreferences.first?.zoomFactor, 0.8)
    let url = URL(string: "https://site.example/a")
    XCTAssertEqual(library.pagePreference(for: url, isPrivate: true)?.zoomFactor, 0.8)
    XCTAssertEqual(library.pagePreference(for: url, isPrivate: false)?.zoomFactor, 1.5, "normal pages don't see it")
    editor.reset()
    XCTAssertEqual(saved.zoomFactor, 1.5)

    let newSite = SitePreferenceEditor(host: "new.example", store: PrivateSitePreferenceStore(library: library))
    newSite.setPermission(.camera, .always)
    XCTAssertNil(library.pagePreference(for: URL(string: "https://new.example")), "not a saved (or synced) row")
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://new.example"), isPrivate: true)?.camera, .always)
  }
}

/// Lazy Search from a normal workspace lists nothing of private browsing; from a private one it is unchanged.
@MainActor
final class PrivateLazySearchTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!
  private var secretWorkspace: WorkspaceSummary!
  private var secretTab: TabSummary!
  private var closedSecret: TabSummary!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    secretWorkspace = WorkspaceSummary(title: "Private", icon: "✋", isPrivate: true, tabCount: 1, lastAccessed: Date(timeIntervalSinceNow: -5))
    context.workspaces.append(secretWorkspace)
    secretTab = TabSummary(workspaceID: secretWorkspace.id, title: "Secret clinic", url: URL(string: "https://clinic.example"),
                           isPlayingAudio: true, lastAccessed: Date(timeIntervalSinceNow: -1), isPrivate: true,
                           privateWorkspaceID: secretWorkspace.id)
    context.tabs.append(secretTab)
    closedSecret = TabSummary(title: "Secret bank", url: URL(string: "https://bank.example"), lastAccessed: Date(timeIntervalSinceNow: -2),
                              isPendingDeletion: true, timeDeleted: Date(), privateWorkspaceID: secretWorkspace.id)
    context.recentlyClosedTabs = [closedSecret]
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  private func makeModel(_ request: LazySearchRequest = LazySearchRequest(),
                         suggestions: any SearchSuggestionsFetching = NoSuggestionsClient()) -> LazySearchModel {
    env.modals.present(.lazySearch(request))
    return LazySearchModel(env: env, request: request, suggestionsClient: suggestions)
  }

  private func allTitles(_ model: LazySearchModel) -> [String] { model.flatOptions.map(\.title) }

  func testANormalWorkspaceListsNoPrivatePagesOrWorkspaces() {
    let model = makeModel()
    XCTAssertFalse(model.snapshot.tabs.contains { $0.isPrivate })
    XCTAssertTrue(model.snapshot.recentlyClosedTabs.isEmpty)
    XCTAssertFalse(model.snapshot.workspaces.contains { $0.isPrivate })
    let shown = allTitles(model)
    for hidden in ["Secret clinic", "Secret bank", "Private"] { XCTAssertFalse(shown.contains(hidden), "\(hidden) in \(shown)") }
    XCTAssertTrue(shown.contains("The Verge"), "normal pages as before")
    model.searchText = "secret"
    XCTAssertFalse(model.flatOptions.contains { $0.title.hasPrefix("Secret") || $0.subtitle?.contains("Private") == true })
    model.searchText = "priv"
    XCTAssertFalse(model.flatOptions.contains { $0.action == .workspace(secretWorkspace.id) })
  }

  func testAPrivateWorkspaceStillListsEverything() {
    context.currentWorkspaceID = secretWorkspace.id
    let model = makeModel()
    XCTAssertTrue(model.snapshot.tabs.contains { $0.id == secretTab.id })
    XCTAssertTrue(model.snapshot.recentlyClosedTabs.contains { $0.id == closedSecret.id })
    XCTAssertTrue(model.isPrivate)
  }

  func testAClosedPrivatePageReopensOnlyInAPrivateWorkspace() {
    // From a normal workspace it isn't offered at all.
    let normalModel = makeModel()
    normalModel.perform(LazySearchOption(id: "x", action: .tab(id: closedSecret.id, pendingDeletion: true), title: "Secret bank", icon: .symbol("globe")))
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab(https://bank.example") })

    // From another private workspace: in the one it was closed from, while it's open.
    let other = WorkspaceSummary(title: "Private 2", icon: "✋", isPrivate: true, tabCount: 0)
    context.workspaces.append(other)
    context.currentWorkspaceID = other.id
    makeModel().perform(LazySearchOption(id: "x", action: .tab(id: closedSecret.id, pendingDeletion: true), title: "Secret bank", icon: .symbol("globe")))
    XCTAssertEqual(context.tabs.last?.url?.host(), "bank.example")
    XCTAssertEqual(context.tabs.last?.workspaceID, secretWorkspace.id)

    // That workspace gone: in the current (private) one.
    context.workspaces.removeAll { $0.id == secretWorkspace.id }
    makeModel().perform(LazySearchOption(id: "x", action: .tab(id: closedSecret.id, pendingDeletion: true), title: "Secret bank", icon: .symbol("globe")))
    XCTAssertEqual(context.tabs.last?.workspaceID, other.id)
  }

  func testEditingAPrivatePagesURLSendsNothingOut() async throws {
    // ⌘L in a mini-window on a private page while the main window shows a normal workspace.
    context.activeExtensions = [ExtensionSummary(id: "ext", name: "Bookface", omniboxKeyword: "bf")]
    let client = FakeSuggestionsClient()
    let model = makeModel(LazySearchRequest(text: "https://clinic.example/", modifiers: .here, isPrivate: true), suggestions: client)
    model.suggestionsDebounce = 0
    XCTAssertTrue(model.isPrivate)
    model.searchText = "clinic opening hours"
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(client.queries, [], "no remote suggestions")
    XCTAssertFalse(model.flatOptions.contains { $0.subtitle == "– on Bookface" }, "no extension omnibox")
    model.searchText = "bf "
    XCTAssertNil(model.omniboxExtension)
    model.searchText = "clinic.com"
    let goTo = try XCTUnwrap(model.flatOptions.first { if case .goTo = $0.action { return true } else { return false } })
    XCTAssertEqual(goTo.icon, .symbol("globe"), "the typed site isn't sent to Google's favicon service")
  }

  func testEditTabURLMarksAPrivatePagesRequest() {
    env.editTabURL(secretTab.id)
    guard case .lazySearch(let request)? = env.modals.modal else { return XCTFail("no Lazy Search") }
    XCTAssertTrue(request.isPrivate)
  }
}

private final class FakeSuggestionsClient: SearchSuggestionsFetching, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []
  var queries: [String] { lock.withLock { recorded } }
  func suggestions(for query: String) async throws -> [String] {
    lock.withLock { recorded.append(query) }
    return ["\(query) suggestion"]
  }
}
