import XCTest
@testable import DewCore

/// The doorbell's own part (Convex's client keeps the WebSocket): the answer, a refused token, the backoff.
@MainActor
final class ConvexDoorbellTests: XCTestCase {
  func testTheAnswerDecodesFromConvexNumbers() throws {
    let ring = try JSONDecoder().decode(ConvexDoorbell.Ring.self, from: Data(#"{"epoch":0.0,"head":3.0,"seq":12.0}"#.utf8))
    XCTAssertEqual(ring, ConvexDoorbell.Ring(epoch: 0, seq: 12))
    XCTAssertEqual(try JSONDecoder().decode(ConvexDoorbell.Ring.self, from: Data(#"{"epoch":1,"seq":2}"#.utf8)), ConvexDoorbell.Ring(epoch: 1, seq: 2, format: 0),
                   "a server from before the sync format: 0")
    XCTAssertEqual(try JSONDecoder().decode(ConvexDoorbell.Ring.self, from: Data(#"{"epoch":1,"seq":2,"format":2.0}"#.utf8)),
                   ConvexDoorbell.Ring(epoch: 1, seq: 2, format: 2))
  }

  func testARefusedTokenIsTold() {
    // As the query fails for a signed-out token (`requireSession` → `lib/errors.ts`).
    XCTAssertTrue(ConvexDoorbell.isRefusal(.server(#"Uncaught ConvexError: {"status":401,"code":"unauthorized","message":"Sign in again."}"#)))
    XCTAssertTrue(ConvexDoorbell.isRefusal(.convex(#"{"status":401,"code":"unauthorized"}"#)))
    XCTAssertFalse(ConvexDoorbell.isRefusal(.server("Server error")))
    XCTAssertFalse(ConvexDoorbell.isRefusal(.internalError("decoding")))
  }

  func testTheBackoffGrowsToAMinute() {
    XCTAssertLessThanOrEqual(ConvexDoorbell.backoff(attempt: 1), .milliseconds(1250))
    XCTAssertGreaterThanOrEqual(ConvexDoorbell.backoff(attempt: 3), .seconds(4))
    XCTAssertLessThanOrEqual(ConvexDoorbell.backoff(attempt: 30), .seconds(75))
    XCTAssertGreaterThanOrEqual(ConvexDoorbell.backoff(attempt: 30), .seconds(60))
  }

  func testDewSyncFrameworkLoadsLazily() throws {
    let factory = try XCTUnwrap(ConvexDoorbell.loadDriverFactory(), "DewSync.framework loads on demand")
    let driver = factory.makeDriver()
    driver.stop()
  }
}

/// Two Macs' live sync against a real Convex deployment (records over HTTP, the doorbell over the WebSocket): what one
/// pushes reaches the other by the doorbell alone, no poll. Opt-in, for a local backend only (`bunx convex dev --local`
/// in Dew's server): `TEST_RUNNER_DEW_LIVE_CONVEX_SITE=http://127.0.0.1:3211 TEST_RUNNER_DEW_LIVE_CONVEX_TOKEN=dew_…`. The
/// account's records are reset first.
@MainActor
final class LiveSyncConvexTests: XCTestCase {
  private var site: URL!
  private var token: String!

  override func setUpWithError() throws {
    let env = ProcessInfo.processInfo.environment
    site = env["DEW_LIVE_CONVEX_SITE"].flatMap(URL.init(string:))
    token = env["DEW_LIVE_CONVEX_TOKEN"]
    try XCTSkipUnless(site != nil && token != nil, "live Convex tests are opt-in (DEW_LIVE_CONVEX_SITE, DEW_LIVE_CONVEX_TOKEN)")
    try XCTSkipUnless(["127.0.0.1", "localhost"].contains(site.host() ?? ""), "a local backend only")
  }

  private func mac(_ device: String, library: BrowserLibrary) async throws -> (LiveSyncService, DewBackend, SessionStore) {
    let defaults = SyncFixtures.defaults()
    let backend = DewBackend(config: .custom(api: site, deviceID: device, deviceName: device), tokenStore: MemoryDewTokenStore(token: token),
                               defaults: defaults)
    await backend.account.checkIn()
    let user = try XCTUnwrap(backend.account.profile?.userID)
    SyncService.store(.session, in: defaults)
    defaults.set(SyncService.accountUUID(user).uuidString, forKey: SyncService.Keys.autoSyncAccount)
    let sync = SyncService(backend: backend, defaults: defaults, modals: nil)
    backend.sync = sync
    let session = SessionStore(database: try AppDatabase.inMemory(), library: library)
    session.debounce = .milliseconds(20)
    session.startAutosave()
    let live = LiveSyncService(backend: backend, sources: LiveSyncSources(library: library), session: session, history: nil)
    live.sync = sync
    sync.live = live
    live.pollInterval = .seconds(3600)
    live.urgentDelay = .milliseconds(50)
    return (live, backend, session)
  }

  func testAnEditReachesTheOtherMacByTheDoorbell() async throws {
    let libraryA = BrowserLibrary(), libraryB = BrowserLibrary()
    let (a, backendA, sessionA) = try await mac("convex-test-a", library: libraryA)
    try await backendA.api.clearSync(token: token)
    let (b, backendB, sessionB) = try await mac("convex-test-b", library: libraryB)
    a.refresh()
    b.refresh()
    try await waitUntil(5) { b.isDoorbellConnected && !a.isSyncing && !b.isSyncing }

    let ws = Fixture.workspace("Over the doorbell", in: libraryA)
    Fixture.tab("https://example.com/doorbell", title: "Rang", in: ws)
    let started = ContinuousClock.now
    try await waitUntil(5) { libraryB.workspaces.first { $0.id == ws.id }?.tabs.first?.title == "Rang" }
    let took = ContinuousClock.now - started
    XCTAssertLessThan(took, .seconds(3), "written after 20 ms, pushed 50 ms later, rung and pulled at once")
    print("live sync: one Mac to the other in \(took)")
    a.refresh()
    b.sync?.setAutoSync([], showNotification: false)
    b.refresh()
    withExtendedLifetime((backendA, backendB, sessionA, sessionB)) {}
  }

  private func waitUntil(_ seconds: Double, _ condition: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() {
      guard ContinuousClock.now < end else { return XCTFail("timed out") }
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
