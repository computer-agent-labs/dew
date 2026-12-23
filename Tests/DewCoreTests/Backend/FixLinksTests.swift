import XCTest
@testable import DewCore

/// Fix links (`DewFix`, `FixLinksStore`, `FixOffer`): which addresses are links, the wire, what the sheet offers, and
/// what following leaves on this Mac.
@MainActor
final class FixLinksTests: XCTestCase {
  private static let token = "K7Q2M9XR4T"

  private func fixJSON(state: String = "nightly", build: Int? = 200) -> [String: Any] {
    ["token": Self.token, "url": "https://dewbrowser.com/fix/\(Self.token)", "title": "Pages slow after sleep",
     "note": build == nil ? NSNull() : "Pages stay fast after waking from sleep", "version": build == nil ? NSNull() : "0.0.160",
     "build": build as Any? ?? NSNull(), "state": state]
  }

  private func makeStore(_ transport: FakeDewTransport, token: String? = "dew_t", account: String? = "u_1",
                         build: Int? = 190) -> (FixLinksStore, UserDefaults) {
    let defaults = UserDefaults(suiteName: "FixLinksTests-\(UUID().uuidString)")!
    let api = DewAPIClient(config: DewTestConfig.config, transport: transport)
    let store = FixLinksStore(api: api, token: { token }, accountID: { account }, defaults: defaults)
    store.currentBuild = { build }
    return (store, defaults)
  }

  func testOnlyFixPagesAndDewFixAddressesAreLinks() {
    let cases: [(String, String?)] = [
      ("https://dewbrowser.com/fix/K7Q2M9XR4T", Self.token),
      ("https://www.dewbrowser.com/fix/k7q2m9xr4t/", Self.token),
      ("dew://fix/K7Q2M9XR4T", Self.token),
      ("dew://fix/K7Q2M9XR4O", "K7Q2M9XR40"),        // read the Crockford way
      ("http://dewbrowser.com/fix/K7Q2M9XR4T", nil),   // not https
      ("https://dewbrowser.com.evil.test/fix/K7Q2M9XR4T", nil),
      ("https://dewbrowser.com/fix/K7Q2M9XR4T/more", nil),
      ("https://dewbrowser.com/fix/SHORT", nil),
      ("dew://settings", nil),
      ("dew://fix/", nil),
    ]
    for (address, token) in cases {
      XCTAssertEqual(DewFixLink.token(in: URL(string: address)!), token, address)
      // One of Dew's own links, with or without a server: a launch from another app opens no page for it (the sheet
      // shows instead).
      XCTAssertEqual(DewOwnLink.parse(URL(string: address)!, apiBase: nil), token.map { .fix(token: $0) }, address)
    }
    XCTAssertNil(DewOwnLink.parse(URL(string: "https://dewbrowser.com/updates")!, apiBase: URL(string: "https://api.dewbrowser.com")!))
  }

  func testTheAccountsFixesReadOneByOneAndAServerBeforeThemSendsNone() throws {
    func user(_ extra: [String: Any]) throws -> DewUser {
      try JSONDecoder().decode(DewUser.self, from: JSONSerialization.data(withJSONObject: ["id": "u_1", "email": "a@example.com"].merging(extra) { $1 }))
    }
    XCTAssertNil(try user([:]).fixes, "a server from before: this Mac keeps what it has")
    var newer = fixJSON()
    newer["state"] = "rolling"
    let fixes = try XCTUnwrap(try user(["fixes": [fixJSON().merging(["mode": "early"]) { $1 }, ["token": 7], newer]]).fixes)
    XCTAssertEqual(fixes.map(\.mode), [.early, nil], "one it can't read is left out; the rest read")
    XCTAssertEqual(fixes.last?.state, .waiting, "a state this app doesn't know moves nothing")
  }

