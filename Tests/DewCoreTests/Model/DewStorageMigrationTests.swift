import GRDB
import XCTest
@testable import DewCore

/// "v5-dew-storage" on a database as the app left it before (schema up to v4, the rows and JSON written as its
/// `SessionStore` wrote them): everything comes back, in its tables, with what is no longer used gone.
@MainActor
final class DewStorageMigrationTests: XCTestCase {
  private let home = UUID(), work = UUID(), separate = UUID(), secret = UUID(), old = UUID()
  private let homeA = UUID(), homeB = UUID(), homeB1 = UUID(), workA = UUID(), sharedPage = UUID(), secretA = UUID()
  private let folder = UUID(), divider1 = UUID(), divider2 = UUID()
  private let workProfile = UUID(), goneProfile = UUID()
  private let applet1 = UUID(), applet2 = UUID(), applet3 = UUID(), oldFavorite = UUID()
  private let rule1 = UUID(), rule2 = UUID()
  private let created = Date(timeIntervalSinceReferenceDate: 800_000_000)

  /// A database at v4 with a session in it, as the app wrote it then.
  private func oldDatabase() throws -> DatabaseQueue {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v4-page-folders")
    let t = created.timeIntervalSinceReferenceDate
    try queue.write { db in
      func workspace(_ id: UUID, _ sortKey: Double, _ title: String, isPrivate: Bool = false, separateCookies: Bool = false,
                     profileId: UUID? = nil, archivedAt: Date? = nil, folders: String? = nil, primary: UUID? = nil) throws {
        try db.execute(sql: """
          INSERT INTO workspace (id, sortKey, title, icon, isPrivate, separateCookies, autoClosing, archivedAt, showBadge,
            pinnedExtensionIds, primaryTabId, createdAt, profileId, folders)
          VALUES (?, ?, ?, '🏠', ?, ?, 0, ?, 0, ?, ?, ?, ?, ?)
          """, arguments: [id.uuidString, sortKey, title, isPrivate, separateCookies, archivedAt, title == "Home" ? #"["ext.a"]"# : nil,
                           primary?.uuidString, created, profileId?.uuidString, folders])
      }
      func tab(_ id: UUID, in ws: UUID, _ sortKey: Double, _ url: String, parent: UUID? = nil, isShared: Bool = false, sender: UUID? = nil,
               folder: UUID? = nil, divider: UUID? = nil, side: Bool = false) throws {
        try db.execute(sql: """
          INSERT INTO tab (id, workspaceId, sortKey, parentId, url, title, displayInSideView, isShared, locked, collapseChildren,
            senderId, receiveTime, createdAt, folderId, dividerId)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?, ?, ?)
          """, arguments: [id.uuidString, ws.uuidString, sortKey, parent?.uuidString, url, url, side, isShared, sender?.uuidString,
                           sender.map { _ in created }, created, folder?.uuidString, divider?.uuidString])
      }
      // `SessionStore.encodeFolders` of 2026-10-30 (`FolderRecord` with its dividers, nil fields left out).
      let folders = """
        [{"id":"\(folder.uuidString)","name":"Reading","icon":"📚","collapsed":true,"dividers":[\
        {"id":"\(divider1.uuidString)","name":"Today","after":"\(homeA.uuidString)"},\
        {"id":"\(divider2.uuidString)","name":"","icon":"star","collapsed":true}]}]
        """
      try workspace(home, 0, "Home", folders: folders, primary: homeB)
      try workspace(work, 1, "Work", profileId: workProfile)
      try workspace(separate, 2, "Brain dump", separateCookies: true)
      try workspace(secret, 3, "Secret", isPrivate: true, separateCookies: true)
      try workspace(old, 4, "Old", archivedAt: created)
      try workspace(Workspace.externalLinksID, 5, "Shared with me")
      try tab(homeA, in: home, 0, "https://a.example", folder: folder)
      try tab(homeB, in: home, 1, "https://b.example", folder: folder, divider: divider1)
      try tab(homeB1, in: home, 2, "https://b1.example", parent: homeB, folder: folder, divider: divider1)
      try tab(sharedPage, in: home, 3, "https://shared.example", isShared: true, sender: UUID())
      try tab(workA, in: work, 0, "https://work.example", side: true)
      try tab(secretA, in: secret, 0, "https://secret.example")

      // `JSONEncoder()` with its default dates (seconds since 2001), as `encodeProfiles` and the others wrote them.
      let state: [(String, String?)] = [
        ("currentWorkspaceId", work.uuidString),
        ("didSeedDefaultWorkspace", "1"),
        ("sigmaOSImport.sourceStoreUUID", "store-1"),
        ("globalPinnedExtensionIds", #"["ext.g"]"#),
        ("profiles", """
          [{"id":"\(BrowserProfile.personalID.uuidString)","name":"Me","color":"teal","createdAt":0,"sites":[]},\
          {"id":"\(workProfile.uuidString)","name":"Work","color":"orange","createdAt":\(t),"sites":["jira.example"]}]
          """),
        ("defaultProfileId", workProfile.uuidString),
        ("deletedProfileIds", #"["\#(goneProfile.uuidString)"]"#),
        ("applets", """
          [{"id":"\(applet1.uuidString)","url":"https://linear.app","title":"Linear","createdAt":\(t),"locked":true,\
          "lockedURL":"https://linear.app/team","senderId":"\(UUID().uuidString)","receiveTime":\(t)},\
          {"id":"\(applet2.uuidString)","url":"https://mail.example","title":"Mail","createdAt":\(t),"scope":"\(workProfile.uuidString)",\
          "originWorkspaceId":"\(work.uuidString)","originPreviousTabId":"\(workA.uuidString)"},\
          {"id":"\(applet3.uuidString)","url":"https://cal.example","title":"Cal","createdAt":\(t)},\
          {"id":"\(oldFavorite.uuidString)","url":"https://gone.example","title":"Gone","createdAt":\(t),"scope":"\(goneProfile.uuidString)"}]
          """),
        ("linkRules", """
          [{"id":"\(rule1.uuidString)","match":"exactly","text":"github.com/org","workspaceID":"\(work.uuidString)"},\
          {"text":"Figma.com","workspaceID":"\(home.uuidString)"},\
          {"id":"\(rule2.uuidString)","match":"contains","text":"notion.so","workspaceID":"\(home.uuidString)"}]
          """),
        ("linkPreviewMode", "withoutRule"),
      ]
      for (key, value) in state { try db.execute(sql: "INSERT INTO appState (key, value) VALUES (?, ?)", arguments: [key, value]) }

      // Site settings as numbers: pop-outs inverted (0 was on), ad block 1 on; Quick Search's open-in value.
      let sites: [[DatabaseValueConvertible?]] = [
        [UUID().uuidString, nil, 2, 2, 2, 2, 1, 1, 0, 1.0, nil, "sharedWithMe"],
        [UUID().uuidString, "www.github.com", 1, 0, nil, 3, nil, 0, 1, 1.25, nil, nil],
        [UUID().uuidString, "github.com", 0, nil, nil, nil, nil, nil, nil, nil, nil, nil],
        [UUID().uuidString, "news.example", nil, nil, nil, nil, nil, nil, nil, nil, "Safari", "quickSearch"],
      ]
      for row in sites {
        try db.execute(sql: """
          INSERT INTO pagePreference (id, host, camera, microphone, location, notifications, autoPlay, adBlock, popOuts, zoomFactor,
            userAgent, openIn) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """, arguments: StatementArguments(row))
      }

      try db.execute(sql: "INSERT INTO historyItem (url, title, visitCount, lastVisitAt) VALUES ('https://a.example', 'A', 2, ?)",
                     arguments: [created])
      for _ in 0..<2 {
        try db.execute(sql: "INSERT INTO historyVisit (itemId, visitedAt, title, score) VALUES (1, ?, 'A', 100)", arguments: [created])
      }
    }
    return queue
  }

  func testAnOldSessionComesBackFromItsNewTables() throws {
    let database = try AppDatabase(try oldDatabase())
    let library = try SessionStore.loadLibrary(from: database)

    // Workspaces and pages keep their ids; a shared page is a page, without its sender.
    XCTAssertEqual(library.workspaces.map(\.id), [home, work, separate, secret, Workspace.quickWorkspaceId])
    XCTAssertEqual(library.archivedWorkspaces.map(\.id), [old])
    let h = try XCTUnwrap(library.workspace(withID: home))
    XCTAssertEqual(h.tabs.map(\.id), [homeA, homeB, homeB1, sharedPage])
    XCTAssertEqual(h.primaryTabs.map(\.id), [homeA, homeB, homeB1, sharedPage], "the shared page is a Main page")
    XCTAssertEqual(h.primaryTab?.id, homeB)
    XCTAssertEqual(h.tabs[2].parent?.id, homeB)
    XCTAssertEqual(library.currentWorkspace?.id, work)

    // Folders and dividers from the workspace's JSON.
    let f = try XCTUnwrap(h.folders.first)
    XCTAssertEqual(h.folders.count, 1)
    XCTAssertEqual(f.id, folder)
    XCTAssertEqual(f.name, "Reading")
    XCTAssertEqual(f.icon, "📚")
    XCTAssertTrue(f.isCollapsed)
    XCTAssertEqual(f.dividers.map(\.id), [divider1, divider2])
    XCTAssertEqual(f.dividers[0].name, "Today")
    XCTAssertTrue(f.dividers[1].isCollapsed)
    XCTAssertEqual(h.tabs[1].membership, FolderMembership(folderID: folder, dividerID: divider1))

    // `separateCookies`: on the profile with the workspace's id, named after it (an incognito workspace's too, for when
    // it isn't any more).
    XCTAssertEqual(library.workspace(withID: separate)?.profileID, separate)
    XCTAssertEqual(library.profile(withID: separate)?.name, "Brain dump")
    XCTAssertEqual(library.workspace(withID: secret)?.profileID, secret)

    // Profiles, the deleted one's id, the default.
    XCTAssertEqual(library.profiles.map(\.id), [BrowserProfile.personalID, workProfile, separate, secret])
    XCTAssertEqual(library.profiles.map(\.name), ["Me", "Work", "Brain dump", "Secret"])
    XCTAssertEqual(library.profiles[0].color, .teal)
    XCTAssertEqual(library.profiles[1].createdAt, created)
    XCTAssertEqual(library.deletedProfileIDs, [goneProfile])
    XCTAssertEqual(library.defaultProfileID, workProfile)

    // Favorites in their sets and order; a gone profile's set is dropped.
    XCTAssertEqual(library.favorites(in: .shared).map(\.id), [applet1, applet3])
    XCTAssertEqual(library.favorites(in: .profile(workProfile)).map(\.id), [applet2])
    XCTAssertTrue(library.favorites(in: .profile(goneProfile)).isEmpty)
    let linear = library.favorites(in: .shared)[0]
    XCTAssertTrue(linear.pinned)
    XCTAssertEqual(linear.pinnedURL?.absoluteString, "https://linear.app/team")
    XCTAssertEqual(library.favorites(in: .profile(workProfile))[0].favoriteOrigin?.previousTabID, workA)

    // Rules in order (one without an id gets one, one without a match is "contains"), then a site's "Add to workspace"
    // and the profile's sites as rules (loading adopts them, as before).
    XCTAssertEqual(library.linkRules.map(\.text), ["github.com/org", "Figma.com", "notion.so", "news.example", "jira.example"])
    XCTAssertEqual(library.linkRules.map(\.match), [.exactly, .contains, .contains, .contains, .contains])
    XCTAssertEqual(library.linkRules[0].id, rule1)
    XCTAssertEqual(library.linkRules[3].workspaceID, Workspace.quickWorkspaceId, "Quick Search's open-in value now goes to Junk drawer")
    XCTAssertEqual(library.linkRules[4].workspaceID, work, "the Work profile's site goes to its workspace")
    XCTAssertEqual(library.profile(withID: workProfile)?.sites, [])
    XCTAssertEqual(library.linkPreviewMode, .withoutRule)
    // Earlier builds' pins, read by no build now: moved and left where they are (Dew's pins are in `ExtensionSettings`).
    let kept = try database.writer.read { db in
      (try String.fetchOne(db, sql: "SELECT pinnedExtensionIds FROM workspace WHERE id = ?", arguments: [home.uuidString]),
       try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [SettingKey.globalPinnedExtensionIds]))
    }
    XCTAssertEqual(kept.0, #"["ext.a"]"#)
    XCTAssertEqual(kept.1, #"["ext.g"]"#)

    // Site settings by host, by name; one row per host (the first stored wins).
    let d = library.defaultPagePreference
    XCTAssertEqual(d.camera, .ask)
    XCTAssertEqual(d.autoPlay, .always)
    XCTAssertEqual(d.adBlockSetting, .on)
    XCTAssertEqual(d.popOutSetting, .on, "0 was on")
    XCTAssertEqual(d.openInWorkspace, .junkDrawer)
    XCTAssertEqual(library.pagePreferences.compactMap(\.host).sorted(), ["github.com", "news.example"])
    let github = try XCTUnwrap(library.pagePreference(for: URL(string: "https://github.com")!))
    XCTAssertEqual(github.camera, .always)
    XCTAssertEqual(github.microphone, .deny)
    XCTAssertEqual(github.notifications, .denyWithSound)
    XCTAssertEqual(github.adBlockSetting, .off)
    XCTAssertEqual(github.popOutSetting, .off, "1 was off")
    XCTAssertEqual(github.zoomFactor, 1.25)
    let news = try XCTUnwrap(library.pagePreference(for: URL(string: "https://news.example")!))
    XCTAssertEqual(news.userAgent, "Safari")
    XCTAssertNil(news.openInWorkspace, "now a rule")

    // This Mac's own state stays in appState; the library's JSON is gone from it.
    let keys = try database.writer.read { db in try String.fetchAll(db, sql: "SELECT key FROM appState ORDER BY key") }
    XCTAssertEqual(keys, ["currentWorkspaceId", "didSeedDefaultWorkspace", "sigmaOSImport.sourceStoreUUID"].sorted())
  }

  func testTheOldColumnsAndTableAreGoneAndVisitsHaveTheirOwnIDs() throws {
    let database = try AppDatabase(try oldDatabase())
    try database.writer.read { db in
      XCTAssertFalse(try db.columns(in: "tab").map(\.name).contains { ["isShared", "senderId", "receiveTime"].contains($0) })
      XCTAssertFalse(try db.columns(in: "workspace").map(\.name).contains { ["separateCookies", "folders"].contains($0) })
      XCTAssertFalse(try db.tableExists("pagePreference"))
      let ids = try String.fetchAll(db, sql: "SELECT uuid FROM historyVisit")
      XCTAssertEqual(ids.count, 2)
      XCTAssertEqual(Set(ids).count, 2)
      XCTAssertTrue(ids.allSatisfy { UUID(uuidString: $0) != nil })
      let site = try XCTUnwrap(try SiteRecord.fetchOne(db, key: "github.com"))
      XCTAssertEqual(site.popOuts, "off")
      XCTAssertEqual(site.camera, "always")
      XCTAssertEqual(try SiteRecord.fetchOne(db, key: "")?.popOuts, "on")
      XCTAssertEqual(try SiteRecord.fetchOne(db, key: "news.example")?.openIn, "sharedWithMe", "Quick Search's value")
    }
  }

  /// Loaded, saved and loaded again: the same session, with nothing left to write.
  func testAMigratedSessionSavesAndLoadsTheSame() throws {
    let database = try AppDatabase(try oldDatabase())
    let library = try SessionStore.loadLibrary(from: database)
    let store = SessionStore(database: database, library: library)
    store.flushSynchronously()
    let again = try SessionStore.loadLibrary(from: database)
    XCTAssertTrue(again.changeLog.isEmpty, "nothing more to adopt")
    XCTAssertEqual(again.profiles, library.profiles)
    XCTAssertEqual(again.linkRules, library.linkRules)
    XCTAssertEqual(again.linkRules.map(\.sortKey), again.linkRules.map(\.sortKey).sorted())
    XCTAssertEqual(again.workspaces.map(\.id), library.workspaces.map(\.id))
    XCTAssertEqual(again.workspace(withID: home)?.folders.first?.dividers.map(\.id), [divider1, divider2])
    XCTAssertEqual(again.favorites(in: .shared).map(\.id), [applet1, applet3])
    XCTAssertEqual(again.pagePreferences.compactMap(\.host).sorted(), ["github.com", "news.example"])
  }

  /// Favorites stored before sets existed have no scope: the shared set.
  func testFavoritesWithoutASetAreTheSharedSet() throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v4-page-folders")
    let json = #"[{"id":"A1B2C3D4-0000-4000-8000-0000000000AA","url":"https://linear.app","title":"Linear","createdAt":0}]"#
    try queue.write { db in try db.execute(sql: "INSERT INTO appState (key, value) VALUES ('applets', ?)", arguments: [json]) }
    let loaded = try SessionStore.loadLibrary(from: try AppDatabase(queue))
    XCTAssertEqual(loaded.favorites(in: .shared).map(\.title), ["Linear"])
  }

  /// Unreadable JSON is skipped, as loading skipped it: the rest still moves.
  func testUnreadableJSONIsSkipped() throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v4-page-folders")
    try queue.write { db in
      for key in ["profiles", "applets", "linkRules", "deletedProfileIds", "globalPinnedExtensionIds"] {
        try db.execute(sql: "INSERT INTO appState (key, value) VALUES (?, '{not json')", arguments: [key])
      }
      try db.execute(sql: """
        INSERT INTO workspace (id, sortKey, title, isPrivate, separateCookies, autoClosing, showBadge, createdAt, folders)
        VALUES (?, 0, 'W', 0, 0, 0, 0, ?, '[{"id":"nope"}]')
        """, arguments: [UUID().uuidString, Date()])
    }
    let loaded = try SessionStore.loadLibrary(from: try AppDatabase(queue))
    XCTAssertEqual(loaded.workspaces.map(\.title), ["W"])
    XCTAssertEqual(loaded.profiles.map(\.id), [BrowserProfile.personalID])
    XCTAssertTrue(loaded.allFavorites.isEmpty)
  }
}

/// Each change writes its own row, not the library's other rows (a site setting rewrote every site's before).
@MainActor
final class ItemRowWritesTests: XCTestCase {
  private let library = BrowserLibrary()
  private lazy var ws: Workspace = {
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    _ = library.changeLog.drain()
    return ws
  }()

