import Foundation
import GRDB

/// Records a visit: find-or-create the item for the URL (unique index),
/// add a visit (score 100) and accumulate `visitCountScore`. (A tagged item's overridden title went back to the tab; a
/// page's own title now comes from its shelf row, `ShelfItem.keepsTitle`.)
public struct AddToHistoryUseCase: Sendable {
  public static let visitScore: Double = 100

  public struct Request: Sendable {
    public var url: URL
    public var title: String
    public var favicon: URL?
    public var visitTime: Date
    public var workspaceId: UUID?
    public var tabId: UUID?
    public init(url: URL, title: String, favicon: URL? = nil, visitTime: Date = Date(), workspaceId: UUID? = nil, tabId: UUID? = nil) {
      self.url = url; self.title = title; self.favicon = favicon; self.visitTime = visitTime
      self.workspaceId = workspaceId; self.tabId = tabId
    }
  }

  public struct Result: Sendable, Equatable {
    public var item: HistoryItemRecord
    public var visit: HistoryVisitRecord
  }

  public init() {}

  /// Runs inside a write transaction.
  public func execute(_ request: Request, in db: Database) throws -> Result {
    let urlString = request.url.absoluteString
    var item = try HistoryItemRecord.filter(Column("url") == urlString).fetchOne(db)
      ?? HistoryItemRecord(id: nil, url: urlString, title: nil, overriddenTitle: nil, faviconURL: nil, visitCountScore: 0, visitCount: 0, lastVisitAt: nil)

    item.faviconURL = request.favicon?.absoluteString ?? item.faviconURL
    if !request.title.isEmpty { item.title = request.title }
    item.visitCountScore += Self.visitScore
    item.visitCount += 1
    item.lastVisitAt = max(item.lastVisitAt ?? .distantPast, request.visitTime)
    item.ensureHost()
    try item.save(db)

    var visit = HistoryVisitRecord(id: nil, itemId: item.id!, visitedAt: request.visitTime, title: request.title,
                                   score: Self.visitScore, workspaceId: request.workspaceId?.uuidString, tabId: request.tabId?.uuidString)
    try visit.insert(db)
    return Result(item: item, visit: visit)
  }
}