  /// What the sheet says and offers, by where the fix is, how the account follows it and this Mac.
  func testTheSheetOffersWhatFitsThisMac() throws {
    func offer(_ state: String, build: Int? = 200, following: DewFix.Mode? = nil, current: Int? = 190, nightlyOn: Bool = false,
               canGetEarly: Bool = true) throws -> FixOffer {
      let fix = try JSONDecoder().decode(DewFix.self, from: JSONSerialization.data(withJSONObject: fixJSON(state: state, build: build)))
      return FixOffer(answer: .init(fix: fix, following: following), currentBuild: current, nightlyOn: nightlyOn, canGetEarly: canGetEarly)
    }
    let rows: [(String, FixOffer, [FixOffer.Choice], FixOffer.Choice)] = [
      ("waiting", try offer("waiting", build: nil), [.notNow, .follow, .early], .early),
      ("out on Nightly", try offer("nightly"), [.notNow, .follow, .early], .early),
      ("Nightly already on", try offer("nightly", nightlyOn: true), [.notNow, .follow], .follow),
      ("a build with no Nightly feed", try offer("waiting", build: nil, canGetEarly: false), [.notNow, .follow], .follow),
      ("on stable", try offer("stable"), [.notNow, .follow], .follow),
      ("this Mac has it", try offer("nightly", current: 200), [.done], .done),
      ("following", try offer("nightly", following: .follow), [.stop, .early, .done], .done),
      ("following, on stable", try offer("stable", following: .follow), [.stop, .done], .done),
      ("getting it early", try offer("waiting", build: nil, following: .early), [.stop, .done], .done),
    ]
    for (name, offer, choices, main) in rows {
      XCTAssertEqual(offer.choices, choices, name)
      XCTAssertEqual(offer.main, main, name)
      XCTAssertEqual(offer.title, "Pages slow after sleep", name)
      XCTAssertFalse(offer.text.contains("\u{2014}"), name)
    }
    XCTAssertEqual(try offer("nightly", current: 200).text, "You have the fix. It came in Dew 0.0.160.")

    // With a test build: offered only where this Mac can take it, with the warning line before anyone taps.
    func tested(following: DewFix.Mode? = nil, current: Int? = 400, installed: [Int]? = [400], canTry: Bool = true,
                status: TestBuilds.Status? = nil, ended: Bool = false) throws -> FixOffer {
      var fix = try JSONDecoder().decode(DewFix.self, from: JSONSerialization.data(withJSONObject: fixJSON(state: "waiting", build: nil)))
      fix.preview = DewFix.Preview(label: "0.0.289-preview.1", version: "0.0.289", build: "403.1", ended: ended)
      return FixOffer(answer: .init(fix: fix, following: following), currentBuild: current, nightlyOn: false, canGetEarly: true,
                      canTry: canTry, installed: installed, testBuild: status)
    }
    let tests: [(String, FixOffer, [FixOffer.Choice], FixOffer.Choice)] = [
      ("a test build", try tested(), [.notNow, .follow, .tryIt], .tryIt),
      ("following, a test build", try tested(following: .follow), [.stop, .tryIt, .done], .done),
      ("trying it", try tested(following: .tryIt, status: .trying), [.goBack, .gotIt], .gotIt),
      ("going back from it", try tested(following: .tryIt, status: .goingBack(version: "0.0.285", ended: true), ended: true), [.done], .done),
      ("an Intel Mac or a local build", try tested(canTry: false), [.notNow, .follow, .early], .early),
      ("already past it", try tested(current: 404, installed: [404]), [.notNow, .follow, .early], .early),
      // Above it as Sparkle compares, though made over the same or an older build: Sparkle wouldn't install it.
      ("on a way-back from it", try tested(current: 395, installed: [403, 1, 1]), [.notNow, .follow, .early], .early),
      ("on another link's test build", try tested(current: 403, installed: [403, 2]), [.notNow, .follow, .early], .early),
      ("on the build it was made over", try tested(current: 403, installed: [403]), [.notNow, .follow, .tryIt], .tryIt),
      ("ended", try tested(ended: true), [.notNow, .follow, .early], .early),
    ]
    for (name, offer, choices, main) in tests {
      XCTAssertEqual(offer.choices, choices, name)
      XCTAssertEqual(offer.main, main, name)
    }
    XCTAssertEqual(try tested().text, "The Dew team made a test build of this fix. It isn't released yet and may have more bugs.")
    XCTAssertEqual(try tested(following: .tryIt, status: .goingBack(version: "0.0.285", ended: true), ended: true).text,
                   "The Dew team ended the test build. Going back to your usual version, Dew 0.0.285. Restart Dew when it's ready.")
  }

