import GRDB
import XCTest
@testable import DewCore

@MainActor
final class SessionStoreTests: XCTestCase {
  private func makeStore() throws -> (SessionStore, BrowserLibrary, AppDatabase) {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    return (store, library, db)
  }

  /// Quit while a write-behind batch is still queued: the synchronous flush includes it, and the queued (older)
  /// batch can't overwrite the newer rows when the writer gets to it afterwards.
  func testFlushSynchronouslyCoversQueuedBatchAndFencesIt() async throws {
    let (store, library, db) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let tab = Fixture.tab("https://a.com", title: "A", in: ws)
    let queued = store.flush()          // batch 1 (title A) handed to the writer, not awaited
    tab.title = "B"
    store.flushSynchronously()          // batch 1 + batch 2 (title B), fence = 2
    let afterSync = try await db.writer.read { db in try String.fetchOne(db, sql: "SELECT title FROM tab") }
    XCTAssertEqual(afterSync, "B")
    await queued?.value                 // the writer's (stale) batch 1 runs now or already ran
    let final = try await db.writer.read { db in try String.fetchOne(db, sql: "SELECT title FROM tab") }
    XCTAssertEqual(final, "B", "queued older batch skipped by the fence")
  }

  /// Every write of a page's row fails (as with a full disk) until `allowSaves`.
  private func failSaves(_ db: AppDatabase) async throws {
    try await db.writer.write { db in
      try db.execute(sql: """
        CREATE TRIGGER failTabInserts BEFORE INSERT ON tab BEGIN SELECT RAISE(ABORT, 'no room'); END;
        CREATE TRIGGER failTabUpdates BEFORE UPDATE ON tab BEGIN SELECT RAISE(ABORT, 'no room'); END;
        """)
    }
  }

  private func allowSaves(_ db: AppDatabase) async throws {
    try await db.writer.write { db in try db.execute(sql: "DROP TRIGGER failTabInserts; DROP TRIGGER failTabUpdates") }
  }

  /// A save that doesn't go through (a full disk…) isn't dropped: what it carried is written by the next save, as it is
  /// then. It was lost before: the batch had left the change log, and nothing wrote those rows again until they changed.
  func testAFailedSaveIsWrittenByTheNextOne() async throws {
    let (store, library, db) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let tab = Fixture.tab("https://a.com", title: "A", in: ws)
    await store.waitForWrites()
    try await failSaves(db)
    tab.title = "B"
    await store.flush()?.value
    try await allowSaves(db)
    await store.waitForWrites()
    let title = try await db.writer.read { db in try String.fetchOne(db, sql: "SELECT title FROM tab") }
    XCTAssertEqual(title, "B", "the failed save's page is written by the next save")
  }

  /// The person is told once when saves start failing, not on every retry, and once they go through again; retries
  /// wait longer each time; a quit's flush that fails says so and leaves its changes for the next save.
  func testSaveFailuresAreToldOncePerStreakAndRetriedLater() async throws {
    let (store, library, db) = try makeStore()
    var failures: [SaveFailure] = []
    var recovered = 0
    store.onSaveFailure = { failures.append($0) }
    store.onSaveRecovered = { recovered += 1 }
    let ws = Fixture.workspace("W", in: library)
    let tab = Fixture.tab("https://a.com", title: "A", in: ws)
    await store.waitForWrites()
    try await failSaves(db)
    tab.title = "B"
    await store.flush()?.value
    XCTAssertEqual(failures, [.other])
    await store.flush()?.value
    tab.title = "C"
    XCTAssertFalse(store.flushSynchronously(), "a quit's flush that fails says so")
    XCTAssertEqual(store.failedSaves, 3)
    XCTAssertEqual(failures.count, 1, "told once while saves keep failing")
    XCTAssertFalse(library.changeLog.isEmpty, "what wasn't saved waits for the next save")

    try await allowSaves(db)
    XCTAssertTrue(store.flushSynchronously())
    XCTAssertEqual(recovered, 1)
    XCTAssertEqual(store.failedSaves, 0)
    let title = try await db.writer.read { db in try String.fetchOne(db, sql: "SELECT title FROM tab") }
    XCTAssertEqual(title, "C")
    XCTAssertEqual(SaveFailure(DatabaseError(resultCode: .SQLITE_FULL)), .diskFull, "a full disk is named as such")
  }

