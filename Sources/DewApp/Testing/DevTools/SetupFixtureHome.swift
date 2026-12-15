#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import GRDB

// The setup's fake home: shared by the setup's snapshots (SetupSnapshots) and its E2E (SetupFlowTests,
// DewSetupDewAgentTests), in a file of its own.

/// A fake home for the setup's snapshots and E2E: Chrome (`FixtureChromeHome`, with a login and a cookie) and Arc with the
/// design mocks' sidebar — Personal 🌿 (Figma, Linear and Notion pinned, a Reading folder, two pages), Work 💼 (a split
/// view) and Design 🎨, six favorites — plus a little history, a login, a cookie, an extension and, in Arc, two loaded
/// from folders.
enum SetupFixtureHome {
  /// `extraPages`: that many more pages in Arc's Personal space (Set Up with Dew is offered from 15). `extraVisits`: that
  /// many more visits in Arc's history, four to a page, as a browser used for a while has.
  static func make(extraPages: Int = 0, extraVisits: Int = 0) throws -> URL {
    let fm = FileManager.default
    let home = try FixtureChromeHome.make(withSecrets: true)
    let support = home.appendingPathComponent("Library/Application Support")
    let chrome = support.appendingPathComponent("Google/Chrome/Default")
    let arc = support.appendingPathComponent("Arc/User Data/Default")
    try fm.createDirectory(at: arc, withIntermediateDirectories: true)
    let preferences: [String: Any] = ["profile": [:] as [String: Any],
                                      "default_search_provider_data": ["template_url_data": ["url": "https://duckduckgo.com/?q={searchTerms}"]]]
    try JSONSerialization.data(withJSONObject: preferences).write(to: arc.appendingPathComponent("Preferences"))
    try fm.copyItem(at: chrome.appendingPathComponent("History"), to: arc.appendingPathComponent("History"))
    if extraVisits > 0 { try addVisits(extraVisits, to: arc.appendingPathComponent("History")) }
    try fm.copyItem(at: chrome.appendingPathComponent("Extensions"), to: arc.appendingPathComponent("Extensions"))
    try FixtureChromeHome.addSecrets(profile: arc)
    // Two Arc loads from folders (developer mode), one turned off there: the done page offers them, unticked.
    try FixtureChromeHome.addUnpacked(home: home, profile: arc, name: "Fixture Dev Tool")
    try FixtureChromeHome.addUnpacked(home: home, profile: arc, name: "Fixture Page Ruler", enabled: false)
    // Chrome's bookmarks bar as people keep it (its pages land in a Favorites workspace).
    func mark(_ name: String, _ url: String) -> [String: Any] { ["type": "url", "name": name, "url": url] }
    try JSONSerialization.data(withJSONObject: ["roots": [
      "bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
        mark("My Drive – Google Drive", "https://drive.google.com/"), mark("Google Maps", "https://maps.google.com/"),
        mark("Pinterest", "https://www.pinterest.com/"), mark("The Verge", "https://www.theverge.com/"),
        mark("NYT Cooking", "https://cooking.nytimes.com/"), mark("Wikipedia", "https://www.wikipedia.org/"),
      ]],
      "other": ["type": "folder", "name": "Other", "children": [mark("LinkedIn", "https://www.linkedin.com/")]],
      "synced": ["type": "folder", "name": "Mobile", "children": [] as [Any]],
    ]]).write(to: chrome.appendingPathComponent("Bookmarks"))

    var items: [Any] = []
    func tab(_ id: String, _ url: String, _ title: String) {
      items += [id, ["id": id, "childrenIds": [] as [String], "data": ["tab": ["savedTitle": title, "savedURL": url]]]]
    }
    func container(_ id: String, _ children: [String], _ kind: String = "itemContainer", title: String? = nil) {
      var item: [String: Any] = ["id": id, "childrenIds": children, "data": [kind: [:] as [String: Any]]]
      if let title { item["title"] = title }
      items += [id, item]
    }
    let favorites = [("mail", "https://mail.google.com/", "Gmail"), ("cal", "https://calendar.google.com/", "Google Calendar"),
                     ("wa", "https://web.whatsapp.com/", "WhatsApp"), ("spot", "https://open.spotify.com/", "Spotify"),
                     ("yt", "https://www.youtube.com/", "YouTube"), ("gpt", "https://chatgpt.com/", "ChatGPT")]
    favorites.forEach { tab($0.0, $0.1, $0.2) }
    container("fav", favorites.map(\.0))
    tab("figma", "https://www.figma.com/files", "Figma – Launch site")
    tab("linear", "https://linear.app/", "Linear")
    tab("notion", "https://www.notion.so/", "Notion – Home")
    tab("verge", "https://www.theverge.com/", "The Verge")
    tab("nyt", "https://cooking.nytimes.com/", "NYT Cooking")
    container("reading", ["verge", "nyt"], "list", title: "Reading")
    container("pin1", ["figma", "linear", "notion", "reading"])
    tab("airbnb", "https://www.airbnb.com/lisbon", "Lisbon · Stays · Airbnb")
    tab("insta", "https://www.instagram.com/", "Instagram")
    let extras = (0..<extraPages).map { n in
      let site = ["github.com/sam-rivera/api/pull/\(n)", "www.figma.com/design/\(n)", "docs.google.com/document/d/\(n)", "www.notion.so/page-\(n)"][n % 4]
      let title = ["Pull request #\(n) · sam-rivera/api", "Design \(n) – Figma", "Notes \(n) - Google Docs", "Page \(n) – Notion"][n % 4]
      tab("extra\(n)", "https://\(site)", title)
      return "extra\(n)"
    }
    container("unpin1", ["airbnb", "insta"] + extras)
    tab("linear2", "https://linear.app/team", "Linear – Team")
    container("pin2", ["linear2"])
    tab("doc", "https://docs.google.com/document/", "Launch plan")
    tab("sheet", "https://docs.google.com/spreadsheets/", "Launch numbers")
    container("split", ["doc", "sheet"], "splitView")
    container("unpin2", ["split"])
    container("pin3", [])
    tab("dribbble", "https://dribbble.com/", "Dribbble")
    tab("pinterest", "https://www.pinterest.com/", "Pinterest")
    container("unpin3", ["dribbble", "pinterest"])
    func space(_ id: String, _ title: String, _ emoji: String, _ pinned: String, _ unpinned: String) -> [Any] {
      [id, ["id": id, "title": title, "customInfo": ["iconType": ["emoji_v2": emoji]], "profile": ["default": [:] as [String: Any]],
            "containerIDs": ["pinned", pinned, "unpinned", unpinned]] as [String: Any]]
    }
    let spaces = space("s1", "Personal", "🌿", "pin1", "unpin1") + space("s2", "Work", "💼", "pin2", "unpin2")
      + space("s3", "Design", "🎨", "pin3", "unpin3")
    try JSONSerialization.data(withJSONObject: ["sidebar": ["containers": [
      ["global": [:] as [String: Any]], ["items": items, "spaces": spaces, "topAppsContainerIDs": [["default": [:] as [String: Any]], "fav"]],
    ]]]).write(to: support.appendingPathComponent("Arc/StorableSidebar.json"))
    return home
  }

  /// uBlock Origin Lite from the Web Store in Arc's profile, on or off there (Browse in peace after it's imported).
  static func addUBlockOriginLite(to home: URL, enabled: Bool) throws {
    let id = ExtensionDefaults.recommendedAdBlockerID
    let arc = home.appendingPathComponent("Library/Application Support/Arc/User Data/Default")
    let version = arc.appendingPathComponent("Extensions/\(id)/2025.1_0")
    try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "uBlock Origin Lite", "version": "2025.1"])
      .write(to: version.appendingPathComponent("manifest.json"))
    let preferences = arc.appendingPathComponent("Preferences")
    var json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: preferences))) as? [String: Any] ?? [:]
    var extensions = json["extensions"] as? [String: Any] ?? [:]
    var settings = extensions["settings"] as? [String: Any] ?? [:]
    settings[id] = ["location": 1, "from_webstore": true, "disable_reasons": enabled ? [] : [1]] as [String: Any]
    extensions["settings"] = settings
    json["extensions"] = extensions
    try JSONSerialization.data(withJSONObject: json).write(to: preferences)
  }

  /// `count` visits more in a Chromium `History`: a page for every four, spread over the last 90 days.
  private static func addVisits(_ count: Int, to history: URL) throws {
    let queue = try DatabaseQueue(path: history.path)
    let now = Int64((Date().timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
    let span = Int64(90 * 86_400) * 1_000_000
    let sites = ["github.com/sam-rivera/api/issues", "www.youtube.com/watch?v=", "news.ycombinator.com/item?id=", "en.wikipedia.org/wiki/Page_"]
    try queue.write { db in
      for page in 0..<(count + 3) / 4 {
        try db.execute(sql: "INSERT INTO urls(id, url, title) VALUES (?, ?, ?)",
                       arguments: [1_000 + page, "https://\(sites[page % 4])\(page)", "Visited page \(page)"])
      }
      for visit in 0..<count {
        try db.execute(sql: "INSERT INTO visits(id, url, visit_time) VALUES (?, ?, ?)",
                       arguments: [1_000 + visit, 1_000 + visit / 4, now - span * Int64(visit) / Int64(count)])
      }
    }
  }

  /// Channels and forks beside the Chrome and Arc of `home` (`setupmorebrowsers`, `importmorebrowsers`): Chrome's
  /// profile in Chrome Beta's, Chromium's, Edge Canary's, Opera GX's and Vivaldi Snapshot's folders, and a Firefox-style
  /// profile in LibreWolf's, Waterfox's and Floorp's. By path, so a build that doesn't know
  /// them reads the same home.
  static func addMoreBrowsers(to home: URL) throws {
    let fm = FileManager.default
    let support = home.appendingPathComponent("Library/Application Support")
    let chrome = support.appendingPathComponent("Google/Chrome")
    for folder in ["Google/Chrome Beta", "Chromium", "Microsoft Edge Canary", "com.operasoftware.OperaGX", "Vivaldi Snapshot"] {
      try fm.copyItem(at: chrome, to: support.appendingPathComponent(folder))
    }
    for folder in ["librewolf", "Waterfox", "Floorp"] {
      let root = support.appendingPathComponent(folder)
      let profile = root.appendingPathComponent("Profiles/fixture.default-release")
      try fm.createDirectory(at: profile, withIntermediateDirectories: true)
      try "[Profile0]\nName=default-release\nIsRelative=1\nPath=Profiles/fixture.default-release\nDefault=1\n"
        .write(to: root.appendingPathComponent("profiles.ini"), atomically: true, encoding: .utf8)
      try Data().write(to: profile.appendingPathComponent("places.sqlite"))
    }
  }

  /// An Ardia in `home` (`setupardia`): Chrome's profile as its engine's `Default`, and its own `session.json` (as
  /// Ardia 0.2.48 writes it) with two profiles on that data. Personal 🌿: four Top Apps, Figma, Linear and Notion pinned,
  /// a pinned Reading group, two open tabs. Work 💼 (sharing Personal's data and Top Apps): Linear pinned, a split view.
  static func addArdia(to home: URL) throws {
    let fm = FileManager.default
    let support = home.appendingPathComponent("Library/Application Support")
    let app = support.appendingPathComponent("com.ardia.browser")
    try fm.createDirectory(at: app.appendingPathComponent("Chromium"), withIntermediateDirectories: true)
    try fm.copyItem(at: support.appendingPathComponent("Google/Chrome/Default"), to: app.appendingPathComponent("Chromium/Default"))
    try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Default": ["name": "Your Ardia"]]]])
      .write(to: app.appendingPathComponent("Chromium/Local State"))
    var tabs: [[String: Any]] = []
    func tab(_ id: String, _ profile: String, _ url: String, _ title: String, _ pin: String? = nil, key: String? = nil) -> String {
      var tab: [String: Any] = ["id": id, "windowId": "w", "profileId": profile, "url": url, "title": title,
                                "pin": pin.map { ["as": $0] } ?? NSNull(), "page": ["kind": "asleep"]]
      if let key { tab["pinKey"] = key }
      tabs.append(tab)
      return id
    }
    let order = [
      tab("mail", "default", "https://mail.google.com/", "Gmail", "tile"), tab("cal", "default", "https://calendar.google.com/", "Google Calendar", "tile"),
      tab("wa", "default", "https://web.whatsapp.com/", "WhatsApp", "tile"), tab("spot", "default", "https://open.spotify.com/", "Spotify", "tile"),
      tab("w-mail", "work", "https://mail.google.com/", "Gmail", "tile", key: "mail"),
      tab("figma", "default", "https://www.figma.com/files", "Figma – Launch site", "row"), tab("linear", "default", "https://linear.app/", "Linear", "row"),
      tab("notion", "default", "https://www.notion.so/", "Notion – Home", "row"),
      tab("verge", "default", "https://www.theverge.com/", "The Verge", "row"), tab("nyt", "default", "https://cooking.nytimes.com/", "NYT Cooking", "row"),
      tab("w-linear", "work", "https://linear.app/team", "Linear – Team", "row"),
      tab("airbnb", "default", "https://www.airbnb.com/lisbon", "Lisbon · Stays · Airbnb"), tab("insta", "default", "https://www.instagram.com/", "Instagram"),
      tab("doc", "work", "https://docs.google.com/document/", "Launch plan"), tab("sheet", "work", "https://docs.google.com/spreadsheets/", "Launch numbers"),
    ]
    try JSONSerialization.data(withJSONObject: [
      "version": 11,
      "profiles": ["default": ["id": "default", "name": "Personal", "icon": "🌿", "shareTopApps": true],
                   "work": ["id": "work", "name": "Work", "icon": "💼", "dataId": "default", "shareTopApps": true]],
      "profileOrder": ["default", "work"],
      "windows": [["id": "w", "profileId": "default", "tabIds": order, "activeTabIds": ["default": "airbnb"]]],
      "tabs": tabs,
      "groups": [["id": "g", "windowId": "w", "profileId": "default", "name": "Reading", "pinned": true, "tabIds": ["verge", "nyt"]]],
      "splits": [["id": "s", "windowId": "w", "orientation": "horizontal", "slots": [["size": 0.5, "tabId": "doc"], ["size": 0.5, "tabId": "sheet"]]]],
    ] as [String: Any]).write(to: app.appendingPathComponent("session.json"))
  }

  /// SigmaOS in `home` (`setupsigmaos`): its container's store, there to be found (`BrowserImportLocator.hasData`). What
  /// the store holds is `sigmaOSSnapshot`, read through `ImportSystem.readSigmaOS` (the reader has its own tests).
  @discardableResult
  static func addSigmaOS(to home: URL) throws -> URL {
    let data = home.appendingPathComponent("Library/Containers/\(SigmaOSStoreLocator.releaseBundleID)/Data")
    let folder = data.appendingPathComponent("Library/Application Support/SigmaOS")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent("Model.sqlite"))
    return data
  }

  /// SigmaOS's store as setup's pictures show it: three workspaces, two pinned pages, a Side Page, two tags, history.
  static let sigmaOSSnapshot: SigmaOSSnapshot = {
    let work = UUID(), read = UUID(), later = UUID()
    func page(_ url: String, _ title: String, pinned: Bool = false, side: Bool = false) -> SigmaOSTab {
      SigmaOSTab(id: UUID(), url: url, title: title, displayInSideView: side, pinned: pinned, pinnedURL: pinned ? url : nil, list: side ? .side : .primary)
    }
    func visited(_ url: String, _ title: String, tags: [UUID] = []) -> SigmaOSHistoryItem {
      SigmaOSHistoryItem(url: url, visitCount: 3, lastVisitTime: Date(), visits: [SigmaOSVisit(time: Date(), title: title)], tagIDs: tags)
    }
    return SigmaOSSnapshot(sourceStoreUUID: "SETUP-SIGMAOS", currentWorkspaceID: work, workspaces: [
      SigmaOSWorkspace(id: work, title: "Work", icon: "💼", tabs: [
        page("https://calendar.google.com/", "Calendar", pinned: true), page("https://mail.google.com/", "Inbox", pinned: true),
        page("https://www.figma.com/", "Figma"), page("https://linear.app/", "Linear", side: true),
      ]),
      SigmaOSWorkspace(id: UUID(), title: "Reading", icon: "📚", tabs: [page("https://www.theverge.com/", "The Verge")]),
      SigmaOSWorkspace(id: UUID(), title: "Home", icon: "🏡", tabs: [page("https://cooking.nytimes.com/", "NYT Cooking")]),
    ], history: [
      visited("https://www.theverge.com/", "The Verge", tags: [read]), visited("https://www.wikipedia.org/", "Wikipedia", tags: [later]),
      visited("https://www.figma.com/", "Figma"), visited("https://linear.app/", "Linear"),
    ], tags: [SigmaOSTag(id: read, name: "Read", color: "blue"), SigmaOSTag(id: later, name: "Later", color: "green")])
  }()

  /// A Dia in `home` (`setupdia`): Chrome's profile as Dia's `Default` ("Work"), and its `tabs.db` encrypted as Dia does
  /// with the fixture's "Safe Storage" password: two Spaces with pinned tabs, Favorites, groups and a split view.
  static func addDia(to home: URL) throws {
    let fm = FileManager.default
    let data = home.appendingPathComponent("Library/Application Support/Dia/User Data")
    let profile = data.appendingPathComponent("Default")
    try fm.createDirectory(at: data, withIntermediateDirectories: true)
    try fm.copyItem(at: home.appendingPathComponent("Library/Application Support/Google/Chrome/Default"), to: profile)
    try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Default": ["name": "Work"]]]])
      .write(to: data.appendingPathComponent("Local State"))
    let key = DiaTabsReader.databaseKey(safeStorageKey: ChromiumCookieDecryptor(password: FixtureChromeHome.safeStoragePassword).key,
                                        profileDirectoryName: "Default", database: "tabs")
    var configuration = Configuration()
    configuration.prepareDatabase { db in try db.execute(sql: DiaTabsReader.keyPragma(key)) }
    let queue = try DatabaseQueue(path: DiaTabsReader.tabsDatabase(profile: profile).path, configuration: configuration)
    try queue.write { db in
      try db.execute(sql: #"""
        CREATE TABLE nodes (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, entity_id TEXT NOT NULL, parent_id INTEGER,
          "order" INTEGER NOT NULL, deleted_at DATETIME, space_id TEXT NOT NULL DEFAULT '');
        CREATE TABLE spaces (id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, creation_date DATE NOT NULL, last_updated_at DATE NOT NULL);
        INSERT INTO spaces VALUES ('work', 'Default', '2026-11-20', '2026-11-20'), ('travel', 'Travel', '2026-11-21', '2026-11-21');
        CREATE TABLE tab_groups (id TEXT PRIMARY KEY NOT NULL, title TEXT);
        CREATE TABLE content_panes (id TEXT PRIMARY KEY NOT NULL, custom_title TEXT);
        CREATE TABLE web_contents (id INTEGER PRIMARY KEY AUTOINCREMENT, content_pane_id NOT NULL, url TEXT NOT NULL, title TEXT);
        CREATE TABLE live_folders (group_id TEXT PRIMARY KEY NOT NULL);
        CREATE TABLE meeting_tab_groups (group_id TEXT PRIMARY KEY NOT NULL);
        """#)
      var next = 0, orders: [Int64?: Int] = [:]
      func node(_ kind: String, _ parent: Int64?, space: String = "") throws -> (id: Int64, entity: String) {
        next += 1
        let order = orders[parent, default: 0]
        orders[parent] = order + 1
        try db.execute(sql: #"INSERT INTO nodes (kind, entity_id, parent_id, "order", space_id) VALUES (?, ?, ?, ?, ?)"#,
                       arguments: [kind, "\(kind)-\(next)", parent, order, space])
        return (db.lastInsertedRowID, "\(kind)-\(next)")
      }
      func tab(_ parent: Int64, _ pages: (String, String)...) throws {
        let tab = try node("tab", parent)
        for (url, title) in pages {
          let pane = try node("content_pane", tab.id)
          try db.execute(sql: "INSERT INTO content_panes (id) VALUES (?)", arguments: [pane.entity])
          try db.execute(sql: "INSERT INTO web_contents (content_pane_id, url, title) VALUES (?, ?, ?)", arguments: [pane.entity, url, title])
        }
      }
      func group(_ title: String, _ parent: Int64) throws -> Int64 {
        let group = try node("group", parent)
        try db.execute(sql: "INSERT INTO tab_groups (id, title) VALUES (?, ?)", arguments: [group.entity, title])
        return group.id
      }
      let favorites = try node("favorites", nil, space: "work").id
      try tab(favorites, ("https://mail.google.com/", "Gmail"))
      try tab(favorites, ("https://calendar.google.com/", "Google Calendar"))
      try tab(favorites, ("https://open.spotify.com/", "Spotify"))
      let workPins = try node("pinned_container", nil, space: "work").id
      try tab(workPins, ("https://www.figma.com/files", "Launch site in Figma"))
      let plans = try group("Plans", workPins)
      try tab(plans, ("https://docs.google.com/document/", "Launch plan"))
      let first = try node("window", nil, space: "work").id
      let launch = try group("Launch", first)
      try tab(launch, ("https://linear.app/", "Linear"))
      try tab(launch, ("https://www.notion.so/", "Notion – Home"))
      let reading = try group("Reading", launch)
      try tab(reading, ("https://www.theverge.com/", "The Verge"))
      try tab(first, ("https://slides.google.com/", "Launch deck"), ("https://docs.google.com/spreadsheets/", "Launch numbers"))
      let travelFavorites = try node("favorites", nil, space: "travel").id
      try tab(travelFavorites, ("https://maps.google.com/", "Google Maps"))
      let travelPins = try node("pinned_container", nil, space: "travel").id
      try tab(travelPins, ("https://www.airbnb.com/lisbon", "Lisbon · Stays · Airbnb"))
      let second = try node("window", nil, space: "travel").id
      try tab(second, ("https://www.instagram.com/", "Instagram"))
    }
    try queue.close()
  }
}