  /// A test build's feeds: Try it now reads only its feed (never Nightly, whose builds may not carry the fix), which
  /// offers the hand-over Nightly once there is one, and Stop, the team ending it or the link taken back all send a Mac
  /// on it to the way-back feed of its own updates, or keep it on the test build until those pass it when there's no
  /// way-back. On a way-back the Mac keeps reading that feed; on a whole-number build, its own feed again. Builds
  /// compare as Sparkle compares them.
  func testATestBuildIsReadUntilItsHandOverAndPullingItSendsMacsBackLikeStop() async throws {
    let transport = FakeDewTransport()
    let (store, defaults) = makeStore(transport, build: 400)
    var onTestBuild = false
    store.onTestBuild = { onTestBuild }
    let feed = URL(string: "https://updates.dewbrowser.com/previews/abcdefghijklmnopqrstuvwx/appcast.xml")!
    let stableBack = URL(string: "https://updates.dewbrowser.com/previews/abcdefghijklmnopqrstuvwx/back/stable.xml")!
    func preview(ended: Bool = false, handover: Int? = nil, wayBack: [String: Any] = [:]) -> [String: Any] {
      ["label": "0.0.289-preview.1", "version": "0.0.289", "build": "403.1", "ended": ended, "feed": feed.absoluteString,
       "handover": handover as Any? ?? NSNull(), "wayBack": wayBack]
    }
    func fix(_ preview: [String: Any]) -> [String: Any] { fixJSON(state: "waiting", build: nil).merging(["preview": preview]) { $1 } }
    func checkIn(_ fixes: [[String: Any]]) throws {
      store.checkedIn(try JSONDecoder().decode(DewUser.self, from: JSONSerialization.data(withJSONObject: [
        "id": "u_1", "email": "a@example.com", "fixes": fixes])))
    }
    func wanted(_ build: [Int], channel: TestBuilds.Channel = .stable, appleSilicon: Bool = true) -> TestBuilds.Feed? {
      TestBuilds.feed(installed: build, published: true, channel: channel, appleSilicon: appleSilicon, defaults: defaults)
    }
    for (a, b) in [([403], [403, 1]), ([403, 1], [403, 1, 1]), ([403, 1, 1], [403, 2]), ([403, 2], [404]), ([9], [10])] {
      XCTAssertTrue(TestBuilds.isBelow(a, b), "\(a) < \(b)")
      XCTAssertFalse(TestBuilds.isBelow(b, a), "\(b) > \(a)")
    }
    XCTAssertFalse(TestBuilds.isBelow([403], [403, 0]), "a missing part counts as 0")

    // Try it now: the test build's feed, on Apple silicon, from a build it's above.
    transport.set("POST", "/v1/fixes/\(Self.token)/follow", .json(["fix": fix(preview()), "following": "try"]))
    let answer = try await store.follow(DewFix(token: Self.token, state: .waiting), mode: .tryIt)
    XCTAssertEqual(transport.requests("POST", "/v1/fixes/\(Self.token)/follow").last?.jsonBody?["mode"] as? String, "try")
    XCTAssertEqual(wanted([400]), .testBuild(feed))
    XCTAssertNil(wanted([400], appleSilicon: false), "test builds are for Apple silicon")
    XCTAssertNil(wanted([404]), "already past it")
    XCTAssertEqual(store.testBuildStatus(answer.fix.with(mode: .tryIt)), .trying)

    // On it: its feed, never Nightly's, and still once the hand-over names the Nightly that carries the fix (the test
    // build's feed offers that build then); once on that build or past it, its own feed.
    onTestBuild = true
    XCTAssertEqual(wanted([403, 1]), .testBuild(feed))
    try checkIn([fix(preview(handover: 410, wayBack: ["stable": "0.0.285", "beta": NSNull()])).merging(["mode": "try"]) { $1 }])
    XCTAssertEqual(wanted([403, 1]), .testBuild(feed))
    XCTAssertEqual(wanted([400]), .testBuild(feed), "tried after the hand-over: the feed's hand-over build")
    XCTAssertEqual(wanted([409]), .testBuild(feed), "below the hand-over (a hand-over moved on after a pull)")
    XCTAssertNil(wanted([410]))
    try checkIn([fix(preview(wayBack: ["stable": "0.0.285", "beta": NSNull()])).merging(["mode": "try"]) { $1 }])

    // A downloaded test build waiting for a restart goes when this Mac reads no test build's feed any more.
    XCTAssertFalse(TestBuilds.withdraws(staged: "403.1", feed: feed))
    XCTAssertTrue(TestBuilds.withdraws(staged: "403.1", feed: URL(string: "https://updates.dewbrowser.com/stable/appcast.xml")))
    XCTAssertTrue(TestBuilds.withdraws(staged: "403.1", feed: stableBack))
    XCTAssertFalse(TestBuilds.withdraws(staged: "403.1.1", feed: stableBack), "a way-back is the way back")
    XCTAssertFalse(TestBuilds.withdraws(staged: "404", feed: nil))

    // Stop: still following, and back by the way-back of its own updates; Nightly's can't be made, so it keeps the test
    // build until Nightly passes it.
    transport.set("POST", "/v1/fixes/\(Self.token)/follow", .json(["fix": fix(preview(wayBack: ["stable": "0.0.285", "beta": NSNull()])), "following": "follow"]))
    try await store.stop(store.followed[0])
    XCTAssertEqual(transport.requests("POST", "/v1/fixes/\(Self.token)/follow").last?.jsonBody?["mode"] as? String, "follow")
    XCTAssertEqual(store.followed.map(\.mode), [.follow])
    XCTAssertEqual(wanted([403, 1]), .back(stableBack))
    XCTAssertNil(wanted([403, 1], channel: .beta))
    XCTAssertEqual(store.testBuildStatus(store.followed[0]), .goingBack(version: "0.0.285", ended: false))

    // Pulled while trying it: the same, and it says the team ended it.
    try checkIn([fix(preview(ended: true, wayBack: ["stable": "0.0.285", "beta": NSNull()])).merging(["mode": "try"]) { $1 }])
    XCTAssertEqual(wanted([403, 1]), .back(stableBack))
    XCTAssertNil(wanted([403, 1], channel: .beta))
    XCTAssertEqual(store.testBuildStatus(store.followed[0]), .goingBack(version: "0.0.285", ended: true))
    XCTAssertEqual(TestBuilds.words(.goingBack(version: nil, ended: true)),
                   "The Dew team ended the test build. Dew keeps the test build until your usual updates pass it.")

    // The link taken back (no follow left) or signed out: this Mac still knows the way back.
    try checkIn([])
    XCTAssertEqual(wanted([403, 1]), .back(stableBack))
    XCTAssertEqual(store.testBuild.map { store.testBuildStatus($0.with(mode: nil)) }, .goingBack(version: "0.0.285", ended: true))
    store.signedOut(account: "u_1")
    XCTAssertEqual(wanted([403, 1]), .back(stableBack))

    // The way-back installed: its own feed's builds are below it until one passes the test build, so it keeps reading
    // the way-back feed (which follows its feed), and the record stays. On a whole-number build: its own feed, and the
    // record goes at the next launch.
    onTestBuild = false
    XCTAssertEqual(wanted([403, 1, 1]), .back(stableBack))
    TestBuilds.launched(info: ["CFBundleVersion": "403.1.1", "DewSourceBuild": "395", "SUFeedURL": "https://u.example/a.xml"], defaults: defaults)
    XCTAssertNotNil(store.testBuild)
    TestBuilds.launched(info: ["CFBundleVersion": "405", "SUFeedURL": "https://u.example/a.xml"], defaults: defaults)
    XCTAssertNil(store.testBuild)
    XCTAssertNil(wanted([405]))

    // A feed anywhere but the updates site's previews is never read.
    for bad in ["http://updates.dewbrowser.com/previews/abcdefghijklmnopqrstuvwx/appcast.xml",
                "https://updates.dewbrowser.com.evil.test/previews/abcdefghijklmnopqrstuvwx/appcast.xml",
                "https://updates.dewbrowser.com/previews/abcdefghijklmnopqrstuvwx/../../beta/appcast.xml",
                "https://updates.dewbrowser.com/previews/short/appcast.xml"] {
      XCTAssertFalse(TestBuilds.isFeed(URL(string: bad)), bad)
    }
  }

