import XCTest
@testable import DewCore

/// The sync format gate: every push and pull says this Dew's format, and an account on a newer one stops this Mac's
/// sync, once, until Dew is updated, keeping what it hasn't sent.
@MainActor
final class LiveSyncFormatTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
  }

  func testEveryPushAndPullSaysThisDewsFormatAndRaisesNothing() async throws {
    try await a.start()
    _ = Fixture.workspace("Work", in: a.library)
    try await a.round()
    XCTAssertFalse(server.formatsSent.isEmpty)
    XCTAssertEqual(Set(server.formatsSent), [LiveSyncFormat.current], "pushes and pulls both carry it")
    XCTAssertEqual(server.accountFormat, LiveSyncFormat.current, "a Mac on today's format leaves the account's as it is")
    XCTAssertFalse(a.live.updateRequired)
  }

  func testAnAccountOnANewerFormatStopsSyncOnceAndKeepsWhatWasntSent() async throws {
    try await a.start()
    var notices = 0
    a.live.onUpdateRequired = { notices += 1 }
    server.accountFormat = LiveSyncFormat.current + 1
    let work = Fixture.workspace("Work", in: a.library)
    let pushes = server.pushes
    try await a.round()
    XCTAssertTrue(a.live.updateRequired)
    XCTAssertEqual(a.live.lastError, LiveUpdateRequired().errorDescription, "Settings › Account says why")
    XCTAssertEqual(server.pushes, pushes, "nothing of it went in")
    XCTAssertNotNil(a.live.state.pending["\(LiveSyncRecords.workspace)/\(work.id.uuidString)"], "the workspace waits in the ledger")

    // Stopped: later rounds ask the server nothing, and say it once.
    let requests = server.requests.count
    _ = Fixture.workspace("Home", in: a.library)
    try await a.round()
    try await a.round()
    XCTAssertEqual(server.requests.count, requests, "no push or pull while stopped")
    XCTAssertEqual(notices, 1)
    // Sync turned off and on again (the same account): still stopped, and Settings still says why.
    a.sync.setAutoSync([], showNotification: false)
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await a.round()
    XCTAssertTrue(a.live.updateRequired)
    XCTAssertEqual(a.live.lastError, LiveUpdateRequired().errorDescription, "the reason survives turning sync off and on")
    XCTAssertEqual(server.requests.count, requests)

    // Updated (here: the account back on this Dew's format, a new launch): what waited goes up.
    server.accountFormat = LiveSyncFormat.current
    try await a.relaunch()
    try await a.round()
    XCTAssertFalse(a.live.updateRequired)
    XCTAssertNotNil(server.row(LiveSyncRecords.workspace, work.id.uuidString), "the workspace kept through the stop reached the account")
  }

  func testTheDoorbellsNewerFormatStopsSyncWithoutAPull() async throws {
    try await a.start()
    let requests = server.requests.count
    a.live.heard(.init(epoch: a.live.state.epoch ?? 0, seq: a.live.state.cursor + 1, format: LiveSyncFormat.current + 1))
    try await a.settle()
    XCTAssertTrue(a.live.updateRequired)
    XCTAssertEqual(a.live.lastError, LiveUpdateRequired().errorDescription)
    XCTAssertEqual(server.requests.count, requests, "no pull for the new rows: stopped first")
  }
}
