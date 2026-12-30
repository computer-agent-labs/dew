import XCTest
@testable import DewCore

/// The quit's last cookie check (`LiveSyncService.cookiesAtQuit`): a sign-out just before the quit goes up then, within
/// the quit's limit; what the limit cuts off goes up at the next launch, once, and never over another Mac's newer
/// change; with Cookies sync off nothing is read or sent. Test cookies only.
@MainActor
final class LiveSyncCookiesAtQuitTests: XCTestCase {
  private var server: FakeLiveServer!
  /// The Mac that signs out and quits.
  private var a: LiveMac!
  /// The account's other Mac.
  private var b: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  /// Both Macs signed in to two sites, from A.
  private func signedIn() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("sid", "t-alpha", domain: ".alpha.example")
    a.cookieStore.set("sid2", "t-beta", domain: ".beta.example")
    await a.live.checkCookies()
    try await a.round()
    b.clock = a.clock + 1
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("sid"), "t-alpha")
    XCTAssertEqual(b.cookieStore.value("sid2"), "t-beta")
  }

  private func signOut(_ domainSuffix: String, on mac: LiveMac) {
    mac.cookieStore.cookies[.shared] = mac.cookieStore.cookies[.shared]?.filter { !$0.value.domain.hasSuffix(domainSuffix) }
  }

  private func serverSet(_ site: String) -> FakeLiveServer.Row? { server.row(LiveSyncRecords.cookies, "personal/" + site) }
  private func cookieCount(_ site: String) -> Int? { (serverSet(site)?.fields[LiveCookies.field] as? [Any])?.count }
  private func pending(_ mac: LiveMac, _ site: String) -> Bool { mac.live.state.pending["cookies/personal/" + site] != nil }
  private func pushes(_ site: String) -> Int { server.cookieSetsPushed.filter { $0.id == "personal/" + site }.count }

  /// A sign-out just before the quit goes up at the quit. A Chromium notice's check still waiting as the quit begins gives
  /// way to the quit's (canceled), and a notice during the quit starts none.
  func testASignOutJustBeforeTheQuitReachesTheOtherMacAtTheQuit() async throws {
    try await signedIn()
    a.clock += 20
    signOut("alpha.example", on: a)
    let noticeWait = Gate()
    a.live.cookieChangeSleep = { _ in await noticeWait.pass() }
    var noticeChecks = 0
    a.live.beforeCookieCheck = { noticeChecks += 1 }
    a.live.cookiesChanged()
    await noticeWait.reached.wait()
    let waiting = try XCTUnwrap(a.live.cookieChangeWork)
    let limit = QuitLimit()
    a.live.quitSleep = limit.sleep
    let sending = await a.live.cookiesAtQuit(within: .seconds(1))
    XCTAssertTrue(waiting.isCancelled, "the quit cancels the notice's check")
    a.live.cookiesChanged()
    XCTAssertEqual(a.live.cookieChangeWork, waiting, "a notice during the quit starts no check")
    noticeWait.open()
    await waiting.value
    XCTAssertEqual(noticeChecks, 0, "the notice's check never ran")
    try await XCTUnwrap(sending).value
    XCTAssertEqual(cookieCount("alpha.example"), 0, "the empty set went up at the quit")
    XCTAssertEqual(serverSet("alpha.example")?.device, "mac-a")
    XCTAssertEqual(cookieCount("beta.example"), 1, "the other site's set is untouched")
    XCTAssertFalse(pending(a, "alpha.example"))
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertNil(b.cookieStore.value("sid"), "the other Mac is signed out without waiting for A's next launch")
    XCTAssertEqual(b.cookieStore.value("sid2"), "t-beta")
  }

  /// The server doesn't answer: the quit waits for it no longer than its limit, and the sign-outs stay pending, saved
  /// with the quit's state. The next launch's first sync sends them: alpha's goes in once; beta's, over which B signed in
  /// again meanwhile, gives way to B's newer set. Offline, the quit ends at once, and the same holds.
  func testCutOffByTheLimitOrOfflineTheSignOutGoesOnceAtTheNextLaunchAndNeverOverANewerChange() async throws {
    try await signedIn()
    a.clock += 20
    signOut("alpha.example", on: a)
    signOut("beta.example", on: a)
    let limit = QuitLimit()
    a.live.quitSleep = limit.sleep
    let pushed = pushes("alpha.example")
    let reached = Reached()
    // Never answers: only the limit's cancel ends the push (a failed one, as a canceled request).
    let stuck = QuitLimit()
    server.beforePush = {
      await reached.mark()
      await stuck.sleep(.zero)
      try Task.checkCancellation()
    }
    defer { stuck.end() }
    let sending = await a.live.cookiesAtQuit(within: .seconds(1))
    let upload = try XCTUnwrap(sending, "the read found the sign-outs")
    await reached.wait()
    limit.end()
    let ended = await ends(upload)
    XCTAssertTrue(ended, "the limit ends the quit's wait")
    stuck.end()
    server.beforePush = nil
    XCTAssertEqual(cookieCount("alpha.example"), 1, "the server took nothing")
    XCTAssertTrue(pending(a, "alpha.example") && pending(a, "beta.example"), "both wait to go up")

    // Meanwhile B signs in to beta again, later than A's sign-out.
    b.clock = a.clock + 40
    b.cookieStore.set("sid2", "b-again", domain: ".beta.example")
    await b.live.checkCookies()
    try await b.round()

    a.clock = b.clock + 20
    try await a.relaunch()
    try await a.round()
    XCTAssertEqual(cookieCount("alpha.example"), 0, "the next launch sent the sign-out")
    XCTAssertEqual(pushes("alpha.example"), pushed + 1, "once")
    XCTAssertEqual(serverSet("beta.example")?.device, "mac-b", "B's newer sign-in stays")
    XCTAssertEqual(a.cookieStore.value("sid2"), "b-again", "and comes to A")
    XCTAssertFalse(pending(a, "alpha.example") || pending(a, "beta.example"))
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertNil(b.cookieStore.value("sid"))

    // Offline at the next quit: it ends without waiting out the limit.
    a.clock += 20
    a.cookieStore.set("sid", "t-alpha-2", domain: ".alpha.example")
    server.offline = true
    let offlineLimit = QuitLimit()
    a.live.quitSleep = offlineLimit.sleep
    let offlineSending = await a.live.cookiesAtQuit(within: .seconds(1))
    let offline = try XCTUnwrap(offlineSending)
    let offlineEnded = await ends(offline)
    XCTAssertTrue(offlineEnded, "offline, the quit ends before its limit")
    offlineLimit.end()
    server.offline = false
    XCTAssertTrue(pending(a, "alpha.example"), "kept for the next launch")
  }

  /// The server took the sign-out but its answer was lost as the quit ended: the next launch sends it again, and it's
  /// refused as based on an older set; A keeps the server's set, its own, and nothing changes there.
  func testASignOutTheServerTookAsTheQuitWasCutOffIsntMadeTwice() async throws {
    try await signedIn()
    a.clock += 20
    signOut("alpha.example", on: a)
    a.live.quitSleep = QuitLimit().sleep
    server.losesNextPushAnswer = true
    let sending = await a.live.cookiesAtQuit(within: .seconds(1))
    try await XCTUnwrap(sending).value
    XCTAssertEqual(cookieCount("alpha.example"), 0, "taken")
    XCTAssertTrue(pending(a, "alpha.example"), "with no answer, still pending")
    let seq = serverSet("alpha.example")?.seq
    a.clock += 20
    try await a.relaunch()
    try await a.round()
    XCTAssertEqual(serverSet("alpha.example")?.seq, seq, "no second change")
    XCTAssertFalse(pending(a, "alpha.example"))
    XCTAssertNil(a.cookieStore.value("sid"), "still signed out here")
  }

  /// A read the limit cut that comes back empty (the engine gone meanwhile) notes nothing: no site is taken as signed
  /// out. The same empty read, not cut, is the sign-outs, and they go up.
  func testAnEmptyReadCutAtTheLimitNotesNothingAndTheSameReadNotCutSendsTheSignOuts() async throws {
    try await signedIn()
    a.clock += 20
    let gate = Gate()
    gate.holdNextRead(of: a.cookieStore)
    let limit = QuitLimit()
    a.live.quitSleep = limit.sleep
    let requests = server.requests.count
    let quit = Task { await a.live.cookiesAtQuit(within: .seconds(1)) }
    await gate.reached.wait()
    limit.end()
    let cut = await quit.value
    XCTAssertNil(cut, "cut at the limit, mid-read")
    a.cookieStore.cookies[.shared] = [:]
    gate.open()
    await a.live.quitCheck?.value
    XCTAssertFalse(pending(a, "alpha.example") || pending(a, "beta.example"), "the cut read noted no sign-out")
    XCTAssertEqual(server.requests.count, requests, "and sent nothing")
    XCTAssertEqual(cookieCount("alpha.example"), 1)

    // The control, on B: the same empty read, in time.
    b.clock = a.clock + 20
    let gateB = Gate()
    gateB.holdNextRead(of: b.cookieStore)
    let limitB = QuitLimit()
    b.live.quitSleep = limitB.sleep
    defer { limitB.end() }
    let quitB = Task { await b.live.cookiesAtQuit(within: .seconds(1)) }
    await gateB.reached.wait()
    b.cookieStore.cookies[.shared] = [:]
    gateB.open()
    let sending = await quitB.value
    let upload = try XCTUnwrap(sending, "read in time, the empty read is the sign-outs")
    let ended = await ends(upload)
    XCTAssertTrue(ended)
    XCTAssertEqual(cookieCount("alpha.example"), 0)
    XCTAssertEqual(cookieCount("beta.example"), 0)
    XCTAssertEqual(serverSet("beta.example")?.device, "mac-b")
  }

  /// A clear's check under way as the quit begins (its read reaching an engine shutting down: empty) notes nothing; only
  /// the quit's own check notes, and here the limit cut it too. No site the person didn't clear is taken as signed out.
  func testACheckUnderWayAsTheQuitBeginsNotesNothing() async throws {
    try await signedIn()
    a.clock += 20
    let gate = Gate()
    gate.holdNextRead(of: a.cookieStore)
    signOut("alpha.example", on: a)
    a.live.websiteDataCleared(profile: a.library.profile(withID: nil)!, sites: ["alpha.example"])
    await gate.reached.wait()
    let limit = QuitLimit()
    limit.end()
    a.live.quitSleep = limit.sleep
    let requests = server.requests.count
    let cut = await a.live.cookiesAtQuit(within: .seconds(1))
    XCTAssertNil(cut, "the quit's read waits for the clear's, past the limit")
    a.cookieStore.cookies[.shared] = [:]
    gate.open()
    await a.live.clearCheck?.value
    await a.live.quitCheck?.value
    XCTAssertFalse(pending(a, "beta.example"), "beta, which the person didn't clear, isn't taken as signed out")
    XCTAssertFalse(pending(a, "alpha.example"))
    XCTAssertEqual(server.requests.count, requests, "nothing sent")
  }

  /// Clear data (every website) just before the quit: the quit's check notes it, each empty set marked `cleared`, so the
  /// server takes all 5 though that many unmarked would be a wipe. Its upload cut off, the marks stay pending, and the
  /// next launch sends them; the other Mac loses those cookies.
  func testAClearJustBeforeTheQuitGoesMarkedAtTheNextLaunchWhenTheQuitIsCut() async throws {
    try await a.start()
    try await b.start()
    let sites = ["alpha", "beta", "gamma", "delta", "epsilon"]
    for s in sites { a.cookieStore.set("sid", "t-\(s)", domain: ".\(s).example") }
    await a.live.checkCookies()
    try await a.round()
    b.clock = a.clock + 1
    try await b.round()
    XCTAssertEqual(b.cookieStore.cookies[.shared]?.count, 5)
    a.clock = b.clock + 20
    a.cookieStore.cookies[.shared] = [:]
    a.live.websiteDataCleared(profile: a.library.profile(withID: nil)!, sites: nil)
    let reached = Reached()
    let stuck = QuitLimit()
    server.beforePush = {
      await reached.mark()
      await stuck.sleep(.zero)
      try Task.checkCancellation()
    }
    defer { stuck.end() }
    let limit = QuitLimit()
    a.live.quitSleep = limit.sleep
    let sending = await a.live.cookiesAtQuit(within: .seconds(1))
    let upload = try XCTUnwrap(sending)
    await reached.wait()
    limit.end()
    let ended = await ends(upload)
    XCTAssertTrue(ended)
    stuck.end()
    server.beforePush = nil
    for s in sites { XCTAssertEqual(a.live.state.pending["cookies/personal/\(s).example"]?.cleared, true, "\(s): pending, marked") }

    a.clock += 20
    try await a.relaunch()
    try await a.round()
    XCTAssertEqual(server.cookieSetsPushed.filter(\.cleared).map(\.id).sorted(), sites.map { "personal/\($0).example" }.sorted())
    for s in sites { XCTAssertEqual(cookieCount("\(s).example"), 0, "\(s): taken, not refused as a wipe") }
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.cookies[.shared]?.count ?? 0, 0, "the other Mac's go too")
  }

  /// Cookies sync off: nothing is read or sent at quit. On, with nothing changed: nothing sent.
  func testNothingRunsWithCookiesSyncOffAndNothingGoesWhenNothingChanged() async throws {
    try await signedIn()
    var reads = 0
    a.cookieStore.duringRead = { reads += 1 }
    a.clock += 20
    try await a.relaunch(autoSync: [.session])
    signOut("alpha.example", on: a)
    reads = 0
    let requests = server.requests.count
    let off = await a.live.cookiesAtQuit(within: .seconds(1))
    XCTAssertNil(off)
    XCTAssertEqual(reads, 0, "no read")
    XCTAssertEqual(server.requests.count, requests, "no request")

    // B, which has the account's sets as they are.
    let pushesBefore = server.pushes
    b.live.quitSleep = QuitLimit().sleep
    let unchanged = await b.live.cookiesAtQuit(within: .seconds(1))
    XCTAssertNil(unchanged, "nothing to send")
    XCTAssertEqual(server.pushes, pushesBefore, "no push")
  }
}
