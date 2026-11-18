import XCTest
@testable import DewCore

/// `SessionBackup.copy`: a backup never opens, overwrites or removes another.
final class SessionBackupTests: XCTestCase {
  func testABackupAtANameAlreadyTakenGoesBesideIt() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SessionBackupTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try AppDatabase.inMemory()
    let now = Date(timeIntervalSince1970: 1_793_000_000)
    let first = try await SessionBackup.copy(database, to: directory, now: now)
    let firstData = try Data(contentsOf: first)
    // The same time again (the clocks went back an hour): another file, the first untouched.
    let second = try await SessionBackup.copy(database, to: directory, now: now)
    XCTAssertNotEqual(second, first)
    XCTAssertEqual(second.lastPathComponent, first.deletingPathExtension().lastPathComponent + "-1.sqlite")
    XCTAssertEqual(try Data(contentsOf: first), firstData)
    // Something that isn't a database at the next name is left alone too.
    let taken = first.deletingLastPathComponent().appendingPathComponent(first.deletingPathExtension().lastPathComponent + "-2.sqlite")
    try Data("not a backup".utf8).write(to: taken)
    let third = try await SessionBackup.copy(database, to: directory, now: now)
    XCTAssertEqual(third.lastPathComponent, first.deletingPathExtension().lastPathComponent + "-3.sqlite")
    XCTAssertEqual(try Data(contentsOf: taken), Data("not a backup".utf8))
  }
}
