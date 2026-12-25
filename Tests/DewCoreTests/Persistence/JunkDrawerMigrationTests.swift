import GRDB
import XCTest
@testable import DewCore

/// Only an incognito workspace closes when emptied: a row saved with the flag on and not incognito (a quick workspace an
/// earlier build saved) loads as an ordinary workspace with all it had. The inboxes earlier builds kept as Dew's own, Junk
/// drawer and External links, become one ordinary workspace at load (`SessionStore.adoptFormerInboxes`).
@MainActor
final class JunkDrawerMigrationTests: XCTestCase {
  private var db: AppDatabase!
  private let home = UUID(), trip = UUID(), secret = UUID()
  private let tripPage = UUID(), tripSub = UUID(), tripSide = UUID(), filed = UUID()
  private let folder = UUID()

  override func setUp() async throws {
    db = try AppDatabase.inMemory()
    // (Locals: the write runs off the main actor.)
    let (home, trip, secret) = (self.home, self.trip, self.secret)
    let (tripPage, tripSub, tripSide, filed, folder) = (self.tripPage, self.tripSub, self.tripSide, self.filed, self.folder)
    try await db.writer.write { db in
      func workspace(_ id: UUID, _ title: String, sortKey: Double, private isPrivate: Bool = false, autoClosing: Bool,
                     archived: Date? = nil, primary: UUID? = nil) throws {
        try WorkspaceRecord(id: id.uuidString, sortKey: sortKey, title: title, icon: "🧳", iconURL: nil, isPrivate: isPrivate,
                            autoClosing: autoClosing, archivedAt: archived, showBadge: false, primaryTabId: primary?.uuidString,
                            secondaryTabId: nil, createdAt: Date()).insert(db)
      }
      func tab(_ id: UUID, in workspace: UUID, _ url: String, sortKey: Double, parent: UUID? = nil, side: Bool = false,
               pinned: Bool = false, folder: UUID? = nil) throws {
        try TabRecord(id: id.uuidString, workspaceId: workspace.uuidString, sortKey: sortKey, parentId: parent?.uuidString, url: url,
                      title: nil, overriddenTitle: nil, faviconURL: nil, displayInSideView: side, pinned: pinned,
                      pinnedURL: pinned ? url : nil, collapseChildren: false, lastAccessed: nil, createdAt: Date(),
                      dewAgentReport: nil, folderId: folder?.uuidString).insert(db)
      }
      try workspace(home, "Home", sortKey: 0, autoClosing: false)
      // Saved with the flag on: a pinned page with a subpage, a page in a folder, a Side page, another page.
      try workspace(trip, "Rebel Rhythm", sortKey: 1, autoClosing: true, primary: tripPage)
      try FolderRecord(id: folder.uuidString, workspaceId: trip.uuidString, sortKey: 1, name: "Lisbon").insert(db)
      try tab(tripPage, in: trip, "https://lisbon.example/hotel", sortKey: 0, pinned: true)
      try tab(tripSub, in: trip, "https://lisbon.example/hotel/rooms", sortKey: 1, parent: tripPage)
      try tab(filed, in: trip, "https://lisbon.example/tram", sortKey: 2, folder: folder)
      try tab(tripSide, in: trip, "https://lisbon.example/map", sortKey: 3, side: true)
      try tab(UUID(), in: trip, "https://lisbon.example/later", sortKey: 4)
      // Incognito, closing when emptied, as ⇧W makes it.
      try workspace(secret, "Quiet Quokka", sortKey: 5, private: true, autoClosing: true)
      try tab(UUID(), in: secret, "https://secret.example", sortKey: 0)
    }
  }

  func testAFlaggedWorkspaceLoadsAsAnOrdinaryOneWithEverythingItHad() throws {
    let library = try SessionStore.loadLibrary(from: db)
    let ws = try XCTUnwrap(library.workspace(withID: trip))
    XCTAssertFalse(ws.closesWhenEmpty)
    XCTAssertFalse(ws.isSpecial)
    XCTAssertEqual(ws.title, "Rebel Rhythm", "its name and place stay")
    XCTAssertEqual(ws.tabs.count, 5)
    XCTAssertEqual(ws.folders.map(\.name), ["Lisbon"])
    XCTAssertEqual(ws.tabs.first { $0.id == filed }?.folderID, folder)
    let hotel = try XCTUnwrap(ws.tabs.first { $0.id == tripPage })
    XCTAssertTrue(hotel.pinned, "locks stay")
    XCTAssertEqual(ws.tabs.first { $0.id == tripSub }?.parent?.id, tripPage)
    XCTAssertEqual(ws.tabs.first { $0.id == tripSide }?.displayInSideView, true)
    XCTAssertTrue(ws.primaryTab?.id == tripPage)
  }

