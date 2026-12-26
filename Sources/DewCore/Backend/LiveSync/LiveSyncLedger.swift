import Foundation
import GRDB
import os

/// One record's live sync state as stored (`liveRecord`): the server's row as last seen, this Mac's changes not
/// confirmed yet, the fields an open page kept, and whether the record is one this Mac couldn't make.
public struct LiveRecordRow: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "liveRecord"
  /// `LiveRecordKey.string`.
  public var key: String
  public var base: String?
  public var pending: String?
  public var held: String?
  public var unapplied: Bool
  /// What the model showed of an unapplied record before its row came (`LiveSyncState.shown`).
  public var shown: String?
}

/// Live sync's account, epoch and cursor (`liveMeta`).
public struct LiveMetaRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "liveMeta"
  public var key: String
  public var value: String?

  public init(key: String, value: String?) {
    self.key = key
    self.value = value
  }

  public static let account = "account"
  public static let epoch = "epoch"
  public static let cursor = "cursor"
  public static let joining = "joining"
  /// `LiveSyncState.resetHere` ("1") and `afterReset` (ms).
  public static let resetHere = "resetHere"
  public static let afterReset = "afterReset"
  /// `LiveSyncState.commandsJoined` ("1").
  public static let commandsJoined = "commandsJoined"
  /// `LiveSyncState.shelvesJoined` ("1").
  public static let shelvesJoined = "shelvesJoined"
  /// `LiveSyncState.webextJoined` ("1").
  public static let webextJoined = "webextJoined"
  /// `LiveSyncState.webextUnion` ("1").
  public static let webextUnion = "webextUnion"
  /// `LiveSyncState.siteSearchJoined` ("1").
  public static let siteSearchJoined = "siteSearchJoined"
  /// `LiveSyncState.wireFormat` (nil: 0).
  public static let wireFormat = "wireFormat"
  /// The workspaces another Mac turned incognito, kept here unsynced (`LiveSyncState.detached`), comma-separated.
  public static let detached = "detached"
  /// `LiveSyncState.cookiesCleared` (ms) and `cookiesLost` (a JSON list of keys).
  public static let cookiesCleared = "cookiesCleared"
  public static let cookiesLost = "cookiesLost"
  /// `LiveSyncState.historyKeys`, as JSON (nil: nothing known).
  public static let historyKeys = "historyKeys"
  /// `"<sets> <cursor>"`: how many of `AppDatabase.learnedRecordSets` the build that last moved the cursor knew, and the
  /// cursor it left. Written with the cursor, so a cursor that moved without it was moved by a build from before it.
  public static let learned = "learned"
  /// `LiveSyncState.baseUnread` ("1"): persisted so corrupt `liveRecord` rows stay fail-closed across relaunches
  /// until a complete server redownload finishes.
  public static let baseUnread = "baseUnread"
}

/// The live sync state a change batch writes, in its transaction (`ChangeBatch.live`).
public struct LiveStateWrites: Sendable, Equatable {
  /// Every row goes first (a join, another account).
  public var replaceAll = false
  /// Removes any `liveRecord` or `liveMeta` rows with NULL/non-text/malformed keys (after a successful `baseUnread` redownload).
  public var dropCorruptKeys = false
  public var rows: [LiveRecordRow] = []
  public var deleteKeys: [String] = []
  public var meta: [LiveMetaRecord] = []

  public var isEmpty: Bool { !replaceAll && !dropCorruptKeys && rows.isEmpty && deleteKeys.isEmpty && meta.isEmpty }

  public func apply(_ db: Database) throws {
    if replaceAll {
      _ = try LiveRecordRow.deleteAll(db)
      _ = try LiveMetaRecord.deleteAll(db)
    }
    if dropCorruptKeys {
      try db.execute(sql: "DELETE FROM liveRecord WHERE key IS NULL OR typeof(key) != 'text' OR key = '' OR instr(key, '/') = 0")
      try db.execute(sql: "DELETE FROM liveMeta WHERE key IS NULL OR typeof(key) != 'text' OR key = '' OR (value IS NOT NULL AND typeof(value) != 'text')")
    }
    if !deleteKeys.isEmpty {
      let stmt = try db.makeStatement(sql: "DELETE FROM liveRecord WHERE key = ?")
      for key in deleteKeys { try stmt.execute(arguments: [key]) }
    }
    if !rows.isEmpty {
      let stmt = try db.makeStatement(sql: Self.liveRecordUpsertSQL)
      for row in rows {
        try stmt.execute(arguments: [row.key, row.base, row.pending, row.held, row.unapplied, row.shown])
      }
    }
    for m in meta { try m.upsert(db) }
  }