  /// An older Dew told the fix was on Nightly at the first build that can try test builds (its Get it early updated it):
  /// What's new never says that fix came, and the sheet asks once.
  func testAnOlderDewsUpdateForATestBuildIsNoFixAndAsksOnce() throws {
    let (store, defaults) = makeStore(FakeDewTransport(), build: 401)
    var updated = fixJSON(state: "nightly", build: 400)
    updated["url"] = "https://dewbrowser.com/fix/\(Self.token)?update"
    let fix = try JSONDecoder().decode(DewFix.self, from: JSONSerialization.data(withJSONObject: updated))
    FixWatches.set(account: "u_1", fix: fix, mode: .early, currentBuild: 395, defaults: defaults)
    XCTAssertEqual(FixWatches.arrived(after: 395, currentBuild: 401, defaults: defaults), [])
    store.checkedIn(try JSONDecoder().decode(DewUser.self, from: JSONSerialization.data(withJSONObject: [
      "id": "u_1", "email": "a@example.com", "fixes": [fixJSON(state: "waiting", build: nil).merging(["mode": "follow", "ask": true]) { $1 }]])))
    XCTAssertEqual(store.takeAsks().map(\.token), [Self.token])
    XCTAssertEqual(store.takeAsks(), [], "once on this Mac")
  }

