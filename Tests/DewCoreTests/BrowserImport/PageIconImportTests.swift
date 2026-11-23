import AppKit
import GRDB
import XCTest
@testable import DewCore

/// Imported pages keep their site icons (`ImportedPageIcons`): read from the browser's icon store by page, else by site,
/// and never at the cost of the import itself.
@MainActor
final class PageIconImportTests: XCTestCase {
  private var fixture: BrowserImportFixtureHome!
  private let now = BrowserImportFixtureHome.now
  private let chromeProfile = "Library/Application Support/Google/Chrome/Default"

  override func setUp() async throws {
    fixture = try BrowserImportFixtureHome()
  }

  override func tearDown() async throws {
    fixture.remove()
  }

  private func read(_ browser: ImportBrowser, _ types: Set<ImportDataType> = [.session, .bookmarks, .history]) -> BrowserImportPayload {
    BrowserImporter(locator: fixture.locator, keyProvider: StaticSafeStorageKeyProvider(password: BrowserImportFixtureHome.password))
      .read(browser: browser, profile: nil, types: types, now: now)
  }

  /// A small real PNG (`IconDecoding` decodes it).
  private static func png(_ size: Int = 32) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.setColor(NSColor.systemOrange, atX: 0, y: 0)
    return rep.representation(using: .png, properties: [:])!
  }

  /// Chrome's `Favicons`: first.example.com and mail.example.com have icons of their own; pinned.example.com and
  /// tracker.example.com only for other pages of the site (two of tracker's pages share one icon, a third has another);
  /// example.com (history) its own; a touch icon ranks below the favicon of the same page.
  private func makeChromeFavicons() throws {
    try fixture.database("\(chromeProfile)/Favicons") { db in
      try db.execute(sql: """
        CREATE TABLE favicons(id INTEGER PRIMARY KEY, url LONGVARCHAR NOT NULL, icon_type INTEGER DEFAULT 1);
        CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL, last_updated INTEGER DEFAULT 0,
          image_data BLOB, width INTEGER DEFAULT 0, height INTEGER DEFAULT 0, last_requested INTEGER DEFAULT 0);
        CREATE TABLE icon_mapping(id INTEGER PRIMARY KEY, page_url LONGVARCHAR NOT NULL, icon_id INTEGER);
        INSERT INTO favicons VALUES (1, 'https://first.example.com/favicon.ico', 1), (2, 'https://first.example.com/apple-touch.png', 2),
          (3, 'https://pinned.example.com/icon.png', 1), (4, 'https://mail.example.com/mail.ico', 1),
          (5, 'https://tracker.example.com/board.ico', 1), (6, 'https://tracker.example.com/other.ico', 1),
          (7, 'https://example.com/favicon.ico', 1), (8, 'chrome://theme/IDR_ICON', 1);
        INSERT INTO icon_mapping(page_url, icon_id) VALUES ('https://first.example.com/', 2), ('https://first.example.com/', 1),
          ('https://pinned.example.com/settings', 3), ('https://mail.example.com/', 4),
          ('https://tracker.example.com/board/1', 5), ('https://tracker.example.com/board/2', 5), ('https://tracker.example.com/x', 6),
          ('https://example.com/', 7), ('https://second.example.com/', 8);
        """)
      for (icon, width) in [(1, 16), (1, 32), (1, 64), (3, 16), (4, 32), (5, 32), (7, 32)] {
        try db.execute(sql: "INSERT INTO favicon_bitmaps(icon_id, image_data, width, height) VALUES (?, ?, ?, ?)",
                       arguments: [icon, Self.png(width), width, width])
      }
    }
  }

  func testChromiumPagesGetTheirIconByPageThenBySite() async throws {
    try fixture.makeChrome()
    try makeChromeFavicons()
    let payload = read(.chrome)
    let icons = payload.pageIcons
    func icon(_ page: String) -> String? { icons.iconURL(for: page)?.absoluteString }

    XCTAssertEqual(icon("https://first.example.com/"), "https://first.example.com/favicon.ico", "its own; the favicon over the touch icon")
    XCTAssertEqual(icon("https://mail.example.com/"), "https://mail.example.com/mail.ico")
    XCTAssertEqual(icon("https://pinned.example.com/"), "https://pinned.example.com/icon.png", "the site's: no icon of its own")
    XCTAssertEqual(icon("https://tracker.example.com/"), "https://tracker.example.com/board.ico", "the icon most of the site's pages have")
    XCTAssertEqual(icon("https://example.com/"), "https://example.com/favicon.ico")
    XCTAssertNil(icon("https://second.example.com/"), "a chrome:// icon isn't one Dew can load")
    XCTAssertNil(icon("https://recipes.example.com/"), "nothing for the site")
    // The 32 px bitmap of the first page's icon (of 16, 32 and 64).
    let first = try XCTUnwrap(icons.images[URL(string: "https://first.example.com/favicon.ico")!])
    XCTAssertEqual(NSBitmapImageRep(data: first)?.pixelsWide, 32)
    XCTAssertNotNil(icons.images[URL(string: "https://pinned.example.com/icon.png")!])

    // Applied: the open pages, the bar's Favorites workspace and history items carry them, and their images are in
    // Dew's icon store before any page loads.
    let database = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = FaviconStore(directory: fixture.url("DewFavicons"))
    _ = try await BrowserImportApplier(library: library, database: database, iconStore: store).apply(payload)
    func tab(_ page: String) -> BrowserTab? { library.workspacesArray.flatMap(\.tabs).first { $0.url?.absoluteString == page } }
    XCTAssertEqual(tab("https://first.example.com/")?.faviconURL?.absoluteString, "https://first.example.com/favicon.ico")
    XCTAssertEqual(tab("https://pinned.example.com/")?.faviconURL?.absoluteString, "https://pinned.example.com/icon.png")
    XCTAssertEqual(tab("https://mail.example.com/")?.faviconURL?.absoluteString, "https://mail.example.com/mail.ico", "a bookmark in Favorites")
    XCTAssertEqual(tab("https://tracker.example.com/")?.faviconURL?.absoluteString, "https://tracker.example.com/board.ico")
    XCTAssertNil(tab("https://second.example.com/")?.faviconURL)
    let history = try await database.writer.read { db in try HistoryItemRecord.filter(Column("url") == "https://example.com/").fetchOne(db) }
    XCTAssertEqual(history?.faviconURL, "https://example.com/favicon.ico")
    XCTAssertNotNil(store.load(URL(string: "https://first.example.com/favicon.ico")!))
    XCTAssertNotNil(store.load(URL(string: "https://mail.example.com/mail.ico")!))
  }

  /// An icon Dew already keeps (the engine's, from a visit) isn't replaced by the browser's.
  func testIconsAlreadyInDewAreKept() throws {
    let store = FaviconStore(directory: fixture.url("DewFavicons"))
    let url = URL(string: "https://first.example.com/favicon.ico")!
    let own = try XCTUnwrap(IconDecoding.image(from: Self.png(48)))
    XCTAssertTrue(store.save(own, for: url))
    let before = try Data(contentsOf: store.fileURL(for: url))
    var icons = ImportedPageIcons()
    icons.images[url] = Self.png(32)
    icons.images[URL(string: "https://new.example.com/favicon.ico")!] = Self.png(32)
    icons.images[URL(string: "https://broken.example.com/favicon.ico")!] = Data("not an image".utf8)
    XCTAssertEqual(BrowserImportApplier.storeIconImages(icons, in: store), 1)
    XCTAssertEqual(try Data(contentsOf: store.fileURL(for: url)), before)
  }

  /// No icon file, one that isn't a database, one with other tables, or one another connection holds locked: the
  /// import brings everything else just the same, without icons.
  func testAMissingLockedOrDamagedIconFileLeavesTheImportIntact() throws {
    try fixture.makeChrome()
    let plain = read(.chrome)
    XCTAssertTrue(plain.pageIcons.isEmpty)
    XCTAssertEqual(plain.succeeded, [.session, .bookmarks, .history])
    let favicons = fixture.url("\(chromeProfile)/Favicons")

    func assertIntact(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
      let payload = read(.chrome)
      XCTAssertEqual(payload.succeeded, plain.succeeded, label, file: file, line: line)
      XCTAssertTrue(payload.failures.isEmpty, label, file: file, line: line)
      XCTAssertEqual(payload.session, plain.session, label, file: file, line: line)
      XCTAssertEqual(payload.bookmarks, plain.bookmarks, label, file: file, line: line)
      XCTAssertEqual(payload.history, plain.history, label, file: file, line: line)
    }

    try fixture.write(Data("SQLite format 3\0 but damaged".utf8), to: "\(chromeProfile)/Favicons")
    assertIntact("damaged")
    XCTAssertTrue(read(.chrome).pageIcons.isEmpty)

    try FileManager.default.removeItem(at: favicons)
    try fixture.database("\(chromeProfile)/Favicons") { db in try db.execute(sql: "CREATE TABLE meta(key TEXT)") }
    assertIntact("other tables")

    try FileManager.default.removeItem(at: favicons)
    try makeChromeFavicons()
    // The browser holds the file locked meanwhile (a transaction left open across calls).
    var configuration = Configuration()
    configuration.allowsUnsafeTransactions = true
    let holder = try DatabaseQueue(path: favicons.path, configuration: configuration)
    try holder.inDatabase { db in try db.execute(sql: "BEGIN EXCLUSIVE") }
    assertIntact("locked")
    XCTAssertFalse(read(.chrome).pageIcons.isEmpty, "read from a copy, past the browser's lock")
    try holder.inDatabase { db in try db.execute(sql: "ROLLBACK") }
    try holder.close()

    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: favicons.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: favicons.path) }
    assertIntact("unreadable")
  }

  /// Firefox (and Zen): `favicons.sqlite`, a page's own icon by its size nearest 32 px, else the site's root favicon.
  func testFirefoxPagesGetTheirIconByPageThenBySite() throws {
    try fixture.makeFirefox()
    let profile = try XCTUnwrap(fixture.locator.profiles(for: .firefox).first)
    let queue = try DatabaseQueue(path: profile.directory.appendingPathComponent("favicons.sqlite").path)
    try queue.write { db in
      try db.execute(sql: """
        CREATE TABLE moz_icons(id INTEGER PRIMARY KEY, icon_url TEXT NOT NULL, fixed_icon_url_hash INTEGER NOT NULL DEFAULT 0,
          width INTEGER NOT NULL DEFAULT 0, root INTEGER NOT NULL DEFAULT 0, color INTEGER, expire_ms INTEGER NOT NULL DEFAULT 0, data BLOB);
        CREATE TABLE moz_pages_w_icons(id INTEGER PRIMARY KEY, page_url TEXT NOT NULL, page_url_hash INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE moz_icons_to_pages(page_id INTEGER NOT NULL, icon_id INTEGER NOT NULL, expire_ms INTEGER NOT NULL DEFAULT 0);
        INSERT INTO moz_pages_w_icons(id, page_url) VALUES (1, 'https://one.example.org/');
        """)
      for (id, url, width, root) in [(1, "https://one.example.org/b.png", 16, 0), (2, "https://one.example.org/b.png", 32, 0),
                                     (3, "https://one.example.org/b.png", 64, 0), (4, "https://two.example.org/favicon.ico", 32, 1)] {
        try db.execute(sql: "INSERT INTO moz_icons(id, icon_url, width, root, data) VALUES (?, ?, ?, ?, ?)",
                       arguments: [id, url, width, root, Self.png(width)])
      }
      try db.execute(sql: "INSERT INTO moz_icons_to_pages(page_id, icon_id) VALUES (1, 1), (1, 2), (1, 3)")
    }
    try queue.close()
    let icons = read(.firefox).pageIcons
    XCTAssertEqual(icons.iconURL(for: "https://one.example.org/")?.absoluteString, "https://one.example.org/b.png")
    XCTAssertEqual(icons.iconURL(for: "https://two.example.org/")?.absoluteString, "https://two.example.org/favicon.ico")
    let one = try XCTUnwrap(icons.images[URL(string: "https://one.example.org/b.png")!])
    XCTAssertEqual(NSBitmapImageRep(data: one)?.pixelsWide, 32)
  }
}
