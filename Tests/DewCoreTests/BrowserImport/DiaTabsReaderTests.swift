import GRDB
import XCTest
@testable import DewCore

/// Dia's tabs (`DiaTabsReader`) against an encrypted `tabs.db` made in-test with a made-up "Safe Storage" password.
final class DiaTabsReaderTests: XCTestCase {
  private var fixture: BrowserImportFixtureHome!
  private let now = BrowserImportFixtureHome.now
  private var profile: URL { fixture.url("Library/Application Support/Dia/User Data/Default") }

  override func setUpWithError() throws {
    fixture = try BrowserImportFixtureHome()
  }

  override func tearDown() {
    fixture.remove()
  }

  /// Builds Dia's node tree: each call adds a node (and its entity row) under `parent`, in order.
  private final class Tree {
    let db: Database
    private var orders: [Int64?: Int] = [:]
    private var next = 0
    init(_ db: Database) { self.db = db }

    func space(_ id: String, title: String, date: String) throws {
      try db.execute(sql: "INSERT INTO spaces (id, title, creation_date, last_updated_at) VALUES (?, ?, ?, ?)",
                     arguments: [id, title, date, date])
    }

    @discardableResult
    func node(_ kind: String, parent: Int64? = nil, space: String = "", deleted: Bool = false) throws -> (node: Int64, entity: String) {
      next += 1
      let entity = "\(kind)-\(next)"
      let order = orders[parent, default: 0]
      orders[parent] = order + 1
      try db.execute(sql: #"INSERT INTO nodes (kind, entity_id, parent_id, "order", deleted_at, space_id) VALUES (?, ?, ?, ?, ?, ?)"#,
                     arguments: [kind, entity, parent, order, deleted ? "2026-11-20 10:00:00" : nil, space])
      return (db.lastInsertedRowID, entity)
    }

    @discardableResult
    func window(space: String = "", deleted: Bool = false) throws -> Int64 {
      let window = try node("window", space: space, deleted: deleted)
      try db.execute(sql: "INSERT INTO windows (id, node_id) VALUES (?, ?)", arguments: [window.entity, window.node])
      return window.node
    }

    @discardableResult
    func group(_ title: String?, parent: Int64, live: Bool = false, meeting: Bool = false) throws -> Int64 {
      let group = try node("group", parent: parent)
      try db.execute(sql: "INSERT INTO tab_groups (id, node_id, creation_date, title) VALUES (?, ?, '2026-11-20', ?)",
                     arguments: [group.entity, group.node, title])
      if live { try db.execute(sql: "INSERT INTO live_folders (group_id, data_source_type) VALUES (?, 'feed')", arguments: [group.entity]) }
      if meeting {
        try db.execute(sql: "INSERT INTO meeting_tab_groups (group_id, event_id, start_date, end_date) VALUES (?, 'e', '2026-11-20', '2026-11-20')",
                       arguments: [group.entity])
      }
      return group.node
    }

    /// A tab with one pane per page (nil: a new-tab page, no web page); `renamed` names its first pane.
    @discardableResult
    func tab(_ pages: [(url: String, title: String)?], parent: Int64, renamed: String? = nil, space: String = "") throws -> Int64 {
      let tab = try node("tab", parent: parent, space: space)
      try db.execute(sql: "INSERT INTO tabs (id, node_id, creation_date, split_view_widths) VALUES (?, ?, '2026-11-20', ?)",
                     arguments: [tab.entity, tab.node, pages.count > 1 ? "[0.5,0.5]" : nil])
      for (index, page) in pages.enumerated() {
        let pane = try node("content_pane", parent: tab.node, space: space)
        try db.execute(sql: "INSERT INTO content_panes (id, node_id, creation_date, custom_title, variant) VALUES (?, ?, '2026-11-20', ?, ?)",
                       arguments: [pane.entity, pane.node, index == 0 ? renamed : nil, page == nil ? "new_tab_page" : "web_content"])
        if let page {
          try db.execute(sql: "INSERT INTO web_contents (content_pane_id, url, title) VALUES (?, ?, ?)", arguments: [pane.entity, page.url, page.title])
        }
      }
      return tab.node
    }
  }

  private func page(_ name: String) -> (url: String, title: String) { ("https://\(name).example/", name.capitalized) }

