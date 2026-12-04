import GRDB
import XCTest
@testable import DewCore

/// Dew's own pages are `dew://` (a New Page is `dew://newpage`); SigmaOS's `sigma://` is read as Dew's, and SigmaOS's
/// link scheme `sigmaos://` is left as it is.
@MainActor
final class InternalPagesTests: XCTestCase {
  func testAPageKeepsSigmaOSsInternalAddressesAsDews() {
    let tab = BrowserTab(url: URL(string: "sigma://newpage?id=1"))
    XCTAssertEqual(tab.url?.absoluteString, "dew://newpage?id=1")
    tab.url = URL(string: "SIGMA://newpage")
    XCTAssertEqual(tab.url?.absoluteString, "dew://newpage")
    tab.url = URL(string: "sigmaos://open?x=1")
    XCTAssertEqual(tab.url?.absoluteString, "sigmaos://open?x=1", "SigmaOS's link scheme is its own")
    XCTAssertEqual(BrowserTab.newPageURL.absoluteString, "dew://newpage")
    XCTAssertTrue(BrowserTab.isInternal(URL(string: "dew://newpage")))
    XCTAssertTrue(BrowserTab.isInternal(URL(string: "sigma://newpage")))
    XCTAssertFalse(BrowserTab.isInternal(URL(string: "sigmaos://open")))
    XCTAssertTrue(BrowserTab.isNewPageAddress("sigma://newpage"))
    XCTAssertTrue(BrowserTab.isNewPageAddress("dew://newpage?x"))
    XCTAssertFalse(BrowserTab.isNewPageAddress("https://example.com/sigma://newpage"))
  }

  /// `dew://extensions` is Chromium's `chrome://extensions` (`EnginePages`): the engine loads `chrome://`, the page keeps
  /// and shows `dew://`, subpages and queries included; SigmaOS's `sigma://` reads as Dew's.
  func testExtensionsPageIsDewsUnderChromiumsAddress() {
    func engine(_ s: String) -> String { EnginePages.engineURL(URL(string: s)!).absoluteString }
    func app(_ s: String) -> String { EnginePages.appURL(URL(string: s)!).absoluteString }
    XCTAssertEqual(engine("dew://extensions"), "chrome://extensions")
    XCTAssertEqual(engine("dew://extensions/?id=abcdefghijklmnopabcdefghijklmnop"), "chrome://extensions/?id=abcdefghijklmnopabcdefghijklmnop")
    XCTAssertEqual(engine("dew://extensions/shortcuts"), "chrome://extensions/shortcuts")
    XCTAssertEqual(engine("DEW://Extensions/?errors=x"), "chrome://extensions/?errors=x")
    XCTAssertEqual(engine("sigma://extensions/shortcuts"), "chrome://extensions/shortcuts")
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
    XCTAssertTrue(EnginePages.isEnginePage(URL(string: "sigma://extensions")))
    XCTAssertFalse(EnginePages.isEnginePage(URL(string: "chrome://extensions")))
    XCTAssertFalse(EnginePages.isEnginePage(URL(string: "dew://newpage")))
  }

  /// A page typed, restored or synced as `chrome://extensions` or `sigma://extensions` is kept as `dew://extensions`.
  func testAPageKeepsTheExtensionsPageAsDews() {
    let tab = BrowserTab(url: URL(string: "chrome://extensions/"))
    XCTAssertEqual(tab.url?.absoluteString, "dew://extensions")
    tab.url = URL(string: "chrome://extensions/?id=abc")
    XCTAssertEqual(tab.url?.absoluteString, "dew://extensions/?id=abc")
    tab.url = URL(string: "sigma://extensions/shortcuts")
    XCTAssertEqual(tab.url?.absoluteString, "dew://extensions/shortcuts")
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

  /// A record with SigmaOS's `sigma://` is applied as `dew://`, and only `dew://` goes up.
  func testLiveSyncTakesSigmaAddressesAsDewsAndSendsDews() async throws {
    let server = FakeLiveServer()
    let a = await LiveMac("mac-a", server: server)
    let w = Fixture.workspace("W", in: a.library)
    Fixture.tab("https://example.com/", title: "Other", in: w)
    try await a.start()
    let id = UUID()
    server.inject(LiveSyncRecords.page, id.uuidString, device: "mac-old", create: true,
                  fields: ["workspace": w.id.uuidString, "url": "sigma://newpage", "title": "New Page", "order": 5])
    try await a.round()
    let page = try XCTUnwrap(w.tabs.first { $0.id == id })
    XCTAssertEqual(page.url?.absoluteString, "dew://newpage")
    // A New Page with a page under it is synced (a fresh one isn't).
    let child = Fixture.tab("https://example.com/child", title: "Child", in: w)
    child.parent = page
    page.overriddenTitle = "Renamed"
    try await a.round()
    XCTAssertEqual(server.row(LiveSyncRecords.page, id.uuidString)?.fields["url"] as? String, "dew://newpage")
  }

  /// A `sigma://newpage` address (a SigmaOS link from another app, or a synced record) opens Dew's `dew://newpage`,
  /// and the page keeps that.
  func testASigmaNewPageGoesToDewsNewPage() throws {
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "internal-\(UUID())")!))
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions, preferences: actions.preferences,
                             history: nil)
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://example.com/")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    runtime.navigate(tab, to: URL(string: "sigma://newpage")!)
    XCTAssertEqual(tab.url?.absoluteString, "dew://newpage")
    XCTAssertTrue(tab.isNewPage)
    XCTAssertNil(runtime.browser(for: tab), "a New Page has no engine page")
  }

  /// `dew://unpacked-extensions` typed over a web page (or opened in it by `dew`): Dew draws it, so the web page's engine
  /// page goes (its sound, its history), as for a New Page; a new tab of it never gets one.
  func testADewPageInPlaceOfAWebPageUnloadsIt() throws {
    XCTAssertEqual(DewPage.page(URL(string: "dew://unpacked-extensions")), .unpackedExtensions)
    XCTAssertEqual(DewPage.page(URL(string: "sigma://Unpacked-Extensions")), .unpackedExtensions)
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

  /// A page's link to `sigma://newpage` opens Dew's New Page in that page: `dew://newpage`, never loaded.
  func testALinkToSigmaNewPageOpensDewsNewPage() async throws {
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
    page.simulateNavigation(to: URL(string: "sigma://newpage")!, userGesture: true, isRedirect: false)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(tab.url?.absoluteString, "dew://newpage")
    XCTAssertNil(runtime.browser(for: tab))
  }
}
