import Foundation
import GRDB

/// Readers for Safari's data. All of it is privacy-protected (macOS asks the user to authorize the folder, or grant
/// Full Disk Access): failures surface as `BrowserImportError.permissionDenied`.
public enum SafariImportReader {
  // MARK: History

  /// `History.db`: `history_visits` ⨝ `history_items`, seconds since 2001-01-01; redirect hops skipped.
  public static func history(libraryDirectory: URL, limit: Int = BrowserImporter.historyVisitLimit) throws -> [ImportedVisit] {
    try ImportFileAccess.withDatabaseCopy(of: libraryDirectory.appendingPathComponent("History.db")) { db in
      let columns = Set(try db.columns(in: "history_visits").map(\.name))
      let redirectFilter = columns.contains("redirect_destination") ? "WHERE history_visits.redirect_destination IS NULL" : ""
      let rows = try Row.fetchCursor(db, sql: """
        SELECT history_items.url AS url, history_visits.title AS title, history_visits.visit_time AS time
        FROM history_visits JOIN history_items ON history_items.id = history_visits.history_item
        \(redirectFilter)
        ORDER BY history_visits.visit_time DESC LIMIT ?
        """, arguments: [limit])
      var visits: [ImportedVisit] = []
      while let row = try rows.next() {
        guard let url: String = row["url"], BrowserImporter.isImportableURL(url), let time: Double = row["time"] else { continue }
        visits.append(ImportedVisit(url: url, title: row["title"] ?? "", date: Date(timeIntervalSinceReferenceDate: time)))
      }
      return visits
    }
  }

  // MARK: Bookmarks

