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

  func testChromeImportWritesHistoryShelvesWorkspacesAndCookies() async throws {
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
    XCTAssertEqual(summary.pinnedPages, 1)

    // History: 2 pages, 3 visits (chrome:// skipped).
    XCTAssertEqual(summary.historyItems, 2)
    XCTAssertEqual(summary.visits, 3)
    let example = try await database.writer.read { db in try HistoryItemRecord.filter(Column("url") == "https://example.com/").fetchOne(db) }
    XCTAssertEqual(example?.visitCount, 2)
    XCTAssertEqual(example?.visitCountScore, 200)
    XCTAssertEqual(example?.title, "Example")

    // Bookmarks onto Shelves: the bar's loose pages a "Bar" shelf, its folder a shelf with its folders, the rest an
    // "Other" shelf; javascript: / chrome:// skipped. No tags, no history items.
    XCTAssertEqual(summary.bookmarks, 5)
    XCTAssertEqual(summary.shelves, 3)
    XCTAssertEqual(library.shelves.map(\.title), ["Bar", "Work", "Other"])
    XCTAssertEqual(library.shelves.map(\.icon), ["⭐️", ShelfItem.defaultShelfIcon, "🗂️"])
    XCTAssertEqual(library.shelfSections(library.shelves[0].id).flatMap(\.pages).map(\.title), ["Mail", "A long bookmark title here"])
    XCTAssertEqual(library.shelfSections(library.shelves[1].id).map(\.path), [[], ["Research"]])
    let paper = try XCTUnwrap(library.shelvedPages(for: URL(string: "https://papers.example.com/1")!).first)
    XCTAssertEqual(paper.addedAt.timeIntervalSince1970, now.timeIntervalSince1970 - 86_400, accuracy: 0.001, "keeps Chrome's date_added")
    XCTAssertEqual(paper.source, "chrome")
    XCTAssertNil(library.unsortedShelf, "nothing to Unsorted from Chrome")
    let bookmarkRows = try await database.writer.read { db in
      (try TagRecord.fetchCount(db), try HistoryItemTagRecord.fetchCount(db),
       try HistoryItemRecord.filter(Column("url") == "https://mail.example.com/").fetchCount(db))
    }
    XCTAssertEqual(bookmarkRows.0, 1, "only the person's own tag")
    XCTAssertEqual(bookmarkRows.1, 0)
    XCTAssertEqual(bookmarkRows.2, 0, "a bookmark isn't a history item")

    // Workspaces: Bookmarks bar + one per window.
    XCTAssertEqual(library.workspaces.map { $0.title ?? "" }, ["Bookmarks bar", "Chrome window 1", "Chrome window 2"])
    XCTAssertEqual(library.workspaces[0].icon, "⭐️")
    XCTAssertEqual(library.workspaces[0].tabs.compactMap { $0.url?.host }, ["mail.example.com", "news.example.com", "tracker.example.com", "papers.example.com"])
    XCTAssertEqual(library.workspaces[1].tabs.map(\.pinned), [true, false])
    XCTAssertEqual(library.workspaces[1].tabs.first?.pinnedURL?.absoluteString, "https://pinned.example.com/")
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

  func testReimportDoesNotDuplicateHistoryOrShelves() async throws {
    try fixture.makeChrome()
    let payload = read(.chrome, [.history, .bookmarks])
    let database = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let applier = BrowserImportApplier(library: library, database: database)
    _ = try await applier.apply(payload)
    let rows = library.shelfItems.count
    let second = try await applier.apply(payload)
    XCTAssertEqual(second.visits, 0)
    XCTAssertEqual(second.bookmarks, 0)
    XCTAssertEqual(second.shelves, 0)
    XCTAssertEqual(library.shelfItems.count, rows)
    let visits = try await database.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
    XCTAssertEqual(visits, 3)
  }

  /// Several profiles at once: the last used goes into Personal; another lands in a Dew
  /// profile of its name — its windows on it and named so, its bookmarks bar "Bookmarks bar (Work)", its cookies in that
  /// profile's store. Shelves are one for every profile: the same bookmarks land on the same shelves once. Imported
  /// again: the same Dew profile, nothing twice.
  func testAnotherProfileLandsInADewProfileOfItsName() async throws {
    try fixture.makeChrome()
    var payload = read(.chrome, [.bookmarks, .session, .cookies])
    // An extension's own data goes where the profile's cookies go.
    var ext = ImportedExtension(id: BrowserImportFixtureHome.extensionID, name: "Helper")
    ext.data = [ImportedExtensionData(folder: URL(fileURLWithPath: "/staged/1"), stores: ["Local Extension Settings/x"])]
    payload.extensions = [ext]
    let library = BrowserLibrary()
    let database = try AppDatabase.inMemory()
    let applier = BrowserImportApplier(library: library, database: database)
    var sinks: [ProfileKind] = []
    let sink: ([HTTPCookie], ProfileKind) async -> Int = { cookies, profile in sinks.append(profile); return cookies.count }
    let personal = try await applier.apply(payload, into: .personal, cookieSink: sink)
    payload.extensions[0].data[0].folder = URL(fileURLWithPath: "/staged/2")
    let work = try await applier.apply(payload, into: BrowserImportTarget(profileName: "Work"), cookieSink: sink)
    XCTAssertEqual(work.workspaces, 3, "the same pages on another profile are that profile's own")
    let workProfile = try XCTUnwrap(library.profiles.first { $0.name == "Work" })
    XCTAssertEqual(library.profiles.count, 2)
    let onWork = library.workspaces.filter { $0.profileID == workProfile.id }
    XCTAssertEqual(onWork.map { $0.title ?? "" }, ["Bookmarks bar (Work)", "Chrome window 1 (Work)", "Chrome window 2 (Work)"])
    XCTAssertEqual(library.workspaces.filter { $0.profileID == nil }.map { $0.title ?? "" }, ["Bookmarks bar", "Chrome window 1", "Chrome window 2"])
    XCTAssertEqual(sinks, [.shared, .isolated(id: workProfile.id.uuidString)])
    XCTAssertEqual(personal.extensions.first?.data.map(\.profile), [.shared])
    XCTAssertEqual(work.extensions.first?.data.map(\.profile), [.isolated(id: workProfile.id.uuidString)])
    // Both profiles' data stay with the one extension, each for its own profile.
    let both = try XCTUnwrap(BrowserImportSummary.combined([personal, work]))
    XCTAssertEqual(both.extensions.count, 1)
    XCTAssertEqual(both.extensions[0].data.map(\.folder.path), ["/staged/1", "/staged/2"])
    XCTAssertEqual(work.bookmarks, 0, "the same bookmarks are on Shelves already")
    XCTAssertEqual(library.shelves.map(\.title), ["Bar", "Work", "Other"])

    let again = try await applier.apply(payload, into: BrowserImportTarget(profileName: "Work"), cookieSink: sink)
    XCTAssertEqual(again.workspaces, 0)
    XCTAssertEqual(library.profiles.count, 2, "found by name, not made again")

    // A profile with nothing of its own (only history) makes no Dew profile.
    var historyOnly = read(.chrome, [.history])
    historyOnly.session = []
    _ = try await applier.apply(historyOnly, into: BrowserImportTarget(profileName: "School"))
    XCTAssertFalse(library.profiles.contains { $0.name == "School" })
  }

  /// Extensions are per profile: a source profile's extensions land in its Dew profile, on there if
  /// they were on; the same one from two profiles is on in both.
  func testExtensionsLandInTheirSourceProfilesDewProfile() async throws {
    try fixture.makeChrome()
    var payload = read(.chrome, [.session, .cookies])
    payload.extensions = [ImportedExtension(id: "a", name: "A"), ImportedExtension(id: "b", name: "B", isEnabled: false)]
    let library = BrowserLibrary()
    let applier = BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
    let personal = try await applier.apply(payload, into: .personal)
    payload.extensions = [ImportedExtension(id: "a", name: "A", isEnabled: false), ImportedExtension(id: "c", name: "C")]
    let work = try await applier.apply(payload, into: BrowserImportTarget(profileName: "Work"))
    let workID = try XCTUnwrap(library.profiles.first { $0.name == "Work" }).id
    let personalID = BrowserProfile.personalID
    XCTAssertEqual(personal.extensions.map(\.onProfiles), [[personalID], []])
    XCTAssertEqual(personal.extensions.map(\.profiles), [[personalID], [personalID]])
    XCTAssertEqual(work.extensions.map(\.onProfiles), [[], [workID]])

    let merged = ImportedExtension.merging(personal.extensions, work.extensions)
    XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
    XCTAssertEqual(merged[0].onProfiles, [personalID], "on in Personal, off in Work")
    XCTAssertEqual(merged[0].profiles, [personalID, workID])
    XCTAssertTrue(merged[0].isEnabled)

    // A profile with nothing of its own makes no Dew profile: its extensions land in Personal.
    var extensionsOnly = read(.chrome, [.history])
    extensionsOnly.session = []
    extensionsOnly.extensions = [ImportedExtension(id: "d", name: "D")]
    let school = try await applier.apply(extensionsOnly, into: BrowserImportTarget(profileName: "School"))
    XCTAssertEqual(school.extensions.first?.onProfiles, [personalID])

    // The only source profile's land in every profile (none named), on there if they were on.
    payload.extensions = [ImportedExtension(id: "e", name: "E"), ImportedExtension(id: "f", name: "F", isEnabled: false)]
    let only = try await applier.apply(payload, into: BrowserImportTarget(isOnlyProfile: true))
    XCTAssertEqual(only.extensions.map(\.profiles), [[], []], "every profile")
    XCTAssertEqual(only.extensions.map(\.isEnabled), [true, false], "one off there comes over off")

    // One from a folder lands as a Web Store one does. From several source profiles: in the one it came from, or in
    // both when two have it, on where it was on; its data goes to that source's Dew profile.
    var folder = ImportedExtension(id: "g", name: "G", folder: URL(fileURLWithPath: "/dev/g"))
    folder.data = [ImportedExtensionData(folder: URL(fileURLWithPath: "/staged/g"), stores: ["Local Extension Settings/g"])]
    payload.extensions = [folder]
    let fromFolder = try await applier.apply(payload, into: BrowserImportTarget(profileName: "Work"))
    XCTAssertEqual(fromFolder.extensions.first?.profiles, [workID])
    XCTAssertEqual(fromFolder.extensions.first?.onProfiles, [workID])
    XCTAssertEqual(fromFolder.extensions.first?.data.map(\.profile), [.isolated(id: workID.uuidString)])
    var offInPersonal = folder
    offInPersonal.isEnabled = false
    payload.extensions = [offInPersonal]
    let folderInPersonal = try await applier.apply(payload, into: .personal)
    let both = ImportedExtension.merging(folderInPersonal.extensions, fromFolder.extensions)
    XCTAssertEqual(both.first?.profiles, [personalID, workID], "found in two: starts on both")
    XCTAssertEqual(both.first?.onProfiles, [workID], "on only where it was on")
    // From the only source profile: every profile, off everywhere when it was off there.
    payload.extensions = [folder, ImportedExtension(id: "h", name: "H", isEnabled: false, folder: URL(fileURLWithPath: "/dev/h"))]
    let folderOnly = try await applier.apply(payload, into: BrowserImportTarget(isOnlyProfile: true))
    XCTAssertEqual(folderOnly.extensions.map(\.profiles), [[], []], "every profile")
    XCTAssertEqual(folderOnly.extensions.map(\.isEnabled), [true, false])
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
    first.sources = [personalGroup: "Dia: Personal"]
    second.sources = [workGroup: "Dia: Work"]
    first.spaceSources = [personalGroup: "dia:Default/personal"]
    second.spaceSources = [workGroup: "dia:Profile 2/work"]
    second.failures = [.cookies: .keychainDenied, .session: .notFound("Sessions"), .bookmarks: .cancelled]
    let combined = BrowserImportSummary.combined([first, second])
    XCTAssertEqual(combined?.cookies, 40)
    XCTAssertEqual(combined?.unnamedFolders, [personalGroup, workGroup], "every profile's unnamed groups get named")
    XCTAssertEqual(combined?.sources.count, 2, "every profile's workspaces are recorded, for setup to name")
    XCTAssertEqual(combined?.spaceSources.count, 2, "and the spaces they came from, for the next import to find")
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

  /// A second Arc profile's favorites past the favorite places go in its own Favorites folder, even when Personal already
  /// has the same pages pinned (its own import).
  func testAnotherProfilesExtraFavoritesArentTakenForPersonals() async throws {
    try fixture.makeArc()
    let library = BrowserLibrary()
    for index in 0..<BrowserLibrary.defaultFavoriteLimit {
      library.insertFavorite(BrowserTab(url: URL(string: "https://app\(index).example.com/")!, title: "App"), in: .shared)
    }
    var payload = read(.arc, [.session])
    payload.favorites += (0..<BrowserLibrary.defaultFavoriteLimit).map { ImportedSessionTab(url: URL(string: "https://work\($0).example.com/")!, pinned: true) }
    let applier = BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
    _ = try await applier.apply(payload)
    XCTAssertTrue(library.workspaces.contains { $0.folders.contains { $0.name == "More favorites" } }, "Personal's extra favorites")
    _ = try await applier.apply(payload, into: BrowserImportTarget(profileName: "Work"))
    let work = try XCTUnwrap(library.profiles.first { $0.name == "Work" })
    let workPages = library.workspaces.filter { $0.profileID == work.id }.flatMap(\.tabs)
      .filter { FolderLayout.folder(of: $0)?.name == "More favorites" }.compactMap { $0.url?.host }
    // Its first six favorites are its favorites; the last two, pinned in Personal's folder too, go in its own.
    XCTAssertEqual(Set(workPages), ["work4.example.com", "work5.example.com"], "\(workPages)")
    XCTAssertEqual(library.favorites(in: .profile(work.id)).count, BrowserLibrary.defaultFavoriteLimit)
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

  /// Arc favorites of another profile are that Dew profile's favorites.
  func testAnotherProfilesFavoritesAreItsFavorites() async throws {
    try fixture.makeArc()
    let library = BrowserLibrary()
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
      .apply(read(.arc, [.session]), into: BrowserImportTarget(profileName: "Work"))
    let work = try XCTUnwrap(library.profiles.first { $0.name == "Work" })
    XCTAssertEqual(summary.favorites, 2)
    XCTAssertEqual(library.favorites(in: .profile(work.id)).count, 2)
    XCTAssertTrue(library.favorites(in: .shared).isEmpty)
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
    // An import from before Favorites named the tiles called the bar's workspace "Favorites": still the same bar.
    library.workspaces[0].title = "Favorites"
    let again = try await applier.apply(read(.chrome, [.bookmarks]))
    XCTAssertEqual(again.workspaces, 0, "the bar's workspace under its earlier name comes in once")
    library.workspaces[0].title = "Bar"
    let third = try await applier.apply(read(.chrome, [.bookmarks]))
    XCTAssertEqual(third.workspaces, 1, "a renamed bar workspace isn't the bookmarks bar any more")
  }

  /// A space imported again (one with a lasting id: Dia's) adds only its new pages to the workspace the first import
  /// made of it (`ImportSpacesStore`'s record), a pinned one into its pinned folder: no second copy, renamed since or not.
  /// A page counts by its address, case and all, as often as it's there, a copy in the same place first. A workspace no
  /// import made of that space (the person's own "Work" sharing a page or "Solo" holding all, another space now called
  /// "Work") never gets its pages or hides the space, and numbered windows don't merge.
  func testReimportedSpaceAddsOnlyItsNewPages() async throws {
    func space(_ extra: [ImportedSessionTab] = [], title: String = "Work", id: String? = "Default/work") -> BrowserImportPayload {
      var payload = BrowserImportPayload(browser: .dia)
      payload.session = [ImportedSessionWorkspace(title: title, icon: "1.circle.fill", tabs: [
        ImportedSessionTab(url: URL(string: "https://docs.example.com/")!, pinned: true, folders: ["Docs"]),
        ImportedSessionTab(url: URL(string: "https://dash.example.com/Case")!),
        ImportedSessionTab(url: URL(string: "https://old.example.com/")!, folders: ["Old"]),
      ] + extra, sourceID: id)]
      payload.succeeded = [.session]
      return payload
    }
    let library = BrowserLibrary()
    let own = Workspace(title: "Work", icon: "star.fill")
    own.addToTabs(BrowserTab(url: URL(string: "https://dash.example.com/Case")!, title: "Dashboard"))
    library.insertIntoWorkspaces(own, at: 0)
    let first = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(space())
    XCTAssertEqual(first.workspaces, 1, "the person's own Work, sharing a page, isn't the space: it comes in beside it")
    let imported = try XCTUnwrap(library.workspaces.first { $0 !== own && $0.title == "Work" })
    XCTAssertEqual(first.spaceSources, [imported.id: "dia:Default/work"])

    let applier = BrowserImportApplier(library: library, database: try AppDatabase.inMemory(), earlierSpaces: first.spaceSources)
    let second = try await applier.apply(space([
      ImportedSessionTab(url: URL(string: "https://spec.example.com/")!, pinned: true, folders: ["Docs"]),
      ImportedSessionTab(url: URL(string: "https://dash.example.com/case")!),
      ImportedSessionTab(url: URL(string: "https://docs.example.com/")!, folders: ["Reading"]),
      ImportedSessionTab(url: URL(string: "https://notes.example.com/")!, folders: ["Group 1"], folderIsUnnamed: true),
      ImportedSessionTab(url: URL(string: "https://dash.example.com/Case/")!),
      ImportedSessionTab(url: URL(string: "https://old.example.com/")!, pinned: true, folders: ["New"]),
    ]))
    XCTAssertEqual(second.workspaces, 0, "no second Work")
    XCTAssertEqual(second.tabs, 6, "/case and /Case/ are other pages than /Case; docs' and old's second places come too")
    let olds = imported.tabs.filter { $0.url?.host == "old.example.com" }
    XCTAssertEqual(olds.map { [$0.pinned ? "pinned" : "open", FolderLayout.folder(of: $0)?.name ?? ""] }.sorted { $0[0] < $1[0] },
                   [["open", "Old"], ["pinned", "New"]], "the new pinned copy comes in as the pinned one")
    let spec = try XCTUnwrap(imported.tabs.first { $0.url?.host == "spec.example.com" })
    XCTAssertTrue(spec.pinned)
    XCTAssertTrue(PinnedSection.contains(spec))
    XCTAssertEqual(FolderLayout.folder(of: spec)?.name, "Docs", "it joins the space's pinned folder")
    XCTAssertEqual(imported.folders.filter { $0.name == "Docs" }.count, 1)
    XCTAssertEqual(second.unnamedFolders, imported.folders.filter { $0.name == "Group 1" }.map(\.id), "a new unnamed group is listed")
    // Dew Agent named that group since: a new page of it joins the named folder, not a second "Group 1".
    let group = try XCTUnwrap(imported.folders.first { $0.name == "Group 1" })
    group.name = "Research notes"
    let grown = try await applier.apply(space([
      ImportedSessionTab(url: URL(string: "https://notes.example.com/")!, folders: ["Group 1"], folderIsUnnamed: true),
      ImportedSessionTab(url: URL(string: "https://ideas.example.com/")!, folders: ["Group 1"], folderIsUnnamed: true),
    ]))
    XCTAssertEqual(grown.tabs, 1)
    let ideas = try XCTUnwrap(imported.tabs.first { $0.url?.host == "ideas.example.com" })
    XCTAssertEqual(FolderLayout.folder(of: ideas)?.id, group.id, "a group's new page joins the folder its pages are in")
    XCTAssertEqual(grown.unnamedFolders, [])

    let renamed = try await applier.apply(space([ImportedSessionTab(url: URL(string: "https://news.example.com/")!)], title: "Studio"))
    XCTAssertEqual(renamed.workspaces + renamed.tabs, 1, "renamed in Dia, it still finds its workspace")
    XCTAssertTrue(imported.tabs.contains { $0.url?.host == "news.example.com" })
    var another = BrowserImportPayload(browser: .dia)
    another.session = [ImportedSessionWorkspace(title: "Work", icon: "2.circle.fill",
                                                tabs: [ImportedSessionTab(url: URL(string: "https://other.example.com/")!)], sourceID: "Default/other")]
    another.succeeded = [.session]
    let reused = try await applier.apply(another)
    XCTAssertEqual(reused.workspaces, 1, "another space now called Work comes in as its own")
    XCTAssertFalse((imported.tabs + own.tabs).contains { $0.url?.host == "other.example.com" })
    XCTAssertEqual(own.tabs.count, 1)
    let handMade = Workspace(title: "Solo", icon: "star.fill")
    handMade.addToTabs(BrowserTab(url: URL(string: "https://solo.example.com/")!, title: "Solo"))
    library.insertIntoWorkspaces(handMade, at: 0)
    var solo = BrowserImportPayload(browser: .dia)
    solo.session = [ImportedSessionWorkspace(title: "Solo", icon: "3.circle.fill",
                                             tabs: [ImportedSessionTab(url: URL(string: "https://solo.example.com/")!, pinned: true)],
                                             sourceID: "Default/solo")]
    solo.succeeded = [.session]
    let soloSpace = try await applier.apply(solo)
    XCTAssertEqual(soloSpace.workspaces, 1, "a Solo of the person's holding all its pages doesn't swallow the space")
    XCTAssertEqual(handMade.tabs.count, 1)
    // One page in two groups: a new page of the second joins the second, not the first that holds that page too.
    func groups(_ extra: [ImportedSessionTab] = []) -> BrowserImportPayload {
      var payload = BrowserImportPayload(browser: .dia)
      payload.session = [ImportedSessionWorkspace(title: "Groups", icon: "4.circle.fill", tabs: [
        ImportedSessionTab(url: URL(string: "https://shared.example.com/")!, folders: ["A"]),
        ImportedSessionTab(url: URL(string: "https://shared.example.com/")!, folders: ["B"]),
      ] + extra, sourceID: "Default/groups")]
      payload.succeeded = [.session]
      return payload
    }
    let made = try await applier.apply(groups())
    _ = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory(), earlierSpaces: made.spaceSources)
      .apply(groups([ImportedSessionTab(url: URL(string: "https://late.example.com/")!, folders: ["B"])]))
    let late = try XCTUnwrap(library.workspaces.first { $0.title == "Groups" }?.tabs.first { $0.url?.host == "late.example.com" })
    XCTAssertEqual(FolderLayout.folder(of: late)?.name, "B")

    let again = try await applier.apply(space())
    XCTAssertEqual(again.workspaces + again.tabs, 0, "nothing new: nothing comes in")
    let windows = try await applier.apply(space([ImportedSessionTab(url: URL(string: "https://late.example.com/")!)], id: nil))
    XCTAssertEqual(windows.workspaces, 1, "numbered windows (no lasting id) don't merge")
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
    XCTAssertEqual(library.workspaces.map { $0.title ?? "" }, ["Work", "Empty"], "no \"More favorites (Arc)\" workspace")
    XCTAssertEqual(library.workspaces.map(\.icon), ["💼", "🏠"])
    let work = try XCTUnwrap(library.workspaces.first { $0.title == "Work" })
    let titles = work.tabs.map { $0.overriddenTitle ?? $0.url?.absoluteString ?? "" }
    XCTAssertEqual(titles, ["Roadmap", "https://docs.example.com/old", "https://left.example.com/", "https://right.example.com/", "Board"])
    XCTAssertEqual(work.folders.map(\.name), ["Projects"])
    let folder = try XCTUnwrap(work.folders.first)
    XCTAssertEqual(folder.dividers.map(\.name), ["Archive"], "a folder in a folder: a divider there")
    XCTAssertEqual(FolderLayout.membership(of: work.tabs[0]), FolderMembership(folderID: folder.id))
    XCTAssertEqual(FolderLayout.membership(of: work.tabs[1]), FolderMembership(folderID: folder.id, dividerID: folder.dividers[0].id))
    XCTAssertTrue(work.tabs[0].pinned)
    XCTAssertNil(work.tabs[2].folderID)
    XCTAssertTrue(work.tabs[3].displayInSideView)
    XCTAssertTrue(work.secondaryTab === work.tabs[3])
    XCTAssertTrue(work.primaryTab === work.tabs[0])
    // Favorites → the shared favorites.
    XCTAssertEqual(library.favorites(in: .shared).compactMap { $0.url?.host }, ["calendar.example.com", "mail.example.com"])
    XCTAssertEqual(library.favorites(in: .shared).last?.overriddenTitle, "Mail")
    XCTAssertEqual(summary.favorites, 2)
    XCTAssertEqual(summary.pinnedPages, 2)
    XCTAssertEqual(summary.sidePages, 1)
    XCTAssertEqual(summary.folders, 1)
  }

  /// Favorites already there stay; a favorite already a favorite isn't added twice; what doesn't fit (6 places) goes in a
  /// "More favorites" folder at the top of the first new workspace, pinned.
  func testFavoritesPastTheFavoritePlacesGoInAFavoritesFolder() async throws {
    try fixture.makeArc()
    let library = BrowserLibrary()
    library.insertFavorite(BrowserTab(url: URL(string: "https://mail.example.com/")!, title: "Mail"), in: .shared)
    for index in 0..<4 { library.insertFavorite(BrowserTab(url: URL(string: "https://app\(index).example.com/")!, title: "App"), in: .shared) }
    var payload = read(.arc, [.session])
    payload.favorites.append(ImportedSessionTab(url: URL(string: "https://extra.example.com/")!, title: "Extra", pinned: true))
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(payload)
    XCTAssertEqual(library.favorites(in: .shared).count, BrowserLibrary.defaultFavoriteLimit)
    XCTAssertEqual(library.favorites(in: .shared).last?.url?.host, "calendar.example.com")
    XCTAssertEqual(summary.favorites, 1, "mail.example.com was already an applet")
    let work = try XCTUnwrap(library.workspaces.first { $0.title == "Work" })
    let favorites = try XCTUnwrap(work.folders.first { $0.name == "More favorites" })
    XCTAssertEqual(work.tabs.first?.url?.host, "extra.example.com")
    XCTAssertEqual(FolderLayout.folder(of: work.tabs[0])?.id, favorites.id)
    XCTAssertTrue(work.tabs[0].pinned)

    // Imported again (setup's import, then Import from Browser): the spaces are there already, and so is the extra
    // favorite, as a pinned page in their "More favorites" folder: no new "More favorites" workspace for it.
    let count = library.workspaces.count
    let again = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(payload)
    XCTAssertEqual(again.workspaces, 0)
    XCTAssertEqual(library.workspaces.count, count)
    XCTAssertEqual(library.workspaces.flatMap(\.tabs).filter { $0.url?.host == "extra.example.com" }.count, 1)
  }

  /// Zen one to one: spaces → workspaces (names, icons), essentials → favorites, pinned → pinned pages, folders → folders
  /// (a sub-folder → a divider), a split → a side page.
  func testZenLandsOneToOne() async throws {
    try fixture.makeZen()
    let library = BrowserLibrary()
    let summary = try await BrowserImportApplier(library: library, database: try AppDatabase.inMemory()).apply(read(.zen, [.session]))
    XCTAssertEqual(library.workspaces.map { $0.title ?? "" }, ["Work", "Personal"])
    XCTAssertEqual(library.workspaces.map(\.icon), ["💼", "heart.fill"])
    XCTAssertEqual(library.favorites(in: .shared).compactMap { $0.url?.host }, ["mail.example.com", "calendar.example.com"])
    let work = library.workspaces[0]
    XCTAssertEqual(work.tabs.map(\.pinned), [true, true, true, false, false])
    XCTAssertEqual(work.folders.map(\.name), ["Projects"])
    XCTAssertEqual(work.folders.first?.dividers.map(\.name), ["Archive"])
    XCTAssertTrue(work.secondaryTab?.url?.host == "right.example.com")
    XCTAssertEqual(summary.favorites, 2)
    XCTAssertEqual(summary.pinnedPages, 4)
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

  // MARK: Shelves

  private func applier(_ library: BrowserLibrary) throws -> BrowserImportApplier {
    BrowserImportApplier(library: library, database: try AppDatabase.inMemory())
  }

  private func page(_ title: String, _ host: String, added: Date? = nil) -> ImportedBookmarkNode {
    .bookmark(title: title, url: "https://\(host).example.com/", added: added)
  }

  func testBookmarksBecomeShelvesWithTheirTreeAndTheReadingListGoesToUnsorted() throws {
    let library = BrowserLibrary()
    let bookmarks = ImportedBookmarks(
      bar: [page("Mail", "mail"), .folder(title: "Work", children: [page("Tracker", "tracker"), .folder(title: "Docs", children: [page("Spec", "spec")]),
                                                                    page("Board", "board")])],
      other: [page("Loose", "loose"), .folder(title: "Recipes", children: [page("Bread", "bread"), .folder(title: "Nothing", children: [])]),
              .folder(title: "Empty", children: []),
              .folder(title: "Bookmarklets", children: [.bookmark(title: "Tool", url: "javascript:void(0)"), .folder(title: "Deeper", children: [])])],
      readingList: [page("Old read", "old", added: now.addingTimeInterval(-40 * 86_400)), page("New read", "new", added: now.addingTimeInterval(-60))])
    let counts = try applier(library).shelveBookmarks(bookmarks, source: "safari", now: now)
    XCTAssertEqual(counts.pages, 8)
    XCTAssertEqual(counts.shelves, 4, "a folder with no page Dew can open makes no shelf")
    XCTAssertEqual(library.shelves.map(\.title), ["Bar", "Work", "Recipes", "Other"])
    XCTAssertEqual(library.shelfChildren(of: library.shelves[2].id).map(\.title), ["Bread"], "nor a folder")
    let work = library.shelves[1]
    XCTAssertEqual(library.shelfSections(work.id).map(\.path), [[], ["Docs"]])
    XCTAssertEqual(library.shelfSections(work.id).map { $0.pages.map(\.title) }, [["Tracker", "Board"], ["Spec"]], "the browser's order")
    XCTAssertEqual(library.shelfChildren(of: work.id).map(\.title), ["Tracker", "Docs", "Board"])
    // The Reading List: Unsorted, newest first, each with its date (an old one already faded).
    XCTAssertEqual(library.unsortedPages.map(\.title), ["New read", "Old read"])
    XCTAssertEqual(ShelfAging(addedAt: library.unsortedPages[1].addedAt, now: now), .faded)
    XCTAssertEqual(Set(library.shelfItems.values.filter { !$0.isUnsorted }.map(\.source)), ["safari"])
    XCTAssertEqual(library.shelvedPages(for: URL(string: "https://mail.example.com/")!).first?.addedAt, now, "no date: now")
  }

  func testReimportMatchesShelvesByNameFoldersByPathAndSkipsPagesAlreadyThere() throws {
    let library = BrowserLibrary()
    // The person's own "work" shelf, with the tracker on it already, and Unsorted with a page.
    let mine = library.addShelf(title: "work", icon: "💼")
    library.placePage(url: URL(string: "https://tracker.example.com")!, title: "My tracker", in: mine.id)
    library.saveToUnsorted(url: URL(string: "https://new.example.com/")!, title: "Saved here")
    let bookmarks = ImportedBookmarks(
      bar: [.folder(title: "Work", children: [page("Tracker", "tracker"), .folder(title: "Docs", children: [page("Spec", "spec")])])],
      other: [], readingList: [page("New read", "new", added: now.addingTimeInterval(-60)), page("Other read", "other")])
    let importer = try applier(library)
    let first = importer.shelveBookmarks(bookmarks, source: "chrome", now: now)
    XCTAssertEqual(first.shelves, 0, "\"Work\" is the person's \"work\"")
    XCTAssertEqual(first.pages, 2, "the tracker and the saved page are there already")
    XCTAssertEqual(library.shelves.map(\.title), ["work"])
    XCTAssertEqual(library.shelves.first?.icon, "💼")
    XCTAssertEqual(library.shelfChildren(of: mine.id).map(\.title), ["My tracker", "Docs"])
    XCTAssertEqual(library.unsortedPages.map(\.title), ["Saved here", "Other read"])
    let rows = library.shelfItems.count
    let again = importer.shelveBookmarks(bookmarks, source: "chrome", now: now)
    XCTAssertEqual(again.pages, 0)
    XCTAssertEqual(again.shelves, 0)
    XCTAssertEqual(library.shelfItems.count, rows, "Docs found by its path, not made twice")
    // A page the person moved elsewhere comes back where the browser keeps it (only that folder is looked in).
    library.placePage(url: URL(string: "https://spec.example.com/")!, title: "", in: mine.id)
    XCTAssertEqual(importer.shelveBookmarks(bookmarks, source: "chrome", now: now).pages, 1)
  }

  /// A re-import finds rows by the browser's own id first. A page moved to another shelf isn't added again, and a
  /// renamed shelf still takes its folder's new bookmarks, with no second shelf.
  func testReimportFindsMovedPagesAndRenamedShelvesByTheirBrowserID() throws {
    let library = BrowserLibrary()
    func page(_ title: String, _ id: String) -> ImportedBookmarkNode { .bookmark(title: title, url: "https://\(id).example.com/", id: id) }
    var work: [ImportedBookmarkNode] = [page("Tracker", "tracker"), .folder(title: "Docs", children: [page("Spec", "spec")], id: "f-docs")]
    let importer = try applier(library)
    importer.shelveBookmarks(ImportedBookmarks(bar: [], other: [.folder(title: "Work", children: work, id: "f-work")]), source: "chrome", now: now)
    let shelf = try XCTUnwrap(library.shelves.first)
    XCTAssertEqual(shelf.sourceID, "f-work")
    XCTAssertEqual(library.shelvedPages(for: URL(string: "https://spec.example.com/")!).first?.sourceID, "spec")

    // In Dew: the shelf renamed, the spec moved to a shelf of the person's own. In Chrome: a page added to each folder.
    library.renameShelfItem(shelf.id, to: "Job")
    let mine = library.addShelf(title: "Mine")
    library.placePage(url: URL(string: "https://spec.example.com/")!, title: "", in: mine.id)
    work.append(page("Board", "board"))
    work[1] = .folder(title: "Docs", children: [page("Spec", "spec"), page("Guide", "guide")], id: "f-docs")
    let again = importer.shelveBookmarks(ImportedBookmarks(bar: [], other: [.folder(title: "Work", children: work, id: "f-work")]),
                                         source: "chrome", now: now)
    XCTAssertEqual(again.shelves, 0, "no second Work shelf")
    XCTAssertEqual(again.pages, 2, "Board and Guide; the moved Spec isn't added again")
    XCTAssertEqual(library.shelves.map(\.title), ["Job", "Mine"])
    XCTAssertEqual(library.shelfSections(shelf.id).map { $0.pages.map(\.title) }, [["Tracker", "Board"], ["Guide"]])
    XCTAssertEqual(library.shelvedPages(for: URL(string: "https://spec.example.com/")!).map(\.parentID), [mine.id])
  }

  /// Pages kept in Dew (⌘S, the picker) have no browser id: an imported page at the same address still dedupes by it.
  func testSavedPagesStillDedupeByAddress() throws {
    let library = BrowserLibrary()
    library.saveToUnsorted(url: URL(string: "https://later.example.com/")!, title: "Saved here")
    let work = library.addShelf(title: "Work")
    library.placePage(url: URL(string: "https://tracker.example.com/")!, title: "Tracker", in: work.id)
    let counts = try applier(library).shelveBookmarks(ImportedBookmarks(
      bar: [], other: [.folder(title: "Work", children: [.bookmark(title: "Tracker", url: "https://tracker.example.com/", id: "t1")], id: "f1")],
      readingList: [.bookmark(title: "Later", url: "https://later.example.com/", id: "r1")]), source: "safari", now: now)
    XCTAssertEqual(counts.pages, 0)
    XCTAssertEqual(counts.shelves, 0)
    XCTAssertEqual(library.unsortedPages.map(\.title), ["Saved here"])
  }

  func testFoldersPastTheDepthLimitGiveTheirPagesToTheDeepestKept() throws {
    var node = page("Bottom", "bottom")
    for depth in (1...70).reversed() { node = .folder(title: "Level \(depth)", children: [node, page("At \(depth)", "at\(depth)")]) }
    let library = BrowserLibrary()
    let counts = try applier(library).shelveBookmarks(ImportedBookmarks(bar: [], other: [node]), source: "firefox", now: now)
    XCTAssertEqual(counts.pages, 71)
    let bottom = try XCTUnwrap(library.shelvedPages(for: URL(string: "https://bottom.example.com/")!).first)
    XCTAssertEqual(library.shelfDepth(of: bottom.id), ShelfItem.maxDepth)
    XCTAssertEqual(library.shelfDepth(of: try XCTUnwrap(bottom.parentID)), ShelfItem.maxFolderDepth)
    XCTAssertEqual(library.shelfItem(try XCTUnwrap(bottom.parentID))?.title, "Level 64")
    // Loading them again moves nothing: import and restore agree on how deep rows go.
    let restored = BrowserLibrary()
    restored.restoreShelves(Array(library.shelfItems.values))
    XCTAssertEqual(restored.shelfItems, library.shelfItems)
    XCTAssertNil(restored.addShelfFolder(title: "Deeper", in: try XCTUnwrap(bottom.parentID)), "no folder past the limit")
  }

  func testTwentyThousandBookmarksImportAtOnce() throws {
    let shelves = (0..<20).map { s in
      // With browser ids, as Chrome, Firefox and Safari give them: a re-import looks each up.
      ImportedBookmarkNode.folder(title: "Shelf \(s)", children: (0..<10).map { f in
        .folder(title: "Folder \(f)", children: (0..<100).map { p in
          .bookmark(title: "Page \(s) \(f) \(p)", url: "https://s\(s).example.com/\(f)/\(p)", id: "p\(s)-\(f)-\(p)")
        }, id: "f\(s)-\(f)")
      }, id: "s\(s)")
    }
    let library = BrowserLibrary()
    let importer = try applier(library)
    var start = Date()
    let first = importer.shelveBookmarks(ImportedBookmarks(bar: [], other: shelves), source: "chrome", now: now)
    let cold = Date().timeIntervalSince(start)
    XCTAssertEqual(first.pages, 20_000)
    start = Date()
    let again = importer.shelveBookmarks(ImportedBookmarks(bar: [], other: shelves), source: "chrome", now: now)
    let warm = Date().timeIntervalSince(start)
    XCTAssertEqual(again.pages, 0)
    start = Date()
    library.placePage(url: URL(string: "https://s19.example.com/9/99")!, title: "Saved again", in: ShelfItem.unsortedID)
    let firstMove = Date().timeIntervalSince(start)
    start = Date()
    library.placePage(url: URL(string: "https://s0.example.com/0/0")!, title: "Saved too", in: ShelfItem.unsortedID)
    let move = Date().timeIntervalSince(start)
    print("BrowserImportApplierTests 20k: import \(Int(cold * 1000)) ms, re-import \(Int(warm * 1000)) ms, "
          + "first move to Unsorted (indexes built) \(Int(firstMove * 1000)) ms, next \(String(format: "%.1f", move * 1000)) ms")
    XCTAssertLessThan(cold, 5)
    XCTAssertLessThan(warm, 5)
    XCTAssertLessThan(firstMove, 1)
    XCTAssertLessThan(move, 0.05, "placing a page looks its address up in the index, not across 20k")

    // A big shelf deleted, its Undo, and Clear all on a big Unsorted are one change each, not one per row (one per
    // row would move each row in its folder's list: O(n²)).
    let big = (0..<5_000).map { ImportedBookmarkNode.bookmark(title: "Big \($0)", url: "https://big.example.com/\($0)") }
    importer.shelveBookmarks(ImportedBookmarks(bar: [], other: [.folder(title: "Big", children: big)],
                                               readingList: (0..<5_000).map { .bookmark(title: "Read \($0)", url: "https://read.example.com/\($0)") }),
                             source: "safari", now: now)
    _ = library.shelfSections(library.shelves.last!.id)   // indexes built, as with Shelves open
    let bigShelf = try XCTUnwrap(library.shelves.first { $0.title == "Big" })
    start = Date()
    let removed = library.removeShelfItems([bigShelf.id])
    let delete = Date().timeIntervalSince(start)
    XCTAssertEqual(removed.count, 5_001)
    start = Date()
    library.restoreRemovedShelfItems(removed)
    let undo = Date().timeIntervalSince(start)
    XCTAssertEqual(library.shelfPageCount(bigShelf.id), 5_000)
    XCTAssertEqual(library.shelfChildren(of: bigShelf.id).first?.title, "Big 0", "back in order")
    XCTAssertEqual(library.shelvedPages(for: URL(string: "https://big.example.com/42")!).count, 1)
    XCTAssertGreaterThanOrEqual(library.unsortedPages.count, 5_000)
    start = Date()
    library.clearUnsorted()
    let clear = Date().timeIntervalSince(start)
    XCTAssertTrue(library.unsortedPages.isEmpty)
    XCTAssertTrue(library.shelvedPages(for: URL(string: "https://read.example.com/7")!).isEmpty)
    print("BrowserImportApplierTests 5k: delete shelf \(Int(delete * 1000)) ms, Undo \(Int(undo * 1000)) ms, "
          + "Clear all on Unsorted \(Int(clear * 1000)) ms")
    XCTAssertLessThan(delete, 0.5)
    XCTAssertLessThan(undo, 0.5)
    XCTAssertLessThan(clear, 0.5)
  }
}