  private func batch() -> ChangeBatch { SessionStore.batch(for: library.changeLog.drain(), in: library) }

  func testASiteSettingWritesThatSitesRowOnly() {
    _ = ws
    let github = PagePreference(host: "github.com"), news = PagePreference(host: "news.example")
    library.addPagePreference(github)
    library.addPagePreference(news)
    XCTAssertEqual(batch().upsertSites.map(\.host).sorted(), ["github.com", "news.example"])
    github.zoomFactor = 1.5
    let changed = batch()
    XCTAssertEqual(changed.upsertSites.map(\.host), ["github.com"])
    XCTAssertEqual(changed.upsertSites.first?.zoomFactor, 1.5)
    XCTAssertNil(changed.libraryRows)
    library.defaultPagePreference.popOutSetting = .off
    XCTAssertEqual(batch().upsertSites.map(\.host), [SiteRecord.defaultHost])
    library.removePagePreference(news)
    let removed = batch()
    XCTAssertEqual(removed.deleteSiteHosts, ["news.example"])
    XCTAssertTrue(removed.upsertSites.isEmpty)
    let privateRow = github.copy(host: "github.com")
    privateRow.camera = .deny
    XCTAssertTrue(library.changeLog.isEmpty, "a private page's own row is never saved")
  }

  func testAProfileRuleAndSettingEachWriteTheirRow() {
    _ = ws
    let work = BrowserProfile(name: "Work", color: .orange)
    library.addProfile(work)
    let added = batch()
    XCTAssertEqual(added.upsertProfiles.map(\.name), ["Work"])
    XCTAssertEqual(added.upsertProfiles.first?.sortKey, 1)
    var renamed = work
    renamed.name = "Job"
    library.updateProfile(renamed)
    XCTAssertEqual(batch().upsertProfiles.map(\.name), ["Job"])
    library.removeProfile(work.id)
    let gone = batch()
    XCTAssertEqual(gone.deleteProfileIds, [work.id.uuidString])
    XCTAssertEqual(gone.deletedProfiles.map(\.id), [work.id.uuidString])

    let a = library.saveLinkRule(LinkRule(text: "a.example", workspaceID: ws.id))
    let b = library.saveLinkRule(LinkRule(text: "b.example", workspaceID: ws.id))
    XCTAssertLessThan(a.sortKey, b.sortKey)
    _ = batch()
    library.removeLinkRule(id: a.id)
    XCTAssertEqual(batch().deleteLinkRuleIds, [a.id.uuidString])

    library.linkPreviewMode = .never
    let mode = batch()
    XCTAssertEqual(mode.settings.map(\.key), [SettingKey.linkPreviewMode])
    XCTAssertEqual(mode.upsertSites.map(\.host), [SiteRecord.defaultHost], "the default row's pop-outs follow it")
    library.currentWorkspace = Fixture.workspace("Other", in: library)
    XCTAssertEqual(batch().appState.map(\.key), [AppStateKey.currentWorkspaceId])
  }