  /// Tied dates: Work was inserted first and matches the profile, while Side Project's UUID sorts first.
  private func makeProfile() throws {
    try fixture.makeDia()
    try fixture.makeDiaTabs { db in
      let t = Tree(db)
      let work = "459b542c-b9b0-55a4-b53e-e087e23285ad"
      let sideProject = "0d7afacb-86e4-5dcc-92e0-035efcb3b717"
      let date = "2026-12-03 01:00:00"
      try t.space(work, title: "Work", date: date)
      try t.space(sideProject, title: "Side Project", date: date)
      let otherFavorites = try t.node("favorites", space: sideProject).node
      try t.tab([page("other-favorite")], parent: otherFavorites)
      let otherPins = try t.node("pinned_container", space: sideProject).node
      try t.tab([page("other-pin")], parent: otherPins)
      let favorites = try t.node("favorites", space: work).node
      try t.tab([page("favorite")], parent: favorites, renamed: "Renamed")
      try t.tab([nil], parent: favorites)
      try t.tab([page("favorite2")], parent: favorites)
      let pins = try t.node("pinned_container", space: work).node
      try t.tab([page("pin")], parent: pins)
      let pinnedGroup = try t.group("Pinned docs", parent: pins)
      try t.tab([page("pinned-group")], parent: pinnedGroup)

      let first = try t.window(space: work)
      try t.tab([page("a")], parent: first)
      let outer = try t.group("Outer", parent: first)
      try t.tab([page("b")], parent: outer)
      let inner = try t.group("Inner", parent: outer)
      try t.tab([page("c")], parent: inner)
      try t.tab([page("left"), page("right")], parent: first)
      try t.tab([nil], parent: first)
      try t.tab([("chrome://settings/", "Settings")], parent: first)
      let live = try t.group("Feed", parent: first, live: true)
      try t.tab([page("feed")], parent: live)
      let meeting = try t.group("Standup", parent: first, meeting: true)
      try t.tab([page("meeting")], parent: meeting)

      let closed = try t.window(space: work, deleted: true)
      try t.tab([page("closed")], parent: closed)
      let empty = try t.window(space: work)
      try t.tab([nil], parent: empty)

      let second = try t.window(space: work)
      try t.tab([page("e")], parent: second)
      let unnamed = try t.group(nil, parent: second)
      try t.tab([page("f")], parent: unnamed)
    }
  }

  func testSpacesKeepTheirFavoritesPinnedGroupsWindowsAndSplits() throws {
    try makeProfile()
    let key = ChromiumCookieDecryptor(password: BrowserImportFixtureHome.password).key
    let sidebar = try DiaTabsReader.sidebar(profile: profile, safeStorageKey: key)

    XCTAssertEqual(sidebar.favorites.map(\.url.absoluteString), ["https://favorite.example/", "https://favorite2.example/"])
    XCTAssertEqual(sidebar.favorites.map(\.overriddenTitle), ["Renamed", nil])
    XCTAssertEqual(sidebar.favorites.map(\.title), ["Favorite", "Favorite2"])

    XCTAssertEqual(sidebar.workspaces.map(\.title), ["Work", "Side Project"])
    let first = try XCTUnwrap(sidebar.workspaces.first?.tabs)
    XCTAssertEqual(first.map(\.url.host),
                   ["pin", "pinned-group", "a", "b", "c", "left", "right", "e", "f"].map { "\($0).example" },
                   "pins and both open windows, in order")
    XCTAssertEqual(first.map(\.folders), [[], ["Pinned docs"], [], ["Outer"], ["Outer", "Inner"], [], [], [], ["Group 1"]])
    XCTAssertEqual(first.filter(\.pinned).map(\.url.host), ["pin.example", "pinned-group.example"])
    XCTAssertEqual(first.filter(\.displayInSideView).map(\.url.host), ["right.example"])
    XCTAssertEqual(first.filter(\.folderIsUnnamed).map(\.url.host), ["f.example"])

    let second = try XCTUnwrap(sidebar.workspaces.dropFirst().first?.tabs)
    XCTAssertEqual(second.map(\.url.host), ["other-favorite.example", "other-pin.example"])
    XCTAssertTrue(second.allSatisfy(\.pinned))

    try fixture.writeJSON(["profile": ["info_cache": ["Default": ["name": "Side Project"]]]],
                          to: "Library/Application Support/Dia/User Data/Local State")
    let sideProjectProfile = try DiaTabsReader.sidebar(profile: profile, safeStorageKey: key)
    XCTAssertEqual(sideProjectProfile.favorites.map(\.url.host), ["favorite.example", "favorite2.example"],
                   "names never pick the main Space (a rename in Dia doesn't move the Favorites): the first made does")
  }