  func testAnIncognitoWorkspaceStillClosesWhenEmptied() throws {
    let library = try SessionStore.loadLibrary(from: db)
    let ws = try XCTUnwrap(library.workspace(withID: secret))
    XCTAssertTrue(ws.isPrivate && ws.closesWhenEmpty)
  }

  // MARK: Junk drawer

  private func save(_ library: BrowserLibrary, to database: AppDatabase) {
    XCTAssertTrue(SessionStore(database: database, library: library).flushSynchronously())
  }

  private func makeActions(_ library: BrowserLibrary) -> BrowserActions {
    BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("junk-"))!),
                   effects: RecordingEffects())
  }

  private func formerInboxes(_ library: BrowserLibrary) -> [Workspace] {
    (library.workspaces + library.archivedWorkspaces).filter(\.isFormerInbox)
  }

  /// Dew's own Junk drawer, saved by an earlier build, is an ordinary workspace after the person's others, with its pages,
  /// folders and panes, shown when it was shown. From then on it's theirs: renamed it stays renamed, deleted it stays gone.
  func testASavedJunkDrawerBecomesAnOrdinaryWorkspaceWithAllItHad() throws {
    for wasShown in [true, false] {
      let why = wasShown ? "shown" : "in the background"
      let database = try AppDatabase.inMemory()
      let saved = BrowserLibrary()
      // Before the person's: its saved place was Dew's to choose.
      let old = Fixture.workspace("Junk drawer", in: saved, id: Workspace.formerJunkDrawerID)
      let home = Fixture.workspace("Home", in: saved)
      saved.ensureAgents()
      let main = Fixture.tab("https://junk.example/main", in: old)
      let child = Fixture.tab("https://junk.example/child", in: old, parent: main)
      let filed = Fixture.tab("https://junk.example/filed", in: old)
      let side = Fixture.tab("https://junk.example/side", in: old)
      side.displayInSideView = true
      let folder = PageFolder(name: "Later")
      old.insertFolder(folder)
      filed.setMembership(FolderMembership(folderID: folder.id))
      old.primaryTab = main
      old.secondaryTab = side
      saved.currentWorkspace = wasShown ? old : home
      save(saved, to: database)

      let first = try SessionStore.loadLibrary(from: database)
      XCTAssertEqual(first.workspaces.map(\.id), [home.id, Workspace.junkDrawerID, Workspace.agentsWorkspaceId], why)
      XCTAssertTrue(first.adoptedJunkDrawer, "\(why): its keys come along (WorkspaceCommands.keepJunkDrawersKeys)")
      let junk = try XCTUnwrap(first.workspace(withID: Workspace.junkDrawerID), why)
      XCTAssertFalse(junk.isBuiltIn, why)
      XCTAssertEqual(junk.title, Workspace.junkDrawerTitle, why)
      XCTAssertEqual(junk.tabs.map(\.id), [main.id, child.id, filed.id, side.id], why)
      XCTAssertEqual(junk.tabs.first { $0.id == child.id }?.parent?.id, main.id, why)
      XCTAssertEqual(junk.folders.map(\.id), [folder.id], why)
      XCTAssertEqual(junk.tabs.first { $0.id == filed.id }?.folderID, folder.id, why)
      XCTAssertEqual(junk.primaryTab?.id, main.id, why)
      XCTAssertEqual(junk.secondaryTab?.id, side.id, why)
      XCTAssertEqual(first.currentWorkspace?.id, wasShown ? junk.id : home.id, why)
      XCTAssertEqual(first.savedWindowWorkspaceID(Workspace.formerJunkDrawerID), junk.id, "\(why): a window saved on it reopens on it")

      makeActions(first).editWorkspace(junk, title: "Links", icon: "📎")
      save(first, to: database)
      let second = try SessionStore.loadLibrary(from: database)
      let renamed = try XCTUnwrap(second.workspace(withID: Workspace.junkDrawerID), why)
      XCTAssertEqual(renamed.title, "Links", why)
      XCTAssertEqual(renamed.icon, "📎", why)
      XCTAssertEqual(renamed.tabs.map(\.id), junk.tabs.map(\.id), why)
      XCTAssertEqual(formerInboxes(second), [], why)
      XCTAssertFalse(second.adoptedJunkDrawer, "\(why): once")

      makeActions(second).deleteWorkspace(renamed, undoable: false)
      save(second, to: database)
      let third = try SessionStore.loadLibrary(from: database)
      XCTAssertEqual(third.workspaces.map(\.id), [home.id, Workspace.agentsWorkspaceId], "\(why): deleted, it stays gone")
      XCTAssertNil(third.tab(withID: main.id), why)
    }
  }

  /// An empty Junk drawer is kept too; one is made for External links' pages alone; and for a library with neither,
  /// nothing is.
  func testAnEmptyJunkDrawerIsKeptAndNoneIsMadeWithoutOne() throws {
    for (name, ids, expected, adopts) in [("neither", [], [], false), ("an empty Junk drawer", [Workspace.formerJunkDrawerID], [Workspace.junkDrawerID], true),
                                          ("External links alone", [Workspace.externalLinksID], [Workspace.junkDrawerID], false)]
      as [(String, [UUID], [UUID], Bool)] {
      let database = try AppDatabase.inMemory()
      let saved = BrowserLibrary()
      let home = Fixture.workspace("Home", in: saved)
      for id in ids { Fixture.workspace("Inbox", in: saved, id: id) }
      saved.currentWorkspace = home
      save(saved, to: database)
      let library = try SessionStore.loadLibrary(from: database)
      XCTAssertEqual(library.workspaces.map(\.id), [home.id] + expected, name)
      XCTAssertEqual(library.adoptedJunkDrawer, adopts, name)
    }
  }

  /// One archived since (on another Mac) comes back for the pages that go into it, and stays archived when there are none.
  func testAnArchivedOneComesBackOnlyForPages() {
    for hasPage in [true, false] {
      let library = BrowserLibrary()
      let home = Fixture.workspace("Home", in: library)
      let now = Workspace(id: Workspace.junkDrawerID, title: "Links")
      library.addToArchivedWorkspaces(now)
      now.archivedTimestamp = Date()
      let old = Fixture.workspace("Junk drawer", in: library, id: Workspace.formerJunkDrawerID)
      if hasPage { Fixture.tab("https://a.example", in: old) }
      library.currentWorkspace = old
      SessionStore.adoptFormerInboxes(in: library)
      XCTAssertEqual(library.workspaces, hasPage ? [home, now] : [home])
      XCTAssertEqual(library.archivedWorkspaces, hasPage ? [] : [now])
      XCTAssertEqual(now.archivedTimestamp == nil, hasPage)
      XCTAssertEqual(now.tabs.count, hasPage ? 1 : 0)
      XCTAssertEqual(library.currentWorkspace, hasPage ? now : home)
    }
  }

  /// A waypoint an earlier build saved with either inbox's id still sends its links to the workspace they are now.
  func testSavedWaypointsNamingAFormerInboxComeAlong() throws {
    let database = try AppDatabase.inMemory()
    let saved = BrowserLibrary()
    Fixture.workspace("Home", in: saved)
    Fixture.workspace("Junk drawer", in: saved, id: Workspace.formerJunkDrawerID)
    save(saved, to: database)
    try database.writer.write { db in
      for (n, id) in [Workspace.formerJunkDrawerID, Workspace.externalLinksID].enumerated() {
        try LinkRuleRecord(id: UUID().uuidString, sortKey: Double(n), match: "contains", text: "site\(n).example",
                           workspaceId: id.uuidString).insert(db)
      }
    }
    let library = try SessionStore.loadLibrary(from: database)
    XCTAssertEqual(library.linkRules.map(\.text), ["site0.example", "site1.example"])
    XCTAssertEqual(library.linkRules.map(\.workspaceID), [Workspace.junkDrawerID, Workspace.junkDrawerID])
    XCTAssertEqual(library.linkRule(for: URL(string: "https://site0.example/a"))?.workspace.id, Workspace.junkDrawerID)
  }

  // MARK: External links

  // Save the workspace graph an earlier build could leave behind.
  private func saveExternalLinks(to database: AppDatabase, archived: Bool = false, isPrivate: Bool = false,
                                 isCurrent: Bool = true, savedSide: Bool = true)
    -> (home: Workspace, junk: Workspace, legacy: Workspace, main: BrowserTab, child: BrowserTab, side: BrowserTab,
               fresh: BrowserTab) {
    let library = BrowserLibrary()
    let home = Fixture.workspace("Home", in: library)
    let junk = Fixture.workspace("Junk drawer", in: library, id: Workspace.formerJunkDrawerID)
    let junkMain = Fixture.tab("https://junk.example/main", in: junk)
    let junkSide = Fixture.tab("https://junk.example/side", in: junk)
    junkSide.displayInSideView = true
    junkSide.attachedToID = junkMain.id
    junk.primaryTab = junkMain
    junk.secondaryTab = junkSide

    let legacy = Workspace(id: Workspace.externalLinksID, title: "External links")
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
    return (home, junk, legacy, main, child, side, fresh)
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
      let junk = try XCTUnwrap(first.workspace(withID: Workspace.junkDrawerID), example.name)
      let ids = [old.main.id, old.child.id, old.side.id] + old.junk.tabs.map(\.id)
      let currentID = example.current ? junk.id : old.home.id
      let primaryID = example.current ? old.main.id : old.junk.primaryTab?.id
      let secondaryID = example.current ? old.legacy.secondaryTab?.id : old.junk.secondaryTab?.id
      XCTAssertEqual(junk.tabs.map(\.id), ids, example.name)
      XCTAssertFalse(first.allTabs.contains { $0.id == old.fresh.id }, example.name)
      XCTAssertEqual(first.currentWorkspace?.id, currentID, example.name)
      XCTAssertEqual(junk.primaryTab?.id, primaryID, example.name)
      XCTAssertEqual(junk.secondaryTab?.id, secondaryID, example.name)
      let main = try XCTUnwrap(junk.tabs.first { $0.id == old.main.id }, example.name)
      XCTAssertEqual(junk.tabs.first { $0.id == old.child.id }?.parent?.id, main.id, example.name)
      XCTAssertEqual(junk.attachedSide(of: main)?.id, old.side.id, example.name)
      XCTAssertTrue(main.pinned, "\(example.name): pinned pages stay pinned")
      XCTAssertEqual(main.pinnedURL, main.url, example.name)
      XCTAssertNil(main.membership, example.name)
      XCTAssertEqual(formerInboxes(first), [], example.name)
      XCTAssertNil(first.legacyExternalLinksPrivateID, example.name)
      XCTAssertEqual(first.savedWindowWorkspaceID(old.legacy.id), junk.id, example.name)

      XCTAssertTrue(SessionStore(database: database, library: first).flushSynchronously(), example.name)
      let removed = try database.writer.read { db in
        try [Workspace.externalLinksID, Workspace.formerJunkDrawerID].allSatisfy { try WorkspaceRecord.fetchOne(db, key: $0.uuidString) == nil }
      }
      XCTAssertTrue(removed, example.name)
      let second = try SessionStore.loadLibrary(from: database)
      let reloaded = try XCTUnwrap(second.workspace(withID: junk.id), example.name)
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
      XCTAssertNotEqual(id, Workspace.junkDrawerID)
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
        XCTAssertEqual(library.workspace(withID: Workspace.junkDrawerID)?.tabs.map(\.id), old.junk.tabs.map(\.id))
        XCTAssertEqual(formerInboxes(library), [])
        XCTAssertEqual(library.currentWorkspace?.id, archived ? old.home.id : id)
        XCTAssertEqual(library.legacyExternalLinksPrivateID, id)
        XCTAssertEqual(library.savedWindowWorkspaceID(old.legacy.id), id)
      }
      XCTAssertTrue(second.changeLog.isEmpty)
    }
  }
}

private extension Date {
  /// Whole seconds: what a round trip through the database keeps.
  var rounded: Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded()) }
}
