import Foundation
import SQLite3

/// Builds a synthetic SigmaOS store in a temporary directory with the physical layout Core Data creates for
/// SigmaOS's model: `Z<ENTITY>` tables with `Z_PK`/`Z_ENT`/`Z_OPT`, foreign keys as integer columns, `Z_FOK_*` ordering
/// columns, the `Z_3TAGS` join table, `Z_PRIMARYKEY` and `Z_METADATA`. Column names and types are copied from a real
/// store's `PRAGMA table_info`. Uses the SQLite C API directly so the tests don't need GRDB.
final class LegacyStoreFixture {
  enum Value: ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral {
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
    case null

    init(integerLiteral value: Int64) { self = .int(value) }
    init(stringLiteral value: String) { self = .text(value) }
    init(floatLiteral value: Double) { self = .double(value) }
    init(booleanLiteral value: Bool) { self = .int(value ? 1 : 0) }
    init(nilLiteral: ()) { self = .null }

    static func uuid(_ uuid: UUID) -> Value {
      .blob(withUnsafeBytes(of: uuid.uuid) { Data($0) })
    }

    static func date(_ date: Date) -> Value {
      .double(date.timeIntervalSinceReferenceDate)
    }

    static func json(_ strings: [String]) -> Value {
      .blob(try! JSONEncoder().encode(strings))
    }
  }

  /// Entity numbers as Core Data assigns them (alphabetical, 1-based).
  static let entityNumbers: [String: Int64] = [
    "BrowserHistoryTab": 1, "CreditCard": 2, "HistoryItem": 3, "HistoryVisit": 4, "NudgeDismissEvent": 5,
    "PagePreference": 6, "SharedPage": 7, "Tab": 8, "Tag": 9, "Todo": 10, "UserData": 11, "Workspace": 12,
  ]

  static let entityTables: [String: String] = [
    "ZUSERDATA": "UserData", "ZWORKSPACE": "Workspace", "ZTAB": "Tab", "ZHISTORYITEM": "HistoryItem",
    "ZHISTORYVISIT": "HistoryVisit", "ZTAG": "Tag", "ZPAGEPREFERENCE": "PagePreference",
  ]

  private static let entityPrefix: [(String, String)] = [("Z_PK", "INTEGER PRIMARY KEY"), ("Z_ENT", "INTEGER"), ("Z_OPT", "INTEGER")]

