import JavaScriptCore
import XCTest
@testable import DewCore

/// Chromium net error → error page copy.
final class ErrorPageContentTests: XCTestCase {
  private let url = URL(string: "https://docs.example.co.uk/some/page")!

  private func page(_ code: Int, url: URL? = URL(string: "https://www.example.com/a")!, canGoBack: Bool = false, seed: UInt64 = 1) -> ErrorPageContent? {
    ErrorPageContent.make(code: code, url: url, canGoBack: canGoBack, seed: seed)
  }

  func testAbortedShowsNoPage() {
    XCTAssertNil(page(-3))
  }

  func testDefaultPageShowsTheCode() throws {
    let p = try XCTUnwrap(page(-1234))
    XCTAssertEqual(p.text, "If it means anything to you, the error code is -1234.")
    XCTAssertEqual(p.action, .reload)
    XCTAssertTrue(ErrorPageContent.confusedIcons.contains(p.icon))
  }

  func testNameNotResolvedIsABadHostWithEditLink() throws {
    let p = try XCTUnwrap(page(-105))
    XCTAssertTrue(ErrorPageContent.mythicalIcons.contains(p.icon))
    XCTAssertTrue(ErrorPageContent.mythWords.map { "Is this website \($0)?" }.contains(p.title), p.title)
    XCTAssertEqual(p.text, "This website doesn't seem to exist… If it means anything to you, we call this a \"bad host\".")
    XCTAssertEqual(p.action, .editURL)
  }

  func testInvalidURLIsABadURLWithTryAgain() throws {
    let p = try XCTUnwrap(page(-300))
    XCTAssertEqual(p.text, "This website doesn't seem to exist… If it means anything to you, we call this a \"bad URL\".")
    XCTAssertEqual(p.action, .reload)
  }

  func testTimeoutsUseSlowAnimalsAndTheSite() throws {
    for code in [-7, -118] {
      let p = try XCTUnwrap(page(code))
      XCTAssertTrue(ErrorPageContent.slowIcons.contains(p.icon))
      XCTAssertEqual(p.text, "Something seems to be wrong with the server at example.com.")
      XCTAssertEqual(p.action, .reload)
    }
  }

  func testUnknownSchemeMentionsTheScheme() throws {
    let p = try XCTUnwrap(page(-302, url: URL(string: "zoommtg://join?id=1")))
    XCTAssertEqual(p.icon, "🙈")
    XCTAssertEqual(p.text, "It's probably related to the \"zoommtg://\" at the start of the link.")
    XCTAssertEqual(p.action, .editURL)
    XCTAssertEqual(try XCTUnwrap(page(-302, url: nil)).text, "It's probably related to the \"scheme\" at the start of the link.")
  }

  func testBlockedChromiumPageIsDewCantOpenWithEditLink() throws {
    let p = try XCTUnwrap(page(-22, url: URL(string: "chrome://history-sync-optin/"), canGoBack: true))
    XCTAssertEqual(p.icon, "🙈")
    XCTAssertEqual(p.title, "Dew can't open this page…")
    XCTAssertEqual(p.text, "It's probably related to the \"chrome://\" at the start of the link.")
    XCTAssertEqual(p.action, .editURL)
    // dew://extensions loads, and fails, as chrome://extensions.
    XCTAssertEqual(try XCTUnwrap(page(-22, url: URL(string: "chrome://extensions"))).text,
                   "It's probably related to the \"dew://\" at the start of the link.")
  }

  func testWebsiteDown() throws {
    for code in [-102, -104, -109] {
      let p = try XCTUnwrap(page(code))
      XCTAssertEqual(p.icon, "💥")
      XCTAssertEqual(p.text, "The servers for example.com seem to be down. Maybe contact them?")
      XCTAssertEqual(p.action, .reload)
    }
  }

  func testConnectionDroppedAndOffline() throws {
    // -137 (no DNS, as when the Wi-Fi drops) is retried as a dropped connection (`ErrorAutoRetry`): the card says so.
    for code in [-101, -21, -100, -137] {
      let p = try XCTUnwrap(page(code))
      XCTAssertEqual(p.icon, "😭")
      XCTAssertEqual(p.title, "Internet dropped!")
    }
    // Only a page the card retries by itself is promised it comes back (`RaccoonGame.replacesTryAgain`).
    let offline = try XCTUnwrap(ErrorPageContent.make(code: -106, url: URL(string: "https://www.example.com/a"), canGoBack: false,
                                                      seed: 1, reloadsByItself: true))
    XCTAssertEqual(offline.title, "No internet!")
    XCTAssertEqual(offline.text, "Oops, your internet connection is down. This page loads again by itself once you're back online.")
    let notRetried = try XCTUnwrap(page(-106))
    XCTAssertEqual(notRetried.text, "Oops, it looks like your internet connection is down.")
    XCTAssertEqual(notRetried.action, .reload)
  }

