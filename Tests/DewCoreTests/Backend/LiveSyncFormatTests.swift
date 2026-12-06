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

  // MARK: Format 2: nothing of this Mac's goes up before the server knows it

  /// Format 2's names before (Dew Agent's earlier ones) are never written: on a server that knows only format 1, a Mac on
  /// format 2 sends nothing of the model's and keeps it in the ledger, while it still takes in what other Macs send. Once
  /// the server knows format 2, what waited goes up and raises the account (Macs on format 1 stop there).
  func testNothingGoesUpUntilTheServerKnowsFormat2() async throws {
    server.formatsKnown = 1
    try await a.start()
    let work = Fixture.workspace("Work", in: a.library)
    try await a.round()
    try await a.round()
    XCTAssertEqual(a.live.state.wireFormat, 1)
    XCTAssertNil(server.row(LiveSyncRecords.workspace, work.id.uuidString), "nothing of the model went up")
    XCTAssertNotNil(a.live.state.pending["\(LiveSyncRecords.workspace)/\(work.id.uuidString)"], "it waits in the ledger")
    XCTAssertLessThan(server.accountFormat, 2)
    server.inject(LiveSyncRecords.settings, LiveSyncRecords.dewAgentID, device: "other-mac", create: true,
                  fields: ["tidyInstructions": "By topic"])
    try await a.round()
    XCTAssertEqual(a.backend.dewAgentSettings.tidyInstructions, "By topic", "another Mac's change still comes in")

    server.formatsKnown = 2
    try await a.round()
    try await a.round()
    XCTAssertEqual(a.live.state.wireFormat, 2)
    XCTAssertNotNil(server.row(LiveSyncRecords.workspace, work.id.uuidString), "what waited went up")
    XCTAssertEqual(server.accountFormat, 2)
    XCTAssertFalse(a.live.updateRequired)
  }

  /// Dew Agent's settings record and its AI switches under their earlier names (an account a Mac on format 2 hasn't
  /// moved yet, known only by their digests: stand-ins here) read as theirs now, and the Mac on format 2 moves them once:
  /// the record goes up under its id now with the fields under their names now, and goes under its earlier id.
  func testDewAgentsRecordUnderItsEarlierNamesReadsAndMovesOnce() async throws {
    let earlierID = standIn("earlier-agent", for: EarlierNames.agentID)
    let chat = try XCTUnwrap(EarlierNames.agentSwitches.first { $0.value == AIFeature.chat.key }?.key)
    let earlierChat = standIn("earlierChat", for: chat)
    try await a.start()
    server.inject(LiveSyncRecords.settings, earlierID, device: "old-mac", create: true, fields: [earlierChat: false, "tidyInstructions": "By project"])
    for _ in 0..<3 { try await a.round() }
    XCTAssertFalse(a.backend.ai.isSwitchedOn(.chat), "the earlier field is the switch")
    XCTAssertEqual(a.backend.dewAgentSettings.tidyInstructions, "By project", "the earlier record is Dew Agent's")
    let moved = try XCTUnwrap(server.row(LiveSyncRecords.settings, LiveSyncRecords.dewAgentID))
    XCTAssertEqual(moved.fields[AIFeature.chat.key] as? Bool, false, "under its name now")
    XCTAssertNil(moved.fields[earlierChat])
    XCTAssertEqual(moved.fields["tidyInstructions"] as? String, "By project")
    XCTAssertNotNil(server.row(LiveSyncRecords.settings, earlierID)?.deletedAt, "and gone under its earlier id")
    XCTAssertEqual(server.accountFormat, 2)

    let seqs = [server.row(LiveSyncRecords.settings, LiveSyncRecords.dewAgentID)?.seq, server.row(LiveSyncRecords.settings, earlierID)?.seq]
    try await a.relaunch()
    for _ in 0..<2 { try await a.round() }
    XCTAssertEqual([server.row(LiveSyncRecords.settings, LiveSyncRecords.dewAgentID)?.seq, server.row(LiveSyncRecords.settings, earlierID)?.seq],
                   seqs, "the move is done once")
  }

  // MARK: Format 1 only once the server knows it

  private let favorite = LiveSyncRecords.favorite, applet = EarlierNames.favoriteCollection

  /// A Mac with a favorite and a pinned page, synced once.
  private func favoriteAndPinnedPage(on mac: LiveMac) -> (favorite: BrowserTab, page: BrowserTab) {
    let w = Fixture.workspace("Plans", in: mac.library)
    let page = Fixture.tab("https://plan.example/next", title: "Plan", in: w)
    page.pinned = true
    page.pinnedURL = URL(string: "https://plan.example")
    let mail = BrowserTab(url: URL(string: "https://mail.example")!, title: "Mail")
    mac.library.insertFavorite(mail, in: .shared)
    return (mail, page)
  }

  /// On a server from before format 1 (it neither says which formats it knows nor seals `favorite` or `pinnedUrl`), a Mac
  /// writes the names before and leaves the account on 0, so a Mac on an older Dew keeps syncing. Once the server knows
  /// format 1, two Macs move the account at once: each item ends up once under its name now and gone under its name
  /// before, both Macs keep it once, and running again changes nothing.
  func testTheNamesBeforeUntilTheServerKnowsFormat1ThenTwoMacsMoveTheAccountOnce() async throws {
    onSyncFormat1()
    server.formatsKnown = nil
    let b = await LiveMac("mac-b", server: server)
    let (mail, page) = favoriteAndPinnedPage(on: a)
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()
    XCTAssertEqual(server.accountFormat, 0, "nothing raised the account")
    XCTAssertTrue(server.rows(favorite).isEmpty, "nothing under the names now")
    XCTAssertEqual(server.row(applet, mail.id.uuidString)?.fields["url"] as? String, "https://mail.example", "the favorite under applet")
    let before = try XCTUnwrap(server.row(LiveSyncRecords.page, page.id.uuidString))
    XCTAssertEqual(before.fields["locked"] as? Bool, true)
    XCTAssertEqual(before.fields["lockedUrl"] as? String, "https://plan.example")
    XCTAssertNil(before.fields["pinned"])
    XCTAssertNil(before.fields["pinnedUrl"])
    XCTAssertEqual(b.library.allFavorites.first { $0.id == mail.id }?.title, "Mail", "B reads it")
    XCTAssertEqual(b.library.allTabs.first { $0.id == page.id }?.pinnedURL?.absoluteString, "https://plan.example")
    // An edit on B, still under the names before.
    let onB = try XCTUnwrap(b.library.allFavorites.first { $0.id == mail.id })
    onB.overriddenTitle = "Inbox"
    try await b.round()
    XCTAssertEqual(server.row(applet, mail.id.uuidString)?.fields["overriddenTitle"] as? String, "Inbox")
    XCTAssertTrue(server.rows(favorite).isEmpty)

    // The server knows format 1 now: both Macs move the account at the same time.
    server.formatsKnown = 1
    let macA: LiveMac = a
    let first = Task { try await macA.round() }, second = Task { try await b.round() }
    try await first.value
    try await second.value
    for _ in 0..<2 {
      try await a.round()
      try await b.round()
    }
    XCTAssertEqual(server.accountFormat, 1)
    let moved = try XCTUnwrap(server.row(favorite, mail.id.uuidString), "the favorite under favorite")
    XCTAssertNil(moved.deletedAt)
    XCTAssertEqual(moved.fields["url"] as? String, "https://mail.example")
    XCTAssertEqual(moved.fields["overriddenTitle"] as? String, "Inbox", "B's edit moved with it")
    XCTAssertNotNil(server.row(applet, mail.id.uuidString)?.deletedAt, "and gone under applet")
    let after = try XCTUnwrap(server.row(LiveSyncRecords.page, page.id.uuidString))
    XCTAssertEqual(after.fields["pinned"] as? Bool, true)
    XCTAssertEqual(after.fields["pinnedUrl"] as? String, "https://plan.example")
    for mac in [a!, b] {
      XCTAssertEqual(mac.library.allFavorites.filter { $0.id == mail.id }.count, 1, "\(mac.deviceID) keeps it once")
      XCTAssertEqual(mac.library.allFavorites.first { $0.id == mail.id }?.overriddenTitle, "Inbox")
      let tab = mac.library.allTabs.first { $0.id == page.id }
      XCTAssertTrue(tab?.pinned == true && tab?.pinnedURL?.absoluteString == "https://plan.example")
      XCTAssertEqual(mac.live.state.wireFormat, 1)
    }

    // Run again: nothing more goes up.
    let seqs = [server.row(favorite, mail.id.uuidString)?.seq, server.row(applet, mail.id.uuidString)?.seq,
                server.row(LiveSyncRecords.page, page.id.uuidString)?.seq]
    try await a.relaunch()
    try await b.relaunch()
    for _ in 0..<2 {
      try await a.round()
      try await b.round()
    }
    XCTAssertEqual([server.row(favorite, mail.id.uuidString)?.seq, server.row(applet, mail.id.uuidString)?.seq,
                    server.row(LiveSyncRecords.page, page.id.uuidString)?.seq], seqs, "the move is done once")
  }

  /// An account already on format 1 (another Mac's, through a server that knows it) is written in 1 whatever the server
  /// says: its refusal of this Mac's format 0 (`426`) is the server's word, and the doorbell's ring says so too. Neither
  /// pauses sync.
  func testAnAccountAlreadyOnFormat1IsWrittenIn1() async throws {
    onSyncFormat1()
    server.formatsKnown = nil
    _ = favoriteAndPinnedPage(on: a)
    try await a.start()
    try await a.round()
    XCTAssertEqual(a.live.state.wireFormat, 0)
    server.accountFormat = 1
    Fixture.workspace("Later", in: a.library)
    try await a.round()
    try await a.round()
    XCTAssertFalse(a.live.updateRequired, "not paused")
    XCTAssertEqual(a.live.state.wireFormat, 1)
    XCTAssertFalse(server.rows(favorite).isEmpty, "moved")
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).contains { $0.fields["title"] as? String == "Later" }, "and what waited went up")

    let c = await LiveMac("mac-c", server: { let s = FakeLiveServer(); s.formatsKnown = 1; return s }())
    try await c.start()
    XCTAssertEqual(c.live.state.wireFormat, 1, "a server that knows format 1 says so on the first page")
    let d = await LiveMac("mac-d", server: { let s = FakeLiveServer(); s.formatsKnown = nil; return s }())
    try await d.start()
    XCTAssertEqual(d.live.state.wireFormat, 0)
    d.live.heard(.init(epoch: d.live.state.epoch ?? 0, seq: d.live.state.cursor, format: 1))
    XCTAssertEqual(d.live.state.wireFormat, 1, "the doorbell's account on 1")
    XCTAssertFalse(d.live.updateRequired)
  }
}
