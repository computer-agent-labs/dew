import os
import XCTest
@testable import DewCore

/// Engine 158 drops every saved cookie when it loads (a non-default data folder's old Keychain key). At
/// the next launch the first sync, then the first cookie check, finds none of the sites the server has, and each goes up
/// as an empty set based on the server's. The server now refuses such a wipe (`live.ts` `cookieWipe`: a push emptying 5
/// or more sites that have cookies) as stale, so the Mac takes the server's sets back; fewer empty sets (a person
/// signing out of a site, or clearing a few) go in as before. Log out of Dew sends nothing and puts nothing back.
/// Test cookies only.
@MainActor
final class LiveSyncCookieWipeTests: XCTestCase {
  private var server: FakeLiveServer!
  /// Mac X, where the account's cookies are wiped or it logs out.
  private var a: LiveMac!
  /// The account's other Mac.
  private var b: LiveMac!

  /// 6 test cookies of 5 sites (two on the first).
  private let seeded = ["sid": "t-sid", "csrf": "t-csrf", "p_beta": "t-beta", "p_gamma": "t-gamma", "p_delta": "t-delta",
                        "p_epsilon": "t-epsilon"]

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  /// A's 5 sites, up and down to B.
  private func seed() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("sid", "t-sid", domain: ".alpha.example")
    a.cookieStore.set("csrf", "t-csrf", domain: "www.alpha.example")
    for site in ["beta", "gamma", "delta", "epsilon"] { a.cookieStore.set("p_\(site)", "t-\(site)", domain: ".\(site).example") }
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(server.rows(LiveSyncRecords.cookies).count, 5, "one set per site")
    XCTAssertEqual(cookies(b), seeded)
  }

  private func cookies(_ mac: LiveMac) -> [String: String] {
    Dictionary(uniqueKeysWithValues: (mac.cookieStore.cookies[.shared] ?? [:]).values.map { ($0.name, $0.value) })
  }

  private func remove(_ domainSuffix: String, on mac: LiveMac) {
    mac.cookieStore.cookies[.shared] = mac.cookieStore.cookies[.shared]?.filter { !$0.value.domain.hasSuffix(domainSuffix) }
  }

  /// The server's cookie rows: id, sequence number and how many cookies.
  private func rows(_ server: FakeLiveServer) -> [String] {
    server.rows(LiveSyncRecords.cookies).map { "\($0.id) \($0.seq) \(($0.fields["cookies"] as? [Any])?.count ?? -1)" }.sorted()
  }

  private func pendingSets(_ mac: LiveMac) -> Int { mac.live.state.pending.keys.filter { $0.hasPrefix(LiveSyncRecords.cookies + "/") }.count }

  /// The Mac quits, its cookies go (158's load), and it launches: the first sync, then the first cookie check.
  private func wipeAndRelaunch(_ mac: LiveMac) async throws {
    mac.clock += 60
    mac.sync.setAutoSync([], showNotification: false)
    mac.cookieStore.cookies = [:]
    try await mac.relaunch()
    for _ in 0..<400 where pendingSets(mac) == 0 { try await Task.sleep(for: .milliseconds(5)) }
    try await mac.settle()
  }

  /// The server from before the refusal takes the wipe: every set becomes empty, and B's cookies go.
  func testAWipeAtLaunchSpreadsOnTheServerFromBeforeTheRefusal() async throws {
    server.refusesCookieWipes = false
    try await seed()
    let seededAt = server.rows(LiveSyncRecords.cookies).compactMap { $0.times["cookies"] }.max() ?? 0
    try await wipeAndRelaunch(a)
    XCTAssertEqual(pendingSets(a), 5, "the first cookie check at launch found every site gone")
    try await a.round()
    let after = server.rows(LiveSyncRecords.cookies)
    XCTAssertEqual(after.filter { ($0.fields["cookies"] as? [Any])?.isEmpty == true }.count, 5, "every set on the server is empty")
    XCTAssertTrue(after.allSatisfy { ($0.times["cookies"] ?? 0) > seededAt && $0.device == "mac-a" }, "A's, and newer")
    try await b.round()
    XCTAssertEqual(cookies(b), [:], "B's cookies go")
  }

  func testAWipeAtLaunchIsRefusedAndTheMacTakesTheServersSetsBack() async throws {
    try await seed()
    let before = rows(server)
    try await wipeAndRelaunch(a)
    XCTAssertEqual(pendingSets(a), 5)
    try await a.round()
    XCTAssertEqual(rows(server), before, "the server's sets are untouched")
    XCTAssertEqual(cookies(a), seeded, "A's cookies come back")
    XCTAssertFalse(a.live.state.hasPending)
    await a.live.checkCookies()
    XCTAssertFalse(a.live.state.hasPending, "and its next check has nothing to send")
    try await b.round()
    XCTAssertEqual(cookies(b), seeded, "B keeps its own")
  }

  /// A person signing out of a site (its cookies all gone), on an app that marks nothing: the empty set goes in and the
  /// site's cookies go on the other Mac, and never come back here. So does clearing up to 4 sites at once.
  func testSigningOutOfOneSiteOrClearingUpToFourStillSyncs() async throws {
    try await seed()
    a.clock += 20
    remove("alpha.example", on: a)
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertNil(cookies(b)["sid"], "B is signed out of the site too")
    XCTAssertNil(cookies(b)["csrf"])
    XCTAssertEqual(cookies(b)["p_beta"], "t-beta", "another site's set is its own")
    for _ in 0..<3 {
      await a.live.checkCookies()
      try await a.round(after: 300)
    }
    XCTAssertNil(cookies(a)["sid"], "and it stays signed out here")
    // Three more at once (4 sites in all, under a wipe).
    for site in ["beta", "gamma", "delta"] { remove("\(site).example", on: a) }
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(cookies(b), ["p_epsilon": "t-epsilon"])
    XCTAssertEqual(cookies(a), ["p_epsilon": "t-epsilon"])
  }

  /// Until the app marks a clear made on purpose (`cleared`, a follow-up), "Clear data (all websites)", or 5 or more sites
  /// cleared at once, looks like a wipe to the server: refused, the sets come back on this Mac, and the other Macs keep
  /// theirs.
  func testClearingAllWebsitesIsTakenForAWipeUntilTheAppMarksIt() async throws {
    try await seed()
    a.clock += 20
    a.cookieStore.cookies = [:]
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(cookies(a), seeded, "they come back here")
    try await b.round()
    XCTAssertEqual(cookies(b), seeded)
  }

  /// Log out of Dew: live sync stops before anything else, so no cookie check runs and nothing goes up for the account;
  /// nothing is written into this Mac's cookies either, after a relaunch and 6 minutes of cookie checks. (The app then
  /// opens another folder, with other cookies: `sync-cookie-signout` E2E.) The account's other Mac keeps its cookies.
  func testLoggingOutOfDewSendsNothingAndPutsNothingBack() async throws {
    try await seed()
    // Sync follows the account, as the app wires it (`AppState+Sync`): a sign-out turns live sync off.
    a.sync.start()
    let before = rows(server), pushes = server.pushes
    a.backend.account.logOut()
    XCTAssertFalse(a.live.isActive, "live sync stops at the sign-out")
    let kept = cookies(a)
    try await a.relaunch()
    XCTAssertFalse(a.live.isActive, "and stays off after a relaunch, signed out")
    // 6¼ minutes of cookie checks, every 5 seconds.
    for _ in 0..<75 {
      await a.live.checkCookies()
      try await a.round(after: 5)
    }
    XCTAssertEqual(server.pushes, pushes, "nothing went up for the account")
    XCTAssertEqual(rows(server), before)
    XCTAssertEqual(cookies(a), kept, "nothing was written into this Mac's cookies")
    try await b.round()
    XCTAssertEqual(cookies(b), seeded, "the account's other Mac keeps its cookies")
  }

  /// The sign-out lands while A's wipe is on its way up: the server's answer (refused, with A's sets) comes after it and
  /// writes nothing. Then B signs in on this Mac, here on the same cookie store (the worst case: the app opens a folder
  /// with other cookies), and syncs for 6 minutes: none of A's cookies are applied, none go up to B's account, and A's
  /// sets stay as they were on A's account and its other Mac.
  func testARefusedWipeAnsweredAfterLogOutPutsNothingBackAndTheNextAccountGetsNoneOfIt() async throws {
    try await seed()
    a.sync.start()
    let before = rows(server)
    try await wipeAndRelaunch(a)
    XCTAssertEqual(pendingSets(a), 5)
    nonisolated(unsafe) let account = a.backend.account
    let once = OSAllocatedUnfairLock(initialState: false)
    server.beforePush = {
      guard once.withLock({ (done: inout Bool) -> Bool in defer { done = true }; return !done }) else { return }
      await MainActor.run { account.logOut() }
    }
    try await a.round()
    server.beforePush = nil
    XCTAssertFalse(account.isSignedIn)
    XCTAssertFalse(a.live.isActive, "live sync stopped at the sign-out")
    XCTAssertEqual(rows(server), before, "refused: A's sets stay on the server")
    XCTAssertEqual(cookies(a), [:], "nothing of A's comes back after the sign-out")
    for _ in 0..<10 {
      await a.live.checkCookies()
      try await a.round(after: 5)
    }
    XCTAssertEqual(cookies(a), [:])

    let accountB = FakeLiveServer()
    let x = await LiveMac("mac-a", server: accountB, clock: a.clock, cookieStore: a.cookieStore)
    x.cookieStore.set("b_sid", "t-b", domain: ".bsite.example")
    try await x.start()
    for _ in 0..<75 {
      await x.live.checkCookies()
      try await x.round(after: 5)
    }
    XCTAssertEqual(cookies(x), ["b_sid": "t-b"], "only B's cookies on this Mac")
    XCTAssertEqual(accountB.rows(LiveSyncRecords.cookies).map(\.id), ["personal/bsite.example"], "none of A's sites went to B's account")
    XCTAssertEqual(rows(server), before, "A's account is untouched")
    try await b.round()
    XCTAssertEqual(cookies(b), seeded, "A's other Mac keeps its cookies")
  }
}
