import AppKit
import XCTest
@testable import DewCore

/// WebKit routing in the runtime (`WebKitRouting`, `TabRuntime.switchEngine`, `RoutingEngine`), on two mock engines: one
/// stands in for Chromium, the other for WebKit (it makes the pages `BrowserConfig.engine` asks for).
@MainActor
final class WebKitRoutingTests: XCTestCase {
  private var chromium: MockBrowserEngine!
  private var webKit: MockBrowserEngine!
  private var webKitMade = 0
  private var routing: RoutingEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var defaults: UserDefaults!
  private var opened: [(URL, String)] = []

  override func setUp() async throws {
    defaults = try XCTUnwrap(UserDefaults(suiteName: "webkit-routing-\(UUID())"))
    chromium = MockBrowserEngine(loadDuration: .zero)
    webKit = MockBrowserEngine(loadDuration: .zero)
    chromium.expiredWritesDelete = true
    webKit.expiredWritesDelete = true
    webKitMade = 0
    routing = RoutingEngine(primary: chromium, defaults: defaults) { [unowned self] in
      self.webKitMade += 1
      return self.webKit
    }
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let preferences = Preferences(defaults: defaults)
    actions = BrowserActions(library: library, preferences: preferences, effects: RecordingEffects())
    runtime = TabRuntime(engine: routing, library: library, actions: actions, preferences: preferences, history: nil)
    runtime.linkClickModifiers = { [] }
    preferences.playProtectedVideoWithWebKit = true
    opened = []
    runtime.webKitRouting.openInApp = { [unowned self] url, app in self.opened.append((url, app)); return true }
    runtime.webKitRouting.isInstalled = { $0 == "com.google.Chrome" }
    runtime.webKitRouting.defaultBrowser = { "com.apple.Safari" }
    runtime.webKitRouting.follow.hiddenPageRetry = .milliseconds(1)
    runtime.webKitRouting.follow.hiddenPageTries = 30
  }