  /// Following keeps the fix with the account's follows at once; Stop takes it away; the check-in replaces them and names
  /// the ones asked for early on another Mac; signing out takes them off this Mac.
  func testFollowingStoppingAndTheCheckInKeepThisMacsFollows() async throws {
    let transport = FakeDewTransport()
    let (store, defaults) = makeStore(transport)
    var changes = 0
    let observer = NotificationCenter.default.addObserver(forName: FixLinksStore.didChange, object: nil, queue: nil) { _ in changes += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }

    transport.set("GET", "/v1/fixes/\(Self.token)", .json(["fix": fixJSON(), "following": NSNull()]))
    let looked = try await store.look(Self.token)
    XCTAssertNil(looked.following)
    XCTAssertEqual(store.followed, [], "looking follows nothing")

    transport.set("POST", "/v1/fixes/\(Self.token)/follow", .json(["fix": fixJSON(), "following": "early"]))
    try await store.follow(looked.fix, mode: .early)
    XCTAssertEqual(transport.requests("POST", "/v1/fixes/\(Self.token)/follow").last?.jsonBody?["mode"] as? String, "early")
    XCTAssertEqual(store.followed.map(\.mode), [.early])
    XCTAssertTrue(FixWatches.wantsNightly(currentBuild: 190, defaults: defaults))
    XCTAssertEqual(changes, 1)

    // The Nightly switch turned off: getting it early becomes following.
    transport.set("POST", "/v1/fixes/\(Self.token)/follow", .json(["fix": fixJSON(), "following": "follow"]))
    await store.stopGettingEarly()
    XCTAssertEqual(store.followed.map(\.mode), [.follow])
    XCTAssertFalse(FixWatches.wantsNightly(currentBuild: 190, defaults: defaults))

    // Offline: this Mac stops reading Nightly at once, and a check-in that still says early (the server hasn't heard)
    // doesn't bring it back; the server is told after it, once.
    transport.set("POST", "/v1/fixes/\(Self.token)/follow", .json(["fix": fixJSON(), "following": "early"]))
    try await store.follow(looked.fix, mode: .early)
    XCTAssertTrue(FixWatches.wantsNightly(currentBuild: 190, defaults: defaults))
    transport.offline = true
    await store.stopGettingEarly()
    XCTAssertEqual(store.followed.map(\.mode), [.follow])
    XCTAssertFalse(FixWatches.wantsNightly(currentBuild: 190, defaults: defaults))
    transport.offline = false
    func checkIn(_ mode: String) throws -> DewUser {
      try JSONDecoder().decode(DewUser.self, from: JSONSerialization.data(withJSONObject: [
        "id": "u_1", "email": "a@example.com", "fixes": [fixJSON().merging(["mode": mode]) { $1 }]]))
    }
    transport.set("POST", "/v1/fixes/\(Self.token)/follow", .json(["fix": fixJSON(), "following": "follow"]))
    let posts = transport.requests("POST", "/v1/fixes/\(Self.token)/follow").count
    store.checkedIn(try checkIn("early"))
    XCTAssertFalse(FixWatches.wantsNightly(currentBuild: 190, defaults: defaults), "the check-in's early reads as following")
    await store.sending?.value
    XCTAssertEqual(transport.requests("POST", "/v1/fixes/\(Self.token)/follow").count, posts + 1)
    XCTAssertEqual(transport.requests("POST", "/v1/fixes/\(Self.token)/follow").last?.jsonBody?["mode"] as? String, "follow")
    store.checkedIn(try checkIn("follow"))
    XCTAssertEqual(transport.requests("POST", "/v1/fixes/\(Self.token)/follow").count, posts + 1, "told once")
    // Stopped on another Mac before the server heard this one: nothing is sent (it isn't followed again).
    transport.set("POST", "/v1/fixes/\(Self.token)/follow", .json(["fix": fixJSON(), "following": "early"]))
    try await store.follow(looked.fix, mode: .early)
    transport.offline = true
    await store.stopGettingEarly()
    transport.offline = false
    let before = transport.requests("POST", "/v1/fixes/\(Self.token)/follow").count
    store.checkedIn(try JSONDecoder().decode(DewUser.self, from: JSONSerialization.data(withJSONObject: ["id": "u_1", "email": "a@example.com", "fixes": []])))
    await store.sending?.value
    XCTAssertEqual(transport.requests("POST", "/v1/fixes/\(Self.token)/follow").count, before)
    XCTAssertEqual(store.followed, [])
    try await store.follow(looked.fix, mode: .early)

    transport.set("DELETE", "/v1/fixes/\(Self.token)/follow", .json(["fix": fixJSON(), "following": NSNull()]))
    try await store.stop(looked.fix)
    XCTAssertEqual(store.followed, [])

    // Another Mac asked for it early: the check-in brings it, once.
    let user = try JSONDecoder().decode(DewUser.self, from: JSONSerialization.data(withJSONObject: [
      "id": "u_1", "email": "a@example.com", "fixes": [fixJSON().merging(["mode": "early"]) { $1 }]]))
    XCTAssertEqual(store.checkedIn(user).map(\.token), [Self.token])
    XCTAssertEqual(store.checkedIn(user), [], "known now")
    XCTAssertTrue(FixWatches.wantsNightly(currentBuild: 190, defaults: defaults))
    store.signedOut(account: "u_1")
    XCTAssertEqual(store.followed, [])
    XCTAssertFalse(FixWatches.wantsNightly(currentBuild: 190, defaults: defaults))
  }

  func testSignedOutFollowsNothing() async throws {
    let transport = FakeDewTransport()
    let (store, _) = makeStore(transport, token: nil)
    let fix = DewFix(token: Self.token, state: .waiting)
    do {
      try await store.follow(fix, mode: .follow)
      XCTFail("needs an account")
    } catch {
      XCTAssertEqual(error as? DewAPIError, .notSignedIn)
    }
    XCTAssertTrue(transport.requests.isEmpty)
  }
}
