import CryptoKit
import XCTest
@testable import DewCore

/// WebKit pages' cookies in live sync: each page engine's store is read, a site's set is this Mac's from the engine that
/// changed it, and another Mac's set is written where the site opens and wherever its cookies are (`LiveCookies`).
/// Nothing is copied from one engine to the other on a Mac.
@MainActor
final class LiveSyncWebKitCookiesTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server, webKitStore: FakeCookieStore())
    b = await LiveMac("mac-b", server: server)
  }

  private var aWebKit: FakeCookieStore { a.webKitStore! }

  private func sent(_ site: String, _ name: String) -> String? {
    let set = server.row(LiveSyncRecords.cookies, "personal/" + site)?.fields[LiveCookies.field] as? [[String: Any]]
    return set?.first { $0["name"] as? String == name }?["value"] as? String
  }

  private func sentTime(_ site: String) -> Double? { server.row(LiveSyncRecords.cookies, "personal/" + site)?.times[LiveCookies.field] }

  func testAWebKitPagesSignInReachesTheOtherMacAndAPrivatePagesNever() async throws {
    try await a.start()
    try await b.start()
    a.opensIn["shop.example"] = .webkit
    aWebKit.set("session", "a-account", domain: ".shop.example")
    aWebKit.set("private", "p", domain: ".shop.example", profile: .incognito(id: UUID().uuidString))
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "a-account")
    XCTAssertNil(sent("shop.example", "private"), "a private page's cookie never goes up")
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "a-account", "the other Mac's Chromium pages are signed in")
    XCTAssertNil(a.cookieStore.value("session"), "nothing is copied into this Mac's Chromium store")
  }

  func testAnotherMacsSetGoesWhereTheSiteOpensAndWhereverItsCookiesAre() async throws {
    try await a.start()
    try await b.start()
    a.opensIn["shop.example"] = .webkit
    // News opens in Chromium here, and a WebKit page of it signed in once too.
    a.cookieStore.set("sess", "old", domain: ".news.example")
    aWebKit.set("sess", "old", domain: ".news.example")
    await a.live.checkCookies()
    try await a.round()

    b.clock = a.clock + 20
    try await b.round()
    b.cookieStore.set("session", "b-account", domain: ".shop.example")
    b.cookieStore.set("sess", "new", domain: ".news.example")
    await b.live.checkCookies()
    try await b.round()
    try await a.round()
    XCTAssertEqual(aWebKit.value("session"), "b-account", "where the shop opens here")
    XCTAssertNil(a.cookieStore.value("session"), "never into an engine that has none of the site's cookies and doesn't open it")
    XCTAssertEqual(a.cookieStore.value("sess"), "new", "where news opens")
    XCTAssertEqual(aWebKit.value("sess"), "new", "and in WebKit, which had news's cookies: no older sign-in stays there")
    let lax = aWebKit.cookies[.shared]?.values.first { $0.name == "session" }?.sameSite
    XCTAssertEqual(lax, .lax, "a cookie with no SameSite goes into WebKit as Lax, never None")

    // Written and read back: nothing goes up again from either engine.
    let time = sentTime("news.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sentTime("news.example"), time)
  }

  /// Both engines hold the site, with different sign-ins: only a change goes up, never the other engine's set coming
  /// back with each check, across a relaunch too; both changed, the engine the site opens in wins.
  func testOnlyTheEngineThatChangedASiteSendsItAndBothChangedTheOneItOpensInWins() async throws {
    try await a.start()
    a.opensIn["mail.example"] = .webkit
    a.cookieStore.set("ts", "chromium-1", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "chromium-1")

    aWebKit.set("ts", "webkit-1", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "webkit-1", "WebKit's store changed the site")
    let time = sentTime("mail.example")
    for _ in 0..<2 {
      a.clock += 300
      await a.live.checkCookies()
      try await a.round()
    }
    XCTAssertEqual(sentTime("mail.example"), time, "Chromium's older set doesn't go up: it didn't change")

    try await a.relaunch()
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sentTime("mail.example"), time, "nor after a relaunch")

    a.cookieStore.set("ts", "chromium-2", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "chromium-2", "a change in Chromium's goes up")

    a.cookieStore.set("ts", "chromium-3", domain: ".mail.example")
    aWebKit.set("ts", "webkit-3", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "webkit-3", "both changed: where mail opens here")

    // Both changed where the two stores are made level from Chromium's (`WebKitCookieFollow.lead`): Chromium's goes up.
    a.leads["mail.example"] = .chromium
    a.cookieStore.set("ts", "chromium-4", domain: ".mail.example")
    aWebKit.set("ts", "webkit-4", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "chromium-4", "both changed: the follow's lead over where it opens")
  }

  /// A check that stopped after keeping its marks and before noting the change (the app quit between the two): the
  /// marks say nothing changed since, and the change still goes up, from the engine the mark keeps as this Mac's.
  func testACheckStoppedBetweenItsMarksAndItsChangeStillSendsTheChange() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("ts", "chromium-1", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "chromium-1")

    aWebKit.set("ts", "webkit-1", domain: ".mail.example")
    let cookies = try XCTUnwrap(a.live.cookies)
    let seen = a.live.state.base
    let read = await cookies.read(profiles: a.library.profiles, base: { seen[$0.string]?.fields })
    cookies.marks?.keep(read.jars, seeded: true)
    XCTAssertEqual(read.jars["cookies/personal/mail.example"]?.lead, .webkit, "the mark keeps WebKit's as this Mac's")
    try await a.relaunch()
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "webkit-1", "the change the stopped check never noted goes up")
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("ts"), "webkit-1")
  }

  /// Relaunched, WebKit's store isn't open (no WebKit page yet) and isn't read: no site's cookies count as gone, so no
  /// empty set goes up and the other Mac stays signed in, a site that opens in Chromium included. Once the store reads
  /// them, nothing changed and nothing goes up.
  func testWebKitsStoreNotOpenBeforeItsFirstPageSignsNoOtherMacOut() async throws {
    try await a.start()
    try await b.start()
    a.opensIn["shop.example"] = .webkit
    aWebKit.set("session", "a-account", domain: ".shop.example")
    // News opens in Chromium here, and a WebKit page of it signed in too.
    a.cookieStore.set("sess", "n1", domain: ".news.example")
    aWebKit.set("sess", "n1", domain: ".news.example")
    await a.live.checkCookies()
    try await a.round()
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "a-account")
    XCTAssertEqual(b.cookieStore.value("sess"), "n1")
    let shop = sentTime("shop.example"), news = sentTime("news.example")

    aWebKit.closed = true
    try await a.relaunch()
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sentTime("shop.example"), shop, "no empty set for a site that opens in WebKit")
    XCTAssertEqual(sentTime("news.example"), news, "nor for one that opens in Chromium")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "a-account", "the other Mac stays signed in")
    XCTAssertEqual(b.cookieStore.value("sess"), "n1")
    XCTAssertTrue(aWebKit.closed, "cookie checks don't open WebKit's store")

    aWebKit.closed = false
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sentTime("shop.example"), shop, "WebKit's cookies read again: nothing changed, nothing goes up")
    XCTAssertEqual(sentTime("news.example"), news)
  }

  /// A site that opens in Chromium, signed in there, with an old cookie of it in WebKit's store: that cookie expiring
  /// isn't this Mac's change, and the account keeps Chromium's sign-in, here and on the other Mac.
  func testACookieExpiringInTheEngineASiteDoesntUseLeavesTheAccountsSet() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("session", "signed-in", domain: ".bank.example")
    aWebKit.set("consent", "1", domain: ".bank.example")
    aWebKit.set("other", "1", domain: ".news.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("bank.example", "session"), "signed-in")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "signed-in")

    aWebKit.cookies[.shared] = aWebKit.cookies[.shared]?.filter { $0.value.name != "consent" }
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("bank.example", "session"), "signed-in", "WebKit's old cookie expiring sends nothing over Chromium's")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "signed-in", "the other Mac stays signed in")

    // Signed out in Chromium too: no cookie of the site in either engine, and its mark goes.
    XCTAssertNotNil(a.cookieMarks["cookies/personal/bank.example"])
    a.cookieStore.cookies[.shared] = a.cookieStore.cookies[.shared]?.filter { $0.value.name != "session" }
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertNil(sent("bank.example", "session"), "Chromium's sign-out, the lead's, goes up")
    XCTAssertNil(a.cookieMarks["cookies/personal/bank.example"], "a site with no cookies left keeps no mark")
  }

  /// WebKit's store changed while no check read it (Cookies sync off; or a quit or a crash before the next check), and
  /// Chromium's copy of the site went meanwhile: relaunched with sync on before any WebKit page, the site isn't taken as
  /// gone. The check reads WebKit's store first, so WebKit's sign-in goes up instead (both changed: the engine the site
  /// opens in now), and the other Mac stays signed in.
  func testAWebKitChangeNoCheckReadIsReadBeforeTheSiteIsTakenAsGone() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("session", "chromium", domain: ".bank.example")
    aWebKit.set("sess", "n1", domain: ".news.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("bank.example", "session"), "chromium")
    b.clock = a.clock + 20
    try await b.round()

    a.sync.setAutoSync([.session], showNotification: false)
    try await a.round()
    // The site moves to WebKit here (its Engine set to WebKit), signed in there and out of Chromium.
    a.opensIn["bank.example"] = .webkit
    aWebKit.set("session", "webkit", domain: ".bank.example")
    a.cookieStore.cookies[.shared] = [:]
    aWebKit.closed = true
    try await a.relaunch()
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("bank.example", "session"), "webkit", "no empty set: WebKit's store is read first, and its sign-in goes up")
    XCTAssertFalse(aWebKit.closed, "opened to read it")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "webkit", "the other Mac stays signed in, with WebKit's session")
  }

  /// Relaunched with WebKit's store not open (which may have changed since its last read: here another site's cookie
  /// after the last check): a Chromium sign-out of a site WebKit never held opens WebKit's store and reads it first, so
  /// it goes up at once, before any WebKit page, and the other Mac is signed out too.
  func testAChromiumSignOutWhileWebKitIsntOpenReadsWebKitFirstAndGoesUp() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("session", "chromium", domain: ".shop.example")
    aWebKit.set("sess", "n1", domain: ".news.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "chromium")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "chromium")

    aWebKit.set("sess", "n2", domain: ".news.example")
    aWebKit.closed = true
    try await a.relaunch()
    a.cookieStore.cookies[.shared] = [:]
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertNil(sent("shop.example", "session"), "the sign-out goes up")
    XCTAssertFalse(aWebKit.closed, "WebKit's store was opened to read it")
    XCTAssertEqual(sent("news.example", "sess"), "n2", "and its change of the other site goes up too")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertNil(b.cookieStore.value("session"), "the other Mac is signed out of it too")
  }

  /// A site that opens in WebKit, with an older copy in Chromium's store: WebKit's new session goes up, and a cookie of
  /// Chromium's idle copy expiring after it doesn't send Chromium's older session over it.
  func testACookieExpiringInAnIdleOlderCopyDoesntSendThatCopy() async throws {
    try await a.start()
    a.opensIn["mail.example"] = .webkit
    a.cookieStore.set("sess", "old", domain: ".mail.example")
    a.cookieStore.set("pref", "1", domain: ".mail.example")
    aWebKit.set("sess", "old", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    aWebKit.set("sess", "new", domain: ".mail.example")
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "sess"), "new", "WebKit's new session went up")

    a.cookieStore.cookies[.shared] = a.cookieStore.cookies[.shared]?.filter { $0.value.name != "pref" }
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "sess"), "new", "Chromium's older session doesn't go up over it")
  }

  /// The marks, whether a read kept them and their key are one setting of the account's, read and written whole: a new
  /// run keeps all three, and a kept key that isn't one starts the marks again with a new key.
  func testTheMarksAndTheirKeyAreKeptTogether() throws {
    let suite = "AccountCookieMarks-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(CountingDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func base64(_ key: SymmetricKey) -> String { key.withUnsafeBytes { Data($0) }.base64EncodedString() }
    let marks = AccountCookieMarks(defaults: defaults)
    XCTAssertEqual(marks.marks, [:])
    XCTAssertFalse(marks.seeded)
    marks.keep(["cookies/personal/mail.example": LiveCookieJars(lead: .webkit, cookies: ["webkit": ["a"]]),
                "cookies/personal/gone.example": LiveCookieJars(lead: .chromium, cookies: ["chromium": [], "webkit": []])], seeded: true)
    let nextRun = AccountCookieMarks(defaults: defaults)
    XCTAssertEqual(Set(nextRun.marks.keys), ["cookies/personal/mail.example"], "kept; a site with no cookies keeps none")
    XCTAssertTrue(nextRun.seeded)
    XCTAssertEqual(base64(nextRun.key), base64(marks.key), "with its key")
    let writes = defaults.writes
    nextRun.keep(["cookies/personal/mail.example": LiveCookieJars(lead: .webkit, cookies: ["webkit": ["a"]])], seeded: true)
    nextRun.keep([:], seeded: false)
    XCTAssertEqual(defaults.writes, writes, "a check that changed nothing writes nothing")
    nextRun.keep(["cookies/personal/mail.example": LiveCookieJars(lead: .webkit, cookies: ["webkit": ["b"]])], seeded: true)
    XCTAssertEqual(defaults.writes, writes + 1, "a changed mark is written")

    let stored = try JSONDecoder().decode(AccountCookieMarks.Stored.self, from: XCTUnwrap(defaults.data(forKey: AccountCookieMarks.marksKey)))
    defaults.set(try JSONEncoder().encode(AccountCookieMarks.Stored(marks: stored.marks, seeded: stored.seeded, key: "not a key")),
                 forKey: AccountCookieMarks.marksKey)
    let badKey = AccountCookieMarks(defaults: defaults)
    XCTAssertEqual(badKey.marks, [:], "a new key starts the marks again")
    XCTAssertFalse(badKey.seeded)
    XCTAssertNotEqual(base64(badKey.key), base64(marks.key))
    XCTAssertEqual(base64(AccountCookieMarks(defaults: defaults).key), base64(badKey.key), "the new key is kept")
  }

  /// The table behind it (`LiveCookies.choose`): which engine's set is this Mac's.
  func testWhichEnginesSetIsThisMacs() {
    func set(_ value: String) -> LiveFields {
      [LiveCookies.field: .array([LiveCookies.value(CookieRecord(domain: ".x.example", name: "s", path: "/", value: value,
                                                                 expiresDate: Date(timeIntervalSince1970: 2_000_000_000)))])]
    }
    // Two cookies of the site: `s`, and `t` beside it.
    func both(_ value: String) -> LiveFields {
      [LiveCookies.field: .array(set(value)[LiveCookies.field]!.array! + [LiveCookies.value(CookieRecord(
        domain: ".x.example", name: "t", path: "/", value: "1", expiresDate: Date(timeIntervalSince1970: 2_000_000_000)))])]
    }
    let key = SymmetricKey(size: .bits256)
    func prints(_ set: LiveFields?) -> [String] { LiveCookies.prints(set, key: key) }
    func mark(_ lead: PageEngine, _ chromium: LiveFields?, _ webKit: LiveFields?) -> LiveCookieJars {
      LiveCookieJars(lead: lead, cookies: ["chromium": prints(chromium), "webkit": prints(webKit)])
    }
    let c1 = set("c1"), c2 = set("c2"), w1 = set("w1"), w2 = set("w2")
    let marked = mark(.webkit, c1, w1)
    let rows: [(String, LiveFields?, LiveFields?, LiveCookieJars?, Bool, LiveFields?, PageEngine, LiveFields?)] = [
      // name, chromium, webKit, mark, seeded, base, opensIn, this Mac's
      ("first read: WebKit's older set stays under the account's", c1, w1, nil, false, c1, .webkit, c1),
      ("first read: a site the account hasn't got goes up from WebKit", nil, w1, nil, false, nil, .chromium, w1),
      ("first read: Chromium's change goes up as before", c2, w1, nil, false, c1, .webkit, c2),
      ("a site new to WebKit's store since the last read", c1, w1, nil, true, c1, .chromium, w1),
      ("only WebKit's changed", c1, w2, marked, true, w1, .chromium, w2),
      ("only Chromium's changed", c2, w1, marked, true, w1, .webkit, c2),
      ("both changed: where it opens", c2, w2, marked, true, w1, .chromium, c2),
      ("neither: the lead's, not the other's older set", c1, w1, marked, true, w1, .chromium, w1),
      ("WebKit, the lead, signed out: no set", c1, nil, marked, true, w1, .chromium, nil),
      ("the lead lost a cookie (one expired): its set", set("c1"), both("w1"), mark(.chromium, both("c1"), both("w1")), true, both("c1"), .webkit, set("c1")),
      ("the other engine lost a cookie (one expired there): the lead's", both("c1"), set("w1"), mark(.chromium, both("c1"), both("w1")), true, both("c1"), .webkit, both("c1")),
      ("the other engine lost them all: the lead's", both("c1"), nil, mark(.chromium, both("c1"), set("w1")), true, both("c1"), .webkit, both("c1")),
      ("Chromium, not the lead, lost one: WebKit's", set("c1"), w2, mark(.webkit, both("c1"), w2), true, w2, .chromium, w2),
      ("the other engine gained one: its set", c1, both("w1"), mark(.chromium, c1, w1), true, c1, .chromium, both("w1")),
    ]
    for (name, chromium, webKit, mark, seeded, base, opensIn, expected) in rows {
      let chosen = LiveCookies.choose(chromium: chromium, webKit: webKit, mark: mark, seeded: seeded, base: base, opensIn: opensIn, key: key)
      XCTAssertEqual(chosen?.set, expected, name)
      XCTAssertEqual(chosen?.mark.cookies, ["chromium": prints(chromium), "webkit": prints(webKit)], name)
    }
    // WebKit's store not open in this run, for a site that opens in Chromium: its set is as its mark keeps it, and can't be
    // told when it's the lead's.
    let unread: [(String, LiveFields?, LiveCookieJars, LiveFields??)] = [
      // name, chromium, mark, this Mac's (nil: held)
      ("WebKit leads, Chromium as it was: held", c1, marked, nil),
      ("WebKit leads, Chromium lost one: held", set("c1"), mark(.webkit, both("c1"), w1), nil),
      ("WebKit leads, Chromium changed: Chromium's", c2, marked, .some(c2)),
      ("Chromium leads and lost one: its set", set("c1"), mark(.chromium, both("c1"), w1), .some(set("c1"))),
      ("Chromium leads, its cookies all gone: no set", nil, mark(.chromium, c1, w1), .some(nil)),
    ]
    for (name, chromium, kept, expected) in unread {
      let chosen = LiveCookies.choose(chromium: chromium, webKit: nil, webKitRead: false, mark: kept, seeded: true, base: c1, opensIn: .chromium,
                                      key: key)
      XCTAssertEqual(chosen.map { $0.set }, expected, name)
      if chosen != nil { XCTAssertEqual(chosen?.mark.cookies["webkit"], kept.cookies["webkit"], name) }
    }
    // Where the site opens in WebKit, Chromium's change waits for WebKit's store to be read: WebKit's may have changed
    // since its last read, and would be the set. Where it opens in Chromium, Chromium's is the set either way.
    let gone = mark(.chromium, c1, w1)
    for (opensIn, expected) in [(PageEngine.webkit, nil), (.chromium, LiveFields??.some(nil))] {
      let chosen = LiveCookies.choose(chromium: nil, webKit: nil, webKitRead: false, mark: gone, seeded: true,
                                      base: c1, opensIn: opensIn, key: key)
      XCTAssertEqual(chosen.map { $0.set }, expected, "WebKit unread, opens in \(opensIn)")
    }
    XCTAssertTrue(Set(prints(c1)).isDisjoint(with: LiveCookies.prints(c1, key: SymmetricKey(size: .bits256))),
                  "keyed: another Mac's key, or a guess without it, matches nothing")
    XCTAssertEqual(LiveCookies.targets(opensIn: .webkit, holding: [], available: [.chromium, .webkit]), [.webkit])
    XCTAssertEqual(LiveCookies.targets(opensIn: .chromium, holding: [.webkit], available: [.chromium, .webkit]), [.chromium, .webkit])
    XCTAssertEqual(LiveCookies.targets(opensIn: .webkit, holding: [.chromium], available: [.chromium]), [.chromium],
                   "no WebKit store: Chromium's")
  }
}

/// Counts the setting writes (`AccountCookieMarks` saves only what changed).
private final class CountingDefaults: UserDefaults {
  private(set) var writes = 0
  override func set(_ value: Any?, forKey defaultName: String) {
    writes += 1
    super.set(value, forKey: defaultName)
  }
}