  func testRedirectsAndGibberish() throws {
    XCTAssertEqual(try XCTUnwrap(page(-310)).title, "Diiizzzzyyyy")
    let gibberish = try XCTUnwrap(page(-324))
    XCTAssertEqual(gibberish.title, "Confused!")
    XCTAssertEqual(gibberish.action, .editURL)
    XCTAssertEqual(try XCTUnwrap(page(-320, canGoBack: true)).action, .goBack)
  }

  func testFileNotFoundUsesSiteAndBackOrEdit() throws {
    let p = try XCTUnwrap(page(-6, url: url))
    XCTAssertTrue(ErrorPageContent.mythWords.map { "Is this webpage \($0)?" }.contains(p.title))
    XCTAssertEqual(p.text, "This webpage doesn't seem to exist on example.co.uk.")
    XCTAssertEqual(p.action, .editURL)
    XCTAssertEqual(try XCTUnwrap(page(-6, canGoBack: true)).action, .goBack)
  }

  /// A certificate's date error while Dew's server says the Mac's clock is off: the clock is the reason, and setting it
  /// the fix. Any other certificate error, or a date error on a clock that's right (or not known), keeps the usual text.
  func testACertificateDateErrorOnAWrongClockSaysTheClockIsTheReason() throws {
    let url = URL(string: "https://www.example.com/a")!
    for (clock, way) in [(ServerClock.Skew.ahead, "ahead"), (.behind, "behind")] {
      for noWayPast in [false, true] {
        let p = try XCTUnwrap(ErrorPageContent.make(code: -201, url: url, canGoBack: true, seed: 1, noWayPast: noWayPast, clock: clock))
        XCTAssertEqual(p.text, "Your Mac's clock is \(way), so Dew can't check www.example.com's certificate: "
                       + "set the right date and time in System Settings.")
        XCTAssertEqual(p.title, "This connection isn't private")
        XCTAssertEqual(p.proceed, noWayPast ? nil : .continueAnyway, "the buttons stay as they were")
      }
      let other = try XCTUnwrap(ErrorPageContent.make(code: -202, url: url, canGoBack: true, seed: 1, clock: clock))
      XCTAssertEqual(other.text, "www.example.com's certificate isn't valid, so someone could be pretending to be it.",
                     "not a date error: the clock isn't the reason")
    }
    let rightClock = try XCTUnwrap(ErrorPageContent.make(code: -201, url: url, canGoBack: true, seed: 1, clock: nil))
    XCTAssertEqual(rightClock.text, "www.example.com's certificate isn't valid, so someone could be pretending to be it.")
  }

