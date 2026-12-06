import GRDB
import XCTest
@testable import DewCore

@MainActor
final class SigmaOSImportServiceTests: XCTestCase {
  private func snapshot() -> SigmaOSSnapshot {
    let parent = UUID(), child = UUID(), side = UUID()
    let ws = SigmaOSWorkspace(id: UUID(), title: "Work", icon: "💼", iconURL: nil, isPrivate: false, separateCookies: true,
                              autoClosing: false, isArchived: false, archivedTimestamp: nil, showBadge: false,
                              pinnedExtensionIDs: ["a", "b", "c", "d"], activeExtensionIDs: [], primaryTabID: child, secondaryTabID: side,
                              isSharedWithMe: false, tabs: [
                              SigmaOSTab(id: parent, url: "https://a.com", title: "A", overriddenTitle: nil, faviconURL: nil,
                                         displayInSideView: false, isShared: false, pinned: true, pinnedURL: "https://a.com",
                                         collapseChildren: false, parentID: nil, list: .primary),
                              SigmaOSTab(id: child, url: "https://a.com/1", title: "A1", overriddenTitle: "Mine", faviconURL: nil,
                                         displayInSideView: false, isShared: false, pinned: false, pinnedURL: nil,
                                         collapseChildren: false, parentID: parent, list: .primary),
                              SigmaOSTab(id: side, url: "https://s.com", title: "S", overriddenTitle: nil, faviconURL: nil,
                                         displayInSideView: true, isShared: false, pinned: false, pinnedURL: nil,
                                         collapseChildren: false, parentID: nil, list: .side)
                             ])
    let archived = SigmaOSWorkspace(id: UUID(), title: "Old", icon: "📦", iconURL: nil, isPrivate: false, separateCookies: false,
                                    autoClosing: false, isArchived: true, archivedTimestamp: Date(timeIntervalSince1970: 100), showBadge: false,
                                    pinnedExtensionIDs: [], activeExtensionIDs: [], primaryTabID: nil, secondaryTabID: nil,
                                    isSharedWithMe: false, tabs: [])
    let history = SigmaOSHistoryItem(id: UUID(), url: "https://a.com", overriddenTitle: nil, faviconURL: nil, visitCountScore: 300,
                                     visitCount: 3, lastVisitTime: Date(), visits: [SigmaOSVisit(time: Date(), title: "A")], tagIDs: [])
    var s = SigmaOSSnapshot(sourceStoreUUID: "STORE-1", userID: nil, currentWorkspaceID: ws.id, workspaces: [ws, archived],
                            history: [history], tags: [], pagePreferences: [], globalPinnedExtensionIDs: [], globalActiveExtensionIDs: [],
                            stats: SigmaOSImportStats(), warnings: [])
    s.pagePreferences = [SigmaOSPagePreference(id: nil, host: "meet.google.com", camera: 1, microphone: 1, location: nil,
                                               notifications: nil, autoplay: nil, adBlocker: nil, popOutsEnabled: false,
                                               zoomFactor: 1.1, userAgent: nil, openIn: nil)]
    return s
  }

  func testImportBuildsGraphAndIsIdempotent() throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let service = SigmaOSImportService(library: library, database: db)
    let s = snapshot()
    let summary = try service.apply(s)
    XCTAssertEqual(summary.workspaces, 1)
    XCTAssertEqual(summary.archivedWorkspaces, 1)
    XCTAssertEqual(summary.tabs, 3)
    XCTAssertEqual(summary.pinnedPages, 1)
    XCTAssertEqual(summary.sidePages, 1)
    XCTAssertEqual(summary.historyItems, 1)
    XCTAssertEqual(summary.pagePreferences, 1)
    let ws = try XCTUnwrap(library.workspaces.first)
    XCTAssertEqual(ws.title, "Work")
    XCTAssertEqual(summary.extensions.workspaces.first { $0.id == ws.id }?.pinned, ["a", "b", "c", "d"],
                   "every pin, none cut (the top bar's puzzle holds a fourth)")
    XCTAssertEqual(ws.persistentProfile, .isolated(id: ws.id.uuidString))
    XCTAssertEqual(ws.tabs.map(\.title), ["A", "A1", "S"])
    XCTAssertEqual(ws.tabs[1].parent?.title, "A")
    XCTAssertEqual(ws.primaryTab?.title, "A1")
    XCTAssertEqual(ws.secondaryTab?.title, "S")
    XCTAssertTrue(ws.tabs[0].pinned)
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertEqual(library.archivedWorkspaces.first?.title, "Old")
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://meet.google.com/x"))?.camera, .always)
    XCTAssertNil(library.pagePreference(for: URL(string: "https://meet.google.com/x"))?.popOutSetting, "a site's mini-window switch isn't brought over")