  /// `Bookmarks.plist`: `BookmarksBar` → bar; `BookmarksMenu` and other folders → other; the Reading List becomes a
  /// "Reading List" folder (tag). History / proxy entries are skipped.
  public static func bookmarks(libraryDirectory: URL) throws -> ImportedBookmarks {
    let data = try ImportFileAccess.readData(libraryDirectory.appendingPathComponent("Bookmarks.plist"))
    guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
      throw BrowserImportError.unreadable("Bookmarks.plist is not a property list")
    }
    var bar: [ImportedBookmarkNode] = []
    var other: [ImportedBookmarkNode] = []
    for child in root["Children"] as? [[String: Any]] ?? [] {
      let title = child["Title"] as? String ?? ""
      switch (child["WebBookmarkType"] as? String, title) {
      case ("WebBookmarkTypeList", "BookmarksBar"):
        bar += (child["Children"] as? [[String: Any]] ?? []).compactMap(node)
      case ("WebBookmarkTypeList", "BookmarksMenu"):
        other += (child["Children"] as? [[String: Any]] ?? []).compactMap(node)
      case ("WebBookmarkTypeList", "com.apple.ReadingList"):
        let items = (child["Children"] as? [[String: Any]] ?? []).compactMap(node)
        if !items.isEmpty { other.append(.folder(title: "Reading List", children: items)) }
      default:
        if let node = node(child) { other.append(node) }
      }
    }
    return ImportedBookmarks(bar: bar, other: other)
  }

  static func node(_ object: [String: Any]) -> ImportedBookmarkNode? {
    switch object["WebBookmarkType"] as? String {
    case "WebBookmarkTypeLeaf":
      guard let url = object["URLString"] as? String else { return nil }
      let title = (object["URIDictionary"] as? [String: Any])?["title"] as? String ?? ""
      return .bookmark(title: title, url: url)
    case "WebBookmarkTypeList":
      let children = (object["Children"] as? [[String: Any]] ?? []).compactMap(node)
      return .folder(title: object["Title"] as? String ?? "", children: children)
    default:
      return nil
    }
  }

  // MARK: Cookies

  /// `Cookies.binarycookies` (sandboxed Safari's container first, then `~/Library/Cookies`), parsed with
  /// `LegacyCookieParser`; expired cookies dropped; SameSite=None on non-Secure cookies downgraded (Chromium rejects it).
  public static func cookies(files: [URL], now: Date = Date()) throws -> [LegacyCookie] {
    var lastError: BrowserImportError = .notFound(files.first?.path ?? "Cookies.binarycookies")
    for file in files {
      do {
        let data = try ImportFileAccess.readData(file)
        let parsed = try LegacyCookieParser().parse(data)
        return parsed.compactMap { cookie in
          if let expires = cookie.expiresDate, expires <= now { return nil }
          var cookie = cookie
          if cookie.sameSite == .none, !cookie.isSecure { cookie.sameSite = .unspecified }
          return cookie
        }
      } catch let error as BrowserImportError {
        // Prefer reporting a permission problem over "not found" for the alternative path.
        if case .permissionDenied = error { lastError = error } else if case .permissionDenied = lastError {} else { lastError = error }
      } catch {
        lastError = .unreadable("Cookies.binarycookies: \(error)")
      }
    }
    throw lastError
  }

  // MARK: Session

  /// A window's tabs, or a named Tab Group's (`title`).
  public struct SessionWindow: Equatable, Sendable {
    public var title: String?
    public var tabs: [ChromeSessionParser.Tab]
  }

  /// Safari 15+ `SafariTabs.db`: each window of the last session (its own unnamed tab group, whichever group it
  /// shows), then the named Tab Groups (folders under the root or a profile's folder), with the pinned tabs (shared by
  /// every window, the hidden "pinned" folder) at the start of the first. Safari before named groups (no
  /// `local_tab_group_id`): each window's active tab group.
  public static func session(tabsDatabase: URL) throws -> [SessionWindow] {
    try ImportFileAccess.withDatabaseCopy(of: tabsDatabase) { db in
      let bookmarkColumns = Set(try db.columns(in: "bookmarks").map(\.name))
      let windowColumns = Set(try db.columns(in: "windows").map(\.name))
      let order = bookmarkColumns.contains("order_index") ? "order_index" : "id"
      let live = bookmarkColumns.contains("deleted") ? "AND IFNULL(deleted, 0) = 0" : ""
      let pagesOnly = bookmarkColumns.contains("type") ? "AND IFNULL(type, 0) = 0" : ""
      func tabs(in group: Int64, pinned: Bool = false) throws -> [ChromeSessionParser.Tab] {
        try Row.fetchAll(db, sql: "SELECT url, title FROM bookmarks WHERE parent = ? \(pagesOnly) \(live) ORDER BY \(order)", arguments: [group])
          .compactMap { row in
            guard let url: String = row["url"] else { return nil }
            return ChromeSessionParser.Tab(url: url, title: row["title"] ?? "", pinned: pinned)
          }
      }
      guard windowColumns.contains("local_tab_group_id"), bookmarkColumns.isSuperset(of: ["type", "subtype", "hidden"]) else {
        return try Row.fetchAll(db, sql: "SELECT active_tab_group_id AS tabGroup FROM windows WHERE is_last_session = 1 ORDER BY id")
          .compactMap { row -> SessionWindow? in
            guard let group: Int64 = row["tabGroup"] else { return nil }
            let list = try tabs(in: group)
            return list.isEmpty ? nil : SessionWindow(title: nil, tabs: list)
          }
      }
      var result: [SessionWindow] = []
      for row in try Row.fetchAll(db, sql: "SELECT local_tab_group_id AS tabGroup FROM windows WHERE is_last_session = 1 ORDER BY id") {
        guard let group: Int64 = row["tabGroup"] else { continue }
        let list = try tabs(in: group)
        if !list.isEmpty { result.append(SessionWindow(title: nil, tabs: list)) }
      }
      // Named Tab Groups: visible folders under the root (0) or a profile's folder (subtype 2).
      let named = try Row.fetchAll(db, sql: """
        SELECT id, title FROM bookmarks
        WHERE type = 1 AND IFNULL(subtype, 0) = 0 AND IFNULL(hidden, 0) = 0 \(live) AND IFNULL(title, '') != ''
          AND (parent = 0 OR parent IN (SELECT id FROM bookmarks WHERE type = 1 AND subtype = 2))
        ORDER BY parent, \(order)
        """)
      for row in named {
        guard let id: Int64 = row["id"] else { continue }
        let list = try tabs(in: id)
        if !list.isEmpty { result.append(SessionWindow(title: row["title"], tabs: list)) }
      }
      let pinnedFolder = try Int64.fetchOne(db, sql: "SELECT id FROM bookmarks WHERE parent IS NULL AND type = 1 AND title = 'pinned'")
      let pinned = try pinnedFolder.map { try tabs(in: $0, pinned: true) } ?? []
      if !pinned.isEmpty {
        if result.isEmpty { result.append(SessionWindow(title: nil, tabs: [])) }
        result[0].tabs.insert(contentsOf: pinned, at: 0)
      }
      return result
    }
  }
}