  /// Columns written by the prepared `liveRecord` upsert. Keep in sync with `LiveRecordRow` and the `liveRecord` schema
  /// (guarded by `LiveSyncStateTests.testHandWrittenUpsertsAndCustomJSONCodecsMatchSchemasAndStructs`).
  static let liveRecordUpsertColumns = ["key", "base", "pending", "held", "unapplied", "shown"]

  private static let liveRecordUpsertSQL: String = {
    let cols = liveRecordUpsertColumns.joined(separator: ", ")
    let placeholders = Array(repeating: "?", count: liveRecordUpsertColumns.count).joined(separator: ", ")
    let updates = liveRecordUpsertColumns.filter { $0 != "key" }.map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
    return "INSERT INTO liveRecord (\(cols)) VALUES (\(placeholders)) ON CONFLICT(key) DO UPDATE SET \(updates)"
  }()
}

/// Live sync's state for the signed-in account (`LiveSyncState`), kept in memory on the main actor, where the model
/// is, and saved in the database with the change batch that follows each change (`SessionStore`'s write): a record's row
/// when its state changed, the cursor when it moved. Loaded when live sync starts; another account's state is dropped.
@MainActor
public final class LiveSyncLedger {
  public private(set) var state = LiveSyncState()
  public let accountID: UUID
  /// How many of `AppDatabase.learnedRecordSets` this build applies (fewer only in tests, as an older build).
  public let learned: Int
  private var dirty = Set<String>()
  private var replaceAll = false
  private var metaDirty = false
  private var dropCorruptKeys = false

  public init(accountID: UUID, state: LiveSyncState = LiveSyncState(), replaceAll: Bool = false,
              learned: Int = AppDatabase.learnedRecordSets.count) {
    self.accountID = accountID
    self.learned = learned
    self.state = state
    self.replaceAll = replaceAll
    metaDirty = replaceAll || state.baseUnread
  }

  /// The state saved for `accountID` (an empty one, replacing what's there, for another account's or none).
  /// `learned`: how many of `AppDatabase.learnedRecordSets` this build applies. The records of the sets the build that
  /// moved the cursor last didn't know are applied again first (`applyLearnedAgain`).
  public nonisolated static func load(accountID: UUID, from database: AppDatabase,
                                      learned: Int = AppDatabase.learnedRecordSets.count) async throws -> (state: LiveSyncState, fresh: Bool) {
    await applyLearnedAgain(accountID: accountID, in: database, learned: learned)
    return try await database.writer.read { db in
      let (meta, corruptMeta) = try Self.readMetaRows(db)
      guard meta[LiveMetaRecord.account] == accountID.uuidString else { return (LiveSyncState(), true) }
      var state = LiveSyncState()
      let rawEpoch = meta[LiveMetaRecord.epoch] ?? nil
      state.epoch = rawEpoch.flatMap { Int($0) }
      let rawCursor = meta[LiveMetaRecord.cursor] ?? nil
      state.cursor = rawCursor.flatMap { Int($0) } ?? 0
      let joining = meta[LiveMetaRecord.joining] ?? nil
      state.joining = joining != nil
      state.joinedFresh = joining == "fresh"
      state.resetHere = (meta[LiveMetaRecord.resetHere] ?? nil) == "1"
      state.afterReset = (meta[LiveMetaRecord.afterReset] ?? nil).flatMap { Double($0) }
      state.commandsJoined = (meta[LiveMetaRecord.commandsJoined] ?? nil) == "1"
      state.shelvesJoined = (meta[LiveMetaRecord.shelvesJoined] ?? nil) == "1"
      state.webextJoined = (meta[LiveMetaRecord.webextJoined] ?? nil) == "1"
      state.webextUnion = (meta[LiveMetaRecord.webextUnion] ?? nil) == "1"
      state.siteSearchJoined = (meta[LiveMetaRecord.siteSearchJoined] ?? nil) == "1"
      state.wireFormat = (meta[LiveMetaRecord.wireFormat] ?? nil).flatMap { Int($0) } ?? 0
      state.detached = Set(((meta[LiveMetaRecord.detached] ?? nil) ?? "").split(separator: ",").map(String.init))
      let decoder = JSONDecoder()
      let rawHistoryKeys = meta[LiveMetaRecord.historyKeys] ?? nil
      let historyKeys = rawHistoryKeys.flatMap { try? decoder.decode(LiveSyncState.HistoryKeys.self, from: Data($0.utf8)) }
      if let historyKeys { state.historyKeys = historyKeys }
      state.cookiesCleared = (meta[LiveMetaRecord.cookiesCleared] ?? nil).flatMap { Double($0) }
      let rawCookiesLost = meta[LiveMetaRecord.cookiesLost] ?? nil
      if let rawCookiesLost, let lost = try? decoder.decode(Set<String>.self, from: Data(rawCookiesLost.utf8)) {
        state.cookiesLost = lost
      }
      state.baseUnread = corruptMeta
        || (meta[LiveMetaRecord.baseUnread] ?? nil) == "1"
        || (rawEpoch != nil && state.epoch == nil)
        || (rawCursor != nil && Int(rawCursor!) == nil)
        || (rawHistoryKeys != nil && historyKeys == nil)
      try Self.readRecordRows(db, into: &state)
      return (state, false)
    }
  }