  private func settle() async {
    for _ in 0..<5 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(20))
  }

  /// Runs what's already queued on the main queue, then returns: no waiting.
  private func drainMainQueue() async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
  }

  private func openTab(_ url: String) async -> BrowserTab {
    let tab = openTabImmediately(url)
    await settle()
    return tab
  }

  private func openTabImmediately(_ url: String) -> BrowserTab {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    return tab
  }

  private func page(_ tab: BrowserTab) -> MockBrowserHandle { runtime.browser(for: tab) as! MockBrowserHandle }

  private func report(_ tab: BrowserTab, _ json: String) {
    let p = page(tab)
    p.delegate?.browser(p, didReceiveScriptMessage: ProtectedPlaybackReport.messageName, body: json, origin: p.state.url, isMainFrame: true)
  }

  private let webKitFails = #"{"kind":"media-error","code":3,"keys":true,"keySystem":"com.apple.fps","trusted":true}"#
  private let chromiumFails = #"{"kind":"generate-rejected","keySystem":"com.widevine.alpha","trusted":true}"#

  // MARK: Off, and where pages open

  /// A WebKit page's try of its failed load keeps its card only while it's that try that starts (`WebKitFailedLoadRetry`):
  /// a try that never starts (canceled, handed to another app, saved, replaced) can't keep the card over the next page.
  func testAWebKitTryKeepsItsCardOnlyForTheLoadItStarts() {
    let down = URL(string: "http://127.0.0.1:3000/a")!, other = URL(string: "https://example.com/")!
    var retry = WebKitFailedLoadRetry()
    retry.trying(down)
    retry.decided(down)
    XCTAssertTrue(retry.started(), "the try's own load: its error stays")
    XCTAssertFalse(retry.started(), "the next load isn't the try")

    retry.trying(down)
    retry.decided(down)   // canceled by the policy, handed to another app or saved: it never starts
    retry.decided(other)  // a link, Back, another load
    XCTAssertFalse(retry.started(), "a try that never started keeps nothing over the next page")

    retry.trying(down)
    retry.ended()         // committed or failed
    XCTAssertFalse(retry.started())
  }

  /// Dew's page scripts reach the WebKit engine whether it's made before or after they're set (it takes the ones it runs).
  func testPageScriptsReachWebKitWhetherItIsMadeBeforeOrAfter() {
    let first = [PasswordsPageScript.userScript], second = [PasswordsPageScript.userScript, AutofillPageScript.userScript]
    routing.setUserScripts(first)
    XCTAssertEqual(chromium.userScripts, first)
    XCTAssertEqual(webKitMade, 0, "setting them makes no WebKit")
    _ = routing.webKitEngine()
    XCTAssertEqual(webKit.userScripts, first)
    routing.setUserScripts(second)
    XCTAssertEqual(webKit.userScripts, second)
    XCTAssertEqual(chromium.userScripts, second)
  }

  func testOffMakesNoWebKit() async throws {
    runtime.preferences.playProtectedVideoWithWebKit = false
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    XCTAssertEqual(webKitMade, 0, "off: WebKit is never made")
    XCTAssertFalse(routing.webKitStoresUsed)
    report(tab, chromiumFails)
    XCTAssertNil(tab.liveState.protectedVideoBar, "off: nothing of the funnel runs")
    // Its popups keep no routing state either: no sign-in or payment lock matched, no post or typing noted.
    let host = PopupHost()
    runtime.host = host
    page(tab).simulateWindowOpen(url: URL(string: "https://example.com/share")!, disposition: .newPopup,
                                 features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await settle()
    let popup = try XCTUnwrap(host.shown.first as? MockBrowserHandle)
    XCTAssertEqual(popup.pageEngine, .chromium)
    popup.simulateNavigation(to: URL(string: "https://checkout.stripe.com/c/pay/1")!, userGesture: true, isRedirect: false,
                             method: "POST", hasBody: true)
    popup.simulateUserEdit()
    await settle()
    XCTAssertTrue(runtime.popupLocks.isEmpty, "no lock matched")
    XCTAssertTrue(runtime.pendingPosts.isEmpty && runtime.postedPopups.isEmpty, "no post noted")
    XCTAssertTrue(runtime.typedPopups.isEmpty, "no typing noted")
  }

  /// Websites › Default settings › Engine "WebKit" (`DefaultEngineChoice`): every page goes to WebKit but the exceptions,
  /// with WebKit for protected video kept on for older builds; a site's own Engine wins, and its site menu moves the page
  /// at once.
  func testWebKitForEverythingAndASitesOwnEngine() async {
    runtime.preferences.playProtectedVideoWithWebKit = false
    XCTAssertEqual(runtime.webKitRouting.defaultChoice, .chromium, "the old switch off reads as Chromium")
    runtime.webKitRouting.setDefaultChoice(.webkit)
    XCTAssertTrue(runtime.preferences.playProtectedVideoWithWebKit, "older builds keep WebKit for protected video")
    XCTAssertEqual(library.defaultPagePreference.engine, .webkit, "kept on the default row (synced with it)")
    let tab = await openTab("https://example.com/")
    XCTAssertEqual(page(tab).pageEngine, .webkit, "an unlisted site in WebKit")
    let store = await openTab("https://chromewebstore.google.com/detail/x")
    XCTAssertEqual(page(store).pageEngine, .chromium, "the Chrome Web Store stays in Chromium")
    page(store).simulateNavigation(to: URL(string: "https://example.org/")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(store).pageEngine, .webkit, "leaving the store goes to WebKit")
    let row = PagePreference(host: "example.com")
    row.engine = .chromium
    library.addPagePreference(row)
    runtime.webKitRouting.siteEngineChanged(tab)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "the site's own Engine, at once from its site menu")
    // Back from WebKit for everything: a page there only because of it goes to Chromium at its next page.
    let byDefault = await openTab("https://example.net/")
    XCTAssertEqual(page(byDefault).pageEngine, .webkit)
    // A site's WebKit back to Default: its page goes back to Chromium at once from its site menu.
    let siteRow = PagePreference(host: "example.edu")
    siteRow.engine = .webkit
    library.addPagePreference(siteRow)
    let bySite = await openTab("https://example.edu/")
    XCTAssertEqual(page(bySite).pageEngine, .webkit)
    runtime.webKitRouting.setDefaultChoice(.chromiumWithProtectedVideoInWebKit)
    page(byDefault).simulateNavigation(to: URL(string: "https://app.example.net/")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(byDefault).pageEngine, .webkit, "within its site it stays (its WebKit cookies with it)")
    page(byDefault).simulateNavigation(to: URL(string: "https://example.org/next")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(byDefault).pageEngine, .chromium, "the default's WebKit page goes back with the default once it leaves its site")
    siteRow.engine = nil
    runtime.webKitRouting.siteEngineChanged(bySite)
    await settle()
    XCTAssertEqual(page(bySite).pageEngine, .chromium, "the site's WebKit page goes back with its Engine")
    XCTAssertNil(library.defaultPagePreference.engine)
    let unlisted = await openTab("https://example.net/")
    XCTAssertEqual(page(unlisted).pageEngine, .chromium, "back to Chromium for unlisted sites")
    runtime.webKitRouting.setDefaultChoice(.chromium)
    XCTAssertFalse(runtime.preferences.playProtectedVideoWithWebKit)
    XCTAssertFalse(runtime.webKitRouting.isOn, "Chromium: WebKit routing is off")
  }

  /// A page put in WebKit by the menu or a site's Engine (saved per host) stays in WebKit across its site, another host
  /// or a redirect included: moving engines mid-site would lose its WebKit cookies.
  func testAPageInWebKitByChoiceStaysWithinItsSite() async {
    runtime.preferences.playProtectedVideoWithWebKit = true
    let menu = await openTab("https://example.com/")
    runtime.webKitRouting.open(menu, in: .webkit)
    await settle()
    XCTAssertEqual(page(menu).pageEngine, .webkit)
    page(menu).simulateNavigation(to: URL(string: "https://app.example.com/")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(menu).pageEngine, .webkit, "another host of the same site stays in WebKit")
    page(menu).simulateNavigation(to: URL(string: "https://unrelated.test/")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(menu).pageEngine, .chromium, "another site, with nothing deciding, goes back to Chromium")
    let row = PagePreference(host: "example.edu")
    row.engine = .webkit
    library.addPagePreference(row)
    let bySite = await openTab("https://example.edu/start")
    XCTAssertEqual(page(bySite).pageEngine, .webkit)
    page(bySite).simulateNavigation(to: URL(string: "https://www2.example.edu/next")!, userGesture: false, isRedirect: true)
    await settle()
    XCTAssertEqual(page(bySite).pageEngine, .webkit, "a redirect within the site doesn't switch engines")
  }

  /// Before macOS 15.4 (`webKitPagesEverywhere` off) a Mac keeps pages in Chromium whatever the synced Engine choices
  /// say, the DRM list's streaming sites still in WebKit; and an agent's page is Chromium's everywhere.
  func testBeforeMacOS154AndAgentsPagesStayInChromium() async {
    runtime.webKitRouting.setDefaultChoice(.webkit)
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    runtime.webKitRouting.webKitPagesEverywhere = false
    let unlisted = await openTab("https://example.com/"), site = await openTab("https://example.org/")
    let video = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(unlisted).pageEngine, .chromium, "WebKit for everything waits for 15.4")
    XCTAssertEqual(page(site).pageEngine, .chromium, "so does a site's WebKit")
    XCTAssertEqual(page(video).pageEngine, .webkit, "protected video still plays in WebKit")
    runtime.webKitRouting.webKitPagesEverywhere = true
    let agents = library.workspaces.first { $0.isAgents } ?? {
      let hub = Workspace(id: Workspace.agentsWorkspaceId, title: "Agents")
      library.addToWorkspaces(hub)
      return hub
    }()
    let agentTab = actions.createTab(in: agents, url: URL(string: "https://example.com/")!, switchToTab: false)!
    runtime.ensureBrowser(for: agentTab)
    await settle()
    XCTAssertEqual(page(agentTab).pageEngine, .chromium, "an agent's page stays in Chromium under WebKit for everything")
  }

  func testListedPagesOpenInWebKitAndOthersInChromium() async {
    let other = await openTab("https://example.com/")
    XCTAssertEqual(page(other).pageEngine, .chromium)
    XCTAssertEqual(webKitMade, 0, "WebKit is made on the first WebKit page, not before")
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(tab.liveState.pageEngine, .webkit)
    XCTAssertEqual(webKitMade, 1)
    XCTAssertTrue(routing.webKitStoresUsed)
    XCTAssertEqual(page(tab).loadedURLs.last, URL(string: "https://www.netflix.com/watch/1")!, "loaded once the site's cookies are in WebKit's store")
  }

  /// A link to a listed page from a Chromium page switches before its request; a POST, a frame, a popup and a sign-in
  /// don't.
  func testSwitchingOnlyForABodylessMainFrameGet() async {
    let tab = await openTab("https://example.com/")
    let chromiumPage = page(tab)
    chromiumPage.simulateNavigation(to: URL(string: "https://www.netflix.com/login")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertTrue(page(tab) === chromiumPage, "a sign-in page keeps its engine (the lock)")
    chromiumPage.simulateNavigation(to: URL(string: "https://www.netflix.com/browse")!, userGesture: false, isRedirect: true)
    await settle()
    XCTAssertTrue(page(tab) === chromiumPage, "its landing inherits the lock")

    let other = await openTab("https://example.com/b")
    let posting = page(other)
    posting.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/2")!, userGesture: true, isRedirect: false, method: "POST", hasBody: true)
    await settle()
    XCTAssertTrue(page(other) === posting, "a form post stays where it is")
    XCTAssertEqual(posting.loadedURLs.last?.path, "/watch/2", "and loads there, unaltered")

    let third = await openTab("https://example.com/c")
    let before = page(third)
    before.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/3")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(third).pageEngine, .webkit, "a link's GET switches")
    XCTAssertTrue(before.isClosed, "the old page closed once the new one committed")
    XCTAssertFalse(before.loadedURLs.contains(URL(string: "https://www.netflix.com/watch/3")!), "Chromium never requested it")
    XCTAssertEqual(page(third).loadedURLs, [URL(string: "https://www.netflix.com/watch/3")!], "one load in WebKit")

    // An extension's own page as that WebKit page's document is its Chromium copy's (WebKit serves only its frames).
    let options = URL(string: "chrome-extension://abcdefghijklmnopabcdefghijklmnop/options.html")!
    page(third).simulateNavigation(to: options, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(third).pageEngine, .chromium, "an extension's page goes to Chromium")
    XCTAssertEqual(page(third).loadedURLs.last, options, "and loads there")
  }

  /// A page another page opened (`target=_blank`, adopted as a page) keeps its opener's engine for its whole life.
  func testAChildKeepsItsOpenersEngine() async {
    let tab = await openTab("https://example.com/")
    let before = Set(ws.tabs.map(\.id))
    page(tab).simulateWindowOpen(url: URL(string: "https://www.netflix.com/watch/1")!, disposition: .newForegroundTab)
    await settle()
    let child = ws.tabs.first { !before.contains($0.id) }
    let childPage = child.flatMap { runtime.browser(for: $0) }
    XCTAssertNotNil(childPage, "the child became a page")
    XCTAssertEqual(childPage?.pageEngine, .chromium, "its opener's engine, though the list matches")
    (childPage as? MockBrowserHandle)?.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/2")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(child.flatMap { runtime.browser(for: $0) }?.pageEngine, .chromium, "for its whole life")
    XCTAssertEqual(webKitMade, 0)
  }

  /// A link a WebKit page leaves to Dew (a ⌘-, middle-, ⇧- or ⌘⌥-click: `opensLinkInNewPage`) has no opener: it opens
  /// where the click says, in the engine routing picks for its address (a new page's), and it isn't a child that keeps
  /// its opener's engine for life.
  func testALinkAWebKitPageLeavesToDewIsRoutedByItsAddress() async throws {
    let tab = await openTab("https://www.netflix.com/browse")
    let p = page(tab)
    XCTAssertEqual(p.pageEngine, .webkit)
    let host = PopupHost()
    runtime.host = host
    func open(_ address: String, _ disposition: OpenDisposition) async -> BrowserTab? {
      let before = Set(ws.tabs.map(\.id)), url = URL(string: address)!
      XCTAssertEqual(p.delegate?.browser(p, willOpen: url, disposition: disposition, features: PopupFeatures(), userGesture: true), .allow)
      XCTAssertEqual(p.delegate?.browser(p, opensLinkInNewPage: url, disposition: disposition), true, "Dew opened it")
      await settle()
      return ws.tabs.first { !before.contains($0.id) }
    }

    let opened1 = await open("https://example.com/a", .newBackgroundTab)
    let behind = try XCTUnwrap(opened1, "⌘-click: a page")
    XCTAssertEqual(runtime.browser(for: behind)?.pageEngine, .chromium, "⌘-click to an ordinary site: Chromium")
    XCTAssertTrue(behind.parent === tab, "a subpage of the page")
    XCTAssertTrue(ws.primaryTab === tab, "behind: the page stays in front")
    // Not a child: its own navigation to a listed site goes to WebKit, as any page's does.
    (runtime.browser(for: behind) as? MockBrowserHandle)?.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/9")!,
                                                                            userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(runtime.browser(for: behind)?.pageEngine, .webkit, "it follows routing, not its opener")

    let opened2 = await open("https://www.netflix.com/title/2", .newForegroundTab)
    let front = try XCTUnwrap(opened2, "⌘⇧-click: a page")
    XCTAssertEqual(runtime.browser(for: front)?.pageEngine, .webkit, "to a listed site: WebKit")
    XCTAssertTrue(ws.primaryTab === front, "in front")

    let opened3 = await open("https://example.com/s", .newWindow)
    let side = try XCTUnwrap(opened3, "⇧-click: a page")
    XCTAssertTrue(side.displayInSideView, "in the split screen")
    XCTAssertEqual(runtime.browser(for: side)?.pageEngine, .chromium)

    // ⌘⌥-click: a Peek, routed too; no page added.
    runtime.linkClickModifiers = { [.command, .option] }
    let opened4 = await open("https://www.netflix.com/title/3", .newWindow)
    XCTAssertNil(opened4, "⌘⌥-click: no page")
    let peek = try XCTUnwrap(host.shown.last, "a Peek shows")
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertEqual(peek.pageEngine, .webkit, "a Peek of a listed site: WebKit")
    // Closed first: a page has one Peek at a time (`TabRuntime.livePeek`).
    runtime.closePopup(peek)
    let opened5 = await open("https://example.com/p", .newWindow)
    XCTAssertNil(opened5)
    XCTAssertEqual(host.shown.last?.pageEngine, .chromium, "a Peek of an ordinary site: Chromium")
  }

  /// A Chromium page's link opened by its address (a ⌘-, middle-, ⇧- or ⌘⌥-click: `OnOpenURLFromTab`, no opener) to a
  /// listed site is Dew's to open, in WebKit; one to an ordinary site stays the page's child (the engine makes it).
  func testAChromiumPagesOpenerlessLinkToAListedSiteOpensInWebKit() async throws {
    let tab = await openTab("https://example.com/")
    let p = page(tab)
    XCTAssertEqual(p.pageEngine, .chromium)
    let host = PopupHost()
    runtime.host = host
    func open(_ address: String, _ disposition: OpenDisposition) async -> (Bool?, BrowserTab?) {
      let before = Set(ws.tabs.map(\.id)), url = URL(string: address)!
      XCTAssertEqual(p.delegate?.browser(p, willOpen: url, disposition: disposition, features: PopupFeatures(), userGesture: true), .allow)
      let taken = p.delegate?.browser(p, opensLinkInNewPage: url, disposition: disposition)
      await drainMainQueue()  // a Chromium page's link opens on the next main-queue turn
      return (taken, ws.tabs.first { !before.contains($0.id) })
    }

    let (ordinary, none) = await open("https://example.org/a", .newBackgroundTab)
    XCTAssertEqual(ordinary, false, "⌘-click to an ordinary site: the engine opens it as the page's child, as before")
    XCTAssertNil(none, "Dew opened nothing itself")

    let (listed, opened1) = await open("https://www.netflix.com/title/1", .newBackgroundTab)
    XCTAssertEqual(listed, true, "⌘-click to a listed site: Dew's to open")
    let behind = try XCTUnwrap(opened1, "a page")
    XCTAssertEqual(runtime.browser(for: behind)?.pageEngine, .webkit, "in WebKit")
    XCTAssertTrue(behind.parent === tab, "a subpage of the page")
    XCTAssertTrue(ws.primaryTab === tab, "behind: the page stays in front")

    let (_, opened2) = await open("https://www.netflix.com/title/2", .newWindow)
    let side = try XCTUnwrap(opened2, "⇧-click: a page")
    XCTAssertTrue(side.displayInSideView, "in the split screen")
    XCTAssertEqual(runtime.browser(for: side)?.pageEngine, .webkit)

    let (signIn, _) = await open("https://www.netflix.com/login", .newBackgroundTab)
    XCTAssertEqual(signIn, false, "a listed site's sign-in page opens in Chromium (the lock): the page's child, as before")

    runtime.linkClickModifiers = { [.command, .option] }
    let (_, opened3) = await open("https://www.netflix.com/title/3", .newWindow)
    XCTAssertNil(opened3, "⌘⌥-click: no page")
    XCTAssertEqual(host.shown.last?.pageEngine, .webkit, "a Peek of a listed site: WebKit")

    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.linkClickModifiers = { [] }
    let (off, _) = await open("https://www.netflix.com/title/4", .newBackgroundTab)
    XCTAssertEqual(off, false, "routing off: the page's child, as before")
  }

  /// A certificate question with no way past (HSTS) makes its warning have none either, for that page and that host
  /// only; the next question with a way past clears it.
  func testACertificateErrorWithNoWayPastIsRememberedForItsPagesErrorCard() async {
    let tab = await openTab("https://example.com/")
    let other = await openTab("https://example.org/")
    let p = page(tab)
    let strict = URL(string: "https://bank.example.com/login")!
    p.delegate?.browser(p, requestsCertificateDecision: Question(url: strict, canProceed: false))
    XCTAssertTrue(runtime.certificateErrorHasNoWayPast(tab, url: strict))
    XCTAssertFalse(runtime.certificateErrorHasNoWayPast(tab, url: URL(string: "https://self-signed.example.com/")!), "another host")
    XCTAssertFalse(runtime.certificateErrorHasNoWayPast(other, url: strict), "another page")
    p.delegate?.browser(p, requestsCertificateDecision: Question(url: URL(string: "https://self-signed.example.com/")!, canProceed: true))
    XCTAssertFalse(runtime.certificateErrorHasNoWayPast(tab, url: strict), "a later question with a way past")
  }

  /// A certificate question never has a card (Chrome's model): it's turned down at once, a first load's or a page's
  /// alike, and the error is the warning. Its Continue anyway lets that error through on the next question, once: the
  /// host's same certificate and error only, never for a host that only allows secure connections. A pop-up's (or a
  /// Peek's) works the same, with a pass of its own and its warning for its card.
  func testACertificateErrorIsTurnedDownAtOnceAndItsWarningsContinueAnywayLetsItThroughOnce() async throws {
    let tab = await openTab("https://example.com/")
    let p = page(tab)
    let host = PopupHost()
    runtime.host = host
    let site = URL(string: "https://self-signed.example.com/")!
    let shown = Data([1, 2, 3])
    func ask(_ url: URL, canProceed: Bool = true, code: Int = -202, certificate: Data? = Data([1, 2, 3]),
             on browser: (any BrowserHandle)? = nil) -> Question {
      let q = Question(url: url, canProceed: canProceed, code: code, certificate: certificate)
      let b = browser ?? p
      b.delegate?.browser(b, requestsCertificateDecision: q)
      return q
    }

    XCTAssertEqual(ask(site).answers, [false], "turned down at once, with a page to go back to too: its warning shows")

    runtime.continuePastCertificate(tab, url: site)
    XCTAssertEqual(ask(site).answers, [true], "Continue anyway: the next question for the host is a yes")
    XCTAssertEqual(ask(site).answers, [false], "once")
    runtime.continuePastCertificate(tab, url: site)
    XCTAssertEqual(ask(URL(string: "https://other.example.com/")!).answers, [false], "another host: not let through")
    XCTAssertEqual(ask(site, certificate: shown).answers, [false], "the shown error again after that: a new warning")
    runtime.continuePastCertificate(tab, url: site)
    XCTAssertEqual(ask(site, certificate: Data([9])).answers, [false], "another certificate than the warning showed: not let through")
    runtime.continuePastCertificate(tab, url: site)
    XCTAssertEqual(ask(site, code: -201, certificate: Data([9])).answers, [false], "another error than the warning showed: not let through")
    runtime.continuePastCertificate(tab, url: site)
    XCTAssertEqual(ask(site, code: -201, certificate: Data([9])).answers, [true], "the error it showed, after its Continue anyway")

    let strict = URL(string: "https://bank.example.com/")!
    XCTAssertEqual(ask(strict, canProceed: false).answers, [false])
    runtime.continuePastCertificate(tab, url: strict)
    XCTAssertEqual(ask(strict, canProceed: false).answers, [false], "a host that only allows secure connections: no way past")

    // A pop-up's: answered the same, its warning over its card; its pass isn't the page's.
    XCTAssertEqual(ask(site).answers, [false])
    runtime.continuePastCertificate(tab, url: site)
    p.simulateWindowOpen(url: site, disposition: .newPopup, features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await drainMainQueue()  // the child arrives on the next main-actor turn
    let popup = try XCTUnwrap(host.shown.last as? MockBrowserHandle, "the pop-up")
    XCTAssertEqual(ask(site, on: popup).answers, [false], "a pop-up's: turned down, the page's pass isn't its")
    runtime.continuePastCertificate(popup, url: site)
    XCTAssertEqual(ask(site, on: popup).answers, [true], "its own Continue anyway")
    popup.simulateLoadError(code: -202, url: site)
    let warning = try XCTUnwrap(runtime.popupCertificateWarning(for: popup))
    XCTAssertEqual(warning.error?.failedURL, site, "its warning, for its card")
    XCTAssertEqual(runtime.popupCertificateWarnings(over: tab).count, 1, "over its page (an agent's click there asks for the site)")
    XCTAssertEqual(ask(site).answers, [true], "the page's pass wasn't used up by the pop-up")
    XCTAssertNil(runtime.popupCertificateWarning(for: p), "a page has no pop-up warning: its error card is the warning")

    // An engine security warning's buttons are the engine's, for the warning the page shows only.
    let form = URL(string: "http://insecure.example/submit")!
    p.simulateLoadError(code: -20, url: form, securityWarning: SecurityWarning(kind: .insecureForm, warnedURL: form))
    runtime.answerSecurityWarning(tab, url: URL(string: "http://other.example/")!, proceed: true)
    runtime.answerSecurityWarning(tab, url: form, proceed: false)
    runtime.answerSecurityWarning(tab, url: form, proceed: true)
    XCTAssertEqual(p.securityWarningAnswers, ["proceed \(form)"], "another address: nothing; no suggested site: no Open")
    let lookalike = URL(string: "http://google.com.evil.example/")!
    p.simulateLoadError(code: -20, url: lookalike, securityWarning: SecurityWarning(
      kind: .lookalike, warnedURL: lookalike, suggestedURL: URL(string: "https://google.com/")!))
    runtime.answerSecurityWarning(tab, url: lookalike, proceed: false)
    XCTAssertEqual(p.securityWarningAnswers.last, "open suggested \(lookalike)")
    p.simulateLoadError(code: -20, url: lookalike)
    runtime.answerSecurityWarning(tab, url: lookalike, proceed: true)
    XCTAssertEqual(p.securityWarningAnswers.count, 2, "a -20 that isn't a security warning: nothing")
    popup.simulateLoadError(code: -20, url: form, securityWarning: SecurityWarning(kind: .insecureForm, warnedURL: form))
    XCTAssertEqual(runtime.popupCertificateWarning(for: popup)?.error?.securityWarning?.kind, .insecureForm,
                   "a pop-up's security warning shows over its card")
  }

  /// What agents meet on a page, Peek or pop-up with Dew's error card or a certificate warning (`errorCard(shownBy:)`):
  /// the card while its error shows (a retry keeps it), none for ERR_ABORTED (which has no card), and, once a navigation
  /// away from it begins, the card still (`leaving`) until the next page commits: a WebKit page's site from before the
  /// card is still under it until then. Going back over it (WebKit drops the card, nothing loads) ends it at once.
  func testAgentsMeetAnErrorCardAndNotThePageUnderItUntilTheNextPageCommits() async throws {
    let tab = await openTab("https://example.org/a")
    let p = page(tab)
    let site = URL(string: "https://self-signed.example.com/")!
    XCTAssertNil(runtime.errorCard(shownBy: p), "an ordinary page")
    p.simulateLoadError(code: -3, url: URL(string: "https://example.org/b")!)
    XCTAssertNil(runtime.errorCard(shownBy: p), "ERR_ABORTED: no card, the page is left alone")

    // Dew's error card for a host that doesn't resolve: the same as a warning, its own kind.
    let nowhere = URL(string: "https://nowhere.example.com/")!
    p.simulateLoadError(code: -105, url: nowhere)
    let card = try XCTUnwrap(runtime.errorCard(shownBy: p), "Dew's error card")
    XCTAssertFalse(card.isCertificate)
    XCTAssertFalse(card.loading)
    p.simulateLoading(true)  // its Try Again, or its own retry (`retryFailedLoad` keeps the error)
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.loading, true, "trying again: waited for")
    p.simulateLoadError(code: -105, url: nowhere)
    p.simulateNavigationStart(to: URL(string: "https://example.net/")!)
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.leaving, true, "left, nothing committed yet")
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.url, nowhere)
    p.load(URL(string: "https://example.net/")!)
    XCTAssertNil(runtime.errorCard(shownBy: p), "the next page committed")

    p.simulateLoadError(code: -202, url: site)
    XCTAssertEqual(runtime.errorCard(shownBy: p), AgentErrorCard(error: p.state.lastError!))
    XCTAssertEqual(runtime.errorCard(on: tab)?.leaving, false, "by its page too")
    p.simulateLoading(true)  // a reload or Continue anyway of it: the error stays while it tries
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.leaving, false, "a retry of it: still the warning")
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.loading, true, "and loading again: its answer is under way")
    p.simulateLoadError(code: -202, url: site)
    // Chromium reports the error while the failed load still commits its error page: a new warning, not loading again.
    p.simulateLoadError(code: -201, url: site, stillLoading: true)
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.loading, false, "a new warning while its own load ends isn't loading again")
    p.simulateLoading(false)
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.loading, false)
    p.simulateLoading(true)
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.loading, true, "a load after it was shown is")
    p.simulateLoadError(code: -202, url: site)

    p.simulateNavigationStart(to: URL(string: "https://example.net/")!)
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.leaving, true, "left, nothing committed yet: what's under it isn't the page")
    XCTAssertEqual(runtime.errorCard(shownBy: p)?.url, site)
    p.load(URL(string: "https://example.net/")!)
    XCTAssertNil(runtime.errorCard(shownBy: p), "the next page committed")

    p.simulateLoadError(code: -202, url: site)
    p.simulateNavigationStart(to: site)
    p.stopLoading()
    XCTAssertNil(runtime.errorCard(shownBy: p), "Back over it (no load): the page under it is shown again")

    // A pop-up's (a Peek's alike) is its own.
    let host = PopupHost()
    runtime.host = host
    p.simulateWindowOpen(url: site, disposition: .newPopup, features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await drainMainQueue()
    let popup = try XCTUnwrap(host.shown.last as? MockBrowserHandle)
    popup.simulateLoadError(code: -201, url: site)
    XCTAssertEqual(runtime.errorCard(shownBy: popup)?.error.code, -201, "the pop-up's")
    XCTAssertNil(runtime.errorCard(shownBy: p), "not its page's")
  }

  /// The pass Continue anyway gives is for the one load it starts: a navigation to another host, or a retry that fails
  /// another way (offline, no such host) with no certificate question, takes it away.
  func testContinueAnywaysPassGoesWithANavigationElsewhereOrARetryThatFailsAnotherWay() async throws {
    let site = URL(string: "https://self-signed.example.com/")!
    let tab = await openTab("https://example.org/a")
    let p = page(tab)
    runtime.host = PopupHost()
    p.delegate?.browser(p, requestsCertificateDecision: Question(url: site, canProceed: true))  // its warning
    runtime.continuePastCertificate(tab, url: site)
    p.simulateNavigation(to: URL(string: "https://elsewhere.example.net/")!, isRedirect: false)
    let afterNavigation = Question(url: site, canProceed: true)
    p.delegate?.browser(p, requestsCertificateDecision: afterNavigation)
    XCTAssertEqual(afterNavigation.answers, [false], "gone with a navigation to another host")

    chromium.unreachableHosts = [site.host()!]
    let failing = await openTab(site.absoluteString)
    let f = page(failing)
    XCTAssertNotNil(f.state.lastError, "its load failed")
    f.delegate?.browser(f, requestsCertificateDecision: Question(url: site, canProceed: true))  // a warning before
    runtime.continuePastCertificate(failing, url: site)  // retried: fails again (at once, here), before any certificate
    let afterRetry = Question(url: site, canProceed: true)
    f.delegate?.browser(f, requestsCertificateDecision: afterRetry)
    XCTAssertEqual(afterRetry.answers, [false], "gone once the retry failed another way")
  }

  /// The error card's Try Again (`tryAgain`): a WebKit page's failed load loads the failed address again, since WebKit
  /// commits nothing for it (after a failed link a reload loads the page under the card); a Chromium page's error is
  /// committed at the failed address, so it reloads as before. So does a WebKit page's failed form POST.
  func testTryAgainRetriesAWebKitPagesFailedAddressAndReloadsAChromiumPage() async throws {
    webKit.unreachableHosts = ["www.netflix.com"]
    let tab = await openTab("https://www.netflix.com/watch/1")
    let w = page(tab)
    XCTAssertEqual(w.pageEngine, .webkit)
    XCTAssertNotNil(w.state.lastError, "its first load failed")
    runtime.tryAgain(tab)
    XCTAssertEqual(w.retryCount, 1, "WebKit: the failed address again")
    XCTAssertEqual(w.reloadCount, 0)
    // A form's POST that failed: a retry would load its address as a GET, without the form. It reloads, as before.
    w.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/2")!, userGesture: true, isRedirect: false, method: "POST", hasBody: true)
    XCTAssertEqual(try XCTUnwrap(page(tab).state.lastError).isPost, true, "the POST failed")
    XCTAssertTrue(page(tab) === w, "still the WebKit page")
    runtime.tryAgain(tab)
    XCTAssertEqual(w.reloadCount, 1, "a failed POST: a reload")
    XCTAssertEqual(w.retryCount, 1)

    chromium.unreachableHosts = ["down.example.com"]
    let other = await openTab("https://down.example.com/")
    let c = page(other)
    XCTAssertEqual(c.pageEngine, .chromium)
    XCTAssertNotNil(c.state.lastError)
    runtime.tryAgain(other)
    XCTAssertEqual(c.reloadCount, 1, "Chromium: a reload, as before")
    XCTAssertEqual(c.retryCount, 0)
  }

  @MainActor private final class Question: CertificateErrorRequest {
    let url: URL?
    let canProceed: Bool
    let errorCode: Int
    let certificate: Data?
    private(set) var answers: [Bool] = []
    var errorDescription: String { "ERR_CERT_AUTHORITY_INVALID" }
    init(url: URL, canProceed: Bool, code: Int = -202, certificate: Data? = nil) {
      self.url = url; self.canProceed = canProceed; self.errorCode = code; self.certificate = certificate
    }
    func respond(proceed: Bool) { answers.append(proceed) }
  }

  // MARK: Saved choices and the menu

  /// The engine switch is on every web page's menu; Safari and another browser only on a page the DRM list matches.
  func testTheMenuOffersOtherBrowsersOnlyOnListedPages() async {
    func ids(_ tab: BrowserTab) -> [String] {
      runtime.contextMenuActions(for: tab, context: ContextMenuContext(pageURL: tab.url), keys: [TabRuntime.webKitRoutingMenuKey]).map(\.id)
    }
    let plain = await openTab("https://example.com/")
    XCTAssertEqual(ids(plain), ["webkit.openWebKit"], "a plain page: the engine switch only")
    let listed = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(listed).pageEngine, .webkit)
    XCTAssertEqual(ids(listed), ["webkit.openChromium", "webkit.openSafari", "webkit.openOtherBrowser"], "a listed page: all of them")
    // A selection in a WebKit page: Dew's search (in place of WebKit's own), never the items that reach into Chromium.
    runtime.contextMenuProviders["dewAgent.chat"] = PageContextMenuProvider(items: { _, _ in [ContextMenuAction(id: "dewAgent.ask", title: "Ask Dew")] },
                                                                         perform: { _, _, _ in })
    let webKitPage = page(listed), selection = ContextMenuContext(selectionText: "flowers", pageURL: listed.url)
    XCTAssertEqual((webKitPage.delegate?.browser(webKitPage, contextMenuActionsFor: selection) ?? []).map(\.id), [TabRuntime.selectionSearchID])
    webKitPage.delegate?.browser(webKitPage, didSelectContextMenuAction: TabRuntime.selectionSearchID, context: selection)
    XCTAssertTrue(listed.workspace?.tabs.contains { $0.parent === listed && $0.url?.host() == "www.google.com" } == true, "its results as a subpage")
    runtime.webKitRouting.isInstalled = { ["com.google.Chrome", "com.brave.Browser"].contains($0) }
    runtime.webKitRouting.defaultBrowser = { "com.brave.Browser" }
    let menu = runtime.contextMenuActions(for: listed, context: ContextMenuContext(pageURL: listed.url), keys: [TabRuntime.webKitRoutingMenuKey])
    XCTAssertEqual(menu.last?.title, "Open in Brave", "the default browser, by name")
    runtime.performContextMenuAction("webkit.openSafari", tab: listed, context: ContextMenuContext(pageURL: listed.url))
    runtime.performContextMenuAction("webkit.openOtherBrowser", tab: listed, context: ContextMenuContext(pageURL: listed.url))
    XCTAssertEqual(opened.map(\.1), [WebKitRouting.safariBundleID, "com.brave.Browser"], "the page goes to Safari, then to that browser")
    runtime.webKitRouting.isInstalled = { _ in false }
    XCTAssertEqual(ids(listed), ["webkit.openChromium", "webkit.openSafari"], "none installed: no second browser")
    runtime.webKitRouting.open(plain, in: .webkit)
    await settle()
    XCTAssertEqual(ids(plain), ["webkit.openChromium"], "a plain page in WebKit: back to Chromium only")
  }

  func testASavedChoiceWinsAndTheMenuSavesIt() async {
    let row = PagePreference(host: "netflix.com")
    row.engine = .chromium
    library.addPagePreference(row)
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .chromium, "the saved Chromium over the list")
    runtime.webKitRouting.open(tab, in: .webkit)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://netflix.com")!)?.engine, .webkit, "saved for the site")
    runtime.webKitRouting.open(tab, in: .chromium)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    // Off the list too: "Open in WebKit" on any http(s) page.
    let other = await openTab("https://example.com/")
    runtime.webKitRouting.open(other, in: .webkit)
    await settle()
    XCTAssertEqual(page(other).pageEngine, .webkit)
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://example.com")!)?.engine, .webkit)
    // The bar's Try in WebKit / Load in Chromium win over the saved choice for the rest of the visit, unsaved.
    let visit = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(page(visit).pageEngine, .chromium)
    runtime.webKitRouting.tryIn(visit, .webkit)
    await settle()
    XCTAssertEqual(page(visit).pageEngine, .webkit, "not sent back by the saved Chromium choice")
    page(visit).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/3")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(visit).pageEngine, .webkit, "for the rest of the visit")
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://netflix.com")!)?.engine, .chromium, "not saved")
    library.pagePreference(for: URL(string: "https://netflix.com")!)?.engine = .webkit
    runtime.webKitRouting.tryIn(visit, .chromium)
    await settle()
    XCTAssertEqual(page(visit).pageEngine, .chromium, "Load in Chromium over a saved WebKit choice")
    XCTAssertEqual(library.pagePreference(for: URL(string: "https://netflix.com")!)?.engine, .webkit, "not saved")
    runtime.goBack(visit)
    await settle()
    XCTAssertEqual(page(visit).loadedURLs.last, URL(string: "https://www.netflix.com/watch/2")!, "Back across the switch")
    XCTAssertEqual(page(visit).pageEngine, .chromium, "Back in the visit keeps the bar's engine over the saved choice")
  }

  /// A WebKit page whose load failed (Dew's error card in place of the page; WebKit leaves its document at about:blank):
  /// the card offers Chromium, and the exit loads the failed address there, saved for the site. A Chromium page's card, a
  /// card with the switch off, and a card for no internet, a host that doesn't resolve, a certificate warning or the
  /// insecure-site warning don't offer it.
  func testAFailedWebKitPageOpensItsFailedAddressInChromium() async {
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertFalse(runtime.webKitRouting.offersChromium(onErrorOf: tab), "a page that loaded: no card")
    // No internet, or a host that doesn't resolve: Chromium would fail too, and the saved choice would outlast the outage.
    // A certificate warning: Chromium warns the same (and refuses an HSTS host outright).
    for (code, what) in [(-106, "no internet"), (-105, "a host that doesn't resolve"), (-202, "a certificate warning")] {
      page(tab).simulateNavigation(to: URL(string: "https://error.test/\(code)")!, userGesture: true, isRedirect: false)
      await settle()
      XCTAssertEqual(page(tab).state.lastError?.code, code)
      XCTAssertFalse(runtime.webKitRouting.offersChromium(onErrorOf: tab), "\(what): no Chromium on the card")
    }
    let failed = URL(string: "https://error.test/-2")!
    page(tab).simulateNavigation(to: failed, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "an unlisted page stays in the page's engine")
    XCTAssertEqual(page(tab).state.lastError?.failedURL, failed)
    page(tab).simulateAddressChange(to: URL(string: "about:blank")!)
    XCTAssertTrue(runtime.webKitRouting.offersChromium(onErrorOf: tab))
    // The insecure-site warning: Chromium warns the same.
    page(tab).simulateLoadError(code: -20, url: URL(string: "http://http-only.example/")!, httpsFirst: true)
    XCTAssertFalse(runtime.webKitRouting.offersChromium(onErrorOf: tab), "the insecure-site warning: no Chromium on the card")
    page(tab).simulateLoadError(code: -2, url: failed)
    runtime.preferences.playProtectedVideoWithWebKit = false
    XCTAssertFalse(runtime.webKitRouting.offersChromium(onErrorOf: tab), "off: no exit on the card")
    runtime.preferences.playProtectedVideoWithWebKit = true
    let menu = runtime.contextMenuActions(for: tab, context: ContextMenuContext(pageURL: tab.url), keys: [TabRuntime.webKitRoutingMenuKey])
    XCTAssertEqual(menu.map(\.id), ["webkit.openChromium"], "the page menu has it too, for the failed address")
    runtime.webKitRouting.open(tab, in: .chromium)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    XCTAssertEqual(page(tab).loadedURLs.last, failed, "the failed address, not about:blank")
    XCTAssertEqual(library.pagePreference(for: failed)?.engine, .chromium, "saved for the site, as the menu's")
    XCTAssertNotNil(page(tab).state.lastError, "it fails in Chromium too here")
    XCTAssertFalse(runtime.webKitRouting.offersChromium(onErrorOf: tab), "a Chromium page's card")
  }

  /// The second browser: the default when it's one that plays protected video and is installed, else the list's order.
  func testTheOtherBrowserIsTheDefaultOrTheFirstInstalled() {
    let rows: [(name: String, default: String?, installed: Set<String>, expected: String?)] = [
      ("default Brave, Chrome too", "com.brave.Browser", ["com.google.Chrome", "com.brave.Browser"], "Brave"),
      ("default Safari: the list's order", "com.apple.Safari", ["com.google.Chrome", "com.brave.Browser"], "Chrome"),
      ("default Safari, Edge and Firefox", "com.apple.Safari", ["org.mozilla.firefox", "com.microsoft.edgemac"], "Edge"),
      ("Vivaldi and Opera before Arc and Dia", nil, ["company.thebrowser.Browser", "company.thebrowser.dia", "com.vivaldi.Vivaldi"], "Vivaldi"),
      ("default Dew: the list's order", "com.dewbrowser.macos", ["company.thebrowser.Browser", "com.operasoftware.Opera"], "Opera"),
      ("only Firefox", "com.apple.Safari", ["org.mozilla.firefox"], "Firefox"),
      ("default Firefox, Chrome too", "org.mozilla.firefox", ["com.google.Chrome", "org.mozilla.firefox"], "Firefox"),
      ("the default's id in another case", "com.google.chrome", ["com.brave.Browser", "com.google.Chrome"], "Chrome"),
      ("plain Chromium plays no protected video", "org.chromium.Chromium", ["org.chromium.Chromium"], nil),
      ("none", "com.apple.Safari", [], nil),
    ]
    for row in rows {
      XCTAssertEqual(WebKitRouting.otherBrowser(default: row.default, installed: row.installed.contains)?.name, row.expected, row.name)
    }
  }

  // MARK: The funnel

  func testWebKitFailureReloadsInChromiumAndIsSaved() async {
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    report(tab, webKitFails)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "WebKit failed: Chromium by itself")
    XCTAssertEqual(page(tab).loadedURLs, [URL(string: "https://www.netflix.com/watch/1")!], "the same address, once")
    XCTAssertTrue(runtime.webKitRouting.failures.failed(site: "netflix.com", profile: .shared))
    XCTAssertNil(tab.liveState.protectedVideoBar)
    report(tab, chromiumFails)
    XCTAssertEqual(tab.liveState.protectedVideoBar?.offer, .init(tryWebKit: false, tryChromium: false), "tried in WebKit this visit")
    XCTAssertEqual(tab.liveState.protectedVideoBar?.otherBrowser?.name, "Chrome", "the bar's second browser")
    // The next visit to the site goes to Chromium (until Dew updates).
    let next = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(page(next).pageEngine, .chromium)
    XCTAssertTrue(runtime.webKitRouting.openOutside(tab, bundleID: WebKitRouting.safariBundleID))
    XCTAssertEqual(opened.map(\.1), [WebKitRouting.safariBundleID])
    XCTAssertEqual(opened.first?.0, URL(string: "https://www.netflix.com/watch/1")!)
    XCTAssertNil(tab.liveState.protectedVideoBar)
  }

  /// A WebKit stall (no key for 15 s, no error; a refused license on a real service looks like this) goes to Chromium by
  /// itself but isn't saved: a license that was only slow costs one visit. With something typed it asks instead. The
  /// site's second stall this run is saved.
  func testAWebKitStallGoesToChromiumByItselfAndIsntSaved() async {
    let stall = #"{"kind":"stall","stalledMs":15050,"advanced":false,"paused":false,"hidden":false,"keySystem":"com.apple.fps","trusted":true}"#
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    report(tab, stall)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "Chromium by itself")
    XCTAssertNil(tab.liveState.protectedVideoBar)
    XCTAssertFalse(runtime.webKitRouting.failures.failed(site: "netflix.com", profile: .shared), "a stall isn't saved")
    let next = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(page(next).pageEngine, .webkit, "the next visit tries WebKit again")

    page(next).simulateUserEdit()
    report(next, stall)
    await settle()
    XCTAssertEqual(page(next).pageEngine, .webkit, "something typed: no reload by itself")
    XCTAssertEqual(next.liveState.protectedVideoBar?.reason, .stalled)
    XCTAssertEqual(next.liveState.protectedVideoBar?.offer, .init(tryChromium: true))

    let third = await openTab("https://www.netflix.com/watch/3")
    report(third, stall)
    await settle()
    XCTAssertEqual(page(third).pageEngine, .chromium)
    XCTAssertTrue(runtime.webKitRouting.failures.failed(site: "netflix.com", profile: .shared), "the second stall this run is saved")
    let fourth = await openTab("https://www.netflix.com/watch/4")
    XCTAssertEqual(page(fourth).pageEngine, .chromium, "no 15 s wait on every visit")
  }

  func testChromiumFailureOffersWebKitAndUnsavedInputHoldsTheSwitch() async {
    let tab = await openTab("https://example.com/")
    report(tab, chromiumFails)
    XCTAssertEqual(tab.liveState.protectedVideoBar?.offer, .init(tryWebKit: true))
    runtime.webKitRouting.tryIn(tab, .webkit)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertNil(library.pagePreference(for: URL(string: "https://example.com")!)?.engine, "the bar's try isn't saved")

    let listed = await openTab("https://www.disneyplus.com/video/1")
    XCTAssertEqual(page(listed).pageEngine, .webkit)
    page(listed).simulateUserEdit()
    report(listed, webKitFails)
    await settle()
    XCTAssertEqual(page(listed).pageEngine, .webkit, "something typed: no reload by itself")
    XCTAssertEqual(listed.liveState.protectedVideoBar?.offer, .init(tryChromium: true))
    // What was typed was that document's: the next one's failure goes to Chromium by itself.
    page(listed).simulateNavigation(to: URL(string: "https://www.disneyplus.com/video/2")!, userGesture: true, isRedirect: false)
    await settle()
    report(listed, webKitFails)
    await settle()
    XCTAssertEqual(page(listed).pageEngine, .chromium, "a later document of the tab, nothing typed in it")
  }

  /// The bar's Load in Chromium on a listed page isn't saved and doesn't bounce back to WebKit by itself this visit.
  func testLoadInChromiumFromTheBarStays() async {
    let tab = await openTab("https://www.netflix.com/watch/1")
    page(tab).simulateUserEdit()
    report(tab, webKitFails)
    XCTAssertEqual(tab.liveState.protectedVideoBar?.offer, .init(tryChromium: true))
    runtime.webKitRouting.tryIn(tab, .chromium)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    XCTAssertEqual(page(tab).loadedURLs, [URL(string: "https://www.netflix.com/watch/1")!], "loaded once, and kept")
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/2")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "the rest of the visit stays in Chromium")
    XCTAssertFalse(runtime.webKitRouting.failures.failed(site: "netflix.com", profile: .shared), "the person's try isn't a saved failure")
    XCTAssertNil(library.pagePreference(for: URL(string: "https://netflix.com")!)?.engine)
  }

  /// A WebKit failure on a form post's document isn't loaded again by itself (as a GET): the bar offers Chromium.
  func testAFormPostsDocumentIsntLoadedAgainByItself() async throws {
    let tab = await openTab("https://www.netflix.com/watch/1")
    let p = page(tab)
    p.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/2")!, userGesture: true, isRedirect: false, method: "POST", hasBody: true)
    await settle()
    // A GET that hasn't committed yet doesn't make the post's document replayable.
    p.simulateNavigation(to: URL(string: "https://pending.test/")!, userGesture: true, isRedirect: false)
    await settle()
    report(tab, webKitFails)
    await settle()
    XCTAssertTrue(page(tab) === p, "no reload by itself")
    XCTAssertEqual(tab.liveState.protectedVideoBar?.offer, .init(tryChromium: true))

    // The same for a popup's post kept as a page: a GET it started that never committed (failed) leaves it a post's.
    let host = PopupHost()
    runtime.host = host
    p.simulateWindowOpen(url: URL(string: "https://example.com/share")!, disposition: .newPopup,
                         features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await settle()
    let popup = try XCTUnwrap(host.shown.first as? MockBrowserHandle)
    popup.simulateNavigation(to: URL(string: "https://example.com/done")!, userGesture: true, isRedirect: false, method: "POST", hasBody: true)
    await settle()
    popup.simulateNavigation(to: URL(string: "https://pending.test/")!, userGesture: true, isRedirect: false)
    await settle()
    let kept = try XCTUnwrap(runtime.adoptPopup(popup, inSide: false, asChildOf: nil))
    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.webKitRouting.settingChanged()
    await settle()
    XCTAssertTrue(runtime.browser(for: kept) === popup, "the post's document isn't loaded again in Chromium")
    XCTAssertEqual(kept.liveState.protectedVideoBar?.reason, .routingOff)
  }

  /// The visit's switches stay with its site: after Netflix fell back to Chromium, Disney+ in the same tab opens in
  /// WebKit; the bar's Try in WebKit holds against the site's saved failure; each document has its own bar.
  func testTheVisitsSwitchesStayWithItsSite() async {
    let tab = await openTab("https://www.netflix.com/watch/1")
    report(tab, webKitFails)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    page(tab).simulateNavigation(to: URL(string: "https://www.disneyplus.com/video/1")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "another site: a new visit, the list's WebKit")

    let again = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(page(again).pageEngine, .chromium, "the saved failure")
    report(again, chromiumFails)
    XCTAssertEqual(again.liveState.protectedVideoBar?.offer, .init(tryWebKit: true))
    runtime.webKitRouting.tryIn(again, .webkit)
    await settle()
    XCTAssertEqual(page(again).pageEngine, .webkit, "Try in WebKit isn't sent back by the saved failure")
    page(again).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/3")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(again).pageEngine, .webkit, "for the rest of the visit")
    report(again, webKitFails)
    XCTAssertEqual(again.liveState.protectedVideoBar?.offer, .init(tryChromium: true))
    page(again).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/4")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertNil(again.liveState.protectedVideoBar, "the old document's bar went with it")
    report(again, webKitFails)
    XCTAssertEqual(again.liveState.protectedVideoBar?.offer, .init(tryChromium: true), "a new document's failure shows its own")
    page(again).simulateNavigation(to: URL(string: "about:blank")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertNil(again.liveState.protectedVideoBar, "an empty document's too")
  }

  /// A switch waits a turn; a navigation the page starts meanwhile wins and the switch is dropped.
  func testADeferredSwitchGivesWayToALaterNavigation() async {
    let tab = await openTab("https://example.com/")
    let p = page(tab)
    p.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/1")!, userGesture: true, isRedirect: false)
    p.simulateNavigation(to: URL(string: "https://example.com/next")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertTrue(page(tab) === p)
    XCTAssertEqual(p.loadedURLs.last, URL(string: "https://example.com/next")!)
    XCTAssertEqual(webKitMade, 0)
  }

  /// Back after an engine switch returns to the page it left, in its engine (one cross-engine back entry).
  func testBackReturnsAcrossAnEngineSwitch() async {
    let tab = await openTab("https://example.com/")
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/1")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertTrue(runtime.canGoBack(tab))
    XCTAssertTrue(tab.liveState.canGoBack, "the toolbar's Back")
    runtime.goBack(tab)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    XCTAssertEqual(page(tab).loadedURLs, [URL(string: "https://example.com/")!])
    XCTAssertTrue(ws.tabs.contains { $0 === tab }, "the tab stays")
    // A WebKit page left for Chromium (a saved choice), then the switch off: Back loads it in Chromium.
    let row = PagePreference(host: "example.org")
    row.engine = .chromium
    library.addPagePreference(row)
    let listed = await openTab("https://www.netflix.com/watch/1")
    page(listed).simulateNavigation(to: URL(string: "https://example.org/")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(listed).pageEngine, .chromium)
    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.webKitRouting.settingChanged()
    runtime.goBack(listed)
    await settle()
    XCTAssertEqual(page(listed).pageEngine, .chromium, "off: never a WebKit page")
    XCTAssertEqual(page(listed).loadedURLs.last, URL(string: "https://www.netflix.com/watch/1")!)
  }

  /// Back after the visit went to Chromium (a stall) doesn't take the site's list page back to WebKit; Back to a sign-in
  /// page keeps the engine it was in, over a saved WebKit choice.
  func testBackHoldsTheVisitsSwitchAndTheLock() async {
    let stall = #"{"kind":"stall","stalledMs":15050,"advanced":false,"paused":false,"hidden":false,"keySystem":"com.apple.fps","trusted":true}"#
    let tab = await openTab("https://www.netflix.com/watch/1")
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/2")!, userGesture: true, isRedirect: false)
    await settle()
    report(tab, stall)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    runtime.goBack(tab)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "the visit went to Chromium: Back stays there")
    XCTAssertEqual(page(tab).loadedURLs.last, URL(string: "https://www.netflix.com/watch/1")!)

    let row = PagePreference(host: "hulu.com")
    row.engine = .webkit
    library.addPagePreference(row)
    let login = await openTab("https://www.hulu.com/login")
    XCTAssertEqual(page(login).pageEngine, .chromium)
    runtime.switchEngine(login, to: .webkit, url: URL(string: "https://www.hulu.com/watch/1")!)
    await settle()
    XCTAssertEqual(page(login).pageEngine, .webkit)
    runtime.goBack(login)
    await settle()
    XCTAssertEqual(page(login).pageEngine, .chromium, "Back to the sign-in page: the engine it was in")
    XCTAssertEqual(page(login).loadedURLs.last, URL(string: "https://www.hulu.com/login")!)
  }

  /// A history answer that comes after a newer switch leaves that switch's Back entry alone.
  func testALateHistoryAnswerKeepsTheNewerSwitchsBack() async {
    let tab = await openTab("https://example.com/a")
    let b = URL(string: "https://example.com/b")!, c = URL(string: "https://example.com/c")!
    page(tab).simulateNavigation(to: b, userGesture: true, isRedirect: false)
    await settle()
    // The same page in the other engine: its Back entry (a) is read from the page's history, a turn later.
    runtime.switchEngine(tab, to: .webkit, url: b)
    // Before that, a switch from it to c: Back is b.
    runtime.switchEngine(tab, to: .chromium, url: c)
    await settle()
    runtime.goBack(tab)
    await settle()
    XCTAssertEqual(page(tab).loadedURLs.last, b)

    // Unloaded and made again before the answer: the answer isn't for the switch after it.
    let again = await openTab("https://example.com/a")
    page(again).simulateNavigation(to: b, userGesture: true, isRedirect: false)
    await settle()
    runtime.switchEngine(again, to: .webkit, url: b)
    runtime.unload(again)
    runtime.ensureBrowser(for: again)
    runtime.switchEngine(again, to: .webkit, url: c)
    await settle()
    runtime.goBack(again)
    await settle()
    XCTAssertNotEqual(page(again).loadedURLs.last, URL(string: "https://example.com/a")!, "no Back to the unloaded page's entry")

    // Unloaded and made again with no switch after: the answer is for neither.
    let made = await openTab("https://example.com/a")
    page(made).simulateNavigation(to: b, userGesture: true, isRedirect: false)
    await settle()
    runtime.switchEngine(made, to: .webkit, url: b)
    runtime.unload(made)
    runtime.ensureBrowser(for: made)
    await settle()
    XCTAssertFalse(runtime.canGoBack(made), "no Back from before the unload")

    // A tab that never switched keeps no serial, unloaded or not.
    let plain = await openTab("https://example.com/plain")
    runtime.unload(plain)
    runtime.ensureBrowser(for: plain)
    runtime.unload(plain)
    XCTAssertNil(runtime.engineSwitchSerials[plain.id], "never switched: nothing stored")
  }

  /// Turned off: WebKit pages load again in Chromium, Chromium's pages stop watching, the bars and their actions go. A
  /// page with something typed stays with the bar's Load in Chromium (it works off too), and goes at its next navigation.
  func testTurningItOffReturnsPagesToChromium() async {
    runtime.webKitRouting.settingChanged()
    XCTAssertTrue(chromium.protectedPlaybackWatch, "on: Chromium's pages watch protected playback")
    let tab = await openTab("https://www.netflix.com/watch/1")
    page(tab).simulateUserEdit()
    report(tab, webKitFails)
    XCTAssertNotNil(tab.liveState.protectedVideoBar)
    let plain = await openTab("https://www.disneyplus.com/video/1")
    let typed = await openTab("https://www.hulu.com/watch/1")
    page(typed).simulateUserEdit()
    XCTAssertEqual([page(tab), page(plain), page(typed)].map(\.pageEngine), [.webkit, .webkit, .webkit])
    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.webKitRouting.settingChanged()
    await settle()
    XCTAssertFalse(chromium.protectedPlaybackWatch)
    XCTAssertEqual(page(plain).pageEngine, .chromium)
    XCTAssertEqual(page(plain).loadedURLs, [URL(string: "https://www.disneyplus.com/video/1")!])
    XCTAssertEqual(page(tab).pageEngine, .webkit, "something typed: not loaded again")
    XCTAssertEqual(tab.liveState.protectedVideoBar?.reason, .routingOff)
    XCTAssertEqual(tab.liveState.protectedVideoBar?.offer, .init(tryChromium: true))
    runtime.webKitRouting.tryIn(tab, .chromium)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "Load in Chromium, the switch off")
    XCTAssertEqual(page(tab).loadedURLs, [URL(string: "https://www.netflix.com/watch/1")!])
    XCTAssertNil(tab.liveState.protectedVideoBar)
    runtime.webKitRouting.tryIn(tab, .webkit)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "a stale Try in WebKit does nothing")
    page(typed).simulateNavigation(to: URL(string: "https://www.hulu.com/watch/2")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(typed).pageEngine, .chromium, "the kept page's next page is Chromium's")
    XCTAssertEqual(page(typed).loadedURLs, [URL(string: "https://www.hulu.com/watch/2")!])
  }

  /// Turned off, a kept page keeps its document's safety: on and off again, it's kept again; a navigation held for the
  /// site's cookies goes with the switch; a link within the page (`#fragment`) leaves it where it is, a reload (with one too) or a link
  /// to its own address without one doesn't; of two navigations before the switch runs, the later one goes.
  func testAKeptPageStaysKeptUntilItsNextPage() async {
    let tab = await openTab("https://www.netflix.com/watch/1")
    page(tab).simulateUserEdit()
    let disney = URL(string: "https://www.disneyplus.com/video/1")!
    page(tab).simulateNavigation(to: disney, userGesture: true, isRedirect: false)
    for on in [false, true, false] {
      runtime.preferences.playProtectedVideoWithWebKit = on
      runtime.webKitRouting.settingChanged()
    }
    await settle()
    let kept = page(tab)
    XCTAssertEqual(kept.pageEngine, .webkit, "on and off again: still kept")
    XCTAssertEqual(tab.liveState.protectedVideoBar?.reason, .routingOff)
    XCTAssertFalse(kept.loadedURLs.contains(disney), "the navigation held for the site's cookies doesn't replace the kept page")
    kept.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/1#episodes")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertTrue(page(tab) === kept, "a link within the page")
    let loadedInWebKit = kept.loadedURLs.count
    kept.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/1#episodes")!, isRedirect: false, transition: "reload")
    XCTAssertEqual(kept.loadedURLs.count, loadedInWebKit, "a reload of an address with a fragment is a next page")
    kept.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/1")!, userGesture: true, isRedirect: false)
    XCTAssertEqual(kept.loadedURLs.count, loadedInWebKit, "a reload or a link to its own address is a next page")
    kept.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/3")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    XCTAssertEqual(page(tab).loadedURLs, [URL(string: "https://www.netflix.com/watch/3")!], "the later navigation")
  }

  /// Turned off during a sign-in under way in a WebKit page (nothing typed) or a form post under way, the page stays
  /// with the bar, and the sign-in's next step too, until its chain lands on a page that loaded; its next page is
  /// Chromium's then.
  func testTurningItOffKeepsASignInOrAPostUnderWay() async {
    let tab = await openTab("https://www.netflix.com/watch/1")
    let signingIn = page(tab)
    signingIn.simulateNavigation(to: URL(string: "https://www.netflix.com/login")!, userGesture: true, isRedirect: false)
    await settle()
    let posting = await openTab("https://www.disneyplus.com/video/1")
    let posted = page(posting)
    posted.simulateNavigation(to: URL(string: "https://pending.test/")!, userGesture: true, isRedirect: false, method: "POST", hasBody: true)
    await settle()
    XCTAssertEqual([signingIn.pageEngine, posted.pageEngine], [.webkit, .webkit])
    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.webKitRouting.settingChanged()
    await settle()
    XCTAssertTrue(page(tab) === signingIn, "a sign-in under way isn't loaded again in Chromium")
    XCTAssertEqual(tab.liveState.protectedVideoBar?.reason, .routingOff)
    XCTAssertTrue(page(posting) === posted, "nor a form post under way")
    let landing = URL(string: "https://www.netflix.com/watch/2")!
    signingIn.simulateNavigation(to: landing, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertTrue(page(tab) === signingIn, "the sign-in's next step stays where it began")
    XCTAssertEqual(signingIn.loadedURLs.last, landing)
    signingIn.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/3")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "the chain landed: its next page is Chromium's")
  }

  /// A runtime made for another account sets Chromium's watch from its own setting, off as well as on (the engine an
  /// account switch reuses keeps the last account's flag).
  func testANewAccountsRuntimeSetsTheWatchBothWays() throws {
    runtime.webKitRouting.settingChanged()
    XCTAssertTrue(chromium.protectedPlaybackWatch)
    let off = Preferences(defaults: try XCTUnwrap(UserDefaults(suiteName: "webkit-routing-\(UUID())")))
    off.playProtectedVideoWithWebKit = false  // that account turned it off (on by default)
    _ = TabRuntime(engine: routing, library: library, actions: actions, preferences: off, history: nil)
    XCTAssertFalse(chromium.protectedPlaybackWatch)
  }

  /// During an engine switch the page it leaves only shows: under a cover that takes every click and never the keyboard,
  /// with nothing for accessibility. The new page gets the keyboard when it shows, and only if the old page had it or
  /// something asked for it meanwhile (`focusPage`).
  func testAnEngineSwitchsOldPageTakesNoInput() async throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
    let content = try XCTUnwrap(window.contentView)
    let tab = await openTab("https://example.com/")
    let old = page(tab)
    content.addSubview(old.view)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    old.view.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    runtime.switchEngine(tab, to: .webkit, url: URL(string: "https://pending.test/a")!)  // never commits: the cover stays
    let new = page(tab)
    XCTAssertFalse(new === old)
    let cover = try XCTUnwrap(new.view.subviews.first { old.view.isDescendant(of: $0) } as? EngineSwitchCover, "over the new page")
    new.setVisible(true)  // as the pane shows it (no pane here: the tab isn't shown, so the page was made hidden)
    XCTAssertTrue(cover.hitTest(NSPoint(x: 50, y: 50)) === cover, "a click stops at the cover")
    XCTAssertFalse(cover.acceptsFirstResponder)
    XCTAssertEqual(cover.accessibilityChildren()?.count ?? 0, 0)
    XCTAssertFalse(TabRuntime.holdsFocus(old.view), "the old page lost the keyboard")
    XCTAssertTrue(old.ignoresMouseMoves)
    content.addSubview(new.view)
    new.simulateNavigation(to: URL(string: "https://example.com/b")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertNil(cover.superview, "the new page's document: the cover went")
    XCTAssertTrue(window.firstResponder === new.view, "the keyboard the old page had")
    XCTAssertEqual(new.automaticFocusAsks, 1, "handed over as an automatic ask: a WebKit page not shown yet takes it only if nobody moved it")

    let elsewhere = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    content.addSubview(elsewhere)
    XCTAssertTrue(window.makeFirstResponder(elsewhere))
    runtime.switchEngine(tab, to: .chromium, url: URL(string: "https://pending.test/b")!)
    let back = page(tab)
    // A Chromium page too goes on screen at once, under the cover (it draws only in a window), and the cover goes once
    // its document drew (`finishEngineSwitchWhenDrawn`), not at its commit: shown earlier, its white base flashed.
    let backCover = try XCTUnwrap(back.view.subviews.first { $0 is EngineSwitchCover }, "over the new Chromium page")
    XCTAssertTrue(runtime.shownView(for: tab) === back.view)
    content.addSubview(back.view)
    back.simulateNavigation(to: URL(string: "about:blank")!, userGesture: false, isRedirect: false)
    await settle()
    XCTAssertNotNil(backCover.superview, "the new browser's first blank document isn't the page: the cover stays")
    back.simulateNavigation(to: URL(string: "https://example.com/c")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertNil(backCover.superview, "its document drew: the cover went")
    XCTAssertTrue(window.firstResponder === elsewhere.currentEditor() || window.firstResponder === elsewhere,
                  "the old page didn't have the keyboard: it stays where it was")

    // The keyboard still elsewhere, and a person's ask for the page while it's covered (`focusPage`: the picker's Esc,
    // a popup closing): it waits, then the page takes the keyboard when it shows.
    runtime.switchEngine(tab, to: .webkit, url: URL(string: "https://pending.test/c")!)
    let asked = page(tab)
    let askedCover = try XCTUnwrap(asked.view.subviews.first { $0 is EngineSwitchCover }, "over the next page")
    content.addSubview(asked.view)
    runtime.focusPage(asked)
    XCTAssertFalse(window.firstResponder === asked.view, "the covered page doesn't take the keyboard yet")
    asked.simulateNavigation(to: URL(string: "https://example.com/d")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertNil(askedCover.superview, "its document: the cover went")
    XCTAssertTrue(window.firstResponder === asked.view, "the ask made while it was covered: it has the keyboard now")
  }

  /// Back (or another switch) before the new page drew: the page on screen stays on screen, over the next page; the one
  /// that never showed goes (a Chromium one only once the WebKit page's cookie copy is done with it).
  func testAnEngineSwitchUndoneBeforeItDrewKeepsThePageOnScreen() async throws {
    let tab = openTabImmediately("https://example.com/")
    let old = page(tab)
    runtime.switchEngine(tab, to: .webkit, url: URL(string: "https://pending.test/a")!)  // never commits
    let undrawn = page(tab)
    runtime.switchEngine(tab, to: .chromium, url: URL(string: "https://example.com/")!, recordsBack: false)
    let next = page(tab)
    XCTAssertFalse(next === undrawn)
    let cover = try XCTUnwrap(next.view.subviews.first { $0 is EngineSwitchCover } as? EngineSwitchCover, "over the next page")
    XCTAssertTrue(old.view.isDescendant(of: cover), "the page on screen stays on screen")
    XCTAssertNil(undrawn.view.superview, "the page that never showed left the screen")
    XCTAssertTrue(undrawn.isClosed, "and closed (a WebKit page: no cookie copy reads through it)")
    XCTAssertFalse(old.isClosed)
    next.simulateNavigation(to: URL(string: "https://example.com/")!, userGesture: true, isRedirect: false)
    await drainMainQueue()
    XCTAssertNil(cover.superview, "the next page drew: the cover went")
    XCTAssertTrue(old.isClosed)

    // The reverse direction: a site whose cookies Chromium has reads them through the page it leaves; one it has none of
    // joins without a read.
    let netflixCookie = cookie(".netflix.com", "NetflixId")
    _ = await chromium.importCookies([netflixCookie], profile: .shared)
    for (label, address, needsPort) in [
      ("no cookies of the site", "https://example.net/unlisted", false),
      ("Netflix", "https://www.netflix.com/watch/1", true),
    ] {
      let destination = URL(string: address)!
      let tab = await openShownWebKitTab()
      let shown = page(tab)
      runtime.switchEngine(tab, to: .chromium, url: URL(string: "https://pending.test/chromium")!)
      let source = page(tab)
      let port = SwitchReply<String>()
      defer { port.cancel() }
      // The port's read and the destination's load are awaited as they happen: the port runs in tasks of its own, and
      // how many main-queue turns they take behind the test's isn't fixed.
      let read = needsPort ? expectation(description: "\(label): the port reads the page it leaves") : nil
      source.getAllCookiesReply = {
        read?.fulfill()
        return try await port.wait()
      }

      var loadedWithCookie = false
      let loaded = expectation(description: "\(label): the destination loaded")
      runtime.onDocumentLoaded = { [webKit] id in
        guard id == tab.id else { return }
        loadedWithCookie = webKit?.cookieStores[.shared]?[netflixCookie.key]?.value == netflixCookie.value
        loaded.fulfill()
      }
      defer { runtime.onDocumentLoaded = nil }
      runtime.switchEngine(tab, to: .webkit, url: destination)
      let next = page(tab)
      if let read {
        await fulfillment(of: [read], timeout: 5)
        XCTAssertTrue(port.isWaiting, label)
        XCTAssertNil(source.view.superview, label)
        XCTAssertFalse(source.isClosed, "\(label): detached Chromium still serves DevTools")
        XCTAssertTrue(shown.view.isDescendant(of: next.view), label)
        XCTAssertTrue(next.loadedURLs.isEmpty, "\(label): load waits for cookies")
        try port.reply(.success(devToolsCookies))
        await fulfillment(of: [loaded], timeout: 5)  // the port imports the cookies, then its waiter loads the destination
        XCTAssertTrue(loadedWithCookie, "\(label): the destination loaded with the cookies the open source gave")
      } else {
        await fulfillment(of: [loaded], timeout: 5)
        await drainMainQueue()
        XCTAssertFalse(port.isWaiting, label)
      }
      XCTAssertEqual(next.loadedURLs, [destination], label)
      XCTAssertTrue(source.isClosed, label)
    }
  }

  /// A tab whose WebKit page loaded (after its site's join) and shows.
  private func openShownWebKitTab() async -> BrowserTab {
    let tab = openTabImmediately("https://example.com/")
    runtime.switchEngine(tab, to: .webkit, url: URL(string: "https://example.com/shown")!)
    runtime.setVisibleTabs([tab])
    await settle()
    return tab
  }

  @MainActor
  private final class SwitchReply<Value: Sendable> {
    private var pending: CheckedContinuation<Value, any Error>?
    private var cancelled = false
    var isWaiting: Bool { pending != nil }

    func wait() async throws -> Value {
      guard !cancelled else { throw CancellationError() }
      return try await withCheckedThrowingContinuation { pending = $0 }
    }

    func reply(_ result: Result<Value, any Error>) throws {
      let request = try XCTUnwrap(pending, "the mock reached the held reply")
      pending = nil
      request.resume(with: result)
    }

    func cancel() {
      cancelled = true
      pending?.resume(throwing: CancellationError())
      pending = nil
    }
  }

  private enum DrawReplyCase: String, CaseIterable {
    case nilReply = "nil reply"
    case failedReply = "thrown reply"
    case otherDocument = "stale reply after another document"
    case otherPage = "stale reply after a switch to pending WebKit"
  }

  func testAnEngineSwitchKeepsTheCoverUntilItDrawsOrTheDeadlineFires() async throws {
    for row in DrawReplyCase.allCases {
      let label = row.rawValue
      let tab = await openShownWebKitTab()
      let shown = page(tab)
      var deadlines: [@MainActor () -> Void] = []
      let schedule = runtime.scheduleEngineSwitchCoverDeadline
      runtime.scheduleEngineSwitchCoverDeadline = { deadlines.append($0) }
      defer { runtime.scheduleEngineSwitchCoverDeadline = schedule }

      runtime.switchEngine(tab, to: .chromium, url: URL(string: "https://pending.test/chromium")!)
      let chromium = page(tab)
      let cover = try XCTUnwrap(chromium.view.subviews.first { $0 is EngineSwitchCover }, label)
      let draw = SwitchReply<String?>()
      let laterDraw = SwitchReply<String?>()
      let port = SwitchReply<String>()
      defer { draw.cancel(); laterDraw.cancel(); port.cancel() }
      chromium.engineSwitchDrawReply = { try await draw.wait() }
      chromium.simulateNavigation(to: URL(string: "https://example.com/a")!, userGesture: true, isRedirect: false)
      await drainMainQueue()
      XCTAssertTrue(draw.isWaiting, label)

      switch row {
      case .nilReply:
        try draw.reply(.success(nil))
      case .failedReply:
        try draw.reply(.failure(CancellationError()))
      case .otherDocument:
        chromium.engineSwitchDrawReply = { try await laterDraw.wait() }
        chromium.simulateNavigation(to: URL(string: "https://example.com/b")!, userGesture: true, isRedirect: false)
        await drainMainQueue()
        XCTAssertTrue(laterDraw.isWaiting, label)
        try draw.reply(.success("1"))
      case .otherPage:
        _ = await self.chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
        chromium.getAllCookiesReply = { try await port.wait() }
        runtime.switchEngine(tab, to: .webkit, url: URL(string: "https://www.netflix.com/watch/1")!)
        // The join reads Chromium's store, then asks DevTools (its own task, beside WebKit's read).
        for _ in 0..<10 where !port.isWaiting { await drainMainQueue() }
        XCTAssertTrue(port.isWaiting, label)
        XCTAssertFalse(chromium.isClosed, label)
        try draw.reply(.success("1"))
      }

      await drainMainQueue()  // the draw probe has consumed its reply
      let destination = page(tab)
      XCTAssertTrue(cover.superview === destination.view, label)
      XCTAssertFalse(shown.isClosed, label)
      if row == .otherPage {
        XCTAssertEqual(deadlines.count, 2, label)
        try XCTUnwrap(deadlines.first)()
        XCTAssertTrue(cover.superview === destination.view, "the prior switch's deadline leaves the current cover")
        XCTAssertFalse(shown.isClosed, "the prior switch's deadline leaves the shown page open")
      }
      try XCTUnwrap(deadlines.last)()
      XCTAssertNil(cover.superview, "\(label): the current deadline removes the cover")
      XCTAssertTrue(shown.isClosed, "\(label): the current deadline closes the shown page")

      if row == .otherPage {
        try port.reply(.failure(DevToolsUnavailable()))
        await drainMainQueue()
        await drainMainQueue()
      }
    }
  }

  private final class PopupHost: TabRuntimeHost {
    var shown: [any BrowserHandle] = []
    var closed: [any BrowserHandle] = []
    func presentPopup(_ popup: any BrowserHandle, for source: BrowserTab) { shown.append(popup) }
    func popupDidClose(_ popup: any BrowserHandle) { closed.append(popup) }
  }

  /// Turned off, WebKit pop-ups close with their cards; one typed into stays; one typed into and kept as a page keeps
  /// what was typed (the bar, not a reload).
  func testTurningItOffClosesWebKitPopupsAndTheirCards() async throws {
    let host = PopupHost()
    runtime.host = host
    for url in ["https://www.netflix.com/watch/1", "https://www.disneyplus.com/video/1", "https://www.hulu.com/watch/1",
                "https://www.netflix.com/watch/2", "https://www.hulu.com/watch/2", "https://www.netflix.com/watch/3"] {
      let tab = await openTab(url)
      page(tab).simulateWindowOpen(url: URL(string: "https://example.com/share")!, disposition: .newPopup,
                                   features: PopupFeatures(width: 400, height: 500, isPopup: true))
      await settle()
    }
    XCTAssertEqual(host.shown.map(\.pageEngine), [.webkit, .webkit, .webkit, .webkit, .webkit, .webkit])
    let plain = try XCTUnwrap(host.shown[0] as? MockBrowserHandle), typed = try XCTUnwrap(host.shown[1] as? MockBrowserHandle)
    let adopted = try XCTUnwrap(host.shown[2] as? MockBrowserHandle)
    let posted = try XCTUnwrap(host.shown[3] as? MockBrowserHandle), posting = try XCTUnwrap(host.shown[4] as? MockBrowserHandle)
    let checkout = try XCTUnwrap(host.shown[5] as? MockBrowserHandle)
    checkout.simulateNavigation(to: URL(string: "https://checkout.stripe.com/c/pay/1")!, userGesture: true, isRedirect: false)
    posted.simulateNavigation(to: URL(string: "https://example.com/done")!, userGesture: true, isRedirect: false, method: "POST", hasBody: true)
    posting.simulateNavigation(to: URL(string: "https://pending.test/")!, userGesture: true, isRedirect: false, method: "POST", hasBody: true)
    await settle()
    typed.simulateUserEdit()
    adopted.simulateUserEdit()
    let keptTab = try XCTUnwrap(runtime.adoptPopup(adopted, inSide: false, asChildOf: nil))
    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.webKitRouting.settingChanged()
    await settle()
    XCTAssertTrue(plain.isClosed)
    XCTAssertTrue(host.closed.contains { $0 === plain }, "its card goes too")
    XCTAssertFalse(typed.isClosed, "typed into: it stays")
    XCTAssertFalse(host.closed.contains { $0 === typed })
    XCTAssertFalse(posted.isClosed, "on a form post's document: it stays")
    XCTAssertFalse(posting.isClosed, "a form post under way: it stays")
    XCTAssertFalse(checkout.isClosed, "a payment page a GET reached, untouched: its lock keeps it")
    XCTAssertTrue(runtime.browser(for: keptTab) === adopted, "typed into, then kept as a page: not loaded again")
    XCTAssertEqual(keptTab.liveState.protectedVideoBar?.reason, .routingOff)
  }

  func testAThirdPartyFrameOrClearKeyNeverFires() async {
    let tab = await openTab("https://www.netflix.com/watch/1")
    let p = page(tab)
    p.delegate?.browser(p, didReceiveScriptMessage: ProtectedPlaybackReport.messageName, body: webKitFails,
                        origin: URL(string: "https://ads.example.net/")!, isMainFrame: false)
    report(tab, #"{"kind":"media-error","code":3,"keys":true,"keySystem":"org.w3.clearkey","trusted":true}"#)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertTrue(page(tab) === p)
  }

  /// "Sign in once here with your password; Dew keeps it.": on the first sign-in page in a WebKit page of a service and
  /// profile, once; never on a Chromium page or a private one.
  func testTheSignInNoteShowsOnce() async {
    var notes = 0
    runtime.webKitRouting.onSignInNote = { _ in notes += 1 }
    _ = await openTab("https://example.com/login")
    XCTAssertEqual(notes, 0, "a Chromium page")
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(notes, 0, "not on a page that isn't a sign-in")
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/login")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "the lock keeps the page's engine")
    XCTAssertEqual(notes, 1)
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/signup")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(notes, 1, "once per service and profile")
  }

  /// A new page on a sign-in or payment page opens in Chromium, over the list and a saved WebKit choice (the lock
  /// sees it before the page is made).
  func testANewPageOnASignInOrPaymentPageOpensInChromium() async {
    let row = PagePreference(host: "netflix.com")
    row.engine = .webkit
    library.addPagePreference(row)
    let login = await openTab("https://www.netflix.com/login")
    XCTAssertEqual(page(login).pageEngine, .chromium, "a sign-in page")
    let payment = await openTab("https://www.netflix.com/simpleSetup/payment")
    XCTAssertEqual(page(payment).pageEngine, .chromium, "a payment page")
    XCTAssertEqual(webKitMade, 0)
  }

  // MARK: A site's cookies follow it between the engines

  private func cookie(_ domain: String, _ name: String, _ value: String = "v", expires: Date? = nil) -> CookieRecord {
    CookieRecord(domain: domain, name: name, path: "/", value: value, isSecure: true, sameSite: .lax, expiresDate: expires, partitionKey: nil)
  }
  private let devToolsCookies = #"{"cookies":[{"name":"NetflixId","domain":".netflix.com","path":"/","value":"v"},{"name":"dss","domain":".disneyplus.com","path":"/","value":"v"},{"name":"hulu_session","domain":".hulu.com","path":"/","value":"v"}]}"#

  /// DevTools' read of a Chromium store, as `Network.getAllCookies` gives it.
  private func devTools(_ cookies: [CookieRecord]) -> String {
    let rows = cookies.map { c -> [String: Any] in
      var row: [String: Any] = ["name": c.name, "domain": c.domain, "path": c.path, "value": c.value, "secure": c.isSecure, "httpOnly": c.isHTTPOnly,
                                "sameSite": "Lax", "session": c.expiresDate == nil]
      if let expires = c.expiresDate { row["expires"] = expires.timeIntervalSince1970 }
      return row
    }
    let data = try! JSONSerialization.data(withJSONObject: ["cookies": rows])
    return String(decoding: data, as: UTF8.self)
  }

  private func value(_ engine: MockBrowserEngine, _ name: String, profile: ProfileKind = .shared) -> String? {
    engine.cookieStores[profile]?.values.first { $0.name == name }?.value
  }

  /// A site joins at its first WebKit page, which reads through the Chromium page an engine switch is leaving (a tab's
  /// only Chromium page), and so does each site a WebKit page enters: a link, a redirect, a form post. Each loads only
  /// once its cookies are in WebKit's store.
  func testEachSiteAWebKitPageEntersJoinsBeforeItsRequest() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId"), cookie(".disneyplus.com", "dss"), cookie(".hulu.com", "hulu_session"),
                                      cookie(".example.net", "form")], profile: .shared)
    let tab = await openTab("https://example.com/")
    page(tab).devToolsAnswers["Network.getAllCookies"] = devToolsCookies
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/1")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(webKit.cookieStores[.shared].map { Set($0.values.map(\.name)) }, ["NetflixId"], "read on the page it left")
    XCTAssertTrue(runtime.webKitRouting.follow.isJoined(site: "netflix.com", profile: .shared))
    let other = await openTab("https://example.com/b")
    page(other).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    page(tab).simulateNavigation(to: URL(string: "https://www.disneyplus.com/video/1")!, userGesture: true, isRedirect: false)
    XCTAssertEqual(page(tab).heldRequests, 1, "the link waits")
    await settle()
    XCTAssertEqual(page(tab).heldRequests, 0)
    XCTAssertEqual(webKit.cookieStores[.shared].map { Set($0.values.map(\.name)) }, ["NetflixId", "dss"], "Disney+'s, before it loaded")
    XCTAssertEqual(page(tab).loadedURLs.last, URL(string: "https://www.disneyplus.com/video/1")!)
    page(tab).simulateNavigation(to: URL(string: "https://www.hulu.com/watch/1")!, userGesture: false, isRedirect: true)
    await settle()
    XCTAssertTrue(webKit.cookieStores[.shared]?.values.contains { $0.name == "hulu_session" } == true, "a redirect into Hulu")
    page(tab).simulateNavigation(to: URL(string: "https://example.net/form")!, userGesture: true, isRedirect: false, method: "POST", hasBody: true,
                                 transition: "form_submit")
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "a form post stays where it is")
    XCTAssertEqual(value(webKit, "form"), "v", "and its site joined before the post went")
    XCTAssertEqual(page(tab).loadedURLs.last, URL(string: "https://example.net/form")!)
    // Within the site, nothing more to wait for.
    page(tab).simulateNavigation(to: URL(string: "https://example.net/next")!, userGesture: true, isRedirect: false)
    XCTAssertEqual(page(tab).heldRequests, 0, "a joined site's next page goes at once")
  }

  /// A sign-in in WebKit reaches Chromium before a Chromium page of the site loads (Open in Chromium), and one in
  /// Chromium reaches WebKit before the site's next WebKit request. A sign-out goes the same way.
  func testASignInInEitherEngineReachesTheOther() async throws {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let source = await openTab("https://example.com/")
    let chromiumPage = page(source)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "chromium-1", expires: Date().addingTimeInterval(86_400))], profile: .shared)
    chromiumPage.devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    let tab = await openTab("https://example.org/")
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(value(webKit, "sid"), "chromium-1", "joined")

    // A sign-in in the WebKit page.
    _ = await webKit.importCookies([cookie(".example.org", "sid", "webkit-2", expires: Date().addingTimeInterval(86_400)),
                                    cookie(".example.org", "theme", "dark", expires: Date().addingTimeInterval(86_400))], profile: .shared)
    var chromiumAtLoad: [String: String] = [:]
    let loaded = expectation(description: "the Chromium page loaded")
    runtime.onDocumentLoaded = { [chromium] id in
      guard id == tab.id else { return }
      chromiumAtLoad = Dictionary(uniqueKeysWithValues: (chromium?.cookieStores[.shared].map { Array($0.values) } ?? [])
        .filter { $0.domain == ".example.org" }.map { ($0.name, $0.value) })
      loaded.fulfill()
    }
    defer { runtime.onDocumentLoaded = nil }
    runtime.webKitRouting.open(tab, in: .chromium)
    await fulfillment(of: [loaded], timeout: 5)
    runtime.onDocumentLoaded = nil
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    XCTAssertEqual(chromiumAtLoad, ["sid": "webkit-2", "theme": "dark"], "WebKit's sign-in, before the Chromium page's request")

    // A sign-out in Chromium, then the site in WebKit again.
    _ = await chromium.importCookies([cookie(".example.org", "sid", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
    page(tab).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    runtime.webKitRouting.open(tab, in: .webkit)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertNil(value(webKit, "sid"), "the sign-out reached WebKit")
    XCTAssertEqual(value(webKit, "theme"), "dark")
  }

  /// Both stores changed while both engines have a page of the site: nothing is written until one closes. The periodic
  /// check (and the one before live sync reads the stores) brings a store level once only one changed.
  func testTheCheckLevelsOneChangeAndWaitsOnTwo() async throws {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let chromiumTab = await openTab("https://example.com/")
    let tab = await openTab("https://example.org/")
    XCTAssertTrue(runtime.webKitRouting.follow.isJoined(site: "example.org", profile: .shared))
    let later = Date().addingTimeInterval(86_400)
    _ = await webKit.importCookies([cookie(".example.org", "sid", "webkit", expires: later)], profile: .shared)
    await runtime.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(chromium, "sid"), "webkit", "one store changed: the other follows")
    // Both change, with a Chromium page of the site open too.
    page(chromiumTab).simulateNavigation(to: URL(string: "https://example.org/chromium")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(chromiumTab).pageEngine, .webkit, "the site's Engine moves it")
    runtime.webKitRouting.tryIn(chromiumTab, .chromium)
    await settle()
    XCTAssertEqual(page(chromiumTab).pageEngine, .chromium)
    _ = await webKit.importCookies([cookie(".example.org", "sid", "webkit-2", expires: later)], profile: .shared)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "chromium-2", expires: later)], profile: .shared)
    await runtime.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(chromium, "sid"), "chromium-2", "nothing written while both engines have its pages")
    XCTAssertEqual(value(webKit, "sid"), "webkit-2")
    runtime.unload(chromiumTab)
    await runtime.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(webKit, "sid"), value(chromium, "sid"), "one closed: level")
    _ = tab
  }

  /// Chromium keeps session cookies across launches and WebKit doesn't: at a joined site's first WebKit load of a run,
  /// Chromium's come back first, and nothing is deleted from Chromium for WebKit's having lost them.
  func testSessionCookiesComeBackAtTheRunsFirstWebKitLoad() async throws {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let live = await openTab("https://example.com/")
    _ = await chromium.importCookies([cookie(".example.org", "session"), cookie(".example.org", "kept", expires: Date().addingTimeInterval(86_400))],
                                     profile: .shared)
    page(live).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    let first = await openTab("https://example.org/")
    XCTAssertEqual(value(webKit, "session"), "v")
    runtime.unload(first)
    // The next run: WebKit lost its session cookies at quit; the marks come back from the account's settings.
    _ = await webKit.importCookies([cookie(".example.org", "session", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
    let nextRun = TabRuntime(engine: routing, library: library, actions: actions, preferences: runtime.preferences, history: nil)
    nextRun.webKitRouting.follow.hiddenPageRetry = .milliseconds(1)
    nextRun.webKitRouting.follow.hiddenPageTries = 30
    XCTAssertTrue(nextRun.webKitRouting.follow.isJoined(site: "example.org", profile: .shared))
    nextRun.webKitRouting.follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .webkit)
    await nextRun.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(chromium, "session"), "v", "WebKit's losing it isn't a sign-out")
    let url = URL(string: "https://example.org/again")!
    XCTAssertTrue(nextRun.webKitRouting.follow.needsWork(for: url, profile: .shared, in: .webkit))
    await nextRun.webKitRouting.follow.ready(for: url, profile: .shared, in: .webkit, source: page(live))
    XCTAssertEqual(value(webKit, "session"), "v", "back before the run's first WebKit request")
    XCTAssertFalse(nextRun.webKitRouting.follow.needsWork(for: url, profile: .shared, in: .webkit), "once a run")
  }

  /// A later run's warm-up: once the WebKit engine is made (never before: a run with no WebKit page reads nothing for
  /// it, and a Chromium page of a joined site waits for nothing), the joined sites with session cookies in Chromium get
  /// them back in WebKit, so their first WebKit load waits for nothing; one with none there is due no top-up at all.
  func testTheWarmUpTopsUpJoinedSitesOnceWebKitRunsSoTheirFirstLoadsWaitForNothing() async throws {
    for host in ["example.org", "example.net"] {
      let row = PagePreference(host: host)
      row.engine = .webkit
      library.addPagePreference(row)
    }
    // Not Secure: their copies need no DevTools read.
    func plain(_ domain: String, _ name: String, _ value: String = "v", expires: Date?) -> CookieRecord {
      CookieRecord(domain: domain, name: name, path: "/", value: value, isSecure: false, sameSite: .lax, expiresDate: expires, partitionKey: nil)
    }
    _ = await chromium.importCookies([plain(".example.org", "session", expires: nil),
                                      plain(".example.net", "kept", expires: Date().addingTimeInterval(86_400))], profile: .shared)
    runtime.unload(await openTab("https://example.org/"))
    runtime.unload(await openTab("https://example.net/"))
    XCTAssertEqual(value(webKit, "session"), "v")
    // The next run, with no WebKit engine until its first WebKit page; WebKit lost its session cookies at quit.
    _ = await webKit.importCookies([plain(".example.org", "session", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
    let later = RoutingEngine(primary: chromium, defaults: defaults) { [unowned self] in self.webKit }
    let nextRun = TabRuntime(engine: later, library: library, actions: actions, preferences: runtime.preferences, history: nil)
    let follow = nextRun.webKitRouting.follow
    follow.warmUpDelay = .seconds(3600)
    let org = URL(string: "https://example.org/")!, net = URL(string: "https://example.net/")!
    XCTAssertFalse(follow.needsWork(for: org, profile: .shared, in: .chromium), "no WebKit engine: a Chromium page waits for nothing")
    let reads = chromium.allCookiesReads
    await follow.checkAll()
    await follow.warmUp()
    XCTAssertEqual(chromium.allCookiesReads, reads, "and nothing is read for WebKit")
    XCTAssertFalse(follow.warmUpStarted)
    XCTAssertTrue(follow.needsWork(for: net, profile: .shared, in: .webkit), "before the warm-up, every joined site is due its top-up")
    _ = later.webKitEngine()
    XCTAssertTrue(follow.warmUpStarted, "the WebKit engine made: the warm-up starts")
    // A follow made once the engine runs (the next account's) warms up too.
    let nextAccount = TabRuntime(engine: later, library: library, actions: actions, preferences: runtime.preferences, history: nil)
    let itsFollow = nextAccount.webKitRouting.follow
    itsFollow.warmUpDelay = .seconds(3600)
    await Task.yield()
    XCTAssertTrue(itsFollow.warmUpStarted)
    itsFollow.stop()
    await follow.warmUp()
    XCTAssertEqual(value(webKit, "session"), "v", "back in WebKit before any WebKit page of the site")
    XCTAssertFalse(follow.needsWork(for: org, profile: .shared, in: .webkit), "its first WebKit load waits for nothing")
    XCTAssertFalse(follow.needsWork(for: net, profile: .shared, in: .webkit), "no session cookies in Chromium: no top-up due")
  }

  /// A joined site, its cookie in both stores, then the next run, where WebKit's store reads as empty until one of its
  /// pages loaded (a WebKit data store in a fresh process does on some macOS versions, its cookies on disk
  /// notwithstanding), which the engine readies before its first cookie read or write.
  private func joinedThenAColdRun() async throws -> (TabRuntime, MockBrowserHandle) {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let live = await openTab("https://example.com/")
    _ = await chromium.importCookies([cookie(".example.org", "kept", expires: Date().addingTimeInterval(86_400))], profile: .shared)
    page(live).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    let first = await openTab("https://example.org/")
    XCTAssertEqual(value(webKit, "kept"), "v")
    runtime.unload(first)
    webKit.coldCookieStores[.shared] = .init()
    let nextRun = TabRuntime(engine: routing, library: library, actions: actions, preferences: runtime.preferences, history: nil)
    nextRun.webKitRouting.follow.hiddenPageRetry = .milliseconds(1)
    nextRun.webKitRouting.follow.hiddenPageTries = 30
    XCTAssertTrue(nextRun.webKitRouting.follow.isJoined(site: "example.org", profile: .shared))
    return (nextRun, page(live))
  }

  /// A WebKit store that reads as empty before its first page loads isn't a sign-out: a check of a site used only in
  /// Chromium this run leaves Chromium's cookies, and copies nothing once WebKit reads true again.
  func testAnEmptyWebKitReadBeforeItsFirstLoadDeletesNothingInAChromiumOnlyRun() async throws {
    let (nextRun, _) = try await joinedThenAColdRun()
    nextRun.webKitRouting.follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .chromium)
    await nextRun.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(chromium, "kept"), "v", "Chromium keeps the site's cookie")
    XCTAssertEqual(value(webKit, "kept"), "v")
    webKit.coldCookieStores[.shared] = nil
    await nextRun.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(chromium, "kept"), "v", "and still has it once WebKit reads true")
  }

  /// The same at the run's first WebKit load of the site, which reads WebKit while its load is held, before any page of
  /// the store loaded.
  func testAnEmptyWebKitReadBeforeItsFirstLoadDeletesNothingAtTheFirstWebKitLoad() async throws {
    let (nextRun, live) = try await joinedThenAColdRun()
    let url = URL(string: "https://example.org/again")!
    XCTAssertTrue(nextRun.webKitRouting.follow.needsWork(for: url, profile: .shared, in: .webkit))
    await nextRun.webKitRouting.follow.ready(for: url, profile: .shared, in: .webkit, source: live)
    XCTAssertEqual(value(chromium, "kept"), "v", "Chromium keeps the site's cookie")
    XCTAssertEqual(value(webKit, "kept"), "v")
    webKit.coldCookieStores[.shared] = nil
    nextRun.webKitRouting.follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await nextRun.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(chromium, "kept"), "v", "and still has it once WebKit reads true")
  }

  /// A joined site whose cookies were cleared in both engines, then signed in again in a Chromium page: its next WebKit
  /// page has the new sign-in before its request, and the cookies that page sets add to Chromium's without taking the
  /// sign-in away.
  func testASignInAfterTheSitesDataWasClearedReachesWebKitAndStays() async throws {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let live = await openTab("https://example.com/")
    let year = Date().addingTimeInterval(86_400 * 365)
    _ = await chromium.importCookies([cookie(".example.org", "kept", expires: year)], profile: .shared)
    page(live).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    let first = await openTab("https://example.org/")
    XCTAssertEqual(value(webKit, "kept"), "v")
    runtime.unload(first)
    // The site's data cleared in both engines, then a sign-in in a Chromium page of it.
    for engine in [chromium!, webKit!] {
      _ = await engine.importCookies([cookie(".example.org", "kept", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
    }
    _ = await chromium.importCookies([cookie(".example.org", "sid", "new", expires: year)], profile: .shared)
    page(live).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    let follow = runtime.webKitRouting.follow
    XCTAssertEqual(follow.lead(site: "example.org", profile: .shared), .webkit, "its latest document: the WebKit page's")
    follow.documentCommitted(URL(string: "https://example.org/account")!, profile: .shared, engine: .chromium)
    // Both stores changed since the mark: Chromium's leads, where the site opens in WebKit; live sync's tie-break takes
    // the same (`LiveCookies.leads`), so the set that goes up is the sign-in, not WebKit's emptied one.
    XCTAssertEqual(follow.lead(site: "example.org", profile: .shared), .chromium)
    XCTAssertEqual(runtime.webKitRouting.engine(forSite: "example.org", profile: .shared), .webkit)
    XCTAssertNil(follow.lead(site: "example.net", profile: .shared), "not joined: where it opens decides")

    let again = await openTab("https://example.org/")
    XCTAssertEqual(page(again).pageEngine, .webkit)
    XCTAssertEqual(value(webKit, "sid"), "new", "the new sign-in is in WebKit before its request")
    XCTAssertEqual(value(chromium, "sid"), "new")
    // The WebKit page sets a cookie of its own: the next check adds it to Chromium and keeps the sign-in.
    _ = await webKit.importCookies([cookie(".example.org", "pref", expires: year)], profile: .shared)
    follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .webkit)
    await follow.checkAll()
    XCTAssertEqual(value(chromium, "sid"), "new", "Chromium keeps the sign-in")
    XCTAssertEqual(value(chromium, "pref"), "v")
  }

  /// A site with no cookies in either store keeps its mark for the run only: the account's settings hold the marks of
  /// sites with cookies, so they don't grow with every site opened in WebKit.
  func testEveryJoinedSiteKeepsItsMarkPastTheRun() async throws {
    let rows = ["example.org", "example.net"].map { host in
      let row = PagePreference(host: host)
      row.engine = .webkit
      return row
    }
    rows.forEach(library.addPagePreference)
    let live = await openTab("https://example.com/")
    _ = await chromium.importCookies([cookie(".example.org", "kept", expires: Date().addingTimeInterval(86_400))], profile: .shared)
    page(live).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    _ = await openTab("https://example.org/")
    _ = await openTab("https://example.net/")
    let follow = runtime.webKitRouting.follow
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    XCTAssertTrue(follow.isJoined(site: "example.net", profile: .shared), "this run: joined")
    let nextRun = TabRuntime(engine: routing, library: library, actions: actions, preferences: runtime.preferences, history: nil)
    XCTAssertTrue(nextRun.webKitRouting.follow.isJoined(site: "example.org", profile: .shared))
    XCTAssertTrue(nextRun.webKitRouting.follow.isJoined(site: "example.net", profile: .shared), "no cookies: kept too")
  }

  /// A site's join on a cold WebKit store that has cookies of the site on disk (WebKit held it before marks were kept):
  /// the store is readied first, so WebKit's newer cookie stays and comes to Chromium, rather than Chromium's older one
  /// replacing it.
  func testAJoinOnAColdWebKitStoreKeepsWhatItHasOnDisk() async throws {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let live = await openTab("https://example.com/")
    let year = Date().addingTimeInterval(86_400 * 365)
    _ = await chromium.importCookies([cookie(".example.org", "kept", "older", expires: year)], profile: .shared)
    _ = await webKit.importCookies([cookie(".example.org", "kept", "newer", expires: year)], profile: .shared)
    webKit.coldCookieStores[.shared] = .init()
    page(live).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    _ = await openTab("https://example.org/")
    XCTAssertEqual(value(webKit, "kept"), "newer", "WebKit keeps its own")
    XCTAssertEqual(value(chromium, "kept"), "newer", "and it comes to Chromium")
    XCTAssertNil(webKit.coldCookieStores[.shared], "readied before it was read")
  }

  /// While a page's first load waits for its site's cookies, the tab reads as loading, and the page's empty start (Chromium's
  /// about:blank, ended before the held load goes) neither ends it nor names the tab.
  func testATabReadsAsLoadingWhileItsLoadWaitsForTheCopy() async {
    _ = await chromium.importCookies([cookie(".example.org", "sid")], profile: .shared)
    let tab = await openTab("https://example.org/")
    let source = page(tab)
    XCTAssertEqual(source.pageEngine, .chromium)
    let title = tab.title
    var release: CheckedContinuation<Void, Never>?
    let answer = devTools(await chromium.allCookies(profile: .shared))
    source.getAllCookiesReply = {
      await withCheckedContinuation { release = $0 }
      return answer
    }
    runtime.webKitRouting.tryIn(tab, .webkit)
    await settle()
    let held = page(tab)
    XCTAssertEqual(held.pageEngine, .webkit)
    XCTAssertNotNil(release, "the copy is waiting on the Chromium page's read")
    held.simulateUncommittedLoadEnd()
    held.simulateTitleChange("about:blank")
    XCTAssertTrue(tab.liveState.loadState.isLoading, "still loading: the page's load hasn't gone yet")
    XCTAssertEqual(tab.title, title)
    XCTAssertEqual(held.loadedURLs, [])
    release?.resume()
    await settle()
    XCTAssertEqual(held.loadedURLs, [URL(string: "https://example.org/")!])
    XCTAssertEqual(value(webKit, "sid"), "v", "its cookies first")
    XCTAssertFalse(tab.liveState.loadState.isLoading, "then it loads and ends")
  }

  /// A copy that never ends (a store that doesn't answer) holds a page's load at most `loadWait`: then it loads as
  /// things are.
  func testACopyThatNeverEndsHoldsTheLoadOnlyAWhile() async {
    _ = await chromium.importCookies([cookie(".example.org", "sid")], profile: .shared)
    let tab = await openTab("https://example.org/")
    runtime.webKitRouting.follow.loadWait = .milliseconds(1)
    page(tab).getAllCookiesReply = { await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }; return "" }
    runtime.webKitRouting.tryIn(tab, .webkit)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(page(tab).loadedURLs, [URL(string: "https://example.org/")!], "it loaded without waiting longer")
    XCTAssertFalse(tab.liveState.loadState.isLoading)
  }

  /// A WebKit load waits only while something goes into WebKit's store for it: a site with nothing in Chromium loads
  /// while WebKit's store is still being read, and its join ends after; one with a cookie in Chromium waits for WebKit's
  /// read and the copy.
  func testAWebKitLoadWaitsOnlyForWhatGoesIntoWebKit() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let live = await openTab("https://example.com/")
    _ = await chromium.importCookies([cookie(".example.org", "sid")], profile: .shared)
    page(live).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    let read = LoadGate()
    webKit.allCookiesHold = { await read.wait() }
    final class Done { var value = false }
    func load(_ url: String) -> (Task<Void, Never>, Done) {
      let done = Done()
      let task = Task { @MainActor [page = page(live)] in
        await follow.ready(for: URL(string: url)!, profile: .shared, in: .webkit, source: page)
        done.value = true
      }
      return (task, done)
    }
    let (empty, emptyDone) = load("https://example.net/")
    await empty.value
    XCTAssertTrue(emptyDone.value, "nothing of example.net in Chromium: it loads while WebKit's store is read")
    XCTAssertFalse(follow.isJoined(site: "example.net", profile: .shared), "its join ends after")
    let (copy, copyDone) = load("https://example.org/")
    for _ in 0..<20 { await Task.yield() }
    await drainMainQueue()
    XCTAssertFalse(copyDone.value, "example.org's cookie goes into WebKit first")
    XCTAssertNil(value(webKit, "sid"))
    read.open()
    await copy.value
    XCTAssertEqual(value(webKit, "sid"), "v", "in WebKit's store when the load goes")
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    await settle()
    XCTAssertTrue(follow.isJoined(site: "example.net", profile: .shared), "and example.net's join ended")
  }

  /// A new WebKit page starts at once, while its site's check runs: only its first request waits (at WebKit's policy
  /// answer), and the cookie copied from Chromium is in the page's store when that request goes.
  func testANewWebKitPageStartsAtOnceAndItsFirstRequestCarriesTheCopiedCookie() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    let live = await openTab("https://example.com/")
    page(live).devToolsAnswers["Network.getAllCookies"] = devToolsCookies
    _ = routing.webKitEngine()
    let read = LoadGate()
    webKit.allCookiesHold = { await read.wait() }
    let tab = openTabImmediately("https://www.netflix.com/watch/1")
    for _ in 0..<20 { await Task.yield() }
    await drainMainQueue()
    XCTAssertEqual(page(tab).heldRequests, 1, "the page started; its request waits for the check")
    XCTAssertTrue(page(tab).loadedURLs.isEmpty)
    read.open()
    await settle()
    XCTAssertEqual(page(tab).loadedURLs, [URL(string: "https://www.netflix.com/watch/1")!])
    XCTAssertEqual(page(tab).cookieNamesAtRequests, [["NetflixId"]], "the first request carried the copied cookie")
    XCTAssertNil(runtime.heldLoads[tab.id], "the tab reads as the page says once its request went")
    XCTAssertFalse(tab.liveState.loadState.isLoading, "and its load's end isn't missed")
    XCTAssertEqual(webKit.importCookiesCalls, 1, "the page and its request shared one check")
  }

  /// WebKit's read before a join's write is the check's last wait: the write follows it with no second read. When the
  /// check waited on Chromium after it, WebKit is read again first, and a cookie a page set there meanwhile stays.
  func testAJoinReadsWebKitAgainOnlyWhenItWaitedSinceItsRead() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let plain = { (domain: String, value: String) in
      CookieRecord(domain: domain, name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax, expiresDate: nil, partitionKey: nil)
    }
    _ = await chromium.importCookies([plain(".example.org", "v"), plain(".example.net", "chromium")], profile: .shared)
    let webKitLast = LoadGate()
    webKit.allCookiesHold = { await webKitLast.wait() }
    var reads = webKit.allCookiesReads
    let first = Task { await follow.ready(for: URL(string: "https://example.org/a")!, profile: .shared, in: .webkit) }
    for _ in 0..<20 { await Task.yield() }
    webKitLast.open()
    await first.value
    webKit.allCookiesHold = nil
    XCTAssertEqual(value(webKit, "sid"), "v")
    XCTAssertEqual(webKit.allCookiesReads - reads, 2, "the check's read and the marks' read: none between them")

    let chromiumLast = LoadGate()
    chromium.allCookiesHold = { await chromiumLast.wait() }
    reads = webKit.allCookiesReads
    webKit.cookieSetAfterRead = { n in n == reads + 1 ? plain(".example.net", "webkit") : nil }
    let second = Task { await follow.ready(for: URL(string: "https://example.net/")!, profile: .shared, in: .webkit) }
    for _ in 0..<20 { await Task.yield() }
    chromiumLast.open()
    await second.value
    XCTAssertEqual(webKit.cookieStores[.shared]?.values.first { $0.domain == ".example.net" }?.value, "webkit",
                   "the page's cookie, set after WebKit's read, stays")
  }

  /// Cookies Dew writes straight into Chromium's store (another Mac's set, by sync) reach the site's next WebKit page, as a
  /// Chromium page's sign-in does.
  func testCookiesWrittenIntoChromiumOutsideAPageReachTheSitesNextWebKitPage() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("old")], profile: .shared)
    await follow.ready(for: URL(string: "https://example.org/a")!, profile: .shared, in: .webkit)
    XCTAssertEqual(value(webKit, "sid"), "old")
    _ = await routing.importCookies([sid("new")], profile: .shared, in: .chromium)
    let next = URL(string: "https://example.org/b")!
    XCTAssertTrue(follow.needsWork(for: next, profile: .shared, in: .webkit), "the site's next WebKit load checks it")
    await follow.ready(for: next, profile: .shared, in: .webkit)
    XCTAssertEqual(value(webKit, "sid"), "new")
    // A Chromium page that isn't a tab (Dew's own Google sign-in window) tells of its loads the same way.
    _ = await chromium.importCookies([sid("signed-in")], profile: .shared)
    XCTAssertFalse(follow.needsWork(for: next, profile: .shared, in: .webkit))
    follow.documentCommitted(URL(string: "https://accounts.example.org/")!, profile: .shared, engine: .chromium)
    XCTAssertTrue(follow.needsWork(for: next, profile: .shared, in: .webkit))
    await follow.ready(for: next, profile: .shared, in: .webkit)
    XCTAssertEqual(value(webKit, "sid"), "signed-in")
    // Written straight into WebKit's store (sync, for a site that opens there): the site's next Chromium page gets it.
    follow.documentCommitted(next, profile: .shared, engine: .chromium)
    XCTAssertFalse(follow.needsWork(for: next, profile: .shared, in: .chromium))
    _ = await routing.importCookies([sid("synced")], profile: .shared, in: .webkit)
    XCTAssertTrue(follow.needsWork(for: next, profile: .shared, in: .chromium))
    await follow.ready(for: next, profile: .shared, in: .chromium)
    XCTAssertEqual(value(chromium, "sid"), "synced")
  }

  /// A WebKit page's sign-in that comes with no load (a script, a request, a pop-up) reaches the site's next Chromium
  /// page: WebKit's report marks the site while its page is open (it counts once that page closes too), and with no report
  /// (macOS 26 makes none) a Chromium load checks while a WebKit page of the site is open.
  func testAWebKitPagesSignInWithoutALoadReachesTheSitesNextChromiumPage() async {
    let follow = runtime.webKitRouting.follow
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("v")], profile: .shared)
    let url = URL(string: "https://example.org/a")!
    var webKitPage = await openTab("https://example.org/")
    XCTAssertEqual(runtime.browser(for: webKitPage)?.pageEngine, .webkit)
    XCTAssertEqual(value(webKit, "sid"), "v")
    // A Chromium page of the site loads while the WebKit one stays open.
    await follow.ready(for: url, profile: .shared, in: .chromium)
    follow.documentCommitted(url, profile: .shared, engine: .chromium)
    // The WebKit page signs in by script; WebKit reports it (macOS 27), and the page closes.
    _ = await webKit.importCookies([sid("signed-in")], profile: .shared)
    await settle()
    runtime.unload(webKitPage)
    XCTAssertTrue(follow.needsWork(for: url, profile: .shared, in: .chromium), "the report marked the site")
    await follow.ready(for: url, profile: .shared, in: .chromium)
    follow.documentCommitted(url, profile: .shared, engine: .chromium)
    XCTAssertEqual(value(chromium, "sid"), "signed-in")
    // Unreported (macOS 26), while the WebKit page is open.
    webKitPage = await openTab("https://example.org/")
    await follow.ready(for: url, profile: .shared, in: .chromium)
    follow.documentCommitted(url, profile: .shared, engine: .chromium)
    webKit.pageSetCookieUnreported(sid("signed-out"), profile: .shared)
    XCTAssertTrue(follow.needsWork(for: url, profile: .shared, in: .chromium), "a WebKit page of the site is open")
    await follow.ready(for: url, profile: .shared, in: .chromium)
    XCTAssertEqual(value(chromium, "sid"), "signed-out")
    runtime.unload(webKitPage)
  }

  /// A WebKit cookie a page sets after the check's first read of WebKit (another page's sign-in) isn't taken into the
  /// mark, whether it lands right after the follow's write there or before the write's own read (the periodic or sync
  /// check, Chromium's read the slower): the site's next check sees it and takes it to Chromium, so a later copy from
  /// Chromium keeps it.
  func testACookieSetRightAfterTheFollowsWriteIsntTakenAsLevel() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    let plain = { (name: String, value: String) in
      CookieRecord(domain: ".example.org", name: name, path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(86_400), partitionKey: nil)
    }
    _ = await chromium.importCookies([plain("sid", "v")], profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    _ = await chromium.importCookies([plain("pref", "1")], profile: .shared)
    follow.documentCommitted(url, profile: .shared, engine: .chromium)
    webKit.cookieSetAfterImport = { _ in plain("auth", "webkit") }
    await follow.ready(for: url, profile: .shared, in: .webkit)
    webKit.cookieSetAfterImport = nil
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    XCTAssertEqual(value(webKit, "pref"), "1")
    // A Chromium page of the site loads, then changes a cookie; the site's next WebKit load copies that.
    await follow.ready(for: url, profile: .shared, in: .chromium)
    XCTAssertEqual(value(chromium, "auth"), "webkit", "the WebKit sign-in went to Chromium")
    _ = await chromium.importCookies([plain("pref", "2")], profile: .shared)
    follow.documentCommitted(url, profile: .shared, engine: .chromium)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    XCTAssertEqual(value(webKit, "pref"), "2")
    XCTAssertEqual(value(webKit, "auth"), "webkit", "and it isn't deleted")

    // Another Mac's change of the site, written into Chromium by sync; the periodic check: WebKit's read ends first, and
    // another WebKit page of the site signs in right after it, before the write's own read of WebKit.
    _ = await routing.importCookies([plain("pref", "3")], profile: .shared, in: .chromium)
    let reads = webKit.allCookiesReads
    webKit.cookieSetAfterRead = { n in n == reads + 1 ? plain("auth2", "webkit") : nil }
    let chromiumLast = LoadGate()
    chromium.allCookiesHold = { await chromiumLast.wait() }
    let checking = Task { await follow.checkAll() }
    for _ in 0..<50 { await Task.yield() }
    chromiumLast.open()
    await checking.value
    chromium.allCookiesHold = nil
    webKit.cookieSetAfterRead = nil
    XCTAssertEqual(value(webKit, "pref"), "3", "the check copied Chromium's change")
    XCTAssertEqual(value(webKit, "auth2"), "webkit")
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await follow.ready(for: url, profile: .shared, in: .chromium)
    XCTAssertEqual(value(chromium, "auth2"), "webkit", "the sign-in after the check's first read went to Chromium")
  }

  /// Another write into Chromium (sync's) that lands while the follow's own write there is under way still marks its
  /// sites: the follow's writes don't go through the outside writes' note.
  func testAnOutsideChromiumWriteDuringTheFollowsOwnWriteIsStillNoted() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let org = URL(string: "https://example.org/")!, net = URL(string: "https://example.net/")!
    let plain = { (domain: String, value: String) in
      CookieRecord(domain: domain, name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(86_400), partitionKey: nil)
    }
    _ = await chromium.importCookies([plain(".example.org", "v"), plain(".example.net", "v")], profile: .shared)
    await follow.ready(for: org, profile: .shared, in: .webkit)
    await follow.ready(for: net, profile: .shared, in: .webkit)
    follow.documentCommitted(org, profile: .shared, engine: .webkit)
    follow.documentCommitted(net, profile: .shared, engine: .webkit)
    XCTAssertFalse(follow.needsWork(for: net, profile: .shared, in: .webkit))
    _ = await webKit.importCookies([plain(".example.org", "webkit")], profile: .shared)
    var writes = 0
    let held = LoadGate()
    chromium.importCookiesHold = { writes += 1; if writes == 1 { await held.wait() } }
    let copying = Task { await follow.ready(for: org, profile: .shared, in: .chromium) }
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(writes, 1, "the follow's own Chromium write is under way")
    _ = await routing.importCookies([plain(".example.net", "other-mac")], profile: .shared, in: .chromium)
    held.open()
    await copying.value
    chromium.importCookiesHold = nil
    XCTAssertEqual(chromium.cookieStores[.shared]?.values.first { $0.domain == ".example.org" }?.value, "webkit")
    XCTAssertTrue(follow.needsWork(for: net, profile: .shared, in: .webkit), "example.net's next WebKit load checks it")
  }

  /// The warm-up stops with the follow (an account's profiles closing), and one whose account closed meanwhile reads
  /// nothing.
  func testTheWarmUpEndsWithItsAccount() async {
    let follow = runtime.webKitRouting.follow
    _ = await chromium.importCookies([cookie(".example.org", "sid")], profile: .shared)
    let live = await openTab("https://example.com/")
    page(live).devToolsAnswers["Network.getAllCookies"] = devTools(await chromium.allCookies(profile: .shared))
    _ = routing.webKitEngine()
    await follow.ready(for: URL(string: "https://example.org/")!, profile: .shared, in: .webkit, source: page(live))
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    follow.startOverAsANewRun()
    follow.warmUpDelay = .zero
    let reads = chromium.allCookiesReads
    // Stopped before it ran.
    routing.onWebKitMade?()
    XCTAssertTrue(follow.warmUpStarted)
    follow.stop()
    await settle()
    XCTAssertEqual(chromium.allCookiesReads, reads, "a stopped warm-up reads nothing")
    // Another account's profiles open before it runs.
    routing.onWebKitMade?()
    routing.openProfiles(ofAccount: "another")
    await settle()
    XCTAssertEqual(chromium.allCookiesReads, reads, "nor one whose account closed")
  }


  /// A new run's stand-in (`startOverAsANewRun`) reads the marks as a relaunch does: WebKit's session cookies, gone at
  /// quit, aren't a change of WebKit's, so Chromium keeps its own, it comes back into WebKit, and the check takes its mark.
  func testANewRunsStandInReadsTheMarksAsARelaunchDoes() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    _ = await chromium.importCookies([CookieRecord(domain: ".example.org", name: "sid", path: "/", value: "v", isSecure: false, sameSite: .lax,
                                                   expiresDate: nil, partitionKey: nil)], profile: .shared)
    await follow.ready(for: URL(string: "https://example.org/a")!, profile: .shared, in: .webkit)
    XCTAssertEqual(value(webKit, "sid"), "v")
    _ = await webKit.clearCookies(profile: .shared)
    follow.startOverAsANewRun()
    let before = follow.reports.count
    await follow.ready(for: URL(string: "https://example.org/b")!, profile: .shared, in: .webkit)
    XCTAssertEqual(value(chromium, "sid"), "v", "Chromium keeps its session cookie")
    XCTAssertEqual(value(webKit, "sid"), "v", "and it's back in WebKit")
    XCTAssertEqual(follow.reports.dropFirst(before).last?.marked, 1, "the check took its mark")
  }

  /// A join whose Secure cookies WebKit already has copies nothing into WebKit, so it needs no DevTools check: it joins
  /// with no Chromium page to read.
  func testAJoinWithNothingToCopyNeedsNoDevToolsCheck() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    _ = await chromium.importCookies([cookie(".example.org", "sid")], profile: .shared)
    _ = await webKit.importCookies([cookie(".example.org", "sid")], profile: .shared)
    await follow.ready(for: URL(string: "https://example.org/")!, profile: .shared, in: .webkit)
    await settle()
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
  }

  /// Private pages never join, and a Chromium page of a site that never opened in WebKit waits for nothing.
  func testPrivatePagesAndChromiumOnlySitesWaitForNothing() async {
    let follow = runtime.webKitRouting.follow
    let url = URL(string: "https://example.org/")!
    XCTAssertFalse(follow.needsWork(for: url, profile: .incognito(id: "p"), in: .webkit))
    XCTAssertTrue(follow.needsWork(for: url, profile: .shared, in: .webkit))
    _ = routing.webKitEngine()
    XCTAssertFalse(follow.needsWork(for: url, profile: .shared, in: .chromium), "never in WebKit: Chromium's alone")
    // Once a site joined, a Chromium page of another site still waits for nothing; one of the joined site may.
    let tab = await openTab("https://example.com/")
    page(tab).devToolsAnswers["Network.getAllCookies"] = #"{"cookies":[]}"#
    await follow.ready(for: url, profile: .shared, in: .webkit, source: page(tab))
    // Nothing of example.org in Chromium: its load went before its join ended.
    await settle()
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    XCTAssertFalse(follow.needsWork(for: URL(string: "https://example.net/")!, profile: .shared, in: .chromium), "another site")
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    XCTAssertTrue(follow.needsWork(for: url, profile: .shared, in: .chromium), "the joined site, last loaded in WebKit")
  }

  /// Two pages entering a site at once share one join: one import into WebKit's store, then both load. A join whose
  /// pages have no DevTools answer copies nothing and loads anyway; the next load tries again.
  func testTwoFirstEntriesShareOneJoin() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    let live = await openTab("https://example.com/")
    page(live).devToolsAnswers["Network.getAllCookies"] = devToolsCookies
    let urls = ["https://www.netflix.com/watch/1", "https://www.netflix.com/watch/2"].map { URL(string: $0)! }
    let tabs = urls.map { actions.createTab(in: ws, url: $0, switchToTab: true)! }
    for tab in tabs { runtime.ensureBrowser(for: tab) }
    await settle()
    XCTAssertEqual(webKit.importCookiesCalls, 1)
    XCTAssertEqual(webKit.cookieStores[.shared].map { Set($0.values.map(\.name)) }, ["NetflixId"])
    XCTAssertEqual(tabs.map { page($0).loadedURLs }, urls.map { [$0] })

    page(live).devToolsAnswers = [:]
    _ = await chromium.importCookies([cookie(".hulu.com", "hulu_session")], profile: .shared)
    let loaded = expectation(description: "Hulu loaded")
    runtime.onDocumentLoaded = { _ in loaded.fulfill() }
    defer { runtime.onDocumentLoaded = nil }
    let hulu = openTabImmediately("https://www.hulu.com/watch/1")
    await fulfillment(of: [loaded], timeout: 5)  // after the hidden page's tries (1 ms apart)
    XCTAssertEqual(page(hulu).loadedURLs, [URL(string: "https://www.hulu.com/watch/1")!], "loads without a check")
    XCTAssertNil(value(webKit, "hulu_session"), "nothing unchecked goes")
    XCTAssertFalse(runtime.webKitRouting.follow.isJoined(site: "hulu.com", profile: .shared), "tried again at the next load")
  }

  /// A cookie a WebKit page sets between the check's read and its writes (a sign-in there while the check waits on
  /// Chromium) isn't overwritten: the store is read again just before the writes, and the site keeps no mark until the
  /// next check (here the one the page's own request waits for).
  func testACookieAWebKitPageSetsDuringTheCopyIsntOverwritten() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId"), cookie(".netflix.com", "SecureNetflixId")], profile: .shared)
    let live = await openTab("https://example.com/")
    page(live).devToolsAnswers["Network.getAllCookies"] = #"{"cookies":[{"name":"NetflixId","domain":".netflix.com","path":"/","value":"v"},{"name":"SecureNetflixId","domain":".netflix.com","path":"/","value":"v"}]}"#
    _ = routing.webKitEngine()
    let reads = webKit.allCookiesReads
    webKit.cookieSetAfterRead = { [unowned self] n in
      n == reads + 1 ? self.cookie(".netflix.com", "SecureNetflixId", "webkit") : nil
    }
    let chromiumLast = LoadGate()
    chromium.allCookiesHold = { await chromiumLast.wait() }
    let opening = Task { await openTab("https://www.netflix.com/watch/1") }
    for _ in 0..<20 { await Task.yield() }
    chromiumLast.open()
    _ = await opening.value
    chromium.allCookiesHold = nil
    XCTAssertEqual(value(webKit, "SecureNetflixId"), "webkit", "the page's cookie stays")
    XCTAssertEqual(value(webKit, "NetflixId"), "v")
    // The raced check kept no mark: the site's next check joins it with the page's cookie.
    XCTAssertFalse(runtime.webKitRouting.follow.isJoined(site: "netflix.com", profile: .shared))
    await runtime.webKitRouting.follow.ready(for: URL(string: "https://www.netflix.com/watch/2")!, profile: .shared, in: .webkit)
    XCTAssertTrue(runtime.webKitRouting.follow.isJoined(site: "netflix.com", profile: .shared))
    XCTAssertEqual(value(chromium, "SecureNetflixId"), "webkit", "and took it to Chromium")
  }

  /// A WebKit store that loses its writes (macOS 15 and 26, before its first page, when nothing readies it): a join that
  /// copied nothing isn't taken as done, so the sign-in reaches WebKit by the site's next page at the latest.
  func testAJoinWhoseWritesWereLostIsntTakenAsDone() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    webKit.coldCookieStores[.shared] = .init(dropsWrites: true, readiedByEngine: false)
    let live = await openTab("https://example.com/")
    page(live).devToolsAnswers["Network.getAllCookies"] = devToolsCookies
    _ = await openTab("https://www.netflix.com/watch/1")
    _ = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(webKit.cookieStores[.shared].map { Set($0.values.map(\.name)) }, ["NetflixId"], "the sign-in reached WebKit")
  }

  /// A join whose cookies WebKit can't take (none written) is done: it doesn't run again on each of the site's pages.
  func testAJoinThatWroteNothingIsDone() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    webKit.rejectCookie = { _ in true }
    let live = await openTab("https://example.com/")
    page(live).devToolsAnswers["Network.getAllCookies"] = devToolsCookies
    _ = await openTab("https://www.netflix.com/watch/1")
    _ = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(webKit.importCookiesCalls, 1, "one join, not one per page")
  }

    /// A copy begun for one account writes nothing once another account's profiles opened.
  func testTheCopyStaysWithItsAccount() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    let live = await openTab("https://example.com/")
    page(live).devToolsAnswers["Network.getAllCookies"] = devToolsCookies
    let tab = actions.createTab(in: ws, url: URL(string: "https://www.netflix.com/watch/1")!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    routing.openProfiles(ofAccount: "other")
    await settle()
    XCTAssertNil(webKit.cookieStores[.shared], "nothing of the first account's in the store")
    XCTAssertEqual(page(tab).loadedURLs, [], "its load dropped")
    XCTAssertFalse(tab.liveState.loadState.isLoading, "and the tab doesn't read as loading for ever")
  }

  // MARK: Data reaches both engines

  func testCookieClearingReachesBothEnginesAndOnlyTheSelectedProfile() async {
    let named = ProfileKind.isolated(id: "cookie-clear")
    let marker = cookie("fixture.example", "marker")
    for engine in [chromium!, webKit!] {
      _ = await engine.importCookies([marker], profile: .shared)
      _ = await engine.importCookies([marker], profile: named)
    }
    let first = await routing.clearCookies(profile: .shared)
    XCTAssertTrue(first)
    XCTAssertEqual(webKitMade, 0, "a cookie clear doesn't create a WebKit engine that never had stores")
    _ = routing.webKitEngine()
    let second = await routing.clearCookies(profile: named)
    XCTAssertTrue(second)
    let chromiumCookies = await chromium.allCookies(profile: named)
    let webKitCookies = await webKit.allCookies(profile: named)
    let sharedCookies = await webKit.allCookies(profile: .shared)
    XCTAssertTrue(chromiumCookies.isEmpty && webKitCookies.isEmpty)
    XCTAssertEqual(sharedCookies, [marker], "the other WebKit profile kept its cookies")
    XCTAssertTrue(chromium.clearedProfiles.isEmpty && webKit.clearedProfiles.isEmpty, "cookie clearing doesn't request a full website-data clear")
  }

  /// Live sync reads and writes each engine's own cookies (`LiveCookies`): WebKit's only once the engine is made in the
  /// run, never made to be read (none where no WebKit store was ever made, not known in a later run before its first
  /// page), and a write to one never reaches the other.
  func testLiveSyncReadsAndWritesEachEnginesOwnCookies() async {
    _ = await chromium.importCookies([cookie("a.example", "c")], profile: .shared)
    let unused = await routing.allCookies(profile: .shared, in: .webkit)
    XCTAssertEqual(unused, [], "no WebKit store ever: none")
    XCTAssertEqual(webKitMade, 0)
    let stored = await routing.importCookies([cookie("b.example", "w")], profile: .shared, in: .webkit)
    XCTAssertEqual(stored, 1)
    let webKitRead = await routing.allCookies(profile: .shared, in: .webkit)
    let chromiumRead = await routing.allCookies(profile: .shared, in: .chromium)
    XCTAssertEqual(webKitRead?.map(\.name), ["w"])
    XCTAssertEqual(chromiumRead?.map(\.name), ["c"], "a WebKit write never reaches Chromium")

    let later = RoutingEngine(primary: chromium, defaults: defaults) { [unowned self] in
      self.webKitMade += 1
      return MockBrowserEngine(loadDuration: .zero)
    }
    let made = webKitMade
    let notOpen = await later.allCookies(profile: .shared, in: .webkit)
    XCTAssertNil(notOpen, "a later run before its first WebKit page: not read")
    XCTAssertEqual(webKitMade, made, "nothing is made to read it")
  }

  func testDataClearingReachesBothEngines() async {
    let none = await routing.websiteDataInventory(profile: .shared)
    XCTAssertTrue(none.records.isEmpty)
    let first = await routing.clearWebsiteData(profile: .shared)
    XCTAssertEqual(first, .cleared)
    XCTAssertEqual(webKitMade, 0, "no WebKit store ever: nothing of WebKit is made to clear")
    _ = routing.webKitEngine()
    let second = await routing.clearWebsiteData(profile: .shared)
    XCTAssertEqual(second, .cleared)
    XCTAssertEqual(chromium.clearedProfiles, [.shared, .shared])
    XCTAssertEqual(webKit.clearedProfiles, [.shared])
    let selected = await routing.deleteWebsiteData(sites: ["netflix.com"], profile: .shared)
    XCTAssertEqual(selected, .cleared)
    XCTAssertEqual(webKit.deletedWebsiteData.map { $0.sites }, [["netflix.com"]])
    // Preferences › Websites › Data lists the WebKit store's sites too.
    _ = await webKit.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    let listed = await routing.websiteDataInventory(profile: .shared)
    XCTAssertEqual(listed.records, [WebsiteDataRecord(domain: "netflix.com", kinds: ["Cookies"])])
    XCTAssertFalse(listed.includesSiteStorage, "WebKit rows don't hide Chromium's fallback limitation")
    // Another run: the stores are there, so clearing makes the WebKit engine to reach them.
    let later = RoutingEngine(primary: MockBrowserEngine(loadDuration: .zero), defaults: defaults) { [unowned self] in
      self.webKitMade += 1
      return MockBrowserEngine(loadDuration: .zero)
    }
    let made = webKitMade
    _ = await later.clearWebsiteData(profile: .shared)
    XCTAssertEqual(webKitMade, made + 1)
  }

  func testWebsiteDataResultsKeepIncompleteCoverageFromEitherEngine() {
    let rows: [(WebsiteDataClearResult, WebsiteDataClearResult?, WebsiteDataClearResult)] = [
      (.cleared, nil, .cleared), (.partial, nil, .partial), (.failed, nil, .failed),
      (.cleared, .cleared, .cleared), (.partial, .cleared, .partial), (.cleared, .partial, .partial),
      (.partial, .partial, .partial), (.failed, .cleared, .failed), (.cleared, .failed, .failed),
      (.partial, .failed, .failed), (.failed, .partial, .failed), (.failed, .failed, .failed),
    ]
    for (primary, webKit, expected) in rows {
      XCTAssertEqual(primary.combining(webKit), expected)
    }
  }

  func testAClearDoesNotReachTheNextAccountsWebKitStore() async {
    _ = routing.webKitEngine()
    let marker = cookie("fixture.example", "marker")
    for operation in ["cookies", "all", "site"] {
      _ = await webKit.importCookies([marker], profile: .shared)
      chromium.didClearData = { [unowned self] in self.routing.openProfiles(ofAccount: operation) }
      let success: Bool
      switch operation {
      case "cookies": success = await routing.clearCookies(profile: .shared)
      case "all": success = await routing.clearWebsiteData(profile: .shared).cookiesCleared
      default: success = await routing.deleteWebsiteData(sites: ["fixture.example"], profile: .shared).cookiesCleared
      }
      XCTAssertFalse(success, operation)
      let kept = await webKit.allCookies(profile: .shared)
      XCTAssertEqual(kept, [marker], "\(operation): the old account's completion cannot clear the next account's store")
    }
  }

  func testPrivatePagesGetTheirOwnContextInWebKit() async {
    let priv = Workspace(title: "P")
    priv.isPrivate = true
    library.addToWorkspaces(priv)
    let tab = actions.createTab(in: priv, url: URL(string: "https://www.netflix.com/watch/1")!, switchToTab: false)!
    runtime.ensureBrowser(for: tab)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertTrue(page(tab).profile.isIncognito, "the WebKit engine is asked for the private context (a non-persistent store)")
  }
}
