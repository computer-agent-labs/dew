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
}