  /// Reads `liveMeta` rows fail-closed: non-text keys/values are skipped and flagged `corrupt = true` instead of
  /// throwing out of `LiveMetaRecord.fetchAll` and dropping the whole ledger into a fresh join.
  nonisolated static func readMetaRows(_ db: Database) throws -> (meta: [String: String?], corrupt: Bool) {
    var meta: [String: String?] = [:]
    var corrupt = false
    let cursor = try Row.fetchCursor(db, sql: "SELECT key, value FROM liveMeta")
    while let row = try cursor.next() {
      let rawKey: DatabaseValue = row["key"]
      guard !rawKey.isNull, let key = String.fromDatabaseValue(rawKey), !key.isEmpty else {
        corrupt = true
        continue
      }
      let rawValue: DatabaseValue = row["value"]
      if rawValue.isNull {
        meta[key] = nil
      } else if let text = String.fromDatabaseValue(rawValue) {
        meta[key] = text
      } else {
        corrupt = true
      }
    }
    return (meta, corrupt)
  }

  /// Reads `liveRecord` rows fail-closed: corrupt `base` or `pending` parks the key in `unapplied` without trusting
  /// `shown` and sets `state.baseUnread` (so sync redownloads before pushing); corrupt `held` parks the key in
  /// `unapplied`; unreadable `unapplied` defaults to `true`.
  nonisolated static func readRecordRows(_ db: Database, into state: inout LiveSyncState) throws {
    let decoder = JSONDecoder()
    let cursor = try Row.fetchCursor(db, sql: "SELECT key, base, pending, held, unapplied, shown FROM liveRecord")
    while let row = try cursor.next() {
      let rawKey: DatabaseValue = row["key"]
      guard !rawKey.isNull, let key = String.fromDatabaseValue(rawKey), LiveRecordKey(string: key) != nil else {
        state.baseUnread = true
        continue
      }
      var corruptBase = false
      let rawBase: DatabaseValue = row["base"]
      if !rawBase.isNull {
        if let text = String.fromDatabaseValue(rawBase),
           let base = try? decoder.decode(LiveSyncState.Base.self, from: Data(text.utf8)) {
          state.base[key] = base
        } else {
          state.unapplied.insert(key)
          state.baseUnread = true
          corruptBase = true
        }
      }
      var corruptPending = false
      let rawPending: DatabaseValue = row["pending"]
      if !rawPending.isNull {
        if let text = String.fromDatabaseValue(rawPending),
           let pending = try? decoder.decode(LiveSyncState.Pending.self, from: Data(text.utf8)) {
          state.pending[key] = pending
        } else {
          state.unapplied.insert(key)
          corruptPending = true
          if state.base[key] == nil { state.baseUnread = true }
        }
      }
      let rawHeld: DatabaseValue = row["held"]
      if !rawHeld.isNull {
        if let text = String.fromDatabaseValue(rawHeld),
           let held = try? decoder.decode(LiveFields.self, from: Data(text.utf8)) {
          state.held[key] = held
        } else {
          state.unapplied.insert(key)
        }
      }
      let rawUnapplied: DatabaseValue = row["unapplied"]
      let rawWasUnapplied: Bool
      if rawUnapplied.isNull {
        state.unapplied.insert(key)
        rawWasUnapplied = true
      } else if let flag = Bool.fromDatabaseValue(rawUnapplied) {
        if flag { state.unapplied.insert(key) }
        rawWasUnapplied = flag
      } else {
        state.unapplied.insert(key)
        rawWasUnapplied = true
      }
      let rawShown: DatabaseValue = row["shown"]
      let parsedShown: LiveFields? = {
        guard !rawShown.isNull, let text = String.fromDatabaseValue(rawShown) else { return nil }
        return try? decoder.decode(LiveFields.self, from: Data(text.utf8))
      }()
      if corruptBase {
        // Do not trust `shown` from a row whose `base` failed to decode.
      } else if corruptPending {
        if rawWasUnapplied {
          // Already unapplied: keep its persisted `shown` (or nil) so stale local data never overwrites remote `base`.
          if let parsedShown { state.shown[key] = parsedShown }
        } else if let base = state.base[key], !base.isDeleted {
          // Was applied with corrupt `pending`: seed `shown` from `base.fields` merged with `held` so genuine local
          // edits still re-note against `base` while held open-tab fields aren't pushed over remote.
          var seeded = base.fields
          if let held = state.held[key] {
            for (field, value) in held { seeded[field] = value }
          }
          state.shown[key] = seeded
        }
      } else if let parsedShown {
        state.shown[key] = parsedShown
      }
    }
  }

