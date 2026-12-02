import GRDB
import XCTest
@testable import DewCore

/// Quick workspaces saved before Quick was one inbox (`SessionStore.settleLegacyQuickWorkspaces`):
/// each loads as an ordinary workspace with all it had; only the "+" a window was left on (open, nothing but New Pages,
/// no folder, nothing naming it) goes. An incognito one still closes when emptied. Saving writes the flag back as false,
/// so a second load changes nothing more.
@MainActor
final class QuickMigrationTests: XCTestCase {
  private var db: AppDatabase!
  private let home = UUID(), trip = UUID(), plus = UUID(), named = UUID(), oldArchived = UUID(), secret = UUID(), reported = UUID()
  private let tripPage = UUID(), tripSub = UUID(), tripSide = UUID(), filed = UUID(), plusPage = UUID()
  private let folder = UUID()

  override func setUp() async throws {
    db = try AppDatabase.inMemory()
    // A Dew Agent report as saved; a build without Dew Agent keeps it as it is (`TabLiveState.keptReportJSON`).
    let report = #"{"style":"summary","title":"pie","emoji":"✨"}"#
    let reported = self.reported
    // (Locals: the write runs off the main actor.)
    let (home, trip, plus, named, oldArchived, secret) = (self.home, self.trip, self.plus, self.named, self.oldArchived, self.secret)
    let (tripPage, tripSub, tripSide, filed, plusPage, folder) = (self.tripPage, self.tripSub, self.tripSide, self.filed,
                                                                 self.plusPage, self.folder)
    try await db.writer.write { db in
      func workspace(_ id: UUID, _ title: String, sortKey: Double, private isPrivate: Bool = false, autoClosing: Bool,
                     archived: Date? = nil, primary: UUID? = nil) throws {
        try WorkspaceRecord(id: id.uuidString, sortKey: sortKey, title: title, icon: "🧳", iconURL: nil, isPrivate: isPrivate,
                            autoClosing: autoClosing, archivedAt: archived, showBadge: false, pinnedExtensionIds: nil,
                            activeExtensionIds: nil, primaryTabId: primary?.uuidString, secondaryTabId: nil, createdAt: Date()).insert(db)
      }
      func tab(_ id: UUID, in workspace: UUID, _ url: String, sortKey: Double, parent: UUID? = nil, side: Bool = false,
               pinned: Bool = false, folder: UUID? = nil, dewAgentReport: String? = nil) throws {
        try TabRecord(id: id.uuidString, workspaceId: workspace.uuidString, sortKey: sortKey, parentId: parent?.uuidString, url: url,
                      title: nil, overriddenTitle: nil, faviconURL: nil, displayInSideView: side, pinned: pinned,
                      pinnedURL: pinned ? url : nil, collapseChildren: false, lastAccessed: nil, createdAt: Date(),
                      dewAgentReport: dewAgentReport, folderId: folder?.uuidString).insert(db)
      }
      try workspace(home, "Home", sortKey: 0, autoClosing: false)
      // A quick workspace that was used: a pinned page with a subpage, a page in a folder, a Side page, another page.
      try workspace(trip, "Rebel Rhythm", sortKey: 1, autoClosing: true, primary: tripPage)
      try FolderRecord(id: folder.uuidString, workspaceId: trip.uuidString, sortKey: 1, name: "Lisbon").insert(db)
      try tab(tripPage, in: trip, "https://lisbon.example/hotel", sortKey: 0, pinned: true)
      try tab(tripSub, in: trip, "https://lisbon.example/hotel/rooms", sortKey: 1, parent: tripPage)
      try tab(filed, in: trip, "https://lisbon.example/tram", sortKey: 2, folder: folder)
      try tab(tripSide, in: trip, "https://lisbon.example/map", sortKey: 3, side: true)
      try tab(UUID(), in: trip, "https://lisbon.example/later", sortKey: 4)
      // The "+" a window was left on: open, one New Page, nothing naming it.
      try workspace(plus, "Ninja Notes", sortKey: 2, autoClosing: true)
      try tab(plusPage, in: plus, BrowserTab.newPageURLPrefix, sortKey: 0)
      // The same, but a link rule sends links there: kept.
      try workspace(named, "Figma Fiesta", sortKey: 3, autoClosing: true)
      try tab(UUID(), in: named, BrowserTab.newPageURLPrefix, sortKey: 0)
      try LinkRuleRecord(id: UUID().uuidString, sortKey: 0, match: LinkRule.Match.contains.rawValue, text: "figma.com",
                         workspaceId: named.uuidString).insert(db)
      // Archived with only a New Page: kept (only an open one is the "+").
      try workspace(oldArchived, "Old Quick", sortKey: 4, autoClosing: true, archived: Date(timeIntervalSince1970: 1_000))
      try tab(UUID(), in: oldArchived, BrowserTab.newPageURLPrefix, sortKey: 0)
      // A New Page holding a Dew Agent report Dew Agent wrote there: kept.
      try workspace(reported, "Pie Party", sortKey: 4.5, autoClosing: true)
      try tab(UUID(), in: reported, BrowserTab.newPageURLPrefix, sortKey: 0, dewAgentReport: report)
      // Incognito, closing when emptied, as ⇧W makes it.
      try workspace(secret, "Quiet Quokka", sortKey: 5, private: true, autoClosing: true)
      try tab(UUID(), in: secret, "https://secret.example", sortKey: 0)
      // The window was on the "+".
      try AppStateRecord(key: AppStateKey.currentWorkspaceId, value: plus.uuidString).upsert(db)
    }
  }

