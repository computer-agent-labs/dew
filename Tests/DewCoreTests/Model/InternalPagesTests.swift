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
