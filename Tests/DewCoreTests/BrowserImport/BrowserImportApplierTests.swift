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
    let payload = read(.chrome, [.history, .bookmarks, .session, .cookies, .passwords, .extensions])
    let database = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    try await database.writer.write { db in
      try TagRecord(id: UUID().uuidString, name: "work", color: "red", sortKey: 0).insert(db)
    }
    var received: [HTTPCookie] = []
    var logins: [ImportedPassword] = []
    let summary = try await BrowserImportApplier(library: library, database: database).apply(payload, cookieSink: { cookies, _ in
      received += cookies
      return cookies.count
    }, passwordSink: { passwords in
      logins += passwords
      return passwords.count
    })
    XCTAssertEqual(summary.passwords, 2)
    XCTAssertEqual(logins.map(\.host), ["accounts.example.com", "github.com"])
    XCTAssertEqual(summary.lockedPages, 1)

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
    XCTAssertTrue(summary.detailText.contains("2 passwords"), summary.detailText)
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

  /// Several profiles at once: the last used goes into Personal; another lands in a Dew
  /// profile of its name — its windows on it and named so, its bookmarks bar "Favorites (Work)", its cookies in that
  /// profile's store — and both profiles' bookmarks get a tag of the profile's name. Imported again: the same Dew
  /// profile, nothing twice.
  func testAnotherProfileLandsInADewProfileOfItsName() async throws {
    try fixture.makeChrome()
    let payload = read(.chrome, [.bookmarks, .session, .cookies])
    let library = BrowserLibrary()
    let database = try AppDatabase.inMemory()
    let applier = BrowserImportApplier(library: library, database: database)
    var sinks: [ProfileKind] = []
    let sink: ([HTTPCookie], ProfileKind) async -> Int = { cookies, profile in sinks.append(profile); return cookies.count }
    _ = try await applier.apply(payload, into: BrowserImportTarget(profileTag: "Personal"), cookieSink: sink)
    let work = try await applier.apply(payload, into: BrowserImportTarget(profileName: "Work", profileTag: "Work"), cookieSink: sink)
    XCTAssertEqual(work.workspaces, 3, "the same pages on another profile are that profile's own")
    let workProfile = try XCTUnwrap(library.profiles.first { $0.name == "Work" })
    XCTAssertEqual(library.profiles.count, 2)
    let onWork = library.workspaces.filter { $0.profileID == workProfile.id }
    XCTAssertEqual(onWork.map { $0.title ?? "" }, ["Favorites (Work)", "Chrome window 1 (Work)", "Chrome window 2 (Work)"])
    XCTAssertEqual(library.workspaces.filter { $0.profileID == nil }.map { $0.title ?? "" }, ["Favorites", "Chrome window 1", "Chrome window 2"])
    XCTAssertEqual(sinks, [.shared, .isolated(id: workProfile.id.uuidString)])
    let tags = try await tagNames(of: "https://papers.example.com/1", in: database)
    XCTAssertTrue(tags.contains("Work") && tags.contains("Personal"), "\(tags)")

    let again = try await applier.apply(payload, into: BrowserImportTarget(profileName: "Work", profileTag: "Work"), cookieSink: sink)
    XCTAssertEqual(again.workspaces, 0)
    XCTAssertEqual(library.profiles.count, 2, "found by name, not made again")

    // A profile with nothing of its own (only history) makes no Dew profile.
    var historyOnly = read(.chrome, [.history])
    historyOnly.session = []
    _ = try await applier.apply(historyOnly, into: BrowserImportTarget(profileName: "School", profileTag: "School"))
    XCTAssertFalse(library.profiles.contains { $0.name == "School" })
  }

  /// Several profiles' results: one profile's cookies coming in doesn't hide another's declined Keychain or cancel; a
  /// kind one profile just doesn't have isn't a failure when another brought it.
  func testOneProfilesSuccessDoesntHideAnothersFailure() {
    let personalGroup = UUID(), workGroup = UUID()
    var first = BrowserImportSummary(browser: .chrome)
    first.cookies = 40
    first.succeeded = [.cookies, .history, .session]
    first.unnamedFolders = [personalGroup]
    var second = BrowserImportSummary(browser: .chrome)
    second.succeeded = [.history]
    second.unnamedFolders = [workGroup]
    second.failures = [.cookies: .keychainDenied, .session: .notFound("Sessions"), .bookmarks: .cancelled]
    let combined = BrowserImportSummary.combined([first, second])
    XCTAssertEqual(combined?.cookies, 40)
    XCTAssertEqual(combined?.unnamedFolders, [personalGroup, workGroup], "every profile's unnamed groups get named")
    XCTAssertEqual(combined?.succeeded, [.cookies, .history, .session])
    XCTAssertEqual(combined?.failures[.cookies], .keychainDenied, "the second profile's cookies didn't come in")
    XCTAssertEqual(combined?.failures[.bookmarks], .cancelled)
    XCTAssertNil(combined?.failures[.session], "the second profile has no open windows: nothing failed")
    // In the other order too.
    XCTAssertEqual(BrowserImportSummary.combined([second, first])?.failures[.cookies], .keychainDenied)
    // A kind no profile has stays "not found".
    var third = BrowserImportSummary(browser: .chrome)
    third.failures = [.passwords: .notFound("Login Data")]
    XCTAssertEqual(BrowserImportSummary.combined([first, third])?.failures[.passwords], .notFound("Login Data"))
  }

  /// A second Arc profile's favorites past the applet places go in its own Favorites folder, even when Personal already
  /// has the same pages locked (its own import).
  func testAnotherProfilesExtraFavoritesArentTakenForPersonals() async throws {
    try fixture.makeArc()
    let library = BrowserLibrary()
    for index in 0..<BrowserLibrary.maxApplets {
      library.insertApplet(BrowserTab(url: URL(string: "https://app\(index).example.com/")!, title: "App"), in: .shared)
    }
    var payload = read(.arc, [.session])
    payload.applets += (0..<BrowserLibrary.maxApplets).map { ImportedSessionTab(url: URL(string: "https://work\($0).example.com/")!, locked: true) }
    let applier = BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
    _ = try await applier.apply(payload)
    XCTAssertTrue(library.workspaces.contains { $0.folders.contains { $0.name == "Favorites" } }, "Personal's extra favorites")
    _ = try await applier.apply(payload, into: BrowserImportTarget(profileName: "Work"))
    let work = try XCTUnwrap(library.profiles.first { $0.name == "Work" })
    let workPages = library.workspaces.filter { $0.profileID == work.id }.flatMap(\.tabs)
      .filter { FolderLayout.folder(of: $0)?.name == "Favorites" }.compactMap { $0.url?.host }
    // Its first six favorites are its applets; the last two, locked in Personal's folder too, go in its own.
    XCTAssertEqual(Set(workPages), ["work4.example.com", "work5.example.com"], "\(workPages)")
    XCTAssertEqual(library.applets(in: .profile(work.id)).count, BrowserLibrary.maxApplets)
  }

  /// A source profile named like Dew's Personal (not the browser's default) lands in "Personal (Chrome)", found again by
  /// that name: a second import makes no "Personal 2". The same when Personal was renamed to the source's name.
  func testASourceProfileNamedPersonalKeepsOneDewProfile() async throws {
    try fixture.makeChrome()
    let payload = read(.chrome, [.session])
    let library = BrowserLibrary()
    let applier = BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
    _ = try await applier.apply(payload, into: BrowserImportTarget(profileName: "personal"))
    let second = try await applier.apply(payload, into: BrowserImportTarget(profileName: "personal"))
    XCTAssertEqual(library.profiles.map(\.name), ["Personal", "personal (Chrome)"])
    XCTAssertEqual(second.workspaces, 0)

    let renamed = BrowserLibrary()
    var personal = renamed.personalProfile
    personal.name = "Work"
    renamed.updateProfile(personal)
    let other = BrowserImportApplier(library: renamed, database: try AppDatabase.inMemory())
    _ = try await other.apply(payload, into: BrowserImportTarget(profileName: "Work"))
    _ = try await other.apply(payload, into: BrowserImportTarget(profileName: "Work"))
    XCTAssertEqual(renamed.profiles.map(\.name), ["Work", "Work (Chrome)"])
    XCTAssertEqual(BrowserImportApplier.dewProfileName(source: "Work (Chrome)", browser: .chrome, personalName: "Work (Chrome)"),
                   "Work (Chrome) (Chrome)", "Personal renamed to the fixed name itself: still one fixed name")
  }

  /// Arc favorites of another profile are that Dew profile's applets.
  func testAnotherProfilesFavoritesAreItsApplets() async throws {
    try fixture.makeArc()
    let library = BrowserLibrary()
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
      .apply(read(.arc, [.session]), into: BrowserImportTarget(profileName: "Work"))
    let work = try XCTUnwrap(library.profiles.first { $0.name == "Work" })
    XCTAssertEqual(summary.applets, 2)
    XCTAssertEqual(library.applets(in: .profile(work.id)).count, 2)
    XCTAssertTrue(library.applets(in: .shared).isEmpty)
    XCTAssertEqual(library.workspaces.map { $0.title ?? "" }, ["Work", "Empty"], "Arc's spaces keep their names")
    XCTAssertTrue(library.workspaces.allSatisfy { $0.profileID == work.id })
  }

  /// Importing the same windows again (setup's import, then Import from Browser) adds no workspace whose pages are all
  /// in a workspace of the same name already; a window that gained a page, or a renamed workspace, still comes in.
  func testReimportDoesNotDuplicateWorkspaces() async throws {
    try fixture.makeChrome()
    let payload = read(.chrome, [.bookmarks, .session])
    let library = BrowserLibrary()
    let applier = BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
    let first = try await applier.apply(payload)
    XCTAssertEqual(first.workspaces, 3)
    // Rearranged since: a page closed in one, one added to another.
    library.workspaces[1].tabs.last.map { library.workspaces[1].removeFromTabs($0) }
    library.workspaces[2].addToTabs(BrowserTab(url: URL(string: "https://added.example.com/")!, title: "Added"))
    let second = try await applier.apply(payload)
    XCTAssertEqual(second.workspaces, 1, "only the window that lost a page comes in again")
    XCTAssertEqual(library.workspaces.count, 4)
    XCTAssertEqual(library.workspaces.filter { $0.title == "Chrome window 1" }.count, 2)
    library.workspaces[0].title = "Bar"
    let third = try await applier.apply(read(.chrome, [.bookmarks]))
    XCTAssertEqual(third.workspaces, 1, "a renamed Favorites workspace isn't the bookmarks bar any more")
  }

  /// The folders made from tab groups without a name are listed for Dew Agent to name; a named group's folder isn't, nor
  /// one whose workspace a re-import left out.
  func testUnnamedGroupFoldersAreListed() async throws {
    let tab = { (host: String, folder: String?, unnamed: Bool) in
      ImportedSessionTab(url: URL(string: "https://\(host)/")!, folders: folder.map { [$0] } ?? [], folderIsUnnamed: unnamed)
    }
    var payload = BrowserImportPayload(browser: .chrome)
    payload.session = [ImportedSessionWorkspace(title: "Chrome window 1", icon: "1.circle.fill",
                                                tabs: [tab("a.example", "Group 1", true), tab("b.example", "Research", false), tab("c.example", nil, false)])]
    payload.succeeded = [.session]
    let library = BrowserLibrary()
    let applier = BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
    let summary = try await applier.apply(payload)
    let workspace = try XCTUnwrap(library.workspaces.first)
    XCTAssertEqual(summary.unnamedFolders, workspace.folders.filter { $0.name == "Group 1" }.map(\.id))
    XCTAssertEqual(summary.unnamedFolders.count, 1)
    let again = try await applier.apply(payload)
    XCTAssertTrue(again.unnamedFolders.isEmpty)
  }

  /// Browsers' visit times have fractions finer than the millisecond the database keeps (Chrome's and Firefox's are in
  /// µs): a re-import still finds every one of them there. A key rounded to the millisecond missed those whose fraction
  /// was half a millisecond or more, and added them again.
  func testReimportWithSubMillisecondTimesAddsNoVisits() async throws {
    let base = Date(timeIntervalSince1970: 1_793_600_000)
    let visits = [0.000_1, 0.000_49, 0.000_5, 0.000_7, 0.000_999, 1.234_567_8, 2.999_9].enumerated().map { index, fraction in
      ImportedVisit(url: "https://example.com/\(index % 3)", title: "Page", date: base.addingTimeInterval(Double(index * 60) + fraction))
    }
    let database = try AppDatabase.inMemory()
    let first = try await database.writer.write { db in try BrowserImportApplier.writeHistory(visits, in: db) }
    XCTAssertEqual(first.visits, visits.count)
    let second = try await database.writer.write { db in try BrowserImportApplier.writeHistory(visits, in: db) }
    XCTAssertEqual(second.visits, 0, "every visit was already there")
    let stored = try await database.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
    XCTAssertEqual(stored, visits.count)
  }

  /// A corrupt file's visit times (not finite, before 1990, far in the future) are left out instead of trapping.
  func testImplausibleVisitTimesAreLeftOut() async throws {
    let visits = [
      ImportedVisit(url: "https://example.com/inf", title: "", date: Date(timeIntervalSinceReferenceDate: .infinity)),
      ImportedVisit(url: "https://example.com/huge", title: "", date: Date(timeIntervalSinceReferenceDate: 1e300)),
      ImportedVisit(url: "https://example.com/old", title: "", date: Date(timeIntervalSince1970: 0)),
      ImportedVisit(url: "https://example.com/ok", title: "", date: Date().addingTimeInterval(-60)),
    ]
    let database = try AppDatabase.inMemory()
    let result = try await database.writer.write { db in try BrowserImportApplier.writeHistory(visits, in: db) }
    XCTAssertEqual(result.visits, 1)
    let urls = try await database.writer.read { db in try HistoryItemRecord.fetchAll(db).map(\.url) }
    XCTAssertEqual(urls, ["https://example.com/ok"])
  }

  func testArcFoldersBecomeFoldersAndFoldersInThemDividers() async throws {
    try fixture.makeArc()
    let library = BrowserLibrary()
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(read(.arc, [.session]))
    XCTAssertEqual(summary.workspaces, 2)
    XCTAssertEqual(library.workspaces.map { $0.title ?? "" }, ["Work", "Empty"], "no \"Favorites (Arc)\" workspace")
    XCTAssertEqual(library.workspaces.map(\.icon), ["💼", "🏠"])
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
    // Favorites → the shared applets.
    XCTAssertEqual(library.applets(in: .shared).compactMap { $0.url?.host }, ["calendar.example.com", "mail.example.com"])
    XCTAssertEqual(library.applets(in: .shared).last?.overriddenTitle, "Mail")
    XCTAssertEqual(summary.applets, 2)
    XCTAssertEqual(summary.lockedPages, 2)
    XCTAssertEqual(summary.sidePages, 1)
    XCTAssertEqual(summary.folders, 1)
  }

  /// Applets already there stay; a favorite already an applet isn't added twice; what doesn't fit (6 places) goes in a
  /// "Favorites" folder at the top of the first new workspace, locked.
  func testFavoritesPastTheAppletPlacesGoInAFavoritesFolder() async throws {
    try fixture.makeArc()
    let library = BrowserLibrary()
    library.insertApplet(BrowserTab(url: URL(string: "https://mail.example.com/")!, title: "Mail"), in: .shared)
    for index in 0..<4 { library.insertApplet(BrowserTab(url: URL(string: "https://app\(index).example.com/")!, title: "App"), in: .shared) }
    var payload = read(.arc, [.session])
    payload.applets.append(ImportedSessionTab(url: URL(string: "https://extra.example.com/")!, title: "Extra", locked: true))
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(payload)
    XCTAssertEqual(library.applets(in: .shared).count, BrowserLibrary.maxApplets)
    XCTAssertEqual(library.applets(in: .shared).last?.url?.host, "calendar.example.com")
    XCTAssertEqual(summary.applets, 1, "mail.example.com was already an applet")
    let work = try XCTUnwrap(library.workspaces.first { $0.title == "Work" })
    let favorites = try XCTUnwrap(work.folders.first { $0.name == "Favorites" })
    XCTAssertEqual(work.tabs.first?.url?.host, "extra.example.com")
    XCTAssertEqual(FolderLayout.folder(of: work.tabs[0])?.id, favorites.id)
    XCTAssertTrue(work.tabs[0].locked)

    // Imported again (setup's import, then Import from Browser): the spaces are there already, and so is the extra
    // favorite, as a locked page in their Favorites folder: no new "Favorites" workspace for it.
    let count = library.workspaces.count
    let again = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(payload)
    XCTAssertEqual(again.workspaces, 0)
    XCTAssertEqual(library.workspaces.count, count)
    XCTAssertEqual(library.workspaces.flatMap(\.tabs).filter { $0.url?.host == "extra.example.com" }.count, 1)
  }

  /// Zen one to one: spaces → workspaces (names, icons), essentials → applets, pinned → locked pages, folders → folders
  /// (a sub-folder → a divider), a split → a side page.
  func testZenLandsOneToOne() async throws {
    try fixture.makeZen()
    let library = BrowserLibrary()
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(read(.zen, [.session]))
    XCTAssertEqual(library.workspaces.map { $0.title ?? "" }, ["Work", "Personal"])
    XCTAssertEqual(library.workspaces.map(\.icon), ["💼", "heart.fill"])
    XCTAssertEqual(library.applets(in: .shared).compactMap { $0.url?.host }, ["mail.example.com", "calendar.example.com"])
    let work = library.workspaces[0]
    XCTAssertEqual(work.tabs.map(\.locked), [true, true, true, false, false])
    XCTAssertEqual(work.folders.map(\.name), ["Projects"])
    XCTAssertEqual(work.folders.first?.dividers.map(\.name), ["Archive"])
    XCTAssertTrue(work.secondaryTab?.url?.host == "right.example.com")
    XCTAssertEqual(summary.applets, 2)
    XCTAssertEqual(summary.lockedPages, 4)
    XCTAssertEqual(summary.workspaces, 2)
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
