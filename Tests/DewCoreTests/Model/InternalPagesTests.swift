import GRDB
import XCTest
@testable import DewCore

/// Dew's own pages are `dew://` (a New Page is `dew://newpage`). Another app's scheme (`other://`) is an address like
/// any other.
@MainActor
final class InternalPagesTests: XCTestCase {
  func testOtherSchemesAreKeptAsTheyAre() {
    let tab = BrowserTab(url: URL(string: "other://newpage?id=1"))
    XCTAssertEqual(tab.url?.absoluteString, "other://newpage?id=1")
    XCTAssertFalse(tab.isNewPage)
    tab.url = URL(string: "otherapp://open?x=1")
    XCTAssertEqual(tab.url?.absoluteString, "otherapp://open?x=1", "another app's link scheme is its own")
    XCTAssertEqual(BrowserTab.newPageURL.absoluteString, "dew://newpage")
    XCTAssertTrue(BrowserTab.isInternal(URL(string: "dew://newpage")))
    XCTAssertFalse(BrowserTab.isInternal(URL(string: "other://newpage")))
    XCTAssertFalse(BrowserTab.isInternal(URL(string: "otherapp://open")))
    XCTAssertFalse(BrowserTab.isNewPageAddress("other://newpage"))
    XCTAssertTrue(BrowserTab.isNewPageAddress("dew://newpage?x"))
    XCTAssertFalse(BrowserTab.isNewPageAddress("https://example.com/dew://newpage"))
  }

  /// `dew://extensions` is Chromium's `chrome://extensions` (`EnginePages`): the engine loads `chrome://`, the page keeps
  /// and shows `dew://`, subpages and queries included.
  func testExtensionsPageIsDewsUnderChromiumsAddress() {
    func engine(_ s: String) -> String { EnginePages.engineURL(URL(string: s)!).absoluteString }
    func app(_ s: String) -> String { EnginePages.appURL(URL(string: s)!).absoluteString }
    XCTAssertEqual(engine("dew://extensions"), "chrome://extensions")
    XCTAssertEqual(engine("dew://extensions/?id=abcdefghijklmnopabcdefghijklmnop"), "chrome://extensions/?id=abcdefghijklmnopabcdefghijklmnop")
    XCTAssertEqual(engine("dew://extensions/shortcuts"), "chrome://extensions/shortcuts")
    XCTAssertEqual(engine("DEW://Extensions/?errors=x"), "chrome://extensions/?errors=x")
    XCTAssertEqual(engine("other://extensions/shortcuts"), "other://extensions/shortcuts", "not Dew's address")
    XCTAssertEqual(engine("dew://newpage"), "dew://newpage", "Dew's own pages are never Chromium's")
    XCTAssertEqual(engine("dew://settings"), "dew://settings", "only extension management is mapped")
    XCTAssertEqual(engine("https://extensions.example.com/"), "https://extensions.example.com/")

    XCTAssertEqual(app("chrome://extensions/"), "dew://extensions", "Chromium's bare page as typed")
    XCTAssertEqual(app("chrome://extensions"), "dew://extensions")
    XCTAssertEqual(app("chrome://extensions/?id=abc"), "dew://extensions/?id=abc")
    XCTAssertEqual(app("chrome://extensions/shortcuts"), "dew://extensions/shortcuts")
    XCTAssertEqual(app("chrome://extensions/#x"), "dew://extensions/#x")
    XCTAssertEqual(app("CHROME://EXTENSIONS/"), "dew://extensions")
    XCTAssertEqual(app("chrome://settings/"), "chrome://settings/", "other Chromium pages keep their own address")
    XCTAssertEqual(app("chrome://extensions-internals/"), "chrome://extensions-internals/")
    XCTAssertEqual(app("chrome-extension://abc/popup.html"), "chrome-extension://abc/popup.html")
    for s in ["dew://extensions", "dew://extensions/?id=abc", "dew://extensions/shortcuts"] {
      XCTAssertEqual(app(engine(s)), s, "round trip \(s)")
    }

    XCTAssertTrue(EnginePages.isEnginePage(URL(string: "dew://extensions/?id=abc")))
    XCTAssertFalse(EnginePages.isEnginePage(URL(string: "other://extensions")))
    XCTAssertFalse(EnginePages.isEnginePage(URL(string: "chrome://extensions")))
    XCTAssertFalse(EnginePages.isEnginePage(URL(string: "dew://newpage")))
  }