  /// Before the state is read, so its rows come back unapplied: an older build ran on this data since this one did
  /// (another copy opened for a while) and took in rows of what it didn't know, and left them marked applied. The
  /// migrations that apply them for an update ran before it did, and don't run again. This build's stamp is written
  /// when there's none, or with what it applied again; a newer build's stays (an older one opened without syncing took
  /// nothing in), and `takeWrites` writes this build's once the cursor moves.
  /// Its own write: when it fails (a full disk), it's logged and the state loads as it is, the stamp unchanged, so the
  /// next launch tries again. Never a failed load, which starts live sync over (a join: what wasn't sent yet is lost).
  nonisolated static func applyLearnedAgain(accountID: UUID, in database: AppDatabase, learned: Int) async {
    do {
      try await database.writer.write { db in
        let (meta, _) = try Self.readMetaRows(db)
        guard meta[LiveMetaRecord.account] == accountID.uuidString else { return }
        let cursor = (meta[LiveMetaRecord.cursor] ?? nil).flatMap { Int($0) } ?? 0
        let stored = meta[LiveMetaRecord.learned] ?? nil
        if let from = learnedSince(stored, cursor: cursor) {
          guard from < learned else { return }
          for keys in AppDatabase.learnedRecordSets[from..<learned] { try AppDatabase.applyLearnedRecords(db, keys: keys) }
        }
        try LiveMetaRecord(key: LiveMetaRecord.learned, value: "\(learned) \(cursor)").upsert(db)
      }
    } catch {
      Logger(subsystem: "com.dewbrowser.macos", category: "live-sync")
        .error("applying again what an older build took in failed (next launch tries again): \(String(describing: error), privacy: .public)")
    }
  }

  /// The first of `AppDatabase.learnedRecordSets` the build that moved the cursor last didn't know, from its stamp
  /// (`LiveMetaRecord.learned`): 0 when the cursor moved since it (a build from before the stamp: it may know none of
  /// them, so all are applied again; the server's copy of a record this Mac's build didn't apply is the one to take).
  /// Nil without a stamp: the first launch of a build that writes it, after builds that knew what they took in.
  nonisolated static func learnedSince(_ stamp: String?, cursor: Int) -> Int? {
    guard let stamp else { return nil }
    let parts = stamp.split(separator: " ").compactMap { Int($0) }
    guard parts.count == 2, parts[1] == cursor else { return 0 }
    return parts[0]
  }

