import XCTest
import os
@testable import DewCore

/// The server deletes an account's cookie sets once none of its Macs syncs cookies (`live.ts` `clearCookies`), outright:
/// no tombstones, so each Mac's copy still has them. Once its answers say when (`cookiesCleared`), a Mac sends back each
/// set it still has unchanged, as it was (the server's value and time, `base` that time), so the account's sets are
/// whole again for a new Mac and the phone; a newer set on the server refuses it, and this Mac takes that one. A
/// download of everything keeps those sets and sends them back the same way, not as new sets made now. Test cookies only.
@MainActor
final class LiveSyncCookiesClearedTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!
  private let sites = ["alpha", "beta", "gamma", "delta", "epsilon"]

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  /// A's 5 sites, up and down to B; then both turn Cookies off and the server deletes the sets. Returns each set's row
  /// as it was: id, its cookies, its time.
  private func seedAndClear() async throws -> [String: String] {
    try await a.start()
    try await b.start()
    for site in sites { a.cookieStore.set("c_\(site)", "t-\(site)", domain: ".\(site).example") }
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("c_alpha"), "t-alpha")
    let before = sets()
    XCTAssertEqual(before.count, 5)
    for mac in [a!, b!] {
      mac.sync.setAutoSync([.session], showNotification: false)
      try await mac.round()
    }
    server.clearCookies(at: a.clock * 1000)
    XCTAssertEqual(sets(), [:])
    return before
  }

  /// The server's cookie sets: id → "device cookies time".
  private func sets() -> [String: String] {
    Dictionary(uniqueKeysWithValues: server.rows(LiveSyncRecords.cookies).filter { $0.deletedAt == nil }.map { row in
      let values = (row.fields["cookies"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String }.sorted()
      return (row.id, "\(values) \(Int(row.times["cookies"] ?? -1))")
    })
  }

  private func devices() -> Set<String> { Set(server.rows(LiveSyncRecords.cookies).map(\.device)) }

  func testAMacTurningCookiesOnSendsBackItsSetsAsTheyWere() async throws {
    let before = try await seedAndClear()
    a.clock += 60
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await a.round()
    XCTAssertTrue(server.saysCookiesCleared)
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sets(), before, "each set again, with the time it had")
    XCTAssertEqual(devices(), ["mac-a"])
    XCTAssertFalse(a.live.state.hasPending, "taken: nothing left to send")
    await a.live.checkCookies()
    XCTAssertFalse(a.live.state.hasPending, "and the next check sends nothing")
    // B, Cookies still off, has them already as they were: B turning Cookies on sends nothing back.
    try await b.round()
    b.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await b.round()
    await b.live.checkCookies()
    XCTAssertFalse(b.live.state.hasPending)
    XCTAssertEqual(b.cookieStore.value("c_alpha"), "t-alpha")
  }

  /// A newer set reached the server before the one sent back: the server keeps it, and this Mac takes it.
  func testASetSentBackOverANewerOneGivesWay() async throws {
    let before = try await seedAndClear()
    a.clock += 60
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await a.round()
    await a.live.checkCookies()
    let pending = a.live.state.pending.keys.filter { $0.hasPrefix(LiveSyncRecords.cookies + "/") }
    XCTAssertEqual(pending.count, 5, "every set, going back")
    // Another Mac signs in to alpha again meanwhile.
    let newer = (a.clock + 30) * 1000
    server.inject(LiveSyncRecords.cookies, "personal/alpha.example", device: "mac-c",
                  fields: ["cookies": [["name": "c_alpha", "value": "t-alpha-new", "domain": ".alpha.example", "path": "/",
                                        "expires": (Date().timeIntervalSince1970 / 86_400).rounded(.up) * 86_400 + 86_400 * 30,
                                        "secure": true]]], at: newer)
    try await a.round()
    XCTAssertEqual(sets()["personal/alpha.example"], "[\"t-alpha-new\"] \(Int(newer))", "the newer set stays")
    XCTAssertEqual(sets().filter { $0.key != "personal/alpha.example" }, before.filter { $0.key != "personal/alpha.example" })
    XCTAssertEqual(a.cookieStore.value("c_alpha"), "t-alpha-new", "A takes it")
    XCTAssertFalse(a.live.state.hasPending)
  }

  /// A Mac that downloads everything again (its cursor under the floor) after the deletion keeps the sets the server
  /// says it deleted, and sends them back with their own times: not as new sets made now, which would win over a newer
  /// change another Mac hasn't sent yet. Also when a cookie check made them changes to send back while the download ran;
  /// a site signed out of then stays signed out.
  func testADownloadOfEverythingSendsTheSetsBackWithTheirOwnTimes() async throws {
    for row in ["no check during the download", "a check during the download", "a sign-out during the download"] {
      if row != "no check during the download" {
        server = FakeLiveServer()
        a = await LiveMac("mac-a", server: server)
        b = await LiveMac("mac-b", server: server)
      }
      var before = try await seedAndClear()
      // A, Cookies on again, quiet for a while: a tombstone it never pulled is pruned meanwhile.
      a.sync.setAutoSync([.session, .cookies], showNotification: false)
      a.clock += 90 * 86_400
      server.inject("page", "P1", device: "mac-b", create: true, fields: ["title": "Gone"], at: a.clock * 1000)
      server.injectDelete("page", "P1", device: "mac-b", at: a.clock * 1000 + 1)
      server.pruneTombstones()
      let mac = a!, check = row != "no check during the download", signOut = row == "a sign-out during the download"
      let held = OSAllocatedUnfairLock(initialState: false)
      server.beforePull = {
        guard check, held.withLock({ (done: inout Bool) -> Bool in defer { done = true }; return !done }) else { return }
        // The download's page on its way: a cookie check makes the sets changes to send back, and with a sign-out
        // meanwhile, the next one finds the site's cookies gone.
        await Task { @MainActor in
          await mac.live.checkCookies()
          XCTAssertEqual(mac.live.state.pending.values.filter { $0.restore == true }.count, 5, "\(row): going back")
          if signOut {
            mac.cookieStore.cookies[.shared] = mac.cookieStore.cookies[.shared]?.filter { $0.value.name != "c_alpha" }
            await mac.live.checkCookies()
          }
        }.value
      }
      try await a.round()
      server.beforePull = nil
      XCTAssertEqual(held.withLock { $0 }, check, row)
      let kept = a.live.state.base.keys.filter { $0.hasPrefix(LiveSyncRecords.cookies + "/") && a.live.state.base[$0]?.isDeleted == false }
      XCTAssertEqual(kept.count, signOut ? 4 : 5, "\(row): the sets stay in A's copy")
      await a.live.checkCookies()
      try await a.round()
      if signOut { before["personal/alpha.example"] = nil }
      XCTAssertEqual(sets(), before, "\(row): each set with the time it had")
      XCTAssertEqual(a.cookieStore.value("c_alpha"), signOut ? nil : "t-alpha", row)
      guard !signOut else { continue }
      // B signed in to alpha again while sync was off: newer than the set A sent back, it wins.
      b.cookieStore.set("c_alpha", "t-alpha-b", domain: ".alpha.example")
      b.sync.setAutoSync([.session, .cookies], showNotification: false)
      await b.live.checkCookies()
      try await b.round()
      try await a.round()
      XCTAssertEqual(sets()["personal/alpha.example"]?.hasPrefix("[\"t-alpha-b\"]"), true, "\(row): B's newer sign-in stays")
      XCTAssertEqual(a.cookieStore.value("c_alpha"), "t-alpha-b", "\(row): A takes it")
    }
  }

}