  func testRoundTripRestoresOrderTreeAndPointers() async throws {
    let (store, library, db) = try makeStore()
    let work = Fixture.workspace("Work", in: library)
    work.icon = "💼"
    let home = Fixture.workspace("Home", in: library)
    home.profileID = home.id
    let a = Fixture.tab("https://a.com", in: work)
    let a1 = Fixture.tab("https://a.com/1", in: work, parent: a)
    let b = Fixture.tab("https://b.com", in: work)
    b.displayInSideView = true
    b.locked = true
    b.lockedURL = URL(string: "https://b.com")
    work.primaryTab = a1
    work.secondaryTab = b
    library.currentWorkspace = home
    await store.waitForWrites()

    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.map(\.title), ["Work", "Home"])
    XCTAssertEqual(restored.currentWorkspace?.id, home.id)
    let rw = try XCTUnwrap(restored.workspace(withID: work.id))
    XCTAssertEqual(rw.icon, "💼")
    XCTAssertEqual(rw.tabs.map(\.id), [a.id, a1.id, b.id])
    XCTAssertEqual(rw.tabs[1].parent?.id, a.id)
    XCTAssertEqual(rw.primaryTab?.id, a1.id)
    XCTAssertEqual(rw.secondaryTab?.id, b.id)
    XCTAssertTrue(rw.tabs[2].displayInSideView)
    XCTAssertTrue(rw.tabs[2].locked)
    XCTAssertEqual(restored.workspace(withID: home.id)?.persistentProfile, .isolated(id: home.id.uuidString))
  }

  /// A launch reads the library's rows on another thread while the engine starts (`readLibraryRows`), then makes the
  /// library from them on the main thread: the same library as reading in place.
  func testRowsReadOnAnotherThreadMakeTheSameLibrary() async throws {
    let (store, library, db) = try makeStore()
    let work = Fixture.workspace("Work", in: library)
    let home = Fixture.workspace("Home", in: library)
    let a = Fixture.tab("https://a.com", in: work)
    let a1 = Fixture.tab("https://a.com/1", in: work, parent: a)
    let b = Fixture.tab("https://b.com", in: home)
    work.primaryTab = a1
    library.currentWorkspace = home
    await store.waitForWrites()

    let rows = try await Task.detached { try SessionStore.readLibraryRows(from: db) }.value
    let early = try SessionStore.loadLibrary(from: db, rows: rows)
    let inPlace = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(early.workspaces.map(\.id), inPlace.workspaces.map(\.id))
    XCTAssertEqual(early.workspaces.map { $0.tabs.map(\.id) }, inPlace.workspaces.map { $0.tabs.map(\.id) })
    XCTAssertEqual(early.currentWorkspace?.id, home.id)
    let rw = try XCTUnwrap(early.workspace(withID: work.id))
    XCTAssertEqual(rw.tabs.map(\.id), [a.id, a1.id])
    XCTAssertEqual(rw.tabs[1].parent?.id, a.id)
    XCTAssertEqual(rw.primaryTab?.id, a1.id)
    XCTAssertEqual(early.workspace(withID: home.id)?.tabs.map(\.id), [b.id])
  }

  /// A tab's given name keeps the page it was given for (`v15-tab-title-address`) after a relaunch: Save page still knows
  /// it's that page's name.
  func testATabsNameKeepsItsPageAfterARelaunch() async throws {
    let (store, library, db) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let tab = Fixture.tab("https://a.com/page", title: "Page", in: ws)
    library.currentWorkspace = ws
    tab.overriddenTitle = "My name"
    tab.overriddenTitleAddress = ShelfItem.addressKey(URL(string: "https://a.com/page")!)
    await store.waitForWrites()
    let restored = try XCTUnwrap(try SessionStore.loadLibrary(from: db).workspace(withID: ws.id)?.tabs.first)
    XCTAssertEqual(restored.overriddenTitle, "My name")
    XCTAssertEqual(restored.pageName, "My name")
  }

  /// A saved report this build can't show (no Dew Agent, or one it can't read) is kept and written back as it was: a
  /// launch and a later save of its page don't erase it, on a page or an applet.
  func testAReportThisBuildCantShowIsKeptAcrossSaves() async throws {
    let db = try AppDatabase.inMemory()
    let ws = UUID(), page = UUID(), applet = UUID()
    let report = #"["a report in a form this build can't read"]"#
    try await db.writer.write { db in
      try WorkspaceRecord(id: ws.uuidString, sortKey: 0, title: "W", icon: "🧳", iconURL: nil, isPrivate: false, autoClosing: false,
                          archivedAt: nil, showBadge: false, pinnedExtensionIds: nil, activeExtensionIds: nil, primaryTabId: nil,
                          secondaryTabId: nil, createdAt: Date()).insert(db)
      try TabRecord(id: page.uuidString, workspaceId: ws.uuidString, sortKey: 0, parentId: nil, url: "https://a.com/", title: "A",
                    overriddenTitle: nil, faviconURL: nil, displayInSideView: false, locked: false, lockedURL: nil, collapseChildren: false,
                    lastAccessed: nil, createdAt: Date(), dewAgentReport: report, folderId: nil).insert(db)
      try AppletRecord(id: applet.uuidString, url: "https://b.com/", title: "B", createdAt: Date(), dewAgentReport: report).insert(db)
    }
    let library = try SessionStore.loadLibrary(from: db)
    let tab = try XCTUnwrap(library.workspace(withID: ws)?.tabs.first)
    XCTAssertNil(tab.liveState.pageReport)
    XCTAssertEqual(tab.liveState.keptReportJSON, report, "kept as saved")
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    tab.title = "A again"  // the page's row is written again
    library.applets(in: .shared).first?.title = "B again"
    await store.waitForWrites()
    try await db.writer.read { db in
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT title FROM tab WHERE id = ?", arguments: [page.uuidString]), "A again", "rewritten")
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT dewAgentReport FROM tab WHERE id = ?", arguments: [page.uuidString]), report)
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT dewAgentReport FROM applet WHERE id = ?", arguments: [applet.uuidString]), report)
    }
  }

  /// A visit's name is saved as one (`v17-tab-title-from-visit`): a relaunch on its page shows it, a relaunch on another
  /// page doesn't (an applet's too); a name the person gave shows on any page.
  func testAVisitsNameShowsAfterARelaunchOnlyOnItsPage() async throws {
    let (store, library, db) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let kept = URL(string: "https://a.com/page")!
    let onIt = Fixture.tab("https://a.com/page", title: "Page", in: ws)
    let leftIt = Fixture.tab("https://a.com/page", title: "Page", in: ws)
    let named = Fixture.tab("https://a.com/page", title: "Page", in: ws)
    for tab in [onIt, leftIt] { tab.takeVisitName("My page", for: kept) }
    named.overriddenTitle = "Mine"
    named.overriddenTitleAddress = ShelfItem.addressKey(kept)
    let applet = BrowserTab(url: kept, title: "Page")
    applet.takeVisitName("My page", for: kept)
    library.insertApplet(applet, in: .shared)
    await store.waitForWrites()
    // Moved on before the quit, the record kept in an older state: what a crash or a stale row could leave.
    try await db.writer.write { db in
      try db.execute(sql: "UPDATE tab SET url = 'https://b.com' WHERE id IN (?, ?)", arguments: [leftIt.id.uuidString, named.id.uuidString])
      try db.execute(sql: "UPDATE applet SET url = 'https://b.com'")
    }
    let restored = try SessionStore.loadLibrary(from: db)
    let tabs = try XCTUnwrap(restored.workspace(withID: ws.id)?.tabs)
    XCTAssertEqual(tabs.map(\.titleForTabRow), ["My page", "Page", "Mine"])
    XCTAssertEqual(tabs[0].overriddenTitleFromVisit, true)
    XCTAssertNil(tabs[1].overriddenTitleAddress)
    XCTAssertNil(restored.applets(in: .shared).first?.overriddenTitle)
  }

  /// `v17-tab-title-from-visit` marks a name as a visit's only where the tab recorded the page it was given on and that
  /// page is kept on Shelves under that name. A name with no page recorded (a SigmaOS rename,
  /// imported, or one a visit left before `v15`) stays the person's, and so do the rest.
  func testTheMigrationMarksOnlyNamesGivenForTheirKeptPage() throws {
    let queue = try DatabaseQueue()
    let migrator = AppDatabase.migrator
    try migrator.migrate(queue, upTo: "v16-bookmark-sync")
    try queue.write { db in
      try db.execute(sql: "INSERT INTO workspace (id, title, sortKey, createdAt) VALUES ('w', 'W', 0, '2026-01-01')")
      try db.execute(sql: """
        INSERT INTO bookmark (id, parentId, sortKey, kind, title, url, addedAt, keepsTitle) VALUES
          ('s', NULL, 0, 'folder', 'Work', NULL, '2026-01-01', 0),
          ('k', 's', 0, 'page', 'My GitHub', 'https://github.example/', '2026-01-01', 1),
          ('k2', 's', 1, 'page', 'My GitHub', 'https://gitlab.example', '2026-01-01', 1),
          ('p', 's', 2, 'page', 'Plain', 'https://plain.example', '2026-01-01', 0)
        """)
      for (id, name, address) in [("given", "My GitHub", "https://github.example"),
                                  ("givenOther", "My GitHub", "https://gitlab.example"),
                                  ("noAddress", "My GitHub", nil),
                                  ("elsewhere", "My GitHub", "https://c.example"),
                                  ("plain", "Plain", "https://plain.example"),
                                  ("mine", "Research", "https://github.example")] as [(String, String, String?)] {
        try db.execute(sql: """
          INSERT INTO tab (id, workspaceId, sortKey, url, overriddenTitle, overriddenTitleAddress, displayInSideView, locked,
                           collapseChildren, createdAt) VALUES (?, 'w', 0, 'https://b.example', ?, ?, 0, 0, 0, '2026-01-01')
          """, arguments: [id, name, address])
      }
    }
    try migrator.migrate(queue)
    let marked = try queue.read { db in
      try String.fetchAll(db, sql: "SELECT id FROM tab WHERE overriddenTitleFromVisit = 1 ORDER BY id")
    }
    XCTAssertEqual(marked, ["given", "givenOther"])
  }

  func testMoveWritesOneRowPlusChildren() async throws {
    let (store, library, _) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let tabs = (0..<50).map { Fixture.tab("https://t\($0).com", in: ws) }
    let child = Fixture.tab("https://child.com", in: ws, parent: tabs[40])
    ws.removeFromTabs(child); ws.insertIntoTabs(child, at: 41)
    await store.waitForWrites()

    let plan = try XCTUnwrap(MoveTabUseCase.plan(moving: tabs[40], relativeTo: tabs[2], isAbove: true, in: ws))
    ws.place(plan.tab, after: plan.anchor, above: plan.above)
    let batch = store.makeBatch()
    XCTAssertEqual(Set(batch.upsertTabs.map(\.id)), [tabs[40].id.uuidString, child.id.uuidString])
    XCTAssertTrue(batch.deleteTabIds.isEmpty)
  }

  func testRemovingTabDeletesRowAndUndoReinserts() async throws {
    let (store, library, db) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", in: ws)
    let b = Fixture.tab("https://b.com", in: ws)
    await store.waitForWrites()
    b.liveState.pendingDeletion = true
    ws.removeFromTabs(b)
    await store.waitForWrites()
    let rowCount = try await db.writer.read { try TabRecord.fetchCount($0) }
    XCTAssertEqual(rowCount, 1)
    b.liveState.pendingDeletion = false
    ws.insertIntoTabs(b, at: 1)
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces[0].tabs.map(\.id), [a.id, b.id])
  }

  func testDeletingWorkspaceCascadesAndMovingTabOutSurvives() async throws {
    let (store, library, db) = try makeStore()
    let w1 = Fixture.workspace("W1", in: library)
    let w2 = Fixture.workspace("W2", in: library)
    let keep = Fixture.tab("https://keep.com", in: w1)
    _ = Fixture.tab("https://gone.com", in: w1)
    await store.waitForWrites()
    w2.addToTabs(keep)
    library.removeFromWorkspaces(w1)
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.map(\.title), ["W2"])
    XCTAssertEqual(restored.workspaces[0].tabs.map(\.id), [keep.id])
  }

  func testArchivedWorkspacesRestoreIntoArchivedList() async throws {
    let (store, library, db) = try makeStore()
    let a = Fixture.workspace("A", in: library)
    Fixture.workspace("B", in: library)
    WorkspaceArchivalUseCase.archive(a, in: library)
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.map(\.title), ["B"])
    XCTAssertEqual(restored.archivedWorkspaces.map(\.title), ["A"])
  }

  func testTreeRepairFlattensAndDetaches() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let a = BrowserTab(url: nil), b = BrowserTab(url: nil), c = BrowserTab(url: nil), d = BrowserTab(url: nil)
    // b → a (ok), c → b (grandchild → flattened to a), d → a but after a side-area switch
    d.displayInSideView = true
    let parents: [BrowserTab: BrowserTab] = [b: a, c: b, d: a]
    TabTreeRepair.link([a, b, c, d], parentID: { parents[$0] })
    ws.restoreTabs([a, b, c, d])
    XCTAssertTrue(b.parent === a)
    XCTAssertTrue(c.parent === a)
    XCTAssertNil(d.parent, "child in a different area than its parent is detached")
  }

  func testPagePreferencesPersist() async throws {
    let (store, library, db) = try makeStore()
    let p = PagePreference(host: "meet.google.com")
    p.camera = .always
    p.popOutSetting = .off
    p.zoomFactor = 1.25
    p.engine = .webkit
    library.addPagePreference(p)
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    let r = try XCTUnwrap(restored.pagePreference(for: URL(string: "https://www.meet.google.com/x")))
    XCTAssertEqual(r.camera, .always)
    XCTAssertEqual(r.popOutSetting, .off)
    XCTAssertEqual(r.zoomFactor, 1.25)
    XCTAssertEqual(r.engine, .webkit, "the engine the person chose for the site (v18-site-engine)")
    XCTAssertEqual(r.copy(host: "x.com").engine, .webkit, "a private page's own row starts with it")
    XCTAssertEqual(restored.defaultPagePreference.autoPlay, .always)
  }

  /// A row that can't be read (here a page whose creation date isn't a date) is skipped: the rest of the session loads,
  /// instead of the whole load failing and Dew not opening.
  func testUnreadableRowIsSkippedAndTheRestLoads() async throws {
    let (store, library, db) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let keep = Fixture.tab("https://keep.com", in: ws)
    let bad = Fixture.tab("https://bad.com", in: ws)
    let rule = LinkRule(text: "example.com", workspaceID: ws.id)
    library.saveLinkRule(rule)
    await store.waitForWrites()
    try await db.writer.write { db in
      try db.execute(sql: "UPDATE tab SET createdAt = 'not a date' WHERE id = ?", arguments: [bad.id.uuidString])
    }

    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.map(\.id), [ws.id])
    XCTAssertEqual(restored.workspaces[0].tabs.map(\.id), [keep.id])
    XCTAssertEqual(restored.linkRules.map(\.text), ["example.com"])
  }
}