  /// A Dia whose tables changed shape doesn't crash Dew (GRDB's typed reads trap): a NULL or text `order`, a NULL
  /// address, a NULL id, missing live-folder and meeting tables, spaces without a creation date, and a container kind the reader doesn't know. Rows that
  /// don't fit are left out; the rest comes, in order (numbers before text, a NULL last).
  func testAChangedSchemaSkipsRowsInsteadOfCrashing() throws {
    try fixture.makeDiaTabs { db in
      try db.execute(sql: #"""
        DROP TABLE nodes; DROP TABLE spaces; DROP TABLE web_contents; DROP TABLE live_folders; DROP TABLE meeting_tab_groups;
        CREATE TABLE spaces (id TEXT, title TEXT);
        INSERT INTO spaces VALUES ('', 'Home');
        CREATE TABLE nodes (id INTEGER PRIMARY KEY, kind TEXT, entity_id TEXT, parent_id INTEGER, "order", deleted_at DATETIME);
        CREATE TABLE web_contents (id INTEGER PRIMARY KEY, content_pane_id, url TEXT, title TEXT);
        INSERT INTO nodes VALUES (1, 'window', 'w', NULL, 0, NULL);
        INSERT INTO nodes VALUES (2, 'tab', 't-text', 1, 'a0', NULL);
        INSERT INTO nodes VALUES (3, 'content_pane', 'p-text', 2, 0, NULL);
        INSERT INTO nodes VALUES (4, 'tab', 't-null-order', 1, NULL, NULL);
        INSERT INTO nodes VALUES (5, 'content_pane', 'p-null-order', 4, 0, NULL);
        INSERT INTO nodes VALUES (6, 'tab', 't-fraction', 1, 0.5, NULL);
        INSERT INTO nodes VALUES (7, 'content_pane', 'p-fraction', 6, 0, NULL);
        INSERT INTO nodes VALUES (8, 'tab', 't-null-url', 1, 1, NULL);
        INSERT INTO nodes VALUES (9, 'content_pane', 'p-null-url', 8, 0, NULL);
        INSERT INTO nodes VALUES (10, NULL, 'no-kind', 1, 2, NULL);
        INSERT INTO nodes VALUES (11, 'tab', NULL, 1, 3, NULL);
        INSERT INTO nodes VALUES (12, 'stack', 's', NULL, 1, NULL);
        INSERT INTO nodes VALUES (13, 'tab', 't-in-stack', 12, 0, NULL);
        INSERT INTO nodes VALUES (14, 'content_pane', 'p-in-stack', 13, 0, NULL);
        INSERT INTO web_contents (content_pane_id, url, title) VALUES ('p-text', 'https://text.example/', NULL),
          ('p-null-order', 'https://null-order.example/', 'Null'), ('p-fraction', 'https://fraction.example/', 3),
          ('p-null-url', NULL, 'No address'), (NULL, 'https://orphan.example/', 'Orphan'),
          ('p-in-stack', 'https://stack.example/', 'Stacked');
        """#)
    }
    let sidebar = try DiaTabsReader.sidebar(profile: profile, safeStorageKey: ChromiumCookieDecryptor(password: BrowserImportFixtureHome.password).key)
    XCTAssertEqual(sidebar.workspaces.first?.tabs.map(\.url.absoluteString),
                   ["https://fraction.example/", "https://text.example/", "https://null-order.example/", "https://stack.example/"],
                   "numbers, text, NULL, then the next root; a NULL address, kind or id is left out")
    XCTAssertEqual(sidebar.workspaces.first?.tabs.first?.title, "3", "a number where a title was is read as text")
    XCTAssertEqual(sidebar.workspaces.map(\.title), ["Home"], "a spaces table without creation dates is read in row order")
  }

  func testAllLivePagesLeftBehindIsUnreadable() throws {
    let key = ChromiumCookieDecryptor(password: BrowserImportFixtureHome.password).key
    for (folder, hasUnplacedTab) in [("Default", false), ("Profile 2", true)] {
      let database = try fixture.makeDiaTabs(profile: folder) { db in
        let t = Tree(db)
        let closed = try t.window(deleted: true)
        try t.tab([page("closed")], parent: closed)
        let live = try t.group("Feed", parent: try t.window(), live: true)
        try t.tab([page("feed")], parent: live)
        if hasUnplacedTab {
          let pane = try t.node("content_pane").node
          try t.tab([page("unplaced")], parent: pane)
        }
      }
      let profile = database.deletingLastPathComponent()
      if hasUnplacedTab {
        XCTAssertThrowsError(try DiaTabsReader.sidebar(profile: profile, safeStorageKey: key)) { error in
          guard case .unreadable = error as? BrowserImportError else { return XCTFail("\(error)") }
        }
      } else {
        XCTAssertTrue(try DiaTabsReader.sidebar(profile: profile, safeStorageKey: key).workspaces.isEmpty)
      }
    }
  }

  /// Older Dia builds had no Space assignments and an empty pinned container.
  func testLegacyWindowsAndFavoritesShareOneSpace() throws {
    try fixture.makeDia()
    func check(_ sidebar: ImportedSidebar, title: String) {
      XCTAssertEqual(sidebar.workspaces.map(\.title), [title])
      XCTAssertEqual(sidebar.workspaces.first?.tabs.map(\.url.host), ["first.example", "second.example"])
      XCTAssertEqual(sidebar.favorites.map(\.url.host), ["favorite.example"])
    }
    try fixture.makeDiaTabs { db in
      let t = Tree(db)
      try t.tab([page("favorite")], parent: try t.node("favorites").node)
      try t.node("pinned_container")
      try t.tab([page("first")], parent: try t.window())
      try t.tab([page("second")], parent: try t.window())
      check(try DiaTabsReader.sidebar(in: db, profileName: "Work"), title: "Work")
      try t.space("only", title: "Office", date: "2026-11-20")
    }
    let sidebar = try DiaTabsReader.sidebar(profile: profile,
                                           safeStorageKey: ChromiumCookieDecryptor(password: BrowserImportFixtureHome.password).key)
    check(sidebar, title: "Office")
  }

  /// Another key (a different Mac's "Safe Storage", or a Dia that changed its scheme) reads as unreadable, not empty.
  func testAnotherKeyIsUnreadable() throws {
    try makeProfile()
    let wrong = ChromiumCookieDecryptor(password: "another-password").key
    XCTAssertThrowsError(try DiaTabsReader.sidebar(profile: profile, safeStorageKey: wrong)) { error in
      guard case .unreadable = error as? BrowserImportError else { return XCTFail("\(error)") }
    }
  }

  /// Each profile's database has its own key (the label names the profile folder).
  func testTheKeyIsPerProfileFolder() throws {
    try fixture.makeDiaTabs(profile: "Profile 2") { db in
      let t = Tree(db)
      try t.space("only", title: "Default", date: "2026-11-20")
      try t.tab([page("other")], parent: try t.window())
      try t.tab([page("tagged")], parent: try t.window(space: "only"))
    }
    let key = ChromiumCookieDecryptor(password: BrowserImportFixtureHome.password).key
    let other = fixture.url("Library/Application Support/Dia/User Data/Profile 2")
    let sidebar = try DiaTabsReader.sidebar(profile: other, safeStorageKey: key)
    XCTAssertEqual(sidebar.workspaces.map(\.title), ["Dia"])
    XCTAssertEqual(sidebar.workspaces.first?.tabs.map(\.url.host), ["other.example", "tagged.example"])
    let moved = fixture.url("Library/Application Support/Dia/User Data/Profile 3")
    try FileManager.default.moveItem(at: other, to: moved)
    XCTAssertThrowsError(try DiaTabsReader.sidebar(profile: moved, safeStorageKey: key), "another folder's label, another key")
  }

  func testBlankRootFollowsTaggedDescendantsAndOriginalSpaceKeepsItsFavorites() throws {
    try fixture.makeDia()
    try fixture.makeDiaTabs { db in
      let t = Tree(db)
      try t.space("work", title: "Work", date: "2026-11-20")
      try t.space("", title: "Original", date: "2026-11-21")
      XCTAssertTrue(try DiaTabsReader.sidebar(in: db, profileName: "Work").workspaces.isEmpty)

      try t.tab([page("work-favorite")], parent: try t.node("favorites", space: "work").node, space: "work")
      let group = try t.group("Docs", parent: try t.window())
      try t.tab([page("tagged")], parent: group, space: "work")
      // While every root has a Space (the blank window is Work's by its tabs), the unused original isn't the main one.
      XCTAssertEqual(try DiaTabsReader.sidebar(in: db, profileName: "Work").favorites.map(\.url.host), ["work-favorite.example"])
      try t.tab([page("original-favorite")], parent: try t.node("favorites").node)
    }
    let sidebar = try DiaTabsReader.sidebar(profile: profile,
                                           safeStorageKey: ChromiumCookieDecryptor(password: BrowserImportFixtureHome.password).key)
    XCTAssertEqual(sidebar.favorites.map(\.url.host), ["original-favorite.example"])
    XCTAssertEqual(sidebar.workspaces.map(\.title), ["Work", "Original"])
    XCTAssertEqual(sidebar.workspaces.map { $0.tabs.map(\.url.host) }, [["work-favorite.example", "tagged.example"], []])
  }

  /// Through the importer: Dia's open tabs ask the Keychain (once, the answer cookies and passwords share); a "no"
  /// fails them and leaves history and bookmarks.
  @MainActor
  func testImportAsksTheKeychainOnceAndANoKeepsTheRest() async throws {
    try makeProfile()
    try fixture.writeJSON(["roots": ["bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
      ["type": "url", "name": "Saved", "url": "https://saved.example/", "date_added": "13400000000000000"],
    ]], "other": ["type": "folder", "children": []]]], to: "Library/Application Support/Dia/User Data/Default/Bookmarks")

    let keys = CountingProvider()
    let importer = BrowserImporter(locator: fixture.locator, keyProvider: keys)
    let payload = importer.read(browser: .dia, profile: nil, types: [.session, .bookmarks, .history], now: now)
    XCTAssertEqual(payload.succeeded, [.session, .bookmarks, .history], "\(payload.failures)")
    XCTAssertEqual(payload.session.count, 2)
    XCTAssertEqual(payload.favorites.count, 2)
    XCTAssertEqual(payload.bookmarks?.count, 1)
    XCTAssertEqual(keys.count, 1, "the tabs asked the Keychain once")
    XCTAssertEqual(BrowserImporter.readOrder(for: .dia), [.bookmarks, .history, .extensions, .session, .cookies, .passwords],
                   "the prompt comes once the rest is in, with cookies and passwords")

    let denied = BrowserImporter(locator: fixture.locator, keyProvider: DenyingProvider())
      .read(browser: .dia, profile: nil, types: [.session, .bookmarks, .history], now: now)
    XCTAssertEqual(denied.succeeded, [.bookmarks, .history])
    XCTAssertEqual(denied.failures[.session], .keychainDenied)
    XCTAssertEqual(denied.declined, [.session])

    let applier = BrowserImportApplier(library: BrowserLibrary(), database: try AppDatabase.inMemory())
    let withoutSession = try await applier.apply(denied)
    XCTAssertEqual(withoutSession.workspaces, 1, "the bookmarks bar still comes over")
    XCTAssertFalse(withoutSession.broughtSpaces, "the bookmarks bar can't choose the Spaces tour")
    let session = try await applier.apply(payload)
    XCTAssertEqual(session.sessionWorkspaces, 2, "both Dia Spaces came over")
    XCTAssertTrue(session.broughtSpaces)
  }

  /// A scan never asks the Keychain: Dia's tabs are counted from its unencrypted session file, else as there.
  func testScanCountsTabsWithoutTheKeychain() throws {
    try makeProfile()
    let keys = CountingProvider()
    let scan = BrowserImporter(locator: fixture.locator, keyProvider: keys).scan(browser: .dia)
    XCTAssertEqual(scan.counts[.session], 1, "tabs.db there, no session file: counted as there")
    XCTAssertEqual(keys.count, 0)
  }

  private final class CountingProvider: SafeStorageKeyProvider, @unchecked Sendable {
    private(set) var count = 0
    func safeStoragePassword(for browser: ImportBrowser) throws(BrowserImportError) -> String {
      count += 1
      return BrowserImportFixtureHome.password
    }
  }

  private struct DenyingProvider: SafeStorageKeyProvider {
    func safeStoragePassword(for browser: ImportBrowser) throws(BrowserImportError) -> String { throw .keychainDenied }
  }
}
