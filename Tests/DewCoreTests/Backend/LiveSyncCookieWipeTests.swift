import os
import XCTest
@testable import DewCore

/// When an engine drops every saved cookie as it loads (a non-default data folder's old Keychain key, as engine 158
/// did), at the next launch the first sync, then the first cookie check, finds none of the sites the server has, and
/// each goes up as an empty set based on the server's. The server now refuses such a wipe (`live.ts` `cookieWipe`: a
/// push emptying 5 or more sites that have cookies) as stale, so the Mac takes the server's sets back; fewer empty sets
/// (a person signing out of a site, or clearing a few) go in as before. A clear the person makes on purpose (Clear
/// data) goes up marked `cleared`, which the server takes however many sites it empties. Log out of Dew sends nothing
/// and puts nothing back. Test cookies only.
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

  /// A's 5 sites on a sealed account (encrypted sync): A seals with a key B shares, then the sets go up sealed, each with
  /// its readable `empty` beside it, and reach B.
  private func sealedSeed() async throws {
    let keys = MemorySyncKeyStore()
    a.configureLive = { live in live.keyStore = keys; live.sealsHistory = true }
    b.configureLive = { live in live.keyStore = keys }
    try await a.start()
    for _ in 0..<4 { try await a.round() }
    try await b.start()
    a.cookieStore.set("sid", "t-sid", domain: ".alpha.example")
    a.cookieStore.set("csrf", "t-csrf", domain: "www.alpha.example")
    for site in ["beta", "gamma", "delta", "epsilon"] { a.cookieStore.set("p_\(site)", "t-\(site)", domain: ".\(site).example") }
    await a.live.checkCookies()
    for _ in 0..<3 { try await a.round(); try await b.round() }
    let sets = server.rows(LiveSyncRecords.cookies).filter { $0.deletedAt == nil }
    XCTAssertEqual(sets.count, 5)
    XCTAssertTrue(sets.allSatisfy { ($0.fields["cookies"] as? String)?.hasPrefix("e1.") == true && $0.fields["empty"] as? Bool == false },
                  "sealed, each with its flag")
    XCTAssertEqual(cookies(b), seeded)
  }

  /// On a sealed account the server can't see inside the sets: the readable `empty` beside each still finds the wipe.
  func testAWipeAtLaunchIsRefusedOnASealedAccountToo() async throws {
    try await sealedSeed()
    let before = rows(server)
    try await wipeAndRelaunch(a)
    XCTAssertEqual(pendingSets(a), 5)
    try await a.round()
    XCTAssertEqual(rows(server), before, "the server's sets are untouched")
    XCTAssertEqual(cookies(a), seeded, "A's cookies come back")
    try await b.round()
    XCTAssertEqual(cookies(b), seeded, "B keeps its own")
  }

  func testAWipeAtLaunchIsRefusedAndTheMacTakesTheServersSetsBack() async throws {
    try await seed()
    let before = rows(server)
    try await wipeAndRelaunch(a)
    XCTAssertEqual(pendingSets(a), 5)
    try await a.round()
    XCTAssertEqual(marked(server), [], "a wipe the cookie check found is never marked")
    XCTAssertEqual(rows(server), before, "the server's sets are untouched")
    XCTAssertEqual(cookies(a), seeded, "A's cookies come back")
    XCTAssertFalse(a.live.state.hasPending)
    await a.live.checkCookies()
    XCTAssertFalse(a.live.state.hasPending, "and its next check has nothing to send")
    try await b.round()
    XCTAssertEqual(cookies(b), seeded, "B keeps its own")
  }

  /// A page restored at launch set a cookie of its own on one more site before the check (signed out there): that set
  /// goes up beside the wipe and is refused with it, and the server's set comes back over the newer cookie, though it's
  /// one this Mac sent itself.
  func testAWipesOtherRefusedSetComesBackOverACookieSetSince() async throws {
    try await seed()
    a.cookieStore.set("zsid", "t-zeta", domain: ".zeta.example")
    await a.live.checkCookies()
    try await a.round()
    a.clock += 60
    a.sync.setAutoSync([], showNotification: false)
    a.cookieStore.cookies = [:]
    a.cookieStore.set("zsid", "signed-out", domain: ".zeta.example")
    try await a.relaunch()
    for _ in 0..<400 where pendingSets(a) == 0 { try await Task.sleep(for: .milliseconds(5)) }
    try await a.settle()
    XCTAssertEqual(pendingSets(a), 6)
    try await a.round()
    XCTAssertEqual(a.cookieStore.value("zsid"), "t-zeta", "the server's set comes back")
    XCTAssertEqual(a.cookieStore.value("sid"), "t-sid")
  }

  /// A person signing out of a site (its cookies all gone), which is never marked: the empty set goes in and the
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
    // Three more sites at once.
    for site in ["beta", "gamma", "delta"] { remove("\(site).example", on: a) }
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(cookies(b), ["p_epsilon": "t-epsilon"])
    XCTAssertEqual(cookies(a), ["p_epsilon": "t-epsilon"])
    XCTAssertEqual(marked(server), [], "none of it marked")
  }

  /// Preferences › Websites › Clear data, as the app does it (`AppState.clearWebsiteData`): the engine clears, then live
  /// sync hears it was the person's (`sites` nil: every website of Personal).
  private func clearOnPurpose(_ sites: [String]?, on mac: LiveMac) async {
    if let sites {
      let wanted = Set(sites.map { WebsiteDataCatalog.site(ofCookieDomain: $0) ?? $0 })
      mac.cookieStore.cookies[.shared] = mac.cookieStore.cookies[.shared]?.filter { !WebsiteDataCatalog.cookie(domain: $0.value.domain, isIn: wanted) }
    } else {
      mac.cookieStore.cookies[.shared] = [:]
    }
    mac.live.websiteDataCleared(profile: mac.library.profile(withID: nil)!, sites: sites)
    await mac.live.checkCookies()
  }

  private func marked(_ server: FakeLiveServer) -> [String] { server.cookieSetsPushed.filter(\.cleared).map(\.id).sorted() }

  /// "Clear data (all websites)": every site's empty set goes up marked `cleared`, the server takes them (5, enough to be
  /// a wipe unmarked), and the account's other Mac loses those cookies too. They stay gone here.
  func testClearingAllWebsitesOnPurposeGoesThroughAndReachesTheOtherMac() async throws {
    try await seed()
    a.clock += 20
    await clearOnPurpose(nil, on: a)
    try await a.round()
    XCTAssertEqual(marked(server), ["alpha", "beta", "delta", "epsilon", "gamma"].map { "personal/\($0).example" })
    XCTAssertEqual(rows(server).map { $0.hasSuffix(" 0") }, Array(repeating: true, count: 5), "every set on the server is empty")
    XCTAssertEqual(cookies(a), [:], "nothing comes back here")
    try await b.round()
    XCTAssertEqual(cookies(b), [:], "the other Mac's go too")
    for _ in 0..<3 {
      await a.live.checkCookies()
      try await a.round(after: 300)
    }
    XCTAssertEqual(cookies(a), [:])
    XCTAssertFalse(a.live.state.hasPending)
  }

  /// Clear data (all websites) on a sealed account: the 5 empty sets go up sealed, marked `cleared` and `empty`, and the
  /// server takes them as the person's clear, not a wipe; the other Mac's cookies go too.
  func testClearingAllWebsitesOnPurposeGoesThroughOnASealedAccountToo() async throws {
    try await sealedSeed()
    a.clock += 20
    await clearOnPurpose(nil, on: a)
    try await a.round()
    XCTAssertEqual(marked(server).count, 5, "each set marked cleared")
    let sets = server.rows(LiveSyncRecords.cookies).filter { $0.deletedAt == nil }
    XCTAssertTrue(sets.allSatisfy { ($0.fields["cookies"] as? String)?.hasPrefix("e1.") == true && $0.fields["empty"] as? Bool == true },
                  "every set on the server is empty, still sealed")
    XCTAssertEqual(cookies(a), [:], "nothing comes back here")
    try await b.round()
    XCTAssertEqual(cookies(b), [:], "the other Mac's go too")
  }

  /// Clear data (all websites), then a quit before the push: the marked sets are kept with live sync's state and go in
  /// after the launch.
  func testAClearStillGoesInAfterARelaunch() async throws {
    try await seed()
    a.clock += 20
    await clearOnPurpose(nil, on: a)
    XCTAssertEqual(a.live.state.pending.values.filter { $0.cleared == true }.count, 5)
    try await a.relaunch()
    try await a.round()
    XCTAssertEqual(marked(server).count, 5)
    XCTAssertEqual(cookies(a), [:])
    try await b.round()
    XCTAssertEqual(cookies(b), [:])
  }

  /// "Clear data (N websites)" with 5 chosen sites: only those sets are marked.
  func testClearingFiveChosenSitesOnPurposeGoesThrough() async throws {
    try await seed()
    a.clock += 20
    await clearOnPurpose(["alpha.example", "beta.example", "gamma.example", "delta.example", "epsilon.example"], on: a)
    try await a.round()
    XCTAssertEqual(marked(server).count, 5)
    try await b.round()
    XCTAssertEqual(cookies(b), [:])
    XCTAssertEqual(cookies(a), [:])
  }

  /// The person clears 2 sites while the engine loses every other one in the same run (as 158 did): only the 2 cleared go
  /// up marked and in; the 8 lost are still a wipe, refused and restored here, and the other Mac keeps them.
  func testAClearAmidAWipeMarksOnlyTheClearedSites() async throws {
    try await seed()
    for site in ["zeta", "eta", "theta", "iota", "kappa"] { a.cookieStore.set("p_\(site)", "t-\(site)", domain: ".\(site).example") }
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    let all = cookies(b)
    XCTAssertEqual(all.count, 11)
    a.clock += 20
    a.cookieStore.cookies = [:]
    // The browser can select a storage-only host finer than the legacy cookie groups.
    await clearOnPurpose(["alpha.example", "beta.example", "closed.gamma.example"], on: a)
    try await a.round()
    XCTAssertEqual(marked(server), ["personal/alpha.example", "personal/beta.example"])
    var kept = all
    for name in ["sid", "csrf", "p_beta"] { kept[name] = nil }
    XCTAssertEqual(cookies(a), kept, "the lost sites come back; the cleared two stay gone")
    try await b.round()
    XCTAssertEqual(cookies(b), kept, "the other Mac loses only the cleared two")
  }

  /// The person clears every website while the launch's unmarked wipe is on its way up: the wipe's refusal comes after
  /// the clear and doesn't undo it; the marked sets go in the next push, and the other Mac loses those cookies too.
  func testAClearWhileAWipeIsOnItsWayUpIsNotUndoneByTheRefusal() async throws {
    try await seed()
    try await wipeAndRelaunch(a)
    XCTAssertEqual(pendingSets(a), 5)
    nonisolated(unsafe) let mac = a!
    let once = OSAllocatedUnfairLock(initialState: false)
    server.beforePush = {
      guard once.withLock({ (done: inout Bool) -> Bool in defer { done = true }; return !done }) else { return }
      await Task { @MainActor in
        mac.live.websiteDataCleared(profile: mac.library.profile(withID: nil)!, sites: nil)
        await mac.live.checkCookies()
      }.value
    }
    try await a.round()
    server.beforePush = nil
    try await a.round()
    XCTAssertEqual(marked(server), ["alpha", "beta", "delta", "epsilon", "gamma"].map { "personal/\($0).example" })
    XCTAssertEqual(rows(server).map { $0.hasSuffix(" 0") }, Array(repeating: true, count: 5), "every set on the server is empty")
    XCTAssertEqual(cookies(a), [:], "nothing comes back here")
    try await b.round()
    XCTAssertEqual(cookies(b), [:])
  }

  /// The mark is the clear's only: spent by the first cookie check after it. A site whose cookies came back before that
  /// check (its page set them again) goes up as a set with cookies, and a later sign-out of it is unmarked.
  func testTheMarkIsSpentByTheFirstCheckAfterTheClear() async throws {
    try await seed()
    let sent = server.cookieSetsPushed.count
    a.clock += 20
    remove("alpha.example", on: a)
    a.live.websiteDataCleared(profile: a.library.profile(withID: nil)!, sites: ["alpha.example"])
    a.cookieStore.set("sid", "t-sid-2", domain: ".alpha.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(marked(server), [])
    a.clock += 20
    remove("alpha.example", on: a)
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(server.cookieSetsPushed.dropFirst(sent).map(\.cleared), [false, false], "the new set, then the sign-out, both unmarked")
    try await b.round()
    XCTAssertNil(cookies(b)["sid"])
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

  /// Clear data (all websites), then Log out of Dew at once, before the cookie check the clear asked for: nothing goes up
  /// for the account, marked or not, through a relaunch; the next account on this Mac's cookie store sends none of it.
  func testLoggingOutRightAfterAClearSendsNothing() async throws {
    try await seed()
    a.sync.start()
    let before = rows(server), pushes = server.pushes
    a.cookieStore.cookies[.shared] = [:]
    a.live.websiteDataCleared(profile: a.library.profile(withID: nil)!, sites: nil)
    a.backend.account.logOut()
    XCTAssertFalse(a.live.isActive)
    try await a.relaunch()
    for _ in 0..<10 {
      await a.live.checkCookies()
      try await a.round(after: 5)
    }
    XCTAssertEqual(server.pushes, pushes, "nothing went up for the account")
    XCTAssertEqual(rows(server), before)
    let accountB = FakeLiveServer()
    let x = await LiveMac("mac-a", server: accountB, clock: a.clock, cookieStore: a.cookieStore)
    try await x.start()
    for _ in 0..<10 {
      await x.live.checkCookies()
      try await x.round(after: 5)
    }
    XCTAssertEqual(accountB.cookieSetsPushed.count, 0, "the next account sends none of A's sites")
    try await b.round()
    XCTAssertEqual(cookies(b), seeded)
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
