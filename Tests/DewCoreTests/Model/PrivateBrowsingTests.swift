import AppKit
import GRDB
import XCTest
@testable import DewCore

/// Nothing in a private workspace is tracked, history and Lazy Search's suggestions included. Private
/// (incognito) workspaces are never synced or offered outside private workspaces, and their pages don't cross into normal
/// ones. They are kept on this Mac with only what reopens their pages.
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
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("private-"))!),
                             effects: RecordingEffects())
  }

  private func ids(_ sql: String, in db: AppDatabase) throws -> [String] {
    try db.writer.read { try String.fetchAll($0, sql: sql) }
  }

  // MARK: Session store (kept, with only what reopens them)

  private func row(_ column: String, of tab: BrowserTab, in db: AppDatabase) throws -> DatabaseValue {
    try db.writer.read { try DatabaseValue.fetchOne($0, sql: "SELECT \(column) FROM tab WHERE id = ?", arguments: [tab.id.uuidString]) } ?? .null
  }

  func testIncognitoWorkspacesAreKeptWithOnlyWhatReopensTheirPages() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let other = Fixture.workspace("Work", in: library)
    incognito.icon = "🦦"
    incognito.closesWhenEmpty = true
    incognito.showBadge = true
    let first = Fixture.tab("https://secret.example/a", title: "Secret A", in: incognito)
    let child = Fixture.tab("https://secret.example/b", title: "Secret B", in: incognito, parent: first)
    let side = Fixture.tab("https://secret.example/side", title: "Side", in: incognito)
    side.displayInSideView = true
    for tab in [first, child, side] {
      tab.faviconURL = URL(string: "https://secret.example/favicon.ico")
      tab.lastAccessed = Date()
      tab.pinned = true
      tab.pinnedURL = tab.url
    }
    child.overriddenTitle = "Named"
    incognito.primaryTab = child
    library.changeLog.touch(incognito)
    for tab in [first, child, side] { library.changeLog.touch(tab) }
    await store.waitForWrites()

    // On disk: the address, title and place of each page; nothing else.
    XCTAssertEqual(try row("url", of: child, in: db), "https://secret.example/b".databaseValue)
    XCTAssertEqual(try row("title", of: child, in: db), "Secret B".databaseValue)
    XCTAssertEqual(try row("overriddenTitle", of: child, in: db), "Named".databaseValue)
    XCTAssertEqual(try row("parentId", of: child, in: db), first.id.uuidString.databaseValue)
    for column in ["faviconURL", "pinnedURL", "lastAccessed", "dewAgentReport"] {
      XCTAssertEqual(try row(column, of: child, in: db), .null, column)
    }
    XCTAssertEqual(try row("pinned", of: child, in: db), false.databaseValue)
    XCTAssertEqual(try row("createdAt", of: child, in: db), SessionStore.undated.databaseValue, "no times")
    let incognitoID = incognito.id.uuidString
    let badge = try await db.writer.read { try Bool.fetchOne($0, sql: "SELECT showBadge FROM workspace WHERE id = ?", arguments: [incognitoID]) }
    XCTAssertEqual(badge, false)

    // Back in place after a relaunch, still incognito, with its pages.
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.map(\.id), [normal.id, incognito.id, other.id], "in the same place in the rail")
    let ws = try XCTUnwrap(restored.workspace(withID: incognito.id))
    XCTAssertTrue(ws.isPrivate && ws.closesWhenEmpty)
    XCTAssertEqual(ws.title, "Private")
    XCTAssertEqual(ws.icon, "🦦")
    XCTAssertEqual(ws.tabs.map(\.id), [first.id, child.id, side.id])
    XCTAssertEqual(ws.tabs.map(\.url?.absoluteString), ["https://secret.example/a", "https://secret.example/b", "https://secret.example/side"])
    XCTAssertEqual(ws.tabs[1].parent?.id, first.id)
    XCTAssertEqual(ws.tabs[1].userFacingTitle, "Named")
    XCTAssertTrue(ws.tabs[2].displayInSideView)
    XCTAssertEqual(ws.primaryTab?.id, child.id)
    XCTAssertTrue(ws.tabs.allSatisfy { $0.isPrivatePage && !$0.pinned && $0.faviconURL == nil && $0.lastAccessed == nil })
  }

  func testTurningPrivateKeepsTheRowsWithOnlyWhatReopensThemAndTurningNormalSavesAllAgain() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let page = Fixture.tab("https://page.example", in: normal)
    page.faviconURL = URL(string: "https://page.example/icon.png")
    library.changeLog.touch(page)
    await store.waitForWrites()
    XCTAssertEqual(try row("faviconURL", of: page, in: db), "https://page.example/icon.png".databaseValue)

    actions.editWorkspace(normal, isPrivate: true)
    page.title = "Typed while private"
    await store.waitForWrites()
    XCTAssertEqual(try ids("SELECT id FROM tab", in: db), [page.id.uuidString], "kept")
    XCTAssertEqual(try row("faviconURL", of: page, in: db), .null, "only what reopens it")
    XCTAssertEqual(try row("title", of: page, in: db), "Typed while private".databaseValue)

    actions.editWorkspace(normal, isPrivate: false)
    await store.waitForWrites()
    XCTAssertEqual(try row("faviconURL", of: page, in: db), "https://page.example/icon.png".databaseValue, "a normal workspace again")
  }

  func testARenamedIncognitoWorkspaceStaysIncognitoAndIsKept() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let ws = actions.createPrivateWorkspace()
    Fixture.tab("https://secret.example", in: ws)
    actions.editWorkspace(ws, title: "Renamed", icon: "🐙")   // user edit: it stops closing when emptied
    XCTAssertTrue(ws.isPrivate)
    XCTAssertFalse(ws.closesWhenEmpty)
    store.flushSynchronously()
    let restored = try XCTUnwrap(try SessionStore.loadLibrary(from: db).workspace(withID: ws.id))
    XCTAssertTrue(restored.isPrivate)
    XCTAssertEqual(restored.title, "Renamed")
    XCTAssertEqual(restored.icon, "🐙")
  }

  func testTheAppReopensInTheIncognitoWorkspaceItWasIn() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    Fixture.tab("https://secret.example", in: incognito)
    library.currentWorkspace = incognito
    store.flushSynchronously()
    XCTAssertEqual(store.readAppState(AppStateKey.currentWorkspaceId), incognito.id.uuidString)
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).currentWorkspace?.id, incognito.id)
  }

  func testOldPrivateWorkspacesFoundAtLaunchAreKept() throws {
    // From SigmaOS, or made with the Incognito switch before 2026-10-12 (when they were discarded at launch).
    let db = try AppDatabase.inMemory()
    let secret = UUID(), home = UUID(), secretTab = UUID(), homeTab = UUID()
    try db.writer.write { db in
      for (id, title, isPrivate, sortKey) in [(home, "Home", false, 0.0), (secret, "Private", true, 1.0)] {
        try WorkspaceRecord(id: id.uuidString, sortKey: sortKey, title: title, icon: nil, iconURL: nil, isPrivate: isPrivate,
                            autoClosing: false, archivedAt: nil, showBadge: false, primaryTabId: nil, secondaryTabId: nil,
                            createdAt: Date()).insert(db)
      }
      for (id, workspace, url) in [(homeTab, home, "https://home.example"), (secretTab, secret, "https://secret.example")] {
        try TabRecord(id: id.uuidString, workspaceId: workspace.uuidString, sortKey: 0, parentId: nil, url: url, title: nil,
                      overriddenTitle: nil, faviconURL: nil, displayInSideView: false, pinned: false, pinnedURL: nil,
                      collapseChildren: false, lastAccessed: nil, createdAt: Date(),
                      dewAgentReport: nil).insert(db)
      }
      try AppStateRecord(key: AppStateKey.currentWorkspaceId, value: secret.uuidString).upsert(db)
    }
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.map(\.id), [home, secret])
    XCTAssertEqual(restored.workspace(withID: secret)?.isPrivate, true)
    XCTAssertEqual(restored.workspace(withID: secret)?.tabs.map(\.url?.absoluteString), ["https://secret.example"])
    XCTAssertEqual(restored.currentWorkspace?.id, secret)
    XCTAssertEqual(Set(try ids("SELECT id FROM workspace", in: db)), [home.uuidString, secret.uuidString], "loading writes nothing")
  }

  func testARestoredIncognitoWorkspaceStaysPrivateEverywhere() async throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    Fixture.tab("https://page.example", in: normal)
    let secret = Fixture.tab("https://secret.example/", in: incognito)
    library.changeLog.touch(incognito)
    library.changeLog.touch(secret)
    await store.waitForWrites()

    let restored = try SessionStore.loadLibrary(from: db)
    let page = try XCTUnwrap(restored.tab(withID: secret.id))
    XCTAssertTrue(page.isPrivatePage)
    // Not synced, not movable into a normal workspace.
    let records = LiveSyncRecords.all(LiveSyncSources(library: restored))
    XCTAssertFalse(records.values.contains { $0["url"]?.string == "https://secret.example/" })
    XCTAssertNil(records[LiveRecordKey(LiveSyncRecords.workspace, incognito.id.uuidString)])
    let restoredActions = BrowserActions(library: restored, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("private-"))!),
                                         effects: RecordingEffects())
    XCTAssertFalse(restoredActions.canMove(page, to: try XCTUnwrap(restored.workspace(withID: normal.id))))

    // Its page loads off the record and adds no history.
    let historyDB = try AppDatabase.inMemory()
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: restored, actions: restoredActions,
                             preferences: restoredActions.preferences, history: HistoryStore(database: historyDB))
    let browser = try XCTUnwrap(runtime.ensureBrowser(for: page))
    XCTAssertEqual(browser.profile, .incognito(id: page.id.uuidString))
    XCTAssertTrue(runtime.isPrivate(page))
    try await Task.sleep(for: .milliseconds(100))
    let count = try await HistoryStore(database: historyDB).itemCount()
    XCTAssertEqual(count, 0)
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

  // MARK: Undo across the boundary

  func testUndoNeverTakesAPageAcrossThePrivateBoundary() {
    let fx = RecordingEffects()
    actions.effects = fx

    // Moved between two incognito workspaces, then the one it came from turned normal: it stays incognito.
    let other = actions.createPrivateWorkspace(goTo: false)
    let secret = Fixture.tab("https://secret.example", in: incognito)
    Fixture.tab("https://keep.example", in: incognito)
    actions.moveTab(secret, to: other)
    XCTAssertTrue(secret.workspace === other)
    actions.editWorkspace(incognito, isPrivate: false)
    fx.performUndo()
    XCTAssertTrue(secret.workspace === other, "a private page never goes back into a now-normal workspace")
    XCTAssertEqual(fx.toasts.last?.title, "Can't undo")
    XCTAssertEqual(fx.toasts.last?.subtitle, "Incognito pages stay out of \(incognito.titleWithIcon())")

    // And the reverse: a normal page doesn't go back into a workspace that turned incognito.
    let work = Fixture.workspace("Work", in: library)
    let page = Fixture.tab("https://page.example", in: normal)
    Fixture.tab("https://stay.example", in: normal)
    actions.moveTab(page, to: work)
    actions.editWorkspace(normal, isPrivate: true)
    fx.performUndo()
    XCTAssertTrue(page.workspace === work)
    XCTAssertEqual(fx.toasts.last?.subtitle, "\(normal.titleWithIcon()) is incognito")

    // Closed pages: not reopened across it either; they stay closed (and private ones private).
    let closedSecret = Fixture.tab("https://closed-secret.example", in: other)
    Fixture.tab("https://other.example", in: other)
    actions.removeTab(closedSecret)
    actions.editWorkspace(other, isPrivate: false)
    fx.performUndo()
    XCTAssertNil(closedSecret.workspace)
    XCTAssertFalse(other.tabs.contains(closedSecret))
    XCTAssertTrue(closedSecret.isPrivatePage)
    XCTAssertTrue(actions.recentlyClosed.contains(closedSecret))

    let closed = Fixture.tab("https://closed.example", in: work)
    Fixture.tab("https://work.example", in: work)
    actions.removeTab(closed)
    actions.editWorkspace(work, isPrivate: true)
    fx.performUndo()
    XCTAssertNil(closed.workspace)
    XCTAssertFalse(work.tabs.contains(closed))

    // Within one kind, undo as before.
    let back = Fixture.tab("https://back.example", in: work)
    Fixture.tab("https://more.example", in: work)
    actions.removeTab(back)
    fx.performUndo()
    XCTAssertTrue(back.workspace === work)

    // A closed page picked from Recent Pages doesn't come back across it either, and nothing says so (Lazy Search
    // opens its address instead).
    let desk = Fixture.workspace("Desk", in: library)
    let onceNormal = Fixture.tab("https://once-normal.example", in: desk)
    Fixture.tab("https://kept.example", in: desk)
    actions.removeTab(onceNormal)
    actions.editWorkspace(desk, isPrivate: true)
    let said = fx.toasts.count
    XCTAssertFalse(actions.restoreClosedPage(onceNormal))
    XCTAssertTrue(onceNormal.liveState.pendingDeletion)
    XCTAssertEqual(fx.toasts.count, said, "no \"Can't undo\": nothing was undone by the person")
  }

  func testUndoRefusesAWholeSubtreeIfOnePageWouldCrossTheBoundary() {
    let fx = RecordingEffects()
    actions.effects = fx
    let b = Fixture.workspace("B", in: library), c = Fixture.workspace("C", in: library)

    // A page and its subpage moved from Home to B, the subpage then on to C, which turns incognito.
    let parent = Fixture.tab("https://parent.example", in: normal)
    let child = Fixture.tab("https://child.example", in: normal, parent: parent)
    Fixture.tab("https://stay.example", in: normal)
    actions.moveTab(parent, to: b)
    XCTAssertTrue(child.workspace === b, "the subpage went along")
    actions.moveTab(child, to: c)
    actions.editWorkspace(c, isPrivate: true)
    fx.performUndo()
    XCTAssertTrue(child.workspace === c, "the subpage's own move: refused")
    let toasts = fx.toasts.count
    fx.performUndo()
    XCTAssertTrue(parent.workspace === b, "the page's move would take its now-private subpage back to Home: refused whole")
    XCTAssertTrue(child.workspace === c)
    XCTAssertFalse(normal.tabs.contains(parent) || normal.tabs.contains(child))
    XCTAssertEqual(fx.toasts.count, toasts + 1, "one toast")
    XCTAssertEqual(fx.toasts.last?.subtitle, "Incognito pages stay out of \(normal.titleWithIcon())")

    // Closing a page whose pinned subpage stays, then moved to a workspace that turns incognito: no reopening either.
    let d = Fixture.workspace("D", in: library), e = Fixture.workspace("E", in: library)
    let closing = Fixture.tab("https://closing.example", in: d)
    let pinned = Fixture.tab("https://locked.example", in: d, parent: closing)
    pinned.pinned = true
    Fixture.tab("https://other.example", in: d)
    actions.removeTab(closing)
    XCTAssertTrue(pinned.workspace === d, "a locked subpage stays open")
    actions.moveTab(pinned, to: e)
    actions.editWorkspace(e, isPrivate: true)
    fx.performUndo()   // the subpage's move: refused
    fx.performUndo()   // reopening the page would bring its subpage back into D
    XCTAssertNil(closing.workspace, "it stays closed")
    XCTAssertTrue(pinned.workspace === e)
    XCTAssertTrue(actions.recentlyClosed.contains(closing))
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

  /// Whichever way an incognito workspace goes, no Undo or Reopen closed page brings it or a page of it back, in any
  /// order, and nothing offers to. A page closed in a normal workspace meanwhile still comes back.
  func testNothingOfAnIncognitoWorkspaceThatIsGoneComesBack() async throws {
    let ways: [(name: String, go: (Workspace, [BrowserTab]) -> Void)] = [
      ("its last page closed", { _, pages in pages.forEach { self.actions.removeTab($0) } }),
      ("cleaned up", { ws, _ in ws.primaryTab = nil; self.actions.clearWorkspace(ws) }),
      ("its folder marked as done", { _, pages in
        guard case .folder(let folder)? = self.actions.group(pages) else { return XCTFail("no folder") }
        self.actions.markFolderAsDone(folder)
      }),
      ("deleted", { ws, _ in self.actions.deleteWorkspace(ws) }),
      ("archived, then deleted", { ws, _ in self.actions.archiveWorkspace(ws); self.actions.deleteWorkspace(ws, undoable: false) }),
      ("its window closed, only a New Page left", { ws, pages in
        XCTAssertNotNil(self.actions.newPage(openCommandBar: false))
        pages.forEach { self.actions.removeTab($0) }
        self.actions.registerWindowClosed(on: ws, frame: nil)
        self.library.currentWorkspace = self.normal
        self.actions.windowDidLeave(ws)
      }),
    ]
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    for way in ways {
      let fx = UndoStackEffects()
      actions.effects = fx
      library.currentWorkspace = normal
      let page = Fixture.tab("https://page.example", in: normal), other = Fixture.tab("https://other.example", in: normal)
      let ws = actions.createPrivateWorkspace()
      let early = Fixture.tab("https://early.example", in: ws)
      let secrets = ["one", "two"].map { Fixture.tab("https://\($0).example", in: ws) }
      actions.removeTab(early)
      XCTAssertEqual(fx.stack.undoLast { BrowserActions.closedPageTitles.contains($0.title) }, BrowserActions.markedAsDoneTitle)
      XCTAssertTrue(early.workspace === ws, "\(way.name): while the workspace is open, its page comes back")
      actions.removeTab(early)
      actions.removeTab(page)
      store.flushSynchronously()

      XCTAssertTrue(try ids("SELECT id FROM workspace", in: db).contains(ws.id.uuidString), "\(way.name): kept while it's open")

      way.go(ws, secrets)
      XCTAssertFalse(library.contains(ws), way.name)
      // (The app takes the toasts of steps that went off the screen: `ui` "undo: a closed incognito workspace…".)
      if ["its last page closed", "cleaned up", "its folder marked as done", "deleted"].contains(way.name) {
        XCTAssertEqual(fx.toasts.last?.showsUndo, false, "\(way.name): its toast offers no Undo")
      }
      XCTAssertFalse(actions.recentlyClosed.contains { $0.privateWorkspaceID == ws.id }, way.name)
      for secret in secrets + [early] { XCTAssertFalse(actions.restoreClosedPage(secret.id), way.name) }
      store.flushSynchronously()
      XCTAssertFalse(try ids("SELECT id FROM workspace", in: db).contains(ws.id.uuidString), "\(way.name): nor on disk")
      let rows = try ids("SELECT id FROM tab", in: db)
      XCTAssertFalse((secrets + [early]).contains { rows.contains($0.id.uuidString) }, "\(way.name): nor its pages")

      actions.removeTab(other)
      while fx.stack.undoLast(where: { BrowserActions.closedPageTitles.contains($0.title) }) != nil {}
      XCTAssertTrue(page.workspace === normal && other.workspace === normal, "\(way.name): normal pages are reopened as before")
      while fx.stack.undo() != nil {}
      XCTAssertFalse(library.contains(ws), "\(way.name): it stays gone")
      XCTAssertFalse(library.allTabs.contains { tab in (secrets + [early]).contains { $0 === tab } }, "\(way.name): its pages too")
      for tab in [page, other] { actions.removeTab(tab, canUndo: false) }
    }
  }

  /// Pages closed together, some in an incognito workspace that goes: the others come back with one Undo, and nothing done
  /// before it does.
  func testABatchThatEmptiesAnIncognitoWorkspaceStillUndoesTheOtherPagesAsOne() {
    let fx = UndoStackEffects()
    actions.effects = fx
    let earlier = Fixture.tab("https://earlier.example", in: normal)
    let a = Fixture.tab("https://a.example", in: normal), b = Fixture.tab("https://b.example", in: normal)
    Fixture.tab("https://stay.example", in: normal)
    for secretsFirst in [true, false] {
      let ws = actions.createPrivateWorkspace(goTo: false)
      let secrets = ["one", "two"].map { Fixture.tab("https://\($0).example", in: ws) }
      actions.removeTab(earlier)
      let before = fx.stack.changeCount
      for tab in secretsFirst ? secrets + [a, b] : [a] + secrets + [b] {
        actions.removeTab(tab, stackUndo: fx.stack.changeCount > before)
      }
      XCTAssertFalse(library.contains(ws))
      fx.stack.undo()
      XCTAssertTrue(a.workspace === normal && b.workspace === normal, "both back with one Undo (secrets first: \(secretsFirst))")
      XCTAssertNil(earlier.workspace, "and not the page closed before them (secrets first: \(secretsFirst))")
      fx.stack.undo()
      XCTAssertTrue(earlier.workspace === normal)
      XCTAssertFalse(library.contains(ws))
    }
  }

  /// Moving an incognito workspace's last pages to another closes it for good: the move has no Undo and its toast offers
  /// none, and nothing done in it before does. What was done elsewhere before is the next Undo, alone.
  func testAMoveThatEmptiesAnIncognitoWorkspaceHasNoUndo() {
    let ways: [(name: String, go: ([BrowserTab], Workspace) -> Void)] = [
      ("pages", { pages, target in for (i, tab) in pages.enumerated() { self.actions.moveTab(tab, to: target, stackUndo: i > 0) } }),
      ("its folder", { pages, target in
        guard case .folder(let folder)? = self.actions.group(pages) else { return XCTFail("no folder") }
        XCTAssertTrue(self.actions.moveFolder(folder, to: target))
      }),
      ("into a folder of the other one", { pages, target in
        let folder = PageFolder(name: "Trip")
        target.insertFolder(folder)
        self.actions.move(pages, into: folder)
      }),
    ]
    Fixture.tab("https://stay.example", in: normal)
    for way in ways {
      for count in [1, 2] {
        let name = "\(way.name), \(count)"
        let fx = UndoStackEffects()
        actions.effects = fx
        let elsewhere = Fixture.tab("https://elsewhere.example", in: normal)
        actions.removeTab(elsewhere)
        let source = actions.createPrivateWorkspace(goTo: false), target = actions.createPrivateWorkspace(goTo: false)
        let closed = Fixture.tab("https://closed.example", in: source)
        let moved = (0..<count).map { Fixture.tab("https://moved\($0).example", in: source) }
        actions.removeTab(closed)
        way.go(moved, target)
        XCTAssertFalse(library.contains(source), name)
        XCTAssertEqual(fx.toasts.last?.showsUndo, false, "\(name): \(fx.toasts.last?.title ?? "no toast")")
        XCTAssertEqual(fx.stack.actions.map(\.title), [BrowserActions.markedAsDoneTitle], "\(name): only the page closed elsewhere")
        fx.stack.undo()
        XCTAssertTrue(elsewhere.workspace === normal, name)
        XCTAssertTrue(moved.allSatisfy { $0.workspace === target }, "\(name): the pages stay where they were put")
        XCTAssertFalse(library.contains(source), name)
        XCTAssertNil(closed.workspace, name)
      }
    }
  }

  /// A move that leaves a page in the incognito workspace is undone as any is: its pages and its folder go back.
  func testAMoveThatLeavesAnIncognitoWorkspaceOpenIsUndone() {
    let fx = UndoStackEffects()
    actions.effects = fx
    let source = actions.createPrivateWorkspace(goTo: false), target = actions.createPrivateWorkspace(goTo: false)
    Fixture.tab("https://stay.example", in: source)
    let moved = ["one", "two"].map { Fixture.tab("https://\($0).example", in: source) }
    for (i, tab) in moved.enumerated() { actions.moveTab(tab, to: target, stackUndo: i > 0) }
    XCTAssertEqual(fx.toasts.last?.showsUndo, true)
    fx.stack.undo()
    XCTAssertTrue(moved.allSatisfy { $0.workspace === source })
    guard case .folder(let folder)? = actions.group(moved) else { return XCTFail("no folder") }
    XCTAssertTrue(actions.moveFolder(folder, to: target))
    XCTAssertEqual(fx.toasts.last?.showsUndo, true)
    fx.stack.undo()
    XCTAssertTrue(moved.allSatisfy { $0.workspace === source } && folder.workspace === source)
  }

  /// The incognito workspace a page left closes while that move's Undo asks about unsaved changes: Leave doesn't bring it back.
  func testAMovesUndoThatWaitsOnItsQuestionDoesNotBringAGoneIncognitoWorkspaceBack() {
    let fx = UndoStackEffects()
    actions.effects = fx
    let source = actions.createPrivateWorkspace(goTo: false), target = actions.createPrivateWorkspace(goTo: false)
    let last = Fixture.tab("https://last.example", in: source), moved = Fixture.tab("https://moved.example", in: source)
    actions.moveTab(moved, to: target)
    fx.heldLeaves = []
    fx.stack.undo()
    XCTAssertEqual(fx.heldLeaves?.count, 1)
    actions.removeTab(last)
    XCTAssertFalse(library.contains(source))
    fx.heldLeaves?.forEach { $0() }
    XCTAssertFalse(library.contains(source))
    XCTAssertTrue(moved.workspace === target)
  }

  /// A page moved from one incognito workspace to another and on to a third, which is then deleted with it: undoing the
  /// first move doesn't put it back.
  func testUndoOfAnEarlierMoveDoesNotBringBackAPageOfADeletedIncognitoWorkspace() {
    let fx = UndoStackEffects()
    actions.effects = fx
    let spaces = (0..<3).map { _ in actions.createPrivateWorkspace(goTo: false) }
    for ws in spaces { Fixture.tab("https://stay.example", in: ws) }
    let page = Fixture.tab("https://moved.example", in: spaces[0])
    actions.moveTab(page, to: spaces[1])
    actions.moveTab(page, to: spaces[2])
    actions.deleteWorkspace(spaces[2])
    while fx.stack.undo() != nil {}
    XCTAssertFalse(library.allTabs.contains { $0 === page })
    XCTAssertEqual(spaces.map(library.contains), [true, true, false])
  }

  /// Every page of an incognito workspace opened in a new window: one Undo takes them back while it's still shown. Once its
  /// window shows another it's gone, and so is that Undo, the window's steps too; the new workspace closes with its last page.
  func testOpenInNewWindowFromAnIncognitoWorkspaceIsUndoneOnlyWhileItIsThere() throws {
    for leaves in [false, true] {
      let fx = UndoStackEffects()
      actions.effects = fx
      let source = actions.createPrivateWorkspace()
      let pages = ["one", "two"].map { Fixture.tab("https://\($0).example", in: source) }
      let made = try XCTUnwrap(actions.openInNewWindow(pages))
      XCTAssertTrue(library.contains(source) && pages.allSatisfy { $0.workspace === made })
      if leaves {
        library.currentWorkspace = normal
        actions.windowDidLeave(source)
        XCTAssertFalse(library.contains(source))
        XCTAssertTrue(fx.stack.actions.isEmpty, "\(fx.stack.actions.compactMap(\.menuName))")
        for page in pages { actions.removeTab(page) }
      } else {
        fx.stack.undo()
        XCTAssertTrue(pages.allSatisfy { $0.workspace === source })
        XCTAssertTrue(fx.stack.actions.isEmpty)
        actions.deleteWorkspace(source)
      }
      XCTAssertFalse(library.contains(made), "leaves \(leaves)")
    }
  }

  /// A closed Peek's step names only the page it was over: it goes with the incognito workspace that page moved out of.
  func testAPeekClosedInAnIncognitoWorkspaceGoesWithIt() {
    let fx = UndoStackEffects()
    actions.effects = fx
    let source = actions.createPrivateWorkspace(goTo: false), target = actions.createPrivateWorkspace(goTo: false)
    let page = Fixture.tab("https://page.example", in: source)
    fx.registerUndo(title: BrowserActions.peekClosedTitle, menuName: nil, stack: false, scope: .pages([page]), undo: {}, cleanup: nil)
    actions.moveTab(page, to: target)
    XCTAssertFalse(library.contains(source))
    XCTAssertFalse(fx.stack.actions.contains { $0.title == BrowserActions.peekClosedTitle })
  }

  /// A list of closed pages kept over other work doesn't bring back those of an incognito workspace that went meanwhile.
  func testAKeptListOfClosedPagesLeavesOutAnIncognitoWorkspaceThatWent() {
    let ws = actions.createPrivateWorkspace(goTo: false)
    let secret = Fixture.tab("https://secret.example", in: ws), last = Fixture.tab("https://last.example", in: ws)
    let page = Fixture.tab("https://page.example", in: normal)
    Fixture.tab("https://stay.example", in: normal)
    actions.removeTab(secret)
    actions.removeTab(page)
    actions.keepingRecentlyClosed { actions.removeTab(last) }
    XCTAssertFalse(library.contains(ws))
    XCTAssertEqual(actions.recentlyClosed.map(\.id), [page.id])
  }

  // MARK: Incognito workspaces (⇧W)

  func testANewIncognitoWorkspaceGetsARandomNameAndEmojiNoWorkspaceHas() {
    let names = Dictionary(RandomWorkspaceNames.all.map { ($0.title, $0.icon) }, uniquingKeysWith: { first, _ in first })
    // Every pair but one taken: that one is picked, whatever the dice say.
    let free = RandomWorkspaceNames.all.first { pair in RandomWorkspaceNames.all.filter { $0.icon == pair.icon }.count == 1 }!
    for (title, icon) in RandomWorkspaceNames.all where title != free.title { library.addToWorkspaces(Workspace(title: title, icon: icon)) }
    for _ in 0..<5 {
      let ws = actions.createPrivateWorkspace(goTo: false)
      XCTAssertEqual(ws.title, free.title)
      XCTAssertEqual(ws.icon, free.icon)
      actions.deleteWorkspace(ws, undoable: false)
    }
    let ws = actions.createPrivateWorkspace()
    XCTAssertTrue(ws.isPrivate && ws.closesWhenEmpty)
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertEqual(names[ws.title ?? ""], ws.icon, "a pair of the list")
    XCTAssertNotEqual(ws.icon, Workspace.incognitoIcon)
    XCTAssertEqual(ws.titleWithIcon(), "\(free.icon) \(free.title)")
  }

  func testAnIncognitoWorkspaceNameFollowsTheLowercaseStyle() {
    for title in ["home", "work", "reading"] { library.addToWorkspaces(Workspace(title: title, icon: "🏠")) }
    let ws = actions.createPrivateWorkspace(goTo: false)
    XCTAssertEqual(ws.title, ws.title?.lowercased(), "most titles are lower-case (quick workspaces' rule)")
  }

  func testAnOldIncognitoWorkspaceWithTheHatAsIconDrawsTheSymbol() {
    // Made on 2026-10-12, before random names.
    let ws = actions.createWorkspace(title: "Incognito", icon: Workspace.incognitoIcon, isPrivate: true, closesWhenEmpty: true)
    XCTAssertEqual(SidebarGlyph.resolve(ws.icon ?? ""), .custom(.incognito), "tiles, headers and breadcrumbs draw the symbol")
    XCTAssertEqual(IconTextKind.classify(ws.icon ?? ""), .custom(.incognito))
    let summary = WorkspaceSummary(title: ws.displayTitle, icon: ws.icon ?? "", isPrivate: true)
    XCTAssertEqual(summary.iconSpec, .custom(DewSymbol.incognito.rawValue), "Lazy Search and the modals draw the symbol")
    XCTAssertEqual(IconText.titleWithIcon(summary), "Incognito", "the symbol's name is never shown as text")
    XCTAssertEqual(ws.titleWithIcon(), "Incognito")
  }

  func testClosingAnIncognitoWorkspacesLastPageRemovesIt() throws {
    // Only ever a New Page: an ordinary workspace stays, an incognito one goes.
    let plain = actions.createWorkspace(title: "Plain", icon: "📄")
    let plainPage = actions.newPage(openCommandBar: false)
    XCTAssertTrue(plainPage?.workspace === plain)
    plainPage.map { actions.removeTab($0, userInitiated: false) }
    XCTAssertTrue(library.workspaces.contains(plain))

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
    actions.removeTab(first)
    XCTAssertTrue(library.workspaces.contains(visited), "a page is left")
    actions.removeTab(second)
    XCTAssertFalse(library.workspaces.contains(visited), "its last page closed")
  }

  func testArchivingAnIncognitoWorkspaceKeepsItIncognito() async throws {
    // Renamed (so kept for good), then archived: in Archived Workspaces, still incognito, back after a relaunch.
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let secret = Fixture.tab("https://secret.example/", title: "Secret", in: incognito)
    actions.editWorkspace(incognito, title: "Renamed")
    actions.archiveWorkspace(incognito)
    XCTAssertFalse(library.workspaces.contains(incognito))
    XCTAssertTrue(library.archivedWorkspaces.contains(incognito), "under Archived Workspaces, not deleted")
    XCTAssertTrue(incognito.isPrivate)
    XCTAssertTrue(secret.isPrivatePage, "its pages stay out of normal workspaces' Lazy Search (`TabSummary.isPrivate`)")
    store.flushSynchronously()

    let restored = try SessionStore.loadLibrary(from: db)
    let archived = try XCTUnwrap(restored.archivedWorkspaces.first { $0.id == incognito.id })
    XCTAssertTrue(archived.isPrivate)
    XCTAssertEqual(archived.title, "Renamed")
    XCTAssertEqual(archived.tabs.map(\.url?.absoluteString), ["https://secret.example/"])
    XCTAssertEqual(try row("faviconURL", of: secret, in: db), .null, "only what reopens its pages")
    XCTAssertEqual(archived.archivedTimestamp, SessionStore.undated, "not when it was archived (no times kept)")

    // Never synced, archived or not.
    let records = LiveSyncRecords.all(LiveSyncSources(library: restored))
    XCTAssertNil(records[LiveRecordKey(LiveSyncRecords.workspace, incognito.id.uuidString)])
    XCTAssertFalse(records.values.contains { $0["url"]?.string == "https://secret.example/" })

    // Unarchived: incognito again.
    let restoredActions = BrowserActions(library: restored, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("private-"))!),
                                         effects: RecordingEffects())
    restoredActions.unarchiveWorkspace(archived)
    XCTAssertTrue(restored.workspaces.contains(archived))
    XCTAssertTrue(archived.isPrivate)
    XCTAssertTrue(archived.tabs.allSatisfy(\.isPrivatePage))
  }

  // MARK: Dew Agent in incognito

  func makeRuntime(loadDuration: Duration) -> (TabRuntime, MockBrowserEngine) {
    let engine = MockBrowserEngine(loadDuration: loadDuration)
    return (TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil), engine)
  }

  /// The workspace turns incognito: its pages' browsers move to off-the-record profiles (`AppEffects` does this in the
  /// app), and the page shows again in its new one.
  func turnPrivate(_ ws: Workspace, runtime: TabRuntime, showing page: BrowserTab) throws -> MockBrowserHandle {
    actions.editWorkspace(ws, isPrivate: true)
    _ = runtime.workspaceProfileDidChange(ws)
    let browser = try XCTUnwrap(runtime.ensureBrowser(for: page) as? MockBrowserHandle)
    XCTAssertTrue(browser.profile.isIncognito)
    return browser
  }

  /// A workspace turning incognito is said once, pages or none: its Dew Agent chat's run stops.
  func testTurningIncognitoSaysWhichWorkspace() {
    @MainActor final class Turned { var workspaces: [UUID] = [] }
    let turned = Turned()
    actions.onWorkspaceTurnedPrivate = { turned.workspaces.append($0.id) }
    actions.editWorkspace(normal, isPrivate: true)
    XCTAssertEqual(turned.workspaces, [normal.id])
    actions.editWorkspace(normal, isPrivate: true)
    actions.editWorkspace(normal, isPrivate: false)
    XCTAssertEqual(turned.workspaces, [normal.id], "only when it turns incognito")
  }

  // MARK: Sync

  func testSyncedRecordsLeavePrivateWorkspacesOut() {
    Fixture.tab("https://page.example", in: normal)
    Fixture.tab("https://secret.example", in: incognito)
    let records = LiveSyncRecords.all(LiveSyncSources(library: library))
    XCTAssertEqual(records.keys.filter { $0.collection == LiveSyncRecords.workspace }.map(\.id), [normal.id.uuidString])
    XCTAssertEqual(records.filter { $0.key.collection == LiveSyncRecords.page }.compactMap { $0.value["url"]?.string }, ["https://page.example"])
  }

  // MARK: Lazy Search's icons in private browsing

  func testOfflineIconLookupsNeverAskTheNetwork() async throws {
    let asked = URLLog()
    let cache = CommandImageCache { url in asked.append(url); return nil }
    cache.allowsNetwork = false
    let stored = NSImage(size: NSSize(width: 4, height: 4))
    cache.offlineLoader = { url in url.host() == "cached.example" ? stored : nil }
    let cached = URL(string: "https://cached.example/favicon.ico")!, missing = URL(string: "https://missing.example/favicon.ico")!
    XCTAssertNil(cache.image(for: cached, offline: true))
    XCTAssertNil(cache.image(for: missing, offline: true))
    // Once the lookups have answered (not after a fixed time: a loaded Mac runs them late).
    for _ in 0..<500 where cache.image(for: cached, offline: true) == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(cache.image(for: cached, offline: true) === stored, "an icon already on this Mac shows")
    XCTAssertNil(cache.image(for: missing, offline: true))
    XCTAssertNil(cache.accentColor(for: missing, offline: true))
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(asked.urls, [], "nothing asked of the loader that goes to the network")
    _ = cache.image(for: missing)
    for _ in 0..<500 where asked.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(asked.urls, [missing], "elsewhere it loads as before")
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

  func testPrivateSitePermissionsReachEveryPrivatePagesProfile() throws {
    // Each private page has an off-the-record profile of its own; the settings changed on one are every private page's.
    let (runtime, engine) = makeRuntime(loadDuration: .zero)
    let a = Fixture.tab("https://site.example/a", in: incognito)
    let b = Fixture.tab("https://other.example/", in: incognito)
    let page = Fixture.tab("https://site.example/", in: normal)
    let aProfile = try XCTUnwrap(runtime.ensureBrowser(for: a)).profile
    let bProfile = try XCTUnwrap(runtime.ensureBrowser(for: b)).profile
    XCTAssertNotEqual(aProfile, bProfile)
    _ = runtime.ensureBrowser(for: page)
    // As the app wires the private store (`AppDelegate`).
    let store = PrivateSitePreferenceStore(library: library) { runtime.sitePreferenceDidChange(host: $0?.host, privateContentSettings: $1) }
    let editor = SitePreferenceEditor(host: "site.example", store: store, engine: engine, profile: aProfile)
    editor.setPermission(.location, .deny)
    let location = "\(ContentSettingKind.geolocation.rawValue)|https://site.example"
    XCTAssertEqual(engine.profileContentSettings[aProfile]?[location], .block)
    XCTAssertEqual(engine.profileContentSettings[bProfile]?[location], .block, "an open private page on another site gets it too")
    XCTAssertNil(engine.profileContentSettings[.shared]?[location], "normal pages don't")

    // A private page opened afterwards has it before it loads.
    let c = Fixture.tab("https://site.example/c", in: incognito)
    let cProfile = try XCTUnwrap(runtime.ensureBrowser(for: c)).profile
    XCTAssertEqual(engine.profileContentSettings[cProfile]?[location], .block)

    // Back to the defaults: cleared from every one of them.
    editor.reset()
    for profile in [aProfile, bProfile, cProfile] { XCTAssertEqual(engine.profileContentSettings[profile]?[location], .default) }
    let d = Fixture.tab("https://site.example/d", in: incognito)
    let dProfile = try XCTUnwrap(runtime.ensureBrowser(for: d)).profile
    XCTAssertNil(engine.profileContentSettings[dProfile]?[location])
  }

  func testAPrivateSiteEditKeepsOtherPagesPromptAnswers() throws {
    // A camera allowed in a private page's prompt (engine only) survives another private page editing that site,
    // including a row copied from a saved one with an explicit "Ask me first" camera.
    let (runtime, engine) = makeRuntime(loadDuration: .zero)
    let saved = PagePreference(host: "meet.example")
    saved.camera = .ask
    saved.zoomFactor = 1.25
    library.addPagePreference(saved)
    let a = Fixture.tab("https://meet.example/a", in: incognito)
    let b = Fixture.tab("https://meet.example/b", in: incognito)
    let aProfile = try XCTUnwrap(runtime.ensureBrowser(for: a)).profile
    let bProfile = try XCTUnwrap(runtime.ensureBrowser(for: b)).profile
    engine.setContentSetting(.camera, origin: URL(string: "https://meet.example")!, value: .allow, profile: bProfile)
    let store = PrivateSitePreferenceStore(library: library) { runtime.sitePreferenceDidChange(host: $0?.host, privateContentSettings: $1) }
    let editor = SitePreferenceEditor(host: "meet.example", store: store, engine: engine, profile: aProfile)
    editor.setZoomPercent(150)
    editor.setPermission(.location, .deny)
    let camera = "\(ContentSettingKind.camera.rawValue)|https://meet.example"
    let location = "\(ContentSettingKind.geolocation.rawValue)|https://meet.example"
    XCTAssertEqual(engine.profileContentSettings[bProfile]?[camera], .allow)
    XCTAssertEqual(engine.profileContentSettings[bProfile]?[location], .block, "what the edit set reaches it")
    editor.setPermission(.location, .ask)
    editor.setZoomPercent(100)
    XCTAssertEqual(engine.profileContentSettings[bProfile]?[camera], .allow)
    XCTAssertEqual(engine.profileContentSettings[bProfile]?[location], .ask)
  }

  func testASitesRowAnswersCameraOnAnOriginNotSeenYet() throws {
    // Website settings: localhost Camera Never. A page on http://localhost:8443 (an origin the row was never written for)
    // asks: refused without a prompt, and the block is written for that origin. "Allow" likewise — also over the
    // default's Never (the engine hands its blocked requests over); no row, or an unknown site: not answered here.
    let (runtime, engine) = makeRuntime(loadDuration: .zero)
    let row = PagePreference(host: "localhost")
    row.camera = .deny
    library.addPagePreference(row)
    let page = Fixture.tab("http://localhost:8443/call", in: normal)
    let browser = try XCTUnwrap(runtime.ensureBrowser(for: page) as? MockBrowserHandle)
    let site = try XCTUnwrap(URL(string: "http://localhost:8443/"))
    func request(_ kinds: Set<MediaCaptureKind>, site: URL? = site) -> MockMediaCaptureRequest {
      MockMediaCaptureRequest(origin: site, kinds: kinds, site: site)
    }
    let refused = request([.camera, .microphone])
    XCTAssertTrue(runtime.answerFromSiteRow(refused, browser: browser))
    XCTAssertEqual(refused.allowed, [])
    XCTAssertEqual(engine.contentSettings["camera|http://localhost:8443/"], .block)
    XCTAssertNil(engine.contentSettings["microphone|http://localhost:8443/"], "only what the row says")

    row.camera = .always
    row.microphone = .always
    library.defaultPagePreference.camera = .deny
    let allowed = request([.camera, .microphone])
    XCTAssertTrue(runtime.answerFromSiteRow(allowed, browser: browser), "the site's Allow beats the default's Never")
    XCTAssertEqual(allowed.allowed, [.camera, .microphone])
    XCTAssertTrue(allowed.remembered, "kept, as the row says: not an Allow for this time only")
    XCTAssertEqual(engine.contentSettings["camera|http://localhost:8443/"], .allow)
    XCTAssertEqual(engine.contentSettings["microphone|http://localhost:8443/"], .allow)
    // macOS has the camera off for the app: the row is written, but the request is left to the engine, which asks in
    // the app's prompt (its macOS note; System Settings only after a click there).
    let turnedOff = request([.camera, .microphone])
    turnedOff.macOSTurnedOff = [.camera]
    XCTAssertFalse(runtime.answerFromSiteRow(turnedOff, browser: browser), "not answered while macOS keeps the camera")
    XCTAssertNil(turnedOff.allowed)
    XCTAssertEqual(engine.contentSettings["camera|http://localhost:8443/"], .allow)

    XCTAssertFalse(runtime.answerFromSiteRow(request([.camera], site: nil), browser: browser),
                   "an unknown site (about:blank: the asking frame may be another site's)")
    // Camera Always, microphone "Ask me first" (over the default's Never): each written, the microphone left to ask.
    row.microphone = .ask
    library.defaultPagePreference.microphone = .deny
    engine.setContentSetting(.camera, origin: site, value: .default, profile: browser.profile)
    XCTAssertFalse(runtime.answerFromSiteRow(request([.camera, .microphone]), browser: browser), "the microphone is the person's to answer")
    XCTAssertEqual(engine.contentSettings["camera|http://localhost:8443/"], .allow)
    XCTAssertEqual(engine.contentSettings["microphone|http://localhost:8443/"], .ask, "asks there, whatever the default")
    row.microphone = nil
    XCTAssertFalse(runtime.answerFromSiteRow(request([.camera, .microphone]), browser: browser))
    library.defaultPagePreference.camera = .always
    let other = try XCTUnwrap(URL(string: "https://other.example/"))
    XCTAssertFalse(runtime.answerFromSiteRow(request([.camera], site: other), browser: browser), "never the default row")
  }

  func testAPrivatePagesAskRowAsksOverAnInheritedBlock() throws {
    // A private page's "Ask me first" on an origin its profile hasn't had camera settings for: written as ask, so the
    // regular profile's block Chrome would give it doesn't win; the prompt then asks.
    let (runtime, engine) = makeRuntime(loadDuration: .zero)
    let page = Fixture.tab("http://localhost:9000/call", in: incognito)
    let browser = try XCTUnwrap(runtime.ensureBrowser(for: page) as? MockBrowserHandle)
    let row = PagePreference(host: "localhost")
    row.camera = .ask
    library.addPrivatePagePreference(row)
    let site = try XCTUnwrap(URL(string: "http://localhost:9000/"))
    XCTAssertFalse(runtime.answerFromSiteRow(MockMediaCaptureRequest(origin: site, kinds: [.camera], site: site), browser: browser))
    XCTAssertEqual(engine.profileContentSettings[browser.profile]?["camera|http://localhost:9000/"], .ask)
  }

  func testAPrivateEditReachesOtherPrivatePagesOwnOrigin() throws {
    // Two private pages on http://localhost:8443: B allowed the camera there; Never on A reaches B's origin, and a
    // private page opened afterwards gets it before it loads.
    let (runtime, engine) = makeRuntime(loadDuration: .zero)
    let a = Fixture.tab("http://localhost:8443/a", in: incognito)
    let b = Fixture.tab("http://localhost:8443/b", in: incognito)
    let aProfile = try XCTUnwrap(runtime.ensureBrowser(for: a)).profile
    let bProfile = try XCTUnwrap(runtime.ensureBrowser(for: b)).profile
    let origin = URL(string: "http://localhost:8443")!
    engine.setContentSetting(.camera, origin: origin, value: .allow, profile: bProfile)
    let store = PrivateSitePreferenceStore(library: library) { runtime.sitePreferenceDidChange(host: $0?.host, privateContentSettings: $1) }
    let editor = SitePreferenceEditor(host: "localhost", store: store, engine: engine, profile: aProfile, pageURL: a.url)
    editor.setPermission(.camera, .deny)
    let camera = "\(ContentSettingKind.camera.rawValue)|http://localhost:8443"
    XCTAssertEqual(engine.profileContentSettings[aProfile]?[camera], .block)
    XCTAssertEqual(engine.profileContentSettings[bProfile]?[camera], .block)
    let c = Fixture.tab("http://localhost:8443/c", in: incognito)
    let cProfile = try XCTUnwrap(runtime.ensureBrowser(for: c)).profile
    XCTAssertEqual(engine.profileContentSettings[cProfile]?[camera], .block)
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

  func testAClosedPrivatePageNeverOpensInANormalWorkspaceAndOpensHereInAnIncognitoOne() {
    // From a normal workspace it isn't offered at all.
    let normalModel = makeModel()
    normalModel.perform(LazySearchOption(id: "x", action: .tab(id: closedSecret.id, pendingDeletion: true), title: "Secret bank", icon: .symbol("globe")))
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab(https://bank.example") })

    // From another incognito workspace: here, even while the one it was closed from is open (nothing jumps out).
    let other = WorkspaceSummary(title: "Otter", icon: "🦦", isPrivate: true, tabCount: 0)
    context.workspaces.append(other)
    context.currentWorkspaceID = other.id
    makeModel().perform(LazySearchOption(id: "x", action: .tab(id: closedSecret.id, pendingDeletion: true), title: "Secret bank", icon: .symbol("globe")))
    XCTAssertEqual(context.tabs.last?.url?.host(), "bank.example")
    XCTAssertEqual(context.tabs.last?.workspaceID, other.id)
    XCTAssertEqual(context.currentWorkspaceID, other.id)
    XCTAssertFalse(context.log.contains { $0.hasPrefix("reopenClosedTab(") }, "not back where it was: that is another workspace")
  }

  /// In an incognito workspace only a page closed in that workspace comes back where it was: any other opens here.
  func testInAnIncognitoWorkspaceOnlyItsOwnClosedPageComesBackWhereItWas() {
    context.currentWorkspaceID = secretWorkspace.id
    let closedNormal = TabSummary(title: "Closed news", url: URL(string: "https://news.example"), isPendingDeletion: true, timeDeleted: Date())
    context.recentlyClosedTabs.append(closedNormal)
    makeModel().perform(LazySearchOption(id: "x", action: .tab(id: closedNormal.id, pendingDeletion: true), title: "Closed news", icon: .symbol("globe")))
    XCTAssertFalse(context.log.contains { $0.hasPrefix("reopenClosedTab(") }, "it would jump out, to the workspace it was closed in")
    XCTAssertEqual(context.tabs.last?.url?.host(), "news.example")
    XCTAssertEqual(context.tabs.last?.workspaceID, secretWorkspace.id)

    makeModel().perform(LazySearchOption(id: "y", action: .tab(id: closedSecret.id, pendingDeletion: true), title: "Secret bank", icon: .symbol("globe")))
    XCTAssertTrue(context.log.contains("reopenClosedTab(\(closedSecret.id))"), "closed in this workspace: it comes back")
  }

  // MARK: Lazy Search inside an incognito workspace (history, read only)

  func testInAnIncognitoWorkspaceHistoryAndOtherWorkspacesPagesAreListed() {
    context.currentWorkspaceID = secretWorkspace.id
    let model = makeModel()
    XCTAssertTrue(model.snapshot.tabs.contains { $0.title == "The Verge" }, "other workspaces' pages")
    XCTAssertTrue(model.snapshot.workspaces.contains { $0.title == "Work" })
    model.searchText = "hacker"
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Hacker News" }, "your history")
  }

  func testInAnIncognitoWorkspaceAChosenPageOpensHereAndWorkspacesStillSwitch() throws {
    context.currentWorkspaceID = secretWorkspace.id
    context.primaryTabID = secretTab.id
    // What the choice did (the log ends with the bar's dismissal).
    var did: String? { context.log.last { $0.hasPrefix("createTab(") || $0.hasPrefix("goToTab(") || $0.hasPrefix("navigate(") } }
    let verge = try XCTUnwrap(context.tabs.first { $0.title == "The Verge" })
    let labels = makeModel()
    XCTAssertEqual(labels.verb(for: LazySearchOption(id: "x", action: .tab(id: verge.id, pendingDeletion: false), title: "", icon: .symbol("globe"))),
                   "Open here", "the highlighted row says so")
    XCTAssertEqual(labels.verb(for: LazySearchOption(id: "x", action: .tab(id: secretTab.id, pendingDeletion: false), title: "", icon: .symbol("globe"))),
                   "Jump")
    makeModel().perform(LazySearchOption(id: "x", action: .tab(id: verge.id, pendingDeletion: false), title: verge.title, icon: .symbol("globe")))
    XCTAssertEqual(did, "createTab(https://theverge.com,side:false,last:false)", "a page of another workspace opens here")
    XCTAssertEqual(context.currentWorkspaceID, secretWorkspace.id, "nothing jumps out of incognito")
    XCTAssertEqual(context.tabs.last?.workspaceID, secretWorkspace.id)

    // ⌘⏎ Duplicate does the same (a normal page can't be copied into incognito, its address can).
    makeModel().perform(LazySearchOption(id: "x", action: .tab(id: verge.id, pendingDeletion: false), title: verge.title, icon: .symbol("globe")),
                        secondaryAction: .duplicate)
    XCTAssertEqual(context.log.filter { $0 == "createTab(https://theverge.com,side:false,last:false)" }.count, 2)
    XCTAssertFalse(context.log.contains { $0.hasPrefix("duplicateTabHere") })

    // From history: a page open in another workspace, and one that isn't open.
    let github = try XCTUnwrap(context.tabs.first { $0.title == "GitHub" })
    makeModel().perform(LazySearchOption(id: "x", action: .historyItem(url: URL(string: "https://github.com")!, openTabID: github.id, pendingDeletion: false),
                                         title: "GitHub", icon: .symbol("globe")))
    XCTAssertEqual(did, "createTab(https://github.com,side:false,last:false)")
    makeModel().perform(LazySearchOption(id: "x", action: .historyItem(url: URL(string: "https://news.ycombinator.com")!, openTabID: nil, pendingDeletion: false),
                                         title: "Hacker News", icon: .symbol("globe")))
    XCTAssertEqual(did, "createTab(https://news.ycombinator.com,side:false,last:false)")
    XCTAssertEqual(context.currentWorkspaceID, secretWorkspace.id)

    // Its own pages: as usual.
    makeModel().perform(LazySearchOption(id: "x", action: .tab(id: secretTab.id, pendingDeletion: false), title: secretTab.title, icon: .symbol("globe")))
    XCTAssertEqual(did, "goToTab(\(secretTab.id))")

    // A workspace row switches workspaces.
    let work = try XCTUnwrap(context.workspaces.first { $0.title == "Work" })
    makeModel().perform(LazySearchOption(id: "x", action: .workspace(work.id), title: "Work", icon: .symbol("globe")))
    XCTAssertEqual(context.currentWorkspaceID, work.id)
  }

  func testIncognitoLazySearchSaysSoAndSendsNothingOut() async throws {
    XCTAssertEqual(makeModel().placeholder, LazySearchModel.defaultPlaceholder)
    context.currentWorkspaceID = secretWorkspace.id
    let client = FakeSuggestionsClient()
    let model = makeModel(suggestions: client)
    model.suggestionsDebounce = 0
    XCTAssertTrue(model.isPrivate, "the banner shows (`LazySearchView`)")
    XCTAssertEqual(model.placeholder, "Search or type an address", "Dew Agent is off")
    model.searchText = "clinic opening hours"
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(client.queries, [], "no remote suggestions")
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

  func testEditingAPrivatePagesURLGoesToThatPageNotTheMainWindows() throws {
    // ⌘L in a mini-window on a private page while the main window shows a normal workspace and its page (GitHub).
    let github = try XCTUnwrap(context.primaryTabID)
    env.editTabURL(secretTab.id)
    guard case .lazySearch(let request)? = env.modals.modal else { return XCTFail("no Lazy Search") }
    XCTAssertEqual(request.tabID, secretTab.id)
    XCTAssertEqual(request.workspaceID, secretWorkspace.id)
    func goTo(_ text: String, in model: LazySearchModel) throws {
      model.searchText = text
      model.highlightedIndex = try XCTUnwrap(model.flatOptions.firstIndex { if case .goTo = $0.action { return true } else { return false } })
      model.choose(at: model.highlightedIndex)
    }

    // Replace (pinned): the private page navigates; the normal page stays as it was (no history, no sync of it).
    try goTo("clinic.com/hours", in: makeModel(request))
    XCTAssertEqual(context.log.last { $0.hasPrefix("navigate(") }, "navigate(\(secretTab.id),http://clinic.com/hours)")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("navigate(\(github)") })
    XCTAssertEqual(context.tab(github)?.url?.absoluteString, "https://github.com")

    // Replace unpinned: a new page in the private page's workspace, not the main window's.
    let unpinned = makeModel(request)
    unpinned.togglePin(.here)
    try goTo("clinic.com/map", in: unpinned)
    XCTAssertEqual(context.tabs.last?.url?.absoluteString, "http://clinic.com/map")
    XCTAssertEqual(context.tabs.last?.workspaceID, secretWorkspace.id)

    // A normal page's edit with an incognito workspace current never takes a private page's address.
    context.currentWorkspaceID = secretWorkspace.id
    context.primaryTabID = secretTab.id
    env.modals.dismiss()
    env.editTabURL(github)
    guard case .lazySearch(let normalEdit)? = env.modals.modal else { return XCTFail("no Lazy Search") }
    XCTAssertFalse(normalEdit.isPrivate)
    makeModel(normalEdit).perform(LazySearchOption(id: "x", action: .tab(id: closedSecret.id, pendingDeletion: true), title: "Secret bank",
                                                   icon: .symbol("globe")))
    XCTAssertFalse(context.log.contains { $0.contains("bank.example") })
  }

  func testAPrivatePagesURLEditOpensEveryResultInItsOwnWorkspace() throws {
    // ⌘L in a private mini-window while the main window shows a normal workspace: results follow the private page's
    // workspace, not the main window's.
    env.editTabURL(secretTab.id)
    guard case .lazySearch(let request)? = env.modals.modal else { return XCTFail("no Lazy Search") }
    let verge = try XCTUnwrap(context.tabs.first { $0.title == "The Verge" })
    let github = try XCTUnwrap(context.tabs.first { $0.title == "GitHub" })
    func choose(_ action: LazySearchAction, secondaryAction: LazySearchSecondaryAction? = nil, unpinned: Bool = false) {
      let model = makeModel(request)
      if unpinned { model.togglePin(.here) }
      model.perform(LazySearchOption(id: "x", action: action, title: "", icon: .symbol("globe")), secondaryAction: secondaryAction)
    }
    XCTAssertEqual(makeModel(request).verb(for: LazySearchOption(id: "x", action: .tab(id: verge.id, pendingDeletion: false), title: "",
                                                                icon: .symbol("globe"))), "Open here")

    // An open normal page: opens in the private page (Replace), never by jumping to the normal page.
    choose(.tab(id: verge.id, pendingDeletion: false))
    XCTAssertEqual(context.log.last { $0.hasPrefix("navigate(") || $0.hasPrefix("goToTab(") }, "navigate(\(secretTab.id),https://theverge.com)")
    // Duplicate: a page with its address in the private workspace, not a normal copy.
    choose(.tab(id: github.id, pendingDeletion: false), secondaryAction: .duplicate)
    XCTAssertFalse(context.log.contains { $0.hasPrefix("duplicateTabHere") || $0.hasPrefix("goToTab(") })
    XCTAssertEqual(context.tabs.last?.url?.absoluteString, "https://github.com")
    XCTAssertEqual(context.tabs.last?.workspaceID, secretWorkspace.id)
    // From history, an entry with an open page in the main window's workspace: here too.
    choose(.historyItem(url: URL(string: "https://github.com")!, openTabID: github.id, pendingDeletion: false), unpinned: true)
    XCTAssertEqual(context.tabs.last?.workspaceID, secretWorkspace.id)
    XCTAssertEqual(context.currentWorkspaceID, context.workspaces.first { $0.title == "Work" }?.id, "the main window stays where it was")

    // A normal page's URL edited while an incognito workspace is current: no private page's address goes into it, by
    // any action.
    context.currentWorkspaceID = secretWorkspace.id
    context.primaryTabID = secretTab.id
    env.modals.dismiss()
    env.editTabURL(github.id)
    guard case .lazySearch(let normalEdit)? = env.modals.modal else { return XCTFail("no Lazy Search") }
    let before = context.log.count
    for secondaryAction in [LazySearchSecondaryAction.duplicate, nil] {
      let model = makeModel(normalEdit)
      model.togglePin(.side)
      model.perform(LazySearchOption(id: "x", action: .tab(id: secretTab.id, pendingDeletion: false), title: "", icon: .symbol("globe")),
                    secondaryAction: secondaryAction)
    }
    XCTAssertFalse(context.log.dropFirst(before).contains { $0.contains("clinic.example") || $0.hasPrefix("duplicateTabHere") ||
                                                            $0.hasPrefix("toggleTabInSideView") })
  }

  func testEditTabURLMarksAPrivatePagesRequest() {
    env.editTabURL(secretTab.id)
    guard case .lazySearch(let request)? = env.modals.modal else { return XCTFail("no Lazy Search") }
    XCTAssertTrue(request.isPrivate)
  }
}

private final class URLLog: @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [URL] = []
  var urls: [URL] { lock.withLock { recorded } }
  func append(_ url: URL) { lock.withLock { recorded.append(url) } }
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