  /// A page typed, restored or synced as `chrome://extensions` is kept as `dew://extensions`.
  func testAPageKeepsTheExtensionsPageAsDews() {
    let tab = BrowserTab(url: URL(string: "chrome://extensions/"))
    XCTAssertEqual(tab.url?.absoluteString, "dew://extensions")
    tab.url = URL(string: "chrome://extensions/?id=abc")
    XCTAssertEqual(tab.url?.absoluteString, "dew://extensions/?id=abc")
    tab.url = URL(string: "other://extensions/shortcuts")
    XCTAssertEqual(tab.url?.absoluteString, "other://extensions/shortcuts", "another app's address isn't Dew's")
    tab.url = URL(string: "chrome://flags/")
    XCTAssertEqual(tab.url?.absoluteString, "chrome://flags/")
    XCTAssertFalse(BrowserTab(url: URL(string: "dew://extensions")).isNewPage)
  }

  func testStoredPagesAreConvertedAtLaunch() throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v4-page-folders")
    try queue.write { db in
      try db.execute(sql: "INSERT INTO workspace (id, sortKey, title, isPrivate, autoClosing, showBadge, createdAt) VALUES ('w', 0, 'W', 0, 0, 0, 0)")
      for (id, url) in [("a", "sigma://newpage"), ("b", "sigmaos://open"), ("c", "https://example.com/")] {
        try db.execute(sql: "INSERT INTO tab (id, workspaceId, sortKey, url, createdAt) VALUES (?, 'w', 0, ?, 0)", arguments: [id, url])
      }
    }
    _ = try AppDatabase(queue)
    let urls = try queue.read { db in try String.fetchAll(db, sql: "SELECT url FROM tab ORDER BY id") }
    XCTAssertEqual(urls, ["dew://newpage", "sigmaos://open", "https://example.com/"])
  }

  /// Favorites got a table of their own after `v5-dew-pages`: `v7-dew-pages` converts theirs.
  func testStoredFavoritesAreConvertedAtLaunch() throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v6-live-sync")
    try queue.write { db in
      for (id, url) in [("a", "sigma://newpage"), ("b", "sigmaos://open"), ("c", "https://example.com/")] {
        try db.execute(sql: "INSERT INTO applet (id, sortKey, url, createdAt) VALUES (?, 0, ?, 0)", arguments: [id, url])
      }
    }
    _ = try AppDatabase(queue)
    let urls = try queue.read { db in try String.fetchAll(db, sql: "SELECT url FROM favorite ORDER BY id") }
    XCTAssertEqual(urls, ["dew://newpage", "sigmaos://open", "https://example.com/"])
  }

  /// A record with another app's address (`other://`) is applied as it is: an address, not a New Page. A used New Page
  /// (a page under it, renamed) goes up as `dew://newpage`.
  func testLiveSyncSendsAUsedNewPageAsDews() async throws {
    let server = FakeLiveServer()
    let a = await LiveMac("mac-a", server: server)
    let w = Fixture.workspace("W", in: a.library)
    Fixture.tab("https://example.com/", title: "Other", in: w)
    try await a.start()
    let id = UUID()
    server.inject(LiveSyncRecords.page, id.uuidString, device: "mac-old", create: true,
                  fields: ["workspace": w.id.uuidString, "url": "other://newpage", "title": "New Page", "order": 5])
    try await a.round()
    let page = try XCTUnwrap(w.tabs.first { $0.id == id })
    XCTAssertEqual(page.url?.absoluteString, "other://newpage")
    XCTAssertFalse(page.isNewPage)
    let newPage = Fixture.tab("dew://newpage", title: "New Page", in: w)
    let child = Fixture.tab("https://example.com/child", title: "Child", in: w)
    child.parent = newPage
    newPage.overriddenTitle = "Renamed"
    try await a.round()
    XCTAssertEqual(server.row(LiveSyncRecords.page, newPage.id.uuidString)?.fields["url"] as? String, "dew://newpage")
  }

  /// Typed in the address bar or the command bar, or opened, `other://newpage` is kept as it came, not as a New Page.
  func testATypedOrOpenedOtherNewPageIsNotDews() throws {
    let url = try XCTUnwrap(SearchNavigation.url(for: "other://newpage", engine: .google, forceSearch: false))
    XCTAssertEqual(url.absoluteString, "other://newpage")
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "internal-\(UUID())")!))
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions, preferences: actions.preferences,
                             history: nil)
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://example.com/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    runtime.navigate(tab, to: URL(string: "other://newpage")!)
    XCTAssertEqual(tab.url?.absoluteString, "other://newpage")
    XCTAssertFalse(tab.isNewPage)
  }

  /// `dew://unpacked-extensions` typed over a web page (or opened in it by `dew`): Dew draws it, so the web page's engine
  /// page goes (its sound, its history), as for a New Page; a new tab of it never gets one.
  func testADewPageInPlaceOfAWebPageUnloadsIt() throws {
    XCTAssertEqual(DewPage.page(URL(string: "dew://unpacked-extensions")), .unpackedExtensions)
    XCTAssertNil(DewPage.page(URL(string: "other://unpacked-extensions")), "not Dew's address")
    XCTAssertEqual(DewPage.page(URL(string: "dew://find-the-raccoon")), .findTheRaccoon, "the game's own page")
    XCTAssertNil(DewPage.page(URL(string: "dew://extensions")), "Chromium's page under Dew's name isn't one")
    XCTAssertNil(DewPage.page(URL(string: "https://unpacked-extensions.example.com/")))
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "internal-\(UUID())")!))
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions, preferences: actions.preferences,
                             history: nil)
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://example.com/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    XCTAssertNotNil(runtime.browser(for: tab))
    runtime.navigate(tab, to: DewPage.unpackedExtensions.url)
    XCTAssertEqual(tab.dewPage, .unpackedExtensions)
    XCTAssertTrue(tab.isNativePage)
    XCTAssertEqual(tab.userFacingTitle, "From folders on your Mac")
    XCTAssertNil(runtime.browser(for: tab), "the web page's engine page is gone")
    let fresh = try XCTUnwrap(actions.createTab(in: ws, url: DewPage.unpackedExtensions.url, switchToTab: true))
    XCTAssertNil(runtime.ensureBrowser(for: fresh), "never loaded in the engine")
  }

  /// A page's link to `dew://newpage` opens Dew's New Page in that page, never loaded; one to `other://newpage` doesn't.
  func testALinkToDewsNewPageOpensIt() async throws {
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "internal-\(UUID())")!))
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions, preferences: actions.preferences,
                             history: nil)
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://example.com/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let page = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    // The New Page opens on the next main-queue turn: one hop after it drains that work.
    func mainQueueHop() async { await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } } }
    page.simulateNavigation(to: URL(string: "other://newpage")!, userGesture: true, isRedirect: false)
    await mainQueueHop()
    XCTAssertFalse(tab.isNewPage, "another app's address isn't a New Page")
    XCTAssertNotNil(runtime.browser(for: tab))
    page.simulateNavigation(to: URL(string: "dew://newpage")!, userGesture: true, isRedirect: false)
    await mainQueueHop()
    XCTAssertEqual(tab.url?.absoluteString, "dew://newpage")
    XCTAssertNil(runtime.browser(for: tab))
  }
}
