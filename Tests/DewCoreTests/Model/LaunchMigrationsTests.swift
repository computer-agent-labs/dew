import Foundation
import GRDB
import XCTest
@testable import DewCore

/// The migrations a profile from an older build runs on the first launch after an update (`v10-locked-section`,
/// `v11-dew-agent-reports-v1c`, `v12-shelves`, and any added after them): before the first window, so with no
/// whole-database foreign key check, which went over all of history.
@MainActor
final class LaunchMigrationsTests: XCTestCase {
  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LaunchMigrationsTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  // Ids as saving writes them (`UUID.uuidString`): loading skips any other.
  private let workspaceID = "11111111-1111-1111-1111-111111111111", tabID = "22222222-2222-2222-2222-222222222222"
  private let favoriteID = "33333333-3333-3333-3333-333333333333"
  private let folderA = "AAAAAAAA-0000-0000-0000-000000000001", folderB = "AAAAAAAA-0000-0000-0000-000000000002"
  private let folderC = "AAAAAAAA-0000-0000-0000-000000000003"

  /// Stand-ins for the names an earlier build gave Dew Agent's report migration and column (`AppDatabase.EarlierSchema`),
  /// known to the database only by their digests, as the real ones are.
  private let reportColumn = "earlierReport", earlierReportsID = "v2-earlier-reports"
  private var earlier: AppDatabase.EarlierSchema {
    AppDatabase.EarlierSchema(migrationIDs: [EarlierNames.digest(earlierReportsID): "v2-dew-agent-reports"],
                              reportColumn: EarlierNames.digest(reportColumn))
  }