  /// Changes the state; `body` must return every key whose `base`, `pending`, `held`, `unapplied`, or `shown` changed
  /// (`mutate` does not diff `unapplied` or `shown` automatically; meta fields like `epoch` and `cursor` are compared).
  @discardableResult
  public func mutate<T>(_ body: (inout LiveSyncState) -> (keys: Set<String>, result: T)) -> T {
    let epoch = state.epoch, cursor = state.cursor, joining = (state.joining, state.joinedFresh), detached = state.detached
    let reset = (state.resetHere, state.afterReset), joined = (state.commandsJoined, state.shelvesJoined, state.webextJoined, state.webextUnion, state.siteSearchJoined)
    let historyKeys = state.historyKeys, wireFormat = state.wireFormat, cookies = (state.cookiesCleared, state.cookiesLost)
    let baseUnread = state.baseUnread
    let (keys, result) = body(&state)
    dirty.formUnion(keys)
    if baseUnread && !state.baseUnread { dropCorruptKeys = true }
    if state.epoch != epoch || state.cursor != cursor || (state.joining, state.joinedFresh) != joining || state.detached != detached
      || state.resetHere != reset.0 || state.afterReset != reset.1 || (state.commandsJoined, state.shelvesJoined, state.webextJoined, state.webextUnion, state.siteSearchJoined) != joined
      || state.historyKeys != historyKeys || state.wireFormat != wireFormat || state.cookiesCleared != cookies.0 || state.cookiesLost != cookies.1
      || state.baseUnread != baseUnread {
      metaDirty = true
    }
    return result
  }

  public func mutate(_ body: (inout LiveSyncState) -> Set<String>) {
    mutate { state -> (keys: Set<String>, result: Void) in (body(&state), ()) }
  }

  /// Starts over from `state` (a join): every row is written again.
  public func replace(with state: LiveSyncState) {
    self.state = state
    replaceAll = true
    metaDirty = true
    dirty = Set(state.base.keys).union(state.pending.keys).union(state.held.keys).union(state.unapplied)
  }

  public var hasWrites: Bool { replaceAll || metaDirty || dropCorruptKeys || !dirty.isEmpty }

  /// `writes` (from `takeWrites`) weren't saved: their rows and meta are written again with the next batch, as the state
  /// is then.
  public func markUnsaved(_ writes: LiveStateWrites) {
    if writes.replaceAll {
      replaceAll = true
      dirty.formUnion(Set(state.base.keys).union(state.pending.keys).union(state.held.keys).union(state.unapplied))
    }
    if writes.dropCorruptKeys { dropCorruptKeys = true }
    dirty.formUnion(writes.rows.map(\.key))
    dirty.formUnion(writes.deleteKeys)
    if writes.replaceAll || !writes.meta.isEmpty { metaDirty = true }
  }