final class HistoryStoreTests: XCTestCase {
  private func makeStore() throws -> (HistoryStore, AppDatabase) {
    let db = try AppDatabase.inMemory()
    return (HistoryStore(database: db), db)
  }

  // Adding to history
  func testNewUrl_createsItemWithVisitScore() async throws {
    let (store, _) = try makeStore()
    let url = URL(string: "https://a.com")!
    let result = try await store.recordVisit(.init(url: url, title: "T"))
    XCTAssertEqual(result?.item.url, url.absoluteString)
    XCTAssertEqual(result?.item.visitCountScore, AddToHistoryUseCase.visitScore)
    XCTAssertNotNil(result?.item.id)
    let count = try await store.itemCount()
    XCTAssertEqual(count, 1)
  }

  func testRepeatVisitToSameUrl_dedupesAndAccumulatesScore() async throws {
    let (store, _) = try makeStore()
    let url = URL(string: "https://a.com")!
    let first = try await store.recordVisit(.init(url: url, title: "T"))
    let second = try await store.recordVisit(.init(url: url, title: "T"))
    XCTAssertEqual(first?.item.id, second?.item.id)
    XCTAssertEqual(second?.item.visitCountScore, AddToHistoryUseCase.visitScore * 2)
    let count = try await store.itemCount()
    XCTAssertEqual(count, 1)
  }