  /// A profile on disk as the build before the Pinned section left it (`v9-tips`): a folder pinned on another Mac (its
  /// live record taken in and left), one unpinned, one pinned and then deleted, a page and a favorite with a version 1
  /// report, and history. Its report migration and column under their earlier names (the stand-ins above).
  private func oldProfile(in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent("Dew.sqlite")
    let pool = try DatabasePool(path: url.path)
    try AppDatabase.migrator.migrate(pool, upTo: "v9-tips")
    let oldReport = #"{"version":1,"style":"multiSource"}"#
    try pool.write { db in
      for table in ["tab", "applet"] { try db.execute(sql: "ALTER TABLE \(table) RENAME COLUMN dewAgentReport TO \(reportColumn)") }
      try db.execute(sql: "UPDATE grdb_migrations SET identifier = ? WHERE identifier = 'v2-dew-agent-reports'", arguments: [earlierReportsID])
    }
    try pool.write { db in
      try db.execute(sql: "INSERT INTO workspace (id, createdAt) VALUES (?, 0)", arguments: [workspaceID])
      for (folder, name) in [(folderA, "a"), (folderB, "b"), (folderC, "c")] {
        try db.execute(sql: "INSERT INTO folder (id, workspaceId, sortKey, name) VALUES (?, ?, 0, ?)", arguments: [folder, workspaceID, name])
      }
      let records = [
        ("folder/\(folderA)", #"{"fields":{"name":"a","locked":true}}"#),
        ("folder/\(folderB)", #"{"fields":{"name":"b","locked":false}}"#),
        ("folder/\(folderC)", #"{"fields":{"name":"c","locked":true},"deletedAt":1}"#),
        // Just outside v10's key range on either side ('.' before "/", '0' after it), each naming folder b once its first
        // seven characters are dropped: a range that let them in would lock b.
        ("folder.\(folderB)", #"{"fields":{"name":"b","locked":true}}"#),
        ("folder0\(folderB)", #"{"fields":{"name":"b","locked":true}}"#),
      ]
      for (key, base) in records {
        try db.execute(sql: "INSERT INTO liveRecord (key, base) VALUES (?, ?)", arguments: [key, base])
      }
      try db.execute(sql: "INSERT INTO tab (id, workspaceId, sortKey, title, createdAt, \(reportColumn)) VALUES (?, ?, 0, 'Report page', 0, ?)",
                     arguments: [tabID, workspaceID, oldReport])
      try db.execute(sql: "INSERT INTO applet (id, sortKey, title, createdAt, \(reportColumn)) VALUES (?, 0, 'Report applet', 0, ?)",
                     arguments: [favoriteID, oldReport])
      try db.execute(sql: "INSERT INTO historyItem (url, title) VALUES ('https://example.com/', 'Example')")
      let item = db.lastInsertedRowID
      try db.execute(sql: "INSERT INTO historyVisit (itemId, visitedAt) VALUES (?, 0)", arguments: [item])
    }
    try pool.close()
    return url
  }

  /// Opens the profile the way the app does (`AppDatabase.open`: WAL, foreign keys on), noting every statement run.
  private func open(_ url: URL, statements: Statements) throws -> AppDatabase {
    var config = Configuration()
    config.prepareDatabase { db in
      db.trace(options: .statement) { event in statements.append(event.description) }
    }
    return try AppDatabase(DatabasePool(path: url.path, configuration: config), earlier: earlier)
  }

  func testAnOldProfileIsUpdatedWithNoWholeDatabaseCheckAndNothingLost() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = try oldProfile(in: directory)
    let statements = Statements()
    let database = try open(url, statements: statements)
    defer { database.close() }

    XCTAssertFalse(statements.all.contains { $0.localizedCaseInsensitiveContains("foreign_key_check") },
                   "no pass over every table before the first window: a migration that rebuilds no table is registered with `foreignKeyChecks: .immediate`")
    XCTAssertTrue(statements.all.contains { $0.contains("PRAGMA foreign_keys") }, "the trace was on while the migrations ran (each reads PRAGMA foreign_keys)")
    try database.writer.read { db in
      let applied = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
      XCTAssertTrue(applied.contains("v10-locked-section"))
      XCTAssertTrue(applied.contains("v11-dew-agent-reports-v1c"))
      XCTAssertTrue(applied.contains("v12-shelves"))
      XCTAssertTrue(applied.contains(earlierReportsID) && applied.contains("v2-dew-agent-reports"), "the report migration under both its ids")
      XCTAssertTrue(try Bool.fetchOne(db, sql: "PRAGMA foreign_keys") == true, "foreign keys stay on")
      XCTAssertEqual(try String.fetchAll(db, sql: "SELECT name FROM folder WHERE pinned ORDER BY name"), ["a"])
      XCTAssertEqual(try String.fetchAll(db, sql: "SELECT name FROM folder ORDER BY name"), ["a", "b", "c"])
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT title FROM tab"), "Report page")
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT title FROM favorite"), "Report applet")
      XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM tab WHERE dewAgentReport IS NOT NULL"), 0)
      XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM favorite WHERE dewAgentReport IS NOT NULL"), 0)
      XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM historyVisit"), 1)
      XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM liveRecord"), 5, "live records are left as they were")
      // v10 reads the folder records through the key's index, not every live record.
      let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + AppDatabase.pinnedSectionRecordsSQL).map { $0["detail"] as String }
      XCTAssertTrue(plan.contains { $0.hasPrefix("SEARCH liveRecord USING INDEX") }, "\(plan)")
    }
    // The library loads from it as at every launch.
    let library = try SessionStore.loadLibrary(from: database)
    XCTAssertEqual(library.workspaces.map(\.id.uuidString), [workspaceID])
    let tab = library.tab(withID: try XCTUnwrap(UUID(uuidString: tabID)))
    XCTAssertEqual(tab?.title, "Report page")
    XCTAssertNil(tab?.liveState.pageReport)
  }

  /// A migration that fails is undone whole and runs again at the next launch, as before: the one before it stays done.
  func testAFailedMigrationIsUndoneAndRunsAgainNextLaunch() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = try oldProfile(in: directory)
    // v11 clears the pages' reports, then fails on the favorites.
    let pool = try DatabasePool(path: url.path)
    try pool.write { db in try db.execute(sql: "ALTER TABLE applet RENAME TO appletAside") }
    try pool.close()

    XCTAssertThrowsError(try open(url, statements: Statements()))
    let reopened = try DatabasePool(path: url.path)
    try reopened.write { db in
      let applied = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
      XCTAssertTrue(applied.contains("v10-locked-section"), "the one before it is kept")
      XCTAssertFalse(applied.contains("v11-dew-agent-reports-v1c"))
      XCTAssertNotNil(try String.fetchOne(db, sql: "SELECT \(reportColumn) FROM tab"), "the pages' half was undone")
      XCTAssertEqual(try String.fetchAll(db, sql: "SELECT name FROM folder WHERE locked"), ["a"])
      try db.execute(sql: "ALTER TABLE appletAside RENAME TO applet")
    }
    try reopened.close()

    let database = try open(url, statements: Statements())
    defer { database.close() }
    try database.writer.read { db in
      XCTAssertTrue(try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations").contains("v11-dew-agent-reports-v1c"))
      XCTAssertNil(try String.fetchOne(db, sql: "SELECT dewAgentReport FROM tab"))
      XCTAssertNil(try String.fetchOne(db, sql: "SELECT dewAgentReport FROM favorite"))
    }
  }
}

/// The statements a database ran, from any of its connections.
private final class Statements: @unchecked Sendable {
  private let lock = NSLock()
  private var list: [String] = []
  func append(_ statement: String) { lock.lock(); list.append(statement); lock.unlock() }
  var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
}
