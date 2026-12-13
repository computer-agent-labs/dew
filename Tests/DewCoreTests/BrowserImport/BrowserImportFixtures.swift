import Foundation
import GRDB
@testable import DewCore

/// Builds fake browser data under a temporary home directory (no real browser data, no Keychain).
struct BrowserImportFixtureHome {
  static let password = "fixture-safe-storage-password"
  static let now = Date(timeIntervalSince1970: 1_780_000_000) // 2026-05-28
  static let extensionID = "aaaabbbbccccddddeeeeffffgggghhhh"
  static let defaultInstalledID = "bbbbccccddddeeeeffffgggghhhhiiii"
  static let themeID = "ccccddddeeeeffffgggghhhhiiiijjjj"

  let home: URL

  init() throws {
    home = FileManager.default.temporaryDirectory.appendingPathComponent("BrowserImportFixture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  func remove() { try? FileManager.default.removeItem(at: home) }

  var locator: BrowserImportLocator { BrowserImportLocator(homeDirectory: home) }

  func url(_ path: String) -> URL { home.appendingPathComponent(path) }

  func write(_ data: Data, to path: String) throws {
    let url = url(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }

  func writeJSON(_ object: Any, to path: String) throws {
    try write(JSONSerialization.data(withJSONObject: object), to: path)
  }

  func database(_ path: String, _ build: (Database) throws -> Void) throws {
    let url = url(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let queue = try DatabaseQueue(path: url.path)
    try queue.write(build)
    try queue.close()
  }

  // MARK: Chromium

  static func chromeTime(_ date: Date) -> Int64 { ChromiumImportReader.chromeTime(date) }

  func makeChrome(root: String = "Library/Application Support/Google/Chrome", cookieVersion: Int = 24) throws {
    let profile = "\(root)/Default"
    try writeJSON(["profile": ["info_cache": ["Default": ["name": "Personal"], "Profile 1": ["name": "Work"]]]], to: "\(root)/Local State")
    try writeJSON(["profile": ["name": "Ignored"]], to: "\(profile)/Preferences")
    try writeJSON(["profile": ["name": "Work (prefs)"]], to: "\(root)/Profile 1/Preferences")
    try write(Data("{}".utf8), to: "\(root)/System Profile/Preferences")

    // History
    try database("\(profile)/History") { db in
      try db.execute(sql: """
        CREATE TABLE urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER DEFAULT 0 NOT NULL);
        CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL, transition INTEGER DEFAULT 0 NOT NULL);
        INSERT INTO urls VALUES (1, 'https://example.com/', 'Example', 2);
        INSERT INTO urls VALUES (2, 'https://swift.org/documentation', 'Swift docs', 1);
        INSERT INTO urls VALUES (3, 'chrome://settings/', 'Settings', 1);
        """)
      let base = Self.now.addingTimeInterval(-86_400)
      for (id, url, offset) in [(1, 1, 0.0), (2, 1, 3600.0), (3, 2, 7200.0), (4, 3, 100.0)] {
        try db.execute(sql: "INSERT INTO visits(id, url, visit_time) VALUES (?, ?, ?)",
                       arguments: [id, url, Self.chromeTime(base.addingTimeInterval(offset))])
      }
    }

    // Bookmarks
    try writeJSON([
      "roots": [
        "bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
          ["type": "url", "name": "Mail", "url": "https://mail.example.com/"],
          ["type": "url", "name": "A long bookmark title here", "url": "https://news.example.com/"],
          ["type": "url", "name": "Settings", "url": "chrome://settings/"],
          ["type": "folder", "name": "Work", "guid": "00000000-0000-4000-8000-00000000000a", "children": [
            ["type": "url", "name": "Tracker", "url": "https://tracker.example.com/"],
            ["type": "folder", "name": "Research", "children": [
              // Added a day before `now` (WebKit microseconds since 1601).
              ["type": "url", "name": "Paper", "url": "https://papers.example.com/1", "guid": "00000000-0000-4000-8000-00000000000b",
               "date_added": String(Int64((Self.now.timeIntervalSince1970 - 86_400 + 11_644_473_600) * 1_000_000))],
            ]],
          ]],
        ]],
        "other": ["type": "folder", "name": "Other bookmarks", "children": [
          ["type": "url", "name": "Recipes", "url": "https://recipes.example.com/"],
          ["type": "url", "name": "Bookmarklet", "url": "javascript:alert(1)"],
        ]],
        "synced": ["type": "folder", "name": "Mobile bookmarks", "children": []],
      ],
    ], to: "\(profile)/Bookmarks")

    // Cookies
    let decryptor = ChromiumCookieDecryptor(password: Self.password)
    let wrongKey = ChromiumCookieDecryptor(password: "not-the-password")
    let hashed = cookieVersion >= 24
    try database("\(profile)/Network/Cookies") { db in
      try db.execute(sql: """
        CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
        CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, top_frame_site_key TEXT NOT NULL, name TEXT NOT NULL,
          value TEXT NOT NULL, encrypted_value BLOB NOT NULL, path TEXT NOT NULL, expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL,
          is_httponly INTEGER NOT NULL, last_access_utc INTEGER NOT NULL, has_expires INTEGER NOT NULL, is_persistent INTEGER NOT NULL,
          priority INTEGER NOT NULL, samesite INTEGER NOT NULL, source_scheme INTEGER NOT NULL, source_port INTEGER NOT NULL,
          last_update_utc INTEGER NOT NULL, source_type INTEGER NOT NULL, has_cross_site_ancestor INTEGER NOT NULL);
        """)
      try db.execute(sql: "INSERT INTO meta VALUES ('version', ?)", arguments: ["\(cookieVersion)"])
      let future = Self.chromeTime(Self.now.addingTimeInterval(86_400 * 30))
      let past = Self.chromeTime(Self.now.addingTimeInterval(-86_400))
      let created = Self.chromeTime(Self.now.addingTimeInterval(-86_400 * 10))
      // (host, name, plaintext, encrypted?, expires, secure, httponly, persistent, samesite, key)
      let rows: [(String, String, String, Bool, Int64, Int, Int, Int, Int, ChromiumCookieDecryptor)] = [
        (".example.com", "sid", "secret-session-id", true, future, 1, 1, 1, 2, decryptor),
        ("accounts.example.com", "session_only", "abc", true, 0, 1, 0, 0, 1, decryptor),
        (".example.com", "expired", "old", true, past, 0, 0, 1, -1, decryptor),
        (".tracker.test", "none_insecure", "x", true, future, 0, 0, 1, 0, decryptor),
        (".secure.test", "none_secure", "y", true, future, 1, 0, 1, 0, decryptor),
        ("plain.test", "unencrypted", "plain-value", false, future, 0, 0, 1, -1, decryptor),
        (".other.test", "wrong_key", "zzz", true, future, 0, 0, 1, -1, wrongKey),
      ]
      for row in rows {
        let encrypted = row.3 ? row.9.encrypt(row.2, hostKey: row.0, hashPrefix: hashed) : Data()
        try db.execute(sql: """
          INSERT INTO cookies VALUES (?, ?, '', ?, ?, ?, '/', ?, ?, ?, 0, ?, ?, 1, ?, 2, 443, 0, 0, 0)
          """, arguments: [created, row.0, row.1, row.3 ? "" : row.2, encrypted, row.4, row.5, row.6, row.7, row.7, row.8])
      }
    }

    // Passwords: two logins (one in the account store), a never-save entry, a duplicate, one with another key.
    for (file, rows) in [("Login Data", [("https://accounts.example.com/login", "ana@example.com", "hunter2", 0, decryptor),
                                         ("https://never.example.com/", "x", "y", 1, decryptor),
                                         ("https://other.test/", "bob", "zzz", 0, wrongKey)]),
                         ("Login Data For Account", [("https://github.com/session", "octocat", "s3cret", 0, decryptor),
                                                     ("https://accounts.example.com/", "ana@example.com", "older", 0, decryptor)])] {
      try database("\(profile)/\(file)") { db in
        try db.execute(sql: """
          CREATE TABLE logins (origin_url VARCHAR NOT NULL, action_url VARCHAR, username_element VARCHAR, username_value VARCHAR,
            password_element VARCHAR, password_value BLOB, signon_realm VARCHAR NOT NULL, date_created INTEGER NOT NULL,
            blacklisted_by_user INTEGER NOT NULL, scheme INTEGER NOT NULL);
          """)
        for row in rows {
          try db.execute(sql: "INSERT INTO logins VALUES (?, '', '', ?, '', ?, ?, 0, ?, 0)",
                         arguments: [row.0, row.1, row.4.encrypt(row.2, hostKey: "", hashPrefix: false), row.0, row.3])
        }
      }
    }

    // Session
    try write(Self.snss([
      (0, le32(1) + le32(10)), (0, le32(1) + le32(11)), (0, le32(1) + le32(12)), (0, le32(1) + le32(13)),
      (2, le32(10) + le32(2)), (2, le32(11) + le32(0)), (2, le32(12) + le32(1)), (2, le32(13) + le32(3)),
      (6, Self.navigation(tab: 10, index: 0, url: "https://first.example.com/", title: "First")),
      (6, Self.navigation(tab: 10, index: 1, url: "https://first.example.com/next", title: "First next")),
      (7, le32(10) + le32(0)), // back to the first entry
      (6, Self.navigation(tab: 11, index: 0, url: "https://pinned.example.com/", title: "Pinned")),
      (12, le32(11) + [1, 0, 0, 0]),
      (6, Self.navigation(tab: 12, index: 0, url: "chrome://newtab/", title: "New Tab")),
      (6, Self.navigation(tab: 13, index: 0, url: "https://closed.example.com/", title: "Closed")),
      (16, le32(13) + le32(0) + [UInt8](repeating: 0, count: 8)),
      (0, le32(2) + le32(20)),
      (6, Self.navigation(tab: 20, index: 0, url: "https://closed-window.example.com/", title: "Gone")),
      (17, le32(2) + le32(0) + [UInt8](repeating: 0, count: 8)),
      (0, le32(3) + le32(30)),
      (6, Self.navigation(tab: 30, index: 0, url: "https://second.example.com/", title: "Second")),
      (99, [1, 2, 3]),
    ]), to: "\(profile)/Sessions/Session_13390000000000000")

    // Extensions
    let extensions = "\(profile)/Extensions"
    try writeJSON(["name": "__MSG_appName__", "version": "1.2", "default_locale": "en", "icons": ["16": "icon16.png", "128": "icon128.png"]],
                  to: "\(extensions)/\(Self.extensionID)/1.2_0/manifest.json")
    try writeJSON(["appName": ["message": "Fixture Helper"]], to: "\(extensions)/\(Self.extensionID)/1.2_0/_locales/en/messages.json")
    try write(Data([0x89, 0x50, 0x4E, 0x47]), to: "\(extensions)/\(Self.extensionID)/1.2_0/icon128.png")
    try writeJSON(["name": "Old version", "version": "1.1"], to: "\(extensions)/\(Self.extensionID)/1.1_0/manifest.json")
    try writeJSON(["name": "Docs Offline", "version": "1"], to: "\(extensions)/ghbmnnjooekpmoecnnnilnnbdlolhkhi/1_0/manifest.json")
    try writeJSON(["name": "Preinstalled", "version": "1"], to: "\(extensions)/\(Self.defaultInstalledID)/1_0/manifest.json")
    try writeJSON(["name": "A theme", "version": "1", "theme": [:] as [String: Any]], to: "\(extensions)/\(Self.themeID)/1_0/manifest.json")
    try write(Data(), to: "\(extensions)/Temp/.keep")
    try writeJSON(["extensions": ["settings": [
      Self.extensionID: ["location": 1, "from_webstore": true],
      Self.defaultInstalledID: ["location": 1, "was_installed_by_default": true],
    ]]], to: "\(profile)/Secure Preferences")
  }

  // MARK: Arc

  func makeArc() throws {
    try makeChrome(root: "Library/Application Support/Arc/User Data")
    let items: [Any] = [
      "fav", ["id": "fav", "childrenIds": ["f1", "f2"], "data": ["itemContainer": ["containerType": ["topApps": [:] as [String: Any]]]]],
      "f2", ["id": "f2", "title": "Mail", "childrenIds": [] as [String], "data": ["tab": ["savedTitle": "Inbox (3)", "savedURL": "https://mail.example.com/"]]],
      "f1", ["id": "f1", "title": NSNull(), "childrenIds": [] as [String], "data": ["tab": ["savedTitle": "Calendar", "savedURL": "https://calendar.example.com/"]]],
      "pin", ["id": "pin", "childrenIds": ["folder"], "data": ["itemContainer": [:] as [String: Any]]],
      "folder", ["id": "folder", "title": "Projects", "childrenIds": ["p1", "sub"], "data": ["list": [:] as [String: Any]]],
      "p1", ["id": "p1", "title": "Roadmap", "childrenIds": [] as [String], "data": ["tab": ["savedTitle": "Q3 roadmap - Docs", "savedURL": "https://docs.example.com/roadmap"]]],
      "sub", ["id": "sub", "title": "Archive", "childrenIds": ["p2"], "data": ["list": [:] as [String: Any]]],
      "p2", ["id": "p2", "childrenIds": [] as [String], "data": ["tab": ["savedTitle": "Old", "savedURL": "https://docs.example.com/old"]]],
      "unpin", ["id": "unpin", "childrenIds": ["split", "easel"], "data": ["itemContainer": [:] as [String: Any]]],
      "split", ["id": "split", "childrenIds": ["s1", "s2"], "data": ["splitView": [:] as [String: Any]]],
      "s1", ["id": "s1", "childrenIds": [] as [String], "data": ["tab": ["savedTitle": "Left", "savedURL": "https://left.example.com/"]]],
      "s2", ["id": "s2", "childrenIds": [] as [String], "data": ["tab": ["savedTitle": "Right", "savedURL": "https://right.example.com/"]]],
      "easel", ["id": "easel", "title": "Board", "childrenIds": [] as [String], "data": ["easel": ["easelID": "E1", "savedURL": "https://arc.net/e/E1"]]],
      "other", ["id": "other", "childrenIds": [] as [String], "data": ["mystery": [:] as [String: Any]]],
      "pin0", ["id": "pin0", "childrenIds": [] as [String], "data": ["itemContainer": [:] as [String: Any]]],
      "unpin0", ["id": "unpin0", "childrenIds": [] as [String], "data": ["itemContainer": [:] as [String: Any]]],
    ]
    let spaces: [Any] = [
      "space1", ["id": "space1", "title": "Work", "customInfo": ["iconType": ["emoji_v2": "💼", "emoji": 128188]], "profile": ["default": [:] as [String: Any]],
                 "containerIDs": ["pinned", "pin", "unpinned", "unpin"]],
      "space0", ["id": "space0", "title": "Empty", "customInfo": ["iconType": ["emoji": 127968]], "profile": ["default": [:] as [String: Any]],
                 "containerIDs": ["pinned", "pin0", "unpinned", "unpin0"]],
      "space2", ["id": "space2", "title": "Other profile", "profile": ["custom": ["_0": ["directoryBasename": "Profile 1"]]],
                 "containerIDs": ["pinned", "pin", "unpinned", "unpin"]],
    ]
    try writeJSON(["sidebar": ["containers": [
      ["global": [:] as [String: Any]],
      ["items": items, "spaces": spaces, "topAppsContainerIDs": [["default": [:] as [String: Any]], "fav"]],
    ]]], to: "Library/Application Support/Arc/StorableSidebar.json")
  }

  // MARK: Chromium variants (Dia, Atlas)

  /// Dia: `Default` ("Work") and Dia's sign-in profile `Profile 1` ("Embedded_SSO_Temp"), cookies at `Cookies`.
  func makeDia() throws {
    let root = "Library/Application Support/Dia/User Data"
    try writeJSON(["profile": ["info_cache": ["Default": ["name": "Work"], "Profile 1": ["name": "Embedded_SSO_Temp"]], "last_used": "Default"]],
                  to: "\(root)/Local State")
    for profile in ["Default", "Profile 1"] {
      try writeJSON(["profile": ["name": "x"]], to: "\(root)/\(profile)/Preferences")
      try database("\(root)/\(profile)/History") { db in
        try db.execute(sql: """
          CREATE TABLE urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR);
          CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL);
          INSERT INTO urls VALUES (1, 'https://dia.example.com/', 'Dia');
          """)
        try db.execute(sql: "INSERT INTO visits VALUES (1, 1, ?)", arguments: [Self.chromeTime(Self.now.addingTimeInterval(-60))])
      }
    }
  }

  /// Dia's `tabs.db` for `profile`, encrypted as Dia does with the key from `password` (its "Safe Storage" item), the
  /// tables the reader uses as Dia 1.59.0 makes them. `fill` adds the nodes and their entities. Returns the database's path.
  @discardableResult
  func makeDiaTabs(profile: String = "Default", password: String = Self.password, _ fill: (Database) throws -> Void) throws -> URL {
    let path = "Library/Application Support/Dia/User Data/\(profile)/tabs.db"
    let key = DiaTabsReader.databaseKey(safeStorageKey: ChromiumCookieDecryptor(password: password).key,
                                        profileDirectoryName: profile, database: "tabs")
    var configuration = Configuration()
    configuration.prepareDatabase { db in try db.execute(sql: DiaTabsReader.keyPragma(key)) }
    try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
    let queue = try DatabaseQueue(path: url(path).path, configuration: configuration)
    try queue.write { db in
      try db.execute(sql: #"""
        CREATE TABLE nodes (id INTEGER PRIMARY KEY AUTOINCREMENT,
          kind TEXT NOT NULL CHECK (kind IN ('tab', 'group', 'favorites', 'window', 'content_pane', 'pinned_container')), entity_id TEXT NOT NULL,
          parent_id INTEGER REFERENCES nodes(id) ON DELETE CASCADE, "order" INTEGER NOT NULL, deleted_at DATETIME,
          space_id TEXT NOT NULL DEFAULT '', UNIQUE (parent_id, "order"));
        CREATE UNIQUE INDEX idx_node_kind_entity_space ON nodes(kind, entity_id, space_id);
        CREATE TABLE spaces (id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, creation_date DATE NOT NULL,
          last_updated_at DATE NOT NULL, theme TEXT NOT NULL DEFAULT 'neutral', theme_intensity DOUBLE);
        CREATE TABLE tabs (id TEXT PRIMARY KEY NOT NULL, node_id INTEGER NOT NULL UNIQUE, creation_date DATE NOT NULL, split_view_widths TEXT);
        CREATE TABLE tab_groups (id TEXT PRIMARY KEY NOT NULL, node_id INTEGER NOT NULL UNIQUE, creation_date DATE NOT NULL, title TEXT);
        CREATE TABLE content_panes (id TEXT PRIMARY KEY NOT NULL, node_id INTEGER NOT NULL UNIQUE, creation_date DATE NOT NULL,
          custom_title TEXT, variant TEXT);
        CREATE TABLE web_contents (id INTEGER PRIMARY KEY AUTOINCREMENT, content_pane_id NOT NULL, url TEXT NOT NULL, title TEXT);
        CREATE TABLE live_folders (group_id TEXT PRIMARY KEY NOT NULL, data_source_type TEXT NOT NULL);
        CREATE TABLE meeting_tab_groups (group_id TEXT PRIMARY KEY NOT NULL, event_id TEXT NOT NULL, start_date DATETIME NOT NULL,
          end_date DATETIME NOT NULL);
        CREATE TABLE windows (id TEXT PRIMARY KEY NOT NULL, node_id INTEGER NOT NULL UNIQUE, selected_tab_id TEXT, focused_space_id TEXT);
        """#)
      try fill(db)
    }
    try queue.close()
    return url(path)
  }

  /// ChatGPT Atlas: an empty `Default` and the signed-in `user-…__…` profile, the last used one.
  func makeAtlas() throws {
    let root = "Library/Application Support/com.openai.atlas/browser-data/host"
    let user = "user-abcDEF__e7565863-0833-4465-b0af-5890b2674b15"
    try writeJSON(["profile": ["info_cache": ["Default": ["name": "Your ChatGPT Atlas"], user: ["name": "Person 1"], "login-staging": ["name": "Person 1"]],
                               "last_used": user]], to: "\(root)/Local State")
    try writeJSON(["profile": [:] as [String: Any]], to: "\(root)/Default/Preferences")
    try database("\(root)/\(user)/History") { db in
      try db.execute(sql: """
        CREATE TABLE urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR);
        CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL);
        INSERT INTO urls VALUES (1, 'https://chatgpt.com/', 'ChatGPT'), (2, 'https://openai.com/', 'OpenAI');
        """)
      try db.execute(sql: "INSERT INTO visits VALUES (1, 1, ?), (2, 2, ?)",
                     arguments: [Self.chromeTime(Self.now.addingTimeInterval(-60)), Self.chromeTime(Self.now.addingTimeInterval(-30))])
    }
  }

  // MARK: Ardia

  /// An Ardia: its engine's Chrome-format profiles (`Default`, `Profile 1`) and its own `session.json` (version 11, as
  /// Ardia 0.2.48 wrote it on a test Mac) with four profiles. Personal (`default`) has Top Apps tiles (two in a tile
  /// folder), a pinned row with a custom name and a pinned address, a pinned group with a group in it, open tabs, a named
  /// and an unnamed open group, a split view and a blank new tab. Work (`1`) has its own data. Side project shares
  /// Personal's data and Top Apps (Ardia mirrored the tiles into it, `pinKey` naming each original). Travel shares the data
  /// and has no window: its pins are parked.
  func makeArdia() throws {
    let app = "Library/Application Support/com.ardia.browser"
    try makeChrome(root: "\(app)/Chromium")
    // Ardia's engine names every profile itself ("Your Ardia"); Ardia's own names are in its session.
    try writeJSON(["profile": ["info_cache": ["Default": ["name": "Your Ardia"], "Profile 1": ["name": "Your Ardia 2"]]]],
                  to: "\(app)/Chromium/Local State")
    let window = "w-1"
    var tabs: [[String: Any]] = []
    func tab(_ id: String, _ profile: String, _ url: String, _ title: String, pin: [String: Any]? = nil, custom: String? = nil,
             pinnedURL: String? = nil, pinKey: String? = nil) -> String {
      var tab: [String: Any] = ["id": id, "windowId": window, "profileId": profile, "url": url, "title": title, "favicon": NSNull(),
                                "pin": pin ?? NSNull(), "muted": false, "zoom": 1, "customTitle": custom ?? NSNull(), "customIcon": NSNull(),
                                "pinnedUrl": pinnedURL ?? NSNull(), "page": ["kind": "asleep"], "openerId": NSNull(),
                                "createdAt": 1_795_460_552_647, "lastActiveAt": 1_795_460_552_647]
      if let pinKey { tab["pinKey"] = pinKey }
      tabs.append(tab)
      return id
    }
    let tile: [String: Any] = ["as": "tile"], row: [String: Any] = ["as": "row"]
    let mail: [String: Any] = ["as": "tile", "folder": ["id": "tf-1", "name": "Mail"]]
    let order = [
      tab("p-tile1", "default", "https://github.com/", "GitHub", pin: tile),
      tab("p-tile2", "default", "https://mail.example.com/", "Mail", pin: mail, pinnedURL: "https://mail.example.com/"),
      tab("p-tile3", "default", "https://calendar.example.com/", "Calendar", pin: mail),
      tab("w-tile1", "1", "https://linear.example.com/", "Linear", pin: tile),
      tab("s-tile1", "side", "https://github.com/", "GitHub", pin: tile, pinKey: "p-tile1"),
      tab("s-tile2", "side", "https://mail.example.com/", "Mail", pin: mail, pinKey: "p-tile2"),
      tab("p-row1", "default", "https://news.example.com/item?id=1", "HN thread", pin: row, custom: "Hacker News",
          pinnedURL: "https://news.example.com/"),
      tab("p-doc1", "default", "https://docs.example.com/swift", "Swift docs", pin: row),
      tab("p-doc2", "default", "https://swift.example.com/", "Swift.org", pin: row),
      tab("p-spec1", "default", "https://spec.example.com/html", "HTML spec", pin: row),
      tab("w-row1", "1", "https://figma.example.com/", "Figma", pin: row),
      tab("s-row1", "side", "https://video.example.com/", "Videos", pin: row),
      tab("p-open1", "default", "https://wiki.example.com/Dew", "Dew"),
      tab("p-open2", "default", "https://example.com/", "Example Domain"),
      tab("p-res1", "default", "https://iana.example.com/", "IANA"),
      tab("p-res2", "default", "https://ietf.example.com/", "IETF"),
      tab("p-split1", "default", "https://left.example.com/", "Left"),
      tab("p-split2", "default", "https://right.example.com/", "Right"),
      tab("p-blank", "default", "", ""),
      tab("w-open1", "1", "https://notion.example.com/", "Notion"),
      tab("s-open1", "side", "https://encyclopedia.example.com/", "Encyclopedia"),
    ]
    func group(_ id: String, _ profile: String, _ name: String, _ ids: [String], pinned: Bool, parent: String? = nil) -> [String: Any] {
      var group: [String: Any] = ["id": id, "windowId": window, "profileId": profile, "name": name, "icon": NSNull(), "color": "blue",
                                  "collapsed": false, "pinned": pinned, "tabIds": ids, "createdAt": 1_795_460_552_647]
      if let parent { group["parentId"] = parent }
      return group
    }
    try writeJSON([
      "version": 11,
      "profiles": [
        "default": ["id": "default", "name": "Personal", "color": "plum", "icon": "🏠", "createdAt": 0, "shareTopApps": true],
        "1": ["id": "1", "name": "Work", "color": "blue", "icon": "💼", "createdAt": 1],
        "side": ["id": "side", "name": "Side project", "color": "green", "icon": "🌱", "createdAt": 2, "dataId": "default", "shareTopApps": true],
        "travel": ["id": "travel", "name": "Travel", "color": "orange", "icon": "not-a-symbol", "createdAt": 3, "dataId": "default"],
        "incognito-1@default": ["id": "incognito-1@default", "name": "Private", "color": "plum", "icon": NSNull(), "createdAt": 4],
      ],
      "profileOrder": ["default", "1", "side", "travel"],
      "windows": [["id": window, "profileId": "default", "tabIds": order, "activeTabIds": ["default": "p-open1"], "frame": NSNull(),
                   "createdAt": 1, "incognito": false, "sidebarOpen": true]],
      "windowOrder": [window],
      "tabs": tabs,
      "groups": [group("g-docs", "default", "Docs", ["p-doc1", "p-doc2", "p-spec1"], pinned: true),
                 group("g-specs", "default", "Specs", ["p-spec1"], pinned: true, parent: "g-docs"),
                 group("g-res", "default", "Research", ["p-res1", "p-res2"], pinned: false),
                 group("g-unnamed", "default", "", ["p-open2"], pinned: false)],
      "splits": [["id": "s-1", "windowId": window, "orientation": "horizontal",
                  "slots": [["size": 0.5, "tabId": "p-split1"], ["size": 0.5, "tabId": "p-split2"]]]],
      "parkedPins": ["travel": [
        "tabs": [["id": "t-row", "url": "https://maps.example.com/", "title": "Maps", "pin": row, "profileId": "travel", "groupId": NSNull()],
                 ["id": "t-trip", "url": "https://trip.example.com/", "title": "Trip", "pin": row, "profileId": "travel", "groupId": "g-trips"],
                 ["id": "t-tile", "url": "https://weather.example.com/", "title": "Weather", "pin": tile, "profileId": "travel", "groupId": NSNull()]],
        "groups": [["id": "g-trips", "name": "Trips", "icon": NSNull(), "color": "red", "collapsed": false]],
      ]],
    ] as [String: Any], to: "\(app)/session.json")
  }

  // MARK: Zen

  /// A Zen profile: `zen-sessions.jsonlz4` with two spaces (an emoji and one of Zen's own icons), two essentials, pinned
  /// tabs in a folder with a sub-folder, a split view, an empty tab and a glance.
  func makeZen(sidebarFile: Bool = true) throws {
    let root = "Library/Application Support/zen"
    try write(Data("""
      [Install1]
      Default=Profiles/zz.Default (release)

      [Profile0]
      Name=Default (release)
      IsRelative=1
      Path=Profiles/zz.Default (release)
      """.utf8), to: "\(root)/profiles.ini")
    let profile = "\(root)/Profiles/zz.Default (release)"
    try database("\(profile)/places.sqlite") { db in try db.execute(sql: "CREATE TABLE moz_places(id INTEGER PRIMARY KEY, url TEXT)") }
    func tab(_ id: String, _ url: String, _ title: String, space: String?, pinned: Bool = false, essential: Bool = false,
             group: String? = nil, label: String? = nil, empty: Bool = false) -> [String: Any] {
      var tab: [String: Any] = ["entries": [["url": url, "title": title]], "index": 1, "zenSyncId": id, "pinned": pinned || essential,
                                "zenEssential": essential, "zenIsEmpty": empty]
      if let space { tab["zenWorkspace"] = space }
      if let group { tab["groupId"] = group }
      if let label { tab["zenStaticLabel"] = label }
      return tab
    }
    let sidebar: [String: Any] = [
      "spaces": [
        ["uuid": "{s2}", "name": "Personal", "icon": "chrome://browser/skin/zen-icons/selectable/heart.svg", "position": 2000],
        ["uuid": "{s1}", "name": "Work", "icon": "💼", "position": 1000],
      ],
      "tabs": [
        tab("e1", "https://mail.example.com/", "Inbox", space: nil, essential: true),
        tab("e2", "https://calendar.example.com/", "Calendar", space: "{s1}", essential: true, label: "Cal"),
        tab("p1", "https://docs.example.com/roadmap", "Roadmap - Docs", space: "{s1}", pinned: true, group: "f1", label: "Roadmap"),
        tab("p2", "https://docs.example.com/old", "Old", space: "{s1}", pinned: true, group: "f2"),
        tab("p3", "https://linear.example.com/", "Linear", space: "{s1}", pinned: true),
        tab("u1", "https://left.example.com/", "Left", space: "{s1}", group: "split1"),
        tab("u2", "https://right.example.com/", "Right", space: "{s1}", group: "split1"),
        tab("u3", "about:newtab", "New Tab", space: "{s1}", empty: true),
        tab("u4", "https://news.example.com/", "News", space: "{s2}"),
        tab("p4", "https://bank.example.com/", "Bank", space: "{s2}", pinned: true),
      ],
      "folders": [
        ["id": "f1", "name": "Projects", "pinned": true, "parentId": NSNull(), "splitViewGroup": false, "workspaceId": "{s1}"],
        ["id": "f2", "name": "Archive", "pinned": true, "parentId": "f1", "splitViewGroup": false, "workspaceId": "{s1}"],
      ],
      "splitViewData": [["groupId": "split1", "gridType": "vsep", "tabs": ["u1", "u2"]]],
      "groups": [["id": "split1", "name": "", "pinned": false]],
    ]
    let data = MozLz4.encode(try JSONSerialization.data(withJSONObject: sidebar))
    if sidebarFile {
      try write(data, to: "\(profile)/zen-sessions.jsonlz4")
    } else {
      // Older Zen: the same keys on the window of Firefox's session file.
      var window = sidebar
      window["selected"] = 1
      try write(MozLz4.encode(try JSONSerialization.data(withJSONObject: ["windows": [window]])), to: "\(profile)/sessionstore-backups/recovery.jsonlz4")
    }
  }

  // MARK: Orion

  func makeOrion() throws {
    let profile = "Library/Application Support/Orion/Defaults"
    try database("\(profile)/history") { db in
      try db.execute(sql: """
        CREATE TABLE history_items (ID INTEGER PRIMARY KEY AUTOINCREMENT, URL TEXT, TITLE TEXT, HOST TEXT, LAST_VISIT_TIME TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
          VISIT_COUNT INTEGER, TYPED_COUNT INTEGER);
        CREATE TABLE visits (ID INTEGER PRIMARY KEY AUTOINCREMENT, HISTORY_ITEM_ID INTEGER, VISIT_TIME TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
          REFERRING_VISIT_ID INTEGER, TRANSITION_TYPE TEXT);
        INSERT INTO history_items (ID, URL, TITLE) VALUES (1, 'https://kagi.example.com/', 'Kagi'), (2, 'orion://settings', 'Settings');
        INSERT INTO visits (HISTORY_ITEM_ID, VISIT_TIME) VALUES (1, '2026-05-27 10:00:00'), (1, '2026-05-27 11:30:00'), (2, '2026-05-27 12:00:00');
        """)
    }
    let favorites: [String: Any] = [
      "0": ["id": "0", "title": "", "type": "folder", "index": 0, "unmodifiable": "managed"],
      "1": ["id": "1", "parentId": "0", "title": "Favorites", "type": "folder", "index": 0, "unmodifiable": "managed"],
      "2": ["id": "2", "parentId": "0", "title": "Bookmarks", "type": "folder", "index": 1, "unmodifiable": "managed"],
      "10": ["id": "10", "parentId": "1", "title": "Kagi", "type": "bookmark", "url": "https://kagi.example.com/", "index": 0],
      "11": ["id": "11", "parentId": "2", "title": "Reading", "type": "folder", "index": 0],
      "12": ["id": "12", "parentId": "11", "title": "Essay", "type": "bookmark", "url": "https://essay.example.com/", "index": 0],
    ]
    // lint: spelling-ok Orion's own file name
    try write(PropertyListSerialization.data(fromPropertyList: favorites, format: .binary, options: 0), to: "\(profile)/favourites.plist")
    let state: [[String: Any]] = [
      ["windowName": "", "isPrivate": false, "tabStates": [
        ["url": "https://kagi.example.com/", "title": "Kagi", "isPinned": true],
        ["url": "https://news.example.com/", "title": "News", "isPinned": false],
      ]],
      ["windowName": "", "isPrivate": true, "tabStates": [["url": "https://secret.example.com/", "title": "Secret", "isPinned": false]]],
    ]
    try write(PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0), to: "\(profile)/browser_state.plist")
  }

  // MARK: Safari

  func makeSafari() throws {
    try database("Library/Safari/History.db") { db in
      try db.execute(sql: """
        CREATE TABLE history_items (id INTEGER PRIMARY KEY AUTOINCREMENT, url TEXT NOT NULL UNIQUE, domain_expansion TEXT NULL, visit_count INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE history_visits (id INTEGER PRIMARY KEY AUTOINCREMENT, history_item INTEGER NOT NULL, visit_time REAL NOT NULL, title TEXT NULL,
          load_successful BOOLEAN NOT NULL DEFAULT 1, redirect_source INTEGER NULL, redirect_destination INTEGER NULL);
        INSERT INTO history_items(id, url) VALUES (1, 'https://apple.example.com/'), (2, 'http://redirect.example.com/'), (3, 'favorites://');
        """)
      let t = Self.now.timeIntervalSinceReferenceDate - 3600
      try db.execute(sql: "INSERT INTO history_visits(history_item, visit_time, title) VALUES (1, ?, 'Apple'), (1, ?, 'Apple again')", arguments: [t, t + 60])
      try db.execute(sql: "INSERT INTO history_visits(history_item, visit_time, title, redirect_destination) VALUES (2, ?, 'Hop', 1)", arguments: [t + 10])
      try db.execute(sql: "INSERT INTO history_visits(history_item, visit_time, title) VALUES (3, ?, 'Favorites')", arguments: [t + 20])
    }
    let plist: [String: Any] = [
      "WebBookmarkType": "WebBookmarkTypeList", "Title": "",
      "Children": [
        ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History"],
        ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksBar", "Children": [
          ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://bar.example.com/", "URIDictionary": ["title": "Bar page"]],
        ]],
        ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksMenu", "Children": [
          ["WebBookmarkType": "WebBookmarkTypeList", "Title": "Travel", "WebBookmarkUUID": "11111111-1111-4111-8111-111111111111", "Children": [
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://maps.example.com/", "URIDictionary": ["title": "Maps"],
             "WebBookmarkUUID": "22222222-2222-4222-8222-222222222222"],
          ]],
        ]],
        ["WebBookmarkType": "WebBookmarkTypeList", "Title": "com.apple.ReadingList", "Children": [
          ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://read.example.com/later", "URIDictionary": ["title": "Read later"],
           "ReadingList": ["DateAdded": Self.now.addingTimeInterval(-40 * 86_400)]],
          ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://read.example.com/new", "URIDictionary": ["title": "Read soon"],
           "ReadingList": ["DateAdded": Self.now.addingTimeInterval(-3_600)]],
        ]],
      ],
    ]
    try write(PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0), to: "Library/Safari/Bookmarks.plist")
    try write(Self.binaryCookies([
      (".apple.example.com", "session", "s1", 0x5, Self.now.addingTimeInterval(86_400)),
      ("old.example.com", "expired", "e", 0x0, Self.now.addingTimeInterval(-86_400)),
    ]), to: "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies")
    try database("Library/Containers/com.apple.Safari/Data/Library/Safari/SafariTabs.db") { db in
      try db.execute(sql: """
        CREATE TABLE bookmarks (id INTEGER PRIMARY KEY AUTOINCREMENT, parent INTEGER, type INTEGER, title TEXT, url TEXT, order_index INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE windows (id INTEGER PRIMARY KEY AUTOINCREMENT, active_tab_group_id INTEGER, is_last_session INTEGER NOT NULL DEFAULT 0);
        INSERT INTO windows(id, active_tab_group_id, is_last_session) VALUES (1, 100, 1), (2, 200, 0), (3, 300, 1);
        INSERT INTO bookmarks(parent, title, url, order_index) VALUES (100, 'B', 'https://b.example.com/', 1), (100, 'A', 'https://a.example.com/', 0),
          (200, 'Old', 'https://old.example.com/', 0), (300, 'C', 'https://c.example.com/', 0), (300, 'Fav', 'favorites://', 1);
        """)
    }
  }

  // MARK: Firefox

  /// `root`: another Firefox's folder (LibreWolf's, Waterfox's), the same files.
  func makeFirefox(root: String = "Library/Application Support/Firefox") throws {
    try write(Data("""
      [Install4F96D1932A9F858E]
      Default=Profiles/abc.default-release
      Locked=1

      [Profile1]
      Name=default
      IsRelative=1
      Path=Profiles/xyz.default
      Default=1

      [Profile0]
      Name=default-release
      IsRelative=1
      Path=Profiles/abc.default-release

      [Profile2]
      Name=empty
      IsRelative=1
      Path=Profiles/empty.profile

      [General]
      StartWithLastProfile=1
      Version=2
      """.utf8), to: "\(root)/profiles.ini")
    let profile = "\(root)/Profiles/abc.default-release"
    try database("\(root)/Profiles/xyz.default/places.sqlite") { db in try db.execute(sql: "CREATE TABLE moz_places(id INTEGER PRIMARY KEY)") }
    try database("\(profile)/places.sqlite") { db in
      try db.execute(sql: """
        CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR);
        CREATE TABLE moz_historyvisits (id INTEGER PRIMARY KEY, from_visit INTEGER, place_id INTEGER, visit_date INTEGER, visit_type INTEGER, session INTEGER);
        CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER DEFAULT NULL, parent INTEGER, position INTEGER, title LONGVARCHAR, guid TEXT);
        INSERT INTO moz_places VALUES (1, 'https://mozilla.example.org/', 'Mozilla'), (2, 'https://frame.example.org/', 'Frame'), (3, 'https://tagged.example.org/', NULL);
        INSERT INTO moz_bookmarks VALUES (1, 2, NULL, 0, 0, '', 'root________'), (2, 2, NULL, 1, 0, 'menu', 'menu________'),
          (3, 2, NULL, 1, 1, 'toolbar', 'toolbar_____'), (4, 2, NULL, 1, 2, 'tags', 'tags________'), (5, 2, NULL, 1, 3, 'unfiled', 'unfiled_____'),
          (6, 2, NULL, 1, 4, 'mobile', 'mobile______'), (10, 1, 1, 3, 0, 'Mozilla', 'b1'), (11, 3, NULL, 3, 1, NULL, 'sep'),
          (12, 2, NULL, 4, 0, 'reading', 't1'), (13, 1, 3, 12, 0, NULL, 't2'), (14, 2, NULL, 2, 0, 'Dev', 'm1'), (15, 1, 3, 14, 0, 'Tagged page', 'm2');
        ALTER TABLE moz_bookmarks ADD COLUMN dateAdded INTEGER;
        """)
      // PRTime (microseconds since 1970): Mozilla's bookmark was added a day before `now`.
      try db.execute(sql: "UPDATE moz_bookmarks SET dateAdded = ? WHERE id = 10",
                     arguments: [Int64(Self.now.addingTimeInterval(-86_400).timeIntervalSince1970 * 1_000_000)])
      let micro = Int64(Self.now.addingTimeInterval(-600).timeIntervalSince1970 * 1_000_000)
      try db.execute(sql: "INSERT INTO moz_historyvisits(place_id, visit_date, visit_type) VALUES (1, ?, 1), (1, ?, 2), (2, ?, 8)",
                     arguments: [micro, micro + 1_000_000, micro + 2_000_000])
    }
    try database("\(profile)/cookies.sqlite") { db in
      try db.execute(sql: """
        CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT, host TEXT, path TEXT,
          expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER, inBrowserElement INTEGER DEFAULT 0,
          sameSite INTEGER DEFAULT 0, rawSameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0);
        """)
      let seconds = Int64(Self.now.addingTimeInterval(86_400).timeIntervalSince1970)
      try db.execute(sql: "INSERT INTO moz_cookies(originAttributes, name, value, host, path, expiry, creationTime, isSecure, isHttpOnly, sameSite) VALUES (?, ?, ?, ?, '/', ?, 0, ?, ?, ?)",
                     arguments: ["", "seconds", "1", ".mozilla.example.org", seconds, 1, 1, 1])
      try db.execute(sql: "INSERT INTO moz_cookies(originAttributes, name, value, host, path, expiry, creationTime, isSecure, isHttpOnly, sameSite) VALUES (?, ?, ?, ?, '/', ?, 0, ?, ?, ?)",
                     arguments: ["", "millis", "2", "mozilla.example.org", seconds * 1000, 0, 0, 2])
      try db.execute(sql: "INSERT INTO moz_cookies(originAttributes, name, value, host, path, expiry, creationTime, isSecure, isHttpOnly, sameSite) VALUES (?, ?, ?, ?, '/', ?, 0, ?, ?, ?)",
                     arguments: ["^userContextId=2", "container", "3", ".mozilla.example.org", seconds, 0, 0, 0])
      try db.execute(sql: "INSERT INTO moz_cookies(originAttributes, name, value, host, path, expiry, creationTime, isSecure, isHttpOnly, sameSite) VALUES (?, ?, ?, ?, '/', ?, 0, ?, ?, ?)",
                     arguments: ["", "expired", "4", ".mozilla.example.org", seconds - 2 * 86_400, 0, 0, 0])
    }
    let session: [String: Any] = ["windows": [
      ["tabs": [
        ["entries": [["url": "https://one.example.org/", "title": "One"], ["url": "https://one.example.org/b", "title": "One B"]], "index": 1, "pinned": true],
        ["entries": [["url": "about:newtab", "title": "New Tab"]], "index": 1],
        ["entries": [["url": "https://hidden.example.org/"]], "index": 1, "hidden": true],
        ["entries": [["url": "https://two.example.org/", "title": "Two"]]],
      ]],
    ]]
    try write(MozLz4.encode(JSONSerialization.data(withJSONObject: session)), to: "\(profile)/sessionstore-backups/recovery.jsonlz4")
  }

  // MARK: Encoders

  static func snss(_ commands: [(UInt8, [UInt8])]) -> Data {
    var bytes = Array("SNSS".utf8) + le32(3)
    for (id, payload) in commands {
      let size = UInt16(payload.count + 1)
      bytes += [UInt8(size & 0xFF), UInt8(size >> 8), id] + payload
    }
    return Data(bytes)
  }

  /// `UpdateTabNavigation` pickle: size, tab, index, url, title, then more fields (ignored).
  static func navigation(tab: UInt32, index: UInt32, url: String, title: String) -> [UInt8] {
    func pad(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4) }
    let urlBytes = pad(le32(UInt32(url.utf8.count)) + Array(url.utf8))
    let titleUnits = Array(title.utf16)
    let titleBytes = pad(le32(UInt32(titleUnits.count)) + titleUnits.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
    let body = le32(tab) + le32(index) + urlBytes + titleBytes + le32(0) + le32(0)
    return le32(UInt32(body.count)) + body
  }

  /// Minimal `binarycookies` (see `SigmaOSCookieParserTests`).
  static func binaryCookies(_ cookies: [(domain: String, name: String, value: String, flags: UInt32, expires: Date)]) -> Data {
    func be32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
    func le64(_ value: Double) -> [UInt8] { withUnsafeBytes(of: value.bitPattern.littleEndian, Array.init) }
    let records: [[UInt8]] = cookies.map { cookie in
      let strings = [cookie.domain, cookie.name, "/", cookie.value].map { Array($0.utf8) + [0] }
      var offsets: [UInt32] = []
      var cursor: UInt32 = 56
      for string in strings { offsets.append(cursor); cursor += UInt32(string.count) }
      var bytes = le32(cursor) + le32(0) + le32(cookie.flags) + le32(0) + offsets.flatMap(le32) + [UInt8](repeating: 0, count: 8)
      bytes += le64(cookie.expires.timeIntervalSinceReferenceDate) + le64(now.timeIntervalSinceReferenceDate - 1000)
      return bytes + strings.flatMap { $0 }
    }
    var page: [UInt8] = [0x00, 0x00, 0x01, 0x00] + le32(UInt32(records.count))
    var offset = UInt32(8 + records.count * 4 + 4)
    for record in records { page += le32(offset); offset += UInt32(record.count) }
    page += le32(0) + records.flatMap { $0 }
    return Data(Array("cook".utf8) + be32(1) + be32(UInt32(page.count)) + page + be32(0) + [0x07, 0x17, 0x20, 0x05] + be32(0))
  }
}

func le32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }

/// Counts Keychain requests (must stay 0 unless cookies or passwords are imported, and 1 at most per read).
final class CountingKeyProvider: SafeStorageKeyProvider, @unchecked Sendable {
  private let lock = NSLock()
  private var _count = 0
  var count: Int { lock.withLock { _count } }
  let password: String
  init(password: String = BrowserImportFixtureHome.password) { self.password = password }
  func safeStoragePassword(for browser: ImportBrowser) throws(BrowserImportError) -> String {
    lock.withLock { _count += 1 }
    return password
  }
}

/// Says no, and counts how often it was asked.
final class DenyingKeyProvider: SafeStorageKeyProvider, @unchecked Sendable {
  private let lock = NSLock()
  private var _count = 0
  var count: Int { lock.withLock { _count } }
  func safeStoragePassword(for browser: ImportBrowser) throws(BrowserImportError) -> String {
    lock.withLock { _count += 1 }
    throw .keychainDenied
  }
}
