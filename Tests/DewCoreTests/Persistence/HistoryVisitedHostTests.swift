import GRDB
import XCTest
@testable import DewCore

/// `HistoryStore.visitedHost`: Dew Agent's site card draws a favicon only for a site visited before the chat began.
final class HistoryVisitedHostTests: XCTestCase {
  private func store(_ visits: [(String, TimeInterval)]) async throws -> HistoryStore {
    let store = HistoryStore(database: try AppDatabase.inMemory())
    for (url, time) in visits {
      try await store.recordVisit(.init(url: URL(string: url)!, title: "Page", visitTime: Date(timeIntervalSince1970: time)))
    }
    return store
  }

  func testAVisitBeforeTheDateCountsWithOrWithoutWwwOverEitherScheme() async throws {
    let history = try await store([("https://www.github.com/me", 10), ("http://news.example", 10), ("https://late.example/a", 50)])
    let before = Date(timeIntervalSince1970: 20)
    var github = try await history.visitedHost("github.com", before: before)
    XCTAssertTrue(github, "www. is the same site")
    github = try await history.visitedHost("GitHub.com", before: before)
    XCTAssertTrue(github)
    let news = try await history.visitedHost("news.example", before: before)
    XCTAssertTrue(news, "http, no path")
    let late = try await history.visitedHost("late.example", before: before)
    XCTAssertFalse(late, "a visit from after the chat began may be Dew Agent's own")
  }

  func testALookAlikeIsntTheSite() async throws {
    let history = try await store([("https://github.com.evil.io/login", 10), ("https://githubb.com/", 10), ("https://docs.github.com/x", 10),
                                   ("https://evil.io/?u=https://github.com/", 10), ("https://my_site.example/", 10)])
    let before = Date(timeIntervalSince1970: 20)
    let github = try await history.visitedHost("github.com", before: before)
    XCTAssertFalse(github, "github.com.evil.io, githubb.com, docs.github.com and an address quoting it aren't github.com")
    let wildcard = try await history.visitedHost("myxsite.example", before: before)
    XCTAssertFalse(wildcard, "an underscore isn't a wildcard")
    let underscore = try await history.visitedHost("my_site.example", before: before)
    XCTAssertTrue(underscore)
  }

  func testAVisitOnAPortCountsButAPasswordBeforeAnotherSiteDoesnt() async throws {
    let history = try await store([("http://127.0.0.1:8123/dew-agent/page.html", 10), ("https://github.com:x@evil.io/", 10),
                                   ("http://dev.example:3000", 10), ("http://late.example:8080/", 50)])
    let before = Date(timeIntervalSince1970: 20)
    let local = try await history.visitedHost("127.0.0.1", before: before)
    XCTAssertTrue(local, "the same host on a port")
    let bare = try await history.visitedHost("dev.example", before: before)
    XCTAssertTrue(bare, "a port and no path")
    let github = try await history.visitedHost("github.com", before: before)
    XCTAssertFalse(github, "github.com:x@ is a user name and password for evil.io")
    let late = try await history.visitedHost("late.example", before: before)
    XCTAssertFalse(late, "after the chat began")
  }

  func testAnIPv6HostNeverCountsAsKnown() async throws {
    let history = try await store([("http://[::1]:3000/", 10), ("http://[::1]/notes", 10)])
    let before = Date(timeIntervalSince1970: 20)
    let host = try XCTUnwrap(URL(string: "http://[::1]:3000/a")?.host(percentEncoded: false))
    XCTAssertEqual(host, "::1", "the toolbox's host has no brackets")
    let known = try await history.visitedHost(host, before: before)
    XCTAssertFalse(known, "the history's addresses are bracketed: no match, so the card draws the globe")
    let loopback = try await history.visitedHost("127.0.0.1", before: before)
    XCTAssertFalse(loopback, "nor another loopback")
  }

