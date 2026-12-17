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