  func testExistingItem_accumulatesOntoItsScore() async throws {
    let (store, db) = try makeStore()
    let url = URL(string: "https://a.com")!
    try await db.writer.write { db in
      var item = HistoryItemRecord(id: nil, url: url.absoluteString, title: nil, overriddenTitle: nil, faviconURL: nil, visitCountScore: 50, visitCount: 0, lastVisitAt: nil)
      try item.insert(db)
    }
    let result = try await store.recordVisit(.init(url: url, title: "T"))
    XCTAssertEqual(result?.item.visitCountScore, 50 + AddToHistoryUseCase.visitScore)
  }

  func testVisit_isLinkedToItemAndTab() async throws {
    let (store, _) = try makeStore()
    let url = URL(string: "https://a.com")!
    let tabID = UUID(), wsID = UUID()
    try await store.recordVisit(.init(url: url, title: "Page", workspaceId: wsID, tabId: tabID))
    let visits = try await store.visits(for: url)
    XCTAssertEqual(visits.last?.title, "Page")
    XCTAssertEqual(visits.last?.tabId, tabID.uuidString)
    XCTAssertEqual(visits.last?.workspaceId, wsID.uuidString)
  }

  func testInternalURLsAreNotRecorded() async throws {
    let (store, _) = try makeStore()
    let r = try await store.recordVisit(.init(url: BrowserTab.newPageURL, title: "New Page"))
    XCTAssertNil(r)
  }

