import GRDB
import XCTest
@testable import DewCore

@MainActor
final class BrowserImportApplierTests: XCTestCase {
  private var fixture: BrowserImportFixtureHome!
  private let now = BrowserImportFixtureHome.now

  override func setUp() async throws {
    fixture = try BrowserImportFixtureHome()
  }

  override func tearDown() async throws {
    fixture.remove()
  }

  private func read(_ browser: ImportBrowser, _ types: Set<ImportDataType>) -> BrowserImportPayload {
    BrowserImporter(locator: fixture.locator, keyProvider: StaticSafeStorageKeyProvider(password: BrowserImportFixtureHome.password))
      .read(browser: browser, profile: nil, types: types, now: now)
  }

  func testChromeImportWritesHistoryTagsWorkspacesAndCookies() async throws {
    try fixture.makeChrome()
    let payload = read(.chrome, [.history, .bookmarks, .session, .cookies, .extensions])
    let database = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    try await database.writer.write { db in
      try TagRecord(id: UUID().uuidString, name: "work", color: "red", sortKey: 0).insert(db)
    }
    var received: [HTTPCookie] = []
    let summary = try await BrowserImportApplier(library: library, database: database).apply(payload) { cookies in
      received += cookies
      return cookies.count
    }

    // History: 2 pages, 3 visits (chrome:// skipped).
    XCTAssertEqual(summary.historyItems, 2)
    XCTAssertEqual(summary.visits, 3)
    let example = try await database.writer.read { db in try HistoryItemRecord.filter(Column("url") == "https://example.com/").fetchOne(db) }
    XCTAssertEqual(example?.visitCount, 2)
    XCTAssertEqual(example?.visitCountScore, 200)
    XCTAssertEqual(example?.title, "Example")

    // Bookmarks: browser tag + folder tags (existing "work" reused), javascript: / chrome:// skipped.
    XCTAssertEqual(summary.bookmarks, 5)
    XCTAssertEqual(summary.tags, 2)
    let tags = try await database.writer.read { db in try TagRecord.order(Column("sortKey")).fetchAll(db) }
    XCTAssertEqual(tags.map(\.name), ["work", "chrome", "Research"])
    XCTAssertEqual(Set(tags.map(\.color)).count, 3, "new tags take the least-used colours")
    let paperTags = try await tagNames(of: "https://papers.example.com/1", in: database)
    XCTAssertEqual(paperTags, ["chrome", "Research", "work"])
    let recipeTags = try await tagNames(of: "https://recipes.example.com/", in: database)
    XCTAssertEqual(recipeTags, ["chrome"])
    let mail = try await database.writer.read { db in try HistoryItemRecord.filter(Column("url") == "https://mail.example.com/").fetchOne(db) }
    XCTAssertEqual(mail?.overriddenTitle, "Mail")
    let news = try await database.writer.read { db in try HistoryItemRecord.filter(Column("url") == "https://news.example.com/").fetchOne(db) }
    XCTAssertNil(news?.overriddenTitle, "3+ word titles don't rename the page")
    XCTAssertEqual(news?.title, "A long bookmark title here")

    // Workspaces: Favorites (bookmarks bar) + one per window.
    XCTAssertEqual(library.workspaces.map { $0.title ?? "" }, ["Favorites", "Chrome window 1", "Chrome window 2"])
    XCTAssertEqual(library.workspaces[0].icon, "⭐️")
    XCTAssertEqual(library.workspaces[0].tabs.compactMap { $0.url?.host }, ["mail.example.com", "news.example.com", "tracker.example.com", "papers.example.com"])
    XCTAssertEqual(library.workspaces[1].tabs.map(\.locked), [true, false])
    XCTAssertEqual(library.workspaces[1].tabs.first?.lockedURL?.absoluteString, "https://pinned.example.com/")
    XCTAssertEqual(summary.workspaces, 3)
    XCTAssertTrue(library.currentWorkspace === library.workspaces[0])

    // Cookies keep HttpOnly / SameSite / session-ness.
    XCTAssertEqual(summary.cookies, 5)
    let sid = try XCTUnwrap(received.first { $0.name == "sid" })
    XCTAssertTrue(sid.isHTTPOnly)
    XCTAssertTrue(sid.isSecure)
    XCTAssertEqual(sid.sameSitePolicy, .sameSiteStrict)
    XCTAssertEqual(sid.value, "secret-session-id")
    XCTAssertTrue(try XCTUnwrap(received.first { $0.name == "session_only" }).isSessionOnly)

    XCTAssertEqual(summary.extensions.map(\.id), [BrowserImportFixtureHome.extensionID])
    XCTAssertTrue(summary.detailText.contains("2 history items"), summary.detailText)
  }

