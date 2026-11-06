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

  /// Arc one to one: each space a workspace (name, icon), pinned tabs locked, Today tabs after them, favorites as
  /// applets (not a "Favorites (Arc)" workspace), folders as paths, the last tab of a split view to the side.
  func testArcSpacesFavoritesFoldersAndSplitViews() throws {
    try fixture.makeArc()
    let payload = importer().read(browser: .arc, profile: nil, types: [.session], now: now)
    XCTAssertEqual(payload.succeeded, [.session], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Work", "Empty"], "an empty space still lands")
    XCTAssertEqual(payload.session.map(\.icon), ["💼", "🏠"], "emoji_v2, else the emoji's code point")

    XCTAssertEqual(payload.applets.map(\.url.absoluteString), ["https://calendar.example.com/", "https://mail.example.com/"])
    XCTAssertEqual(payload.applets.map(\.overriddenTitle), [nil, "Mail"])
    XCTAssertTrue(payload.applets.allSatisfy { $0.folders.isEmpty && !$0.displayInSideView })

    let work = payload.session[0].tabs
    XCTAssertEqual(work.map(\.url.absoluteString), ["https://docs.example.com/roadmap", "https://docs.example.com/old", "https://left.example.com/",
                                                   "https://right.example.com/", "https://arc.net/e/E1"])
    XCTAssertEqual(work.map(\.folders), [["Projects"], ["Projects", "Archive"], [], [], []])
    XCTAssertEqual(work.map(\.locked), [true, true, false, false, false])
    XCTAssertEqual(work.map(\.displayInSideView), [false, false, false, true, false])
    XCTAssertEqual(work[0].overriddenTitle, "Roadmap")
    XCTAssertEqual(work[4].overriddenTitle, "Board")
    XCTAssertEqual(ImportBrowser.arc.supportedTypes, [.session, .history, .cookies, .passwords, .extensions])
  }

  func testArcOtherProfileGetsItsOwnSpaces() throws {
    try fixture.makeArc()
    let data = try Data(contentsOf: fixture.locator.arcSidebarFile)
    let sidebar = try XCTUnwrap(ArcSidebarParser.sidebar(from: data, profileDirectoryName: "Profile 1"))
    XCTAssertEqual(sidebar.workspaces.map(\.title), ["Other profile"])
    XCTAssertEqual(sidebar.workspaces.first?.icon, "1.circle.fill")
    XCTAssertTrue(sidebar.applets.isEmpty, "favorites are per profile")
  }

  /// A damaged sidebar: items that list themselves or one above them, an item under two parents and an odd integer
  /// emoji come back as the pages there, each once, instead of recursing without end or trapping.
  func testArcDamagedSidebarDoesNotLoopOrTrap() throws {
    func tab(_ id: String, _ url: String) -> [String: Any] { ["id": id, "childrenIds": [], "data": ["tab": ["savedURL": url, "savedTitle": id]]] }
    let json: [String: Any] = ["sidebar": ["containers": [[
      "spaces": [["id": "s", "title": "Loop", "profile": ["default": [:]], "containerIDs": ["pinned", "p", "unpinned", "u"],
                  "customInfo": ["iconType": ["emoji": -1]]],
                 ["id": "t", "title": "Huge emoji", "profile": ["default": [:]], "containerIDs": ["unpinned", "u2"],
                  "customInfo": ["iconType": ["emoji": 5_000_000_000]]]],
      "items": [
        ["id": "p", "childrenIds": ["f", "p"], "data": ["itemContainer": [:]]],
        ["id": "f", "title": "Folder", "childrenIds": ["a", "f", "p", "g"], "data": ["list": [:]]],
        ["id": "g", "title": "Inner", "childrenIds": ["b", "f"], "data": ["list": [:]]],
        tab("a", "https://a.example.com/"), tab("b", "https://b.example.com/"),
        ["id": "u", "childrenIds": ["c", "c", "u"], "data": ["itemContainer": [:]]],
        tab("c", "https://c.example.com/"),
        ["id": "u2", "childrenIds": ["a"], "data": ["itemContainer": [:]]],
      ],
    ]]]]
    let sidebar = try XCTUnwrap(ArcSidebarParser.sidebar(from: JSONSerialization.data(withJSONObject: json), profileDirectoryName: "Default"))
    XCTAssertEqual(sidebar.workspaces.map(\.title), ["Loop", "Huge emoji"])
    XCTAssertEqual(sidebar.workspaces.map(\.icon), ["1.circle.fill", "2.circle.fill"], "no emoji from an out-of-range number")
    XCTAssertEqual(sidebar.workspaces[0].tabs.map(\.url.host), ["a.example.com", "b.example.com", "c.example.com"])
    XCTAssertEqual(sidebar.workspaces[1].tabs.map(\.url.host), ["a.example.com"])
  }

  /// Arc's own pages, Chrome's and extensions' pinned as tabs or favorites stay behind: only web pages come over.
  func testArcLeavesNonWebPagesBehind() throws {
    func tab(_ id: String, _ url: String) -> [String: Any] { ["id": id, "childrenIds": [], "data": ["tab": ["savedURL": url, "savedTitle": id]]] }
    let json: [String: Any] = ["sidebar": ["containers": [[
      "spaces": [["id": "s", "title": "Work", "profile": ["default": [:]], "containerIDs": ["pinned", "p"]]],
      "topAppsContainerIDs": [["default": [:]], "fav"],
      "items": [
        ["id": "p", "childrenIds": ["a", "b", "c", "d"], "data": ["itemContainer": [:]]],
        tab("a", "https://a.example.com/"), tab("b", "arc://settings"), tab("c", "chrome-extension://abc/options.html"),
        tab("d", "chrome://extensions"),
        ["id": "fav", "childrenIds": ["e", "f"], "data": ["itemContainer": [:]]],
        tab("e", "https://mail.example.com/"), tab("f", "chrome-extension://abc/popup.html"),
      ],
    ]]]]
    let sidebar = try XCTUnwrap(ArcSidebarParser.sidebar(from: JSONSerialization.data(withJSONObject: json), profileDirectoryName: "Default"))
    XCTAssertEqual(sidebar.workspaces.first?.tabs.map(\.url.absoluteString), ["https://a.example.com/"])
    XCTAssertEqual(sidebar.applets.map(\.url.absoluteString), ["https://mail.example.com/"])
  }

  func testArcScanSummary() throws {
    try fixture.makeArc()
    let scan = importer().scan(browser: .arc)
    XCTAssertEqual(scan.summary, "2 spaces · 2 pinned · 2 favorites")
    XCTAssertEqual(importer().scan(browser: .arc, counting: false).summary, "2 spaces · 2 pinned · 2 favorites", "the light scan reads the sidebar too")
  }

  // MARK: Zen

  /// Zen one to one: spaces in their order with names and icons, essentials → applets, pinned → locked (first), folders
  /// as paths, the second tab of a split to the side; empty tabs and `about:` pages skipped.
  func testZenSpacesEssentialsPinnedFoldersAndSplits() throws {
    try fixture.makeZen()
    XCTAssertEqual(fixture.locator.profiles(for: .zen).map(\.name), ["Default (release)"])
    let payload = importer().read(browser: .zen, profile: nil, types: [.session], now: now)
    XCTAssertEqual(payload.succeeded, [.session], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Work", "Personal"], "by position")
    XCTAssertEqual(payload.session.map(\.icon), ["💼", "heart.fill"], "Zen's own icons map to SF Symbols")
    XCTAssertEqual(payload.applets.map(\.url.host), ["mail.example.com", "calendar.example.com"])
    XCTAssertEqual(payload.applets.map(\.overriddenTitle), [nil, "Cal"])

    let work = payload.session[0].tabs
    XCTAssertEqual(work.map { $0.url.host ?? "" }, ["docs.example.com", "docs.example.com", "linear.example.com", "left.example.com", "right.example.com"])
    XCTAssertEqual(work.map(\.locked), [true, true, true, false, false])
    XCTAssertEqual(work.map(\.folders), [["Projects"], ["Projects", "Archive"], [], [], []])
    XCTAssertEqual(work.map(\.displayInSideView), [false, false, false, false, true])
    XCTAssertEqual(work[0].overriddenTitle, "Roadmap")
    XCTAssertEqual(payload.session[1].tabs.map(\.url.host), ["bank.example.com", "news.example.com"], "pinned first")
    XCTAssertEqual(importer().scan(browser: .zen).summary, "2 spaces · 4 pinned · 2 essentials")
  }

  /// Zen builds before `zen-sessions.jsonlz4` kept the same keys on the session file's window.
  func testZenFromAnOlderSessionFile() throws {
    try fixture.makeZen(sidebarFile: false)
    let payload = importer().read(browser: .zen, profile: nil, types: [.session], now: now)
    XCTAssertEqual(payload.session.map(\.title), ["Work", "Personal"], "\(payload.failures)")
    XCTAssertEqual(payload.applets.count, 2)
  }

  // MARK: Orion

  func testOrionHistoryBookmarksAndTabs() throws {
    try fixture.makeOrion()
    XCTAssertEqual(fixture.locator.profiles(for: .orion).map(\.name), ["Default"])
    let payload = importer().read(browser: .orion, profile: nil, types: [.history, .bookmarks, .session], now: now)
    XCTAssertEqual(payload.succeeded, [.history, .bookmarks, .session], "\(payload.failures)")
    XCTAssertEqual(payload.history.map(\.url), ["https://kagi.example.com/", "https://kagi.example.com/"])
    XCTAssertEqual(payload.history.first?.date, ISO8601DateFormatter().date(from: "2026-05-27T11:30:00Z"))
    let bookmarks = try XCTUnwrap(payload.bookmarks)
    XCTAssertEqual(bookmarks.bar.flatMap { $0.flattened() }.map(\.bookmark.url), ["https://kagi.example.com/"])
    XCTAssertEqual(bookmarks.other.flatMap { $0.flattened() }.map(\.folders), [["Reading"]])
    XCTAssertEqual(payload.session.map { $0.tabs.map(\.url.host) }, [["kagi.example.com", "news.example.com"]], "private windows skipped")
    XCTAssertEqual(payload.session.first?.tabs.map(\.locked), [true, false])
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

  /// A damaged `moz_bookmarks` (a row with no type or no parent) is read without those rows instead of hitting a fatal
  /// error.
  func testFirefoxBookmarksSkipRowsWithNullTypeOrParent() throws {
    try fixture.makeFirefox()
    let places = fixture.home.appendingPathComponent("Library/Application Support/Firefox/Profiles/abc.default-release/places.sqlite")
    let queue = try DatabaseQueue(path: places.path)
    try queue.write { db in
      try db.execute(sql: "INSERT INTO moz_bookmarks VALUES (20, NULL, 1, 3, 2, 'No type', 'n1'), (21, 1, 1, NULL, 0, 'No parent', 'n2')")
    }
    try queue.close()
    let payload = importer().read(browser: .firefox, profile: nil, types: [.bookmarks], now: now)
    XCTAssertEqual(payload.succeeded, [.bookmarks], "\(payload.failures)")
    XCTAssertEqual(payload.bookmarks?.bar.flatMap { $0.flattened() }.map(\.bookmark.title), ["Mozilla"])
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

  // MARK: Passwords & Keychain

  /// `Login Data` + `Login Data For Account`: never-save entries skipped, the first of a (site, user) kept, another key's
  /// value counted as undecryptable.
  func testChromiumPasswords() throws {
    try fixture.makeChrome()
    let payload = importer().read(browser: .chrome, profile: nil, types: [.passwords], now: now)
    XCTAssertEqual(payload.succeeded, [.passwords], "\(payload.failures)")
    XCTAssertEqual(payload.passwords.map(\.host), ["accounts.example.com", "github.com"])
    XCTAssertEqual(payload.passwords.map(\.username), ["ana@example.com", "octocat"])
    XCTAssertEqual(payload.passwords.map(\.password), ["hunter2", "s3cret"])
    XCTAssertEqual(payload.undecryptablePasswords, 1)
    XCTAssertEqual(try ChromiumImportReader.passwordCount(profile: fixture.url("Library/Application Support/Google/Chrome/Default")), 4)
  }

  func testKeychainIsAskedOnceForCookiesAndPasswords() throws {
    try fixture.makeChrome()
    let keys = CountingKeyProvider()
    _ = importer(keys).read(browser: .chrome, profile: nil, types: [.history, .bookmarks, .session, .extensions], now: now)
    XCTAssertEqual(keys.count, 0, "nothing but cookies and passwords asks")
    let events = EventLog()
    let payload = importer(keys).read(browser: .chrome, profile: nil, types: [.cookies, .passwords, .history], now: now, onEvent: { events.append($0) })
    XCTAssertEqual(keys.count, 1, "one prompt for both")
    XCTAssertEqual(payload.succeeded, [.cookies, .passwords, .history])
    XCTAssertEqual(events.all.filter { $0 == .askingKeychain }.count, 1)
    XCTAssertEqual(events.all.first, .reading(.history), "the kinds that never ask come first")
    XCTAssertEqual(events.all.filter { if case .reading = $0 { return true } else { return false } },
                   [.reading(.history), .reading(.cookies), .reading(.passwords)])
  }

  /// A "no" fails cookies and passwords (and only them), without asking twice.
  func testKeychainDenialOnlyFailsCookiesAndPasswordsAndAsksOnce() throws {
    try fixture.makeChrome()
    let keys = DenyingKeyProvider()
    let payload = importer(keys).read(browser: .chrome, profile: nil, types: [.history, .cookies, .passwords], now: now)
    XCTAssertEqual(payload.succeeded, [.history])
    XCTAssertEqual(payload.failures[.cookies], .keychainDenied)
    XCTAssertEqual(payload.failures[.passwords], .keychainDenied)
    XCTAssertEqual(payload.declined, [.cookies, .passwords])
    XCTAssertEqual(keys.count, 1)
  }

  /// A cookie store without encrypted values (or only expired ones) never brings the prompt up.
  func testNoKeychainPromptWithoutEncryptedValues() throws {
    try fixture.makeChrome()
    try fixture.database("Library/Application Support/Google/Chrome/Default/Network/Cookies") { db in
      try db.execute(sql: "DELETE FROM cookies WHERE length(encrypted_value) > 0 AND (expires_utc > ? OR is_persistent = 0)",
                     arguments: [BrowserImportFixtureHome.chromeTime(now)])
    }
    let keys = CountingKeyProvider()
    let payload = importer(keys).read(browser: .chrome, profile: nil, types: [.cookies], now: now)
    XCTAssertEqual(payload.cookies.map(\.name), ["unencrypted"], "\(payload.failures)")
    XCTAssertEqual(keys.count, 0)
  }

  func testCancelStopsBetweenKinds() throws {
    try fixture.makeChrome()
    let payload = importer().read(browser: .chrome, profile: nil, types: [.history, .bookmarks], now: now, isCancelled: { true })
    XCTAssertTrue(payload.succeeded.isEmpty)
    XCTAssertEqual(payload.failures, [.history: .cancelled, .bookmarks: .cancelled])
  }

  // MARK: Browsers, profiles, permissions

  func testNewChromiumBrowsers() {
    XCTAssertEqual(ImportBrowser.dia.safeStorageService, "Dia Safe Storage")
    XCTAssertEqual(ImportBrowser.comet.safeStorageService, "Comet Safe Storage")
    XCTAssertNil(ImportBrowser.atlas.safeStorageService, "Atlas keeps its key in OpenAI's own Keychain group")
    XCTAssertFalse(ImportBrowser.atlas.supportedTypes.contains(.cookies))
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("company.thebrowser.dia"), .dia)
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("ai.perplexity.comet"), .comet)
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("com.openai.atlas"), .atlas)
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("app.zen-browser.zen"), .zen)
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("com.kagi.kagimacOS"), .orion)
    XCTAssertEqual(ImportBrowser.zen.family, .firefox)
  }

  /// Dia's sign-in profile ("Embedded_SSO_Temp") isn't offered.
  func testDiaSkipsItsSignInProfile() throws {
    try fixture.makeDia()
    XCTAssertEqual(fixture.locator.profiles(for: .dia).map(\.name), ["Work"])
    let payload = importer().read(browser: .dia, profile: nil, types: [.history], now: now)
    XCTAssertEqual(payload.history.map(\.url), ["https://dia.example.com/"])
  }

  /// Atlas's real profile is `user-…`, the last used: listed first; profiles `Local State` names but that aren't on disk
  /// are skipped.
  func testAtlasProfilesComeFromLocalState() throws {
    try fixture.makeAtlas()
    let profiles = fixture.locator.profiles(for: .atlas)
    XCTAssertEqual(profiles.map(\.name), ["Person 1", "Your ChatGPT Atlas"])
    XCTAssertTrue(profiles[0].directory.lastPathComponent.hasPrefix("user-"))
    let payload = importer().read(browser: .atlas, profile: nil, types: [.history], now: now)
    XCTAssertEqual(payload.history.map(\.url), ["https://openai.com/", "https://chatgpt.com/"])
  }

  /// macOS 27 guards Chrome, Brave, Edge and Firefox: every kind needs the "access data from …" OK first, then the
  /// Keychain for cookies and passwords. Safari needs Full Disk Access; Arc and Zen nothing but the Keychain (Arc).
  func testPermissionsPerBrowserAndKind() {
    let saved = ImportBrowser.macOSProtectsBrowserData
    defer { ImportBrowser.macOSProtectsBrowserData = saved }
    ImportBrowser.macOSProtectsBrowserData = true
    XCTAssertEqual(ImportBrowser.chrome.permissions(for: .history), [.browserData])
    XCTAssertEqual(ImportBrowser.chrome.permissions(for: .cookies), [.browserData, .keychain])
    XCTAssertEqual(ImportBrowser.chrome.permissions(for: [.passwords, .cookies, .history]), [.browserData, .keychain])
    XCTAssertEqual(ImportBrowser.firefox.permissions(for: .cookies), [.browserData], "Firefox cookies aren't encrypted")
    XCTAssertEqual(ImportBrowser.arc.permissions(for: .session), [])
    XCTAssertEqual(ImportBrowser.arc.permissions(for: .passwords), [.keychain])
    XCTAssertEqual(ImportBrowser.zen.permissions(for: [.session, .cookies]), [])
    XCTAssertEqual(ImportBrowser.atlas.permissions(for: [.session, .history]), [])
    XCTAssertEqual(ImportBrowser.safari.permissions(for: [.history, .bookmarks]), [.fullDiskAccess])
    ImportBrowser.macOSProtectsBrowserData = false
    XCTAssertEqual(ImportBrowser.chrome.permissions(for: .cookies), [.keychain])
    XCTAssertFalse(ImportBrowser.chrome.dataFolderIsProtected)
  }

  /// The folders a Safari import asks the user to authorize: `~/Library/Safari` for history and bookmarks, the
  /// container for cookies and open tabs (`~/Library/Cookies` for cookies only there), only those the kinds need and
  /// only those that are there.
  func testSafariFoldersPerKind() throws {
    func folders(_ types: Set<ImportDataType>) -> [String] { fixture.locator.safariFolders(for: types).map(\.path) }
    let library = fixture.url("Library/Safari").path
    let container = fixture.url("Library/Containers/com.apple.Safari").path
    XCTAssertEqual(folders([.history, .cookies]), [], "no Safari on this Mac: nothing to ask for")
    try fixture.makeSafari()
    XCTAssertEqual(folders([.history]), [library])
    XCTAssertEqual(folders([.bookmarks, .history]), [library])
    XCTAssertEqual(folders([.cookies]), [container])
    XCTAssertEqual(folders([.session]), [container])
    XCTAssertEqual(folders(Set(ImportBrowser.safari.supportedTypes)), [library, container], "two picks at most")
    try FileManager.default.removeItem(atPath: container)
    try fixture.write(Data(), to: "Library/Cookies/Cookies.binarycookies")
    XCTAssertEqual(folders([.cookies]), [fixture.url("Library/Cookies").path],
                   "a Safari before its container keeps cookies in ~/Library/Cookies, kept private too")
  }

  func testChromeScanSummaryAndCounts() throws {
    try fixture.makeChrome()
    let scan = importer(CountingKeyProvider()).scan(browser: .chrome)
    XCTAssertEqual(scan.summary, "2 profiles · passwords · open tabs")
    XCTAssertEqual(scan.counts[.history], 2)
    XCTAssertEqual(scan.counts[.bookmarks], 5, "pages Dew can open")
    XCTAssertEqual(scan.counts[.passwords], 4)
    XCTAssertEqual(scan.counts[.cookies], 6, "sites with cookies, counted without the Keychain")
    XCTAssertEqual(scan.counts[.extensions], 1)
    XCTAssertFalse(scan.blocked)
  }

  func testMissingBrowserFailsEverything() {
    let payload = importer().read(browser: .brave, profile: nil, types: [.history, .cookies], now: now)
    XCTAssertTrue(payload.succeeded.isEmpty)
    XCTAssertEqual(payload.failures.count, 2)
  }

  func testDefaultBrowserMapping() {
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("com.google.Chrome"), .chrome)
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("com.microsoft.edgemac"), .edge)
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("COMPANY.thebrowser.Browser"), .arc)
    XCTAssertNil(ImportBrowser.forBundleIdentifier("com.sigmaos.sigmaos.macos"))
  }
}

/// Collects importer events (they're reported on the reading thread).
final class EventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [BrowserImportEvent] = []
  var all: [BrowserImportEvent] { lock.withLock { events } }
  func append(_ event: BrowserImportEvent) { lock.withLock { events.append(event) } }
}
