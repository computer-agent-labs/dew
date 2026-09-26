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

  /// Safari 15+ `SafariTabs.db`: tabs of the last session's windows (active tab group), one list per window.
  public static func session(tabsDatabase: URL) throws -> [[(url: String, title: String)]] {
    try ImportFileAccess.withDatabaseCopy(of: tabsDatabase) { db in
      let order = try db.columns(in: "bookmarks").contains { $0.name == "order_index" } ? "bookmarks.order_index" : "bookmarks.id"
      let rows = try Row.fetchCursor(db, sql: """
        SELECT bookmarks.url AS url, bookmarks.title AS title, windows.id AS window
        FROM bookmarks JOIN windows ON bookmarks.parent = windows.active_tab_group_id
        WHERE windows.is_last_session = 1
        ORDER BY windows.id, \(order)
        """)
      var windowOrder: [Int64] = []
      var windows: [Int64: [(url: String, title: String)]] = [:]
      while let row = try rows.next() {
        guard let url: String = row["url"], let window: Int64 = row["window"] else { continue }
        if windows[window] == nil { windowOrder.append(window) }
        windows[window, default: []].append((url, row["title"] ?? ""))
      }
      return windowOrder.compactMap { windows[$0] }
    }
  }
}