  func testReimportDoesNotDuplicateHistoryOrTags() async throws {
    try fixture.makeChrome()
    let payload = read(.chrome, [.history, .bookmarks])
    let database = try AppDatabase.inMemory()
    let applier = BrowserImportApplier(library: BrowserLibrary(), database: database)
    _ = try await applier.apply(payload)
    let second = try await applier.apply(payload)
    XCTAssertEqual(second.visits, 0)
    XCTAssertEqual(second.tags, 0)
    let counts = try await database.writer.read { db in
      (try HistoryVisitRecord.fetchCount(db), try TagRecord.fetchCount(db), try HistoryItemTagRecord.fetchCount(db))
    }
    XCTAssertEqual(counts.0, 3)
    XCTAssertEqual(counts.1, 3)
    XCTAssertEqual(counts.2, 8)
  }

  func testArcFoldersBecomeFoldersAndFoldersInThemDividers() async throws {
    try fixture.makeArc()
    let library = BrowserLibrary()
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(read(.arc, [.session]))
    XCTAssertEqual(summary.workspaces, 2)
    let work = try XCTUnwrap(library.workspaces.first { $0.title == "Work" })
    let titles = work.tabs.map { $0.overriddenTitle ?? $0.url?.absoluteString ?? "" }
    XCTAssertEqual(titles, ["Roadmap", "https://docs.example.com/old", "https://left.example.com/", "https://right.example.com/", "Board"])
    XCTAssertEqual(work.folders.map(\.name), ["Projects"])
    let folder = try XCTUnwrap(work.folders.first)
    XCTAssertEqual(folder.dividers.map(\.name), ["Archive"], "a folder in a folder: a divider there")
    XCTAssertEqual(FolderLayout.membership(of: work.tabs[0]), FolderMembership(folderID: folder.id))
    XCTAssertEqual(FolderLayout.membership(of: work.tabs[1]), FolderMembership(folderID: folder.id, dividerID: folder.dividers[0].id))
    XCTAssertTrue(work.tabs[0].locked)
    XCTAssertNil(work.tabs[2].folderID)
    XCTAssertTrue(work.tabs[3].displayInSideView)
    XCTAssertTrue(work.secondaryTab === work.tabs[3])
    XCTAssertTrue(work.primaryTab === work.tabs[0])
  }

  func testLargeBookmarksBarDoesNotBecomeAWorkspace() async throws {
    let bar = (0..<30).map { ImportedBookmarkNode.bookmark(title: "Page \($0)", url: "https://site\($0).example.com/") }
    var payload = BrowserImportPayload(browser: .safari)
    payload.bookmarks = ImportedBookmarks(bar: bar, other: [])
    let library = BrowserLibrary()
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(payload)
    XCTAssertEqual(summary.bookmarks, 30)
    XCTAssertTrue(library.workspaces.isEmpty)
  }

  private func tagNames(of url: String, in database: AppDatabase) async throws -> [String] {
    try await database.writer.read { db in
      try String.fetchAll(db, sql: """
        SELECT tag.name FROM historyItemTag JOIN tag ON tag.id = historyItemTag.tagId JOIN historyItem ON historyItem.id = historyItemTag.itemId
        WHERE historyItem.url = ? ORDER BY tag.name COLLATE NOCASE
        """, arguments: [url])
    }
  }
}