  func testSSLAndCertificates() throws {
    let ssl = try XCTUnwrap(page(-107))
    XCTAssertEqual(ssl.title, "This connection is not secure.")
    XCTAssertEqual(ssl.text, "We can't connect safely to example.com due to something called an \"SSL error\".")
    for code in [-200, -202, -219, -299] {
      // The warning (Chrome's committed interstitial): Go back to the page they were on (Edit Link with none), and
      // Continue anyway.
      for canGoBack in [true, false] {
        let cert = try XCTUnwrap(page(code, canGoBack: canGoBack))
        XCTAssertEqual(cert.icon, "✋")
        XCTAssertEqual(cert.title, "This connection isn't private")
        XCTAssertEqual(cert.action, canGoBack ? .backToSafety : .editURL, "\(code), canGoBack \(canGoBack)")
        XCTAssertEqual(cert.proceed, .continueAnyway)
        XCTAssertEqual(cert.text, "www.example.com's certificate isn't valid, so someone could be pretending to be it.")
        // A host that only allows secure connections (HSTS): no Continue anyway, and why.
        let strict = try XCTUnwrap(ErrorPageContent.make(code: code, url: URL(string: "https://www.example.com/a")!, canGoBack: canGoBack,
                                                         seed: 1, noWayPast: true))
        XCTAssertEqual(strict.action, canGoBack ? .backToSafety : .editURL, "\(code), canGoBack \(canGoBack)")
        XCTAssertNil(strict.proceed)
        XCTAssertEqual(strict.text, "www.example.com only allows secure connections, and its certificate isn't valid, so Dew can't open it.")
        // What an agent reads in the page's place (`AgentErrorCard`): the same card, its ways out as commands.
        let warning = AgentErrorCard(error: LoadError(code: code, description: "ERR_CERT", failedURL: URL(string: "https://www.example.com/a")!))
        let back = canGoBack ? "dew dialog dismiss" : "dew navigate <url>"
        XCTAssertEqual(warning.readout(canGoBack: canGoBack, noWayPast: false).waysOut.map(\.command), [back, "dew dialog accept"])
        let strictRead = warning.readout(canGoBack: canGoBack, noWayPast: true)
        XCTAssertEqual(strictRead.waysOut.map(\.command), [back], "no way past: no accept")
        XCTAssertEqual(strictRead.text, strict.text)
        // `dew mcp`'s agent tool can't go past it: Continue anyway is the person's, with no command.
        let personOnly = warning.readout(canGoBack: canGoBack, noWayPast: false, personOnly: true)
        XCTAssertEqual(personOnly.waysOut.map(\.command), [back, nil], "the agent tool: no accept")
        XCTAssertTrue(personOnly.lines.contains("- Continue anyway: only the person can, in Dew"), personOnly.lines)
        // Loading again (Continue anyway, a reload): waited for, not given again.
        let loading = AgentErrorCard(error: warning.error, loading: true).readout(canGoBack: canGoBack, noWayPast: false)
        XCTAssertEqual(loading.waysOut.map(\.command), [back, "dew wait"], "loading again: wait, no second accept")
      }
    }
    // A site with no secure connection whose http address the engine turned away (HTTPS-First): the warning for it, with
    // Go back (Edit Link with none) and Continue to site, whatever the code (Chromium's -20, a WebKit page's own).
    for canGoBack in [true, false] {
      let insecure = try XCTUnwrap(ErrorPageContent.make(code: -20, url: URL(string: "http://www.example.com/a")!,
                                                         canGoBack: canGoBack, seed: 1, httpsFirst: true))
      XCTAssertEqual(insecure.icon, "✋")
      XCTAssertEqual(insecure.title, "This site isn't secure")
      XCTAssertEqual(insecure.text, "www.example.com doesn't support a secure connection, so others on your network could see or change what you send.")
      XCTAssertEqual(insecure.action, canGoBack ? .backToSafety : .editURL)
      XCTAssertEqual(insecure.proceed, .continueToSite)
      XCTAssertEqual(insecure.proceed?.rawValue, "Continue to site")
      // An agent goes back; Continue to site lets the site's http through for days, so it's the person's alone.
      let warning = AgentErrorCard(error: LoadError(code: -20, description: "ERR_BLOCKED_BY_CLIENT",
                                                    failedURL: URL(string: "http://www.example.com/a")!, httpsFirst: true))
      let read = warning.readout(canGoBack: canGoBack, noWayPast: false)
      XCTAssertEqual(read.title, insecure.title)
      XCTAssertEqual(read.waysOut.map(\.command), [canGoBack ? "dew back" : "dew navigate <url>", nil])
      XCTAssertEqual(read.waysOut.last?.button, "Continue to site")
      XCTAssertTrue(warning.refusal.contains("dew back"), warning.refusal)
    }
    // The engine's security warnings (its -20 with `securityWarning`): Dew's warning for each, never the -20 card. The way
    // past is the person's alone; an agent goes back, or opens the site a lookalike looks like.
    let form = URL(string: "http://insecure.example/submit")!
    let lookalike = URL(string: "http://google.com.evil.example/")!
    let rows: [(warning: SecurityWarning, failed: URL, canGoBack: Bool, title: String, text: String, action: ErrorPageContent.Action,
                actionTitle: String, proceed: ErrorPageContent.Action, agent: [String?])] = [
      (SecurityWarning(kind: .insecureForm, warnedURL: form), form, true, "This form isn't secure",
       "This form sends what you enter to insecure.example without a secure connection, so others on your network could see it.",
       .backToSafety, "Go back", .sendAnyway, ["dew back", nil]),
      (SecurityWarning(kind: .insecureForm, warnedURL: form), form, false, "This form isn't secure",
       "This form sends what you enter to insecure.example without a secure connection, so others on your network could see it.",
       .editURL, "Edit Link", .sendAnyway, ["dew navigate <url>", nil]),
      (SecurityWarning(kind: .lookalike, warnedURL: lookalike, suggestedURL: URL(string: "https://www.google.com/")!), lookalike, true,
       "This isn't google.com", "google.com.evil.example only looks like google.com. Sites like this are often made to trick people.",
       .openSuggestedSite, "Open google.com", .continueToSite, ["dew navigate https://www.google.com/", nil]),
      // A redirect: the warning names the lookalike it started at, not where the load failed.
      (SecurityWarning(kind: .lookalike, warnedURL: lookalike, suggestedURL: URL(string: "https://google.com/")!),
       URL(string: "https://landing.example/")!, true,
       "This isn't google.com", "google.com.evil.example only looks like google.com. Sites like this are often made to trick people.",
       .openSuggestedSite, "Open google.com", .continueToSite, ["dew navigate https://google.com/", nil]),
      (SecurityWarning(kind: .lookalike, warnedURL: URL(string: "http://xn--ggle-0nda.com/")!), URL(string: "http://xn--ggle-0nda.com/")!,
       false, "This site may be fake",
       "xn--ggle-0nda.com uses letters that look like others, so it could be pretending to be a site you know.",
       .editURL, "Edit Link", .continueToSite, ["dew navigate <url>", nil]),
    ]
    for row in rows {
      let label = "\(row.warning.kind) \(row.failed) back \(row.canGoBack)"
      let card = try XCTUnwrap(ErrorPageContent.make(code: -20, url: row.failed, canGoBack: row.canGoBack, seed: 1,
                                                     securityWarning: row.warning), label)
      XCTAssertEqual(card.icon, "✋", label)
      XCTAssertEqual(card.title, row.title, label)
      XCTAssertEqual(card.text, row.text, label)
      XCTAssertEqual(card.action, row.action, label)
      XCTAssertEqual(card.actionTitle, row.actionTitle, label)
      XCTAssertEqual(card.proceed, row.proceed, label)
      let agent = AgentErrorCard(error: LoadError(code: -20, description: "ERR_BLOCKED_BY_CLIENT", failedURL: row.failed,
                                                  securityWarning: row.warning))
      let read = agent.readout(canGoBack: row.canGoBack, noWayPast: false)
      XCTAssertEqual(read.title, row.title, label)
      XCTAssertEqual(read.waysOut.map(\.command), row.agent, label)
      XCTAssertEqual(read.waysOut.map(\.button), [row.actionTitle, row.proceed.rawValue], label)
      let loading = AgentErrorCard(error: agent.error, loading: true)
      let wait = try XCTUnwrap(loading.readout(canGoBack: row.canGoBack, noWayPast: false).waysOut.first, label)
      XCTAssertEqual(wait.command, "dew wait", "\(label): loading again is waited for, not given again")
      if row.action == .openSuggestedSite {
        // Open google.com loads google.com, not the lookalike again.
        let both = "Continue to site or a reload is loading \(row.failed.host() ?? "") again, or Open google.com is loading google.com"
        XCTAssertEqual(wait.note, both, label)
        XCTAssertTrue(loading.refusal.contains(both), "\(label): \(loading.refusal)")
      }
    }
    XCTAssertEqual(try XCTUnwrap(page(-20)).title, "Something is going on…", "any other block keeps the usual card")
    let other = try XCTUnwrap(ErrorPageContent.make(code: -107, url: nil, canGoBack: false, seed: 1, noWayPast: true))
    XCTAssertEqual(other.action, .reload, "only a certificate error's card changes")
    XCTAssertNil(other.proceed)
    XCTAssertEqual(ErrorPageContent.certificateDescription(host: nil, noWayPast: true),
                   "This site only allows secure connections, and its certificate isn't valid, so Dew can't open it.")
  }

