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

  func testMoveWritesOneRowPlusChildren() async throws {
    let (store, library, _) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let tabs = (0..<50).map { Fixture.tab("https://t\($0).com", in: ws) }
    let child = Fixture.tab("https://child.com", in: ws, parent: tabs[40])
    ws.removeFromTabs(child); ws.insertIntoTabs(child, at: 41)
    await store.waitForWrites()

    let moves = try XCTUnwrap(MoveTabUseCase.plan(moving: tabs[40], relativeTo: tabs[2], isAbove: true, in: ws))
    for m in moves { ws.removeFromTabs(m.tab); ws.insertIntoTabs(m.tab, at: m.toIndex) }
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
    library.addPagePreference(p)
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    let r = try XCTUnwrap(restored.pagePreference(for: URL(string: "https://www.meet.google.com/x")))
    XCTAssertEqual(r.camera, .always)
    XCTAssertEqual(r.popOutSetting, .off)
    XCTAssertEqual(r.zoomFactor, 1.25)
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
