import GRDB
import XCTest
@testable import DewCore

/// Readers against fixture databases / files built in-test (no real browser data, no Keychain).
final class BrowserImportReaderTests: XCTestCase {
  private var fixture: BrowserImportFixtureHome!
  private let now = BrowserImportFixtureHome.now

  override func setUpWithError() throws {
    fixture = try BrowserImportFixtureHome()
  }

  override func tearDown() {
    fixture.remove()
  }

  private func importer(_ keys: any SafeStorageKeyProvider = StaticSafeStorageKeyProvider(password: BrowserImportFixtureHome.password)) -> BrowserImporter {
    BrowserImporter(locator: fixture.locator, keyProvider: keys)
  }

  // MARK: Chromium

  func testChromiumProfilesUseLocalStateNames() throws {
    try fixture.makeChrome()
    let profiles = fixture.locator.profiles(for: .chrome)
    XCTAssertEqual(profiles.map(\.name), ["Personal", "Work"])
    XCTAssertEqual(profiles.map { $0.directory.lastPathComponent }, ["Default", "Profile 1"])
    XCTAssertTrue(fixture.locator.hasData(for: .chrome))
    XCTAssertFalse(fixture.locator.hasData(for: .brave))
  }

  func testChromiumHistoryBookmarksAndExtensions() throws {
    try fixture.makeChrome()
    let payload = importer().read(browser: .chrome, profile: nil, types: [.history, .bookmarks, .extensions], now: now)
    XCTAssertEqual(payload.succeeded, [.history, .bookmarks, .extensions])
    XCTAssertTrue(payload.failures.isEmpty)

    XCTAssertEqual(payload.history.map(\.url), ["https://swift.org/documentation", "https://example.com/", "https://example.com/"])
    XCTAssertEqual(payload.history.first?.title, "Swift docs")
    XCTAssertEqual(payload.history.last!.date.timeIntervalSince1970, now.addingTimeInterval(-86_400).timeIntervalSince1970, accuracy: 0.001)

    let bookmarks = try XCTUnwrap(payload.bookmarks)
    XCTAssertEqual(bookmarks.bar.count, 4)
    let paper = bookmarks.bar.flatMap { $0.flattened() }.first { $0.bookmark.url == "https://papers.example.com/1" }
    XCTAssertEqual(paper?.folders, ["Work", "Research"])
    XCTAssertEqual(bookmarks.other.flatMap { $0.flattened() }.map(\.bookmark.title), ["Recipes", "Bookmarklet"])

    XCTAssertEqual(payload.extensions.map(\.id), [BrowserImportFixtureHome.extensionID])
    XCTAssertEqual(payload.extensions.first?.name, "Fixture Helper")
    XCTAssertEqual(payload.extensions.first?.iconFile?.lastPathComponent, "icon128.png")
  }

  /// Chrome 130+ (cookie DB v24): the 32-byte domain hash is stripped for every browser, session cookies stay
  /// session cookies, HttpOnly / SameSite survive.
  func testChromiumCookiesVersion24() throws {
    try fixture.makeChrome(cookieVersion: 24)
    try assertChromiumCookies(browser: .chrome)
  }

  func testChromiumCookiesBeforeVersion24() throws {
    try fixture.makeChrome(cookieVersion: 23)
    try assertChromiumCookies(browser: .chrome)
  }

  /// Edge's Keychain item is "Microsoft Edge Safe Storage" (the old importer asked for "Edge Safe Storage").
  func testSafeStorageServiceNames() {
    XCTAssertEqual(ImportBrowser.edge.safeStorageService, "Microsoft Edge Safe Storage")
    XCTAssertEqual(ImportBrowser.chrome.safeStorageService, "Chrome Safe Storage")
    XCTAssertEqual(ImportBrowser.brave.safeStorageService, "Brave Safe Storage")
    XCTAssertEqual(ImportBrowser.arc.safeStorageService, "Arc Safe Storage")
    XCTAssertNil(ImportBrowser.safari.safeStorageService)
    XCTAssertNil(ImportBrowser.firefox.safeStorageService)
  }

  func testEdgeCookiesFromItsOwnDirectory() throws {
    try fixture.makeChrome(root: "Library/Application Support/Microsoft Edge")
    try assertChromiumCookies(browser: .edge)
  }