  func testWwwQueryAndCredentialsAndFileURLsAndNullHostFallback() async throws {
    let db = try AppDatabase.inMemory()
    let history = HistoryStore(database: db)
    for (url, time) in [("https://bare.example/a", 10.0), ("https://github.com:x@evil.io/", 10.0),
                        ("file://localhost/tmp/notes.html", 10.0), ("https://WWW.UPPER.example:8443/p", 10.0)] {
      _ = try await history.recordVisit(.init(url: URL(string: url)!, title: "Page", visitTime: Date(timeIntervalSince1970: time)))
    }
    // Simulate a row inserted by an older build that does not populate `historyItem.host`.
    try await db.writer.write { conn in
      try conn.execute(sql: """
        INSERT INTO historyItem (url, title, visitCountScore, visitCount, lastVisitAt, host)
        VALUES ('https://legacy.example/old', 'Legacy', 100, 1, ?, NULL)
        """, arguments: [Date(timeIntervalSince1970: 10)])
      let itemID = conn.lastInsertedRowID
      try conn.execute(sql: "INSERT INTO historyVisit (itemId, visitedAt, title, score, uuid, synced) VALUES (?, ?, 'Legacy', 100, ?, 0)",
                       arguments: [itemID, Date(timeIntervalSince1970: 10), UUID().uuidString])
    }
    let before = Date(timeIntervalSince1970: 20)
    var matched = try await history.visitedHost("www.bare.example", before: before)
    XCTAssertTrue(matched, "www. query matches bare host")
    matched = try await history.visitedHost("upper.example", before: before)
    XCTAssertTrue(matched, "uppercase + www. + port")
    matched = try await history.visitedHost("evil.io", before: before)
    XCTAssertFalse(matched, "URL with credentials does not count")
    matched = try await history.visitedHost("localhost", before: before)
    XCTAssertFalse(matched, "file:// URL does not count")
    matched = try await history.visitedHost("legacy.example", before: before)
    XCTAssertTrue(matched, "null-host fallback still matches rows from older builds")
    matched = try await history.visitedHost("missing.example", before: before)
    XCTAssertFalse(matched)
    let gone = try await history.sitesWithoutHistory(["bare.example", "legacy.example", "missing.example"])
    XCTAssertEqual(gone, ["missing.example"], "sitesWithoutHistory also sees null-host rows from older builds")
  }

  /// `v40-history-indexes` backfills `historyItem.host` on upgrade, preserves the FTS5 update trigger, and gives
  /// indexed query plans for host lookups, visit lookups, and `indexSnapshot`.
  func testV40MigrationBackfillsHostsAndQueryPlansUseIndexes() async throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v39-workspace-theme")
    try await queue.write { db in
      let rows: [(String, String, Double)] = [
        ("https://www.GitHub.com/org/repo", "GitHub Repo", 200),
        ("http://127.0.0.1:8123/local", "Localhost", 100),
        ("https://docs.google.com/doc", "Docs", 300),
        ("https://bücher.example/read", "Books", 150),
        ("file:///Users/test/readme.html", "Readme", 50),
      ]
      for (url, title, score) in rows {
        try db.execute(sql: "INSERT INTO historyItem (url, title, visitCountScore, visitCount, lastVisitAt) VALUES (?, ?, ?, 1, ?)",
                       arguments: [url, title, score, Date(timeIntervalSince1970: 10)])
        let id = db.lastInsertedRowID
        try db.execute(sql: "INSERT INTO historyVisit (itemId, visitedAt, title, score, uuid, synced) VALUES (?, ?, ?, 100, ?, 0)",
                       arguments: [id, Date(timeIntervalSince1970: 10), title, UUID().uuidString])
      }
    }