  /// A server that asked for a certificate and turned the connection down, however it did: the page says so, and
  /// chooses one when any matches. A server that never asked keeps its code's own page, and so does any other failure.
  func testASiteThatNeedsACertificateSaysSoAndOffersToChooseOne() throws {
    let some = Data([1])
    let rows: [(label: String, codes: [Int], status: ClientCertificateChoices.Status?, title: String?, text: String?, action: ErrorPageContent.Action)] = [
      ("Cancel", [-107, -101, -100, -110, -117], .init(answer: .withoutOne, canChoose: true), "This site needs a certificate",
       "example.com opens only with a certificate it accepts.", .chooseCertificate),
      ("a wrong one", [-107, -101, -100, -110, -117], .init(answer: .certificate(some), canChoose: true), "This site needs a certificate",
       "example.com didn't accept the certificate you chose.", .chooseCertificate),
      ("nothing matches", [-107, -101, -100, -110, -117], .init(answer: .withoutOne, canChoose: false), "This site needs a certificate",
       "None in your keychain matches what example.com accepts. Whoever runs the site can give you one.", .reload),
      ("asked, unknown to Dew", [-110, -117], nil, "This site needs a certificate", nil, .reload),
      ("never asked", [-107, -101], nil, nil, nil, .reload),
      ("dropped after it opened with the same answer", [-107, -101, -100], .init(answer: .withoutOne, canChoose: true, hasOpened: true), nil, nil, .reload),
      ("refused by name after it opened", [-110, -117], .init(answer: .withoutOne, canChoose: true, hasOpened: true),
       "This site needs a certificate", nil, .chooseCertificate),
      ("another failure", [-118, -102], .init(answer: .withoutOne, canChoose: true), nil, nil, .reload),
    ]
    for row in rows {
      for code in row.codes {
        let label = "\(row.label), \(code)"
        let made = try XCTUnwrap(ErrorPageContent.make(code: code, url: URL(string: "https://www.example.com/a"), canGoBack: true, seed: 1,
                                                       clientCertificate: row.status), label)
        if let title = row.title { XCTAssertEqual(made.title, title, label) } else { XCTAssertNotEqual(made.title, "This site needs a certificate", label) }
        if let text = row.text { XCTAssertEqual(made.text, text, label) }
        XCTAssertEqual(made.action, row.action, label)
      }
    }
    let card = AgentErrorCard(error: LoadError(code: -107, description: "ERR", failedURL: URL(string: "https://www.example.com/a")!),
                              clientCertificate: .init(answer: .withoutOne, canChoose: true))
    XCTAssertTrue(card.refusal.contains("only the person can choose a certificate"), card.refusal)
  }