  func testFullTextSearchRanksFrecentFirst() async throws {
    let (store, _) = try makeStore()
    let now = Date()
    try await store.recordVisit(.init(url: URL(string: "https://swift.org/documentation")!, title: "Swift Documentation", visitTime: now))
    for _ in 0..<5 { try await store.recordVisit(.init(url: URL(string: "https://www.swift.org")!, title: "Swift.org", visitTime: now)) }
    try await store.recordVisit(.init(url: URL(string: "https://kotlinlang.org")!, title: "Kotlin", visitTime: now))
    let results = try await store.search("swi", now: now)
    XCTAssertEqual(results.count, 2)
    XCTAssertEqual(results.first?.url.host(), "www.swift.org")
    let empty = try await store.search("zzzz", now: now)
    XCTAssertTrue(empty.isEmpty)
  }

  /// Clear history takes every page (it kept tagged ones until tags became shelves).
  func testClearTakesEveryPage() async throws {
    let (store, _) = try makeStore()
    try await store.recordVisit(.init(url: URL(string: "https://a.com")!, title: "A"))
    try await store.recordVisit(.init(url: URL(string: "https://b.com")!, title: "B"))
    try await store.clear()
    let count = try await store.itemCount()
    XCTAssertEqual(count, 0)
  }

  /// Clearing recent history takes those visits out of the page's counts too: it no longer ranks or sorts as visited then.
  func testClearSinceTakesClearedVisitsOutOfTheItemsCounts() async throws {
    let (store, _) = try makeStore()
    let url = URL(string: "https://a.com/page")!
    let old = Date(timeIntervalSince1970: 1_000_000)
    let recent = Date(timeIntervalSince1970: 2_000_000)
    try await store.recordVisit(.init(url: url, title: "Old", visitTime: old))
    try await store.recordVisit(.init(url: url, title: "Recent", visitTime: recent))
    try await store.recordVisit(.init(url: url, title: "Recent", visitTime: recent.addingTimeInterval(60)))
    try await store.clear(since: recent)
    let item = try await store.item(for: url)
    XCTAssertEqual(item?.visitCount, 1)
    XCTAssertEqual(item?.visitCountScore, AddToHistoryUseCase.visitScore)
    XCTAssertEqual(item?.lastVisitAt, old)
    let visits = try await store.visits(for: url)
    XCTAssertEqual(visits.map(\.visitedAt), [old])
  }

