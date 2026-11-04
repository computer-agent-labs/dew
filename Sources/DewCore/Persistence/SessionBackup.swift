import Foundation
import GRDB

/// A copy of the database before live sync replaces this Mac's session with the account's
/// (`<data>/Backups/before-account-session-<time>.sqlite`, beside snapshot sync's earlier `before-cloud-session-` ones).
/// Without incognito workspaces: nothing of private browsing in another copy, and the replace never touches them.
public enum SessionBackup {
  public nonisolated static let prefix = "before-account-session-"

  /// `Backups` beside the database's file (nil: in memory).
  public nonisolated static func directory(beside database: AppDatabase) -> URL? {
    let path = database.writer.path
    guard path.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
  }

  /// Copies the database (SQLite online backup) into `directory`; returns the file.
  public static func copy(_ database: AppDatabase, to directory: URL, now: Date) async throws -> URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
    let url = directory.appendingPathComponent("\(prefix)\(formatter.string(from: now)).sqlite", isDirectory: false)
    try await Task.detached(priority: .userInitiated) {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let destination = try DatabaseQueue(path: url.path)
      try database.writer.backup(to: destination)
      try destination.inDatabase { db in
        try db.execute(sql: "PRAGMA secure_delete = ON")
        try db.execute(sql: "DELETE FROM tab WHERE workspaceId IN (SELECT id FROM workspace WHERE isPrivate)")
        try db.execute(sql: "DELETE FROM workspace WHERE isPrivate")
        // One file: out of WAL, everything is in it and no -wal or -shm is left beside it.
        try db.execute(sql: "PRAGMA journal_mode = DELETE")
      }
      try destination.close()
      for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }.value
    return url
  }
}