  private func assertChromiumCookies(browser: ImportBrowser, file: StaticString = #filePath, line: UInt = #line) throws {
    let payload = importer().read(browser: browser, profile: nil, types: [.cookies], now: now)
    XCTAssertEqual(payload.succeeded, [.cookies], "\(payload.failures)", file: file, line: line)
    XCTAssertEqual(payload.undecryptableCookies, 1, file: file, line: line)
    let byName = Dictionary(uniqueKeysWithValues: payload.cookies.map { ($0.name, $0) })
    XCTAssertEqual(Set(byName.keys), ["sid", "session_only", "none_insecure", "none_secure", "unencrypted"], file: file, line: line)

    let sid = try XCTUnwrap(byName["sid"])
    XCTAssertEqual(sid.value, "secret-session-id", file: file, line: line)
    XCTAssertEqual(sid.domain, ".example.com", file: file, line: line)
    XCTAssertTrue(sid.isSecure, file: file, line: line)
    XCTAssertTrue(sid.isHTTPOnly, file: file, line: line)
    XCTAssertEqual(sid.sameSite, .strict, file: file, line: line)
    XCTAssertNotNil(sid.expiresDate, file: file, line: line)

    let session = try XCTUnwrap(byName["session_only"])
    XCTAssertNil(session.expiresDate, "session cookies must not arrive expired", file: file, line: line)
    XCTAssertEqual(session.sameSite, .lax, file: file, line: line)
    XCTAssertTrue(session.isHostOnly, file: file, line: line)
    let http = try XCTUnwrap(session.httpCookie)
    XCTAssertTrue(http.isSessionOnly, file: file, line: line)

    XCTAssertEqual(byName["none_insecure"]?.sameSite, .unspecified, file: file, line: line)
    XCTAssertEqual(byName["none_secure"]?.sameSite, LegacyCookie.SameSite.none, file: file, line: line)
    XCTAssertEqual(byName["unencrypted"]?.value, "plain-value", file: file, line: line)
  }

  func testCookieDecryptorRoundTripAndDomainHash() {
    let decryptor = ChromiumCookieDecryptor(password: "peanuts")
    XCTAssertEqual(decryptor.key.count, 16)
    let hashed = decryptor.encrypt("value=1", hostKey: ".example.com", hashPrefix: true)
    XCTAssertTrue(hashed.starts(with: Data("v10".utf8)))
    XCTAssertEqual(decryptor.decrypt(hashed, hostKey: ".example.com"), "value=1")
    XCTAssertEqual(decryptor.decrypt(decryptor.encrypt("plain", hostKey: ".example.com", hashPrefix: false), hostKey: ".example.com"), "plain")
    XCTAssertNil(ChromiumCookieDecryptor(password: "other").decrypt(hashed, hostKey: ".example.com"))
    XCTAssertNil(decryptor.decrypt(Data("v20xxxxxxxxxxxxxxxx".utf8), hostKey: ".example.com"))
  }

  func testChromeSessionHonoursOrderSelectionPinsAndClosures() throws {
    try fixture.makeChrome()
    let file = try XCTUnwrap(ChromeSessionParser.latestSessionFile(profile: fixture.url("Library/Application Support/Google/Chrome/Default")))
    let windows = try XCTUnwrap(ChromeSessionParser.parse(Data(contentsOf: file)))
    XCTAssertEqual(windows.map { $0.map(\.url) }, [
      ["https://pinned.example.com/", "chrome://newtab/", "https://first.example.com/"],
      ["https://second.example.com/"],
    ])
    XCTAssertEqual(windows[0].map(\.pinned), [true, false, false])
    XCTAssertEqual(windows[0][2].title, "First")

    let payload = importer().read(browser: .chrome, profile: nil, types: [.session], now: now)
    XCTAssertEqual(payload.session.map(\.title), ["Chrome window 1", "Chrome window 2"])
    XCTAssertEqual(payload.session.map(\.icon), ["1.circle.fill", "2.circle.fill"])
    XCTAssertEqual(payload.session[0].tabs.map(\.url.absoluteString), ["https://pinned.example.com/", "https://first.example.com/"])
    XCTAssertEqual(payload.session[0].tabs.map(\.locked), [true, false])
  }

  func testSNSSRejectsGarbageAndTruncation() {
    XCTAssertNil(ChromeSessionParser.parse(Data("nope".utf8)))
    var truncated = BrowserImportFixtureHome.snss([(0, le32(1) + le32(10)),
                                                   (6, BrowserImportFixtureHome.navigation(tab: 10, index: 0, url: "https://a.test/", title: "A"))])
    XCTAssertEqual(ChromeSessionParser.parse(truncated)?.first?.first?.url, "https://a.test/")
    truncated.removeLast(5)
    XCTAssertEqual(ChromeSessionParser.parse(truncated)?.count, 0)
  }

  // MARK: Arc

