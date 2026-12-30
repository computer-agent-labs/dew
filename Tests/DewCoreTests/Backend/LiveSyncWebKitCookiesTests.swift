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

  /// Chromium says a profile's cookies changed (patch 0119): one cookie check runs `cookieChangeDelay` after the notice,
  /// or `cookieChangeSpacing` after the last check, whichever is later, for every notice meanwhile, and what changed
  /// during the wait goes up with it. The checks ask for the profiles they read to be watched, and for none once Cookies
  /// sync stops.
  func testAChromiumNoticeSendsTheChangeAfterItsShortWaitInOneCheck() async throws {
    var watched: [[ProfileKind]] = []
    a.live.watchCookieProfiles = { watched.append($0) }
    try await a.start()
    XCTAssertTrue(watched.last?.contains(.shared) == true, "the checks watch the profiles they read")
    let sleeps = clockSleeps()
    var checks = 0
    a.live.beforeCookieCheck = { checks += 1 }
    a.clock += 120
    a.cookieStore.set("session", "signed-in", domain: ".shop.example")
    a.live.cookiesChanged()
    for _ in 0..<10 { await Task.yield() }
    a.clock += 4
    a.cookieStore.set("cart", "2", domain: ".shop.example")
    a.live.cookiesChanged()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(sleeps.asked, [10], "a lone notice waits its short time")
    XCTAssertEqual(checks, 0)
    a.clock += 6
    await sleeps.wake(at: a.clock, a.live)
    XCTAssertEqual(checks, 1, "one check for both notices")
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "signed-in", "the change went up")
    XCTAssertEqual(sent("shop.example", "cart"), "2", "and the one made during the wait")
    a.sync.setAutoSync([.session], showNotification: false)
    a.live.refresh()
    XCTAssertEqual(watched.last, [], "none once Cookies sync stops")
  }

  /// A page renewing its cookies costs at most one cookie check a minute: every second, or every 15 s, so that it goes
  /// quiet between changes. Nothing it changes is left out: the last change goes up with the next check.
  func testAChurningPageCostsAtMostOneCookieCheckAMinute() async throws {
    try await a.start()
    for every in [1.0, 15.0] {
      let sleeps = clockSleeps()
      var checksAt: [Double] = []
      a.live.beforeCookieCheck = { [weak a] in checksAt.append(a?.clock ?? 0) }
      let start = a.clock
      for step in 1...300 {
        a.clock = start + Double(step)
        await sleeps.wake(at: a.clock, a.live)
        if Double(step).truncatingRemainder(dividingBy: every) == 0 {
          a.cookieStore.set("churn", "\(every)-\(step)", domain: ".tracker.example")
          a.live.cookiesChanged()
          for _ in 0..<5 { await Task.yield() }
        }
      }
      a.clock = start + 400
      await sleeps.wake(at: a.clock, a.live)
      let gaps = zip(checksAt.dropFirst(), checksAt).map { $0 - $1 }
      XCTAssertGreaterThanOrEqual(checksAt.count, 4, "changes every \(every) s still go up each minute")
      XCTAssertTrue(gaps.allSatisfy { $0 >= 60 }, "changes every \(every) s: checks at \(checksAt.map { $0 - start })")
      try await a.round()
      XCTAssertEqual(sent("tracker.example", "churn"), "\(every)-300", "the last change went up")
    }
  }

  /// Sleeps that end when the test's clock reaches them (`cookieChangeSleep`); `asked` holds each wait, in seconds.
  private func clockSleeps() -> ClockSleeps {
    let sleeps = ClockSleeps()
    a.live.cookieChangeSleep = { [weak a, sleeps] wait in await sleeps.sleep(wait, from: a?.clock ?? 0) }
    return sleeps
  }

  /// Chromium's read failing (`BrowserEngine.readCookies`: one that didn't answer) is never an empty store: the check
  /// stops and sends no sign-out, and another Mac's set isn't written on a guess meanwhile. It's written once the read
  /// answers again.
  func testAFailedChromiumReadSendsNoSignOutAndWritesNothing() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("session", "signed-in", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "signed-in")
    a.cookieStore.readFails = true
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "signed-in", "no sign-out from a read that failed")
    b.clock = a.clock + 20
    b.cookieStore.set("cart", "3", domain: ".cart.example")
    await b.live.checkCookies()
    try await b.round()
    a.clock = b.clock + 20
    try await a.round()
    XCTAssertNil(a.cookieStore.value("cart"), "nothing written while Chromium's read fails")
    a.cookieStore.readFails = false
    a.clock += 300
    try await a.round()
    XCTAssertEqual(a.cookieStore.value("cart"), "3", "written once it answers")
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

  // MARK: What WebKit's store may hold unsent at a launch

  /// A signed-in site that opens in WebKit, sent and on the other Mac, with WebKit's store read since.
  private func signedInInWebKit() async throws {
    try await a.start()
    try await b.start()
    a.opensIn["shop.example"] = .webkit
    aWebKit.set("session", "a-account", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "a-account")
    XCTAssertFalse(a.cookieNote?.isSet(.shared) ?? true, "no WebKit document yet: nothing noted")
  }

  /// A WebKit page signs out, and Dew quits (or is killed) before the next check: the next launch's first check opens
  /// WebKit's store, as its note asks, and the sign-out goes up without waiting for a WebKit page. The note clears at
  /// the check after the push.
  func testAWebKitSignOutJustBeforeAQuitGoesUpAtTheNextLaunchsFirstCheck() async throws {
    try await signedInInWebKit()
    a.cookieNote?.note(.shared)
    aWebKit.cookies[.shared] = [:]
    aWebKit.closed = true
    try await a.relaunch()
    XCTAssertTrue(a.cookieNote?.isSet(.shared) == true, "the note survives the relaunch")
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertFalse(aWebKit.closed, "WebKit's store was opened to read it")
    XCTAssertNil(sent("shop.example", "session"), "the sign-out went up at the first check")
    XCTAssertTrue(a.cookieNote?.isSet(.shared) == true, "still set: the check found a change, sent only after it")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertNil(b.cookieStore.value("session"), "the other Mac is signed out too")
    a.clock += 300
    await a.live.checkCookies()
    XCTAssertFalse(a.cookieNote?.isSet(.shared) ?? true, "read again with nothing unsent: cleared")
  }

  /// A WebKit page signs out just before the quit: the quit's check reads WebKit's store, open this run, and the
  /// sign-out reaches the other Mac then. A store not open (a run with no WebKit page) the quit's check leaves shut,
  /// even with its note set: the next launch's first check opens it.
  func testAtQuitAWebKitSignOutGoesUpAndAStoreThisRunNeverOpenedStaysShut() async throws {
    try await signedInInWebKit()
    a.clock += 20
    aWebKit.cookies[.shared] = [:]
    a.live.quitSleep = QuitLimit().sleep
    let sending = await a.live.cookiesAtQuit(within: .seconds(1))
    try await XCTUnwrap(sending).value
    XCTAssertNil(sent("shop.example", "session"), "the sign-out went up at the quit")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertNil(b.cookieStore.value("session"), "the other Mac is signed out")

    // As in a run that never opened it (here the same run, whose quit stopped the periodic checks).
    aWebKit.set("session", "a-again", domain: ".shop.example")
    aWebKit.closed = true
    a.clock += 20
    a.cookieNote?.note(.shared)
    a.live.quitSleep = QuitLimit().sleep
    let unopened = await a.live.cookiesAtQuit(within: .seconds(1))
    XCTAssertNil(unopened, "nothing read to send")
    XCTAssertTrue(aWebKit.closed, "not opened at the quit")
    XCTAssertNil(sent("shop.example", "session"))
  }

  /// With no note, a launch's checks never open WebKit's store: no engine, no process.
  func testWithNoNoteTheChecksNeverOpenWebKitsStore() async throws {
    try await signedInInWebKit()
    a.cookieNote?.note(.shared)
    a.clock += 300
    await a.live.checkCookies()
    XCTAssertFalse(a.cookieNote?.isSet(.shared) ?? true, "read, nothing unsent, no WebKit page open: cleared")
    aWebKit.closed = true
    try await a.relaunch()
    for _ in 0..<2 {
      a.clock += 300
      await a.live.checkCookies()
      try await a.round()
    }
    XCTAssertTrue(aWebKit.closed, "never opened")
  }

  /// The note stays set while a WebKit page of the profile is open (it can change its cookies unreported), while a
  /// change found waits to go up, and when a document commits while the check reads: the check clears only what was
  /// noted before its read.
  /// A check's sets are worked out off the main thread; another Mac's set applied meanwhile wins: the check's older
  /// read of the site neither goes up over it nor leaves its mark, and the next check finds nothing to send.
  func testAnotherMacsSetAppliedWhileACheckWorksOutItsSetsWins() async throws {
    try await a.start()
    try await b.start()
    a.opensIn["shop.example"] = .webkit
    aWebKit.set("session", "a1", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "a1")

    // B signs in again; A's WebKit page changes the site too, and A's check reads it while B's set comes in.
    b.clock = a.clock + 20
    b.cookieStore.set("session", "b2", domain: ".shop.example")
    await b.live.checkCookies()
    try await b.round()
    aWebKit.set("session", "a-stale", domain: ".shop.example")
    let cookies = try XCTUnwrap(a.live.cookies)
    var applied = false
    cookies.whileComputing = { [unowned self] in
      cookies.whileComputing = nil
      try? await self.a.round()
      applied = true
    }
    await a.live.checkCookies()
    XCTAssertTrue(applied, "B's set was applied while the check worked out its sets")
    XCTAssertEqual(aWebKit.value("session"), "b2", "B's set is in A's WebKit store")
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "b2", "the check's older read didn't go up over B's set")

    let time = sentTime("shop.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sentTime("shop.example"), time, "the marks are the apply's: nothing to send")
    XCTAssertEqual(aWebKit.value("session"), "b2")
  }

  /// Another Mac's set that had come in, with its wave not started yet, as a check read the site, and that's applied
  /// while the check waits on a flush for another change, isn't sent back: the check read the old set, from before it.
  func testAnApplyThatEndsWhileACheckWaitsOnItsFlushIsntSentBack() async throws {
    let c = await LiveMac("mac-c", server: server)
    try await b.start()
    try await c.start()
    b.cookieStore.set("a", "o1", domain: ".one.example")
    b.cookieStore.set("b", "t1", domain: ".two.example")
    await b.live.checkCookies()
    try await b.round()
    c.clock = b.clock + 20
    try await c.round()
    XCTAssertEqual(c.cookieStore.value("b"), "t1")

    // B signs in again on both sites.
    b.clock = c.clock + 20
    b.cookieStore.set("a", "o2", domain: ".one.example")
    b.cookieStore.set("b", "t2", domain: ".two.example")
    await b.live.checkCookies()
    try await b.round()
    let time = sentTime("two.example")

    // C writes them a wave of one site at a time, and its check reads between the two waves. C signs in on a third
    // site, and the check's flush for it answers only once the apply is done. The turn is held after the check's read
    // until the check waits on its flush, so the second wave starts after the check noted what was being written.
    let cookies = try XCTUnwrap(c.live.cookies)
    let clock = VirtualTime(), start = ContinuousClock.now
    cookies.now = { start + clock.now }
    c.cookieStore.set("ts", "c1", domain: ".mail.example")
    var checking: Task<Void, Never>?
    var held: CheckedContinuation<Void, Never>?
    c.cookieStore.afterEachWrite = {
      await clock.advance(by: .milliseconds(250))
      guard checking == nil else { return }
      checking = Task { await c.live.checkCookies() }
      for _ in 0..<20 { await Task.yield() }
      Task {
        let turn = await cookies.turns.take(.shared)
        for _ in 0..<10_000 where held == nil { await Task.yield() }
        turn.give()
      }
      for _ in 0..<20 { await Task.yield() }
    }
    c.cookieStore.duringFlush = {
      guard held == nil else { return }
      await withCheckedContinuation { held = $0 }
    }
    c.clock = b.clock + 20
    try await c.round()
    XCTAssertEqual(c.cookieStore.value("b"), "t2", "both of B's sets are applied")
    try XCTUnwrap(held, "the check's flush waited for the apply").resume()
    await checking?.value
    c.cookieStore.afterEachWrite = nil
    c.cookieStore.duringFlush = nil
    try await c.round()
    XCTAssertEqual(sent("mail.example", "ts"), "c1", "C's own change went up")
    XCTAssertEqual(sent("two.example", "b"), "t2", "the check's older read didn't go up over B's set")
    XCTAssertEqual(sentTime("two.example"), time)
  }

  /// A check that starts while another Mac's set is being written into WebKit's store (a slow write, cookie by cookie)
  /// waits for the wave (the profile's cookie turn), and sends nothing of the set: it never reads the store half old,
  /// half new, and the site written stays out of it until applied. A change made here meanwhile goes up.
  func testACheckDuringAnotherMacsWriteWaitsForTheWaveAndSendsNothingOfIt() async throws {
    let c = await LiveMac("mac-c", server: server, webKitStore: FakeCookieStore())
    let cWebKit = try XCTUnwrap(c.webKitStore)
    try await a.start()
    try await c.start()
    a.opensIn["shop.example"] = .webkit
    c.opensIn["shop.example"] = .webkit
    aWebKit.set("sid", "a1", domain: ".shop.example")
    aWebKit.set("tok", "a1", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    c.clock = a.clock + 20
    try await c.round()
    XCTAssertEqual(cWebKit.value("sid"), "a1")
    XCTAssertEqual(cWebKit.value("tok"), "a1")

    // A signs in again: both cookies change.
    a.clock = c.clock + 20
    aWebKit.set("sid", "a2", domain: ".shop.example")
    aWebKit.set("tok", "a2", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()

    var midCheck: Task<Void, Never>?
    var seenMidWrite: [String?] = []
    cWebKit.duringRead = { seenMidWrite.append(cWebKit.value("sid").flatMap { sid in cWebKit.value("tok").map { sid + $0 } }) }
    cWebKit.afterEachWrite = {
      cWebKit.afterEachWrite = nil
      // Mid-write: one cookie is A's new one, the other still the old. A sign-in here meanwhile, on another site.
      c.cookieStore.set("ts", "c1", domain: ".mail.example")
      midCheck = Task { await c.live.checkCookies() }
      for _ in 0..<20 { await Task.yield() }
    }
    c.clock = a.clock + 20
    try await c.round()
    await midCheck?.value
    cWebKit.duringRead = nil
    XCTAssertFalse(seenMidWrite.contains("a2a1") || seenMidWrite.contains("a1a2"), "no read met the set half written")
    XCTAssertEqual(cWebKit.value("sid"), "a2")
    XCTAssertEqual(cWebKit.value("tok"), "a2")
    try await c.round()
    XCTAssertEqual(sent("shop.example", "sid"), "a2")
    XCTAssertEqual(sent("shop.example", "tok"), "a2", "no mix of A's new set and the old one went up")
    XCTAssertEqual(sent("mail.example", "ts"), "c1", "the sign-in made during the write went up")
  }

  /// A change goes up only once its store confirms it's on disk: a sign-out still only in Chromium's memory isn't sent,
  /// so a kill that loses it can't send the old sign-in back over it from the store's disk. Once a flush confirms it,
  /// it goes up.
  func testAChangeNotYetOnDiskIsntSentAndAKillSendsNothingBack() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("sid", "s1", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("sid"), "s1")
    a.cookieStore.markOnDisk()

    // A signs out in Chromium; its flush doesn't confirm.
    a.cookieStore.flush = .failed
    a.cookieStore.cookies[.shared] = [:]
    a.clock = b.clock + 20
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "sid"), "s1", "not confirmed on disk: not sent")

    // Killed: the store is back at its disk state, signed in; the account never saw the sign-out.
    a.cookieStore.kill()
    try await a.relaunch()
    a.cookieStore.flush = .onDisk
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "sid"), "s1")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("sid"), "s1", "the other Mac was never signed out and back in")

    // Signed out again, confirmed on disk: it goes up.
    a.cookieStore.cookies[.shared] = [:]
    a.clock = b.clock + 20
    await a.live.checkCookies()
    try await a.round()
    XCTAssertNil(sent("mail.example", "sid"))
  }

  /// Another Mac's set written here but not confirmed on disk stays unapplied: after a kill that loses it, this Mac's
  /// store (back at the old set) sends nothing back, and the set is written again.
  func testAnotherMacsSetNotYetOnDiskStaysUnappliedAndAKillSendsNothingBack() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("sid", "s1", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("sid"), "s1")
    b.cookieStore.markOnDisk()

    // A signs out; B writes it, and B's flush doesn't confirm.
    a.clock = b.clock + 20
    a.cookieStore.cookies[.shared] = [:]
    await a.live.checkCookies()
    try await a.round()
    XCTAssertNil(sent("mail.example", "sid"))
    b.cookieStore.flush = .failed
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertNil(b.cookieStore.value("sid"), "written into the store")

    // Killed: B's store is back at the old sign-in.
    b.cookieStore.kill()
    XCTAssertEqual(b.cookieStore.value("sid"), "s1")
    try await b.relaunch()
    b.cookieStore.flush = .onDisk
    b.clock += 300
    await b.live.checkCookies()
    try await b.round()
    XCTAssertNil(sent("mail.example", "sid"), "B sent nothing back: the account stays signed out")
    XCTAssertNil(b.cookieStore.value("sid"), "and B wrote the sign-out again")
  }

  /// A page that changes a site after the wave writing another Mac's set of it was read back (while later waves still
  /// write): the change goes up at the next check, rather than being taken for what the store kept of the set.
  func testAPageSignOutAfterItsSitesWaveIsReadBackGoesUp() async throws {
    try await a.start()
    try await b.start()
    for i in 0..<(LiveCookies.writeWave + 10) { b.cookieStore.set("sid", "v", domain: ".s\(i).example") }
    await b.live.checkCookies()
    try await b.round()
    // Midway through A's write of B's sets, a page of the first site written signs out.
    var signedOut: String?
    let store = a.cookieStore
    store.afterEachWrite = { [unowned store] in
      guard signedOut == nil, store.writes.count == LiveCookies.writeWave + 5 else { return }
      let first = store.writes[0]
      store.cookies[.shared]?[first] = nil
      signedOut = String(first.domain.dropFirst())
    }
    a.clock = b.clock + 20
    try await a.round()
    let site = try XCTUnwrap(signedOut)
    a.cookieStore.afterEachWrite = nil
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertNil(sent(site, "sid"), "the sign-out made during the write went up")
    b.clock = a.clock + 20
    try await b.round()
    XCTAssertNil(b.cookieStore.cookies[.shared]?.values.first { $0.domain == "." + site }, "and reached the other Mac")
  }

  /// Another Mac's sets go into a store in waves of whole sites: a stop (an account switch) waits for one wave at most,
  /// leaves no site half written, and reads nothing back.
  func testAStoppedWriteEndsAfterAWaveOfWholeSites() async throws {
    try await a.start()
    let cookies = try XCTUnwrap(a.live.cookies)
    var plan = LiveApplyPlan()
    for i in 0..<(LiveCookies.writeWave + 10) {
      let site = "s\(i).example"
      a.opensIn[site] = .webkit
      let set = ["sid", "tok"].map {
        CookieRecord(domain: "." + site, name: $0, path: "/", value: "v", isSecure: true, expiresDate: Date().addingTimeInterval(86_400))
      }
      plan.upserts[LiveCookies.key(profileKey: "personal", site: site)] = [LiveCookies.field: .array(set.map(LiveCookies.value))]
    }
    let written = { [unowned self] in self.aWebKit.cookies[.shared]?.count ?? 0 }
    let result = await cookies.apply(plan, profiles: a.library.profiles, while: { written() < 2 * LiveCookies.writeWave })
    XCTAssertEqual(written(), 2 * LiveCookies.writeWave, "one wave of whole sites, then it stopped")
    XCTAssertTrue(result.stored.isEmpty && result.jars.isEmpty, "nothing read back")
  }

  /// A wave of another Mac's sets ends once `waveTime` passed, not only after `writeWave` sites: a page's load waiting
  /// for the profile's turn goes before the next wave, and before a background job that waited longer.
  func testASlowWaveGivesUpTheTurnAfterItsTimeAndALoadGoesFirst() async throws {
    try await a.start()
    let cookies = try XCTUnwrap(a.live.cookies)
    let time = VirtualTime(), start = ContinuousClock.now
    cookies.now = { start + time.now }
    var plan = LiveApplyPlan()
    for i in 0..<10 {
      let site = "s\(i).example"
      a.opensIn[site] = .webkit
      let set = [CookieRecord(domain: "." + site, name: "sid", path: "/", value: "v", isSecure: true, expiresDate: Date().addingTimeInterval(86_400))]
      plan.upserts[LiveCookies.key(profileKey: "personal", site: site)] = [LiveCookies.field: .array(set.map(LiveCookies.value))]
    }
    var order: [String] = []
    aWebKit.afterEachWrite = { [unowned self] in
      // A slow store: each site's write takes 150 ms.
      await time.advance(by: .milliseconds(150))
      guard self.aWebKit.writes.count == 1 else { return }
      Task {
        let turn = await cookies.turns.take(.shared)
        order.append("background after \(self.aWebKit.writes.count)")
        turn.give()
      }
      Task {
        let turn = await cookies.turns.take(.shared, .load)
        order.append("load after \(self.aWebKit.writes.count)")
        turn.give()
      }
      for _ in 0..<20 { await Task.yield() }
    }
    let result = await cookies.apply(plan, profiles: a.library.profiles)
    await untilDone({ order.count == 2 }, "both jobs ran")
    XCTAssertTrue(result.failed.isEmpty)
    XCTAssertEqual(order.first, "load after 2", "the wave ended after 300 ms (two sites), and the load went first")
    XCTAssertEqual(order.dropFirst().first, "background after 2")
  }

  /// A write that never answers holds the profile's cookie turn only until its lease runs out: the next job reads then,
  /// and the late answer writes, reads back and marks nothing more (its sets stay unapplied).
  func testAWriteThatNeverAnswersHoldsTheStoresUntilItsLeaseAndAfterItWritesAndMarksNothing() async throws {
    try await a.start()
    let cookies = try XCTUnwrap(a.live.cookies)
    let time = VirtualTime()
    cookies.turns.sleep = { await time.sleep($0) }
    var plan = LiveApplyPlan()
    for site in ["s1.example", "s2.example"] {
      a.opensIn[site] = .webkit
      let set = [CookieRecord(domain: "." + site, name: "sid", path: "/", value: "v", isSecure: true, expiresDate: Date().addingTimeInterval(86_400))]
      plan.upserts[LiveCookies.key(profileKey: "personal", site: site)] = [LiveCookies.field: .array(set.map(LiveCookies.value))]
    }
    var answer: CheckedContinuation<Void, Never>?
    aWebKit.afterEachWrite = { [unowned self] in
      self.aWebKit.afterEachWrite = nil
      await withCheckedContinuation { answer = $0 }
    }
    let writing = Task { await cookies.apply(plan, profiles: a.library.profiles) }
    await untilDone({ answer != nil }, "the write hangs")
    var read: (records: [LiveRecordKey: LiveFields], jars: [String: LiveCookieJars], held: Set<LiveRecordKey>, unread: Set<String>, whole: Bool)?
    Task { read = await cookies.read(profiles: self.a.library.profiles, base: { _ in nil }) }
    await time.advance(by: .seconds(9))
    XCTAssertNil(read, "the read waits for the write's turn")
    await time.advance(by: .seconds(1))
    await untilDone({ read != nil }, "the read went once the lease ran out")
    XCTAssertEqual(read?.whole, true)
    answer?.resume()
    let result = await writing.value
    time.finish()
    XCTAssertEqual(aWebKit.writes.count, 1, "nothing more written after the late answer")
    XCTAssertTrue(result.stored.isEmpty && result.jars.isEmpty, "nothing read back or marked")
    XCTAssertEqual(result.failed, Set(plan.upserts.keys), "both sets stay unapplied")
  }

  /// Another Mac's set whose write outlasted its turn's lease isn't taken as applied when the apply returns: the next
  /// check doesn't send the late-written set back as this Mac's change, with a newer time.
  func testASetCutByItsLeaseStaysOutOfTheChecksUntilWrittenAgain() async throws {
    let c = await LiveMac("mac-c", server: server)
    try await b.start()
    try await c.start()
    b.cookieStore.set("a", "o1", domain: ".one.example")
    await b.live.checkCookies()
    try await b.round()
    c.clock = b.clock + 20
    try await c.round()
    XCTAssertEqual(c.cookieStore.value("a"), "o1")
    b.clock = c.clock + 20
    b.cookieStore.set("a", "o2", domain: ".one.example")
    await b.live.checkCookies()
    try await b.round()
    let time = sentTime("one.example")

    let cookies = try XCTUnwrap(c.live.cookies)
    let lease = VirtualTime()
    cookies.turns.sleep = { await lease.sleep($0) }
    var answer: CheckedContinuation<Void, Never>?
    c.cookieStore.afterEachWrite = {
      c.cookieStore.afterEachWrite = nil
      await withCheckedContinuation { answer = $0 }
    }
    c.clock = b.clock + 20
    let applying = Task { try await c.round() }
    await untilDone({ answer != nil }, "the write hangs")
    await lease.advance(by: .seconds(10))
    answer?.resume()
    try await applying.value
    lease.finish()
    XCTAssertEqual(c.cookieStore.value("a"), "o2", "the write landed after its lease")

    c.clock += 300
    await c.live.checkCookies()
    try await c.round()
    XCTAssertEqual(sentTime("one.example"), time, "the set written after its lease isn't sent back with a newer time")
  }

  /// A store that takes seconds to confirm its flush (a throttled WebKit) still lets the change go up: a check waits up
  /// to `flushWait` for it.
  func testAFlushThatTakesSecondsStillLetsTheChangeGoUp() async throws {
    try await a.start()
    a.cookieStore.set("sid", "s1", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "sid"), "s1")
    let cookies = try XCTUnwrap(a.live.cookies)
    let time = VirtualTime()
    cookies.sleep = { await time.sleep($0) }
    var flushing = false
    a.cookieStore.duringFlush = { flushing = true; await time.sleep(.seconds(3)) }
    a.cookieStore.cookies[.shared] = [:]
    a.clock += 300
    let checking = Task { await self.a.live.checkCookies() }
    await untilDone({ flushing }, "the check flushes")
    await time.advance(by: .seconds(3))
    await checking.value
    time.finish()
    a.cookieStore.duringFlush = nil
    try await a.round()
    XCTAssertNil(sent("mail.example", "sid"), "the sign-out went up once the flush confirmed, 3 s later")
  }

  /// A WebKit with no flush to call syncs as before there was one: its change goes up, and another Mac's set written
  /// into it counts as applied once, isn't written again, and leaves the site to the checks.
  func testAWebKitWithNoFlushStillSendsItsChangesAndAppliesAnotherMacsSetOnce() async throws {
    try await a.start()
    try await b.start()
    aWebKit.flush = .noFlush
    a.opensIn["shop.example"] = .webkit
    aWebKit.set("session", "a-1", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "a-1", "the WebKit sign-in goes up")

    b.clock = a.clock + 20
    try await b.round()
    b.cookieStore.set("session", "b-1", domain: ".shop.example")
    await b.live.checkCookies()
    try await b.round()
    a.clock = b.clock + 20
    try await a.round()
    XCTAssertEqual(aWebKit.value("session"), "b-1", "written into WebKit")
    let writes = aWebKit.writes.count
    for _ in 0..<2 {
      a.clock += 300
      await a.live.checkCookies()
      try await a.round()
    }
    XCTAssertEqual(aWebKit.writes.count, writes, "applied once: not written again")
    XCTAssertEqual(sent("shop.example", "session"), "b-1", "nothing of it sent back")

    aWebKit.set("session", "a-2", domain: ".shop.example")
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "a-2", "the site is the checks' again: a later WebKit change goes up")
  }

  /// WebKit's flush never answers: a Chromium change of another site in the same profile still goes up, and only
  /// WebKit's change waits, for a later flush that confirms.
  func testAWebKitFlushThatNeverAnswersHoldsBackOnlyWebKitsChange() async throws {
    try await a.start()
    a.opensIn["shop.example"] = .webkit
    a.cookieStore.set("sid", "s1", domain: ".mail.example")
    aWebKit.set("session", "a-1", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "a-1")
    let cookies = try XCTUnwrap(a.live.cookies)
    let time = VirtualTime()
    cookies.sleep = { await time.sleep($0) }
    var flushing = false
    aWebKit.duringFlush = { flushing = true; await time.sleep(.seconds(60)) }
    a.cookieStore.set("sid", "s2", domain: ".mail.example")
    aWebKit.set("session", "a-2", domain: ".shop.example")
    a.clock += 300
    let checking = Task { await self.a.live.checkCookies() }
    await untilDone({ flushing }, "the check flushes WebKit")
    await time.advance(by: .seconds(10))
    await checking.value
    try await a.round()
    XCTAssertEqual(sent("mail.example", "sid"), "s2", "Chromium's change of another site goes up")
    XCTAssertEqual(sent("shop.example", "session"), "a-1", "WebKit's waits for a flush that confirms")

    aWebKit.duringFlush = nil
    time.finish()
    a.clock += 300
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "a-2", "and goes up once one does")
  }

  func testTheNoteStaysSetWhileAPageIsOpenSomethingIsUnsentOrADocumentCommitsMidCheck() async throws {
    try await signedInInWebKit()
    let note = try XCTUnwrap(a.cookieNote)
    note.note(.shared)
    a.webKitPages = [.shared]
    a.clock += 300
    await a.live.checkCookies()
    XCTAssertTrue(note.isSet(.shared), "a WebKit page is open")

    a.webKitPages = []
    aWebKit.set("session", "a-account-2", domain: ".shop.example")
    a.clock += 300
    await a.live.checkCookies()
    XCTAssertTrue(note.isSet(.shared), "the change waits to go up")
    try await a.round()
    XCTAssertEqual(sent("shop.example", "session"), "a-account-2")

    aWebKit.duringRead = { [weak note] in note?.note(.shared) }
    a.clock += 300
    await a.live.checkCookies()
    aWebKit.duringRead = nil
    XCTAssertTrue(note.isSet(.shared), "a document committed during the read: not cleared")
    a.clock += 300
    await a.live.checkCookies()
    XCTAssertFalse(note.isSet(.shared), "the next check clears it")

    // Another Mac's set of the site comes in during the read, before it's written here: the site waits for the next
    // read, and so does the note.
    note.note(.shared)
    aWebKit.duringRead = { [unowned self] in
      aWebKit.duringRead = nil
      self.a.live.ledger?.mutate { state -> Set<String> in
        let k = LiveCookies.key(profileKey: "personal", site: "shop.example").string
        let time = state.base[k]?.times[LiveCookies.field] ?? 0
        state.base[k]?.times[LiveCookies.field] = time + 1
        return []
      }
    }
    a.clock += 300
    await a.live.checkCookies()
    XCTAssertTrue(note.isSet(.shared), "a site's set changed during the read: not cleared")
    a.clock += 300
    await a.live.checkCookies()
    XCTAssertFalse(note.isSet(.shared), "read again whole: cleared")
  }

  /// The counts are the account's settings: a new note (a relaunch) reads them; a private profile is never noted.
  func testTheNoteIsKeptInTheSettingsAndNeverForAPrivateProfile() {
    let defaults = SyncFixtures.defaults()
    let note = WebKitCookieNote(defaults: defaults)
    note.note(.isolated(id: "w1"))
    note.note(.incognito(id: "p1"))
    let stamp = note.stamp(.isolated(id: "w1"))
    note.note(.isolated(id: "w1"))
    note.sent(.isolated(id: "w1"), upTo: stamp)
    let again = WebKitCookieNote(defaults: defaults)
    XCTAssertTrue(again.isSet(.isolated(id: "w1")), "noted after the stamp: still set, in a new instance too")
    XCTAssertFalse(again.isSet(.shared))
    XCTAssertFalse(again.isSet(.incognito(id: "p1")), "never for a private profile")
    again.sent(.isolated(id: "w1"), upTo: again.stamp(.isolated(id: "w1")))
    XCTAssertFalse(WebKitCookieNote(defaults: defaults).isSet(.isolated(id: "w1")))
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
    let suite = TestDefaults.name("account-cookie-marks-")
    let defaults = try XCTUnwrap(CountingDefaults(suiteName: suite))
    defer { TestDefaults.clear(suite) }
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

@MainActor
private final class ClockSleeps {
  private var waiting: [(at: Double, done: CheckedContinuation<Void, Never>)] = []
  private(set) var asked: [Double] = []

  func sleep(_ wait: Duration, from now: Double) async {
    let seconds = Double(wait.components.seconds) + Double(wait.components.attoseconds) / 1e18
    asked.append(seconds)
    await withCheckedContinuation { waiting.append((now + seconds, $0)) }
  }

  /// Ends the sleeps the clock has reached, and waits for the check each one began.
  func wake(at now: Double, _ live: LiveSyncService) async {
    let due = waiting.filter { $0.at <= now }
    waiting.removeAll { $0.at <= now }
    guard !due.isEmpty else { return }
    for sleep in due { sleep.done.resume() }
    await live.cookieChangeWork?.value
  }
}
