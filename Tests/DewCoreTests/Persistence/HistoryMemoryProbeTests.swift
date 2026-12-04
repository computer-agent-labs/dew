import Darwin
import GRDB
import XCTest
@testable import DewCore

/// Opt-in (`touch /tmp/dew-memory-probe`; one test per process with `-only-testing:`): memory of the history-derived
/// structures at a large profile's scale — 19,543 items and 40,180 visits of SYNTHETIC history (realistic string
/// lengths, 21 workspaces, visits linked to tabs) — so the cost can be measured without reading real data.
final class HistoryMemoryProbeTests: XCTestCase {
  static let items = 19_543, visits = 40_180, workspaces = 21

  override func setUpWithError() throws {
    guard FileManager.default.fileExists(atPath: "/tmp/dew-memory-probe") else { throw XCTSkip("Opt-in: touch /tmp/dew-memory-probe") }
  }

  private func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
  }

  private func settle() { for _ in 0..<5 { autoreleasepool { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) } } }

  /// A file database with the synthetic history.
  private func makeDatabase() throws -> (AppDatabase, URL) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-probe-\(UUID().uuidString).sqlite")
    let db = try AppDatabase.open(at: url)
    var rng = SystemRandomNumberGenerator()
    func word(_ n: Int) -> String { String((0..<n).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement(using: &rng)! }) }
    let wsIDs = (0..<Self.workspaces).map { _ in UUID().uuidString }
    let tabIDs = (0..<2_456).map { _ in UUID().uuidString }
    // ~1,500 sites, like a real history (many pages per site share its favicon).
    let hosts = (0..<1_500).map { i in "\(word(Int.random(in: 5...12)))\(i).\(["com", "org", "io", "net"][i % 4])" }
    try db.writer.write { conn in
      for i in 1...Self.items {
        let host = hosts[Int.random(in: 0..<hosts.count)]
        let url = "https://www.\(host)/\(word(Int.random(in: 8...40)))/\(word(Int.random(in: 4...30)))?q=\(word(Int.random(in: 0...20)))"
        let title = (0..<Int.random(in: 3...10)).map { _ in word(Int.random(in: 3...9)) }.joined(separator: " ")
        try conn.execute(sql: "INSERT INTO historyItem (id, url, title, faviconURL, visitCountScore, visitCount, lastVisitAt) VALUES (?, ?, ?, ?, ?, ?, ?)",
                         arguments: [i, url, title, "https://www.\(host)/favicon.ico", Double.random(in: 100...5000), 2, Date()])
      }
      for v in 0..<Self.visits {
        let item = Int.random(in: 1...Self.items)
        try conn.execute(sql: "INSERT INTO historyVisit (itemId, visitedAt, title, score, workspaceId, tabId) VALUES (?, ?, ?, ?, ?, ?)",
                         arguments: [item, Date().addingTimeInterval(-Double(v) * 60), word(20), 100, wsIDs[v % wsIDs.count], tabIDs[v % tabIDs.count]])
      }
    }
    return (db, url)
  }

  @MainActor
  func testHistoryIndexParts() async throws {
    let (db, url) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: url) }
    let store = HistoryStore(database: db)
    settle()
    var line = "PROBE HistoryIndex parts:"
    var last = footprintMB()
    func step(_ name: String) {
      settle()
      let now = footprintMB()
      line += String(format: " %@ %+.1f MB;", name, now - last)
      last = now
    }
    let snapshot = try await store.indexSnapshot()
    step("snapshot (entries + workspaceScores)")
    let scores = snapshot.workspaceScores.values.reduce(0) { $0 + $1.count }
    let urls = snapshot.entries.map(\.url)
    step("entries' URLs re-held (no-op)")
    let byURL = Dictionary(snapshot.entries.map { ($0.url.absoluteString, $0.id) }, uniquingKeysWith: { a, _ in a })
    step("idByURL")
    print(line + " (\(snapshot.entries.count) entries, \(scores) workspace-score cells, \(snapshot.entries.filter { !$0.linkedTabIDs.isEmpty }.count) with linked tabs)")
    withExtendedLifetime((snapshot, urls, byURL, store, db)) {}
  }

  @MainActor
  func testHistoryStructuresAtLargeProfileScale() async throws {
    let (db, url) = try makeDatabase()
    defer { try? FileManager.default.removeItem(at: url) }
    let store = HistoryStore(database: db)
    settle()
    var line = "PROBE history at a large profile's scale (\(Self.items) items, \(Self.visits) visits):"
    var last = footprintMB()
    func step(_ name: String) {
      settle()
      let now = footprintMB()
      line += String(format: " %@ %+.1f MB;", name, now - last)
      last = now
    }
    let index = HistoryIndex()
    await index.load(from: store)
    step("HistoryIndex")
    let cache = LazySearchIndexCache()
    await cache.prewarm(index.entries)
    step("LazySearch tokens")
    await cache.prewarmIndexes(history: index.entries, pendingTabIDs: [], now: Date())
    step("LazySearch derived lists")
    print(line + String(format: " total %.1f MB", footprintMB()))
    XCTAssertEqual(index.entries.count, Self.items)
    withExtendedLifetime((index, cache, store, db)) {}
  }
}