  /// A page from the SigmaOS import is credited 100 a visit, but its visit rows keep SigmaOS's own score (often 0): a
  /// clear takes 100 off for each visit it deletes, so the page stops ranking as visited then.
  func testClearTakesTheCreditEachVisitGaveAnImportedPage() async throws {
    let (store, db) = try makeStore()
    let url = "https://imported.com/page"
    let old = Date(timeIntervalSince1970: 1_000_000), recent = Date(timeIntervalSince1970: 2_000_000)
    try await db.writer.write { db in
      var item = HistoryItemRecord(id: nil, url: url, title: "I", overriddenTitle: nil, faviconURL: nil, visitCountScore: 300,
                                   visitCount: 3, lastVisitAt: recent)
      try item.insert(db)
      for time in [old, recent, recent.addingTimeInterval(60)] {
        var visit = HistoryVisitRecord(id: nil, itemId: item.id!, visitedAt: time, title: "I", score: 0, workspaceId: nil, tabId: nil)
        try visit.insert(db)
      }
    }
    try await store.clear(since: recent)
    let item = try await store.item(for: URL(string: url)!)
    XCTAssertEqual(item?.visitCount, 1)
    XCTAssertEqual(item?.visitCountScore, AddToHistoryUseCase.visitScore)
    XCTAssertEqual(item?.lastVisitAt, old)
  }

