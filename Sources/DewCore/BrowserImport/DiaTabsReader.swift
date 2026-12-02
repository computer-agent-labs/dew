import CryptoKit
import Foundation
import GRDB

/// Dia's tabs, from each profile's `tabs.db`: its pins (the `favorites` node) become
/// favorites, each open window a workspace ("Dia window N") with its tabs in Dia's order, its tab groups folders (a group in
/// a group: a divider in that folder), the second pane of a split view the side page, and a tab's own name its title.
/// New-tab pages, closed windows (rows marked deleted), live folders, meeting groups and Dia's assistant rows stay behind.
///
/// `tabs.db` is SQLCipher. Dia's key for each of a profile's databases comes from the "Dia Safe Storage" Keychain item
/// (the one cookies and passwords use): HKDF-SHA256 over Chromium's AES key from it (`ChromiumCookieDecryptor.key`),
/// salted with an HMAC of the database's label under a constant in Dia's app, the label "profile/<folder>/<name>" as the
/// info; SQLCipher takes the 32 bytes as its raw key. Read off Dia 1.58.1 (2026-11-23).
public enum DiaTabsReader {
  /// The HMAC key Dia's app salts every database key with (`DatabaseEncryptionKeyDerivationFunction`).
  static let saltKey = SymmetricKey(data: Data(base64Encoded: "iOe1Ue/XtonbieE/5m1nAgewvWQlePHRcKnoU10EyOM=")!)

