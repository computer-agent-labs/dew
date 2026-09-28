import Foundation
import GRDB

/// Records a visit: find-or-create the item for the URL (unique index),
/// add a visit (score 100) and accumulate `visitCountScore`. Tagged items push their overridden title back
/// to the tab. Stored with GRDB.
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
    /// Non-nil when the item is tagged and carries an overridden title: the caller sets it on the tab.
    public var titleForTab: String?
  }

  public init() {}

  /// Runs inside a write transaction.
  public func execute(_ request: Request, in db: Database) throws -> Result {
    let urlString = request.url.absoluteString
    var item = try HistoryItemRecord.filter(Column("url") == urlString).fetchOne(db)
      ?? HistoryItemRecord(id: nil, url: urlString, title: nil, overriddenTitle: nil, faviconURL: nil, visitCountScore: 0, visitCount: 0, lastVisitAt: nil)

    let isTagged: Bool
    if let id = item.id {
      isTagged = try HistoryItemTagRecord.filter(Column("itemId") == id).fetchCount(db) > 0
    } else {
      isTagged = false
    }

    item.faviconURL = request.favicon?.absoluteString ?? item.faviconURL
    if !request.title.isEmpty { item.title = request.title }
    item.visitCountScore += Self.visitScore
    item.visitCount += 1
    item.lastVisitAt = max(item.lastVisitAt ?? .distantPast, request.visitTime)
    try item.save(db)

    var visit = HistoryVisitRecord(id: nil, itemId: item.id!, visitedAt: request.visitTime, title: request.title,
                                   score: Self.visitScore, workspaceId: request.workspaceId?.uuidString, tabId: request.tabId?.uuidString)
    try visit.insert(db)
    return Result(item: item, visit: visit, titleForTab: isTagged ? item.overriddenTitle : nil)
  }
}

public struct HistorySearchResult: Sendable, Equatable, Identifiable {
  public var id: Int64
  public var url: URL
  public var title: String
  public var faviconURL: URL?
  public var visitCountScore: Double
  public var lastVisitAt: Date?
}

/// History persistence + search (FTS5 over title/url, frecency ranking). Off-main.
public actor HistoryStore {
  let database: AppDatabase
  private let useCase = AddToHistoryUseCase()

  public init(database: AppDatabase) { self.database = database }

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

  /// Full-text search. Each whitespace-separated token is a prefix query; results ranked by
  /// `visitCountScore` with a 10-day time decay (old LazySearch frecency), then bm25.
  public func search(_ text: String, limit: Int = 20, now: Date = Date()) throws -> [HistorySearchResult] {
    let tokens = text.split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == "." || $0 == ":" })
      .map { $0.replacingOccurrences(of: "\"", with: "") }
      .filter { !$0.isEmpty }
    guard !tokens.isEmpty else { return try recent(limit: limit) }
    let pattern = tokens.map { "\"\($0)\"*" }.joined(separator: " ")
    let rows = try database.writer.read { db in
      try Row.fetchAll(db, sql: """
        SELECT historyItem.id, historyItem.url, historyItem.title, historyItem.overriddenTitle, historyItem.faviconURL,
               historyItem.visitCountScore, historyItem.lastVisitAt
        FROM historyItem JOIN historyItemFTS ON historyItemFTS.rowid = historyItem.id
        WHERE historyItemFTS MATCH ?
        ORDER BY bm25(historyItemFTS) LIMIT ?
        """, arguments: [pattern, limit * 5])
    }
    let results = rows.compactMap(Self.result(from:))
    return Array(results.sorted { Self.frecency($0, now: now) > Self.frecency($1, now: now) }.prefix(limit))
  }

  public func recent(limit: Int = 20) throws -> [HistorySearchResult] {
    let rows = try database.writer.read { db in
      try Row.fetchAll(db, sql: """
        SELECT id, url, title, overriddenTitle, faviconURL, visitCountScore, lastVisitAt
        FROM historyItem ORDER BY lastVisitAt DESC LIMIT ?
        """, arguments: [limit])
    }
    return rows.compactMap(Self.result(from:))
  }

  public func itemCount() throws -> Int {
    try database.writer.read { db in try HistoryItemRecord.fetchCount(db) }
  }

  public func visitCount() throws -> Int {
    try database.writer.read { db in try HistoryVisitRecord.fetchCount(db) }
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

  /// Clears history, keeping tagged items (old "Clear history" semantics).
  public func clear(since: Date? = nil) throws {
    try database.writer.write { db in
      if let since {
        try db.execute(sql: "DELETE FROM historyVisit WHERE visitedAt >= ?", arguments: [since])
      } else {
        try db.execute(sql: "DELETE FROM historyVisit")
      }
      try db.execute(sql: "DELETE FROM historyItem WHERE id NOT IN (SELECT itemId FROM historyVisit) AND \(Self.keepsUnmovedTags)")
    }
  }

  /// Until this Mac's tags have moved to Shelves (the `didShelveTags` app state), a page a tag points at stays through a
  /// clear, with its tags (a clear before the move would take the tags it moves; `historyItemTag` goes with its item).
  /// The SQL condition on `historyItem`.
  static let keepsUnmovedTags = """
    (id NOT IN (SELECT itemId FROM historyItemTag) OR EXISTS (SELECT 1 FROM appState WHERE key = 'didShelveTags'))
    """

  static func result(from row: Row) -> HistorySearchResult? {
    guard let id: Int64 = row["id"], let urlString: String = row["url"], let url = URL(string: urlString) else { return nil }
    let overridden: String? = row["overriddenTitle"]
    let title: String? = row["title"]
    let faviconString: String? = row["faviconURL"]
    return HistorySearchResult(id: id, url: url, title: overridden ?? title ?? (url.host() ?? urlString),
                               faviconURL: faviconString.flatMap(URL.init(string:)),
                               visitCountScore: row["visitCountScore"] ?? 0, lastVisitAt: row["lastVisitAt"])
  }

  static func frecency(_ r: HistorySearchResult, now: Date) -> Double {
    let days = max(0, now.timeIntervalSince(r.lastVisitAt ?? .distantPast) / 86_400)
    let decay = days > 10 ? 10 / days : 1
    let depthPenalty = r.url.path.split(separator: "/").count > 1 ? 0.1 : 1
    return r.visitCountScore * decay * (0.5 + 0.5 * depthPenalty)
  }
}