  /// Table → columns, in the on-disk order of a real store.
  static let tables: [(String, [(String, String)])] = [
    ("Z_PRIMARYKEY", [("Z_ENT", "INTEGER PRIMARY KEY"), ("Z_NAME", "VARCHAR"), ("Z_SUPER", "INTEGER"), ("Z_MAX", "INTEGER")]),
    ("Z_METADATA", [("Z_VERSION", "INTEGER PRIMARY KEY"), ("Z_UUID", "VARCHAR(255)"), ("Z_PLIST", "BLOB")]),
    ("ZUSERDATA", entityPrefix + [
      ("ZCURRENTWORKSPACE", "INTEGER"), ("ZUSERID", "BLOB"), ("ZPINNEDEXTENSIONSDATA", "BLOB"), ("ZLASTSYNC", "TIMESTAMP"),
      ("ZACTIVEEXTENSIONSDATA", "BLOB"), ("ZDEFAULTPAGEPREFERENCE", "INTEGER"), ("ZCOMPLETEDWELCOME", "INTEGER"),
      ("ZREMAPPEDCOMMANDSDATA", "BLOB"), ("ZENABLENUDGES", "INTEGER"),
    ]),
    ("ZWORKSPACE", entityPrefix + [
      ("ZISPRIVATE", "INTEGER"), ("ZSEPARATECOOKIES", "INTEGER"), ("ZSHOWBADGE", "INTEGER"), ("ZCURRENTIN", "INTEGER"),
      ("ZPRIMARYTAB", "INTEGER"), ("ZSECONDARYTAB", "INTEGER"), ("ZUSERDATA", "INTEGER"), ("Z_FOK_USERDATA", "INTEGER"),
      ("ZICON", "VARCHAR"), ("ZTITLE", "VARCHAR"), ("ZID", "BLOB"), ("ZACTIVEEXTENSIONSDATA", "BLOB"),
      ("ZSHAREDAUTHTOKEN", "VARCHAR"), ("ZPINNEDEXTENSIONSDATA", "BLOB"), ("ZICONURL", "VARCHAR"),
      ("ZARCHIVEDUSERDATA", "INTEGER"), ("ZARCHIVEDTIMESTAMP", "TIMESTAMP"), ("ZAUTOCLOSING", "INTEGER"),
    ]),
    ("ZTAB", entityPrefix + [
      ("ZDISPLAYINSIDEVIEW", "INTEGER"), ("ZISAPPLET", "INTEGER"), ("ZPARENT", "INTEGER"), ("ZPRIMARYIN", "INTEGER"),
      ("ZSECONDARYIN", "INTEGER"), ("ZWORKSPACE", "INTEGER"), ("Z_FOK_WORKSPACE", "INTEGER"), ("ZSNOOZEDATE", "TIMESTAMP"),
      ("ZOVERRIDDENTITLE", "VARCHAR"), ("ZTITLE", "VARCHAR"), ("ZFAVICON", "VARCHAR"), ("ZID", "BLOB"), ("ZURL", "VARCHAR"),
      ("ZHISTORYVISIT", "INTEGER"), ("ZLOCKEDURL", "VARCHAR"), ("ZISSHARED", "INTEGER"), ("ZSENDERID", "BLOB"),
      ("ZRECEIVETIME", "TIMESTAMP"), ("ZLOCKED", "INTEGER"), ("ZCOLLAPSECHILDREN", "INTEGER"), ("ZREPORTDATA", "BLOB"),
    ]),
    ("ZHISTORYITEM", entityPrefix + [
      ("ZUSERDATA", "INTEGER"), ("ZVISITCOUNTSCORE", "FLOAT"), ("ZOVERRIDDENTITLE", "VARCHAR"), ("ZFAVICON", "VARCHAR"),
      ("ZID", "BLOB"), ("ZURL", "VARCHAR"),
    ]),
    ("ZHISTORYVISIT", entityPrefix + [
      ("ZHISTORYITEM", "INTEGER"), ("ZTAB", "INTEGER"), ("ZWORKSPACE", "INTEGER"), ("Z_FOK_HISTORYITEM", "INTEGER"),
      ("ZSCORE", "FLOAT"), ("ZVISITTIME", "TIMESTAMP"), ("ZTITLE", "VARCHAR"),
    ]),
    ("ZTAG", entityPrefix + [
      ("ZUSERDATA", "INTEGER"), ("Z_FOK_USERDATA", "INTEGER"), ("ZCOLOR", "VARCHAR"), ("ZNAME", "VARCHAR"), ("ZID", "BLOB"),
    ]),
    ("Z_3TAGS", [("Z_3HISTORYITEMS", "INTEGER"), ("Z_9TAGS", "INTEGER"), ("Z_FOK_9TAGS", "INTEGER")]),
    ("ZPAGEPREFERENCE", entityPrefix + [
      ("ZENABLEADBLOCKER", "INTEGER"), ("ZENABLEAUTOPLAY", "INTEGER"), ("ZENABLECAMERA", "INTEGER"),
      ("ZENABLECONTENTBLOCKERS", "INTEGER"), ("ZENABLELOCATION", "INTEGER"), ("ZENABLEMICROPHONE", "INTEGER"),
      ("ZENABLENOTIFICATIONS", "INTEGER"), ("ZENABLEPOPOUTS", "INTEGER"), ("ZUSERDATA", "INTEGER"),
      ("ZUSERDATAFORDEFAULT", "INTEGER"), ("ZZOOMLEVEL", "FLOAT"), ("ZHOST", "VARCHAR"), ("ZOPENIN", "VARCHAR"),
      ("ZUSERAGENT", "VARCHAR"), ("ZID", "BLOB"),
    ]),
  ]

