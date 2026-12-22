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

  func testImportBuildsGraphAndIsIdempotent() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let service = SigmaOSImportService(library: library, database: db)
    let s = snapshot()
    let summary = try await service.apply(s)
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

    try await service.apply(s)
    XCTAssertEqual(library.allTabs.count, 3, "run again, nothing is added twice")
  }

  /// SigmaOS's own pages come over as the import maps them: a kept New Page as Dew's `dew://newpage` (its query goes),
  /// any other `sigma://` page not at all (its subpage moves up). An unused quick workspace left with only a New Page
  /// goes, as one with none does.
  func testSigmaOSPagesComeAsDewsNewPageOrNotAtAll() async throws {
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
    let summary = try await SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(s)
    XCTAssertEqual(summary.workspaces, 1, "the unused quick workspace with only a New Page goes")
    let ws = try XCTUnwrap(library.workspaces.first { $0.title == "Work" })
    XCTAssertEqual(ws.tabs.map(\.url?.absoluteString), ["dew://newpage", "https://child.example/", "https://a.com/"])
    XCTAssertNil(ws.tabs[1].parent, "its SigmaOS parent didn't come, so it moves up")
    XCTAssertTrue(ws.tabs[2].pinned)
    XCTAssertNil(ws.tabs[2].pinnedURL, "a locked address that's another SigmaOS page is dropped")
    XCTAssertFalse(library.workspaces.contains { $0.title == "+" })
  }

  /// Setup's rows tick SigmaOS's parts apart: history alone brings no workspace, page or site setting, so the workspaces
  /// still come with a later import; the counts before match what the merge brings.
  func testPartsBringOnlyWhatIsTicked() async throws {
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

    let history = try await service.apply(s, parts: .history)
    XCTAssertEqual(history.historyItems, 1)
    XCTAssertEqual(history.workspaces + history.tabs + history.pagePreferences + history.shelves, 0)
    XCTAssertTrue(library.workspaces.isEmpty)
    XCTAssertTrue(library.shelves.isEmpty)
    XCTAssertTrue(library.pagePreferences.isEmpty, "no site settings")

    let rest = try await service.apply(s, parts: [.workspaces, .tags])
    XCTAssertEqual([rest.workspaces + rest.archivedWorkspaces, rest.tabs, rest.pinnedPages, rest.sidePages, rest.shelves],
                   [counts.workspaces, counts.pages, counts.pinnedPages, counts.sidePages, counts.tags])
    XCTAssertEqual(rest.historyItems, 0, "history isn't brought twice")
    XCTAssertEqual(library.shelves.map(\.title), ["Read"])

    // The kinds ticked, and a kind that counted none, which still runs (a store's site settings and link rules come with
    // the workspaces part even without pages).
    XCTAssertEqual(SigmaOSImportService.Parts.forImport(ticked: [.session], counts: [.session: 2, .bookmarks: 0, .history: 3]),
                   [.workspaces, .tags], "tags counted none: they run too; history unticked with some doesn't")
    XCTAssertEqual(SigmaOSImportService.Parts.forImport(ticked: [], counts: [.session: 0, .bookmarks: 1, .history: 1]), [.workspaces],
                   "no pages to tick: the workspaces part still runs")
  }

  /// SigmaOS's quick workspaces brought in by the import: ordinary workspaces, but the unused "+" no site names.
  func testImportedQuickWorkspacesAreOrdinaryButAnUnusedPlusIsSkipped() async throws {
    func workspace(_ title: String, autoClosing: Bool, private isPrivate: Bool = false, url: String) -> SigmaOSWorkspace {
      SigmaOSWorkspace(id: UUID(), title: title, icon: "⚡️", iconURL: nil, isPrivate: isPrivate, separateCookies: false,
                       autoClosing: autoClosing, isArchived: false, archivedTimestamp: nil, showBadge: false,
                       pinnedExtensionIDs: [], activeExtensionIDs: [], primaryTabID: nil, secondaryTabID: nil, isSharedWithMe: false,
                       tabs: [SigmaOSTab(id: UUID(), url: url, title: nil, overriddenTitle: nil, faviconURL: nil, displayInSideView: false,
                                         isShared: false, pinned: false, pinnedURL: nil, collapseChildren: false,
                                         parentID: nil, list: .primary)])
    }
    let used = workspace("Rebel Rhythm", autoClosing: true, url: "https://lisbon.example")
    let unused = workspace("Ninja Notes", autoClosing: true, url: BrowserTab.newPageURLPrefix)
    let named = workspace("Figma Fiesta", autoClosing: true, url: BrowserTab.newPageURLPrefix)
    let secret = workspace("Quiet Quokka", autoClosing: true, private: true, url: "https://secret.example")
    var snapshot = SigmaOSSnapshot(sourceStoreUUID: "STORE-QUICK", userID: nil, currentWorkspaceID: used.id,
                                   workspaces: [used, unused, named, secret], history: [], tags: [], pagePreferences: [],
                                   globalPinnedExtensionIDs: [], globalActiveExtensionIDs: [], stats: SigmaOSImportStats(), warnings: [])
    snapshot.pagePreferences = [SigmaOSPagePreference(id: nil, host: "figma.com", camera: nil, microphone: nil, location: nil,
                                                      notifications: nil, autoplay: nil, adBlocker: nil, popOutsEnabled: false,
                                                      zoomFactor: nil, userAgent: nil, openIn: named.id.uuidString)]
    let library = BrowserLibrary()
    _ = try await SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(snapshot)
    XCTAssertEqual(library.workspace(withID: used.id)?.closesWhenEmpty, false, "used: an ordinary workspace")
    XCTAssertNil(library.workspace(withID: unused.id), "the unused \"+\" isn't brought in")
    XCTAssertEqual(library.workspace(withID: named.id)?.closesWhenEmpty, false, "a site opens in it: kept")
    XCTAssertEqual(library.workspace(withID: secret.id)?.closesWhenEmpty, true, "incognito still closes when emptied")
  }

  /// SigmaOS's Shared with me goes to the top of the workspace an earlier build's Junk drawer is now, or, with none here,
  /// comes in as an ordinary workspace of its own under that id, so another import adds to it.
  func testSharedWithMePagesGoToTheFormerInboxesWorkspaceAndRestoreTheCurrentOne() async throws {
    let library = BrowserLibrary()
    let inbox = Fixture.workspace("Junk drawer", in: library, id: Workspace.junkDrawerID)
    var source = snapshot()
    var shared = source.workspaces[0]
    shared.id = SigmaOSWorkspace.sharedWithMeID
    shared.title = "Shared with me"
    shared.isSharedWithMe = true
    source.workspaces = [shared]
    source.currentWorkspaceID = shared.id

    let existing = Fixture.tab("https://existing.example", in: inbox)
    inbox.primaryTab = existing
    let duplicate = BrowserTab(id: shared.tabs[2].id, url: URL(string: "https://existing.example/side"))
    duplicate.displayInSideView = true
    inbox.addToTabs(duplicate)
    inbox.secondaryTab = duplicate

    let summary = try await SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
    XCTAssertEqual(summary.tabs, 2)
    XCTAssertEqual(inbox.tabs.map(\.id), shared.tabs.prefix(2).map(\.id) + [existing.id, duplicate.id])
    XCTAssertEqual(inbox.tabs.first { $0.id == shared.tabs[1].id }?.parent?.id, shared.tabs[0].id)
    XCTAssertTrue(inbox.primaryTab === existing)
    XCTAssertTrue(inbox.secondaryTab === duplicate)
    XCTAssertTrue(library.currentWorkspace === inbox)
    XCTAssertEqual(library.workspaces, [inbox], "no workspace under SigmaOS's id")

    let empty = BrowserLibrary()
    let service = SigmaOSImportService(library: empty, database: try AppDatabase.inMemory())
    for _ in 0..<2 {
      try await service.apply(source)
      XCTAssertEqual(empty.workspaces.map(\.id), [Workspace.junkDrawerID])
      let made = try XCTUnwrap(empty.workspaces.first)
      XCTAssertFalse(made.isSpecial)
      XCTAssertEqual(made.title, "Shared with me")
      XCTAssertEqual(made.tabs.map(\.id), shared.tabs.map(\.id))
      XCTAssertEqual(made.primaryTab?.id, shared.primaryTabID)
      XCTAssertTrue(empty.currentWorkspace === made)
    }
  }

  func testPrivateSharedWithMeImportsAndBecomesCurrentUnderANewID() async throws {
    let library = BrowserLibrary()
    // Its old id means Junk drawer's workspace here: having one is no reason to leave it out.
    let junk = Workspace(id: Workspace.junkDrawerID, title: Workspace.junkDrawerTitle)
    library.addToWorkspaces(junk)
    var source = snapshot()
    var shared = source.workspaces[0]
    shared.id = SigmaOSWorkspace.sharedWithMeID
    shared.title = "Shared with me"
    shared.isSharedWithMe = true
    shared.isPrivate = true
    source.workspaces = [shared]
    source.currentWorkspaceID = shared.id

    try await SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
    let imported = try XCTUnwrap(library.currentWorkspace)
    XCTAssertNotEqual(imported.id, shared.id)
    XCTAssertFalse(imported.isSpecial)
    XCTAssertTrue(imported.isPrivate)
    XCTAssertEqual(imported.tabs.map(\.id), shared.tabs.map(\.id))
    XCTAssertTrue(imported.tabs.allSatisfy(\.isPrivatePage))
    XCTAssertEqual(imported.primaryTab?.id, shared.primaryTabID)
    XCTAssertEqual(imported.secondaryTab?.id, shared.secondaryTabID)
    XCTAssertFalse(library.workspaces.contains { $0.id == shared.id })
    XCTAssertTrue(junk.tabs.isEmpty)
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
  func testSigmaOSExtensionPinsShowOnTheImportedWorkspaces() async throws {
    let model = ExtensionsModel(controller: MockExtensionsController(), persistence: InMemoryExtensionSettingsPersistence())
    model.move(ubol, to: .disabled, from: nil)
    let library = BrowserLibrary()
    let source = try storeWithExtensionPlaces(everywhere: ([onePassword], [onePassword]), work: ([grammar], [grammar]),
                                              shared: ([ubol, notInstalled], [ubol, notInstalled]))
    let summary = try await SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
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
  func testSigmaOSExtensionPinsAddToThePinsAlreadyHere() async throws {
    let model = ExtensionsModel(controller: MockExtensionsController(), persistence: InMemoryExtensionSettingsPersistence())
    let home = UUID()
    model.setPinned(ubol, in: home, pinned: true)
    model.move(grammar, to: .workspace(home), from: home)
    model.setPinned(grammar, in: home, pinned: true)
    let library = BrowserLibrary()
    let source = try storeWithExtensionPlaces(everywhere: ([grammar], []), work: ([onePassword, ubol], [onePassword]))
    let summary = try await SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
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
  func testSigmaOSPlacesOfExtensionsTheImportInstallsWaitForEachInstall() async throws {
    let controller = MockExtensionsController()
    let model = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence())
    let darkReader = "eimadpbcbfnmbkopoojfekhnkhdbieeh", declined = "bgnkhhnnamicmpeenaelnjfhikgbkllg"
    let library = BrowserLibrary()
    let source = try storeWithExtensionPlaces(everywhere: ([darkReader], [darkReader]), work: ([notInstalled, declined], [notInstalled]))
    let summary = try await SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(source)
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
  func testSigmaOSPlacesReachTheWorkspacesAnEarlierImportMade() async throws {
    let model = ExtensionsModel(controller: MockExtensionsController(), persistence: InMemoryExtensionSettingsPersistence())
    model.move(ubol, to: .disabled, from: nil)
    let library = BrowserLibrary()
    let source = try storeWithExtensionPlaces(everywhere: ([], []), work: ([grammar], [grammar]), shared: ([ubol], [ubol]))
    let service = SigmaOSImportService(library: library, database: try AppDatabase.inMemory())
    let first = try await service.apply(source)
    let firstShared = try XCTUnwrap(first.extensions.workspaces.first { $0.active == [ubol] }).id

    let again = try await service.apply(source)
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

  /// The same history brought again (the cloud session after the local store, an import run again) adds no visits and no
  /// counts; a newer copy with one more visit adds that one and its share of the counts.
  func testHistoryBroughtAgainIsNotDoubled() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let service = SigmaOSImportService(library: library, database: db)
    let base = Date(timeIntervalSince1970: 1_793_600_000.000_7)
    let visits = [SigmaOSVisit(time: base, title: "A"), SigmaOSVisit(time: base.addingTimeInterval(60.000_4), title: "A")]
    var s = snapshot()
    s.history = [SigmaOSHistoryItem(id: UUID(), url: "https://a.com", overriddenTitle: nil, faviconURL: nil, visitCountScore: 200,
                                    visitCount: 2, lastVisitTime: visits[1].time, visits: visits, tagIDs: [])]
    try await service.apply(s)
    let again = try await service.apply(s)
    XCTAssertEqual(again.visits, 0, "every visit was already here")
    var item = try await db.writer.read { db in try HistoryItemRecord.fetchOne(db) }
    XCTAssertEqual(item?.visitCount, 2)
    XCTAssertEqual(item?.visitCountScore, 200)
    let initialVisits = try await db.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
    XCTAssertEqual(initialVisits, 2)

    let newer = base.addingTimeInterval(120)
    s.history[0].visits.append(SigmaOSVisit(time: newer, title: "A"))
    s.history[0].visitCount = 3
    s.history[0].visitCountScore = 300
    s.history[0].lastVisitTime = newer
    let updated = try await service.apply(s)
    XCTAssertEqual(updated.visits, 1, "only the new visit")
    item = try await db.writer.read { db in try HistoryItemRecord.fetchOne(db) }
    XCTAssertEqual(item?.visitCount, 3)
    XCTAssertEqual(item?.visitCountScore, 300)
    XCTAssertEqual(item?.lastVisitAt?.timeIntervalSince1970 ?? 0, newer.timeIntervalSince1970, accuracy: 0.001)
  }

  /// An item with counts but no visits (the store's visits unreadable) brought again adds none of its counts again.
  func testCountsWithoutVisitsBroughtAgainAreNotDoubled() async throws {
    let db = try AppDatabase.inMemory()
    let service = SigmaOSImportService(library: BrowserLibrary(), database: db)
    var s = snapshot()
    s.history = [SigmaOSHistoryItem(id: UUID(), url: "https://a.com", overriddenTitle: nil, faviconURL: nil, visitCountScore: 200,
                                    visitCount: 4, lastVisitTime: Date(timeIntervalSince1970: 1_793_600_000), visits: [], tagIDs: [])]
    try await service.apply(s)
    try await service.apply(s)
    let item = try await db.writer.read { db in try HistoryItemRecord.fetchOne(db) }
    XCTAssertEqual(item?.visitCount, 4)
    XCTAssertEqual(item?.visitCountScore, 200)
  }

  /// An item with no visits keeps no last-visit date (not year 1), and SigmaOS's tags become shelves in their order
  /// (`TagShelves`), with no tag rows written.
  func testNoVisitItemsAndTagsBecomeShelvesInOrder() async throws {
    let db = try AppDatabase.inMemory()
    var s = snapshot()
    let tags = [SigmaOSTag(id: UUID(), name: "Read", color: "red"), SigmaOSTag(id: UUID(), name: "Work", color: "blue"),
                SigmaOSTag(id: UUID(), name: "Later", color: "green")]
    s.tags = tags
    s.history = [SigmaOSHistoryItem(id: UUID(), url: "https://bookmark.com", overriddenTitle: "Saved", faviconURL: nil, visitCountScore: 0,
                                    visitCount: 0, lastVisitTime: nil, visits: [], tagIDs: [tags[1].id])]
    let library = BrowserLibrary()
    try await SigmaOSImportService(library: library, database: db).apply(s)
    let storedItem = try await db.writer.read { db in try HistoryItemRecord.fetchOne(db) }
    let item = try XCTUnwrap(storedItem)
    XCTAssertNil(item.lastVisitAt)
    XCTAssertEqual(library.shelves.map(\.title), ["Read", "Work", "Later"])
    XCTAssertEqual(library.shelves.map(\.icon), ["🔴", "🔵", "🟢"])
    let work = try XCTUnwrap(library.shelves.first { $0.title == "Work" })
    XCTAssertEqual(library.shelfChildren(of: work.id).map(\.title), ["Saved"], "the page with its custom title")
    let tagRowCount = try await db.writer.read { db in try TagRecord.fetchCount(db) + HistoryItemTagRecord.fetchCount(db) }
    XCTAssertEqual(tagRowCount, 0)
  }

  /// The old default row (Preferences › External links: "Preview links in mini-window", "Preferred workspace";
  /// Websites › Default) comes over — its set settings replace the base defaults, unset ones keep them — unless the
  /// default row was already changed here.
  func testDefaultSiteSettingsImportedUnlessChangedHere() async throws {
    var s = snapshot()
    let work = s.workspaces[0].id
    s.pagePreferences.insert(SigmaOSPagePreference(host: nil, camera: 1, popOutsEnabled: false, zoomFactor: 1.25, openIn: work.uuidString), at: 0)

    let library = BrowserLibrary()
    let summary = try await SigmaOSImportService(library: library, database: try AppDatabase.inMemory()).apply(s)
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
    try await SigmaOSImportService(library: changed, database: try AppDatabase.inMemory()).apply(s)
    XCTAssertEqual(changed.defaultPagePreference.zoomFactor, 1.5)
    XCTAssertEqual(changed.defaultPagePreference.popOutSetting, .on, "a default row changed here is kept whole")
  }

  func testImportedSessionPersistsAndRestores() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    try await SigmaOSImportService(library: library, database: db).apply(snapshot())
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.workspaces.first?.tabs.count, 3)
    XCTAssertEqual(restored.workspaces.first?.tabs[1].parent?.title, "A")
  }

  /// History writes execute off the main thread, prefetch existing rows in bulk chunks (no per-item or per-visit
  /// N+1 lookups), and skip `UPDATE historyItem` when an existing row is unchanged on re-import.
  func testHistoryWriteRunsOffMainThreadInBulkAndSkipsUnchangedUpdates() async throws {
    let trace = SQLTrace()
    var config = Configuration()
    config.prepareDatabase { db in
      db.trace(options: .statement) { event in trace.record(event.description, onMain: Thread.isMainThread) }
    }
    let db = try AppDatabase(DatabaseQueue(configuration: config))
    _ = trace.reset()

    let base = Date(timeIntervalSince1970: 1_793_600_000.000_7)
    var s = snapshot()
    s.workspaces = []
    s.pagePreferences = []
    s.history = (0..<60).map { i in
      let t0 = base.addingTimeInterval(Double(i * 100))
      let t1 = t0.addingTimeInterval(10.000_4)
      let t2 = t0.addingTimeInterval(20.000_6)
      let visits = [
        SigmaOSVisit(time: t0, title: i == 0 ? nil : "Page \(i)"),
        SigmaOSVisit(time: t1, title: i == 0 ? nil : "Page \(i)"),
        SigmaOSVisit(time: t2, title: i == 0 ? nil : "Page \(i)"),
      ]
      return SigmaOSHistoryItem(id: UUID(), url: "https://h\(i).example/", overriddenTitle: nil, faviconURL: nil,
                                visitCountScore: 300, visitCount: 3, lastVisitTime: t2, visits: visits, tagIDs: [])
    }

    let service = SigmaOSImportService(library: BrowserLibrary(), database: db)
    let first = try await service.apply(s, parts: .history)
    let firstSQL = trace.reset().filter { $0.sql.contains("historyItem") || $0.sql.contains("historyVisit") }
    XCTAssertEqual(first.historyItems, 60)
    XCTAssertEqual(first.visits, 180)
    XCTAssertFalse(firstSQL.isEmpty)
    XCTAssertTrue(firstSQL.allSatisfy { !$0.onMain }, "history SQLite write must run off the main thread")
    XCTAssertLessThanOrEqual(firstSQL.filter { $0.sql.hasPrefix("SELECT ") }.count, 2, "bulk item prefetch, no per-item or willInsert SELECTs")
    let firstItemCount = try await db.writer.read { db in try HistoryItemRecord.fetchCount(db) }
    let firstVisitCount = try await db.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
    XCTAssertEqual(firstItemCount, 60)
    XCTAssertEqual(firstVisitCount, 180)
    let uuids = try await db.writer.read { db in try String.fetchAll(db, sql: "SELECT uuid FROM historyVisit") }
    XCTAssertEqual(Set(uuids).count, 180)
    XCTAssertTrue(uuids.allSatisfy { !$0.isEmpty })

    // Re-import the exact same snapshot (including sub-millisecond timestamps): no visits added, no item UPDATEs,
    // bulk SELECTs only, still off the main thread.
    _ = trace.reset()
    let second = try await service.apply(s, parts: .history)
    let secondSQL = trace.reset().filter { $0.sql.contains("historyItem") || $0.sql.contains("historyVisit") }
    XCTAssertEqual(second.historyItems, 60)
    XCTAssertEqual(second.visits, 0)
    XCTAssertFalse(secondSQL.isEmpty)
    XCTAssertTrue(secondSQL.allSatisfy { !$0.onMain }, "re-import history write must run off the main thread")
    XCTAssertLessThanOrEqual(secondSQL.filter { $0.sql.hasPrefix("SELECT ") }.count, 3, "bulk item and visit chunk SELECTs only")
    XCTAssertTrue(secondSQL.filter { $0.sql.hasPrefix("UPDATE ") }.isEmpty, "unchanged items must not re-fire UPDATE / FTS5")
    XCTAssertTrue(secondSQL.filter { $0.sql.hasPrefix("INSERT ") }.isEmpty, "duplicate visits must not be inserted")

    // Mutate two items: metadata-only backfill on item 0, and a new visit on item 1. Only those two rows update.
    s.history[0].overriddenTitle = "Custom 0"
    s.history[0].faviconURL = "https://h0.example/icon.png"
    s.history[0].visits[2].title = "Backfilled 0"
    let extraVisit = base.addingTimeInterval(50_000)
    s.history[1].visits.append(SigmaOSVisit(time: extraVisit, title: "Page 1 New"))
    s.history[1].visitCount = 4
    s.history[1].visitCountScore = 400
    s.history[1].lastVisitTime = extraVisit

    let third = try await service.apply(s, parts: .history)
    let thirdSQL = trace.reset().filter { $0.sql.contains("historyItem") || $0.sql.contains("historyVisit") }
    XCTAssertEqual(third.visits, 1)
    XCTAssertEqual(thirdSQL.filter { $0.sql.contains("historyItem") && $0.sql.hasPrefix("UPDATE ") }.count, 2)
    XCTAssertEqual(thirdSQL.filter { $0.sql.contains("historyVisit") && $0.sql.hasPrefix("INSERT ") }.count, 1)

    let item0Row = try await db.writer.read { db in try HistoryItemRecord.filter(Column("url") == "https://h0.example/").fetchOne(db) }
    let item0 = try XCTUnwrap(item0Row)
    XCTAssertEqual(item0.title, "Backfilled 0")
    XCTAssertEqual(item0.overriddenTitle, "Custom 0")
    XCTAssertEqual(item0.faviconURL, "https://h0.example/icon.png")
    let item1Row = try await db.writer.read { db in try HistoryItemRecord.filter(Column("url") == "https://h1.example/").fetchOne(db) }
    let item1 = try XCTUnwrap(item1Row)
    XCTAssertEqual(item1.visitCount, 4)
    XCTAssertEqual(item1.visitCountScore, 400)
    XCTAssertEqual(item1.lastVisitAt?.timeIntervalSince1970 ?? 0, extraVisit.timeIntervalSince1970, accuracy: 0.001)
  }

  /// Multi-chunk history (> 500 items), intra-item same-millisecond visits, and duplicate URLs in a single snapshot
  /// all preserve exact counts and unique visit UUIDs across fresh import and re-import.
  func testMultiChunkHistoryAndDuplicateTimestampsDeduplicateCleanly() async throws {
    let db = try AppDatabase.inMemory()
    let service = SigmaOSImportService(library: BrowserLibrary(), database: db)
    let base = Date(timeIntervalSince1970: 1_793_600_000)
    var items = (0..<520).map { i in
      let t = base.addingTimeInterval(Double(i * 10))
      return SigmaOSHistoryItem(id: UUID(), url: "https://chunk\(i).example/", overriddenTitle: nil, faviconURL: nil,
                                visitCountScore: 100, visitCount: 1, lastVisitTime: t,
                                visits: [SigmaOSVisit(time: t, title: "Chunk \(i)")], tagIDs: [])
    }
    // Two visits at the exact same millisecond on one item, plus a repeated URL later in the same snapshot.
    let sameTime = base.addingTimeInterval(9_000)
    items.append(SigmaOSHistoryItem(id: UUID(), url: "https://dup.example/", overriddenTitle: nil, faviconURL: nil,
                                    visitCountScore: 200, visitCount: 2, lastVisitTime: sameTime,
                                    visits: [SigmaOSVisit(time: sameTime, title: "First"), SigmaOSVisit(time: sameTime, title: "Second")],
                                    tagIDs: []))
    items.append(SigmaOSHistoryItem(id: UUID(), url: "https://dup.example/", overriddenTitle: "Custom", faviconURL: nil,
                                    visitCountScore: 300, visitCount: 3, lastVisitTime: sameTime.addingTimeInterval(60),
                                    visits: [SigmaOSVisit(time: sameTime, title: "First"),
                                             SigmaOSVisit(time: sameTime.addingTimeInterval(60), title: "Third")],
                                    tagIDs: []))

    var s = snapshot()
    s.workspaces = []
    s.pagePreferences = []
    s.history = items

    let first = try await service.apply(s, parts: .history)
    XCTAssertEqual(first.visits, 523)
    let chunkItemCount = try await db.writer.read { db in try HistoryItemRecord.fetchCount(db) }
    let chunkVisitCount = try await db.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
    XCTAssertEqual(chunkItemCount, 521)
    XCTAssertEqual(chunkVisitCount, 523)
    let dupRow = try await db.writer.read { db in try HistoryItemRecord.filter(Column("url") == "https://dup.example/").fetchOne(db) }
    let dup = try XCTUnwrap(dupRow)
    XCTAssertEqual(dup.overriddenTitle, "Custom")

    let second = try await service.apply(s, parts: .history)
    XCTAssertEqual(second.visits, 0, "multi-chunk re-import adds no duplicate visits")
    let afterReimportVisitCount = try await db.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
    XCTAssertEqual(afterReimportVisitCount, 523)
  }

  /// SQLite compares URLs by exact UTF-8 bytes while Swift compares strings by canonical Unicode equivalence
  /// (e.g. `café` vs `cafe\u{0301}`). Both normalization forms must stay distinct rows across fresh import and
  /// re-import without colliding on `historyVisit.uuid`.
  func testCanonicallyEquivalentURLsStayDistinctAcrossImportAndReimport() async throws {
    let db = try AppDatabase.inMemory()
    let service = SigmaOSImportService(library: BrowserLibrary(), database: db)

    let nfd = "https://cafe\u{0301}.example/"
    let nfc = "https://caf\u{00E9}.example/"
    XCTAssertEqual(nfd, nfc, "Swift treats NFD and NFC forms as equal")
    XCTAssertNotEqual(Array(nfd.utf8), Array(nfc.utf8), "SQLite treats different UTF-8 byte sequences as distinct")

    let base = Date(timeIntervalSince1970: 1_793_600_000)
    var s = snapshot()
    s.workspaces = []
    s.pagePreferences = []
    s.history = [
      SigmaOSHistoryItem(id: UUID(), url: nfd, overriddenTitle: nil, faviconURL: nil,
                         visitCountScore: 100, visitCount: 1, lastVisitTime: base,
                         visits: [SigmaOSVisit(time: base, title: "NFD")], tagIDs: []),
      SigmaOSHistoryItem(id: UUID(), url: nfc, overriddenTitle: nil, faviconURL: nil,
                         visitCountScore: 100, visitCount: 1, lastVisitTime: base,
                         visits: [SigmaOSVisit(time: base, title: "NFC")], tagIDs: []),
    ]

    let first = try await service.apply(s, parts: .history)
    XCTAssertEqual(first.historyItems, 2)
    XCTAssertEqual(first.visits, 2)
    let firstItems = try await db.writer.read { db in try HistoryItemRecord.fetchAll(db) }
    let firstVisitCount = try await db.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
    XCTAssertEqual(firstItems.count, 2)
    XCTAssertEqual(firstVisitCount, 2)

    // Re-importing both forms must match each to its own row with zero duplicate visits and no UNIQUE uuid error.
    let second = try await service.apply(s, parts: .history)
    XCTAssertEqual(second.historyItems, 2)
    XCTAssertEqual(second.visits, 0)

    // Adding a visit to the NFC URL attaches to the NFC row, leaving the NFD row untouched.
    let later = base.addingTimeInterval(60)
    s.history[1].visits.append(SigmaOSVisit(time: later, title: "NFC 2"))
    s.history[1].visitCount = 2
    s.history[1].visitCountScore = 200
    s.history[1].lastVisitTime = later
    let third = try await service.apply(s, parts: .history)
    XCTAssertEqual(third.visits, 1)

    let countsByBytes = try await db.writer.read { db -> [[UInt8]: Int] in
      let rows = try Row.fetchAll(db, sql: """
        SELECT i.url AS url, COUNT(v.id) AS n
        FROM historyItem i LEFT JOIN historyVisit v ON v.itemId = i.id
        GROUP BY i.id
      """)
      var result: [[UInt8]: Int] = [:]
      for row in rows {
        let url: String = row["url"]
        let count: Int = row["n"]
        result[Array(url.utf8)] = count
      }
      return result
    }
    XCTAssertEqual(countsByBytes[Array(nfd.utf8)], 1)
    XCTAssertEqual(countsByBytes[Array(nfc.utf8)], 2)
  }

  /// Page preferences deduplicate by normalized host (`www.` stripped) against both existing library rows
  /// and earlier entries in the same snapshot.
  func testPagePreferencesDeduplicateNormalizedHosts() async throws {
    let library = BrowserLibrary()
    let existing = PagePreference(host: "www.existing.example")
    existing.zoomFactor = 1.5
    library.addPagePreference(existing)

    var s = snapshot()
    s.workspaces = []
    s.history = []
    s.pagePreferences = [
      SigmaOSPagePreference(host: nil, zoomFactor: 1.2),
      SigmaOSPagePreference(host: "existing.example", zoomFactor: 0.9),
      SigmaOSPagePreference(host: "www.dup.example", zoomFactor: 1.3),
      SigmaOSPagePreference(host: "dup.example", zoomFactor: 0.8),
      SigmaOSPagePreference(host: "other.example", zoomFactor: 1.1),
    ]

    let service = SigmaOSImportService(library: library, database: try AppDatabase.inMemory())
    let first = try await service.apply(s, parts: .workspaces)
    XCTAssertEqual(first.pagePreferences, 2, "one of the two dup.example rows + other.example; existing.example skipped")
    XCTAssertEqual(library.pagePreferences.count, 3)
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://existing.example/"))?.zoomFactor, 1.5, "existing row kept")
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://dup.example/"))?.zoomFactor, 1.3, "first snapshot row wins")
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://other.example/"))?.zoomFactor, 1.1)
    XCTAssertEqual(library.defaultPagePreference.zoomFactor, 1.2)

    let second = try await service.apply(s, parts: .workspaces)
    XCTAssertEqual(second.pagePreferences, 0, "re-import adds no duplicate page preferences")
    XCTAssertEqual(library.pagePreferences.count, 3)
  }

  /// Real-store end-to-end (reader + import) when a /tmp copy of a real dev store exists (counts only).
  func testRealStoreImportSmoke() async throws {
    let copy = URL(fileURLWithPath: "/tmp/sigmaos-store-copy/Model.sqlite")
    guard FileManager.default.fileExists(atPath: copy.path) else { throw XCTSkip("no SigmaOS store copy") }
    let temp = try SigmaOSStoreLocator().copyToTemporaryDirectory(copy)
    defer { try? SigmaOSStoreLocator().removeTemporaryCopy(temp) }
    let snapshot = try SigmaOSStoreReader(storeURL: temp).read(maxHistoryItems: 2_000)
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let summary = try await SigmaOSImportService(library: library, database: db).apply(snapshot)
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
}

private final class SQLTrace: @unchecked Sendable {
  private let lock = NSLock()
  private var entries: [(sql: String, onMain: Bool)] = []

  func record(_ sql: String, onMain: Bool) {
    lock.lock()
    entries.append((sql, onMain))
    lock.unlock()
  }

  func reset() -> [(sql: String, onMain: Bool)] {
    lock.lock()
    defer { lock.unlock() }
    let copy = entries
    entries.removeAll()
    return copy
  }
}