  /// What changed since the last call, as rows.
  public func takeWrites() -> LiveStateWrites? {
    guard hasWrites else { return nil }
    var writes = LiveStateWrites()
    writes.replaceAll = replaceAll
    writes.dropCorruptKeys = dropCorruptKeys
    var jsonWriter = LiveLedgerJSON()
    writes.rows.reserveCapacity(dirty.count)
    for key in dirty.sorted() {
      let base = state.base[key], pending = state.pending[key], held = state.held[key], unapplied = state.unapplied.contains(key)
      if base == nil && pending == nil && held == nil && !unapplied {
        if !replaceAll { writes.deleteKeys.append(key) }
      } else {
        writes.rows.append(LiveRecordRow(key: key,
                                         base: base.flatMap { jsonWriter.encode($0) },
                                         pending: pending.flatMap { jsonWriter.encode($0) },
                                         held: held.flatMap { jsonWriter.encode($0) },
                                         unapplied: unapplied,
                                         shown: state.shown[key].flatMap { jsonWriter.encode($0) }))
      }
    }
    if metaDirty {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      func json<T: Encodable>(_ value: T?) -> String? { value.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } }
      writes.meta = [LiveMetaRecord(key: LiveMetaRecord.account, value: accountID.uuidString),
                     LiveMetaRecord(key: LiveMetaRecord.epoch, value: state.epoch.map(String.init)),
                     LiveMetaRecord(key: LiveMetaRecord.cursor, value: String(state.cursor)),
                     LiveMetaRecord(key: LiveMetaRecord.joining, value: state.joining ? (state.joinedFresh ? "fresh" : "yes") : nil),
                     LiveMetaRecord(key: LiveMetaRecord.detached, value: state.detached.isEmpty ? nil : state.detached.sorted().joined(separator: ",")),
                     LiveMetaRecord(key: LiveMetaRecord.resetHere, value: state.resetHere ? "1" : nil),
                     LiveMetaRecord(key: LiveMetaRecord.afterReset, value: state.afterReset.map { String(Int($0)) }),
                     LiveMetaRecord(key: LiveMetaRecord.commandsJoined, value: state.commandsJoined ? "1" : nil),
                     LiveMetaRecord(key: LiveMetaRecord.shelvesJoined, value: state.shelvesJoined ? "1" : nil),
                     LiveMetaRecord(key: LiveMetaRecord.webextJoined, value: state.webextJoined ? "1" : nil),
                     LiveMetaRecord(key: LiveMetaRecord.webextUnion, value: state.webextUnion ? "1" : nil),
                     LiveMetaRecord(key: LiveMetaRecord.siteSearchJoined, value: state.siteSearchJoined ? "1" : nil),
                     LiveMetaRecord(key: LiveMetaRecord.wireFormat, value: state.wireFormat == 0 ? nil : String(state.wireFormat)),
                     LiveMetaRecord(key: LiveMetaRecord.cookiesCleared, value: state.cookiesCleared.map { String(Int($0)) }),
                     LiveMetaRecord(key: LiveMetaRecord.cookiesLost, value: state.cookiesLost.isEmpty ? nil : json(state.cookiesLost.sorted())),
                     LiveMetaRecord(key: LiveMetaRecord.historyKeys,
                                    value: state.historyKeys == LiveSyncState.HistoryKeys() ? nil : json(state.historyKeys)),
                     LiveMetaRecord(key: LiveMetaRecord.learned, value: "\(learned) \(state.cursor)"),
                     LiveMetaRecord(key: LiveMetaRecord.baseUnread, value: state.baseUnread ? "1" : nil)]
    }
    dirty.removeAll()
    replaceAll = false
    metaDirty = false
    dropCorruptKeys = false
    return writes
  }
}

/// Direct sorted-key JSON encoder for `liveRecord` columns, avoiding per-row `JSONEncoder` overhead on large syncs.
/// When adding a stored property to `LiveSyncState.Base`, `Pending`, or `PendingField`, update this encoder too
/// (guarded by `LiveSyncStateTests.testHandWrittenUpsertsAndCustomJSONCodecsMatchSchemasAndStructs`).
struct LiveLedgerJSON {
  private var buf: [UInt8] = []

  mutating func encode(_ base: LiveSyncState.Base) -> String? {
    buf.removeAll(keepingCapacity: true)
    buf.append(0x7B) // {
    var first = true
    if let deletedAt = base.deletedAt {
      appendKey("deletedAt", first: &first)
      guard appendDouble(deletedAt) else { return nil }
    }
    appendKey("device", first: &first)
    appendString(base.device)
    appendKey("fields", first: &first)
    guard appendFields(base.fields) else { return nil }
    appendKey("times", first: &first)
    buf.append(0x7B)
    var tFirst = true
    for (k, v) in base.times.sorted(by: { $0.key < $1.key }) {
      appendKey(k, first: &tFirst)
      guard appendDouble(v) else { return nil }
    }
    buf.append(0x7D)
    buf.append(0x7D) // }
    return String(decoding: buf, as: UTF8.self)
  }

  mutating func encode(_ pending: LiveSyncState.Pending) -> String? {
    buf.removeAll(keepingCapacity: true)
    buf.append(0x7B)
    var first = true
    if let base = pending.base {
      appendKey("base", first: &first)
      guard appendDouble(base) else { return nil }
    }
    if let cleared = pending.cleared {
      appendKey("cleared", first: &first)
      appendBool(cleared)
    }
    appendKey("create", first: &first)
    appendBool(pending.create)
    if let delete = pending.delete {
      appendKey("delete", first: &first)
      guard appendDouble(delete) else { return nil }
    }
    if let deleteSent = pending.deleteSent {
      appendKey("deleteSent", first: &first)
      appendBool(deleteSent)
    }
    appendKey("fields", first: &first)
    buf.append(0x7B)
    var fFirst = true
    for (k, pf) in pending.fields.sorted(by: { $0.key < $1.key }) {
      appendKey(k, first: &fFirst)
      buf.append(0x7B)
      var pfFirst = true
      if let sent = pf.sent {
        appendKey("sent", first: &pfFirst)
        appendBool(sent)
      }
      appendKey("time", first: &pfFirst)
      guard appendDouble(pf.time) else { return nil }
      appendKey("value", first: &pfFirst)
      guard appendValue(pf.value) else { return nil }
      buf.append(0x7D)
    }
    buf.append(0x7D)
    if let resealing = pending.resealing {
      appendKey("resealing", first: &first)
      buf.append(0x5B) // [
      var rFirst = true
      for item in resealing.sorted() {
        if !rFirst { buf.append(0x2C) }
        rFirst = false
        appendString(item)
      }
      buf.append(0x5D) // ]
    }
    if let restore = pending.restore {
      appendKey("restore", first: &first)
      appendBool(restore)
    }
    buf.append(0x7D)
    return String(decoding: buf, as: UTF8.self)
  }

