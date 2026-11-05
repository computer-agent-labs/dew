import XCTest
@testable import DewCore

/// Snapshot sync's backups (`before-cloud-session-`) go at launch, from the root's `Backups` and each account folder's;
/// live sync's join backups (`before-account-session-`), everything else and the folders stay.
final class SnapshotSyncBackupCleanupTests: XCTestCase {
  private var root: URL!

  override func setUp() {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("SnapshotSyncBackupCleanupTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  private func write(_ path: String) throws -> URL {
    let url = root.appendingPathComponent(path, isDirectory: false)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: url)
    return url
  }

  func testOnlySnapshotSyncBackupsAreRemoved() throws {
    let old = try [
      "Backups/before-cloud-session-20261020-101010-123.sqlite",
      "Backups/before-cloud-session-20261020-101010-123.sqlite-wal",
      "Backups/before-cloud-session-20261020-101010-123.sqlite-shm",
      "Accounts/A1/Backups/before-cloud-session-20261101-090000-000.sqlite",
      "Accounts/B2/Backups/before-cloud-session-20261101-090000-000.sqlite-journal",
    ].map(write)
    let kept = try [
      "Backups/before-account-session-20261104-120000-000.sqlite",
      "Backups/notes.txt",
      "Accounts/A1/Backups/before-account-session-20261104-120000-000.sqlite",
      "Accounts/A1/Dew.sqlite",
      "Accounts/Chromium/Backups/before-cloud-session-20261101-090000-000.sqlite",
      "Left over/20261103/Backups/before-account-session-20261103-080000-000.sqlite",
    ].map(write)

    SessionBackup.removeSnapshotSyncBackups(root: root)

    for url in old { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.path) }
    for url in kept { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.path) }
    for folder in ["Backups", "Accounts/A1/Backups", "Accounts/B2/Backups"] {
      XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(folder).path), folder)
    }
  }

  func testMissingFoldersAreFine() {
    SessionBackup.removeSnapshotSyncBackups(root: root)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
  }
}
