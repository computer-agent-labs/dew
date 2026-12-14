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
    b.pinned = true
    b.pinnedURL = URL(string: "https://b.com")
    b.attachedToID = a1.id
    work.primaryTab = a1
    work.secondaryTab = b
    // A page attached to another main page than the one shown isn't beside it after a launch either.
    let h = Fixture.tab("https://h.com", in: home), hm = Fixture.tab("https://hm.com", in: home)
    let hs = Fixture.tab("https://hs.com", in: home)
    hs.displayInSideView = true
    hs.attachedToID = hm.id
    home.primaryTab = h
    home.secondaryTab = hs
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
    XCTAssertTrue(rw.tabs[2].pinned)
    XCTAssertEqual(rw.attachedSide(of: rw.tabs[1])?.id, b.id, "the side page stays attached to its main page")
    let rh = try XCTUnwrap(restored.workspace(withID: home.id))
    XCTAssertEqual(rh.persistentProfile, .isolated(id: home.id.uuidString))
    XCTAssertEqual(rh.attachedSide(of: rh.tabs[1])?.id, hs.id)
    XCTAssertNil(rh.secondaryTab, "attached to HM, not beside H")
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
  /// launch and a later save of its page don't erase it, on a page or a favorite.
  func testAReportThisBuildCantShowIsKeptAcrossSaves() async throws {
    let db = try AppDatabase.inMemory()
    let ws = UUID(), page = UUID(), favorite = UUID()
    let report = #"["a report in a form this build can't read"]"#
    try await db.writer.write { db in
      try WorkspaceRecord(id: ws.uuidString, sortKey: 0, title: "W", icon: "🧳", iconURL: nil, isPrivate: false, autoClosing: false,
                          archivedAt: nil, showBadge: false, primaryTabId: nil, secondaryTabId: nil, createdAt: Date()).insert(db)
      try TabRecord(id: page.uuidString, workspaceId: ws.uuidString, sortKey: 0, parentId: nil, url: "https://a.com/", title: "A",
                    overriddenTitle: nil, faviconURL: nil, displayInSideView: false, pinned: false, pinnedURL: nil, collapseChildren: false,
                    lastAccessed: nil, createdAt: Date(), dewAgentReport: report, folderId: nil).insert(db)
      try FavoriteRecord(id: favorite.uuidString, url: "https://b.com/", title: "B", createdAt: Date(), dewAgentReport: report).insert(db)
    }
    let library = try SessionStore.loadLibrary(from: db)
    let tab = try XCTUnwrap(library.workspace(withID: ws)?.tabs.first)
    XCTAssertNil(tab.liveState.pageReport)
    XCTAssertEqual(tab.liveState.keptReportJSON, report, "kept as saved")
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    tab.title = "A again"  // the page's row is written again
    library.favorites(in: .shared).first?.title = "B again"
    await store.waitForWrites()
    try await db.writer.read { db in
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT title FROM tab WHERE id = ?", arguments: [page.uuidString]), "A again", "rewritten")
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT dewAgentReport FROM tab WHERE id = ?", arguments: [page.uuidString]), report)
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT dewAgentReport FROM favorite WHERE id = ?", arguments: [favorite.uuidString]), report)
    }
  }

  /// "Keep loaded" (`v38-keep-page-loaded`) comes back after a relaunch, and off once turned off; a private workspace's
  /// page keeps it for the session only, as its pin.
  func testKeepLoadedComesBackAfterARelaunchExceptInAPrivateWorkspace() async throws {
    let (store, library, db) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let incognito = Fixture.workspace("Incognito", in: library)
    incognito.isPrivate = true
    library.currentWorkspace = ws
    let kept = Fixture.tab("https://kept.com", in: ws)
    Fixture.tab("https://plain.com", in: ws)
    let secret = Fixture.tab("https://secret.com", in: incognito)
    kept.keepLoaded = true
    secret.keepLoaded = true
    await store.waitForWrites()
    var restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspace(withID: ws.id)?.tabs.map(\.keepLoaded), [true, false])
    XCTAssertEqual(restored.workspace(withID: incognito.id)?.tabs.map(\.keepLoaded), [false], "session only")
    kept.keepLoaded = false
    await store.waitForWrites()
    restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspace(withID: ws.id)?.tabs.map(\.keepLoaded), [false, false])
  }

  /// `v38-keep-page-loaded`: a database from before takes every page in not kept.
  func testPagesFromBeforeKeepLoadedComeInNotKept() throws {
    let queue = try DatabaseQueue()
    let migrator = AppDatabase.migrator
    try migrator.migrate(queue, upTo: "v36-snooze-column-gone")
    try queue.write { db in
      try db.execute(sql: "INSERT INTO workspace (id, title, sortKey, createdAt) VALUES ('w', 'W', 0, '2026-01-01')")
      try db.execute(sql: """
        INSERT INTO tab (id, workspaceId, sortKey, url, displayInSideView, pinned, collapseChildren, createdAt)
          VALUES ('p', 'w', 0, 'https://plan.example', 0, 0, 0, '2026-01-01')
        """)
    }
    try migrator.migrate(queue)
    try queue.read { db in XCTAssertEqual(try TabRecord.fetchOne(db, key: "p")?.keepLoaded, false) }
  }

  /// A visit's name is saved as one (`v17-tab-title-from-visit`): a relaunch on its page shows it, a relaunch on another
  /// page doesn't (a favorite's too); a name the person gave shows on any page.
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
    let favorite = BrowserTab(url: kept, title: "Page")
    favorite.takeVisitName("My page", for: kept)
    library.insertFavorite(favorite, in: .shared)
    await store.waitForWrites()
    // Moved on before the quit, the record kept in an older state: what a crash or a stale row could leave.
    try await db.writer.write { db in
      try db.execute(sql: "UPDATE tab SET url = 'https://b.com' WHERE id IN (?, ?)", arguments: [leftIt.id.uuidString, named.id.uuidString])
      // A favorite opens at its home (where it was made one), whose name it keeps: this one's home is the other page too.
      try db.execute(sql: "UPDATE favorite SET url = 'https://b.com', pinnedURL = 'https://b.com'")
    }
    let restored = try SessionStore.loadLibrary(from: db)
    let tabs = try XCTUnwrap(restored.workspace(withID: ws.id)?.tabs)
    XCTAssertEqual(tabs.map(\.titleForTabRow), ["My page", "Page", "Mine"])
    XCTAssertEqual(tabs[0].overriddenTitleFromVisit, true)
    XCTAssertNil(tabs[1].overriddenTitleAddress)
    XCTAssertNil(restored.favorites(in: .shared).first?.overriddenTitle)
  }

  /// `v35-favorite-and-pinned-names`: a profile from before keeps its favorites and pins, under their names now (the
  /// favorites' table was `applet`, a pin's columns `locked` and `lockedURL`).
  func testAProfileFromBeforeKeepsItsFavoritesAndPinsUnderTheirNamesNow() throws {
    let queue = try DatabaseQueue()
    let migrator = AppDatabase.migrator
    try migrator.migrate(queue, upTo: "v27-agent-thread-lead")
    try queue.write { db in
      try db.execute(sql: "INSERT INTO workspace (id, title, sortKey, createdAt) VALUES ('w', 'W', 0, '2026-01-01')")
      try db.execute(sql: "INSERT INTO folder (id, workspaceId, sortKey, name, collapsed, locked) VALUES ('f', 'w', 0, 'Kept', 0, 1)")
      try db.execute(sql: """
        INSERT INTO tab (id, workspaceId, sortKey, url, displayInSideView, locked, lockedURL, collapseChildren, createdAt)
          VALUES ('p', 'w', 0, 'https://plan.example/next', 0, 1, 'https://plan.example', 0, '2026-01-01')
        """)
      try db.execute(sql: """
        INSERT INTO applet (id, sortKey, url, createdAt, locked, lockedURL)
          VALUES ('a', 0, 'https://mail.example/inbox', '2026-01-01', 1, 'https://mail.example')
        """)
    }
    try migrator.migrate(queue)
    try queue.read { db in
      XCTAssertFalse(try db.tableExists("applet"))
      let favorites = try FavoriteRecord.fetchAll(db)
      XCTAssertEqual(favorites.map(\.id), ["a"])
      XCTAssertEqual(favorites.first?.pinned, true)
      XCTAssertEqual(favorites.first?.pinnedURL, "https://mail.example")
      let page = try XCTUnwrap(try TabRecord.fetchOne(db, key: "p"))
      XCTAssertTrue(page.pinned)
      XCTAssertEqual(page.pinnedURL, "https://plan.example")
      XCTAssertEqual(try FolderRecord.fetchOne(db, key: "f")?.pinned, true)
    }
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

  /// `v21-snooze-retired` (snooze is gone): every snoozed page wakes where a wake put it, in Main or
  /// Side by its side and its order, its snoozed subpage still under it, expired snoozes too. A woken page whose folder's
  /// lock changed while it slept leaves that folder (wake's rule); one whose lock matches, and a page that wasn't
  /// snoozed, keep theirs. The column stays (an earlier build opened on this data still writes it). Loaded with the
  /// Pinned section on, the pinned ones go to its top, as after a wake; with Classic sidebar on, the order is as saved.
  func testTheMigrationWakesEverySnoozedPageWhereAWakePutIt() throws {
    let w = "11111111-1111-1111-1111-111111111111"
    let ids = (1...8).map { String(format: "22222222-2222-2222-2222-%012d", $0) }
    let (plain, sleeper, sub, side, expired, leaves, stays, pinnedLoose) = (ids[0], ids[1], ids[2], ids[3], ids[4], ids[5], ids[6], ids[7])
    let unpinnedFolder = "AAAAAAAA-0000-0000-0000-000000000001", pinnedFolder = "AAAAAAAA-0000-0000-0000-000000000002"
    let pinnedSection = PinnedSection.isEnabled
    defer { PinnedSection.isEnabled = pinnedSection }
    let expectedMain = [true: [stays, pinnedLoose, plain, sleeper, sub, expired, leaves],
                        false: [plain, sleeper, sub, expired, leaves, stays, pinnedLoose]]
    for enabled in [true, false] {
      PinnedSection.isEnabled = enabled
      let queue = try DatabaseQueue()
      try AppDatabase.migrator.migrate(queue, upTo: "v20-agent-thread-used-at")
      try queue.write { db in
        try db.execute(sql: "INSERT INTO workspace (id, title, sortKey, createdAt) VALUES (?, 'W', 0, '2026-01-01')", arguments: [w])
        for (id, pinned) in [(unpinnedFolder, false), (pinnedFolder, true)] {
          try db.execute(sql: "INSERT INTO folder (id, workspaceId, sortKey, name, locked) VALUES (?, ?, 0, 'F', ?)", arguments: [id, w, pinned])
        }
        let later = "2099-01-01 00:00:00.000", earlier = "2020-01-01 00:00:00.000"
        // (id, sortKey, parent, side, pinned, snoozed until, folder)
        let rows: [(String, Double, String?, Bool, Bool, String?, String?)] = [
          (plain, 0, nil, false, true, nil, unpinnedFolder),      // not snoozed: keeps its folder, though its lock differs
          (sleeper, 1, nil, false, false, later, nil),
          (sub, 2, sleeper, false, false, later, nil),
          (side, 3, nil, true, false, later, nil),
          (expired, 4, nil, false, false, earlier, nil),
          (leaves, 5, nil, false, false, later, pinnedFolder),    // its folder was pinned while it slept
          (stays, 6, nil, false, true, later, pinnedFolder),
          (pinnedLoose, 7, nil, false, true, later, nil),         // pinned, in no folder
        ]
        for (id, sortKey, parent, isSide, pinned, snooze, folder) in rows {
          try db.execute(sql: """
            INSERT INTO tab (id, workspaceId, sortKey, parentId, url, displayInSideView, locked, collapseChildren, snoozeDate,
                             folderId, createdAt) VALUES (?, ?, ?, ?, 'https://a.example', ?, ?, 0, ?, ?, '2026-01-01')
            """, arguments: [id, w, sortKey, parent, isSide, pinned, snooze, folder])
        }
      }
      try AppDatabase.migrator.migrate(queue, upTo: "v21-snooze-retired")
      try queue.read { db in
        XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tab WHERE snoozeDate IS NOT NULL"), 0, "every page woke")
      }
      let database = try AppDatabase(queue)
      try queue.read { db in
        XCTAssertFalse(try db.columns(in: "tab").contains { $0.name == "snoozeDate" }, "the column goes (`v36-snooze-column-gone`)")
        let folders = Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, folderId FROM tab").map { row in
          (row["id"] as String, row["folderId"] as String?)
        })
        XCTAssertEqual(folders[plain], unpinnedFolder, "a page that wasn't snoozed keeps its folder")
        XCTAssertNil(folders[leaves] ?? nil, "a woken page leaves a folder whose lock changed while it slept")
        XCTAssertEqual(folders[stays], pinnedFolder, "a woken page whose lock matches its folder's stays in it")
      }
      let ws = try XCTUnwrap(try SessionStore.loadLibrary(from: database).workspace(withID: UUID(uuidString: w)!))
      XCTAssertEqual(ws.primaryTabs.map(\.id.uuidString), expectedMain[enabled], "back in Main, Locked section \(enabled ? "on" : "off")")
      XCTAssertEqual(ws.secondaryTabs.map(\.id.uuidString), [side], "a Side page back in Side")
      XCTAssertEqual(ws.tabs.first { $0.id.uuidString == sub }?.parent?.id.uuidString, sleeper, "its subpage still under it")
    }
  }

  /// `v21-snooze-retired` never wakes a page into another page's subpages. Snoozing a subpage once only cleared its
  /// parent and left it where it stood, so a database can hold that snoozed page of
  /// its own between its old page's subpages. Woken there, it would cut the family at load (`TabTreeRepair.link`): the
  /// subpages after it would become pages of their own. It goes right after the family instead, with its own snoozed
  /// subpages, several in their order; one right under the parent it kept stays that page's subpage. In Main and in Side.
  func testAWokenPageNeverLandsInsideAnotherPagesSubpages() throws {
    let w = "11111111-1111-1111-1111-111111111111"
    func id(_ n: Int) -> String { String(format: "22222222-2222-2222-2222-%012d", n) }
    let (p1, p2, s, s1, p3, q, t, q1, x) = (id(1), id(2), id(3), id(4), id(5), id(6), id(7), id(8), id(9))
    let later = "2099-01-01 00:00:00.000"
    // (id, parent, snoozed), stored in this order.
    func restored(_ rows: [(String, String?, Bool)], side: Bool) throws -> Workspace {
      let queue = try DatabaseQueue()
      try AppDatabase.migrator.migrate(queue, upTo: "v20-agent-thread-used-at")
      try queue.write { db in
        try db.execute(sql: "INSERT INTO workspace (id, title, sortKey, createdAt) VALUES (?, 'W', 0, '2026-01-01')", arguments: [w])
        for (i, (tab, parent, snoozed)) in rows.enumerated() {
          try db.execute(sql: """
            INSERT INTO tab (id, workspaceId, sortKey, parentId, url, displayInSideView, locked, collapseChildren, snoozeDate,
                             createdAt) VALUES (?, ?, ?, ?, 'https://a.example', ?, 0, 0, ?, '2026-01-01')
            """, arguments: [tab, w, Double(i), parent, side, snoozed ? later : nil])
        }
      }
      return try XCTUnwrap(try SessionStore.loadLibrary(from: try AppDatabase(queue)).workspace(withID: UUID(uuidString: w)!))
    }
    func names(_ tabs: [BrowserTab]) -> [String] {
      let label = [p1: "p1", p2: "p2", s: "s", s1: "s1", p3: "p3", q: "q", t: "t", q1: "q1", x: "x"]
      return tabs.map { tab in (tab.parent.map { "\(label[$0.id.uuidString]!)>" } ?? "") + label[tab.id.uuidString]! }
    }
    for side in [false, true] {
      let list: (Workspace) -> [BrowserTab] = { side ? $0.secondaryTabs : $0.primaryTabs }
      // A snoozed page of its own (with a snoozed subpage) between p1's subpages.
      let cut = try restored([(p1, nil, false), (p2, p1, false), (s, nil, true), (s1, s, true), (p3, p1, false), (q, nil, false)], side: side)
      XCTAssertEqual(names(list(cut)), ["p1", "p1>p2", "p1>p3", "s", "s>s1", "q"], "after p1's family, side \(side)")
      // One that kept p1 as its parent: p1's subpage, where it was.
      let kept = try restored([(p1, nil, false), (p2, p1, false), (s, p1, true), (p3, p1, false), (q, nil, false)], side: side)
      XCTAssertEqual(names(list(kept)), ["p1", "p1>p2", "p1>s", "p1>p3", "q"], "p1's subpage again, side \(side)")
      // Two in one family keep their order.
      let two = try restored([(p1, nil, false), (p2, p1, false), (s, nil, true), (t, nil, true), (p3, p1, false), (q, nil, false)], side: side)
      XCTAssertEqual(names(list(two)), ["p1", "p1>p2", "p1>p3", "s", "t", "q"], "in their order, side \(side)")
      // One that kept p1 as its parent but stands in q's family: a page of its own at load, so after q's family.
      let away = try restored([(p1, nil, false), (q, nil, false), (s, p1, true), (q1, q, false), (x, nil, false)], side: side)
      XCTAssertEqual(names(list(away)), ["p1", "q", "q>q1", "s", "x"], "q's family whole, side \(side)")
    }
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

  /// A page that's Dew's for a moment (T3 Code's approval page, `TabLiveState.isDewsOwn`) is never saved: after a quit
  /// it doesn't come back, and the pages around it come back as they were.
  func testDewsOwnMomentsPageIsNeverSavedSoItNeverComesBack() async throws {
    let (store, library, db) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", in: ws)
    let page = Fixture.tab("http://127.0.0.1:3773/oauth/mcp/authorize?client_id=c", in: ws)
    page.liveState.isDewsOwn = true
    let b = Fixture.tab("https://b.com", in: ws)
    await store.waitForWrites()
    page.title = "Connect Dew"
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