  struct SQLiteError: Error, CustomStringConvertible {
    var description: String
  }

  let directory: URL
  let storeURL: URL
  private var db: OpaquePointer?
  private var columnsByTable: [String: Set<String>] = [:]

  /// - Parameters:
  ///   - omitTables: Tables not to create (simulating an older or damaged store).
  ///   - omitColumns: Columns not to create per table (simulating older model versions).
  ///   - storeUUID: Written to `Z_METADATA` (column and plist), nil to leave it empty.
  ///   - walMode: Use WAL journaling with auto-checkpoints off, so data stays in `-wal` while open.
  init(
    omitTables: Set<String> = [],
    omitColumns: [String: Set<String>] = [:],
    storeUUID: String? = "11111111-2222-3333-4444-555555555555",
    walMode: Bool = false
  ) throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("LegacyStoreFixture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    storeURL = directory.appendingPathComponent("Model.sqlite")
    guard sqlite3_open(storeURL.path, &db) == SQLITE_OK else { throw SQLiteError(description: "open failed") }
    if walMode {
      try execute("PRAGMA journal_mode = WAL")
      try execute("PRAGMA wal_autocheckpoint = 0")
    }
    for (table, columns) in Self.tables where !omitTables.contains(table) {
      let kept = columns.filter { !(omitColumns[table]?.contains($0.0) ?? false) }
      columnsByTable[table] = Set(kept.map(\.0))
      try execute("CREATE TABLE \(table) (\(kept.map { "\($0.0) \($0.1)" }.joined(separator: ", ")))")
    }
    if columnsByTable["Z_PRIMARYKEY"] != nil {
      for (name, number) in Self.entityNumbers {
        try insert("Z_PRIMARYKEY", ["Z_ENT": .int(number), "Z_NAME": .text(name), "Z_SUPER": 0, "Z_MAX": 0])
      }
    }
    if columnsByTable["Z_METADATA"] != nil {
      var plist: [String: Any] = ["NSStoreType": "SQLite"]
      if let storeUUID { plist["NSStoreUUID"] = storeUUID }
      let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
      try insert("Z_METADATA", ["Z_VERSION": 1, "Z_UUID": storeUUID.map { .text($0) } ?? .null, "Z_PLIST": .blob(data)])
    }
  }

  deinit {
    close()
    try? FileManager.default.removeItem(at: directory)
  }

  func close() {
    if let db { sqlite3_close_v2(db) }
    db = nil
  }