  func testAFolderAndADividerWriteTheirRowsAndGoWithTheirFolder() {
    _ = ws
    let folder = PageFolder(name: "F")
    ws.insertFolder(folder)
    let divider = PageDivider(name: "D")
    folder.insertDivider(divider, at: 0)
    let made = batch()
    XCTAssertEqual(made.upsertFolders.map(\.name), ["F"])
    XCTAssertEqual(made.upsertDividers.map(\.name), ["D"])
    XCTAssertTrue(made.upsertWorkspaces.isEmpty, "the workspace's row isn't written for its folders")
    divider.name = "Renamed"
    let renamed = batch()
    XCTAssertEqual(renamed.upsertDividers.map(\.name), ["Renamed"])
    XCTAssertTrue(renamed.upsertFolders.isEmpty)
    folder.removeDivider(divider)
    XCTAssertEqual(batch().deleteDividerIds, [divider.id.uuidString])
    ws.removeFolder(folder)
    XCTAssertEqual(batch().deleteFolderIds, [folder.id.uuidString])
  }

  func testFavoritesKeepTheirPlacesInTheirSet() throws {
    _ = ws
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    let tabs = (0..<3).map { BrowserTab(url: URL(string: "https://\($0).example"), title: "\($0)") }
    for tab in tabs { library.insertFavorite(tab, in: .shared) }
    store.flushSynchronously()
    library.moveFavorite(tabs[2], to: 0)
    XCTAssertEqual(library.changeLog.pending.favorites.count, 1, "only the moved one")
    store.flushSynchronously()
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).favorites(in: .shared).map(\.title), ["2", "0", "1"])
  }
}