  func testSeedIsStableAndVaries() {
    XCTAssertEqual(page(-105, seed: 42), page(-105, seed: 42))
    let icons = Set((0..<64).compactMap { page(-105, seed: UInt64($0))?.icon })
    XCTAssertGreaterThan(icons.count, 3)
    let titles = Set((0..<64).compactMap { page(-105, seed: UInt64($0))?.title })
    XCTAssertEqual(titles.count, 3)
  }

  func testSecondLevelDomain() throws {
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "https://a.b.example.com/x")), "example.com")
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "https://www.bbc.co.uk")), "bbc.co.uk")
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "http://localhost:8080")), "localhost")
    // An address or a local network name is the whole host.
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "https://192.168.1.20:8443/")), "192.168.1.20")
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "https://[::ffff:10.0.0.2]/")), "::ffff:10.0.0.2")
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "https://printer.office.local/")), "printer.office.local")
    XCTAssertTrue(try XCTUnwrap(page(-107, url: URL(string: "https://172.16.5.9/"))).text.contains(" 172.16.5.9 "))
    XCTAssertNil(SiteName.secondLevelDomain(of: URL(string: "about:blank")))
    XCTAssertEqual(SiteName.origin(of: URL(string: "https://intranet.example.com:8443/a")), "https://intranet.example.com:8443")
  }

  // MARK: Catch the Raccoon (the game on the no-internet card)

  func testTheGameIsOfferedOnlyWithNoInternetAndInACardItFits() {
    // Wherever the no-internet card shows, a mini-window's included: its page goes back to the main window for the game.
    XCTAssertTrue(RaccoonGame.offered(code: -106))
    for code in [-105, -102, -101, -21, -7, -118, -137, -22, -200, -1234] {
      XCTAssertFalse(RaccoonGame.offered(code: code), "\(code)")
    }
    // The game takes Try Again's place only for a page that comes back by itself: never a sent form, which a retry
    // would resend without its form, nor an address the card doesn't retry.
    let page = URL(string: "https://www.example.com/a")
    XCTAssertTrue(RaccoonGame.replacesTryAgain(LoadError(code: -106, description: "", failedURL: page)))
    XCTAssertFalse(RaccoonGame.replacesTryAgain(LoadError(code: -106, description: "", failedURL: page, isPost: true)), "a sent form")
    XCTAssertFalse(RaccoonGame.replacesTryAgain(LoadError(code: -106, description: "", failedURL: URL(string: "ftp://example.com/a"))))
    XCTAssertFalse(RaccoonGame.replacesTryAgain(LoadError(code: -105, description: "", failedURL: page)))
    // A split or side pane at the smallest window (280 pt) still offers it.
    XCTAssertTrue(RaccoonGame.fits(CGSize(width: 280, height: 400)))
    XCTAssertTrue(RaccoonGame.fits(CGSize(width: 240, height: 200)))
    XCTAssertFalse(RaccoonGame.fits(CGSize(width: 239, height: 600)))
    XCTAssertFalse(RaccoonGame.fits(CGSize(width: 900, height: 199)))
    XCTAssertFalse(RaccoonGame.keeps(isPrivate: true))
    XCTAssertTrue(RaccoonGame.keeps(isPrivate: false))
  }

  /// A best score and sound switch kept before the game's rename (its former keys) carry over to its own keys,
  /// once, and never over a value the new keys already have.
  func testTheGamesSavedScoreAndSoundCarryOverFromItsFormerKeys() throws {
    let suite = TestDefaults.name("RaccoonGameKeys.")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { TestDefaults.clear(suite) }
    defaults.set(4200, forKey: "FindTheRaccoon.best")
    defaults.set(true, forKey: "FindTheRaccoon.sound")
    RaccoonGame.carryFormerKeys(defaults)
    XCTAssertEqual(defaults.integer(forKey: RaccoonGame.bestKey), 4200)
    XCTAssertTrue(defaults.bool(forKey: RaccoonGame.soundKey))
    XCTAssertNil(defaults.object(forKey: "FindTheRaccoon.best"), "read once")
    // A score made since stays.
    defaults.set(9000, forKey: RaccoonGame.bestKey)
    defaults.set(100, forKey: "FindTheRaccoon.best")
    RaccoonGame.carryFormerKeys(defaults)
    XCTAssertEqual(defaults.integer(forKey: RaccoonGame.bestKey), 9000)
  }

  /// The page's only messages: a whole score in range, the sound switch, or which of its five tabs a raccoon has.
  /// Anything else is dropped.
  func testTheGameMayOnlySendItsBestScoreAndItsSoundSwitch() {
    let cases: [(Any, RaccoonGame.Message?)] = [
      (["best": NSNumber(value: 1200)], .best(1200)),
      (["best": NSNumber(value: 0)], .best(0)),
      (["best": NSNumber(value: 999_999)], .best(999_999)),
      (["best": NSNumber(value: 1_000_000)], nil),
      (["best": NSNumber(value: -5)], nil),
      (["best": NSNumber(value: 12.5)], nil),
      (["best": NSNumber(value: Double.nan)], nil),
      (["best": NSNumber(value: true)], nil),
      (["best": "1200"], nil),
      (["sound": NSNumber(value: true)], .sound(true)),
      (["sound": NSNumber(value: false)], .sound(false)),
      (["sound": NSNumber(value: 1)], nil),
      (["best": NSNumber(value: 10), "sound": NSNumber(value: true)], nil),
      (["tabs": ["Inbox"]], nil),
      (["taken": NSNumber(value: 0)], .taken(0)),
      (["taken": NSNumber(value: 31)], .taken(31)),
      (["taken": NSNumber(value: 32)], nil),
      (["taken": NSNumber(value: -1)], nil),
      (["taken": NSNumber(value: 2.5)], nil),
      (["taken": NSNumber(value: true)], nil),
      (["taken": [1]], nil),
      (["raid": NSNumber(value: 4)], .raid(4)),
      (["raid": NSNumber(value: 33)], .raid(33)),
      (["raid": NSNumber(value: 1024)], .raid(1024)),
      (["raid": NSNumber(value: 32768)], nil),
      (["taken": NSNumber(value: 33)], nil),
      (["raid": NSNumber(value: true)], nil),
      ("best", nil),
      (NSNumber(value: 10), nil),
    ]
    for (body, expected) in cases { XCTAssertEqual(RaccoonGame.message(body), expected, "\(body)") }
  }

  func testTheKeptBestNeverGoesDownAndTheStartScriptIsBounded() {
    XCTAssertEqual(RaccoonGame.keptBest(stored: 500, reported: 300), 500)
    XCTAssertEqual(RaccoonGame.keptBest(stored: 500, reported: 800), 800)
    XCTAssertEqual(RaccoonGame.keptBest(stored: 0, reported: 5_000_000), RaccoonGame.maxScore)
    XCTAssertEqual(RaccoonGame.bootstrapScript(best: 42, sound: true), "window.__dew = Object.freeze({ best: 42, sound: true });")
    XCTAssertEqual(RaccoonGame.bootstrapScript(best: -3, sound: false), "window.__dew = Object.freeze({ best: 0, sound: false });")
    // The person's page names for the game's tabs: at most five, each cut to 40 with no control or direction marks, as
    // JSON text (a quote or a script tag in a title stays text). A page with nothing to show is left out before the count.
    let long = String(repeating: "a", count: 60)
    XCTAssertEqual(RaccoonGame.tabNames(["Inbox", "  ", "a\u{202E}b\nc", long, "4", "5", "6"]), ["Inbox", "abc", String(repeating: "a", count: 40), "4", "5"])
    XCTAssertEqual(RaccoonGame.bootstrapScript(best: 1, sound: false, tabs: ["Say \"hi\"", "</script>"]),
                   "window.__dew = Object.freeze({ best: 1, sound: false, tabs: Object.freeze([\"Say \\\"hi\\\"\",\"<\\/script>\"]) });")
    XCTAssertEqual(RaccoonGame.bootstrapScript(best: 1, sound: false, tabs: ["A"], rows: true),
                   "window.__dew = Object.freeze({ best: 1, sound: false, tabs: Object.freeze([\"A\"]), rows: true });")
    XCTAssertEqual(RaccoonGame.bootstrapScript(best: 1, sound: false, rows: true), "window.__dew = Object.freeze({ best: 1, sound: false });",
                   "no rows without names")
    XCTAssertEqual(RaccoonGame.takenFlags(0b00101, count: 3), [true, false, true])
    let raid = RaccoonGame.raidFlags(0b00100_00010_00111, count: 3)
    XCTAssertEqual(raid.out, [true, true, true], "three raccoons out")
    XCTAssertEqual(raid.fromEdge, [false, true, false], "the second came from the window's far edge")
    XCTAssertEqual(raid.fromTop, [false, false, true], "the third came down from the window's top")
    XCTAssertEqual(RaccoonGame.takenFlags(0b11111, count: 2), [true, true], "only the tabs Dew named")
    XCTAssertEqual(RaccoonGame.takenFlags(0b00001, count: 9).count, RaccoonGame.tabCount)
    // The deal waits for the sidebar's rows (laid out and scrolled a moment after the page area) to be there and at
    // rest, never for a sidebar that is hidden, a workspace with no page to name a tab after, or longer than `dealWait`.
    let steady = RaccoonGame.dealSteadyLooks
    let waits: [(eligible: Int, onScreen: Int, steady: Int, sidebar: Bool, waited: TimeInterval, expected: Bool)] = [
      (2, 0, steady, true, 0, true), (2, 0, steady, true, 1.95, true), (2, 0, steady, true, RaccoonGame.dealWait, false),
      (2, 1, 1, true, 0.1, true), (2, 1, steady - 1, true, 0.1, true), (2, 1, steady, true, 0.1, false),
      (2, 1, 1, true, RaccoonGame.dealWait, false), (2, 0, 1, false, 0, false), (2, 2, 1, false, 0, false), (0, 0, 1, true, 0, false),
    ]
    for row in waits {
      XCTAssertEqual(RaccoonGame.dealWaits(eligible: row.eligible, onScreen: row.onScreen, steadyLooks: row.steady, sidebarShown: row.sidebar,
                                           waited: row.waited), row.expected, "\(row)")
    }
  }

  /// The card's raccoon is the game's own: the game's sprite code (its `PAL`, its `SRC` parts and the `compose` calls
  /// that make `SPR`), run in JavaScriptCore from the bundled page, gives the very rows and colors `RaccoonCardArt` has.
  func testTheCardsRaccoonIsTheGamesOwnArt() throws {
    let page = try String(contentsOf: TestCheckout.file("Sources/DewApp/Resources/CatchTheRaccoon.html"), encoding: .utf8)
    func slice(from start: String, through end: String) throws -> String {
      let from = try XCTUnwrap(page.range(of: start), "the game has no \(start)")
      let last = try XCTUnwrap(page.range(of: end, range: from.upperBound..<page.endIndex), "the game has no \(end)")
      let lineEnd = page[last.upperBound...].firstIndex(of: "\n") ?? page.endIndex
      return String(page[from.lowerBound..<lineEnd])
    }
    let palette = try slice(from: "const PAL={", through: "};")
    let sprites = try slice(from: "const SRC={", through: "compose('rac_peek1'")
    let names = RaccoonCardArt.Frame.allCases.map(\.rawValue)
    let context = try XCTUnwrap(JSContext())
    let made = context.evaluateScript("""
      (function(){\(palette)
      \(sprites)
      const out={};for(const n of \(names))out[n]=SPR[n];return JSON.stringify({pal:PAL,spr:out})})()
      """)?.toString()
    XCTAssertNil(context.exception, "the game's sprite code: \(String(describing: context.exception))")
    let game = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(made).utf8)) as? [String: Any])
    let gamePalette = try XCTUnwrap(game["pal"] as? [String: String])
    let gameRows = try XCTUnwrap(game["spr"] as? [String: [String]])
    for name in names {
      XCTAssertEqual(RaccoonCardArt.rows[name], gameRows[name], "\(name): make RaccoonCardArt's rows again from the game")
    }
    var used = Set<Character>()
    for rows in RaccoonCardArt.rows.values { for row in rows { for c in row where c != "." { used.insert(c == "e" ? "k" : c) } } }
    XCTAssertEqual(Set(RaccoonCardArt.palette.keys), used, "the palette is the colors the frames use")
    for (key, rgb) in RaccoonCardArt.palette {
      XCTAssertEqual(String(format: "#%06x", rgb), gamePalette[String(key)]?.lowercased(), "\(key)'s color")
    }
    for frame in RaccoonCardArt.Frame.allCases {
      let image = try XCTUnwrap(RaccoonCardArt.image(frame), "\(frame)")
      XCTAssertEqual(image.width, RaccoonCardArt.size(frame).width)
      XCTAssertEqual(image.height, RaccoonCardArt.size(frame).height)
    }
  }

  /// What an agent reads in the place of Dew's error card (`AgentErrorCard.readout`): the card's title and text, and its
  /// buttons as commands (Try Again `dew reload`, Go Back `dew back`, Edit Link `dew navigate`); the person's own buttons
  /// (Open in Chromium, a local page's Start, Show log, Start again, Open in Terminal and Copy) with no command; while it
  /// tries again, `dew wait`.
  func testAnAgentReadsEveryCardWithItsButtonsAsCommands() {
    func card(_ code: Int, _ url: String = "https://www.example.com/a") -> AgentErrorCard {
      AgentErrorCard(error: LoadError(code: code, description: "ERR", failedURL: URL(string: url)!))
    }
    func commands(_ readout: AgentErrorCard.Readout) -> [String?] { readout.waysOut.map(\.command) }

    let down = card(-102).readout(canGoBack: true, noWayPast: false, extras: .init(retriesByItself: true))
    XCTAssertEqual(down.dataKey, "errorPage")
    XCTAssertEqual(commands(down), ["dew reload"])
    XCTAssertTrue(card(-102).refusal.contains("dew reload"), card(-102).refusal)

    // No internet: the card as it looks, the raccoon and Catch the Raccoon! (the person's), no Try Again; ⌘R is
    // still `dew reload`, a way the card's picture leaves out.
    let offline = card(-106).readout(canGoBack: true, noWayPast: false, extras: .init(retriesByItself: true, offersGame: true))
    XCTAssertEqual(offline.waysOut.map(\.button), ["Catch the Raccoon!", "⌘R"])
    XCTAssertEqual(commands(offline), [nil, "dew reload"])
    XCTAssertEqual(offline.waysOut.map(\.onCard), [true, false])
    XCTAssertTrue(offline.raccoon)
    XCTAssertEqual(offline.text, "Oops, your internet connection is down. This page loads again by itself once you're back online.")
    // A sent form never loads again by itself: as its card shows it, the raccoon, Try Again, and the game's button under it.
    let sent = AgentErrorCard(error: LoadError(code: -106, description: "ERR", failedURL: URL(string: "https://www.example.com/a")!, isPost: true))
      .readout(canGoBack: true, noWayPast: false, extras: .init(offersGame: true))
    XCTAssertEqual(sent.waysOut.map(\.button), ["Try Again", "Catch the Raccoon!"])
    XCTAssertEqual(commands(sent), ["dew reload", nil])
    XCTAssertTrue(sent.raccoon)
    XCTAssertEqual(sent.text, "Oops, it looks like your internet connection is down.")
    // A Peek's or pop-up's card offers no game.
    let peek = card(-106).readout(canGoBack: true, noWayPast: false)
    XCTAssertEqual(commands(peek), ["dew reload"])
    XCTAssertFalse(peek.raccoon)

    XCTAssertEqual(commands(card(-6).readout(canGoBack: true, noWayPast: false)), ["dew back"], "not found: Go Back")
    XCTAssertEqual(commands(card(-6).readout(canGoBack: false, noWayPast: false)), ["dew navigate <url>"], "with nowhere to go: Edit Link")
    XCTAssertEqual(commands(card(-105).readout(canGoBack: true, noWayPast: false)), ["dew navigate <url>"], "a bad host: Edit Link")

    let webKit = card(-102).readout(canGoBack: true, noWayPast: false, extras: .init(offersChromium: true))
    XCTAssertEqual(commands(webKit), ["dew reload", nil], "Open in Chromium is the person's")

    let local = LocalProjectCopy.Refused(title: "site isn't running", text: "Start it.", command: "bun run dev",
                                         folder: URL(fileURLWithPath: "/tmp/site"))
    let refused = card(-102, "http://localhost:3000/").readout(canGoBack: true, noWayPast: false, extras: .init(local: local))
    XCTAssertEqual(refused.title, local.title, "the local page's own card")
    XCTAssertEqual(commands(refused), ["dew reload", nil, nil], "Open in Terminal and Copy are the person's")
    // Where Dew can run the project, the card's Start (and Copy), or its server's Show log or Start again, in Open in
    // Terminal's place: the person's, as no `dew` command starts a project.
    for (server, buttons) in [(LocalProjectCopy.Refused.Server.start, ["Try Again", "Start", "Copy “bun run dev”"]),
                              (.running, ["Try Again", "Show log"]), (.ended, ["Try Again", "Start again"])] {
      var offered = local
      offered.server = server
      let readout = card(-102, "http://localhost:3000/").readout(canGoBack: true, noWayPast: false, extras: .init(local: offered))
      XCTAssertEqual(readout.waysOut.map(\.button), buttons, "\(server)")
      XCTAssertEqual(commands(readout), ["dew reload"] + Array(repeating: nil, count: buttons.count - 1), "\(server): the person's")
    }

    let retrying = AgentErrorCard(error: card(-102).error, loading: true)
    XCTAssertEqual(commands(retrying.readout(canGoBack: true, noWayPast: false)), ["dew wait"], "trying again: wait, no second try")
    XCTAssertTrue(retrying.refusal.contains("dew wait"), retrying.refusal)
    XCTAssertFalse(retrying.readout(canGoBack: true, noWayPast: false).forPerson.contains("dew "), "Dew Agent's: no dew commands")

    XCTAssertFalse(AgentErrorCard.shows(LoadError(code: -3, description: "ERR_ABORTED", failedURL: nil)), "ERR_ABORTED has no card")
    XCTAssertTrue(AgentErrorCard.shows(LoadError(code: -9999, description: "ERR", failedURL: nil)), "an unknown error has one")
    XCTAssertEqual(card(-202).readout(canGoBack: true, noWayPast: false).dataKey, "certificateWarning", "the warning's own")
    // `dew console` and `dew network`: refused under a certificate warning only.
    XCTAssertFalse(card(-102).refusesLogs, "a site that's down: its logs are still read")
    XCTAssertTrue(card(-202).refusesLogs, "a certificate warning: refused")
    let chromium = card(-102).readout(canGoBack: true, noWayPast: false, extras: .init(logsReadable: true))
    XCTAssertTrue(chromium.lines.contains("dew console"), "a page with DevTools: its readout says its logs are still read")
    XCTAssertFalse(down.lines.contains("dew console"), "a WebKit page's has none to read")
  }
}