  func execute(_ sql: String) throws {
    var message: UnsafeMutablePointer<CChar>?
    guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
      let text = message.map { String(cString: $0) } ?? "unknown"
      sqlite3_free(message)
      throw SQLiteError(description: "\(text) in \(sql)")
    }
  }

  /// Inserts a row. Values for columns the table doesn't have are dropped (so tests can describe
  /// full rows even for "older" schemas); `Z_ENT`/`Z_OPT` are filled in for entity tables.
  func insert(_ table: String, _ values: [String: Value]) throws {
    guard let columns = columnsByTable[table] else { return }
    var row = values.filter { columns.contains($0.key) }
    if let entity = Self.entityTables[table], let number = Self.entityNumbers[entity] {
      if columns.contains("Z_ENT"), row["Z_ENT"] == nil { row["Z_ENT"] = .int(number) }
      if columns.contains("Z_OPT"), row["Z_OPT"] == nil { row["Z_OPT"] = 1 }
    }
    let names = row.keys.sorted()
    let sql = "INSERT INTO \(table) (\(names.joined(separator: ", "))) VALUES (\(names.map { _ in "?" }.joined(separator: ", ")))"
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
      throw SQLiteError(description: String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, name) in names.enumerated() {
      let position = Int32(index + 1)
      switch row[name]! {
      case .int(let value): sqlite3_bind_int64(statement, position, value)
      case .double(let value): sqlite3_bind_double(statement, position, value)
      case .text(let value): sqlite3_bind_text(statement, position, value, -1, transient)
      case .blob(let data): _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, position, $0.baseAddress, Int32(data.count), transient) }
      case .null: sqlite3_bind_null(statement, position)
      }
    }
    guard sqlite3_step(statement) == SQLITE_DONE else {
      throw SQLiteError(description: String(cString: sqlite3_errmsg(db)))
    }
  }

  // MARK: Convenience rows

  func addUser(pk: Int64, userID: UUID?, currentWorkspace: Int64? = nil, defaultPreference: Int64? = nil, extra: [String: Value] = [:]) throws {
    var values: [String: Value] = ["Z_PK": .int(pk)]
    if let userID { values["ZUSERID"] = .uuid(userID) }
    if let currentWorkspace { values["ZCURRENTWORKSPACE"] = .int(currentWorkspace) }
    if let defaultPreference { values["ZDEFAULTPAGEPREFERENCE"] = .int(defaultPreference) }
    try insert("ZUSERDATA", values.merging(extra) { $1 })
  }

  func addWorkspace(
    pk: Int64, id: UUID?, title: String?, user: Int64? = nil, order: Int64? = nil, archivedUser: Int64? = nil,
    archivedAt: Date? = nil, primaryTab: Int64? = nil, secondaryTab: Int64? = nil, extra: [String: Value] = [:]
  ) throws {
    var values: [String: Value] = ["Z_PK": .int(pk), "ZISPRIVATE": 0, "ZSEPARATECOOKIES": 0]
    if let id { values["ZID"] = .uuid(id) }
    if let title { values["ZTITLE"] = .text(title) }
    if let user { values["ZUSERDATA"] = .int(user) }
    if let order { values["Z_FOK_USERDATA"] = .int(order) }
    if let archivedUser { values["ZARCHIVEDUSERDATA"] = .int(archivedUser) }
    if let archivedAt { values["ZARCHIVEDTIMESTAMP"] = .date(archivedAt) }
    if let primaryTab { values["ZPRIMARYTAB"] = .int(primaryTab) }
    if let secondaryTab { values["ZSECONDARYTAB"] = .int(secondaryTab) }
    try insert("ZWORKSPACE", values.merging(extra) { $1 })
  }

  func addTab(pk: Int64, id: UUID?, workspace: Int64?, order: Int64, url: String?, parent: Int64? = nil, extra: [String: Value] = [:]) throws {
    var values: [String: Value] = ["Z_PK": .int(pk), "Z_FOK_WORKSPACE": .int(order), "ZISSHARED": 0]
    if let id { values["ZID"] = .uuid(id) }
    if let workspace { values["ZWORKSPACE"] = .int(workspace) }
    if let url { values["ZURL"] = .text(url) }
    if let parent { values["ZPARENT"] = .int(parent) }
    try insert("ZTAB", values.merging(extra) { $1 })
  }

  func addHistoryItem(pk: Int64, id: UUID?, user: Int64?, url: String?, score: Double = 0, extra: [String: Value] = [:]) throws {
    var values: [String: Value] = ["Z_PK": .int(pk), "ZVISITCOUNTSCORE": .double(score)]
    if let id { values["ZID"] = .uuid(id) }
    if let user { values["ZUSERDATA"] = .int(user) }
    if let url { values["ZURL"] = .text(url) }
    try insert("ZHISTORYITEM", values.merging(extra) { $1 })
  }

  func addVisit(pk: Int64, item: Int64, order: Int64, time: Date?, title: String? = nil, score: Double = 100) throws {
    var values: [String: Value] = ["Z_PK": .int(pk), "ZHISTORYITEM": .int(item), "Z_FOK_HISTORYITEM": .int(order), "ZSCORE": .double(score)]
    if let time { values["ZVISITTIME"] = .date(time) }
    if let title { values["ZTITLE"] = .text(title) }
    try insert("ZHISTORYVISIT", values)
  }
}