/// The item tables' edge cases: one row per site in memory, a host that is only "www.", dividers' own
/// places, and rows loading leaves out.
@MainActor
final class ItemRowEdgeTests: XCTestCase {
  func testTwoRowsOfOneSiteInMemoryBecomeOneAndRemovingItLeavesNothingBehind() throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let a = PagePreference(host: "www.github.com"), b = PagePreference(host: "github.com")
    a.camera = .always
    b.camera = .deny
    library.restore(workspaces: [], archived: [], current: nil, pagePreferences: [a, b, PagePreference(host: "www."), PagePreference(host: "")])
    XCTAssertEqual(library.pagePreferences.map(\.host), ["www.github.com"], "the first of a site; none without a usable host")
    let store = SessionStore(database: db, library: library)
    library.changeLog.touchLibrary()
    store.flushSynchronously()
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).pagePreference(for: URL(string: "https://github.com"))?.camera, .always)
    library.removePagePreference(a)
    store.flushSynchronously()
    XCTAssertNil(try SessionStore.loadLibrary(from: db).pagePreference(for: URL(string: "https://github.com")))
  }

  func testAHostThatIsOnlyWwwNeverTakesTheDefaultRowsPlace() throws {
    XCTAssertNil(SiteRecord.key(for: "www."))
    XCTAssertEqual(SiteRecord.key(for: nil), SiteRecord.defaultHost)
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v4-page-folders")
    try queue.write { db in
      try db.execute(sql: "INSERT INTO pagePreference (id, host, camera) VALUES (?, NULL, 2)", arguments: [UUID().uuidString])
      try db.execute(sql: "INSERT INTO pagePreference (id, host, camera) VALUES (?, 'www.', 0)", arguments: [UUID().uuidString])
    }
    let loaded = try SessionStore.loadLibrary(from: try AppDatabase(queue))
    XCTAssertEqual(loaded.defaultPagePreference.camera, .ask, "the default row is the default row's")
    XCTAssertTrue(loaded.pagePreferences.isEmpty)
  }

  func testMovingADividerWritesThatDividerOnly() throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let ws = Fixture.workspace("W", in: library)
    let folder = PageFolder(name: "F")
    ws.insertFolder(folder)
    let d = (0..<4).map { PageDivider(name: "D\($0)") }
    for (i, divider) in d.enumerated() { folder.insertDivider(divider, at: i) }
    let store = SessionStore(database: db, library: library)
    store.flushSynchronously()
    folder.insertDivider(d[3], at: 0)
    XCTAssertEqual(library.changeLog.pending.dividers.count, 1, "the moved one")
    store.flushSynchronously()
    folder.removeDivider(d[1])
    XCTAssertEqual(library.changeLog.pending.dividers.count, 1, "the removed one")
    store.flushSynchronously()
    let loaded = try XCTUnwrap(try SessionStore.loadLibrary(from: db).workspace(withID: ws.id)?.folders.first)
    XCTAssertEqual(loaded.dividers.map(\.name), ["D3", "D0", "D2"])
  }

  func testRemovingAFolderWritesThatFolderOnlyAndTheOrderStays() throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let ws = Fixture.workspace("W", in: library)
    let f = (0..<3).map { PageFolder(name: "F\($0)") }
    for folder in f { ws.insertFolder(folder) }
    let store = SessionStore(database: db, library: library)
    store.flushSynchronously()
    ws.removeFolder(f[0])
    XCTAssertEqual(library.changeLog.pending.folders.count, 1, "the removed one")
    ws.insertFolder(PageFolder(name: "F3"))
    store.flushSynchronously()
    let loaded = try XCTUnwrap(try SessionStore.loadLibrary(from: db).workspace(withID: ws.id))
    XCTAssertEqual(loaded.folders.map(\.name), ["F1", "F2", "F3"])
  }

  func testRowsLoadingLeavesOutAreDeleted() throws {
    let db = try AppDatabase.inMemory()
    let ws = UUID(), gone = UUID()
    try db.writer.write { db in
      try WorkspaceRecord(id: ws.uuidString, sortKey: 0, title: "W", isPrivate: false, autoClosing: false, showBadge: false,
                          createdAt: Date()).insert(db)
      try LinkRuleRecord(id: UUID().uuidString, sortKey: 1, match: "contains", text: "a.example", workspaceId: ws.uuidString).insert(db)
      try LinkRuleRecord(id: UUID().uuidString, sortKey: 2, match: "contains", text: "A.example", workspaceId: ws.uuidString).insert(db)
      try LinkRuleRecord(id: UUID().uuidString, sortKey: 3, match: "contains", text: " ", workspaceId: ws.uuidString).insert(db)
      for i in 0..<(BrowserLibrary.favoriteCeiling + 2) {
        try FavoriteRecord(id: UUID().uuidString, sortKey: Double(i), url: "https://\(i).example", title: "\(i)", createdAt: Date()).insert(db)
      }
      try FavoriteRecord(id: UUID().uuidString, scope: gone.uuidString, url: "https://gone.example", title: "Gone", createdAt: Date()).insert(db)
    }
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(try db.writer.read { try LinkRuleRecord.fetchCount($0) }, 3, "loading only reads")
    try SessionStore.deleteRowsLeftOut(by: loaded, in: db)
    XCTAssertEqual(loaded.linkRules.map(\.text), ["a.example"])
    XCTAssertEqual(loaded.allFavorites.count, BrowserLibrary.favoriteCeiling)
    let left = try db.writer.read { db in (try LinkRuleRecord.fetchCount(db), try FavoriteRecord.fetchCount(db)) }
    XCTAssertEqual(left.0, 1, "the repeated and the empty rule are gone from disk")
    XCTAssertEqual(left.1, BrowserLibrary.favoriteCeiling, "the applets past the ceiling and the gone profile's")
  }

  // More edge-case probes of the item tables.

  /// A favorite id written in lowercase in the old JSON: valid and shown, so kept, with its row's id written as saving
  /// writes it.
  func testALowercaseFavoriteIDFromTheOldJSONSurvivesTwoLaunches() throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v4-page-folders")
    let id = UUID()
    let json = #"[{"id":"\#(id.uuidString.lowercased())","url":"https://linear.app","title":"Linear","createdAt":0}]"#
    try queue.write { db in try db.execute(sql: "INSERT INTO appState (key, value) VALUES ('applets', ?)", arguments: [json]) }
    let database = try AppDatabase(queue)
    let first = try SessionStore.loadLibrary(from: database)
    XCTAssertEqual(first.favorites(in: .shared).map(\.title), ["Linear"], "first launch")
    try SessionStore.deleteRowsLeftOut(by: first, in: database)
    XCTAssertEqual(try SessionStore.loadLibrary(from: database).favorites(in: .shared).map(\.title), ["Linear"], "second launch")
    XCTAssertEqual(try database.writer.read { try String.fetchAll($0, sql: "SELECT id FROM \(FavoriteRecord.databaseTableName)") }, [id.uuidString])
  }

  /// A rule row whose id is lowercase (as a server's uuid column prints it): kept, under the id saving writes, and a
  /// lowercase repeat of a row that's already written that way goes.
  func testALowercaseRuleRowSurvivesAndTakesTheIDSavingWrites() throws {
    let db = try AppDatabase.inMemory()
    let ws = UUID(), lower = UUID(), both = UUID()
    try db.writer.write { db in
      try WorkspaceRecord(id: ws.uuidString, sortKey: 0, title: "W", isPrivate: false, autoClosing: false, showBadge: false,
                          createdAt: Date()).insert(db)
      try LinkRuleRecord(id: lower.uuidString.lowercased(), sortKey: 1, match: "contains", text: "a.example", workspaceId: ws.uuidString).insert(db)
      try LinkRuleRecord(id: both.uuidString, sortKey: 2, match: "contains", text: "b.example", workspaceId: ws.uuidString).insert(db)
      try LinkRuleRecord(id: both.uuidString.lowercased(), sortKey: 3, match: "contains", text: "b.example", workspaceId: ws.uuidString).insert(db)
    }
    let library = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(library.linkRules.map(\.text), ["a.example", "b.example"])
    try SessionStore.deleteRowsLeftOut(by: library, in: db)
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).linkRules.map(\.text), ["a.example", "b.example"], "second load")
    XCTAssertEqual(Set(try db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM linkRule") }), [lower.uuidString, both.uuidString])
  }

  /// When `deleteRowsLeftOut` receives `LibraryRows` from `readLibraryRows`, it skips work only when every row is
  /// already canonical, unique, and kept, and still deletes/canonicalizes rows whenever any row is left out or lowercase.
  func testDeleteRowsLeftOutWithPrefetchedRowsCleansDirtyTablesAndSkipsCleanTables() throws {
    let db = try AppDatabase.inMemory()
    let ws = UUID(), lowerRule = UUID(), extraRule = UUID(), lowerFavorite = UUID(), goneProfile = UUID(), orphanFavorite = UUID()
    try db.writer.write { db in
      try WorkspaceRecord(id: ws.uuidString, sortKey: 0, title: "W", isPrivate: false, autoClosing: false, showBadge: false,
                          createdAt: Date()).insert(db)
      try LinkRuleRecord(id: lowerRule.uuidString.lowercased(), sortKey: 1, match: "contains", text: "a.example", workspaceId: ws.uuidString).insert(db)
      try LinkRuleRecord(id: extraRule.uuidString, sortKey: 2, match: "contains", text: "A.example", workspaceId: ws.uuidString).insert(db)
      try FavoriteRecord(id: lowerFavorite.uuidString.lowercased(), scope: FavoriteScope.shared.storageKey, sortKey: 1,
                       url: "https://linear.app", title: "Linear", createdAt: Date(), pinned: false).insert(db)
      try FavoriteRecord(id: orphanFavorite.uuidString, scope: FavoriteScope.profile(goneProfile).storageKey, sortKey: 1,
                       url: "https://gone.example", title: "Gone", createdAt: Date(), pinned: false).insert(db)
      try AppStateRecord(key: AppStateKey.didMigratePinnedSection, value: "1").insert(db)
    }

    let dirtyRows = try SessionStore.readLibraryRows(from: db)
    XCTAssertEqual(dirtyRows.appStateValue(for: AppStateKey.didMigratePinnedSection), "1")
    XCTAssertNil(dirtyRows.appStateValue(for: AppStateKey.didShelveTags))
    let loaded = try SessionStore.loadLibrary(from: db, rows: dirtyRows)
    try SessionStore.deleteRowsLeftOut(by: loaded, in: db, rows: dirtyRows)
    XCTAssertEqual(try db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM linkRule") }, [lowerRule.uuidString],
                   "prefetched dirty rules still trigger canonicalization and deletion")
    XCTAssertEqual(try db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM \(FavoriteRecord.databaseTableName)") }, [lowerFavorite.uuidString],
                   "prefetched dirty applets still trigger canonicalization and deletion")

    // On the next launch all rows are clean. Prove the clean fast path skips opening a SQLite write transaction by
    // inserting an out-of-band row after `cleanRows` was read: passing `cleanRows` leaves SQLite untouched, while
    // passing `rows: nil` scans SQLite and deletes it.
    let cleanRows = try SessionStore.readLibraryRows(from: db)
    let second = try SessionStore.loadLibrary(from: db, rows: cleanRows)
    let probeRule = UUID()
    try db.writer.write { db in
      try LinkRuleRecord(id: probeRule.uuidString, sortKey: 99, match: "contains", text: "probe.example", workspaceId: ws.uuidString).insert(db)
    }
    try SessionStore.deleteRowsLeftOut(by: second, in: db, rows: cleanRows)
    XCTAssertEqual(Set(try db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM linkRule") }),
                   [lowerRule.uuidString, probeRule.uuidString],
                   "clean prefetched rows must skip the SQLite write transaction completely")
    try SessionStore.deleteRowsLeftOut(by: second, in: db, rows: nil)
    XCTAssertEqual(try db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM linkRule") }, [lowerRule.uuidString],
                   "fallback path without prefetched rows still deletes left-out rows from SQLite")
  }

  /// Dividers whose saved places tie: the places loading gives them are saved, so a move keeps the order shown.
  func testTiedDividerPlacesAreSavedSoAMoveKeepsTheOrderShown() throws {
    let db = try AppDatabase.inMemory()
    let ws = UUID(), folder = UUID()
    let ids = (0..<3).map { _ in UUID() }
    try db.writer.write { db in
      try WorkspaceRecord(id: ws.uuidString, sortKey: 0, title: "W", isPrivate: false, autoClosing: false, showBadge: false,
                          createdAt: Date()).insert(db)
      try FolderRecord(id: folder.uuidString, workspaceId: ws.uuidString, sortKey: 1, name: "F").insert(db)
      for (i, id) in ids.enumerated() { try DividerRecord(id: id.uuidString, folderId: folder.uuidString, sortKey: 1, name: "D\(i)").insert(db) }
    }
    let library = try SessionStore.loadLibrary(from: db)
    let store = SessionStore(database: db, library: library)
    let f = try XCTUnwrap(library.workspace(withID: ws)?.folders.first)
    let last = try XCTUnwrap(f.dividers.last)
    f.insertDivider(last, at: 1)
    let shown = f.dividers.map(\.name)
    store.flushSynchronously()
    let again = try XCTUnwrap(try SessionStore.loadLibrary(from: db).workspace(withID: ws)?.folders.first)
    XCTAssertEqual(again.dividers.map(\.name), shown)
  }

  /// A drag (`FolderLayout.normalize` → `setDividerOrder`) of the last divider to the front writes that divider only.
  func testADividerDraggedToTheFrontWritesThatDividerOnly() throws {
    let library = BrowserLibrary()
    let ws = Fixture.workspace("W", in: library)
    let folder = PageFolder(name: "F")
    ws.insertFolder(folder)
    let d = (0..<4).map { PageDivider(name: "D\($0)") }
    for (i, divider) in d.enumerated() { folder.insertDivider(divider, at: i) }
    _ = library.changeLog.drain()
    folder.setDividerOrder([d[3], d[0], d[1], d[2]])
    XCTAssertEqual(library.changeLog.pending.dividers.count, 1, "the moved one")
    XCTAssertEqual(folder.dividers.map(\.name), ["D3", "D0", "D1", "D2"])
    XCTAssertTrue(zip(folder.dividers, folder.dividers.dropFirst()).allSatisfy { $0.sortKey < $1.sortKey })
  }

  func testRekeyedChangesTheFewestKeys() {
    XCTAssertEqual(SortKey.rekeyed([1, 2, 3]), [:])
    XCTAssertEqual(SortKey.rekeyed([4, 1, 2, 3]), [0: 1 - SortKey.step])
    XCTAssertEqual(SortKey.rekeyed([1, 1, 1]), [1: 1 + SortKey.step, 2: 1 + 2 * SortKey.step])
    XCTAssertEqual(SortKey.rekeyed([1, 3, 2, 4])?.count, 1)

    // Batch interpolation across wide gaps handles 100+ items without exhausting precision.
    let bounded = SortKey.between(count: 100, lower: 0, upper: SortKey.step)
    XCTAssertEqual(bounded?.count, 100)
    if let bounded {
      XCTAssertTrue(bounded.first! > 0 && bounded.last! < SortKey.step)
      XCTAssertTrue(zip(bounded, bounded.dropFirst()).allSatisfy { $0 < $1 })
    }
    XCTAssertNil(SortKey.between(count: 100, lower: 0, upper: 1e-12))

    // Large moved prefix (100 items) before 200 in-order items rekeys only the 100 moved items.
    let keys = (200..<300).map { Double($0) * SortKey.step } + (0..<200).map { Double($0) * SortKey.step }
    let updates = SortKey.rekeyed(keys)
    XCTAssertEqual(updates?.count, 100)
    if let updates {
      var applied = keys
      for (i, k) in updates { applied[i] = k }
      XCTAssertTrue(zip(applied, applied.dropFirst()).allSatisfy { $0 < $1 })
    }
  }

  /// Two Macs that imported the same history number its visits the same (the migration, and a visit recorded later);
  /// visits of one url at the same millisecond still get ids of their own.
  func testVisitIDsComeFromTheirURLAndTimeOnEveryMac() throws {
    let time = Date(timeIntervalSince1970: 1_700_000_000.123)
    func mac() throws -> AppDatabase {
      let queue = try DatabaseQueue()
      try AppDatabase.migrator.migrate(queue, upTo: "v4-page-folders")
      try queue.write { db in
        try db.execute(sql: "INSERT INTO historyItem (url, visitCountScore, visitCount) VALUES ('https://a.example/', 1, 2)")
        for _ in 0..<2 {
          try db.execute(sql: "INSERT INTO historyVisit (itemId, visitedAt, score) VALUES (1, ?, 1)", arguments: [time])
        }
      }
      return try AppDatabase(queue)
    }
    let ids = try [mac(), mac()].map { db in try db.writer.read { try String.fetchAll($0, sql: "SELECT uuid FROM historyVisit ORDER BY id") } }
    XCTAssertEqual(ids[0], ids[1])
    XCTAssertEqual(Set(ids[0]).count, 2)
    XCTAssertEqual(ids[0][0], HistoryVisitRecord.syncID(url: "https://a.example/", visitedAt: time))

    let db = try AppDatabase.inMemory()
    let later = Date(timeIntervalSince1970: 1_700_000_100)
    let uuid = try db.writer.write { db -> String in
      try db.execute(sql: "INSERT INTO historyItem (url, visitCountScore, visitCount) VALUES ('https://b.example/', 1, 1)")
      var visit = HistoryVisitRecord(id: nil, itemId: db.lastInsertedRowID, visitedAt: later, title: nil, score: 1, workspaceId: nil, tabId: nil)
      try visit.insert(db)
      return visit.uuid
    }
    XCTAssertEqual(uuid, HistoryVisitRecord.syncID(url: "https://b.example/", visitedAt: later))
  }
}