  func testArcSpacesFavoritesFoldersAndSplitViews() throws {
    try fixture.makeArc()
    let payload = importer().read(browser: .arc, profile: nil, types: [.session], now: now)
    XCTAssertEqual(payload.succeeded, [.session], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Favorites (Arc)", "Work"])
    XCTAssertEqual(payload.session.map(\.icon), ["⭐️", "💼"])

    let favorites = payload.session[0].tabs
    XCTAssertEqual(favorites.map(\.url.absoluteString), ["https://calendar.example.com/"])
    XCTAssertEqual(favorites.map(\.locked), [true])

    let work = payload.session[1].tabs
    XCTAssertEqual(work.map(\.url.absoluteString), ["https://docs.example.com/roadmap", "https://docs.example.com/old", "https://left.example.com/",
                                                   "https://right.example.com/", "https://arc.net/e/E1"])
    XCTAssertEqual(work.map(\.folderPath), ["Projects", "Projects/Archive", nil, nil, nil])
    XCTAssertEqual(work.map(\.locked), [true, true, false, false, false])
    XCTAssertEqual(work.map(\.displayInSideView), [false, false, false, true, false])
    XCTAssertEqual(work[0].overriddenTitle, "Roadmap")
    XCTAssertEqual(work[4].overriddenTitle, "Board")
    XCTAssertEqual(ImportBrowser.arc.supportedTypes, [.history, .cookies, .session, .extensions])
  }

  func testArcOtherProfileGetsItsOwnSpaces() throws {
    try fixture.makeArc()
    let data = try Data(contentsOf: fixture.locator.arcSidebarFile)
    let spaces = try XCTUnwrap(ArcSidebarParser.workspaces(from: data, profileDirectoryName: "Profile 1"))
    XCTAssertEqual(spaces.map(\.title), ["Other profile"])
    XCTAssertEqual(spaces.first?.icon, "1.circle.fill")
  }

  // MARK: Safari

  func testSafariReaders() throws {
    try fixture.makeSafari()
    let payload = importer().read(browser: .safari, profile: nil, types: [.history, .bookmarks, .cookies, .session], now: now)
    XCTAssertEqual(payload.succeeded, [.history, .bookmarks, .cookies, .session], "\(payload.failures)")

    XCTAssertEqual(payload.history.map(\.title), ["Apple again", "Apple"])
    XCTAssertEqual(payload.history.first!.date.timeIntervalSinceReferenceDate, now.timeIntervalSinceReferenceDate - 3540, accuracy: 0.001)

    let bookmarks = try XCTUnwrap(payload.bookmarks)
    XCTAssertEqual(bookmarks.bar.flatMap { $0.flattened() }.map(\.bookmark.url), ["https://bar.example.com/"])
    let other = bookmarks.other.flatMap { $0.flattened() }
    XCTAssertEqual(other.map(\.bookmark.title), ["Maps", "Read later"])
    XCTAssertEqual(other.map(\.folders), [["Travel"], ["Reading List"]])

    XCTAssertEqual(payload.cookies.map(\.name), ["session"])
    XCTAssertEqual(payload.cookies.first?.isSecure, true)
    XCTAssertEqual(payload.cookies.first?.isHTTPOnly, true)

    XCTAssertEqual(payload.session.map(\.title), ["Safari window 1", "Safari window 2"])
    XCTAssertEqual(payload.session.map { $0.tabs.map(\.url.host!) }, [["a.example.com", "b.example.com"], ["c.example.com"]])
  }

  func testSafariMissingDataIsReportedPerType() {
    let payload = importer().read(browser: .safari, profile: nil, types: [.history, .extensions], now: now)
    XCTAssertTrue(payload.succeeded.isEmpty)
    guard case .notFound = payload.failures[.history] else { return XCTFail("\(payload.failures)") }
    XCTAssertEqual(payload.failures[.extensions], .unsupported)
  }

  func testPermissionErrorsAreClassified() {
    let url = URL(fileURLWithPath: "/protected/History.db")
    let eperm = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError,
                        userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
    XCTAssertEqual(ImportFileAccess.classify(eperm, url: url), .permissionDenied(url.path))
    XCTAssertEqual(ImportFileAccess.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT)), url: url), .notFound(url.path))
  }

  // MARK: Firefox

  func testFirefoxProfilesPreferTheInstallDefault() throws {
    try fixture.makeFirefox()
    XCTAssertEqual(fixture.locator.profiles(for: .firefox).map(\.name), ["default-release", "default"])
  }

  func testFirefoxReaders() throws {
    try fixture.makeFirefox()
    let payload = importer().read(browser: .firefox, profile: nil, types: [.history, .bookmarks, .cookies, .session], now: now)
    XCTAssertEqual(payload.succeeded, [.history, .bookmarks, .cookies, .session], "\(payload.failures)")

    XCTAssertEqual(payload.history.map(\.url), ["https://mozilla.example.org/", "https://mozilla.example.org/"])

    let bookmarks = try XCTUnwrap(payload.bookmarks)
    XCTAssertEqual(bookmarks.bar.flatMap { $0.flattened() }.map(\.bookmark.title), ["Mozilla"])
    let other = bookmarks.other.flatMap { $0.flattened() }
    XCTAssertEqual(other.map(\.folders), [["Dev"], ["reading"]])

    let cookies = Dictionary(uniqueKeysWithValues: payload.cookies.map { ($0.name, $0) })
    XCTAssertEqual(Set(cookies.keys), ["seconds", "millis"])
    XCTAssertEqual(cookies["seconds"]?.expiresDate, cookies["millis"]?.expiresDate)
    XCTAssertEqual(cookies["seconds"]?.sameSite, .lax)
    XCTAssertEqual(cookies["millis"]?.sameSite, .strict)
    XCTAssertEqual(cookies["seconds"]?.isHTTPOnly, true)

    XCTAssertEqual(payload.session.count, 1)
    XCTAssertEqual(payload.session[0].tabs.map(\.url.absoluteString), ["https://one.example.org/", "https://two.example.org/"])
    XCTAssertEqual(payload.session[0].tabs.map(\.locked), [true, false])
  }

  /// Firefox has no Web Store extensions: the option isn't offered and asking for it fails fast (the old path hung).
  func testFirefoxExtensionsAreUnsupportedNotHanging() throws {
    try fixture.makeFirefox()
    XCTAssertFalse(ImportBrowser.firefox.supportedTypes.contains(.extensions))
    let payload = importer().read(browser: .firefox, profile: nil, types: [.extensions], now: now)
    XCTAssertEqual(payload.failures[.extensions], .unsupported)
  }

  /// A live browser's rows may still sit in its `-wal`: the copy takes the WAL (not the `-shm`) and SQLite recovers it.
  func testReadsRowsOnlyPresentInTheWriteAheadLog() throws {
    let directory = fixture.url("Library/Application Support/Firefox/Profiles/wal.default")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let pool = try DatabasePool(path: directory.appendingPathComponent("places.sqlite").path)
    try pool.write { db in
      try db.execute(sql: """
        CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR);
        CREATE TABLE moz_historyvisits (id INTEGER PRIMARY KEY, place_id INTEGER, visit_date INTEGER, visit_type INTEGER);
        """)
    }
    try pool.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
    try pool.write { db in
      try db.execute(sql: "INSERT INTO moz_places VALUES (1, 'https://wal.example.org/', 'In the WAL')")
      try db.execute(sql: "INSERT INTO moz_historyvisits VALUES (1, 1, ?, 1)", arguments: [Int64(now.timeIntervalSince1970 * 1_000_000)])
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("places.sqlite-wal").path))
    let visits = try FirefoxImportReader.history(profile: directory)
    XCTAssertEqual(visits.map(\.title), ["In the WAL"])
    try pool.close()
  }

  func testMozLz4RoundTrip() {
    let json = Data(String(repeating: "{\"windows\":[]}", count: 50).utf8)
    XCTAssertEqual(MozLz4.decode(MozLz4.encode(json)), json)
    XCTAssertNil(MozLz4.decode(Data("not lz4 at all".utf8)))
  }

  // MARK: Keychain

  func testKeychainIsOnlyAskedForCookies() throws {
    try fixture.makeChrome()
    let keys = CountingKeyProvider()
    _ = importer(keys).read(browser: .chrome, profile: nil, types: [.history, .bookmarks, .session, .extensions], now: now)
    XCTAssertEqual(keys.count, 0)
    _ = importer(keys).read(browser: .chrome, profile: nil, types: [.cookies], now: now)
    XCTAssertEqual(keys.count, 1)
  }

  func testKeychainDenialOnlyFailsCookies() throws {
    try fixture.makeChrome()
    let payload = importer(DenyingKeyProvider()).read(browser: .chrome, profile: nil, types: [.history, .cookies], now: now)
    XCTAssertEqual(payload.succeeded, [.history])
    XCTAssertEqual(payload.failures[.cookies], .keychainDenied)
  }

  func testMissingBrowserFailsEverything() {
    let payload = importer().read(browser: .brave, profile: nil, types: [.history, .cookies], now: now)
    XCTAssertTrue(payload.succeeded.isEmpty)
    XCTAssertEqual(payload.failures.count, 2)
  }

  func testDefaultBrowserMapping() {
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("com.microsoft.edgemac"), .edge)
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("COMPANY.thebrowser.Browser"), .arc)
    XCTAssertNil(ImportBrowser.forBundleIdentifier("com.sigmaos.sigmaos.macos"))
  }
}
