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

    @discardableResult
    func node(_ kind: String, parent: Int64? = nil, deleted: Bool = false) throws -> (node: Int64, entity: String) {
      next += 1
      let entity = "\(kind)-\(next)"
      let order = orders[parent, default: 0]
      orders[parent] = order + 1
      try db.execute(sql: #"INSERT INTO nodes (kind, entity_id, parent_id, "order", deleted_at) VALUES (?, ?, ?, ?, ?)"#,
                     arguments: [kind, entity, parent, order, deleted ? "2026-11-20 10:00:00" : nil])
      return (db.lastInsertedRowID, entity)
    }

    @discardableResult
    func window(deleted: Bool = false) throws -> Int64 {
      let window = try node("window", deleted: deleted)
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
    func tab(_ pages: [(url: String, title: String)?], parent: Int64, renamed: String? = nil) throws -> Int64 {
      let tab = try node("tab", parent: parent)
      try db.execute(sql: "INSERT INTO tabs (id, node_id, creation_date, split_view_widths) VALUES (?, ?, '2026-11-20', ?)",
                     arguments: [tab.entity, tab.node, pages.count > 1 ? "[0.5,0.5]" : nil])
      for (index, page) in pages.enumerated() {
        let pane = try node("content_pane", parent: tab.node)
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

  /// The profile a real check found (2026-11-23), every case at once: pins (one renamed, one a new-tab page),
  /// windows with tabs, a tab group with one inside it, a split view, an unnamed group, and what stays behind (a closed
  /// window, a window of new-tab pages only, a live folder, a meeting group, a page Dew can't open).
  private func makeProfile() throws {
    try fixture.makeDiaTabs { db in
      let t = Tree(db)
      let pins = try t.node("favorites").node
      try t.tab([page("pin")], parent: pins, renamed: "Renamed")
      try t.tab([nil], parent: pins)
      try t.tab([page("pin2")], parent: pins)

      let first = try t.window()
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

      let closed = try t.window(deleted: true)
      try t.tab([page("closed")], parent: closed)
      let empty = try t.window()
      try t.tab([nil], parent: empty)

      let second = try t.window()
      try t.tab([page("e")], parent: second)
      let unnamed = try t.group(nil, parent: second)
      try t.tab([page("f")], parent: unnamed)
    }
  }

  func testPinsWindowsGroupsSplitsAndRenamedTabs() throws {
    try makeProfile()
    let sidebar = try DiaTabsReader.sidebar(profile: profile, safeStorageKey: ChromiumCookieDecryptor(password: BrowserImportFixtureHome.password).key)

    XCTAssertEqual(sidebar.favorites.map(\.url.absoluteString), ["https://pin.example/", "https://pin2.example/"], "pins, a new-tab page left out")
    XCTAssertEqual(sidebar.favorites.map(\.overriddenTitle), ["Renamed", nil], "a renamed pin keeps its name")
    XCTAssertEqual(sidebar.favorites.map(\.title), ["Pin", "Pin2"])

    XCTAssertEqual(sidebar.workspaces.map(\.title), ["Dia window 1", "Dia window 2"], "a closed window and one of new-tab pages only stay behind")
    XCTAssertEqual(sidebar.workspaces.map(\.icon), ["1.circle.fill", "2.circle.fill"])
    let first = sidebar.workspaces[0].tabs
    XCTAssertEqual(first.map(\.url.absoluteString),
                   ["https://a.example/", "https://b.example/", "https://c.example/", "https://left.example/", "https://right.example/"],
                   "in Dia's order; new-tab pages, chrome:// pages, live folders and meeting groups stay behind")
    XCTAssertEqual(first.map(\.folders), [[], ["Outer"], ["Outer", "Inner"], [], []], "a group in a group is under both names (a divider)")
    XCTAssertEqual(first.map(\.displayInSideView), [false, false, false, false, true], "a split view's second pane to the side")
    XCTAssertFalse(first.contains(where: \.locked), "Dia has no pinned rows")

    let second = sidebar.workspaces[1].tabs
    XCTAssertEqual(second.map(\.folders), [[], ["Group 1"]])
    XCTAssertEqual(second.map(\.folderIsUnnamed), [false, true], "an untitled group is named for Dew Agent to rename")
  }

  /// A Dia whose tables changed shape doesn't crash Dew (GRDB's typed reads trap): a NULL or text `order`, a NULL
  /// address, a NULL id, missing live-folder and meeting tables, and a container kind the reader doesn't know. Rows that
  /// don't fit are left out; the rest comes, in order (numbers before text, a NULL last).
  func testAChangedSchemaSkipsRowsInsteadOfCrashing() throws {
    try fixture.makeDiaTabs { db in
      try db.execute(sql: #"""
        DROP TABLE nodes; DROP TABLE web_contents; DROP TABLE live_folders; DROP TABLE meeting_tab_groups;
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
        INSERT INTO nodes VALUES (12, 'stack', 's', 1, 4, NULL);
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
                   ["https://fraction.example/", "https://stack.example/", "https://text.example/", "https://null-order.example/"],
                   "0.5 then 4 (numbers), 'a0' (text), NULL last; a NULL address, kind or id left out; an unknown container's tabs kept")
    XCTAssertEqual(sidebar.workspaces.first?.tabs.first?.title, "3", "a number where a title was is read as text")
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
      try t.tab([page("other")], parent: try t.window())
    }
    let key = ChromiumCookieDecryptor(password: BrowserImportFixtureHome.password).key
    let other = fixture.url("Library/Application Support/Dia/User Data/Profile 2")
    XCTAssertEqual(try DiaTabsReader.sidebar(profile: other, safeStorageKey: key).workspaces.first?.tabs.map(\.url.absoluteString), ["https://other.example/"])
    let moved = fixture.url("Library/Application Support/Dia/User Data/Profile 3")
    try FileManager.default.moveItem(at: other, to: moved)
    XCTAssertThrowsError(try DiaTabsReader.sidebar(profile: moved, safeStorageKey: key), "another folder's label, another key")
  }

  /// Through the importer: Dia's open tabs ask the Keychain (once, the answer cookies and passwords share); a "no"
  /// fails them and leaves history and bookmarks.
  func testImportAsksTheKeychainOnceAndANoKeepsTheRest() throws {
    try fixture.makeDia()
    try makeProfile()
    try fixture.writeJSON(["roots": ["bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
      ["type": "url", "name": "Saved", "url": "https://saved.example/", "date_added": "13400000000000000"],
    ]], "other": ["type": "folder", "children": []]]], to: "Library/Application Support/Dia/User Data/Default/Bookmarks")

    let keys = CountingProvider()
    let importer = BrowserImporter(locator: fixture.locator, keyProvider: keys)
    let payload = importer.read(browser: .dia, profile: nil, types: [.session, .bookmarks, .history], now: now)
    XCTAssertEqual(payload.succeeded, [.session, .bookmarks, .history], "\(payload.failures)")
    XCTAssertEqual(payload.session.map(\.title), ["Dia window 1", "Dia window 2"])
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
  }

  /// A scan never asks the Keychain: Dia's tabs are counted from its unencrypted session file, else as there.
  func testScanCountsTabsWithoutTheKeychain() throws {
    try fixture.makeDia()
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