    let again = try service.apply(s)
    XCTAssertTrue(again.alreadyImported)
    XCTAssertEqual(library.allTabs.count, 3)
  }

  /// A Mac that imported under an earlier build: its marks move to today's keys at a launch, once, so the same store
  /// still says "Already imported" and the logins and passwords aren't read again. A mark already under today's key stays.
  func testEarlierBuildsMarksMoveToTodaysKeysOnce() throws {
    let db = try AppDatabase.inMemory()
    let earlier = standIns(SigmaOSImportService.earlierMarks)
    let values: [(String, String)] = [(try XCTUnwrap(earlier[AppStateKey.sigmaOSImportMarker]), "STORE-1"),
                                      (try XCTUnwrap(earlier[AppStateKey.sigmaOSLoginsMarker]), "1"),
                                      (try XCTUnwrap(earlier[AppStateKey.sigmaOSPasswordsMarker]), "1"), (AppStateKey.sigmaOSLoginsMarker, "kept")]
    try db.writer.write { db in for (key, value) in values { try AppStateRecord(key: key, value: value).upsert(db) } }
    func state() throws -> [String: String?] {
      try db.writer.read { db in Dictionary(uniqueKeysWithValues: try AppStateRecord.fetchAll(db).map { ($0.key, $0.value) }) }
    }

    try SigmaOSImportService.moveEarlierMarks(in: db, appState: state())
    XCTAssertEqual(try state(), [AppStateKey.sigmaOSImportMarker: "STORE-1", AppStateKey.sigmaOSLoginsMarker: "kept",
                                AppStateKey.sigmaOSPasswordsMarker: "1"])
    let library = BrowserLibrary()
    XCTAssertTrue(try SigmaOSImportService(library: library, database: db).apply(snapshot()).alreadyImported)

    // Once: a later launch finds no earlier key and writes nothing; one today's builds wrote since isn't overwritten.
    try db.writer.write { db in try AppStateRecord(key: AppStateKey.sigmaOSImportMarker, value: "STORE-2").upsert(db) }
    try SigmaOSImportService.moveEarlierMarks(in: db, appState: state())
    try SigmaOSImportService.moveEarlierMarks(in: db)
    XCTAssertEqual(try state()[AppStateKey.sigmaOSImportMarker], "STORE-2")
    XCTAssertEqual(try state().count, 3)
  }

  /// SigmaOS's own pages come over as the import maps them: a kept New Page as Dew's `dew://newpage` (its query goes),
  /// any other `sigma://` page not at all (its subpage moves up). An unused quick workspace left with only a New Page
  /// goes, as one with none does.
  func testSigmaOSPagesComeAsDewsNewPageOrNotAtAll() throws {
    let report = UUID(), settings = UUID(), child = UUID(), web = UUID()
    let mapping = SigmaOSTabMapping.map([
      SigmaOSRawTab(pk: 1, id: report, url: "sigma://newpage?id=1", title: "", hasReportData: true),
      SigmaOSRawTab(pk: 2, id: settings, url: "sigma://settings", title: "Settings"),
      SigmaOSRawTab(pk: 3, id: child, url: "https://child.example/", title: "Child", parentPK: 2),
      SigmaOSRawTab(pk: 4, id: web, url: "https://a.com/", title: "A", pinned: true, pinnedURL: "sigma://extensions"),
    ])
    XCTAssertEqual(mapping.skippedUnresolvable, 1)
    let quick = SigmaOSTabMapping.map([SigmaOSRawTab(pk: 5, id: UUID(), url: "sigma://newpage?id=2", title: "", hasReportData: true)])
    func workspace(_ title: String, autoClosing: Bool, tabs: [SigmaOSTab]) -> SigmaOSWorkspace {
      SigmaOSWorkspace(id: UUID(), title: title, icon: nil, iconURL: nil, isPrivate: false, separateCookies: false, autoClosing: autoClosing,
                       isArchived: false, archivedTimestamp: nil, showBadge: false, pinnedExtensionIDs: [], activeExtensionIDs: [],
                       primaryTabID: nil, secondaryTabID: nil, isSharedWithMe: false, tabs: tabs)
    }
    let s = SigmaOSSnapshot(sourceStoreUUID: "STORE-SIGMA", userID: nil, currentWorkspaceID: nil,
                            workspaces: [workspace("Work", autoClosing: false, tabs: mapping.tabs), workspace("+", autoClosing: true, tabs: quick.tabs)],
                            history: [], tags: [], pagePreferences: [], globalPinnedExtensionIDs: [], globalActiveExtensionIDs: [],
                            stats: SigmaOSImportStats(), warnings: [])
    let library = BrowserLibrary()
    let summary = try SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(s)
    XCTAssertEqual(summary.workspaces, 1, "the unused quick workspace with only a New Page goes")
    let ws = try XCTUnwrap(library.workspaces.first { $0.title == "Work" })
    XCTAssertEqual(ws.tabs.map(\.url?.absoluteString), ["dew://newpage", "https://child.example/", "https://a.com/"])
    XCTAssertNil(ws.tabs[1].parent, "its SigmaOS parent didn't come, so it moves up")
    XCTAssertTrue(ws.tabs[2].pinned)
    XCTAssertNil(ws.tabs[2].pinnedURL, "a locked address that's another SigmaOS page is dropped")
    XCTAssertFalse(library.workspaces.contains { $0.title == "+" })
  }

  /// Setup's rows tick SigmaOS's parts apart: history alone brings no workspace, page or site setting, and leaves the
  /// store unmarked, so the workspaces still come with a later import; the counts before match what the merge brings.
  func testPartsBringOnlyWhatIsTickedAndOnlyAllOfItMarksTheStore() throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let service = SigmaOSImportService(library: library, database: db)
    var s = snapshot()
    let tag = SigmaOSTag(id: UUID(), name: "Read", color: "red")
    s.tags = [tag]
    s.history[0].tagIDs = [tag.id]
    let counts = SigmaOSImportCounts(s)
    XCTAssertEqual([counts.workspaces, counts.pages, counts.pinnedPages, counts.sidePages, counts.tags, counts.historyItems],
                   [2, 3, 1, 1, 1, 1])

    let history = try service.apply(s, parts: .history)
    XCTAssertEqual(history.historyItems, 1)
    XCTAssertEqual(history.workspaces + history.tabs + history.pagePreferences + history.shelves, 0)
    XCTAssertTrue(library.workspaces.isEmpty)
    XCTAssertTrue(library.shelves.isEmpty)
    XCTAssertTrue(library.pagePreferences.isEmpty, "no site settings")
    XCTAssertNil(try db.writer.read { db in try AppStateRecord.fetchOne(db, key: AppStateKey.sigmaOSImportMarker) })

    let rest = try service.apply(s, parts: [.workspaces, .tags])
    XCTAssertFalse(rest.alreadyImported)
    XCTAssertEqual([rest.workspaces + rest.archivedWorkspaces, rest.tabs, rest.pinnedPages, rest.sidePages, rest.shelves],
                   [counts.workspaces, counts.pages, counts.pinnedPages, counts.sidePages, counts.tags])
    XCTAssertEqual(rest.historyItems, 0, "history isn't brought twice")
    XCTAssertEqual(library.shelves.map(\.title), ["Read"])

    try service.apply(s)
    XCTAssertTrue(try service.apply(s).alreadyImported, "only a whole import marks the store")

    // A store with no tags, its workspaces and history ticked: the empty kind wasn't ticked (counted none), and the
    // import still brings the store whole, so it's marked.
    var untagged = snapshot()
    untagged.sourceStoreUUID = "NO-TAGS"
    let none = SigmaOSImportCounts(untagged)
    XCTAssertEqual(none.tags, 0)
    let parts = SigmaOSImportService.Parts.forImport(ticked: [.session, .history], counts: none.kinds)
    XCTAssertEqual(parts, .all)
    let fresh = SigmaOSImportService(library: BrowserLibrary(), database: try AppDatabase.inMemory())
    XCTAssertFalse(try fresh.apply(untagged, parts: parts).alreadyImported)
    XCTAssertTrue(try fresh.apply(untagged).alreadyImported, "a whole store marked, its empty kind included")
    XCTAssertEqual(SigmaOSImportService.Parts.forImport(ticked: [.session], counts: [.session: 2, .bookmarks: 0, .history: 3]),
                   [.workspaces, .tags], "history unticked with some: not whole, no marker")
  }

  func testSharedWithMePagesGoToTheTopOfJunkDrawerAndRestoreTheCurrentWorkspace() throws {
    let library = BrowserLibrary()
    let quick = library.ensureQuick()
    var source = snapshot()
    var shared = source.workspaces[0]
    shared.id = SigmaOSWorkspace.sharedWithMeID
    shared.title = "Shared with me"
    shared.isSharedWithMe = true
    source.workspaces = [shared]
    source.currentWorkspaceID = shared.id

    let existing = Fixture.tab("https://existing.example", in: quick)
    quick.primaryTab = existing
    let duplicate = BrowserTab(id: shared.tabs[2].id, url: URL(string: "https://existing.example/side"))
    duplicate.displayInSideView = true
    quick.addToTabs(duplicate)
    quick.secondaryTab = duplicate

    let summary = try SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
    XCTAssertEqual(summary.tabs, 2)
    XCTAssertEqual(quick.tabs.map(\.id), shared.tabs.prefix(2).map(\.id) + [existing.id, duplicate.id])
    XCTAssertEqual(quick.tabs.first { $0.id == shared.tabs[1].id }?.parent?.id, shared.tabs[0].id)
    XCTAssertTrue(quick.primaryTab === existing)
    XCTAssertTrue(quick.secondaryTab === duplicate)
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertNil(library.workspace(withID: shared.id))
  }

  func testPrivateSharedWithMeImportsAndBecomesCurrentUnderANewID() throws {
    let library = BrowserLibrary()
    var source = snapshot()
    var shared = source.workspaces[0]
    shared.id = SigmaOSWorkspace.sharedWithMeID
    shared.title = "Shared with me"
    shared.isSharedWithMe = true
    shared.isPrivate = true
    source.workspaces = [shared]
    source.currentWorkspaceID = shared.id

    try SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
    let imported = try XCTUnwrap(library.currentWorkspace)
    XCTAssertNotEqual(imported.id, shared.id)
    XCTAssertFalse(imported.isSpecial)
    XCTAssertTrue(imported.isPrivate)
    XCTAssertEqual(imported.tabs.map(\.id), shared.tabs.map(\.id))
    XCTAssertTrue(imported.tabs.allSatisfy(\.isPrivatePage))
    XCTAssertEqual(imported.primaryTab?.id, shared.primaryTabID)
    XCTAssertEqual(imported.secondaryTab?.id, shared.secondaryTabID)
    XCTAssertNil(library.workspace(withID: shared.id))
  }

  // MARK: Extension places

  private let onePassword = "aeblfdkhhhdcdjpifhhbdiojplfjncoa", ubol = "ddkjiahejlhfcafbddmgiahcphecmpfh"
  private let grammar = "mock.unpacked.example", notInstalled = "kbfnbcaeplbcioakkpcpgfkobkghlhen"
  private typealias Places = (on: [String], pinned: [String])

  /// A SigmaOS store (`SigmaOSStoreFixture`) with extension places on its UserData (`everywhere`) and workspaces: Work,
  /// Plain (none of its own) and an incognito Shared with me with a page (imported under a new id), read as the import
  /// reads it.
  private func storeWithExtensionPlaces(everywhere: Places, work: Places, shared: Places = ([], [])) throws -> SigmaOSSnapshot {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: UUID(), currentWorkspace: 10, extra: [
      "ZACTIVEEXTENSIONSDATA": .json(everywhere.on), "ZPINNEDEXTENSIONSDATA": .json(everywhere.pinned),
    ])
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "Work", user: 1, order: 1, extra: [
      "ZACTIVEEXTENSIONSDATA": .json(work.on), "ZPINNEDEXTENSIONSDATA": .json(work.pinned),
    ])
    try fixture.addWorkspace(pk: 11, id: sigmaOSTestUUID(11), title: "Plain", user: 1, order: 2)
    try fixture.addWorkspace(pk: 12, id: SigmaOSWorkspace.sharedWithMeID, title: "Shared with me", user: 1, order: 3, extra: [
      "ZISPRIVATE": 1, "ZACTIVEEXTENSIONSDATA": .json(shared.on), "ZPINNEDEXTENSIONSDATA": .json(shared.pinned),
    ])
    try fixture.addTab(pk: 100, id: sigmaOSTestUUID(100), workspace: 12, order: 1, url: "https://shared.example/")
    return try SigmaOSStoreReader(storeURL: fixture.storeURL).read()
  }

  /// SigmaOS's pins show on the workspaces the import made, under the ids they have here (the incognito Shared with me's
  /// new one too). One SigmaOS had on and pinned everywhere, on everywhere here, is pinned everywhere; one off here comes
  /// on only in the imported workspace SigmaOS had it on in; one not installed here goes nowhere.
  func testSigmaOSExtensionPinsShowOnTheImportedWorkspaces() throws {
    let model = ExtensionsModel(controller: MockExtensionsController(), persistence: InMemoryExtensionSettingsPersistence())
    model.move(ubol, to: .disabled, from: nil)
    let library = BrowserLibrary()
    let source = try storeWithExtensionPlaces(everywhere: ([onePassword], [onePassword]), work: ([grammar], [grammar]),
                                              shared: ([ubol, notInstalled], [ubol, notInstalled]))
    let summary = try SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
    XCTAssertTrue(model.takeSigmaOSPlaces(summary.extensions))

    let work = sigmaOSTestUUID(10), plain = sigmaOSTestUUID(11), elsewhere = UUID()
    let shared = try XCTUnwrap(library.workspaces.first(where: \.isPrivate)).id
    XCTAssertNotEqual(shared, SigmaOSWorkspace.sharedWithMeID)
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [onePassword, grammar])
    XCTAssertEqual(model.pinnedExtensions(in: shared).map(\.id), [onePassword, ubol])
    XCTAssertEqual(model.pinnedExtensions(in: plain).map(\.id), [onePassword])
    XCTAssertEqual(model.pinnedExtensions(in: elsewhere).map(\.id), [onePassword])
    XCTAssertEqual(model.settings.workspacePinnedIDs, [work.uuidString: [grammar], shared.uuidString: [ubol]])
    XCTAssertEqual(model.settings.workspaceActiveIDs, [work.uuidString: [grammar], shared.uuidString: [ubol]], "nothing for Grammarly")
    XCTAssertFalse(model.isActive(ubol, in: elsewhere), "off here stays off outside the imported workspace")
    XCTAssertFalse(model.takeSigmaOSPlaces(summary.extensions), "taken again: nothing changes")
  }

  /// The pins already here stay, in their order, and SigmaOS's come after them; nothing is unpinned or moved. One on only
  /// in a workspace here that SigmaOS had on everywhere stays so there and comes on in every imported workspace; one on
  /// everywhere here that SigmaOS pinned in a workspace is pinned everywhere, as Dew's Pin does.
  func testSigmaOSExtensionPinsAddToThePinsAlreadyHere() throws {
    let model = ExtensionsModel(controller: MockExtensionsController(), persistence: InMemoryExtensionSettingsPersistence())
    let home = UUID()
    model.setPinned(ubol, in: home, pinned: true)
    model.move(grammar, to: .workspace(home), from: home)
    model.setPinned(grammar, in: home, pinned: true)
    let library = BrowserLibrary()
    let source = try storeWithExtensionPlaces(everywhere: ([grammar], []), work: ([onePassword, ubol], [onePassword]))
    let summary = try SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
    XCTAssertTrue(model.takeSigmaOSPlaces(summary.extensions))

    let work = sigmaOSTestUUID(10), plain = sigmaOSTestUUID(11)
    XCTAssertEqual(model.pinnedExtensions(in: home).map(\.id), [ubol, grammar, onePassword])
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [ubol, onePassword], "uBlock Origin Lite stays pinned")
    XCTAssertEqual([model.scope(of: grammar, in: home), model.scope(of: grammar, in: work), model.scope(of: grammar, in: plain)],
                   [.workspace(home), .workspace(work), .workspace(plain)])
    XCTAssertFalse(model.isActive(grammar, in: UUID()), "not turned on everywhere")
    XCTAssertTrue(model.isPinned(grammar, in: home))
    XCTAssertFalse(model.isPinned(grammar, in: work))
  }

  /// The import's own installs (Extensions ticked): an extension not here yet takes its places as it comes in, landing
  /// where SigmaOS had it (on in Work only, not everywhere as an import's installs land; on everywhere and pinned
  /// everywhere); one whose install didn't happen comes in later as an ordinary install, without them.
  func testSigmaOSPlacesOfExtensionsTheImportInstallsWaitForEachInstall() throws {
    let controller = MockExtensionsController()
    let model = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence())
    let darkReader = "eimadpbcbfnmbkopoojfekhnkhdbieeh", declined = "bgnkhhnnamicmpeenaelnjfhikgbkllg"
    let library = BrowserLibrary()
    let source = try storeWithExtensionPlaces(everywhere: ([darkReader], [darkReader]), work: ([notInstalled, declined], [notInstalled]))
    let summary = try SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
    model.takeSigmaOSPlaces(summary.extensions, awaiting: [notInstalled, darkReader, declined])
    let work = sigmaOSTestUUID(10), plain = sigmaOSTestUUID(11), elsewhere = UUID()
    XCTAssertTrue(model.settings.workspaceActiveIDs.isEmpty && model.settings.globalPinnedIDs.isEmpty, "nothing before they're in")

    // As the import's installs land (`ExtensionsSystem.expectImportedInstall`: on everywhere, quietly), one at a time.
    func install(_ id: String) {
      model.expectInstall(id, scope: .global, announce: false)
      controller.installed.append(ExtensionInfo(id: id, name: id, version: "1", description: "", isEnabled: true, iconPNG: nil,
                                                hasPopup: true, optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: []))
      model.reloadInstalled()
    }
    install(notInstalled)
    XCTAssertEqual([model.scope(of: notInstalled, in: work), model.scope(of: notInstalled, in: elsewhere)], [.workspace(work), .disabled])
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [notInstalled])
    install(darkReader)
    XCTAssertEqual(model.scope(of: darkReader, in: elsewhere), .global)
    XCTAssertEqual(model.pinnedExtensions(in: plain).map(\.id), [darkReader])
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [notInstalled, darkReader])
    XCTAssertEqual(model.sigmaOSArrivals, 2)

    // Pinned everywhere in SigmaOS but on only in a workspace the import doesn't place (Workspaces unticked, or its Shared
    // with me): no place turns it on, so it stays as it landed, on everywhere, never on nowhere.
    let unplaced = "mlomiejdfkolichcflejclcbmpeaniij"
    model.takeSigmaOSPlaces(SigmaOSExtensionPlaces(globalPinned: [unplaced]), awaiting: [unplaced])
    install(unplaced)
    XCTAssertEqual(model.scope(of: unplaced, in: elsewhere), .global)
    XCTAssertEqual(model.sigmaOSArrivals, 3)

    // Declined (its prompt answered no): installed later by hand, an ordinary install, on everywhere, no SigmaOS place.
    model.cancelExpectedInstall(declined)
    controller.installed.append(ExtensionInfo(id: declined, name: "AdGuard", version: "1", description: "", isEnabled: true, iconPNG: nil,
                                              hasPopup: true, optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: []))
    model.reloadInstalled()
    XCTAssertEqual(model.scope(of: declined, in: work), .global)
    XCTAssertEqual(model.sigmaOSArrivals, 3)
  }

  /// Imported again (an earlier import, from before its places were kept): the workspaces it made then are found by
  /// their SigmaOS ids and take their places with the Extensions tick; without it only the workspaces made now do. The
  /// incognito Shared with me comes in again under a new id (it can't be found), with its places there.
  func testSigmaOSPlacesReachTheWorkspacesAnEarlierImportMade() throws {
    let model = ExtensionsModel(controller: MockExtensionsController(), persistence: InMemoryExtensionSettingsPersistence())
    model.move(ubol, to: .disabled, from: nil)
    let library = BrowserLibrary()
    let source = try storeWithExtensionPlaces(everywhere: ([], []), work: ([grammar], [grammar]), shared: ([ubol], [ubol]))
    let service = SigmaOSImportService(library: library, database: try AppDatabase.inMemory())
    let first = try service.apply(source)
    let firstShared = try XCTUnwrap(first.extensions.workspaces.first { $0.active == [ubol] }).id

    let again = try service.apply(source, force: true)
    let work = sigmaOSTestUUID(10)
    XCTAssertEqual(again.extensions.workspaces.first { $0.id == work }?.made, false, "Work, found again by its id")
    let shared = try XCTUnwrap(again.extensions.workspaces.first { $0.active == [ubol] && $0.made })
    XCTAssertNotEqual(shared.id, firstShared, "the incognito Shared with me: a new workspace again")
    XCTAssertFalse(again.extensions.madeNow.workspaces.contains { $0.id == work }, "without the Extensions tick: not Work")

    model.takeSigmaOSPlaces(again.extensions)
    XCTAssertEqual(model.pinnedExtensions(in: work).map(\.id), [grammar])
    XCTAssertEqual(model.pinnedExtensions(in: shared.id).map(\.id), [ubol])
    XCTAssertFalse(model.isActive(ubol, in: firstShared), "the first import's incognito one isn't found")
    // Extensions alone (no workspaces brought): the earlier import's workspaces all the same.
    XCTAssertEqual(SigmaOSImportService.extensionPlaces(source, in: library).workspaces.map(\.id).contains(work), true)
  }

  /// The same history brought again under another marker (the cloud session after the local store, a store without its
  /// metadata) adds no visits and no counts; a newer copy with one more visit adds that one and its share of the counts.
  func testHistoryBroughtAgainUnderAnotherMarkerIsNotDoubled() throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let service = SigmaOSImportService(library: library, database: db)
    let base = Date(timeIntervalSince1970: 1_793_600_000.000_7)
    let visits = [SigmaOSVisit(time: base, title: "A"), SigmaOSVisit(time: base.addingTimeInterval(60.000_4), title: "A")]
    var s = snapshot()
    s.history = [SigmaOSHistoryItem(id: UUID(), url: "https://a.com", overriddenTitle: nil, faviconURL: nil, visitCountScore: 200,
                                    visitCount: 2, lastVisitTime: visits[1].time, visits: visits, tagIDs: [])]
    try service.apply(s)
    s.sourceStoreUUID = "sigmaos-cloud:1"
    let again = try service.apply(s)
    XCTAssertFalse(again.alreadyImported)
    XCTAssertEqual(again.visits, 0, "every visit was already here")
    var item = try db.writer.read { db in try HistoryItemRecord.fetchOne(db) }
    XCTAssertEqual(item?.visitCount, 2)
    XCTAssertEqual(item?.visitCountScore, 200)
    XCTAssertEqual(try db.writer.read { db in try HistoryVisitRecord.fetchCount(db) }, 2)

    let newer = base.addingTimeInterval(120)
    s.history[0].visits.append(SigmaOSVisit(time: newer, title: "A"))
    s.history[0].visitCount = 3
    s.history[0].visitCountScore = 300
    s.history[0].lastVisitTime = newer
    s.sourceStoreUUID = "sigmaos-cloud:2"
    XCTAssertEqual(try service.apply(s).visits, 1, "only the new visit")
    item = try db.writer.read { db in try HistoryItemRecord.fetchOne(db) }
    XCTAssertEqual(item?.visitCount, 3)
    XCTAssertEqual(item?.visitCountScore, 300)
    XCTAssertEqual(item?.lastVisitAt?.timeIntervalSince1970 ?? 0, newer.timeIntervalSince1970, accuracy: 0.001)
  }

  /// An item with counts but no visits (the store's visits unreadable) brought again under another marker adds none of
  /// its counts again.
  func testCountsWithoutVisitsBroughtAgainAreNotDoubled() throws {
    let db = try AppDatabase.inMemory()
    let service = SigmaOSImportService(library: BrowserLibrary(), database: db)
    var s = snapshot()
    s.history = [SigmaOSHistoryItem(id: UUID(), url: "https://a.com", overriddenTitle: nil, faviconURL: nil, visitCountScore: 200,
                                    visitCount: 4, lastVisitTime: Date(timeIntervalSince1970: 1_793_600_000), visits: [], tagIDs: [])]
    try service.apply(s)
    s.sourceStoreUUID = "sigmaos-cloud:1"
    XCTAssertFalse(try service.apply(s).alreadyImported)
    let item = try db.writer.read { db in try HistoryItemRecord.fetchOne(db) }
    XCTAssertEqual(item?.visitCount, 4)
    XCTAssertEqual(item?.visitCountScore, 200)
  }

  /// An item with no visits keeps no last-visit date (not year 1), and SigmaOS's tags become shelves in their order
  /// (`TagShelves`), with no tag rows written.
  func testNoVisitItemsAndTagsBecomeShelvesInOrder() throws {
    let db = try AppDatabase.inMemory()
    var s = snapshot()
    let tags = [SigmaOSTag(id: UUID(), name: "Read", color: "red"), SigmaOSTag(id: UUID(), name: "Work", color: "blue"),
                SigmaOSTag(id: UUID(), name: "Later", color: "green")]
    s.tags = tags
    s.history = [SigmaOSHistoryItem(id: UUID(), url: "https://bookmark.com", overriddenTitle: "Saved", faviconURL: nil, visitCountScore: 0,
                                    visitCount: 0, lastVisitTime: nil, visits: [], tagIDs: [tags[1].id])]
    let library = BrowserLibrary()
    try SigmaOSImportService(library: library, database: db).apply(s)
    let item = try XCTUnwrap(try db.writer.read { db in try HistoryItemRecord.fetchOne(db) })
    XCTAssertNil(item.lastVisitAt)
    XCTAssertEqual(library.shelves.map(\.title), ["Read", "Work", "Later"])
    XCTAssertEqual(library.shelves.map(\.icon), ["🔴", "🔵", "🟢"])
    let work = try XCTUnwrap(library.shelves.first { $0.title == "Work" })
    XCTAssertEqual(library.shelfChildren(of: work.id).map(\.title), ["Saved"], "the page with its custom title")
    XCTAssertEqual(try db.writer.read { db in try TagRecord.fetchCount(db) + HistoryItemTagRecord.fetchCount(db) }, 0)
  }

  /// The old default row (Preferences › External links: "Preview links in mini-window", "Preferred workspace";
  /// Websites › Default) comes over — its set settings replace the base defaults, unset ones keep them — unless the
  /// default row was already changed here.
  func testDefaultSiteSettingsImportedUnlessChangedHere() throws {
    var s = snapshot()
    let work = s.workspaces[0].id
    s.pagePreferences.insert(SigmaOSPagePreference(host: nil, camera: 1, popOutsEnabled: false, zoomFactor: 1.25, openIn: work.uuidString), at: 0)

    let library = BrowserLibrary()
    let summary = try SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(s)
    XCTAssertEqual(summary.pagePreferences, 1, "site rows only")
    let d = library.defaultPagePreference
    XCTAssertEqual(d.popOutSetting, .off)
    XCTAssertEqual(d.openInWorkspace, .workspace(workspaceId: work.uuidString))
    XCTAssertEqual(d.camera, .always)
    XCTAssertEqual(d.zoomFactor, 1.25)
    XCTAssertEqual(d.microphone, .ask, "unset in the old row: the base default stays")
    XCTAssertEqual(d.adBlockSetting, .on)
    let plan = OpenInWorkspaceUseCase.externalLinkPlan(for: URL(string: "https://example.com"), in: library)
    XCTAssertTrue(plan.closePopOut)
    XCTAssertEqual(plan.targetWorkspace?.id, work, "links from other apps follow the imported default")

    let changed = BrowserLibrary()
    changed.defaultPagePreference.zoomFactor = 1.5
    try SigmaOSImportService(library: changed, database: try AppDatabase.inMemory()).apply(s)
    XCTAssertEqual(changed.defaultPagePreference.zoomFactor, 1.5)
    XCTAssertEqual(changed.defaultPagePreference.popOutSetting, .on, "a default row changed here is kept whole")
  }

  func testImportedSessionPersistsAndRestores() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    try SigmaOSImportService(library: library, database: db).apply(snapshot())
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.first?.tabs.count, 3)
    XCTAssertEqual(restored.workspaces.first?.tabs[1].parent?.title, "A")
  }

  /// Real-store end-to-end (reader + import) when a /tmp copy of a real dev store exists (counts only).
  func testRealStoreImportSmoke() throws {
    let copy = URL(fileURLWithPath: "/tmp/sigmaos-store-copy/Model.sqlite")
    guard FileManager.default.fileExists(atPath: copy.path) else { throw XCTSkip("no SigmaOS store copy") }
    let temp = try SigmaOSStoreLocator().copyToTemporaryDirectory(copy)
    defer { try? SigmaOSStoreLocator().removeTemporaryCopy(temp) }
    let snapshot = try SigmaOSStoreReader(storeURL: temp).read(maxHistoryItems: 2_000)
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let summary = try SigmaOSImportService(library: library, database: db).apply(snapshot)
    XCTAssertGreaterThan(summary.workspaces + summary.archivedWorkspaces, 0)
    for ws in library.workspaces {
      for (i, tab) in ws.tabs.enumerated() where tab.parent != nil {
        let parentIndex = ws.tabs.firstIndex(of: tab.parent!) ?? -1
        XCTAssertLessThan(parentIndex, i, "parent precedes child")
        XCTAssertNil(tab.parent?.parent, "depth ≤ 1")
      }
    }
    print("SigmaOS import smoke: workspaces=\(summary.workspaces) archived=\(summary.archivedWorkspaces) tabs=\(summary.tabs) history=\(summary.historyItems) visits=\(summary.visits)")
  }

  func testTheSummarySaysWhatCameOverInSingularsForOne() {
    var s = SigmaOSImportService.Summary()
    s.workspaces = 1
    s.tabs = 1
    s.historyItems = 1
    XCTAssertEqual(s.text(logins: 1), "1 workspace, 1 page, 1 history item and 1 signed-in site.")
    XCTAssertEqual(s.text(), "1 workspace, 1 page and 1 history item.", "no signed-in sites to bring: not mentioned")
    s.workspaces = 2
    s.archivedWorkspaces = 1
    s.tabs = 0
    s.historyItems = 12
    XCTAssertEqual(s.text(logins: 5), "3 workspaces, 0 pages, 12 history items and 5 signed-in sites.")
  }
}