  /// SQLCipher's raw key for the profile folder's `database` ("tabs"), from Chromium's AES key (`safeStorageKey`).
  public static func databaseKey(safeStorageKey: Data, profileDirectoryName: String, database: String) -> SymmetricKey {
    let label = Data("profile/\(profileDirectoryName)/\(database)".utf8)
    let salt = Data(HMAC<SHA256>.authenticationCode(for: label, using: saltKey))
    return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: safeStorageKey), salt: salt, info: label, outputByteCount: 32)
  }

  /// `PRAGMA key` with `key` itself (SQLCipher's `x'…'` form).
  public static func keyPragma(_ key: SymmetricKey) -> String {
    let hex = key.withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    return "PRAGMA key = \"x'\(hex)'\""
  }

  public static func tabsDatabase(profile: URL) -> URL { profile.appendingPathComponent("tabs.db") }

  /// The profile's pins and windows, from a private copy of its `tabs.db`. A wrong key reads as unreadable (GRDB checks
  /// the file when it opens it).
  public static func sidebar(profile: URL, safeStorageKey: Data) throws -> ImportedSidebar {
    let key = databaseKey(safeStorageKey: safeStorageKey, profileDirectoryName: profile.lastPathComponent, database: "tabs")
    return try ImportFileAccess.withDatabaseCopy(of: tabsDatabase(profile: profile), prepare: { db in
      try db.execute(sql: keyPragma(key))
    }) { db in try sidebar(in: db) }
  }

  struct Node {
    var id: Int64
    var kind: String
    var entityID: String
    var parentID: Int64?
    var order: OrderKey
  }

  /// A node's place among its siblings. Dia writes integers; a number of another kind or text (a fractional index)
  /// sorts too, numbers first, rather than failing the import.
  struct OrderKey: Comparable {
    var rank: Int
    var number: Double
    var text: String

    init(_ value: DatabaseValue) {
      switch value.storage {
      case .int64(let n): self.init(rank: 0, number: Double(n), text: "")
      case .double(let n): self.init(rank: 0, number: n, text: "")
      case .string(let s): self.init(rank: 1, number: 0, text: s)
      default: self.init(rank: 2, number: 0, text: "")
      }
    }

    init(rank: Int, number: Double, text: String) {
      self.rank = rank
      self.number = number
      self.text = text
    }

    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.rank, lhs.number, lhs.text) < (rhs.rank, rhs.number, rhs.text) }
  }

  /// Every value is read as it is stored (`DatabaseValue`) and converted with a check: GRDB's typed row subscripts trap
  /// on a NULL or a value of another type, which a Dia that changed its tables would otherwise turn into a crash. A row
  /// that doesn't fit is left out; a missing table or column throws (the kind fails as unreadable).
  static func text(_ row: Row, _ column: String) -> String? {
    switch (row[column] as DatabaseValue).storage {
    case .string(let s): return s
    case .int64(let n): return String(n)
    case .double(let n): return String(n)
    default: return nil
    }
  }
  static func integer(_ row: Row, _ column: String) -> Int64? { Int64.fromDatabaseValue(row[column] as DatabaseValue) }

  static func sidebar(in db: Database) throws -> ImportedSidebar {
    var children: [Int64?: [Node]] = [:]
    for row in try Row.fetchAll(db, sql: #"SELECT id, kind, entity_id, parent_id, "order" FROM nodes WHERE deleted_at IS NULL"#) {
      guard let id = integer(row, "id"), let kind = text(row, "kind"), let entityID = text(row, "entity_id") else { continue }
      let node = Node(id: id, kind: kind, entityID: entityID, parentID: integer(row, "parent_id"), order: OrderKey(row["order"] as DatabaseValue))
      children[node.parentID, default: []].append(node)
    }
    for key in children.keys { children[key]?.sort { ($0.order, $0.id) < ($1.order, $1.id) } }

    // A pane's page: its one web page (a new-tab page has none) and the name the person gave it.
    var pages: [String: (url: String, title: String?)] = [:]
    for row in try Row.fetchAll(db, sql: "SELECT content_pane_id, url, title FROM web_contents ORDER BY id") {
      guard let pane = text(row, "content_pane_id"), let url = text(row, "url") else { continue }
      pages[pane] = (url, text(row, "title"))
    }
    var customTitles: [String: String] = [:]
    for row in try Row.fetchAll(db, sql: "SELECT id, custom_title FROM content_panes WHERE custom_title IS NOT NULL AND custom_title != ''") {
      guard let pane = text(row, "id"), let title = text(row, "custom_title") else { continue }
      customTitles[pane] = title
    }
    var groupTitles: [String: String] = [:]
    for row in try Row.fetchAll(db, sql: "SELECT id, title FROM tab_groups") {
      guard let group = text(row, "id") else { continue }
      groupTitles[group] = text(row, "title") ?? ""
    }
    // Folders whose pages Dia fills by itself (a live folder's feed, a meeting's links) stay behind with their pages; a
    // Dia without one of those tables has none of them.
    var generated = Set<String>()
    for table in ["live_folders", "meeting_tab_groups"] where try db.tableExists(table) {
      generated.formUnion(try DatabaseValue.fetchAll(db, sql: "SELECT group_id FROM \(table)").compactMap(String.fromDatabaseValue))
    }

    var unnamedGroups = 0
    var groupNames: [Int64: (name: String, unnamed: Bool)] = [:]
    func groupName(_ node: Node) -> (name: String, unnamed: Bool) {
      if let known = groupNames[node.id] { return known }
      let title = (groupTitles[node.entityID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let result: (name: String, unnamed: Bool)
      if title.isEmpty {
        unnamedGroups += 1
        result = ("Group \(unnamedGroups)", true)
      } else {
        result = (title, false)
      }
      groupNames[node.id] = result
      return result
    }

    /// A tab's pages: its first pane's, then a split view's second pane to the side. Panes without a web page Dew can
    /// open (a new-tab page) are left out.
    func tabs(_ tab: Node, pinned: Bool, folders: [String], unnamed: Bool) -> [ImportedSessionTab] {
      let panes = (children[tab.id] ?? []).filter { $0.kind == "content_pane" }
      var result: [ImportedSessionTab] = []
      for pane in panes {
        guard let page = pages[pane.entityID], BrowserImporter.isImportableURL(page.url), let url = URL(string: page.url) else { continue }
        let title = page.title.flatMap { $0.isEmpty ? nil : $0 }
        result.append(ImportedSessionTab(url: url, title: title, overriddenTitle: customTitles[pane.entityID], pinned: pinned,
                                         folders: folders, displayInSideView: !result.isEmpty, folderIsUnnamed: unnamed))
        if result.count == 2 { break }
      }
      return result
    }

    /// The tabs under `parent` in order, a group's under its name (nested groups under the outer one's, then theirs).
    func walk(_ parent: Int64, folders: [String], unnamed: Bool) -> [ImportedSessionTab] {
      (children[parent] ?? []).flatMap { node -> [ImportedSessionTab] in
        switch node.kind {
        case "tab": return tabs(node, pinned: false, folders: folders, unnamed: unnamed)
        case "group":
          guard !generated.contains(node.entityID) else { return [] }
          let name = groupName(node)
          return walk(node.id, folders: folders + [name.name], unnamed: folders.isEmpty ? name.unnamed : unnamed)
        case "content_pane", "window", "favorites": return []
        // A kind this reader doesn't know (a later Dia's own container): its tabs come as if it weren't there.
        default: return walk(node.id, folders: folders, unnamed: unnamed)
        }
      }
    }

    let roots = children[nil] ?? []
    // Pins are favorites: one page each, never in a folder or to the side.
    let favorites = roots.filter { $0.kind == "favorites" }.flatMap { favorites in
      (children[favorites.id] ?? []).filter { $0.kind == "tab" }.compactMap { tabs($0, pinned: true, folders: [], unnamed: false).first }
    }
    var workspaces: [ImportedSessionWorkspace] = []
    for window in roots where window.kind == "window" {
      let pages = walk(window.id, folders: [], unnamed: false)
      guard !pages.isEmpty else { continue }
      let number = workspaces.count + 1
      workspaces.append(ImportedSessionWorkspace(title: "Dia window \(number)", icon: "\(min(number, 50)).circle.fill", tabs: pages))
    }
    return ImportedSidebar(workspaces: workspaces, favorites: favorites)
  }
}