  mutating func encode(_ fields: LiveFields) -> String? {
    buf.removeAll(keepingCapacity: true)
    guard appendFields(fields) else { return nil }
    return String(decoding: buf, as: UTF8.self)
  }

  private mutating func appendFields(_ fields: LiveFields) -> Bool {
    buf.append(0x7B)
    var first = true
    for (k, v) in fields.sorted(by: { $0.key < $1.key }) {
      appendKey(k, first: &first)
      guard appendValue(v) else { return false }
    }
    buf.append(0x7D)
    return true
  }

  private mutating func appendValue(_ value: LiveValue) -> Bool {
    switch value {
    case .null:
      buf.append(contentsOf: [0x6E, 0x75, 0x6C, 0x6C]) // null
      return true
    case .bool(let b):
      appendBool(b)
      return true
    case .number(let n):
      return appendDouble(n)
    case .string(let s):
      appendString(s)
      return true
    case .array(let array):
      buf.append(0x5B)
      for i in array.indices {
        if i > 0 { buf.append(0x2C) }
        guard appendValue(array[i]) else { return false }
      }
      buf.append(0x5D)
      return true
    case .object(let dict):
      return appendFields(dict)
    }
  }

  private mutating func appendKey(_ key: String, first: inout Bool) {
    if !first { buf.append(0x2C) } // ,
    first = false
    appendString(key)
    buf.append(0x3A) // :
  }

  private mutating func appendBool(_ value: Bool) {
    if value {
      buf.append(contentsOf: [0x74, 0x72, 0x75, 0x65]) // true
    } else {
      buf.append(contentsOf: [0x66, 0x61, 0x6C, 0x73, 0x65]) // false
    }
  }

  private mutating func appendDouble(_ value: Double) -> Bool {
    guard value.isFinite else { return false }
    if value.rounded(.towardZero) == value, value >= -9_007_199_254_740_992, value <= 9_007_199_254_740_992 {
      let intVal = Int64(value)
      if intVal == 0 {
        buf.append(0x30)
      } else {
        buf.append(contentsOf: String(intVal).utf8)
      }
    } else {
      buf.append(contentsOf: String(value).utf8)
    }
    return true
  }

  private static let hex: [UInt8] = Array("0123456789abcdef".utf8)

  private mutating func appendString(_ s: String) {
    buf.append(0x22) // "
    let bytes = Array(s.utf8)
    var chunkStart = 0
    for i in bytes.indices {
      let b = bytes[i]
      if b == 0x22 || b == 0x5C || b < 0x20 {
        if i > chunkStart { buf.append(contentsOf: bytes[chunkStart..<i]) }
        buf.append(0x5C) // \
        switch b {
        case 0x22: buf.append(0x22)
        case 0x5C: buf.append(0x5C)
        case 0x08: buf.append(0x62) // b
        case 0x0C: buf.append(0x66) // f
        case 0x0A: buf.append(0x6E) // n
        case 0x0D: buf.append(0x72) // r
        case 0x09: buf.append(0x74) // t
        default:
          buf.append(contentsOf: [0x75, 0x30, 0x30, Self.hex[Int(b >> 4)], Self.hex[Int(b & 0x0F)]])
        }
        chunkStart = i + 1
      }
    }
    if chunkStart < bytes.count { buf.append(contentsOf: bytes[chunkStart..<bytes.count]) }
    buf.append(0x22) // "
  }
}
