import Foundation
import GRDB
import XCTest
@testable import DewCore

/// Migrations an earlier build applied under the ids they had before Dew Agent's rename (`EarlierNames.migrationIDs`)
/// are adopted under their ids now before the migrator runs (`AppDatabase.adoptEarlierMigrationIDs`): nothing runs
/// again, and the rows under their earlier ids stay for the builds that know only those.
final class EarlierMigrationIDsTests: XCTestCase {
  /// Stand-ins for the three ids as an earlier build had them, known to the database only by their digests, as the real
  /// ones are (`AppDatabase.EarlierSchema`).
  private let then = ["v2-dew-agent-reports": "v2-earlier-reports", "v11-dew-agent-reports-v1c": "v11-earlier-reports-v1c",
                      "v25-dew-agent-run-journal": "v25-earlier-run-journal"]
  private var earlier: AppDatabase.EarlierSchema {
    AppDatabase.EarlierSchema(migrationIDs: Dictionary(uniqueKeysWithValues: then.map { (EarlierNames.digest($0.value), $0.key) }))
  }

  /// A database an earlier build migrated all the way, the three ids as it had them, and a page with a report: one
  /// `v11-dew-agent-reports-v1c` would clear if it ran again.
  private func earlierDatabase() throws -> DatabaseQueue {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue)
    try queue.write { db in
      for (now, earlier) in then {
        try db.execute(sql: "UPDATE grdb_migrations SET identifier = ? WHERE identifier = ?", arguments: [earlier, now])
      }
      try db.execute(sql: "INSERT INTO workspace (id, createdAt) VALUES ('w', 0)")
      try db.execute(sql: "INSERT INTO tab (id, workspaceId, sortKey, title, createdAt, dewAgentReport) VALUES ('t', 'w', 0, 'Page', 0, 'kept')")
    }
    return queue
  }

  private func applied(_ queue: DatabaseQueue) throws -> Set<String> {
    try queue.read { try String.fetchSet($0, sql: "SELECT identifier FROM grdb_migrations") }
  }

  /// Every statement that writes, from the moment it's on.
  private func writes(_ queue: DatabaseQueue) -> Recorded {
    let statements = Recorded()
    queue.inDatabase { db in
      db.trace(options: .statement) { event in
        let sql = event.description.trimmingCharacters(in: .whitespaces).uppercased()
        if ["INSERT", "UPDATE", "DELETE", "ALTER", "CREATE", "DROP"].contains(where: sql.hasPrefix) { statements.append(sql) }
      }
    }
    return statements
  }

  func testEarlierIDsAreAdoptedBesideTheirRowsAndNothingRunsAgain() throws {
    let queue = try earlierDatabase()
    let before = try applied(queue)
    XCTAssertTrue(before.isDisjoint(with: then.keys), "the fixture has the earlier ids only")
    let statements = writes(queue)

    _ = try AppDatabase(queue, earlier: earlier)
    XCTAssertEqual(try applied(queue), before.union(then.keys), "the ids now beside the earlier ones, which stay")
    XCTAssertEqual(try queue.read { try String.fetchOne($0, sql: "SELECT dewAgentReport FROM tab") }, "kept", "v11 didn't run again")
    XCTAssertEqual(statements.all.filter { !$0.contains("GRDB_MIGRATIONS") }, [], "no migration ran: only the ids went in")
    XCTAssertEqual(statements.all.filter { $0.hasPrefix("INSERT") }.count, then.count)

    statements.removeAll()
    _ = try AppDatabase(queue, earlier: earlier)
    XCTAssertEqual(statements.all.filter { $0.hasPrefix("INSERT") || !$0.contains("GRDB_MIGRATIONS") }, [], "the next launch has nothing to adopt")
  }

  /// After the adoption, neither the migrations as this build registers them nor as an earlier build did (its ids for
  /// the three) find anything left to run: an earlier build opens the database as it was.
  func testNeitherSetOfIDsFindsAnythingToRunOnAnAdoptedDatabase() throws {
    let queue = try earlierDatabase()
    _ = try AppDatabase(queue, earlier: earlier)
    for (label, ids) in [("this build's", AppDatabase.migrator.migrations),
                         ("an earlier build's", AppDatabase.migrator.migrations.map { then[$0] ?? $0 })] {
      let ran = Recorded()
      var spy = DatabaseMigrator()
      for id in ids { spy.registerMigration(id) { _ in ran.append(id) } }
      try spy.migrate(queue)
      XCTAssertEqual(ran.all, [], "\(label) ids: nothing pending")
    }
  }

  /// A new database has nothing to adopt: it gets the ids now, and no earlier one.
  func testANewDatabaseGetsOnlyTheIDsNow() throws {
    let queue = try DatabaseQueue()
    _ = try AppDatabase(queue, earlier: earlier)
    let ids = try applied(queue)
    XCTAssertTrue(ids.isSuperset(of: then.keys))
    XCTAssertTrue(ids.isDisjoint(with: then.values))
  }

  /// `v37-dew-agent-values`: Dew Agent's earlier id as a thread's kind and title source and a drawn symbol's maker (a
  /// stand-in: it's known by its digest) takes its value now; other values stay.
  func testDewAgentsEarlierIdInRowsTakesItsValueNow() throws {
    let earlierID = standIn("earlier.agent", for: EarlierNames.agentID)
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v36-snooze-column-gone")
    try queue.write { db in
      let insert = "INSERT INTO agentThread (id, agentKind, agentName, surface, createdAt, titleSource) VALUES (?, ?, 'Dew Agent', 'hub', 0, ?)"
      try db.execute(sql: insert, arguments: ["mine", earlierID, earlierID])
      try db.execute(sql: insert, arguments: ["theirs", "outside", "person"])
      try db.execute(sql: "INSERT INTO drawnSymbol (id, name, svg, \"by\", createdAt) VALUES ('s', 'Teapot', '<svg/>', ?, 0)", arguments: [earlierID])
    }
    _ = try AppDatabase(queue)
    try queue.read { db in
      XCTAssertEqual(try Row.fetchAll(db, sql: "SELECT id, agentKind, titleSource FROM agentThread ORDER BY id").map { [$0[0], $0[1], $0[2]] as [String] },
                     [["mine", "dewAgent", "dewAgent"], ["theirs", "outside", "person"]])
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT \"by\" FROM drawnSymbol"), DrawnSymbol.agentMaker)
    }
  }
}

/// What a spy saw, from any thread.
private final class Recorded: @unchecked Sendable {
  private let lock = NSLock()
  private var list: [String] = []
  func append(_ item: String) { lock.withLock { list.append(item) } }
  func removeAll() { lock.withLock { list.removeAll() } }
  var all: [String] { lock.withLock { list } }
}