    let database = try AppDatabase(queue)
    let history = HistoryStore(database: database)
    let hosts = try await queue.read { db -> [String: String?] in
      Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT url, host FROM historyItem").map {
        ($0["url"] as String, $0["host"] as String?)
      })
    }
    XCTAssertEqual(hosts["https://www.GitHub.com/org/repo"] ?? nil, "github.com")
    XCTAssertEqual(hosts["http://127.0.0.1:8123/local"] ?? nil, "127.0.0.1")
    XCTAssertEqual(hosts["https://docs.google.com/doc"] ?? nil, "docs.google.com")
    XCTAssertEqual(hosts["https://bücher.example/read"] ?? nil, "xn--bcher-kva.example")
    XCTAssertEqual(hosts["file:///Users/test/readme.html"] ?? nil, "")

    let before = Date(timeIntervalSince1970: 20)
    let visitedGH = try await history.visitedHost("github.com", before: before)
    let visitedPort = try await history.visitedHost("127.0.0.1", before: before)
    let visitedSub = try await history.visitedHost("google.com", before: before)
    let visitedIDN = try await history.visitedHost("bücher.example", before: before)
    XCTAssertTrue(visitedGH)
    XCTAssertTrue(visitedPort)
    XCTAssertFalse(visitedSub, "docs.google.com is not google.com")
    XCTAssertTrue(visitedIDN)

    let missing = try await history.sitesWithoutHistory(["github.com", "docs.google.com", "google.com", "xn--bcher-kva.example"])
    XCTAssertEqual(missing, ["google.com"])

    // FTS5 update trigger stays intact after the backfill.
    try await queue.write { db in
      try db.execute(sql: "UPDATE historyItem SET title = 'UpdatedRepoToken' WHERE url = 'https://www.GitHub.com/org/repo'")
    }
    let ftsHits = try await queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM historyItemFTS WHERE historyItemFTS MATCH 'UpdatedRepoToken'")
    }
    XCTAssertEqual(ftsHits, 1, "FTS5 update trigger remains active after v40 backfill")

    // Query plan guards: no full table scans on historyItem and no temp B-trees on sorted reads.
    try await queue.read { db in
      func plan(_ sql: String, arguments: StatementArguments = []) throws -> [String] {
        try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments).map { $0["detail"] as String }
      }
      let visitedPlan = try plan(HistoryStore.visitedHostSQL, arguments: ["github.com", before])
      XCTAssertTrue(visitedPlan.contains { $0.contains("USING INDEX historyItem_on_host") }, "\(visitedPlan)")
      XCTAssertFalse(visitedPlan.contains { $0.hasPrefix("SCAN historyItem") }, "\(visitedPlan)")
      XCTAssertTrue(visitedPlan.contains { $0.contains("historyVisit_on_itemId_visitedAt_id") }, "\(visitedPlan)")

      let sitesPlan = try plan(HistoryStore.sitesWithoutHistorySQL(count: 2), arguments: ["github.com", "docs.google.com"])
      XCTAssertTrue(sitesPlan.contains { $0.contains("historyItem_on_host") }, "\(sitesPlan)")
      XCTAssertFalse(sitesPlan.contains { $0.hasPrefix("SCAN historyItem") }, "\(sitesPlan)")

      let snapshotItemsPlan = try plan("SELECT * FROM historyItem ORDER BY visitCountScore DESC, id")
      XCTAssertTrue(snapshotItemsPlan.contains { $0.contains("historyItem_on_visitCountScore_id") }, "\(snapshotItemsPlan)")
      XCTAssertFalse(snapshotItemsPlan.contains { $0.contains("TEMP B-TREE") }, "\(snapshotItemsPlan)")

      let latestVisitPlan = try plan("SELECT id FROM historyVisit WHERE itemId = ? ORDER BY visitedAt DESC, id DESC LIMIT 1", arguments: [1])
      XCTAssertTrue(latestVisitPlan.contains { $0.contains("historyVisit_on_itemId_visitedAt_id") }, "\(latestVisitPlan)")
      XCTAssertFalse(latestVisitPlan.contains { $0.contains("TEMP B-TREE") }, "\(latestVisitPlan)")
    }
  }
}