/// History persistence. Off-main.
public actor HistoryStore {
  let database: AppDatabase
  private let useCase = AddToHistoryUseCase()

  public init(database: AppDatabase) { self.database = database }

  /// Counts pages leaving the store (a removal, a clear, another Mac's clear): once as each starts and again once its
  /// write is done, so a snapshot read while one is under way (still holding the pages) never carries the count of one
  /// read after (`HistoryIndexSnapshot.storeRemovals`). An index that keeps what it indexed can tell its pages may be
  /// gone.
  public private(set) var removals = 0

  /// What Hindsight kept of the pages read: history's clears and removals take it too, on this
  /// Mac and when another Mac's clear arrives. Set before the backend starts, while the store is still opening off the
  /// main thread: a clear that comes in meanwhile waits for it rather than missing it.
  public nonisolated let hindsightLink = HindsightLink()
  public nonisolated func setHindsight(_ store: HindsightStore?) { hindsightLink.set(store) }
  private var hindsight: HindsightStore? { get async { await hindsightLink.store } }

  /// URLs that are never recorded (internal pages).
  public static func shouldRecord(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return ["http", "https", "file"].contains(scheme)
  }

  @discardableResult
  public func recordVisit(_ request: AddToHistoryUseCase.Request) throws -> AddToHistoryUseCase.Result? {
    guard Self.shouldRecord(request.url) else { return nil }
    return try database.writer.write { db in try useCase.execute(request, in: db) }
  }

  /// Updates the recorded title of a specific visit whose title arrived after the visit was recorded (single-page apps
  /// like Slack update `document.title` after `pushState` or initial `load`). Updates `historyItem.title` only when
  /// `visitID` is still that item's latest visit so a late title from one tab cannot overwrite a newer visit from another.
  /// Returns true if `historyItem.title` changed (so `HistoryIndex` needs updating).
  @discardableResult
  public func updateTitle(_ title: String, forVisitID visitID: Int64, url: URL) throws -> Bool {
    guard !title.isEmpty, Self.shouldRecord(url) else { return false }
    return try database.writer.write { db in
      guard var visit = try HistoryVisitRecord.filter(Column("id") == visitID).fetchOne(db),
            var item = try HistoryItemRecord.filter(Column("id") == visit.itemId).fetchOne(db),
            item.url == url.absoluteString else { return false }
      if visit.title != title {
        visit.title = title
        try visit.update(db)
      }
      let latestID = try Int64.fetchOne(
        db,
        sql: "SELECT id FROM historyVisit WHERE itemId = ? ORDER BY visitedAt DESC, id DESC LIMIT 1",
        arguments: [visit.itemId]
      )
      guard latestID == visitID, item.title != title else { return false }
      item.title = title
      item.ensureHost()
      try item.update(db)
      return true
    }
  }

  public func itemCount() throws -> Int {
    try database.writer.read { db in try HistoryItemRecord.fetchCount(db) }
  }

  public func visitCount() throws -> Int {
    try database.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
  }

  static let visitedHostSQL = """
    SELECT historyItem.url FROM historyItem
    WHERE historyItem.host = ?
      AND EXISTS (SELECT 1 FROM historyVisit WHERE historyVisit.itemId = historyItem.id AND historyVisit.visitedAt < ?)
    """

  static let visitedHostNullFallbackSQL = """
    SELECT historyItem.url FROM historyItem
    WHERE historyItem.host IS NULL
      AND EXISTS (SELECT 1 FROM historyVisit WHERE historyVisit.itemId = historyItem.id AND historyVisit.visitedAt < ?)
    """

  /// Whether a page on `host` (with or without `www.`, over http or https, on any port) was visited before `date`: Dew Agent's
  /// site card draws a favicon only for a site the person knew before the chat. A look-alike
  /// (`githubb.com`, `github.com.evil.io`, `github.com:x@evil.io`) isn't the host.
  public func visitedHost(_ host: String, before date: Date) throws -> Bool {
    guard !host.isEmpty, !host.contains(":") else { return false }
    let key = Self.normalizedVisitedHostKey(host)
    guard !key.isEmpty else { return false }
    return try database.writer.read { db in
      let urls = try String.fetchCursor(db, sql: Self.visitedHostSQL, arguments: [key, date])
      while let url = try urls.next() {
        if Self.matchesVisitedHost(url, key: key) { return true }
      }
      // Rows written by an older build (or raw SQL) with `host IS NULL`: O(log N) empty lookup when none exist.
      let nullURLs = try String.fetchCursor(db, sql: Self.visitedHostNullFallbackSQL, arguments: [date])
      while let url = try nullURLs.next() {
        if Self.matchesVisitedHost(url, key: key) { return true }
      }
      return false
    }
  }

  private static func normalizedVisitedHostKey(_ host: String) -> String {
    var parts = URLComponents()
    parts.scheme = "https"
    parts.host = host
    if let normalized = SuggestionSignal.host(of: parts.url) { return normalized }
    let lowered = host.lowercased()
    return PagePreference.normalizedHost(lowered) ?? lowered
  }

  private static func matchesVisitedHost(_ urlString: String, key: String) -> Bool {
    guard let parts = URLComponents(string: urlString),
          let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
          parts.user == nil, parts.password == nil,
          let host = SuggestionSignal.host(of: parts.url), !host.contains(":") else { return false }
    return host == key
  }

  public func item(for url: URL) throws -> HistoryItemRecord? {
    try database.writer.read { db in try HistoryItemRecord.filter(Column("url") == url.absoluteString).fetchOne(db) }
  }

  public func visits(for url: URL) throws -> [HistoryVisitRecord] {
    try database.writer.read { db in
      guard let item = try HistoryItemRecord.filter(Column("url") == url.absoluteString).fetchOne(db), let id = item.id else { return [] }
      return try HistoryVisitRecord.filter(Column("itemId") == id).order(Column("visitedAt")).fetchAll(db)
    }
  }

  /// Clears history: the visits, and the pages left with none. What Hindsight kept then goes too. (Pages on Shelves
  /// don't live in history, so they stay where they are. A page a tag still points at stays until this Mac's tags have
  /// moved to Shelves: `keepsUnmovedTags`.)
  public func clear(since: Date? = nil) async throws {
    removals += 1
    defer { removals += 1 }
    await hindsightLink.forget(.range(from: since, until: nil))
    try await database.writer.write { db in
      if let since {
        try Self.deleteVisits(db, where: "visitedAt >= ?", arguments: [since])
      } else {
        try db.execute(sql: "DELETE FROM historyVisit")
      }
      try db.execute(sql: "DELETE FROM historyItem WHERE id NOT IN (SELECT itemId FROM historyVisit) AND \(Self.keepsUnmovedTags)")
    }
  }

  /// Until this Mac's tags have moved to Shelves (`AppStateKey.didShelveTags`, written once they're saved:
  /// `TagShelves.settle`), a page a tag points at stays through a clear, with its tags (a clear before the move would
  /// take the tags it moves; `historyItemTag` goes with its item). The SQL condition on `historyItem`.
  static let keepsUnmovedTags = """
    (id NOT IN (SELECT itemId FROM historyItemTag) OR EXISTS (SELECT 1 FROM appState WHERE key = '\(AppStateKey.didShelveTags)'))
    """

  /// Whether this Mac's tags have moved to Shelves (`keepsUnmovedTags`).
  static func tagsMoved(_ db: Database) throws -> Bool {
    try AppStateRecord.fetchOne(db, key: AppStateKey.didShelveTags) != nil
  }

  /// What `remove(urls:)` took away, for `restore(_:)` (History's Undo).
  public struct Removed: Sendable, Equatable {
    public var items: [HistoryItemRecord] = []
    public var visits: [HistoryVisitRecord] = []
    /// What Hindsight kept of these pages, which goes with them and comes back with Undo.
    public var captures = HindsightStore.Removed()
    public var isEmpty: Bool { items.isEmpty && visits.isEmpty }
  }

  /// History's Remove: these pages leave history, every visit of them.
  public func remove(urls: [URL]) async throws -> Removed {
    removals += 1
    defer { removals += 1 }
    let captures = await hindsightLink.forget(.urls(urls.map(\.absoluteString)))
    var removed = try await database.writer.write { db in
      var removed = Removed()
      let items = try HistoryItemRecord.filter(urls.map(\.absoluteString).contains(Column("url"))).fetchAll(db)
      let ids = items.compactMap(\.id)
      guard !ids.isEmpty else { return removed }
      removed.visits = try HistoryVisitRecord.filter(ids.contains(Column("itemId"))).fetchAll(db)
      // A page a tag points at keeps its item until the tags have moved (`keepsUnmovedTags`).
      if try Self.tagsMoved(db) {
        removed.items = items
      } else {
        let tagged = Set(try HistoryItemTagRecord.filter(ids.contains(Column("itemId"))).fetchAll(db).map(\.itemId))
        removed.items = items.filter { !tagged.contains($0.id!) }
      }
      _ = try HistoryVisitRecord.filter(ids.contains(Column("itemId"))).deleteAll(db)
      _ = try HistoryItemRecord.filter(removed.items.compactMap(\.id).contains(Column("id"))).deleteAll(db)
      return removed
    }
    removed.captures = captures
    return removed
  }

  static func sitesWithoutHistorySQL(count: Int) -> String {
    let placeholders = Array(repeating: "?", count: count).joined(separator: ", ")
    return """
      SELECT DISTINCT historyItem.host FROM historyItem
      WHERE historyItem.host IN (\(placeholders))
        AND EXISTS (SELECT 1 FROM historyVisit WHERE historyVisit.itemId = historyItem.id)
      """
  }

  static let sitesWithoutHistoryNullFallbackSQL = """
    SELECT historyItem.url FROM historyItem
    WHERE historyItem.host IS NULL
      AND EXISTS (SELECT 1 FROM historyVisit WHERE historyVisit.itemId = historyItem.id)
    """

  /// Of these sites (exact hosts, as `SuggestionSignal.host(of:)` gives them), the ones no page with a visit in history is
  /// at anymore: what suggestions saw of them goes (`Suggestions.pagesLeftHistory`). A tagged page with no visit left
  /// doesn't count, as Clear history keeps it and still clears suggestions.
  public func sitesWithoutHistory(_ sites: Set<String>) async throws -> Set<String> {
    guard !sites.isEmpty else { return [] }
    return try await database.writer.read { db in
      var left = sites
      let nonEmpty = Array(sites.filter { !$0.isEmpty })
      for start in stride(from: 0, to: nonEmpty.count, by: 500) where !left.isEmpty {
        let chunk = Array(nonEmpty[start..<min(start + 500, nonEmpty.count)])
        let found = try String.fetchCursor(db, sql: Self.sitesWithoutHistorySQL(count: chunk.count),
                                           arguments: StatementArguments(chunk))
        while let host = try found.next() { left.remove(host) }
      }
      if !left.isEmpty {
        let nullURLs = try String.fetchCursor(db, sql: Self.sitesWithoutHistoryNullFallbackSQL)
        while let url = try nullURLs.next() {
          if let host = SuggestionSignal.host(of: URL(string: url)) { left.remove(host) }
          if left.isEmpty { break }
        }
      }
      return left
    }
  }

  /// Undo of `remove(urls:)`: puts the items and visits back with their ids. A page visited again meanwhile has a new
  /// item: its old visits join that one.
  public func restore(_ removed: Removed) async throws {
    try? await hindsight?.restore(removed.captures)
    guard !removed.isEmpty else { return }
    try await database.writer.write { db in
      var itemIDs: [Int64: Int64] = [:]
      for var item in removed.items {
        guard let oldID = item.id else { continue }
        if var current = try HistoryItemRecord.filter(Column("url") == item.url).fetchOne(db) {
          current.visitCountScore += item.visitCountScore
          current.visitCount += item.visitCount
          current.lastVisitAt = max(current.lastVisitAt ?? .distantPast, item.lastVisitAt ?? .distantPast)
          current.ensureHost()
          try current.update(db)
          itemIDs[oldID] = current.id
        } else {
          try item.insert(db)
          itemIDs[oldID] = item.id
        }
      }
      for var visit in removed.visits {
        visit.itemId = itemIDs[visit.itemId] ?? visit.itemId
        guard try HistoryItemRecord.exists(db, key: visit.itemId) else { continue }
        visit.id = nil
        try visit.insert(db)
      }
    }
  }

  // MARK: Live sync (`LiveSyncService`): visits are records of their own, sent once and never changed.

  /// A visit as live sync sends it.
  public struct SyncedVisit: Sendable, Equatable {
    public var uuid: String
    public var url: String
    public var title: String?
    public var time: Date
    public init(uuid: String, url: String, title: String?, time: Date) {
      self.uuid = uuid; self.url = url; self.title = title; self.time = time
    }
  }

  /// Visits not sent yet, made at `since` or after, oldest first.
  public func unsyncedVisits(since: Date, limit: Int) throws -> [SyncedVisit] {
    try database.writer.read { db in
      try Row.fetchAll(db, sql: """
        SELECT v.uuid, i.url, v.title, v.visitedAt FROM historyVisit v JOIN historyItem i ON i.id = v.itemId
        WHERE v.synced = 0 AND v.visitedAt >= ? ORDER BY v.visitedAt LIMIT ?
        """, arguments: [since, limit]).map { SyncedVisit(uuid: $0["uuid"], url: $0["url"], title: $0["title"], time: $0["visitedAt"]) }
    }
  }

  public func markSynced(_ uuids: [String]) throws {
    guard !uuids.isEmpty else { return }
    try database.writer.write { db in
      for chunk in stride(from: 0, to: uuids.count, by: 500).map({ Array(uuids[$0..<min($0 + 500, uuids.count)]) }) {
        try db.execute(sql: "UPDATE historyVisit SET synced = 1 WHERE uuid IN (\(chunk.map { _ in "?" }.joined(separator: ",")))",
                       arguments: StatementArguments(chunk))
      }
    }
  }

  /// These visits are sent again (another Mac's, which came readable after this Mac began sealing the account).
  public func markUnsynced(_ uuids: [String]) throws {
    guard !uuids.isEmpty else { return }
    try database.writer.write { db in
      for chunk in stride(from: 0, to: uuids.count, by: 500).map({ Array(uuids[$0..<min($0 + 500, uuids.count)]) }) {
        try db.execute(sql: "UPDATE historyVisit SET synced = 0 WHERE uuid IN (\(chunk.map { _ in "?" }.joined(separator: ",")))",
                       arguments: StatementArguments(chunk))
      }
    }
  }

  /// Every visit is sent again (live sync joins another account, or the same one after a reset).
  public func markAllUnsynced() throws {
    try database.writer.write { db in try db.execute(sql: "UPDATE historyVisit SET synced = 0") }
  }

  /// Current row and latest visit of a history item touched by synced visits, re-fetched from SQLite when applied.
  public struct SyncedItemChange: Sendable, Equatable {
    public var item: HistoryItemRecord
    public var latestVisit: HistoryIndexSnapshot.VisitOrder?
    /// Highest `historyVisit.id` inserted for `item` by live sync (DB commit order, independent of `visitedAt`).
    public var maxVisitID: Int64
    public init(item: HistoryItemRecord, latestVisit: HistoryIndexSnapshot.VisitOrder?, maxVisitID: Int64) {
      self.item = item; self.latestVisit = latestVisit; self.maxVisitID = maxVisitID
    }
  }

  /// Outcome of `insertSyncedVisits`: how many visits went in, and each touched item's highest inserted visit ID.
  public struct SyncedVisitsResult: Sendable, Equatable {
    public var insertedCount: Int
    public var itemMaxVisitIDs: [Int64: Int64]
    public init(insertedCount: Int = 0, itemMaxVisitIDs: [Int64: Int64] = [:]) {
      self.insertedCount = insertedCount; self.itemMaxVisitIDs = itemMaxVisitIDs
    }
  }

  /// Another Mac's visits, counted like this Mac's (the item's score and count); one already here is skipped.
  /// Returns how many went in and each touched item's highest inserted visit ID so `HistoryIndex` can re-fetch and
  /// apply only the surviving items without reloading all of history.
  @discardableResult
  public func insertSyncedVisits(_ visits: [SyncedVisit]) throws -> SyncedVisitsResult {
    guard !visits.isEmpty else { return SyncedVisitsResult() }
    return try database.writer.write { db in
      let hasUUID = try db.makeStatement(sql: "SELECT 1 FROM historyVisit WHERE uuid = ? LIMIT 1")
      let sameVisitID = try db.makeStatement(sql: "SELECT id FROM historyVisit WHERE itemId = ? AND visitedAt = ? LIMIT 1")
      let markSameSynced = try db.makeStatement(sql: "UPDATE historyVisit SET uuid = ?, synced = 1 WHERE id = ?")

      var cachedItems: [String: HistoryItemRecord] = [:]
      var dirtyURLs: [String] = []
      var dirtySet: Set<String> = []
      var itemMaxVisitIDs: [Int64: Int64] = [:]
      var inserted = 0

      for v in visits {
        if try Int.fetchOne(hasUUID, arguments: [v.uuid]) != nil { continue }

        var item: HistoryItemRecord?
        if let cached = cachedItems[v.url] {
          item = cached
        } else if let fetched = try HistoryItemRecord.filter(Column("url") == v.url).fetchOne(db) {
          cachedItems[v.url] = fetched
          item = fetched
        }

        // The same visit here under another id (from before ids came from url and time): it takes the server's id, and
        // isn't sent again.
        if let itemID = item?.id,
           let sameID = try Int64.fetchOne(sameVisitID, arguments: [itemID, v.time]) {
          try markSameSynced.execute(arguments: [v.uuid, sameID])
          continue
        }

        let isNew = item == nil
        var record = item ?? HistoryItemRecord(id: nil, url: v.url, title: nil, overriddenTitle: nil, faviconURL: nil,
                                               visitCountScore: 0, visitCount: 0, lastVisitAt: nil)
        if let title = v.title, !title.isEmpty, (record.lastVisitAt ?? .distantPast) <= v.time { record.title = title }
        record.visitCountScore += AddToHistoryUseCase.visitScore
        record.visitCount += 1
        record.lastVisitAt = max(record.lastVisitAt ?? .distantPast, v.time)
        record.ensureHost()

        if isNew {
          try record.insert(db)
        } else if dirtySet.insert(v.url).inserted {
          dirtyURLs.append(v.url)
        }
        cachedItems[v.url] = record

        var visit = HistoryVisitRecord(id: nil, itemId: record.id!, visitedAt: v.time, title: v.title,
                                       score: AddToHistoryUseCase.visitScore, workspaceId: nil, tabId: nil,
                                       uuid: v.uuid, synced: true)
        try visit.insert(db)
        inserted += 1

        if let itemID = record.id, let visitID = visit.id {
          itemMaxVisitIDs[itemID] = max(itemMaxVisitIDs[itemID] ?? visitID, visitID)
        }
      }

      for url in dirtyURLs {
        if let record = cachedItems[url] {
          try record.update(db)
        }
      }

      return SyncedVisitsResult(insertedCount: inserted, itemMaxVisitIDs: itemMaxVisitIDs)
    }
  }

  /// Re-fetches the current rows and latest visits for `itemMaxVisitIDs` from SQLite. Items cleared or removed since
  /// their synced visits were inserted are absent from SQLite and omitted so they can never resurrect in `HistoryIndex`.
  public func syncedItemChanges(for itemMaxVisitIDs: [Int64: Int64]) throws -> [SyncedItemChange] {
    guard !itemMaxVisitIDs.isEmpty else { return [] }
    return try database.writer.read { db in
      let ids = Array(itemMaxVisitIDs.keys)
      var items: [HistoryItemRecord] = []
      items.reserveCapacity(ids.count)
      for start in stride(from: 0, to: ids.count, by: 500) {
        let chunk = Array(ids[start..<min(start + 500, ids.count)])
        items.append(contentsOf: try HistoryItemRecord.filter(chunk.contains(Column("id"))).fetchAll(db))
      }
      let latestVisitStmt = try db.makeStatement(sql: """
        SELECT id, visitedAt FROM historyVisit WHERE itemId = ? ORDER BY visitedAt DESC, id DESC LIMIT 1
        """)
      return try items.compactMap { item in
        guard let itemID = item.id, let maxVisitID = itemMaxVisitIDs[itemID] else { return nil }
        let latest: HistoryIndexSnapshot.VisitOrder?
        if let row = try Row.fetchOne(latestVisitStmt, arguments: [itemID]),
           let visitID: Int64 = row[0], let visitedAt: Date = row[1] {
          latest = HistoryIndexSnapshot.VisitOrder(visitedAt: visitedAt, id: visitID)
        } else {
          latest = nil
        }
        return SyncedItemChange(item: item, latestVisit: latest, maxVisitID: maxVisitID)
      }
    }
  }

  /// Another Mac cleared its history from `from` to `until`: the synced visits made then go here too.
  /// Visits this Mac hasn't synced yet stay: the clear was of what the account had then.
  public func clearSyncedVisits(from: Date, until: Date) async throws {
    removals += 1
    defer { removals += 1 }
    await hindsightLink.forget(.range(from: from, until: until))
    try await database.writer.write { db in
      try Self.deleteVisits(db, where: "synced = 1 AND visitedAt >= ? AND visitedAt <= ?", arguments: [from, until])
      try db.execute(sql: "DELETE FROM historyItem WHERE id NOT IN (SELECT itemId FROM historyVisit) AND \(Self.keepsUnmovedTags)")
    }
  }

  /// Deletes the visits `condition` picks, and takes them out of their items' counts: an item that keeps other visits
  /// has the deleted ones' count taken off, and the score each of them gave it (`AddToHistoryUseCase.visitScore`, as every
  /// writer credits a visit, a SigmaOS import's included, whatever score its visit row kept), and its last visit is its
  /// latest one left. Otherwise a page whose
  /// visits were cleared would still rank as often and recently visited (the command bar, recent history). An item left
  /// without visits keeps its counts until it's deleted with them.
  static func deleteVisits(_ db: Database, where condition: String, arguments: StatementArguments) throws {
    let removed = try Row.fetchAll(db, sql: """
      SELECT itemId, COUNT(*) AS n FROM historyVisit WHERE \(condition) GROUP BY itemId
      """, arguments: arguments)
    try db.execute(sql: "DELETE FROM historyVisit WHERE \(condition)", arguments: arguments)
    let update = try db.makeStatement(sql: """
      UPDATE historyItem SET visitCount = MAX(0, visitCount - ?), visitCountScore = MAX(0, visitCountScore - ?),
        lastVisitAt = (SELECT MAX(visitedAt) FROM historyVisit WHERE itemId = historyItem.id)
      WHERE id = ? AND EXISTS (SELECT 1 FROM historyVisit WHERE itemId = historyItem.id)
      """)
    for row in removed {
      let itemID: Int64 = row["itemId"], count: Int = row["n"]
      try update.execute(arguments: [count, Double(count) * AddToHistoryUseCase.visitScore, itemID])
    }
  }
}
