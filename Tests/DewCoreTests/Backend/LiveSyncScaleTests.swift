import Darwin
import GRDB
import XCTest
@testable import DewCore

/// A heavy history against a real Convex deployment: years of visits go up from one Mac (its first sync), then a new Mac
/// joins and downloads them all. Prints the time, the process's peak memory over the phase's start, and how late the main
/// thread ran (a 10 ms timer). Opt-in, for a local backend only, as `LiveSyncConvexTests`, plus
/// `TEST_RUNNER_DEW_LIVE_SCALE_VISITS` (e.g. 200000). The account's records are reset first. The app's own intervals.
@MainActor
final class LiveSyncScaleTests: XCTestCase {
  private var site: URL!
  private var token: String!
  private var visits = 0

  override func setUpWithError() throws {
    let env = ProcessInfo.processInfo.environment
    site = env["DEW_LIVE_CONVEX_SITE"].flatMap(URL.init(string:))
    token = env["DEW_LIVE_CONVEX_TOKEN"]
    visits = env["DEW_LIVE_SCALE_VISITS"].flatMap { Int($0) } ?? 0
    try XCTSkipUnless(site != nil && token != nil && visits > 0, "opt-in (DEW_LIVE_CONVEX_SITE, DEW_LIVE_CONVEX_TOKEN, DEW_LIVE_SCALE_VISITS)")
    try XCTSkipUnless(["127.0.0.1", "localhost"].contains(site.host() ?? ""), "a local backend only")
  }

  private func mac(_ device: String) async throws -> (live: LiveSyncService, backend: DewBackend, history: HistoryStore, database: AppDatabase,
                                                      session: SessionStore) {
    let defaults = SyncFixtures.defaults()
    let backend = DewBackend(config: .custom(api: site, deviceID: device, deviceName: device), tokenStore: MemoryDewTokenStore(token: token),
                               defaults: defaults)
    await backend.account.checkIn()
    let user = try XCTUnwrap(backend.account.profile?.userID)
    SyncService.store(.session, in: defaults)
    defaults.set(SyncService.accountUUID(user).uuidString, forKey: SyncService.Keys.autoSyncAccount)
    let sync = SyncService(backend: backend, defaults: defaults, modals: nil)
    backend.sync = sync
    let database = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let session = SessionStore(database: database, library: library)
    session.startAutosave()
    let history = HistoryStore(database: database)
    let live = LiveSyncService(backend: backend, sources: LiveSyncSources(library: library), session: session, history: history)
    live.sync = sync
    sync.live = live
    return (live, backend, history, database, session)
  }

  /// `visits` visits over 5 years, 1 in 10 a url seen before.
  private func seed(_ database: AppDatabase) throws {
    let start = Date().timeIntervalSince1970 - 5 * 365 * 86_400
    let step = 5 * 365 * 86_400 / Double(visits)
    try database.writer.write { db in
      let item = try db.makeStatement(sql: "INSERT INTO historyItem (url, title, visitCountScore, visitCount, lastVisitAt) VALUES (?, ?, 1, 1, ?)")
      let visit = try db.makeStatement(sql: "INSERT INTO historyVisit (itemId, visitedAt, title, score, uuid, synced) VALUES (?, ?, ?, 1, ?, 0)")
      var urls: [(Int64, String)] = []
      for i in 0..<visits {
        let time = Date(timeIntervalSince1970: start + Double(i) * step)
        let reuse = i % 10 == 9 && !urls.isEmpty
        let (id, url): (Int64, String)
        if reuse {
          (id, url) = urls[(i * 7919) % urls.count]
        } else {
          url = "https://site\(i % 997).example/articles/\(i)/a-page-title-that-is-typical"
          try item.execute(arguments: [url, "A page title \(i)", time])
          id = db.lastInsertedRowID
          urls.append((id, url))
        }
        try visit.execute(arguments: [id, time, "A page title \(i)", HistoryVisitRecord.syncID(url: url, visitedAt: time, occurrence: reuse ? 1 : 0)])
      }
    }
  }

  /// Watches a phase: the main thread's lateness and the peak footprint, sampled until `done`.
  private func measure(_ name: String, timeout: Double, _ done: () async throws -> Bool) async throws {
    let base = Self.footprint()
    var peak = base, maxLate = 0.0, over50 = 0, over250 = 0
    var last = ContinuousClock.now
    let beat = Timer(timeInterval: 0.01, repeats: true) { _ in
      let now = ContinuousClock.now
      let late = (now - last - .milliseconds(10)) / .milliseconds(1)
      last = now
      maxLate = max(maxLate, late)
      if late > 250 { over250 += 1 } else if late > 50 { over50 += 1 }
    }
    RunLoop.main.add(beat, forMode: .common)
    defer { beat.invalidate() }
    let started = ContinuousClock.now
    let end = started + .seconds(timeout)
    while try await !done() {
      peak = max(peak, Self.footprint())
      guard ContinuousClock.now < end else { return XCTFail("\(name): timed out") }
      try await Task.sleep(for: .milliseconds(500))
    }
    peak = max(peak, Self.footprint())
    let took = ContinuousClock.now - started
    print(String(format: "live sync scale: %@: %@, peak footprint +%.0f MB (base %.0f MB), main thread late at most %.0f ms, %d ticks 50–250 ms late, %d over 250 ms",
                 name, "\(took)", (peak - base) / 1_048_576, base / 1_048_576, maxLate, over50, over250))
  }

  static func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
    } }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) : 0
  }

  func testYearsOfHistoryGoUpAndANewMacDownloadsThem() async throws {
    let a = try await mac("scale-a")
    try await a.backend.api.clearSync(token: token)
    try seed(a.database)
    let seeded = try await a.history.visitCount()
    XCTAssertEqual(seeded, visits)
    a.live.refresh()
    try await measure("first upload of \(visits) visits", timeout: 3600) {
      let left = try await a.history.unsyncedVisits(since: .distantPast, limit: 1)
      return left.isEmpty && !a.live.isSyncing
    }
    let b = try await mac("scale-b")
    b.live.refresh()
    try await measure("a new Mac downloading them", timeout: 3600) {
      try await b.history.visitCount() >= visits && !b.live.isSyncing && b.live.state.joining == false && b.live.state.epoch != nil
    }
    let downloaded = try await b.history.visitCount()
    XCTAssertEqual(downloaded, visits)
    a.live.sync?.setAutoSync([], showNotification: false)
    b.live.sync?.setAutoSync([], showNotification: false)
    a.live.refresh()
    b.live.refresh()
    withExtendedLifetime((a, b)) {}
  }
}
