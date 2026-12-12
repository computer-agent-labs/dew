import GRDB
import Security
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

  /// The browser's default profile (Chromium's `Default` folder) is listed first and flagged, whichever was used last:
  /// switching profiles in Chrome between two imports changes nothing.
  func testTheDefaultProfileDoesntFollowTheLastUsed() throws {
    try fixture.makeChrome()
    let root = "Library/Application Support/Google/Chrome"
    for lastUsed in ["Profile 1", "Default"] {
      try fixture.writeJSON(["profile": ["info_cache": ["Default": ["name": "Personal"], "Profile 1": ["name": "Work"]], "last_used": lastUsed]],
                            to: "\(root)/Local State")
      let profiles = fixture.locator.profiles(for: .chrome)
      XCTAssertEqual(profiles.map { $0.directory.lastPathComponent }, ["Default", "Profile 1"], lastUsed)
      XCTAssertEqual(profiles.map(\.isDefault), [true, false], lastUsed)
    }
  }

  /// Without a `Default` folder the oldest profile is the default: the first of `profiles_order` (profiles are added to it
  /// as they're made), else the lowest "Profile N" ("Profile 2" before "Profile 10").
  func testWithoutADefaultFolderTheOldestProfileIs() throws {
    let root = "Library/Application Support/Google/Chrome"
    for folder in ["Profile 2", "Profile 10", "Profile 3"] { try fixture.writeJSON(["profile": ["name": folder]], to: "\(root)/\(folder)/Preferences") }
    try fixture.writeJSON(["profile": ["info_cache": [:] as [String: Any], "last_used": "Profile 3", "profiles_order": ["Profile 10", "Profile 2", "Profile 3"]]],
                          to: "\(root)/Local State")
    XCTAssertEqual(fixture.locator.profiles(for: .chrome).first.map { [$0.directory.lastPathComponent: $0.isDefault] }, ["Profile 10": true])
    try fixture.writeJSON(["profile": ["info_cache": [:] as [String: Any], "last_used": "Profile 3"]], to: "\(root)/Local State")
    XCTAssertEqual(fixture.locator.profiles(for: .chrome).first.map { [$0.directory.lastPathComponent: $0.isDefault] }, ["Profile 2": true])
  }

  func testChromiumProfilesUseLocalStateNames() throws {
    try fixture.makeChrome()
    let profiles = fixture.locator.profiles(for: .chrome)
    XCTAssertEqual(profiles.map(\.name), ["Personal", "Work"])
    XCTAssertEqual(profiles.map { $0.directory.lastPathComponent }, ["Default", "Profile 1"])
    XCTAssertTrue(fixture.locator.hasData(for: .chrome))
    XCTAssertFalse(fixture.locator.hasData(for: .brave))
  }

  func testSearchEngineAcceptsOnlyRecognizedProviders() throws {
    try fixture.makeChrome()
    let profile = try XCTUnwrap(fixture.locator.profiles(for: .chrome).first).directory
    for (template, engine) in [("https://duckduckgo.com/?q={searchTerms}", SearchEngine.duckDuckGo as SearchEngine?),
                               ("{google:baseURL}search?q={searchTerms}", .google),
                               ("https://google.com.other.example/?q={searchTerms}", nil)] {
      let prefs = ["default_search_provider_data": ["template_url_data": ["url": template]]]
      try JSONSerialization.data(withJSONObject: prefs).write(to: profile.appendingPathComponent("Preferences"))
      XCTAssertEqual(ChromiumImportReader.searchEngine(profile: profile), engine)
    }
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
    XCTAssertEqual(try XCTUnwrap(paper?.bookmark.added).timeIntervalSince1970, now.timeIntervalSince1970 - 86_400, accuracy: 0.001)
    XCTAssertNil(bookmarks.bar.flatMap { $0.flattened() }.first?.bookmark.added, "no date_added: none")
    // The lasting `guid`s, for re-imports.
    XCTAssertEqual(paper?.bookmark.id, "00000000-0000-4000-8000-00000000000b")
    guard case let .folder(_, _, workID)? = bookmarks.bar.first(where: { if case .folder = $0 { return true } else { return false } }) else {
      return XCTFail("the Work folder")
    }
    XCTAssertEqual(workID, "00000000-0000-4000-8000-00000000000a")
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
    XCTAssertEqual(ImportBrowser.helium.safeStorageService, "Helium Storage Key", "Helium's own name (account \"Helium\")")
    XCTAssertEqual(ImportBrowser.ardia.safeStorageService, "Ardia Safe Storage", "Ardia's engine patch (account \"Ardia\")")
    XCTAssertNil(ImportBrowser.safari.safeStorageService)
    XCTAssertNil(ImportBrowser.firefox.safeStorageService)
    // A channel keys its browser's item (Chromium names it by branding, never by channel); Chromium and Whale their own.
    let channels: [(ImportBrowser, String?)] = [
      (.chromeBeta, "Chrome Safe Storage"), (.chromeCanary, "Chrome Safe Storage"), (.braveNightly, "Brave Safe Storage"),
      (.operaGX, "Opera Safe Storage"), (.edgeBeta, "Microsoft Edge Safe Storage"), (.edgeCanary, "Microsoft Edge Safe Storage"),
      (.vivaldiSnapshot, "Vivaldi Safe Storage"), (.chromium, "Chromium Safe Storage"), (.whale, "Whale Safe Storage"),
      (.librewolf, nil), (.waterfox, nil), (.floorp, nil),
    ]
    for (browser, service) in channels {
      XCTAssertEqual(browser.safeStorageService, service, "\(browser)")
    }
  }

  /// Each app is the case whose folder it keeps its data in (its row, its icon, the default browser's pick): a Chromium
  /// channel keeps a folder of its own, so it's a case of its own; Firefox's and Zen's channels share their
  /// `profiles.ini`, so they're Firefox and Zen. Orion RC stays out.
  func testBundleIdentifiersMatchTheCaseWhoseDataTheyKeep() {
    let ids: [(String, ImportBrowser?)] = [
      ("com.google.Chrome", .chrome), ("com.google.Chrome.beta", .chromeBeta), ("com.google.Chrome.dev", .chromeDev),
      ("com.google.Chrome.canary", .chromeCanary), ("org.chromium.Chromium", .chromium),
      ("io.ungoogled-software.ungoogled-chromium", .chromium),
      ("com.brave.Browser", .brave), ("com.brave.Browser.beta", .braveBeta), ("com.brave.Browser.nightly", .braveNightly),
      ("com.microsoft.edgemac", .edge), ("com.microsoft.edgemac.Beta", .edgeBeta), ("com.microsoft.edgemac.Dev", .edgeDev),
      ("com.microsoft.edgemac.Canary", .edgeCanary), ("com.operasoftware.Opera", .opera), ("com.operasoftware.OperaGX", .operaGX),
      ("com.vivaldi.Vivaldi.snapshot", .vivaldiSnapshot), ("com.naver.Whale", .whale),
      ("com.kagi.kagimacOS", .orion), ("com.kagi.kagimacOS.RC", nil),
      ("org.mozilla.firefoxdeveloperedition", .firefox), ("org.mozilla.nightly", .firefox), ("app.zen-browser.zen.twilight", .zen),
      ("net.librewolf.librewolf", .librewolf), ("io.gitlab.librewolf-community.librewolf", .librewolf),
      ("net.waterfox.waterfox", .waterfox), ("app.floorp.Floorp", .floorp),
    ]
    for (id, browser) in ids { XCTAssertEqual(ImportBrowser.forBundleIdentifier(id), browser, id) }
  }

  /// A channel or fork reads like the browser it's based on, from its own folder: Chrome's profiles (Opera GX's too,
  /// `Local State` and `Default`), its kinds, its windows named after the channel, not its browser.
  func testChannelsAndChromiumForksReadLikeChromeFromTheirOwnFolder() throws {
    let browsers: [ImportBrowser] = [.chromeBeta, .chromeDev, .chromeCanary, .chromium, .edgeBeta, .edgeDev, .edgeCanary, .braveBeta,
                                     .braveNightly, .operaGX, .vivaldiSnapshot, .whale]
    for browser in browsers {
      XCTAssertEqual(browser.family, .chromium, "\(browser)")
      XCTAssertEqual(browser.supportedTypes, browser.base.supportedTypes, "\(browser)")
      XCTAssertFalse(fixture.locator.hasData(for: browser), "\(browser): nothing yet")
      try fixture.makeChrome(root: browser.dataDirectoryPath)
      XCTAssertTrue(fixture.locator.hasData(for: browser), "\(browser)")
      let profiles = fixture.locator.profiles(for: browser)
      XCTAssertEqual(profiles.first?.isDefault, true, "\(browser)")
      XCTAssertEqual(Set(profiles.map(\.directory.lastPathComponent)), ["Default", "Profile 1"], "\(browser)")
      try assertChromiumCookies(browser: browser)
      let payload = importer().read(browser: browser, profile: nil, types: [.history, .bookmarks, .session], now: now)
      XCTAssertEqual(payload.succeeded, [.history, .bookmarks, .session], "\(browser): \(payload.failures)")
      XCTAssertEqual(payload.session.first?.title, "\(browser.displayName) window 1")
    }
  }

  /// LibreWolf, Waterfox and Floorp keep a Firefox's `profiles.ini` in their own folder: read like Firefox's, no Keychain.
  func testFirefoxForksReadLikeFirefoxFromTheirOwnFolder() throws {
    for browser: ImportBrowser in [.librewolf, .waterfox, .floorp] {
      XCTAssertEqual(browser.family, .firefox, "\(browser)")
      XCTAssertEqual(browser.supportedTypes, ImportBrowser.firefox.supportedTypes, "\(browser)")
      XCTAssertEqual(browser.permissions(for: [.cookies, .history]), [], "\(browser)")
      try fixture.makeFirefox(root: browser.dataDirectoryPath)
      XCTAssertEqual(fixture.locator.profiles(for: browser).first?.name, "default-release", "\(browser)")
      let payload = importer().read(browser: browser, profile: nil, types: [.history, .bookmarks, .cookies], now: now)
      XCTAssertEqual(payload.succeeded, [.history, .bookmarks, .cookies], "\(browser): \(payload.failures)")
      XCTAssertFalse(payload.history.isEmpty, "\(browser)")
    }
    XCTAssertTrue(fixture.locator.profiles(for: .firefox).isEmpty, "Firefox's own folder isn't theirs")
  }

  func testEdgeCookiesFromItsOwnDirectory() throws {
    try fixture.makeChrome(root: "Library/Application Support/Microsoft Edge")
    try assertChromiumCookies(browser: .edge)
  }

  /// Helium (ungoogled Chromium, `net.imput.helium`) keeps a Chrome-format profile in its own folder: everything a
  /// Chromium import reads comes from there.
  func testHeliumReadsLikeChromeFromItsOwnFolder() throws {
    try fixture.makeChrome(root: "Library/Application Support/net.imput.helium")
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("net.imput.helium"), .helium)
    XCTAssertTrue(fixture.locator.hasData(for: .helium))
    XCTAssertEqual(ImportBrowser.helium.supportedTypes, ImportBrowser.chrome.supportedTypes)
    try assertChromiumCookies(browser: .helium)
    let payload = importer().read(browser: .helium, profile: nil, types: [.history, .bookmarks, .session], now: now)
    XCTAssertEqual(payload.succeeded, [.history, .bookmarks, .session], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Helium window 1", "Helium window 2"])
  }

  /// Aside (Chromium by At Inc., `at.studio.AsideBrowser`) keeps a Chrome-format profile in `Application Support/Aside`,
  /// its cookie key in "Aside Safe Storage".
  func testAsideReadsLikeChromeFromItsOwnFolder() throws {
    try fixture.makeChrome(root: "Library/Application Support/Aside")
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("at.studio.AsideBrowser"), .aside)
    XCTAssertEqual(ImportBrowser.aside.safeStorageService, "Aside Safe Storage")
    XCTAssertTrue(fixture.locator.hasData(for: .aside))
    XCTAssertEqual(ImportBrowser.aside.supportedTypes, ImportBrowser.chrome.supportedTypes)
    try assertChromiumCookies(browser: .aside)
    let payload = importer().read(browser: .aside, profile: nil, types: [.history, .bookmarks, .session], now: now)
    XCTAssertEqual(payload.succeeded, [.history, .bookmarks, .session], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Aside window 1", "Aside window 2"])
  }

  /// Ardia (`com.ardia.browser`) keeps its engine's Chrome-format profiles in `Application Support/com.ardia.browser/
  /// Chromium`, read like Chrome's, and its tabs in its own `session.json` beside that folder (`testArdiaProfiles…`).
  func testArdiaReadsLikeChromeFromItsEngineFolder() throws {
    try fixture.makeArdia()
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("com.ardia.browser"), .ardia)
    XCTAssertTrue(fixture.locator.hasData(for: .ardia))
    XCTAssertEqual(ImportBrowser.ardia.supportedTypes, ImportBrowser.chrome.supportedTypes)
    try assertChromiumCookies(browser: .ardia)
    let payload = importer().read(browser: .ardia, profile: nil, types: [.history, .bookmarks], now: now)
    XCTAssertEqual(payload.succeeded, [.history, .bookmarks], "\(payload.failures)")
  }

  /// Ardia's profiles are Arc's spaces: those on the imported folder become workspaces (name, emoji), pinned rows and
  /// pinned groups pinned (a group in a group by its path), open groups folders (an unnamed one "Group 1", for Dew Agent to
  /// name), the last pane of a split to the side, pins at their pinned address with their custom names. Top Apps tiles
  /// are favorites, once each across the profiles sharing them, a tile folder's flattened; a profile on the same data
  /// with Top Apps of its own gets them as pinned pages in a "More favorites" folder at its top. A profile with no window
  /// brings its parked pins. Another folder's profile, a blank tab and a private profile stay out. The profile picker
  /// shows Ardia's names, the summary Ardia's words.
  func testArdiaProfilesTopAppsPinnedGroupsAndSplits() throws {
    try fixture.makeArdia()
    XCTAssertEqual(fixture.locator.profiles(for: .ardia).map(\.name), ["Personal", "Work"], "Ardia's names, not Local State's")
    let payload = importer().read(browser: .ardia, profile: nil, types: [.session], now: now)
    XCTAssertEqual(payload.succeeded, [.session], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Personal", "Side project", "Travel"])
    XCTAssertEqual(payload.session.map(\.icon), ["🏠", "🌱", "3.circle.fill"], "an icon that's neither emoji nor symbol is numbered")
    XCTAssertEqual(payload.favorites.map(\.url.host), ["github.com", "mail.example.com", "calendar.example.com"],
                   "Side project's mirrors count once; Travel's own Top Apps aren't applets")
    XCTAssertTrue(payload.favorites.allSatisfy { $0.folders.isEmpty && $0.pinned })

    let personal = payload.session[0].tabs
    XCTAssertEqual(personal.map { $0.url.absoluteString }, [
      "https://news.example.com/", "https://docs.example.com/swift", "https://swift.example.com/", "https://spec.example.com/html",
      "https://wiki.example.com/Dew", "https://example.com/", "https://iana.example.com/", "https://ietf.example.com/",
      "https://left.example.com/", "https://right.example.com/"])
    XCTAssertEqual(personal.map(\.pinned), [true, true, true, true, false, false, false, false, false, false])
    XCTAssertEqual(personal.map(\.folders), [[], ["Docs"], ["Docs"], ["Docs", "Specs"], [], ["Group 1"], ["Research"], ["Research"], [], []])
    XCTAssertEqual(personal.map(\.folderIsUnnamed), [false, false, false, false, false, true, false, false, false, false])
    XCTAssertEqual(personal.map(\.displayInSideView), [false, false, false, false, false, false, false, false, false, true])
    XCTAssertEqual(personal[0].overriddenTitle, "Hacker News")
    XCTAssertNil(personal[0].title, "the pin had moved on to a thread: not its title at the pin's address")
    XCTAssertEqual(personal[1].title, "Swift docs")
    XCTAssertEqual(payload.favorites[1].title, "Mail", "a pin still at its address keeps its title")
    XCTAssertEqual(payload.session[1].tabs.map { "\($0.url.host ?? "") \($0.pinned)" }, ["video.example.com true", "encyclopedia.example.com false"])
    XCTAssertEqual(payload.session[2].tabs.map { "\($0.url.host ?? "") \($0.folders)" },
                   ["weather.example.com [\"More favorites\"]", "maps.example.com []", "trip.example.com [\"Trips\"]"],
                   "parked pins, its own Top App in Favorites, its group a locked folder")
    XCTAssertTrue(payload.session[2].tabs.allSatisfy(\.pinned))
    XCTAssertEqual(importer().scan(browser: .ardia).summary, "3 profiles · 8 pinned · 3 top apps")
    XCTAssertEqual(ImportDataType.session.title(for: .ardia), "Profiles, pinned tabs & top apps")

    let work = try XCTUnwrap(fixture.locator.profiles(for: .ardia).first { $0.name == "Work" })
    let other = importer().read(browser: .ardia, profile: work, types: [.session], now: now)
    XCTAssertEqual(other.session.map(\.title), ["Work"])
    XCTAssertEqual(other.session.first?.tabs.map(\.url.host), ["figma.example.com", "notion.example.com"])
    XCTAssertEqual(other.favorites.map(\.url.host), ["linear.example.com"])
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
    XCTAssertEqual(byName["none_secure"]?.sameSite, CookieRecord.SameSite.none, file: file, line: line)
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

  func testChromeSessionHonorsOrderSelectionPinsAndClosures() throws {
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
    XCTAssertEqual(payload.session[0].tabs.map(\.pinned), [true, false])
  }

  /// Chrome 157's tab groups (commands 25 / 27) and split views (36), laid out as a real session file has them: a
  /// named group, an unnamed one ("Group 2" in its window), a group that was left, and a split view.
  func testChromeTabGroupsBecomeFoldersAndSplitViewsSidePages() throws {
    func token(_ byte: UInt8) -> [UInt8] { [UInt8](repeating: byte, count: 16) }
    func member(_ tab: UInt32, _ token: [UInt8], _ inIt: Bool = true) -> [UInt8] { le32(tab) + le32(0) + token + [inIt ? 1 : 0] + [UInt8](repeating: 0, count: 7) }
    func metadata(_ token: [UInt8], _ title: String) -> [UInt8] {
      let units = Array(title.utf16).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
      let body = token + le32(UInt32(title.utf16.count)) + units + [UInt8](repeating: 0, count: (4 - units.count % 4) % 4) + le32(1) + le32(0)
      return le32(UInt32(body.count)) + body
    }
    var commands: [(UInt8, [UInt8])] = []
    let urls = ["https://a.test/", "https://b.test/", "https://c.test/", "https://d.test/", "https://e.test/", "https://f.test/"]
    for (index, url) in urls.enumerated() {
      commands.append((0, le32(1) + le32(UInt32(10 + index))))
      commands.append((6, BrowserImportFixtureHome.navigation(tab: UInt32(10 + index), index: 0, url: url, title: "T\(index)")))
    }
    commands += [(25, member(11, token(0xA1))), (25, member(12, token(0xA1))), (27, metadata(token(0xA1), "Research")),
                 (25, member(13, token(0xB2))), (25, member(10, token(0xC3))), (25, member(10, token(0xC3), false)),
                 (36, member(14, token(0xD4))), (36, member(15, token(0xD4)))]
    let windows = try XCTUnwrap(ChromeSessionParser.parse(BrowserImportFixtureHome.snss(commands)))
    XCTAssertEqual(windows.first?.map(\.group), [nil, "Research", "Research", "Group 1", nil, nil])
    XCTAssertEqual(windows.first?.map { $0.split != nil }, [false, false, false, false, true, true])

    let workspace = try XCTUnwrap(BrowserImporter.windowWorkspaces(browser: .chrome, chromeWindows: windows).first)
    XCTAssertEqual(workspace.tabs.map(\.folders), [[], ["Research"], ["Research"], ["Group 1"], [], []])
    XCTAssertEqual(workspace.tabs.map(\.displayInSideView), [false, false, false, false, false, true], "the split view's second page goes to the side")
    XCTAssertEqual(workspace.tabs.map(\.folderIsUnnamed), [false, false, false, true, false, false], "Group 1 is for Dew Agent to name")
    // Opera's unnamed groups are its automatic Tab Islands: no folder; a named island is one.
    for browser: ImportBrowser in [.opera, .operaGX] {
      let opera = try XCTUnwrap(BrowserImporter.windowWorkspaces(browser: browser, chromeWindows: windows).first)
      XCTAssertEqual(opera.tabs.map(\.folders), [[], ["Research"], ["Research"], [], [], []], "\(browser)")
    }
  }

  /// Firefox 160's session: tab groups in `window.groups` (one unnamed) with `tab.groupId`, a split view by
  /// `tab.splitViewId`, as Firefox wrote them.
  func testFirefoxTabGroupsBecomeFoldersAndSplitViewsSidePages() throws {
    func tab(_ url: String, group: String? = nil, split: Int? = nil) -> [String: Any] {
      var tab: [String: Any] = ["entries": [["url": url, "title": url]], "index": 1]
      if let group { tab["groupId"] = group }
      if let split { tab["splitViewId"] = split }
      return tab
    }
    let session: [String: Any] = ["windows": [[
      "groups": [["id": "1794435289530-86", "name": "Code", "color": "blue", "collapsed": false],
                 ["id": "1794435291040-95", "name": "", "color": "purple", "collapsed": false]],
      "splitViews": [["id": 1, "numberOfTabs": 2]],
      "tabs": [tab("https://rust-lang.org/", group: "1794435289530-86"), tab("https://www.python.org/", group: "1794435289530-86"),
               tab("https://en.wikipedia.org/wiki/Paris", group: "1794435291040-95"),
               tab("https://www.apple.com/mac/", split: 1), tab("https://www.iana.org/", split: 1)],
    ] as [String: Any]]]
    let windows = try FirefoxImportReader.session(data: MozLz4.encode(JSONSerialization.data(withJSONObject: session)))
    let workspace = try XCTUnwrap(BrowserImporter.windowWorkspaces(browser: .firefox, chromeWindows: windows).first)
    XCTAssertEqual(workspace.tabs.map(\.folders), [["Code"], ["Code"], ["Group 1"], [], []])
    XCTAssertEqual(workspace.tabs.map(\.displayInSideView), [false, false, false, false, true])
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

  /// Arc one to one: each space a workspace (name, icon), pinned tabs pinned, Today tabs after them, favorites as
  /// favorites (not a "Favorites (Arc)" workspace), folders as paths, the last tab of a split view to the side.
  func testArcSpacesFavoritesFoldersAndSplitViews() throws {
    try fixture.makeArc()
    let payload = importer().read(browser: .arc, profile: nil, types: [.session], now: now)
    XCTAssertEqual(payload.succeeded, [.session], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Work", "Empty"], "an empty space still lands")
    XCTAssertEqual(payload.session.map(\.icon), ["💼", "🏠"], "emoji_v2, else the emoji's code point")

    XCTAssertEqual(payload.favorites.map(\.url.absoluteString), ["https://calendar.example.com/", "https://mail.example.com/"])
    XCTAssertEqual(payload.favorites.map(\.overriddenTitle), [nil, "Mail"])
    XCTAssertTrue(payload.favorites.allSatisfy { $0.folders.isEmpty && !$0.displayInSideView })

    let work = payload.session[0].tabs
    XCTAssertEqual(work.map(\.url.absoluteString), ["https://docs.example.com/roadmap", "https://docs.example.com/old", "https://left.example.com/",
                                                   "https://right.example.com/", "https://arc.net/e/E1"])
    XCTAssertEqual(work.map(\.folders), [["Projects"], ["Projects", "Archive"], [], [], []])
    XCTAssertEqual(work.map(\.pinned), [true, true, false, false, false])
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
    XCTAssertTrue(sidebar.favorites.isEmpty, "favorites are per profile")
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
    XCTAssertEqual(sidebar.favorites.map(\.url.absoluteString), ["https://mail.example.com/"])
  }

  func testArcScanSummary() throws {
    try fixture.makeArc()
    let scan = importer().scan(browser: .arc)
    XCTAssertEqual(scan.summary, "2 spaces · 2 pinned · 2 favorites")
    XCTAssertEqual(importer().scan(browser: .arc, counting: false).summary, "2 spaces · 2 pinned · 2 favorites", "the light scan reads the sidebar too")
  }

  // MARK: Zen

  /// Zen one to one: spaces in their order with names and icons, essentials → favorites, pinned → pinned (first), folders
  /// as paths, the second tab of a split to the side; empty tabs and `about:` pages skipped.
  func testZenSpacesEssentialsPinnedFoldersAndSplits() throws {
    try fixture.makeZen()
    XCTAssertEqual(fixture.locator.profiles(for: .zen).map(\.name), ["Default (release)"])
    let payload = importer().read(browser: .zen, profile: nil, types: [.session], now: now)
    XCTAssertEqual(payload.succeeded, [.session], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Work", "Personal"], "by position")
    XCTAssertEqual(payload.session.map(\.icon), ["💼", "heart.fill"], "Zen's own icons map to SF Symbols")
    XCTAssertEqual(payload.favorites.map(\.url.host), ["mail.example.com", "calendar.example.com"])
    XCTAssertEqual(payload.favorites.map(\.overriddenTitle), [nil, "Cal"])

    let work = payload.session[0].tabs
    XCTAssertEqual(work.map { $0.url.host ?? "" }, ["docs.example.com", "docs.example.com", "linear.example.com", "left.example.com", "right.example.com"])
    XCTAssertEqual(work.map(\.pinned), [true, true, true, false, false])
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
    XCTAssertEqual(payload.favorites.count, 2)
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
    XCTAssertNil(bookmarks.bar.flatMap { $0.flattened() }.first?.bookmark.id, "Orion's short ids aren't kept: they may come back")
    XCTAssertEqual(payload.session.map { $0.tabs.map(\.url.host) }, [["kagi.example.com", "news.example.com"]], "private windows skipped")
    XCTAssertEqual(payload.session.first?.tabs.map(\.pinned), [true, false])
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
    XCTAssertEqual(other.map(\.bookmark.title), ["Maps"])
    XCTAssertEqual(other.map(\.folders), [["Travel"]])
    XCTAssertEqual(other.first?.bookmark.id, "22222222-2222-4222-8222-222222222222", "its WebBookmarkUUID")
    guard case let .folder(_, _, travelID)? = bookmarks.other.first else { return XCTFail("Travel") }
    XCTAssertEqual(travelID, "11111111-1111-4111-8111-111111111111")
    // The Reading List is its own list (to Unsorted), each with when it was added.
    let reading = bookmarks.readingList.flatMap { $0.flattened() }
    XCTAssertEqual(reading.map(\.bookmark.title), ["Read later", "Read soon"])
    XCTAssertEqual(reading.map { $0.bookmark.added?.timeIntervalSince1970 ?? 0 },
                   [now.addingTimeInterval(-40 * 86_400).timeIntervalSince1970, now.addingTimeInterval(-3_600).timeIntervalSince1970])

    XCTAssertEqual(payload.cookies.map(\.name), ["session"])
    XCTAssertEqual(payload.cookies.first?.isSecure, true)
    XCTAssertEqual(payload.cookies.first?.isHTTPOnly, true)

    XCTAssertEqual(payload.session.map(\.title), ["Safari window 1", "Safari window 2"])
    XCTAssertEqual(payload.session.map { $0.tabs.map(\.url.host!) }, [["a.example.com", "b.example.com"], ["c.example.com"]])
  }

  /// SafariTabs.db as Safari 26 writes it: each window's own unnamed group ("Local", hidden), a window showing a named
  /// Tab Group, the named group under the root (with its own sub-list), the hidden "pinned" folder, and a profile
  /// folder. Each window comes in with its own tabs (also one showing a named group), named groups by name, and the
  /// pinned tabs pinned at the start of the first.
  func testSafariWindowsNamedTabGroupsAndPinnedTabs() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("SafariTabs-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: file) }
    let queue = try DatabaseQueue(path: file.path)
    try queue.write { db in
      try db.execute(sql: """
        CREATE TABLE bookmarks (id INTEGER PRIMARY KEY, special_id INTEGER, parent INTEGER, type INTEGER, title TEXT, url TEXT,
          hidden INTEGER, order_index INTEGER, deleted INTEGER, subtype INTEGER);
        CREATE TABLE windows (id INTEGER PRIMARY KEY, active_tab_group_id INTEGER, is_last_session INTEGER, local_tab_group_id INTEGER);
        INSERT INTO bookmarks VALUES (0, 0, NULL, 1, 'Root', NULL, 0, 0, 0, 0), (2, 0, NULL, 1, 'pinned', NULL, 1, 0, 0, 0),
          (4, 0, NULL, 1, 'recentlyClosed', NULL, 1, 0, 0, 0), (5, 0, 0, 1, '', NULL, 0, 0, 0, 2),
          (15, 0, NULL, 1, 'Local', NULL, 1, 0, 0, 0), (18, 0, NULL, 1, 'Local', NULL, 1, 0, 0, 0), (37, 0, NULL, 1, 'Local', NULL, 1, 0, 0, 0),
          (40, 0, 0, 1, 'Trip', NULL, 0, 1, 0, 0), (41, 0, 40, 1, 'TopScopedBookmarkList', NULL, 0, 0, 0, 1),
          (50, 0, 5, 1, 'Work', NULL, 0, 0, 0, 0),
          (26, 0, 2, 0, 'Mac', 'https://www.apple.com/mac/', 0, 0, 0, 0),
          (20, 0, 18, 0, 'Example', 'https://example.com/', 0, 0, 0, 0), (21, 0, 18, 0, 'Dew', 'https://en.wikipedia.org/wiki/Dew', 0, 1, 0, 0),
          (22, 0, 18, 0, 'Gone', 'https://gone.example.com/', 0, 2, 1, 0), (23, 0, 37, 0, 'MDN', 'https://developer.mozilla.org/', 0, 0, 0, 0),
          (42, 0, 40, 0, 'Paris', 'https://en.wikipedia.org/wiki/Paris', 0, 0, 0, 0), (43, 0, 40, 0, 'Rust', 'https://rust-lang.org/', 0, 1, 0, 0),
          (51, 0, 50, 0, 'Mail', 'https://mail.example.com/', 0, 0, 0, 0), (60, 0, 4, 0, 'Closed', 'https://closed.example.com/', 0, 0, 0, 0);
        INSERT INTO windows VALUES (4, 15, 0, 15), (5, 18, 1, 18), (6, 40, 1, 37);
        """)
    }
    try queue.close()
    let windows = try SafariImportReader.session(tabsDatabase: file)
    XCTAssertEqual(windows.map(\.title), [nil, nil, "Trip", "Work"])
    XCTAssertEqual(windows.map { $0.tabs.map(\.url) }, [
      ["https://www.apple.com/mac/", "https://example.com/", "https://en.wikipedia.org/wiki/Dew"],
      ["https://developer.mozilla.org/"],
      ["https://en.wikipedia.org/wiki/Paris", "https://rust-lang.org/"],
      ["https://mail.example.com/"],
    ])
    XCTAssertEqual(windows[0].tabs.map(\.pinned), [true, false, false])
    let workspaces = BrowserImporter.windowWorkspaces(browser: .safari, chromeWindows: windows.map(\.tabs), titles: windows.map(\.title))
    XCTAssertEqual(workspaces.map(\.title), ["Safari window 1", "Safari window 2", "Trip", "Work"])
    XCTAssertEqual(workspaces[0].tabs.map(\.pinned), [true, false, false])
  }

  /// Safari 26 with a second profile ("Work"), laid out as Safari wrote it on a test Mac: the default profile's data in
  /// Safari's usual files, Work's history in `Safari/Profiles/<id>`, its cookies in `WebKit/WebsiteDataStore/<id>`, its
  /// Favorites a folder of the shared `Bookmarks.plist`, its window's tabs in an "Unnamed" group under its device
  /// folder, and its pinned tabs in "pinned-<id>". Each profile reads only its own.
  func testSafariProfilesReadTheirOwnData() throws {
    let work = "DDD500D2-6E45-42E2-84FE-824AFB14A0D8"
    let container = "Library/Containers/com.apple.Safari/Data/Library"
    try fixture.makeSafari()
    try fixture.database("\(container)/Safari/Profiles/\(work)/History.db") { db in
      try db.execute(sql: """
        CREATE TABLE history_items (id INTEGER PRIMARY KEY AUTOINCREMENT, url TEXT NOT NULL UNIQUE);
        CREATE TABLE history_visits (id INTEGER PRIMARY KEY AUTOINCREMENT, history_item INTEGER NOT NULL, visit_time REAL NOT NULL, title TEXT NULL);
        INSERT INTO history_items(id, url) VALUES (1, 'https://example.org/'), (2, 'https://work.example.com/');
        """)
      let t = now.timeIntervalSinceReferenceDate - 600
      try db.execute(sql: "INSERT INTO history_visits(history_item, visit_time, title) VALUES (1, ?, 'Example'), (2, ?, 'Work')", arguments: [t, t + 1])
    }
    try fixture.write(BrowserImportFixtureHome.binaryCookies([
      // Unexpired by the real clock too: the scan counts against today's date.
      ("httpbin.example.com", "work", "w", 0x1, Date().addingTimeInterval(365 * 86_400)),
    ]), to: "\(container)/WebKit/WebsiteDataStore/\(work.lowercased())/Cookies/Cookies.binarycookies")
    let bookmarks: [String: Any] = [
      "WebBookmarkType": "WebBookmarkTypeList", "Title": "",
      "Children": [
        ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksBar", "Sync": ["ServerID": "Favorites Bar"], "Children": [
          ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://bar.example.com/", "URIDictionary": ["title": "Bar page"]],
        ]],
        ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksMenu", "Children": [] as [Any]],
        ["WebBookmarkType": "WebBookmarkTypeList", "Title": "Work", "WebBookmarkUUID": "ACB36555-0AF6-4F49-8447-20A8ADC2F274",
         "Sync": ["ServerID": "9AC58535-49AD-49A0-8204-0959B4C5E860"], "Children": [
          ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://httpbin.example.com/cookies", "URIDictionary": ["title": "Cookies"]],
        ]],
      ],
    ]
    try fixture.write(PropertyListSerialization.data(fromPropertyList: bookmarks, format: .binary, options: 0), to: "Library/Safari/Bookmarks.plist")
    func plist(_ object: [String: Any]) throws -> Data { try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0) }
    let tabs = fixture.url("\(container)/Safari/SafariTabs.db")
    try FileManager.default.removeItem(at: tabs)
    try fixture.database("\(container)/Safari/SafariTabs.db") { db in
      try db.execute(sql: """
        CREATE TABLE bookmarks (id INTEGER PRIMARY KEY, special_id INTEGER, parent INTEGER, type INTEGER, title TEXT, url TEXT,
          hidden INTEGER, order_index INTEGER, deleted INTEGER, subtype INTEGER, external_uuid TEXT, extra_attributes BLOB);
        CREATE TABLE windows (id INTEGER PRIMARY KEY, active_tab_group_id INTEGER, active_profile_id INTEGER, is_last_session INTEGER,
          local_tab_group_id INTEGER, extra_attributes BLOB);
        INSERT INTO bookmarks(id, parent, type, title, url, hidden, order_index, deleted, subtype, external_uuid) VALUES
          (0, NULL, 1, 'Root', NULL, 0, 0, 0, 0, 'Root'), (2, NULL, 1, 'pinned', NULL, 1, 0, 0, 0, 'pinned'),
          (5, 0, 1, '', NULL, 0, 0, 0, 2, 'DefaultProfile'),
          (40, 0, 1, 'Trip', NULL, 0, 1, 0, 0, 'TRIP'), (42, 40, 0, 'Paris', 'https://paris.example.com/', 0, 0, 0, 0, 'P1'),
          (44, NULL, 1, 'Local', NULL, 1, 0, 0, 0, '89A089E7'), (57, 44, 0, 'Personal', 'https://personal.example.com/', 0, 0, 0, 0, 'T1'),
          (26, 2, 0, 'Mac', 'https://www.apple.com/mac/', 0, 0, 0, 0, 'T0'),
          (48, NULL, 1, 'Local', NULL, 1, 0, 0, 0, '8B354F9D'),
          (50, 47, 1, 'Mac mini', NULL, 0, 0, 0, 3, '0480F588'), (51, 50, 1, 'Unnamed', NULL, 0, 0, 0, 0, '3DC31551'),
          (52, 51, 0, 'Example Domain', 'https://example.org/', 0, 0, 0, 0, 'T2'),
          (53, 51, 0, 'Cookies', 'https://httpbin.example.com/cookies', 0, 1, 0, 0, 'T3'),
          (66, 47, 1, 'pinned-\(work)', NULL, 1, 0, 0, 0, 'pinned-\(work)'),
          (70, 66, 0, 'Domains', 'https://www.iana.org/help/example-domains', 0, 0, 0, 0, 'T4');
        """)
      try db.execute(sql: "INSERT INTO bookmarks(id, parent, type, title, hidden, order_index, deleted, subtype, external_uuid, extra_attributes) VALUES (47, 0, 1, 'Work', 0, 1, 0, 2, ?, ?)",
                     arguments: [work, try plist(["CustomFavoritesFolderServerID": "9AC58535-49AD-49A0-8204-0959B4C5E860"])])
      try db.execute(sql: "INSERT INTO windows VALUES (7, 44, 5, 1, 44, ?), (8, 51, 47, 1, 48, ?)",
                     arguments: [try plist(["UnnamedTabGroupUUIDs": ["89A089E7"], "ProfileUUID": "DefaultProfile"]),
                                 try plist(["UnnamedTabGroupUUIDs": ["3DC31551"], "ProfileUUID": work])])
    }

    let profiles = fixture.locator.profiles(for: .safari)
    XCTAssertEqual(profiles.map(\.name), ["Personal", "Work"])
    XCTAssertEqual(profiles.map(\.isDefault), [true, false])
    XCTAssertEqual(profiles[1].directory.lastPathComponent, work)

    let types: Set<ImportDataType> = [.history, .bookmarks, .cookies, .session]
    let personal = importer().read(browser: .safari, profile: profiles[0], types: types, now: now)
    XCTAssertEqual(personal.succeeded, types, "\(personal.failures)")
    XCTAssertEqual(personal.history.map(\.title), ["Apple again", "Apple"])
    XCTAssertEqual(personal.bookmarks?.bar.flatMap { $0.flattened() }.map(\.bookmark.url), ["https://bar.example.com/"])
    XCTAssertEqual(personal.bookmarks?.other.flatMap { $0.flattened() }.map(\.bookmark.url), [], "Work's Favorites aren't Personal's")
    XCTAssertEqual(personal.cookies.map(\.name), ["session"])
    XCTAssertEqual(personal.session.map { $0.tabs.map(\.url.absoluteString) }, [
      ["https://www.apple.com/mac/", "https://personal.example.com/"], ["https://paris.example.com/"],
    ])

    let workPayload = importer().read(browser: .safari, profile: profiles[1], types: types, now: now)
    XCTAssertEqual(workPayload.succeeded, types, "\(workPayload.failures)")
    XCTAssertEqual(workPayload.history.map(\.title), ["Work", "Example"])
    XCTAssertEqual(workPayload.bookmarks?.bar.flatMap { $0.flattened() }.map(\.bookmark.url), ["https://httpbin.example.com/cookies"])
    XCTAssertEqual(workPayload.bookmarks?.other.count, 0)
    XCTAssertEqual(workPayload.cookies.map(\.name), ["work"])
    XCTAssertEqual(workPayload.session.map { $0.tabs.map(\.url.absoluteString) }, [
      ["https://www.iana.org/help/example-domains", "https://example.org/", "https://httpbin.example.com/cookies"],
    ])
    XCTAssertEqual(workPayload.session.first?.tabs.map(\.pinned), [true, false, false])

    let scan = importer().scan(browser: .safari, profile: profiles[1])
    XCTAssertEqual(scan.counts[.history], 2)
    XCTAssertEqual(scan.counts[.bookmarks], 1)
    XCTAssertEqual(scan.counts[.cookies], 1)
    XCTAssertEqual(scan.counts[.session], 3)
  }

  /// Vivaldi 8's `Bookmarks`: its bar is the "Bookmarks bar" folder (`Bookmarkbar`) inside `bookmark_bar`, the rest of
  /// that root (speed-dial folders, loose bookmarks) other bookmarks. Opera 140's: "Other Bookmarks", "Unsorted" and
  /// Speed Dials in `custom_root`, its trash and pinboard left out.
  func testVivaldiBarFolderAndOperaCustomRoots() throws {
    func url(_ name: String, _ href: String) -> [String: Any] { ["type": "url", "name": name, "url": href] }
    func folder(_ name: String, _ children: [[String: Any]], meta: [String: String] = [:]) -> [String: Any] {
      ["type": "folder", "name": name, "children": children, "meta_info": meta]
    }
    let vivaldi = "Library/Application Support/Vivaldi/Default"
    try fixture.writeJSON(["roots": [
      "bookmark_bar": folder("Bookmarks", [
        folder("Home", [url("Partner", "https://partner.example.com/")], meta: ["Speeddial": "true"]),
        folder("Bookmarks bar", [url("Community", "https://vivaldi.example.net/")], meta: ["Bookmarkbar": "true"]),
        url("Example", "https://example.com/"),
      ]),
      "other": folder("Other Bookmarks", [url("Apple", "https://www.apple.com/")]),
      "trash": folder("Trash", [url("Deleted", "https://deleted.example.com/")]),
    ]], to: "\(vivaldi)/Bookmarks")
    let vivaldiBookmarks = try ChromiumImportReader.bookmarks(profile: fixture.url(vivaldi))
    XCTAssertEqual(vivaldiBookmarks.bar.flatMap { $0.flattened() }.map(\.bookmark.url), ["https://vivaldi.example.net/"])
    XCTAssertEqual(vivaldiBookmarks.other.flatMap { $0.flattened() }.map(\.bookmark.url),
                   ["https://partner.example.com/", "https://example.com/", "https://www.apple.com/"])
    XCTAssertEqual(vivaldiBookmarks.other.flatMap { $0.flattened() }.first?.folders, ["Home"])

    let opera = "Library/Application Support/com.operasoftware.Opera/Default"
    try fixture.writeJSON(["roots": [
      "bookmark_bar": folder("Bookmarks Bar", [url("Example", "https://example.com/")]),
      "other": folder("Imported Bookmarks", []),
      "custom_root": [
        "userRoot": folder("Other Bookmarks", [url("Mozilla", "https://www.mozilla.org/")]),
        "unsorted": folder("Unsorted Bookmarks", [url("Later", "https://later.example.com/")]),
        "speedDial": folder("Speed Dials", [folder("Mac mini", [url("Dial", "https://dial.example.com/")])]),
        "trash": folder("Trash", [url("Deleted", "https://deleted.example.com/")]),
        "pinboard": folder("Pinboard", [url("Board", "https://board.example.com/")]),
      ] as [String: Any],
    ]], to: "\(opera)/Bookmarks")
    let operaBookmarks = try ChromiumImportReader.bookmarks(profile: fixture.url(opera))
    XCTAssertEqual(operaBookmarks.other.flatMap { $0.flattened() }.map(\.bookmark.url),
                   ["https://www.mozilla.org/", "https://later.example.com/", "https://dial.example.com/"])
    XCTAssertEqual(operaBookmarks.other.flatMap { $0.flattened() }.last?.folders, ["Mac mini"])
  }

  /// The browser list's quick scan names passwords and extensions only when the profile has some: every Chrome profile
  /// has a `Login Data` (empty without saved logins) and an `Extensions` folder (Chrome's own extensions).
  func testQuickScanNamesOnlyPasswordsAndExtensionsThereAre() throws {
    try fixture.makeChrome()
    let chrome = "Library/Application Support/Google/Chrome/Default"
    XCTAssertEqual(importer().scan(browser: .chrome, counting: false).counts[.passwords], 1)
    XCTAssertEqual(importer().scan(browser: .chrome, counting: false).counts[.extensions], 1)
    for file in ["Login Data", "Login Data For Account"] {
      let queue = try DatabaseQueue(path: fixture.url("\(chrome)/\(file)").path)
      try queue.write { try $0.execute(sql: "DELETE FROM logins") }
      try queue.close()
    }
    try FileManager.default.removeItem(at: fixture.url("\(chrome)/Extensions/\(BrowserImportFixtureHome.extensionID)"))
    let scan = importer().scan(browser: .chrome, counting: false)
    XCTAssertNil(scan.counts[.passwords])
    XCTAssertNil(scan.counts[.extensions], "Chrome's own extensions don't count")
    XCTAssertFalse(scan.summary.contains("passwords"), scan.summary)
  }

  /// Each extension carries its manifest (without the `key` Chrome adds) for the store's install call, and whether it's on
  /// there: Chrome's `disable_reasons` (a list now, a bit mask before) or an older `state`.
  func testExtensionsCarryTheirManifestAndWhetherTheyreOn() throws {
    let profile = "Library/Application Support/Google/Chrome/Default"
    let on = String(repeating: "a", count: 32), offList = String(repeating: "b", count: 32)
    let offMask = String(repeating: "c", count: 32), offState = String(repeating: "d", count: 32), noEntry = String(repeating: "e", count: 32)
    for id in [on, offList, offMask, offState, noEntry] {
      try fixture.writeJSON(["name": "Ext \(id.prefix(1))", "version": "1.0", "manifest_version": 3, "key": "MIIB",
                             "host_permissions": ["<all_urls>"], "update_url": "https://clients2.google.com/service/update2/crx"],
                            to: "\(profile)/Extensions/\(id)/1.0_0/manifest.json")
    }
    try fixture.writeJSON(["extensions": ["settings": [
      on: ["location": 1, "disable_reasons": [] as [Int]],
      offList: ["location": 1, "disable_reasons": [1]],
      offMask: ["location": 1, "disable_reasons": 1],
      offState: ["location": 1, "state": 0],
    ]]], to: "\(profile)/Secure Preferences")
    let found = try ChromiumImportReader.extensions(profile: fixture.url(profile))
    XCTAssertEqual(found.map(\.id), [on, offList, offMask, offState, noEntry])
    XCTAssertEqual(found.map(\.isEnabled), [true, false, false, false, true])
    let manifest = try XCTUnwrap(found.first?.manifest.flatMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
    XCTAssertNil(manifest["key"], "Chrome's key stays behind")
    XCTAssertEqual(manifest["host_permissions"] as? [String], ["<all_urls>"])
    XCTAssertEqual(manifest["version"] as? String, "1.0")
  }

  /// Opera's own extensions (and Edge Add-ons') update from their own stores: they aren't offered from the Web Store.
  func testExtensionsFromAnotherStoreAreNotOffered() throws {
    let profile = "Library/Application Support/com.operasoftware.Opera/Default"
    let webStore = String(repeating: "a", count: 32), operaOwn = String(repeating: "b", count: 32), unpackedish = String(repeating: "c", count: 32)
    try fixture.writeJSON(["name": "Store one", "version": "1", "update_url": "https://clients2.google.com/service/update2/crx"],
                          to: "\(profile)/Extensions/\(webStore)/1_0/manifest.json")
    try fixture.writeJSON(["name": "Opera AI", "version": "1", "update_url": "https://extension-updates.opera.com/api/omaha/update/"],
                          to: "\(profile)/Extensions/\(operaOwn)/1_0/manifest.json")
    try fixture.writeJSON(["name": "No update URL", "version": "1"], to: "\(profile)/Extensions/\(unpackedish)/1_0/manifest.json")
    XCTAssertEqual(try ChromiumImportReader.extensions(profile: fixture.url(profile)).map(\.id), [webStore, unpackedish])
  }

  /// Extensions loaded from a folder ("Load unpacked", location 4) aren't under `Extensions/`: they come from the settings'
  /// entry and its folder, after the store's, with `folder` set. Left out: a folder gone, a theme, a command-line load
  /// (location 8), one pending removal, and one whose id the store's list already has (a copied `key`).
  func testExtensionsFromFoldersComeFromTheirSettingsAndFolder() throws {
    let profile = "Library/Application Support/Google/Chrome/Default"
    let store = String(repeating: "a", count: 32), tool = String(repeating: "b", count: 32), off = String(repeating: "c", count: 32)
    let gone = String(repeating: "d", count: 32), theme = String(repeating: "e", count: 32), commandLine = String(repeating: "f", count: 32)
    let removed = String(repeating: "g", count: 32)
    try fixture.writeJSON(["name": "Store one", "version": "1", "update_url": "https://clients2.google.com/service/update2/crx"],
                          to: "\(profile)/Extensions/\(store)/1_0/manifest.json")
    func folder(_ name: String, _ manifest: [String: Any]) throws -> String {
      try fixture.writeJSON(manifest, to: "Developer/\(name)/manifest.json")
      return fixture.url("Developer/\(name)").path
    }
    let toolPath = try folder("tool", ["name": "__MSG_appName__", "default_locale": "en", "version": "0.1", "manifest_version": 3,
                                       "key": "MIIB", "permissions": ["storage", "nativeMessaging"],
                                       "host_permissions": ["https://*.example.com/*"]])
    try fixture.writeJSON(["appName": ["message": "Dev Tool"]], to: "Developer/tool/_locales/en/messages.json")
    let offPath = try folder("off", ["name": "Another Tool", "version": "1"])
    let themePath = try folder("theme", ["name": "A Theme", "version": "1", "theme": [:] as [String: Any]])
    let storeCopyPath = try folder("store-copy", ["name": "Store one (dev)", "version": "2"])
    let commandLinePath = try folder("cli", ["name": "CLI", "version": "1"])
    try fixture.writeJSON(["extensions": ["settings": [
      store: ["location": 1],
      tool: ["location": 4, "path": toolPath, "disable_reasons": [] as [Int]],
      off: ["location": 4, "path": offPath, "disable_reasons": [1]],
      gone: ["location": 4, "path": fixture.url("Developer/gone").path],
      theme: ["location": 4, "path": themePath],
      commandLine: ["location": 8, "path": commandLinePath],
      removed: ["location": 4, "path": offPath, "state": 2],
    ]]], to: "\(profile)/Secure Preferences")
    // The store build's key copied into a dev folder: the same id as the store's install, which wins.
    try fixture.writeJSON(["extensions": ["settings": [store: ["location": 4, "path": storeCopyPath]]]], to: "\(profile)/Preferences")
    let found = try ChromiumImportReader.extensions(profile: fixture.url(profile))
    XCTAssertEqual(found.map(\.id), [store, off, tool], "the store's, then the folders' by name")
    XCTAssertEqual(found.map(\.isFromFolder), [false, true, true])
    XCTAssertEqual(found.map(\.name), ["Store one", "Another Tool", "Dev Tool"])
    XCTAssertEqual(found.map(\.isEnabled), [true, false, true])
    XCTAssertEqual(found.last?.folder?.path, toolPath)
    let manifest = try XCTUnwrap(found.last?.manifest)
    XCTAssertEqual(ExtensionPermissionMessages.lines(forManifest: manifest),
                   ["Read and change your data on all example.com sites", "Communicate with cooperating native applications"])
  }

  /// A profile with no `Extensions/` folder still brings its extensions from folders; with neither it's not found.
  func testExtensionsFromFoldersWithoutAnExtensionsFolder() throws {
    let profile = "Library/Application Support/Google/Chrome/Default"
    let tool = String(repeating: "b", count: 32)
    try fixture.writeJSON(["name": "Dev Tool", "version": "1"], to: "Developer/tool/manifest.json")
    try fixture.writeJSON(["extensions": ["settings": [:] as [String: Any]]], to: "\(profile)/Preferences")
    XCTAssertThrowsError(try ChromiumImportReader.extensions(profile: fixture.url(profile)))
    try fixture.writeJSON(["extensions": ["settings": [tool: ["location": 4, "path": fixture.url("Developer/tool").path]]]],
                          to: "\(profile)/Preferences")
    XCTAssertEqual(try ChromiumImportReader.extensions(profile: fixture.url(profile)).map(\.id), [tool])
  }

  /// The browser list counts without opening any extension's folder (macOS would ask for one in Documents as the list
  /// opens): the store's when there are any, else the folders' entries, even for a folder that isn't there.
  func testTheListCountsWithoutOpeningFolders() throws {
    try fixture.makeChrome()
    let profile = "Library/Application Support/Google/Chrome/Default"
    try FileManager.default.removeItem(at: fixture.url("\(profile)/Extensions/\(BrowserImportFixtureHome.extensionID)"))
    let store = String(repeating: "a", count: 32), tool = String(repeating: "b", count: 32), other = String(repeating: "c", count: 32)
    let nowhere = fixture.url("Documents/not-here").path
    try fixture.writeJSON(["extensions": ["settings": [
      tool: ["location": 4, "path": nowhere], other: ["location": 4, "path": nowhere + "-2"],
    ]]], to: "\(profile)/Preferences")
    XCTAssertEqual(try ChromiumImportReader.extensionCount(profile: fixture.url(profile)), 2, "no store ones: the folders' entries")
    XCTAssertNotNil(importer().scan(browser: .chrome, counting: false).counts[.extensions], "the list offers them")
    XCTAssertEqual(try ChromiumImportReader.extensions(profile: fixture.url(profile)).count, 0, "the import reads the folders: none there")
    try fixture.writeJSON(["name": "Store one", "version": "1", "update_url": "https://clients2.google.com/service/update2/crx"],
                          to: "\(profile)/Extensions/\(store)/1_0/manifest.json")
    XCTAssertEqual(try ChromiumImportReader.extensionCount(profile: fixture.url(profile)), 1, "the store's, as the setup's row counts")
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
    XCTAssertEqual(other.map(\.folders), [["Dev"]], "Firefox's tags root isn't read: it repeats bookmarks in the tree")
    let mozilla = bookmarks.bar.flatMap { $0.flattened() }.first
    XCTAssertEqual(mozilla?.bookmark.id, "b1", "its guid")
    XCTAssertEqual(try XCTUnwrap(mozilla?.bookmark.added).timeIntervalSince1970, now.timeIntervalSince1970 - 86_400, accuracy: 0.001)

    let cookies = Dictionary(uniqueKeysWithValues: payload.cookies.map { ($0.name, $0) })
    XCTAssertEqual(Set(cookies.keys), ["seconds", "millis"])
    XCTAssertEqual(cookies["seconds"]?.expiresDate, cookies["millis"]?.expiresDate)
    XCTAssertEqual(cookies["seconds"]?.sameSite, .lax)
    XCTAssertEqual(cookies["millis"]?.sameSite, .strict)
    XCTAssertEqual(cookies["seconds"]?.isHTTPOnly, true)

    XCTAssertEqual(payload.session.count, 1)
    XCTAssertEqual(payload.session[0].tabs.map(\.url.absoluteString), ["https://one.example.org/", "https://two.example.org/"])
    XCTAssertEqual(payload.session[0].tabs.map(\.pinned), [true, false])
  }

  /// A damaged `moz_bookmarks` (a row with no type or no parent) is read without those rows instead of hitting a fatal
  /// error.
  func testFirefoxBookmarksSkipRowsWithNullTypeOrParent() throws {
    try fixture.makeFirefox()
    let places = fixture.home.appendingPathComponent("Library/Application Support/Firefox/Profiles/abc.default-release/places.sqlite")
    let queue = try DatabaseQueue(path: places.path)
    try queue.write { db in
      try db.execute(sql: """
        INSERT INTO moz_bookmarks(id, type, fk, parent, position, title, guid) VALUES (20, NULL, 1, 3, 2, 'No type', 'n1'), (21, 1, 1, NULL, 0, 'No parent', 'n2')
        """)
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

  /// A missing "Dia Safe Storage" Keychain item when encrypted data exists on disk (tabs.db, Cookies, Login Data) is an
  /// unreadable failure, never `.notFound` ("nothing to import"), so Try again covers it.
  func testMissingKeychainItemFailsEncryptedDiaKindsAsUnreadable() throws {
    XCTAssertThrowsError(try KeychainSafeStorageKeyProvider.decode(status: errSecItemNotFound, result: nil, service: "Dia Safe Storage")) { error in
      guard case .unreadable = error as? BrowserImportError else { return XCTFail("expected .unreadable, got \(error)") }
    }
    try fixture.makeChrome(root: "Library/Application Support/Dia/User Data")
    try fixture.makeDiaTabs { _ in }

    final class MissingKeyProvider: SafeStorageKeyProvider, @unchecked Sendable {
      private(set) var count = 0
      func safeStoragePassword(for browser: ImportBrowser) throws(BrowserImportError) -> String {
        count += 1
        return try KeychainSafeStorageKeyProvider.decode(status: errSecItemNotFound, result: nil, service: browser.safeStorageService ?? "")
      }
    }
    let keys = MissingKeyProvider()
    let payload = importer(keys).read(browser: .dia, profile: nil, types: [.history, .session, .cookies, .passwords], now: now)
    XCTAssertEqual(keys.count, 1, "Keychain checked once across session, cookies and passwords")
    XCTAssertEqual(payload.succeeded, [.history])
    for kind: ImportDataType in [.session, .cookies, .passwords] {
      guard case .unreadable = payload.failures[kind] else { return XCTFail("expected .unreadable for \(kind), got \(String(describing: payload.failures[kind]))") }
    }
    var summary = BrowserImportSummary(browser: .dia)
    summary.succeeded = payload.succeeded
    summary.failures = payload.failures
    XCTAssertEqual(summary.failedTypes, [.session, .cookies, .passwords])
  }

  /// Dia's optional unencrypted `Sessions/Session_*` file disappearing or being unreadable mid-scan never drops `.session`
  /// to nil/0 while `tabs.db` exists; only `.permissionDenied` bubbles out.
  func testDiaScanKeepsSessionWhenOptionalSessionFileCannotBeRead() throws {
    try fixture.makeDia()
    try fixture.makeDiaTabs { _ in }
    let sessions = fixture.url("Library/Application Support/Dia/User Data/Default/Sessions")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)

    // Vanished file (dangling symlink -> ENOENT / .notFound during readData).
    let dangling = sessions.appendingPathComponent("Session_100")
    try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: sessions.appendingPathComponent("missing"))
    let scanMissing = importer().scan(browser: .dia)
    XCTAssertEqual(scanMissing.counts[.session], 1)
    XCTAssertFalse(scanMissing.blocked)
    try FileManager.default.removeItem(at: dangling)

    // Unreadable non-file (directory -> EISDIR / .unreadable during readData).
    let dir = sessions.appendingPathComponent("Session_200")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let scanDir = importer().scan(browser: .dia)
    XCTAssertEqual(scanDir.counts[.session], 1)
    XCTAssertFalse(scanDir.blocked)
    try FileManager.default.removeItem(at: dir)

    // Permission denied must still surface as blocked/refused.
    if getuid() != 0 {
      let locked = sessions.appendingPathComponent("Session_300")
      try Data("SNSS".utf8).write(to: locked)
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
      defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
      let scanLocked = importer().scan(browser: .dia)
      XCTAssertNil(scanLocked.counts[.session])
      XCTAssertTrue(scanLocked.blocked)
      XCTAssertEqual(scanLocked.refusedFiles[.session], locked.path)
    }
  }

  /// Multi-profile Dia: if profile 1 has no `tabs.db` and its Keychain prompt is denied on cookies, profile 2's tabs are
  /// still recorded as `.keychainDenied` without a second prompt so Try again recovers them (and a profile without
  /// `tabs.db` doesn't get a phantom denial).
  func testMultiProfileDiaKeychainDenialRecordsLaterProfilesTabs() throws {
    let root = "Library/Application Support/Dia/User Data"
    try fixture.makeChrome(root: root)
    try fixture.makeDiaTabs(profile: "Profile 1") { db in
      try db.execute(sql: #"INSERT INTO nodes (id, kind, entity_id, parent_id, "order") VALUES (1, 'window', 'w1', NULL, 0), (2, 'tab', 't1', 1, 0), (3, 'content_pane', 'p1', 2, 0)"#)
      try db.execute(sql: "INSERT INTO windows (id, node_id) VALUES ('w1', 1)")
      try db.execute(sql: "INSERT INTO tabs (id, node_id, creation_date) VALUES ('t1', 2, '2026-11-20')")
      try db.execute(sql: "INSERT INTO content_panes (id, node_id, creation_date, variant) VALUES ('p1', 3, '2026-11-20', 'web_content')")
      try db.execute(sql: "INSERT INTO web_contents (content_pane_id, url, title) VALUES ('p1', 'https://work.example/', 'Work')")
    }
    let profiles = fixture.locator.profiles(for: .dia)
    XCTAssertEqual(profiles.map { $0.directory.lastPathComponent }, ["Default", "Profile 1"])

    let deniedKeys = DenyingKeyProvider()
    let payloads = importer(deniedKeys).read(browser: .dia, profiles: profiles, types: [.history, .session, .cookies], now: now)
    XCTAssertEqual(deniedKeys.count, 1, "one Keychain prompt across both profiles")
    guard case .notFound = payloads[0].failures[.session] else { return XCTFail("profile 1 has no tabs.db: \(payloads[0].failures)") }
    XCTAssertEqual(payloads[0].failures[.cookies], .keychainDenied)
    XCTAssertEqual(payloads[1].failures[.session], .keychainDenied, "profile 2's tabs stay a recorded failure")

    let parts = payloads.map { payload -> BrowserImportSummary in
      var summary = BrowserImportSummary(browser: .dia)
      summary.succeeded = payload.succeeded
      summary.failures = payload.failures
      return summary
    }
    let combined = try XCTUnwrap(BrowserImportSummary.combined(parts))
    XCTAssertEqual(combined.failures[.cookies], .keychainDenied)
    XCTAssertEqual(combined.failures[.session], .keychainDenied)
    XCTAssertEqual(combined.failedTypes, [.cookies, .session])

    // Try again with Keychain allowed recovers profile 1's cookies and profile 2's tabs.
    let retryKeys = CountingKeyProvider()
    let retried = importer(retryKeys).read(browser: .dia, profiles: profiles, types: combined.failedTypes, now: now)
    XCTAssertEqual(retryKeys.count, 1)
    XCTAssertTrue(retried[0].succeeded.contains(.cookies))
    XCTAssertTrue(retried[1].succeeded.contains(.session))
    XCTAssertEqual(retried[1].session.flatMap(\.tabs).map(\.url.absoluteString), ["https://work.example/"])

    // Negative control: when profile 2 also has no tabs.db, denial on cookies doesn't invent a session failure.
    try FileManager.default.removeItem(at: fixture.url("\(root)/Profile 1/tabs.db"))
    let noTabs = importer(DenyingKeyProvider()).read(browser: .dia, profiles: profiles, types: [.session, .cookies], now: now)
    guard case .notFound = noTabs[1].failures[.session] else { return XCTFail("expected .notFound, got \(noTabs[1].failures)") }
  }

  /// Setup and the Import window decide headings and toasts from what was actually applied (never "All moved in" on
  /// failure, never "Partly moved in" when an empty/already-present read is paired with a failure, and "Nothing new"
  /// when a clean read had nothing new to apply).
  func testImportResultHeadingAndToastStayHonestOnFailure() {
    var clean = BrowserImportSummary(browser: .dia)
    clean.succeeded = [.history, .session]
    clean.workspaces = 2
    clean.historyItems = 5
    XCTAssertTrue(clean.hasAppliedData)
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: clean), "All moved in")
    XCTAssertEqual(clean.toastTitle(hasProblem: false), "Imported from Dia")

    var absenceOnly = clean
    absenceOnly.failures = [.passwords: .notFound("Login Data")]
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: absenceOnly), "All moved in")
    XCTAssertEqual(absenceOnly.toastTitle(hasProblem: false), "Imported from Dia")

    // Successful empty read (e.g. re-importing history Dew already has, or an empty browser): nothing new applied.
    var cleanEmpty = BrowserImportSummary(browser: .dia)
    cleanEmpty.succeeded = [.history]
    XCTAssertFalse(cleanEmpty.hasAppliedData)
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: cleanEmpty), "Nothing new")
    XCTAssertEqual(cleanEmpty.toastTitle(hasProblem: false), "Nothing new from Dia")

    // Empty successful read + failed passwords: nothing new landed, so never "Partly".
    var emptyReadWithFailure = BrowserImportSummary(browser: .dia)
    emptyReadWithFailure.succeeded = [.history]
    emptyReadWithFailure.failures = [.passwords: .keychainDenied]
    XCTAssertFalse(emptyReadWithFailure.hasAppliedData)
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: emptyReadWithFailure, hasProblem: true), "Nothing came over")
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: emptyReadWithFailure, hasProblem: false), "Nothing came over")
    XCTAssertEqual(emptyReadWithFailure.toastTitle(hasProblem: true), "Nothing imported from Dia")
    XCTAssertEqual(emptyReadWithFailure.toastTitle(hasProblem: false), "Nothing imported from Dia")

    // Non-empty successful read + failed kind: genuinely partial.
    var partial = BrowserImportSummary(browser: .dia)
    partial.succeeded = [.history]
    partial.historyItems = 3
    partial.failures = [.session: .unreadable("The “Dia Safe Storage” Keychain item wasn’t found")]
    XCTAssertTrue(partial.hasAppliedData)
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: partial, hasProblem: true), "Partly moved in")
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: partial, hasProblem: false), "Partly moved in",
                   "stays honest even after Continue without clears flow.problem")
    XCTAssertEqual(partial.toastTitle(hasProblem: true), "Partly imported from Dia")
    XCTAssertEqual(partial.toastTitle(hasProblem: false), "Partly imported from Dia")

    var totalFailure = BrowserImportSummary(browser: .dia)
    totalFailure.failures = [.session: .keychainDenied]
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: totalFailure, hasProblem: true), "Nothing came over")
    XCTAssertEqual(totalFailure.toastTitle(hasProblem: true), "Nothing imported from Dia")
  }

  /// Every import's last log line, one shape for each source: found counts the kinds asked for (came in or failed),
  /// brought what came in (SigmaOS's workspaces with their pages, as its count has them), skipped the kinds that failed.
  func testImportLogSummaryCountsFoundBroughtAndSkipped() {
    var chrome = BrowserImportSummary(browser: .chrome)
    chrome.succeeded = [.history, .bookmarks]
    chrome.historyItems = 1_200
    chrome.bookmarks = 40
    chrome.failures = [.passwords: .keychainDenied, .cookies: .notFound("no cookies file")]
    let counts: [ImportDataType: Int] = [.history: 1_204, .bookmarks: 40, .passwords: 30, .extensions: 5]
    XCTAssertEqual(ImportLogSummary(chrome, counts: counts),
                   ImportLogSummary(source: "chrome", found: 1_274, brought: 1_240, skipped: 30),
                   "unticked extensions aren't found; a kind it doesn't have isn't skipped")
    XCTAssertEqual(ImportLogSummary(chrome, counts: counts).line,
                   "import finished: source=chrome found=1274 brought=1240 skipped=30")

    var sigmaOS = BrowserImportSummary(browser: .sigmaOS)
    sigmaOS.succeeded = [.session]
    sigmaOS.workspaces = 3
    sigmaOS.tabs = 20
    sigmaOS.failures = [.passwords: .cancelled]
    XCTAssertEqual(ImportLogSummary(sigmaOS, counts: [.session: 23, .passwords: 8]),
                   ImportLogSummary(source: "sigmaos", found: 31, brought: 23, skipped: 8))
  }

  /// Shared row-state decision for Setup and the Import window: mixed rows keep their landed counts with a partial state,
  /// and "Didn’t come over" is reserved for rows where nothing landed.
  func testImportRowOutcomeKeepsLandedCountsOnPartialFailure() throws {
    // Two Dia profiles: profile 1 brings Spaces, profile 2 has an unreadable tabs.db.
    var p1 = BrowserImportSummary(browser: .dia)
    p1.succeeded = [.session, .history]
    p1.workspaces = 2
    p1.sessionWorkspaces = 2
    p1.pinnedPages = 4
    p1.historyItems = 10
    var p2 = BrowserImportSummary(browser: .dia)
    p2.failures = [.session: .unreadable("corrupt tabs.db")]
    let multiProfile = try XCTUnwrap(BrowserImportSummary.combined([p1, p2]))

    let partialSession = BrowserImportSummary.rowResult(summary: multiProfile, types: [.session], count: "2", sourceName: "Dia")
    XCTAssertEqual(partialSession, ImportRowResult(outcome: .partial, trailingText: "2 · Some skipped", trailingMono: true))
    XCTAssertTrue(partialSession.outcome.isLit)
    XCTAssertFalse(partialSession.outcome.showsDoneBadge)

    let cleanHistory = BrowserImportSummary.rowResult(summary: multiProfile, types: [.history], count: "10", sourceName: "Dia")
    XCTAssertEqual(cleanHistory, ImportRowResult(outcome: .landed, trailingText: "10", trailingMono: true))
    XCTAssertTrue(cleanHistory.outcome.showsDoneBadge)

    // Profile 1 has an empty session (0 items applied) and profile 2 fails: nothing landed -> "Didn’t come over".
    var emptyProfile = BrowserImportSummary(browser: .dia)
    emptyProfile.succeeded = [.session]
    let emptyPlusFailed = try XCTUnwrap(BrowserImportSummary.combined([emptyProfile, p2]))
    XCTAssertEqual(BrowserImportSummary.rowResult(summary: emptyPlusFailed, types: [.session], count: "0", sourceName: "Dia"),
                   ImportRowResult(outcome: .failed, trailingText: "Didn’t come over", trailingMono: false))

    // The bookmarks bar's workspace landed and the tabs failed: the tabs' rows say so (the bar is the bookmarks row's).
    var barOnly = BrowserImportSummary(browser: .dia)
    barOnly.succeeded = [.bookmarks]
    barOnly.bookmarks = 1
    barOnly.workspaces = 1
    barOnly.tabs = 1
    barOnly.failures = [.session: .keychainDenied]
    XCTAssertEqual(BrowserImportSummary.rowResult(summary: barOnly, types: [.session], count: "1", sourceName: "Dia"),
                   ImportRowResult(outcome: .failed, trailingText: "Didn’t come over", trailingMono: false))

    // Combined Passwords and logins row: logins (cookies) landed, passwords failed -> partial with landed count.
    var partialSecrets = BrowserImportSummary(browser: .dia)
    partialSecrets.succeeded = [.cookies]
    partialSecrets.cookies = 12
    partialSecrets.failures = [.passwords: .unreadable("corrupt Login Data")]
    XCTAssertEqual(BrowserImportSummary.rowResult(summary: partialSecrets, types: [.passwords, .cookies], count: "12", sourceName: "Dia"),
                   ImportRowResult(outcome: .partial, trailingText: "12 · Some skipped", trailingMono: true))

    // Total loss on a combined row and unticked row.
    var failedSecrets = BrowserImportSummary(browser: .dia)
    failedSecrets.failures = [.cookies: .keychainDenied, .passwords: .keychainDenied]
    let lostRow = BrowserImportSummary.rowResult(summary: failedSecrets, types: [.passwords, .cookies], count: nil, sourceName: "Dia")
    XCTAssertEqual(lostRow, ImportRowResult(outcome: .failed, trailingText: "Didn’t come over", trailingMono: false))
    XCTAssertFalse(lostRow.outcome.isLit)
    XCTAssertEqual(BrowserImportSummary.rowResult(summary: failedSecrets, types: [.bookmarks], count: nil, sourceName: "Dia"),
                   ImportRowResult(outcome: .skipped, trailingText: "Left in Dia", trailingMono: false))
  }

  /// A tabs-only Dia failure still transitions Setup and the Import window into the recorded outcome state (honest heading,
  /// failed session rows, no bounce back to "What comes over"), while pre-read and access-wait states stay on "What comes over".
  func testTabsOnlyFailureShowsRecordedOutcomeForSetupAndImportSheet() throws {
    try fixture.makeDia()
    try fixture.makeDiaTabs { db in
      try db.execute(sql: #"INSERT INTO nodes (id, kind, entity_id, parent_id, "order") VALUES (1, 'window', 'w1', NULL, 0), (2, 'tab', 't1', 1, 0), (3, 'content_pane', 'p1', 2, 0)"#)
      try db.execute(sql: "INSERT INTO windows (id, node_id) VALUES ('w1', 1)")
      try db.execute(sql: "INSERT INTO tabs (id, node_id, creation_date) VALUES ('t1', 2, '2026-11-20')")
      try db.execute(sql: "INSERT INTO content_panes (id, node_id, creation_date, variant) VALUES ('p1', 3, '2026-11-20', 'web_content')")
      try db.execute(sql: "INSERT INTO web_contents (content_pane_id, url, title) VALUES ('p1', 'https://work.example/', 'Work')")
    }
    let payload = importer(DenyingKeyProvider()).read(browser: .dia, profile: nil, types: [.session], now: now)
    XCTAssertTrue(payload.succeeded.isEmpty)
    XCTAssertEqual(payload.failures[.session], .keychainDenied)

    // Matches ImportSystem.finish when payload.succeeded is empty and flow.stage stays .confirm with flow.problem set.
    var summary = BrowserImportSummary(browser: .dia)
    summary.failures = payload.failures

    XCTAssertEqual(BrowserImportSummary.onboardingStage(isImporting: false, isCheckingAccess: false, isWaitingForAccess: false,
                                                        isFinished: false, summary: summary),
                   .done, "Setup shows the recorded outcome instead of bouncing back to What comes over")
    XCTAssertTrue(BrowserImportSummary.showsOutcome(isImporting: false, isCheckingAccess: false, isWaitingForAccess: false,
                                                    isFinished: false, summary: summary),
                  "Import sheet shows the recorded outcome even while flow.stage stays .confirm for retry")
    XCTAssertEqual(BrowserImportSummary.doneHeading(summary: summary, hasProblem: true), "Nothing came over")
    XCTAssertEqual(BrowserImportSummary.rowResult(summary: summary, types: [.session], count: "1", sourceName: "Dia"),
                   ImportRowResult(outcome: .failed, trailingText: "Didn’t come over", trailingMono: false))
    XCTAssertEqual(BrowserImportSummary.rowResult(summary: summary, types: [.history], count: "5", sourceName: "Dia"),
                   ImportRowResult(outcome: .skipped, trailingText: "Left in Dia", trailingMono: false))

    // Pre-read (no summary yet), active import, and waiting on a macOS access prompt stay off the outcome screen.
    XCTAssertEqual(BrowserImportSummary.onboardingStage(isImporting: false, isCheckingAccess: false, isWaitingForAccess: false,
                                                        isFinished: false, summary: nil), .what)
    XCTAssertFalse(BrowserImportSummary.showsOutcome(isImporting: false, isCheckingAccess: false, isWaitingForAccess: false,
                                                     isFinished: false, summary: nil))
    XCTAssertEqual(BrowserImportSummary.onboardingStage(isImporting: false, isCheckingAccess: false, isWaitingForAccess: true,
                                                        isFinished: false, summary: summary), .what)
    XCTAssertFalse(BrowserImportSummary.showsOutcome(isImporting: false, isCheckingAccess: false, isWaitingForAccess: true,
                                                     isFinished: false, summary: summary))
    XCTAssertEqual(BrowserImportSummary.onboardingStage(isImporting: true, isCheckingAccess: false, isWaitingForAccess: false,
                                                        isFinished: false, summary: summary), .importing)
  }

  /// Atlas, as on a real Mac: its signed-in account profile (`user-…`) is its default (Personal); its `Default`, used
  /// before sign-in, has no history and no session and isn't listed; profiles `Local State` names but that aren't on
  /// disk are skipped. With something in `Default` (a session), it's listed after the account's.
  func testAtlasProfilesComeFromLocalState() throws {
    try fixture.makeAtlas()
    let profiles = fixture.locator.profiles(for: .atlas)
    XCTAssertEqual(profiles.map(\.name), ["Person 1"])
    XCTAssertTrue(profiles[0].directory.lastPathComponent.hasPrefix("user-"))
    XCTAssertTrue(profiles[0].isDefault)
    let root = "Library/Application Support/com.openai.atlas/browser-data/host"
    try fixture.write(Data("SNSS".utf8) + Data(le32(3)), to: "\(root)/Default/Sessions/Session_1")
    XCTAssertEqual(fixture.locator.profiles(for: .atlas).map(\.name), ["Person 1", "Your ChatGPT Atlas"])
    XCTAssertEqual(fixture.locator.profiles(for: .atlas).map(\.isDefault), [true, false], "the account's stays the default")
    let payload = importer().read(browser: .atlas, profile: nil, types: [.history], now: now)
    XCTAssertEqual(payload.history.map(\.url), ["https://openai.com/", "https://chatgpt.com/"])
  }

  /// Setup's line under a browser before its count is in says only what that browser brings (it said "Tabs, bookmarks
  /// and passwords" for every Chromium, Atlas included).
  func testBroughtLineFollowsSupportedTypes() {
    let lines: [(ImportBrowser, String)] = [
      (.chrome, "Tabs, bookmarks and passwords"),
      (.safari, "Tabs, bookmarks and history"),
      (.firefox, "Tabs, bookmarks and history"),
      (.orion, "Tabs, bookmarks and history"),
      (.atlas, "Tabs, bookmarks and history"),
    ]
    for (browser, line) in lines { XCTAssertEqual(browser.broughtLine, line, "\(browser)") }
  }

  /// macOS 27 guards Chrome, Brave, Edge and Firefox (their folder's Authorize panel, else Files & Folders) and no
  /// other browser: every kind needs it first, then the Keychain for cookies and passwords (and Dia's tabs). Safari needs its folders
  /// (Full Disk Access); Arc and Zen nothing but the Keychain (Arc). Before 27, none is guarded but SigmaOS, another
  /// app's container on every macOS, whose passwords ask for Touch ID after its folder.
  func testPermissionsPerBrowserAndKind() {
    let saved = ImportBrowser.macOSProtectsBrowserData
    defer { ImportBrowser.macOSProtectsBrowserData = saved }
    ImportBrowser.macOSProtectsBrowserData = true
    XCTAssertEqual(Set(ImportBrowser.allCases.filter(\.dataFolderIsProtected)), [.chrome, .brave, .edge, .firefox, .sigmaOS])
    XCTAssertEqual(ImportBrowser.chrome.permissions(for: .history), [.browserData])
    XCTAssertEqual(ImportBrowser.chrome.permissions(for: .cookies), [.browserData, .keychain])
    XCTAssertEqual(ImportBrowser.chrome.permissions(for: [.passwords, .cookies, .history]), [.browserData, .keychain])
    XCTAssertEqual(ImportBrowser.firefox.permissions(for: .cookies), [.browserData], "Firefox cookies aren't encrypted")
    XCTAssertEqual(ImportBrowser.arc.permissions(for: .session), [])
    XCTAssertEqual(ImportBrowser.arc.permissions(for: .passwords), [.keychain])
    XCTAssertEqual(ImportBrowser.dia.permissions(for: [.session, .bookmarks]), [.keychain], "Dia's tabs are encrypted with its Safe Storage key")
    XCTAssertEqual(ImportBrowser.dia.permissions(for: [.bookmarks, .history]), [])
    XCTAssertEqual(ImportBrowser.zen.permissions(for: [.session, .cookies]), [])
    XCTAssertEqual(ImportBrowser.atlas.permissions(for: [.session, .history]), [])
    XCTAssertEqual(ImportBrowser.ardia.permissions(for: [.session, .history, .cookies]), [.keychain], "only cookies need a prompt; its folder isn't guarded")
    XCTAssertEqual(ImportBrowser.safari.permissions(for: [.history, .bookmarks]), [.fullDiskAccess])
    ImportBrowser.macOSProtectsBrowserData = false
    XCTAssertEqual(ImportBrowser.chrome.permissions(for: .cookies), [.keychain])
    XCTAssertEqual(ImportBrowser.allCases.filter(\.dataFolderIsProtected), [.sigmaOS])
    XCTAssertEqual(ImportBrowser.sigmaOS.permissions(for: [.session, .cookies, .history]), [.browserData], "its logins are in its folder")
    XCTAssertEqual(ImportBrowser.sigmaOS.permissions(for: [.passwords, .history]), [.browserData, .touchID])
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
    // What comes over's rows: the windows as the workspaces they'd become (a closed window and tab left out), the
    // pinned tab pinned.
    XCTAssertEqual(scan.windows?.count, 2, "two open windows")
    XCTAssertEqual(scan.windows?.flatMap(\.tabs).filter(\.pinned).map(\.url.host), ["pinned.example.com"])
    XCTAssertFalse(scan.blocked)
  }

  /// A browser macOS 27 protects but with no data folder (installed, never opened) isn't blocked: there's no switch for
  /// it in Files & Folders, and the import waited for one for good.
  func testAProtectedBrowserWithNoDataIsntBlocked() {
    let saved = ImportBrowser.macOSProtectsBrowserData
    defer { ImportBrowser.macOSProtectsBrowserData = saved }
    ImportBrowser.macOSProtectsBrowserData = true
    XCTAssertFalse(importer().scan(browser: .chrome).blocked)
  }

  /// A folder macOS turns down is found by listing it, for any browser, not only the ones it's known to keep: the
  /// Authorize panel opens on exactly the folder turned down (`refusedFolder`), and the count calls the browser blocked
  /// instead of empty. A pinned folder (EACCES) stands in for macOS's rule (EPERM) through the same listing.
  func testARefusedFolderIsFoundForAnyBrowser() throws {
    try XCTSkipIf(getuid() == 0, "root lists a locked folder")
    let saved = ImportBrowser.macOSProtectsBrowserData
    defer { ImportBrowser.macOSProtectsBrowserData = saved }
    ImportBrowser.macOSProtectsBrowserData = true
    try fixture.makeChrome(root: "Library/Application Support/Vivaldi")
    try fixture.makeArc()
    try fixture.makeArdia()
    let arcApp = fixture.url("Library/Application Support/Arc"), arcData = fixture.url("Library/Application Support/Arc/User Data")
    let ardiaApp = fixture.url("Library/Application Support/com.ardia.browser")
    let ardiaData = fixture.url("Library/Application Support/com.ardia.browser/Chromium")
    let vivaldi = fixture.url("Library/Application Support/Vivaldi")
    func lock(_ folders: [URL], _ body: () throws -> Void) rethrows {
      for folder in folders { try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path) }
      // Outer last-pinned first: a folder under a pinned one can't be changed.
      defer { for folder in folders.reversed() { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) } }
      try body()
    }
    XCTAssertFalse(ImportFileAccess.listingRefused(fixture.url("Library/Application Support/Nowhere")), "missing isn't refused")
    XCTAssertFalse(ImportFileAccess.listingRefused(vivaldi), "readable isn't refused")
    let cases: [(label: String, browser: ImportBrowser, pinned: [URL], refused: URL?)] = [
      ("readable", .arc, [], nil),
      ("Vivaldi's data folder", .vivaldi, [vivaldi], vivaldi),
      ("Arc's app folder: its own, not User Data", .arc, [arcApp], arcApp),
      ("only Arc's User Data", .arc, [arcData], arcData),
      ("both Arc folders: the outer first", .arc, [arcData, arcApp], arcApp),
      ("Ardia's app folder (session.json)", .ardia, [ardiaApp], ardiaApp),
      ("only Ardia's Chromium", .ardia, [ardiaData], ardiaData),
    ]
    for row in cases {
      lock(row.pinned) {
        XCTAssertEqual(fixture.locator.refusedFolder(for: row.browser)?.standardizedFileURL, row.refused?.standardizedFileURL, row.label)
        XCTAssertEqual(importer().scan(browser: row.browser).blocked, row.refused != nil, row.label)
      }
    }
    XCTAssertFalse(ImportBrowser.arc.dataFolderIsProtected || ImportBrowser.vivaldi.dataFolderIsProtected, "off the known list")
    // A file turned down on its own: the panel goes on its folder, only one of the browser's or inside one.
    let files: [(label: String, browser: ImportBrowser, file: URL, folder: URL?)] = [
      ("Arc's sidebar: its app folder", .arc, fixture.url("Library/Application Support/Arc/StorableSidebar.json"), arcApp),
      ("a profile's cookies: their own folder", .vivaldi, vivaldi.appendingPathComponent("Default/Network/Cookies"),
       vivaldi.appendingPathComponent("Default/Network")),
      ("above the browser's folders: none", .arc, fixture.url("Library/Application Support/Arc.json"), nil),
      ("Safari: Full Disk Access, not this", .safari, fixture.url("Library/Safari/History.db"), nil),
    ]
    for row in files {
      XCTAssertEqual(fixture.locator.folderToAuthorize(forRefusedFile: row.file.path, browser: row.browser)?.path,
                     row.folder?.standardizedFileURL.path, row.label)
    }
    // The count says which file it was turned down on, its folders listing fine.
    let sidebarFile = fixture.url("Library/Application Support/Arc/StorableSidebar.json")
    lock([sidebarFile]) {
      XCTAssertNil(fixture.locator.refusedFolder(for: .arc), "no folder kept")
      let scan = importer().scan(browser: .arc)
      XCTAssertTrue(scan.blocked, "a file kept on its own")
      XCTAssertEqual(scan.refusedFiles, [.session: sidebarFile.path], "names it, by its kind")
    }
    // A profile's cookies kept on their own: only that kind is named; the others are counted.
    let cookies = BrowserImportLocator.chromiumCookieDatabase(in: vivaldi.appendingPathComponent("Default"))
    lock([cookies]) {
      let scan = importer().scan(browser: .vivaldi)
      XCTAssertEqual(scan.refusedFiles, [.cookies: cookies.path], "only the cookies")
      XCTAssertNotNil(scan.counts[.history], "history still counted")
    }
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
    XCTAssertEqual(ImportBrowser.forBundleIdentifier("com.sigmaos.sigmaos.macos"), .sigmaOS, "SigmaOS as the default: its row comes first")
    XCTAssertNil(ImportBrowser.forBundleIdentifier("com.example.not-a-browser"))
  }

  // MARK: Bookmarks file

  /// Chrome's export: the bar is its own folder, marked; its other and mobile bookmarks are loose at the top. Folders
  /// nested three deep keep their order and titles, entities decoded, dates in seconds.
  @MainActor
  func testBookmarksFileFromChromeKeepsTheBarAndNestedFolders() throws {
    let file = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <!-- This is an automatically generated file.
         It will be read and overwritten.
         DO NOT EDIT! -->
    <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
    <TITLE>Bookmarks</TITLE>
    <H1>Bookmarks</H1>
    <DL><p>
        <DT><H3 ADD_DATE="1700000000" LAST_MODIFIED="1700000001" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
        <DL><p>
            <DT><A HREF="https://mail.example.com/" ADD_DATE="1700000100" ICON="data:image/png;base64,iVBORw0KGgo=">Mail</A>
            <DT><H3 ADD_DATE="1700000000" LAST_MODIFIED="0">Work</H3>
            <DL><p>
                <DT><A HREF="https://tracker.example.com/?a=1&amp;b=2" ADD_DATE="1700000200">Q&amp;A &#39;tracker&#39;</A>
                <DT><H3 ADD_DATE="1700000000">Docs</H3>
                <DL><p>
                    <DT><H3 ADD_DATE="1700000000">Specs</H3>
                    <DL><p>
                        <DT><A HREF="https://spec.example.com/" ADD_DATE="1700000300">Spec</A>
                    </DL><p>
                </DL><p>
            </DL><p>
        </DL><p>
        <DT><A HREF="https://news.example.com/" ADD_DATE="1700000400">News</A>
        <DT><H3 ADD_DATE="1700000000">Recipes</H3>
        <DL><p>
            <DT><A HREF="https://bread.example.com/" ADD_DATE="1700000500">Bread</A>
        </DL><p>
    </DL><p>
    """
    let bookmarks = try BookmarksHTMLReader.read(Data(file.utf8))
    XCTAssertEqual(bookmarks.bar, [
      .bookmark(title: "Mail", url: "https://mail.example.com/", added: Date(timeIntervalSince1970: 1_700_000_100)),
      .folder(title: "Work", children: [
        .bookmark(title: "Q&A 'tracker'", url: "https://tracker.example.com/?a=1&b=2", added: Date(timeIntervalSince1970: 1_700_000_200)),
        .folder(title: "Docs", children: [
          .folder(title: "Specs", children: [.bookmark(title: "Spec", url: "https://spec.example.com/", added: Date(timeIntervalSince1970: 1_700_000_300))]),
        ]),
      ]),
    ])
    XCTAssertEqual(bookmarks.other, [
      .bookmark(title: "News", url: "https://news.example.com/", added: Date(timeIntervalSince1970: 1_700_000_400)),
      .folder(title: "Recipes", children: [.bookmark(title: "Bread", url: "https://bread.example.com/", added: Date(timeIntervalSince1970: 1_700_000_500))]),
    ])
    XCTAssertTrue(bookmarks.readingList.isEmpty)

    // On Shelves as a browser's: the bar's loose pages and each folder a shelf, the nested folders kept.
    let library = BrowserLibrary()
    let counts = BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
      .shelveBookmarks(bookmarks, source: "file", now: now)
    XCTAssertEqual(counts.pages, 5)
    XCTAssertEqual(library.shelves.map(\.title), ["Bar", "Work", "Recipes", "Other"])
    XCTAssertEqual(library.shelfSections(library.shelves[1].id).map(\.path), [[], ["Docs", "Specs"]])
  }

  /// Firefox's export: its menu at the top, the toolbar and other bookmarks marked; separators, descriptions and
  /// lowercase tags read past.
  func testBookmarksFileFromFirefoxSortsTheToolbarAndOtherBookmarks() throws {
    let file = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <meta http-equiv="Content-Type" content="text/html; charset=UTF-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'self'; script-src 'none'; img-src data: *; object-src 'none'"></meta>
    <title>Bookmarks</title>
    <h1>Bookmarks Menu</h1>
    <dl><p>
        <dt><a href="https://menu.example.com/" add_date="1700000000" last_modified="1700000000">Menu page</a>
        <dd>A description that isn't a title
        <hr>
        <dt><h3 add_date="1700000000" last_modified="1700000000" personal_toolbar_folder="true">Bookmarks Toolbar</h3>
        <dl><p>
            <dt><a href="https://bar.example.com/" add_date="1700000000">Bar page</a>
        </dl><p>
        <dt><h3 add_date="1700000000" last_modified="1700000000" unfiled_bookmarks_folder="true">Other Bookmarks</h3>
        <dl><p>
            <dt><a href="https://other.example.com/" add_date="1700000000">Other page</a>
            <dt><h3>Travel</h3>
            <dl><p>
                <dt><a href="https://trains.example.com/" add_date="1700000000">Trains</a>
            </dl><p>
        </dl><p>
    </dl>
    """
    let bookmarks = try BookmarksHTMLReader.read(Data(file.utf8))
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    XCTAssertEqual(bookmarks.bar, [.bookmark(title: "Bar page", url: "https://bar.example.com/", added: date)])
    XCTAssertEqual(bookmarks.other, [
      .bookmark(title: "Menu page", url: "https://menu.example.com/", added: date),
      .bookmark(title: "Other page", url: "https://other.example.com/", added: date),
      .folder(title: "Travel", children: [.bookmark(title: "Trains", url: "https://trains.example.com/", added: date)]),
    ])
  }

  /// Safari's export: a folder per bookmarks folder (Favorites among them), and its Reading List to read later.
  func testBookmarksFileFromSafariSendsTheReadingListToUnsorted() throws {
    let file = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <HTML>
    <META charset="UTF-8">
    <Title>Bookmarks</Title>
    <H1>Bookmarks</H1>
    <DT><H3 FOLDED>Favorites</H3>
    <DL><p>
    <DT><A HREF="https://apple.example.com/">Apple</A>
    </DL><p>
    <DT><H3 FOLDED id="com.apple.ReadingList">Reading List</H3>
    <DL><p>
    <DT><A HREF="https://read.example.com/">Read later</A>
    </DL><p>
    </HTML>
    """
    let bookmarks = try BookmarksHTMLReader.read(Data(file.utf8))
    XCTAssertEqual(bookmarks.other, [.folder(title: "Favorites", children: [.bookmark(title: "Apple", url: "https://apple.example.com/")])])
    XCTAssertEqual(bookmarks.readingList, [.bookmark(title: "Read later", url: "https://read.example.com/")])
  }

  /// An empty file, or a bookmarks file with no bookmarks, reads as none; a file that isn't a bookmarks file is turned
  /// down, whatever's in it (a saved page's definition list too). One without the doctype still reads when its list is
  /// written as exports write it.
  func testBookmarksFileEmptyOrNotABookmarksFile() throws {
    for empty in ["", "  \n", "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n</DL><p>\n"] {
      XCTAssertEqual(try BookmarksHTMLReader.read(Data(empty.utf8)).count, 0, "\(empty.debugDescription) has none")
    }
    let notBookmarks: [(String, Data)] = [
      ("JSON", Data(#"{"roots": {"bookmark_bar": {"children": []}}}"#.utf8)),
      ("plain text", Data("https://example.com/\nhttps://example.org/\n".utf8)),
      ("a web page with links", Data(#"<html><body><a href="https://example.com/">Example</a></body></html>"#.utf8)),
      ("a saved page with a definition list and links", Data("""
        <html><body><nav><a href="https://example.com/">Home</a> <a href="https://example.com/about">About</a></nav>
        <dl><dt>Term</dt><dd>What it means, with <a href="https://example.com/term">a link</a>.</dd>
        <dt>Another</dt><dd>More words.</dd></dl>
        <footer><a href="https://example.com/privacy">Privacy</a></footer></body></html>
        """.utf8)),
      ("a CSV of passwords", Data("url,username,password\nhttps://example.com,me,secret\n".utf8)),
      ("binary", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0xFF, 0xFE])),
    ]
    for (name, data) in notBookmarks {
      XCTAssertThrowsError(try BookmarksHTMLReader.read(data), name) { XCTAssertEqual($0 as? BookmarksHTMLReader.ReadError, .notABookmarksFile, name) }
    }
    let undeclared = "<DL><p>\n<DT><A HREF=\"https://kept.example.com/\">Kept</A>\n</DL><p>\n"
    XCTAssertEqual(try BookmarksHTMLReader.read(Data(undeclared.utf8)).other, [.bookmark(title: "Kept", url: "https://kept.example.com/")])
  }

  /// Folders nested past what's read give their pages to the deepest folder kept: nothing is lost and nothing recurses
  /// without end. A tag left unclosed loses nothing after it, an impossible date is dropped, and a file in Windows
  /// Latin 1 still reads.
  func testBookmarksFileDeepNestingAndLatin1() throws {
    let depth = 200
    var file = "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<DL><p>\n"
    for level in 0..<depth { file += "<DT><H3>Level \(level)</H3>\n<DL><p>\n" }
    file += "<DT><A HREF=\"https://deep.example.com/\">Deep</A>\n"
    file += String(repeating: "</DL><p>\n", count: depth + 1)
    let bookmarks = try BookmarksHTMLReader.read(Data(file.utf8))
    let pages = bookmarks.other.flatMap { $0.flattened() }
    XCTAssertEqual(pages.map(\.bookmark.url), ["https://deep.example.com/"])
    XCTAssertEqual(pages.first?.folders.count, BookmarksHTMLReader.maxDepth)

    // A title left unclosed ends at the next tag: the folder and pages after it aren't swallowed.
    let unclosed = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <DL><p>
    <DT><A HREF="https://one.example.com/">One
    <DT><H3>Folder
    <DL><p>
    <DT><A HREF="https://two.example.com/">Two</A>
    </DL><p>
    <DT><A HREF="https://three.example.com/">Three</A>
    </DL><p>
    """
    XCTAssertEqual(try BookmarksHTMLReader.read(Data(unclosed.utf8)).other, [
      .bookmark(title: "One", url: "https://one.example.com/"),
      .folder(title: "Folder", children: [.bookmark(title: "Two", url: "https://two.example.com/")]),
      .bookmark(title: "Three", url: "https://three.example.com/"),
    ])
    // A date that can't be real (not finite, past what a date holds, before 1990, in the future) is none, so exporting
    // Shelves again can write every date.
    for value in ["inf", "1e30", "nan", "315532800", "\(Date().timeIntervalSince1970 + 30 * 86_400)"] {
      let file = "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<DL><p>\n<DT><A HREF=\"https://when.example.com/\" ADD_DATE=\"\(value)\">When</A>\n</DL>\n"
      XCTAssertEqual(try BookmarksHTMLReader.read(Data(file.utf8)).other, [.bookmark(title: "When", url: "https://when.example.com/")], value)
    }

    let latin1 = "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<DL><p>\n<DT><A HREF=\"https://cafe.example.com/\">Caf\u{e9}</A>\n</DL>\n"
    XCTAssertEqual(try BookmarksHTMLReader.read(try XCTUnwrap(latin1.data(using: .windowsCP1252))).other,
                   [.bookmark(title: "Caf\u{e9}", url: "https://cafe.example.com/")])
  }
}

/// Collects importer events (they're reported on the reading thread).
final class EventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [BrowserImportEvent] = []
  var all: [BrowserImportEvent] { lock.withLock { events } }
  func append(_ event: BrowserImportEvent) { lock.withLock { events.append(event) } }
}