  /// Another Mac's clear: the synced visits it covers leave the counts, this Mac's own unsynced visit stays counted.
  func testSyncedClearTakesClearedVisitsOutOfTheItemsCounts() async throws {
    let (store, _) = try makeStore()
    let url = URL(string: "https://a.com/page")!
    let synced = Date(timeIntervalSince1970: 1_000_000)
    let own = Date(timeIntervalSince1970: 2_000_000)
    try await store.insertSyncedVisits([.init(uuid: UUID().uuidString, url: url.absoluteString, title: "T", time: synced)])
    try await store.recordVisit(.init(url: url, title: "T", visitTime: own))
    try await store.clearSyncedVisits(from: Date(timeIntervalSince1970: 0), until: synced.addingTimeInterval(1))
    let item = try await store.item(for: url)
    XCTAssertEqual(item?.visitCount, 1)
    XCTAssertEqual(item?.visitCountScore, AddToHistoryUseCase.visitScore)
    XCTAssertEqual(item?.lastVisitAt, own)
  }

  /// A visit time that isn't a number, or is out of range, gives an id instead of stopping the app.
  func testVisitIdFromABadTimeDoesNotTrap() {
    let url = "https://a.com"
    for seconds in [Double.nan, .infinity, -.infinity, 1e300, -1e300] {
      let id = HistoryVisitRecord.syncID(url: url, visitedAt: Date(timeIntervalSince1970: seconds))
      XCTAssertNotNil(UUID(uuidString: id), "\(seconds)")
    }
    XCTAssertEqual(HistoryVisitRecord.milliseconds(Date(timeIntervalSince1970: .nan)), 0)
    XCTAssertEqual(HistoryVisitRecord.milliseconds(Date(timeIntervalSince1970: .infinity)), .max)
    XCTAssertEqual(HistoryVisitRecord.milliseconds(Date(timeIntervalSince1970: -.infinity)), .min)
    XCTAssertEqual(HistoryVisitRecord.milliseconds(Date(timeIntervalSince1970: 1.25)), 1250)
    // Ids from ordinary times are unchanged.
    XCTAssertEqual(HistoryVisitRecord.syncID(url: url, visitedAt: Date(timeIntervalSince1970: 1_000)),
                   HistoryVisitRecord.syncID(url: url, visitedAt: Date(timeIntervalSince1970: 1_000.0004)))
  }

  /// A page with no visit left after a ranged clear goes, as before (untagged).
  func testClearSinceRemovesItemsWithNoVisitLeft() async throws {
    let (store, _) = try makeStore()
    let url = URL(string: "https://b.com")!
    try await store.recordVisit(.init(url: url, title: "B", visitTime: Date(timeIntervalSince1970: 2_000_000)))
    try await store.clear(since: Date(timeIntervalSince1970: 1_000_000))
    let item = try await store.item(for: url)
    XCTAssertNil(item)
  }
}