  private func autoClosing(_ id: UUID) throws -> Bool? {
    try db.writer.read { try Bool.fetchOne($0, sql: "SELECT autoClosing FROM workspace WHERE id = ?", arguments: [id.uuidString]) }
  }

  private func workspaceIDs() throws -> Set<String> {
    Set(try db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM workspace") })
  }

  func testAUsedQuickWorkspaceLoadsAsAnOrdinaryOneWithEverythingItHad() throws {
    let library = try SessionStore.loadLibrary(from: db)
    let ws = try XCTUnwrap(library.workspace(withID: trip))
    XCTAssertFalse(ws.closesWhenEmpty)
    XCTAssertFalse(ws.isSpecial)
    XCTAssertEqual(ws.title, "Rebel Rhythm", "its name and place stay")
    XCTAssertEqual(ws.tabs.count, 5)
    XCTAssertEqual(ws.folders.map(\.name), ["Lisbon"])
    XCTAssertEqual(ws.tabs.first { $0.id == filed }?.folderID, folder)
    let hotel = try XCTUnwrap(ws.tabs.first { $0.id == tripPage })
    XCTAssertTrue(hotel.pinned, "locks stay: it isn't Quick")
    XCTAssertEqual(ws.tabs.first { $0.id == tripSub }?.parent?.id, tripPage)
    XCTAssertEqual(ws.tabs.first { $0.id == tripSide }?.displayInSideView, true)
    XCTAssertTrue(ws.primaryTab?.id == tripPage)
  }

  func testTheUnusedPlusGoesAndTheWindowGoesToAWorkspaceOfThePersons() throws {
    let library = try SessionStore.loadLibrary(from: db)
    XCTAssertNil(library.workspace(withID: plus), "the \"+\" a window was left on goes")
    XCTAssertFalse(library.allTabs.contains { $0.id == plusPage })
    XCTAssertEqual(library.currentWorkspace?.id, home, "its window opens on the person's first workspace")
    XCTAssertNotNil(library.workspace(withID: named), "a rule names it: kept")
    XCTAssertEqual(library.workspace(withID: named)?.closesWhenEmpty, false)
    XCTAssertTrue(library.archivedWorkspaces.contains { $0.id == oldArchived }, "an archived one is kept")
    XCTAssertEqual(library.archivedWorkspaces.first { $0.id == oldArchived }?.closesWhenEmpty, false)
    XCTAssertNotNil(library.workspace(withID: reported), "a New Page with a Dew Agent report in it is used: kept")
    XCTAssertEqual(library.promotedLegacyQuickWorkspaces, 4, "the used one, the named one, the reported one and the archived one")
  }

  func testAnIncognitoWorkspaceStillClosesWhenEmptied() throws {
    let library = try SessionStore.loadLibrary(from: db)
    let ws = try XCTUnwrap(library.workspace(withID: secret))
    XCTAssertTrue(ws.isPrivate && ws.closesWhenEmpty)
  }

  /// Saved once, the rows say what was loaded: the flag false, the "+" and its page gone. Loaded again, nothing more
  /// changes, and nothing is counted as promoted.
  func testSavingWritesItBackAndASecondLoadChangesNothingMore() throws {
    let first = try SessionStore.loadLibrary(from: db)
    let store = SessionStore(database: db, library: first)
    store.flushSynchronously()
    XCTAssertEqual(try autoClosing(trip), false)
    XCTAssertEqual(try autoClosing(named), false)
    XCTAssertEqual(try autoClosing(oldArchived), false)
    XCTAssertEqual(try autoClosing(secret), true, "incognito keeps it")
    XCTAssertFalse(try workspaceIDs().contains(plus.uuidString))
    let pages = try db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM tab") }
    XCTAssertFalse(pages.contains(plusPage.uuidString), "its New Page went with it")

    let second = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(second.workspaces.map(\.id), first.workspaces.map(\.id))
    XCTAssertEqual(Set(second.archivedWorkspaces.map(\.id)), Set(first.archivedWorkspaces.map(\.id)))
    XCTAssertEqual(second.workspace(withID: trip)?.tabs.map(\.id), first.workspace(withID: trip)?.tabs.map(\.id))
    XCTAssertEqual(second.promotedLegacyQuickWorkspaces, 0, "saved as ordinary, not counted again")
  }

  // Save the workspace graph an earlier build could leave behind.
  private func saveExternalLinks(to database: AppDatabase, archived: Bool = false, isPrivate: Bool = false,
                                 isCurrent: Bool = true, savedSide: Bool = true)
    -> (home: Workspace, quick: Workspace, legacy: Workspace, main: BrowserTab, child: BrowserTab, side: BrowserTab,
               fresh: BrowserTab) {
    let library = BrowserLibrary()
    let home = Fixture.workspace("Home", in: library)
    let quick = library.ensureQuick()
    let quickMain = Fixture.tab("https://quick.example/main", in: quick)
    let quickSide = Fixture.tab("https://quick.example/side", in: quick)
    quickSide.displayInSideView = true
    quickSide.attachedToID = quickMain.id
    quick.primaryTab = quickMain
    quick.secondaryTab = quickSide

    let legacy = Workspace(id: Workspace.legacyExternalLinksID, title: "External links")
    legacy.isPrivate = isPrivate
    if archived {
      library.addToArchivedWorkspaces(legacy)
      legacy.archivedTimestamp = Date(timeIntervalSince1970: 1_000)
    } else {
      library.insertIntoWorkspaces(legacy, at: 1)
    }
    let main = Fixture.tab("https://links.example/main", in: legacy)
    let child = Fixture.tab("https://links.example/child", in: legacy, parent: main)
    let side = Fixture.tab("https://links.example/side", in: legacy)
    side.displayInSideView = true
    side.attachedToID = main.id
    let fresh = BrowserTab(url: BrowserTab.newPageURL)
    legacy.addToTabs(fresh)
    if !isPrivate {
      let folder = PageFolder(name: "Links")
      legacy.insertFolder(folder)
      main.setMembership(FolderMembership(folderID: folder.id))
      child.setMembership(main.membership)
      main.pinned = true
      main.pinnedURL = main.url
    }
    legacy.primaryTab = main
    legacy.secondaryTab = savedSide ? side : nil
    library.currentWorkspace = isCurrent ? legacy : home
    XCTAssertTrue(SessionStore(database: database, library: library).flushSynchronously())
    return (home, quick, legacy, main, child, side, fresh)
  }

  func testSavedExternalLinksMergeIntoJunkDrawerOnce() throws {
    let cases = [
      (name: "current", archived: false, current: true, savedSide: true),
      (name: "current without an open Side pane", archived: false, current: true, savedSide: false),
      (name: "open in the background", archived: false, current: false, savedSide: true),
      (name: "archived", archived: true, current: false, savedSide: true),
    ]
    for example in cases {
      let database = try AppDatabase.inMemory()
      let old = saveExternalLinks(to: database, archived: example.archived, isCurrent: example.current, savedSide: example.savedSide)
      let first = try SessionStore.loadLibrary(from: database)
      let quick = try XCTUnwrap(first.workspace(withID: Workspace.quickWorkspaceId), example.name)
      let ids = [old.main.id, old.child.id, old.side.id] + old.quick.tabs.map(\.id)
      let currentID = example.current ? quick.id : old.home.id
      let primaryID = example.current ? old.main.id : old.quick.primaryTab?.id
      let secondaryID = example.current ? old.legacy.secondaryTab?.id : old.quick.secondaryTab?.id
      XCTAssertEqual(quick.tabs.map(\.id), ids, example.name)
      XCTAssertFalse(first.allTabs.contains { $0.id == old.fresh.id }, example.name)
      XCTAssertEqual(first.currentWorkspace?.id, currentID, example.name)
      XCTAssertEqual(quick.primaryTab?.id, primaryID, example.name)
      XCTAssertEqual(quick.secondaryTab?.id, secondaryID, example.name)
      let main = try XCTUnwrap(quick.tabs.first { $0.id == old.main.id }, example.name)
      XCTAssertEqual(quick.tabs.first { $0.id == old.child.id }?.parent?.id, main.id, example.name)
      XCTAssertEqual(quick.attachedSide(of: main)?.id, old.side.id, example.name)
      XCTAssertFalse(main.pinned, example.name)
      XCTAssertNil(main.pinnedURL, example.name)
      XCTAssertNil(main.membership, example.name)
      XCTAssertNil(first.workspace(withID: old.legacy.id), example.name)
      XCTAssertNil(first.legacyExternalLinksPrivateID, example.name)
      XCTAssertEqual(first.savedWindowWorkspaceID(old.legacy.id), quick.id, example.name)

      XCTAssertTrue(SessionStore(database: database, library: first).flushSynchronously(), example.name)
      let removed = try database.writer.read { db in
        try WorkspaceRecord.fetchOne(db, key: Workspace.legacyExternalLinksID.uuidString) == nil
      }
      XCTAssertTrue(removed, example.name)
      let second = try SessionStore.loadLibrary(from: database)
      let reloaded = try XCTUnwrap(second.workspace(withID: quick.id), example.name)
      XCTAssertTrue(second.changeLog.isEmpty, example.name)
      XCTAssertEqual(reloaded.tabs.map(\.id), ids, example.name)
      XCTAssertEqual(second.currentWorkspace?.id, currentID, example.name)
      XCTAssertEqual(reloaded.primaryTab?.id, primaryID, example.name)
      XCTAssertEqual(reloaded.secondaryTab?.id, secondaryID, example.name)
    }
  }

  func testPrivateExternalLinksKeepsItsPagesAndPanesUnderANewID() throws {
    for archived in [false, true] {
      let database = try AppDatabase.inMemory()
      let old = saveExternalLinks(to: database, archived: archived, isPrivate: true, isCurrent: !archived)
      let first = try SessionStore.loadLibrary(from: database)
      let id = try XCTUnwrap(first.legacyExternalLinksPrivateID)
      XCTAssertNotEqual(id, old.legacy.id)
      XCTAssertNotEqual(id, old.quick.id)
      XCTAssertTrue(SessionStore(database: database, library: first).flushSynchronously())
      let second = try SessionStore.loadLibrary(from: database)
      for library in [first, second] {
        let privateWorkspace = try XCTUnwrap(library.workspace(withID: id))
        XCTAssertTrue(privateWorkspace.isPrivate)
        XCTAssertFalse(privateWorkspace.isSpecial)
        XCTAssertEqual(privateWorkspace.archivedTimestamp != nil, archived)
        XCTAssertEqual(privateWorkspace.tabs.map(\.id), old.legacy.tabs.map(\.id))
        XCTAssertTrue(privateWorkspace.tabs.allSatisfy(\.isPrivatePage))
        XCTAssertEqual(privateWorkspace.primaryTab?.id, old.main.id)
        XCTAssertEqual(privateWorkspace.secondaryTab?.id, old.side.id)
        XCTAssertEqual(library.workspace(withID: old.quick.id)?.tabs.map(\.id), old.quick.tabs.map(\.id))
        XCTAssertNil(library.workspace(withID: old.legacy.id))
        XCTAssertEqual(library.currentWorkspace?.id, archived ? old.home.id : id)
        XCTAssertEqual(library.legacyExternalLinksPrivateID, id)
        XCTAssertEqual(library.savedWindowWorkspaceID(old.legacy.id), id)
      }
      XCTAssertTrue(second.changeLog.isEmpty)
    }
  }

  /// SigmaOS's quick workspaces brought in by the import: ordinary workspaces, but the unused "+" no site names.
  func testImportedQuickWorkspacesAreOrdinaryButAnUnusedPlusIsSkipped() throws {
    func workspace(_ title: String, autoClosing: Bool, private isPrivate: Bool = false, url: String) -> LegacyWorkspace {
      LegacyWorkspace(id: UUID(), title: title, icon: "⚡️", iconURL: nil, isPrivate: isPrivate, separateCookies: false,
                      autoClosing: autoClosing, isArchived: false, archivedTimestamp: nil, showBadge: false,
                      pinnedExtensionIDs: [], activeExtensionIDs: [], primaryTabID: nil, secondaryTabID: nil, isSharedWithMe: false,
                      tabs: [LegacyTab(id: UUID(), url: url, title: nil, overriddenTitle: nil, faviconURL: nil, displayInSideView: false,
                                       isShared: false, pinned: false, pinnedURL: nil, collapseChildren: false,
                                       parentID: nil, list: .primary)])
    }
    let used = workspace("Rebel Rhythm", autoClosing: true, url: "https://lisbon.example")
    let unused = workspace("Ninja Notes", autoClosing: true, url: BrowserTab.newPageURLPrefix)
    let named = workspace("Figma Fiesta", autoClosing: true, url: BrowserTab.newPageURLPrefix)
    let secret = workspace("Quiet Quokka", autoClosing: true, private: true, url: "https://secret.example")
    var snapshot = LegacySnapshot(sourceStoreUUID: "STORE-QUICK", userID: nil, currentWorkspaceID: used.id,
                                  workspaces: [used, unused, named, secret], history: [], tags: [], pagePreferences: [],
                                  globalPinnedExtensionIDs: [], globalActiveExtensionIDs: [], stats: LegacyImportStats(), warnings: [])
    snapshot.pagePreferences = [LegacyPagePreference(id: nil, host: "figma.com", camera: nil, microphone: nil, location: nil,
                                                     notifications: nil, autoplay: nil, adBlocker: nil, popOutsEnabled: false,
                                                     zoomFactor: nil, userAgent: nil, openIn: named.id.uuidString)]
    let library = BrowserLibrary()
    _ = try LegacyImportService(library: library, database: try AppDatabase.inMemory()).apply(snapshot)
    XCTAssertEqual(library.workspace(withID: used.id)?.closesWhenEmpty, false, "used: an ordinary workspace")
    XCTAssertNil(library.workspace(withID: unused.id), "the unused \"+\" isn't brought in")
    XCTAssertEqual(library.workspace(withID: named.id)?.closesWhenEmpty, false, "a site opens in it: kept")
    XCTAssertEqual(library.workspace(withID: secret.id)?.closesWhenEmpty, true, "incognito still closes when emptied")
  }
}

private extension Date {
  /// Whole seconds: what a round trip through the database keeps.
  var rounded: Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded()) }
}
