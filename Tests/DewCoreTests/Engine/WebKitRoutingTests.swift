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
    defaults = try XCTUnwrap(UserDefaults(suiteName: TestDefaults.name("webkit-routing-")))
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
  }

  /// Waits for the follow's checks under way and runs what's queued, until no check is under way, no load is held and no
  /// page's request waits on the follow: it counts no time, so a busy Mac can't outlast it. Not the warm-up
  /// (`settleFollow`), and not while the test holds a check: it would wait for it (`drainWork` then).
  private func settle(file: StaticString = #filePath, line: UInt = #line) async {
    let follow = runtime.webKitRouting.follow
    for _ in 0..<100 {
      await drainWork()
      for check in follow.workUnderWay.checks { await check.value }
      await drainWork()
      let requestsHeld = [chromium, webKit].contains { $0.browsers.values.contains { $0.heldRequests > 0 } }
      if follow.workUnderWay.checks.isEmpty, runtime.heldLoads.isEmpty, !requestsHeld { return }
    }
    XCTFail("the follow's work didn't settle", file: file, line: line)
  }

  /// Waits for the follow's work: each check under way and the warm-up, then what it let go (a held load's page), with
  /// no real time. Only with nothing held by the test: a check waiting on a store the test holds would hold this too
  /// (`drainWork` then).
  private func settleFollow(file: StaticString = #filePath, line: UInt = #line) async {
    let follow = runtime.webKitRouting.follow
    for _ in 0..<100 {
      await drainWork()
      let work = follow.workUnderWay
      for check in work.checks { await check.value }
      await work.warmUp?.value
      await drainWork()
      if follow.workUnderWay.checks.isEmpty, runtime.heldLoads.isEmpty { return }
    }
    XCTFail("the follow's work didn't settle", file: file, line: line)
  }

  /// Runs what's queued on the main actor and the main queue (a store's change report, a released page's load): no
  /// waiting, and a check waiting on a store the test holds stays where it is.
  private func drainWork() async {
    for _ in 0..<10 { await Task.yield() }
    await drainMainQueue()
    for _ in 0..<10 { await Task.yield() }
  }

  /// Runs what's queued until `done` holds, with no real time (for a check that never ends: its load goes past it).
  private func drainUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) async {
    for _ in 0..<100 where !done() { await drainWork() }
    XCTAssertTrue(done(), what, file: file, line: line)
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
    XCTAssertEqual(webKitMade, 0, "off: a failure's bar makes no WebKit (its bar: testOffStillWatchesAndTheBarOffersWebKit)")
    // Its popups are watched as when on (a page tried in WebKit keeps its sign-in popup with it), but nothing moves.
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
    XCTAssertTrue(host.shown.count == 1 && host.shown.first === popup, "the popup stays where it is")
    XCTAssertEqual(popup.pageEngine, .chromium)
    XCTAssertEqual(webKitMade, 0, "off: WebKit is never made")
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

  /// A window an extension's popup or side panel opens to an address WebKit opens is a page of its own, sized or not, as
  /// a child would keep its opener's Chromium. A sign-in page stays in Chromium, so the extension keeps that window.
  func testAnExtensionsWindowToAWebKitAddressIsNotItsOwn() async {
    runtime.webKitRouting.webKitPagesEverywhere = true
    let over = page(await openTab("https://example.com/"))
    let popup = MockBrowserHandle(config: BrowserConfig(initialURL: nil, profile: over.profile), engine: chromium)
    let google = "https://accounts.google.com/o/oauth2/v2/auth?client_id=1&redirect_uri=https://app.example.com/done&response_type=code"
    let apple = "https://appleid.apple.com/auth/authorize?client_id=1&redirect_uri=https://app.example.com/done&response_type=code"
    let rows: [(String, String, DefaultEngineChoice, Bool)] = [
      ("protected video", "https://www.netflix.com/watch/1", .chromiumWithProtectedVideoInWebKit, false),
      ("any other site", "https://example.org/", .chromiumWithProtectedVideoInWebKit, true),
      ("WebKit for everything", "https://example.org/", .webkit, false),
      ("Google's sign-in, WebKit for everything", google, .webkit, true),
      ("Apple's sign-in, WebKit for everything", apple, .webkit, true),
      ("a site's own start of a sign-in, WebKit for everything", "https://app.example.com/auth/google", .webkit, true),
      ("the extension's own page, WebKit for everything", "chrome-extension://abc/unlock.html", .webkit, true),
      ("a sign-in no rule knows, WebKit for everything", "https://app.example.com/connect", .webkit, false),
    ]
    for (name, url, choice, kept) in rows {
      runtime.webKitRouting.setDefaultChoice(choice)
      for (size, disposition) in [("sized", OpenDisposition.newPopup), ("no size", .newForegroundTab)] {
        XCTAssertEqual(runtime.keepsWindow(openedBy: popup, over: over, url: URL(string: url), disposition: disposition), kept, "\(name), \(size)")
      }
    }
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
    // A window an extension opens with the switch off is a child too: once it's on, it still keeps its opener's engine.
    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.webKitRouting.settingChanged()
    let beforeWindow = Set(ws.tabs.map(\.id))
    let window = chromium.makeChild(of: page(tab), url: URL(string: "https://example.org/")!)
    runtime.extensionPageOpened(window, disposition: .newForegroundTab, features: PopupFeatures())
    runtime.preferences.playProtectedVideoWithWebKit = true
    runtime.webKitRouting.settingChanged()
    window.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/3")!, userGesture: true, isRedirect: false)
    await settle()
    let opened = ws.tabs.first { !beforeWindow.contains($0.id) }
    XCTAssertNotNil(opened, "the extension's window became a page")
    XCTAssertEqual(opened.flatMap { runtime.browser(for: $0) }?.pageEngine, .chromium, "opened with the switch off: still a child")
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
    // Closed with its workspace, it's back in the same engine.
    let source = try XCTUnwrap(runtime.popupSource(of: peek))
    runtime.noteClosedPeek(of: source)
    runtime.closePopup(peek)
    runtime.bringBackClosedPeek(over: source)
    XCTAssertEqual(runtime.livePeek(of: source)?.pageEngine, .webkit, "brought back: WebKit")
    // Closed first: a page has one Peek at a time (`TabRuntime.livePeek`).
    runtime.closePopup(try XCTUnwrap(runtime.livePeek(of: source)))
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

    // A site that only looks like a well-known one: the engine's tip is the page's hint (its live state) and a pop-up's
    // (over its card), and the hint's answers are the engine's, for the page that has one.
    let tip = SafetyTip(url: URL(string: "https://goolge.com/")!, suggestedURL: URL(string: "https://google.com/")!)
    p.simulateSafetyTip(tip)
    XCTAssertEqual(tab.liveState.safetyTip, tip, "the page's hint")
    popup.simulateSafetyTip(tip)
    XCTAssertEqual(runtime.popupCertificateWarning(for: popup)?.safetyTip, tip, "a pop-up's, over its card")
    runtime.answerSafetyTip(tab, leave: false)
    XCTAssertEqual(p.safetyTipAnswers, ["stay"])
    XCTAssertNil(tab.liveState.safetyTip, "answered: gone")
    XCTAssertEqual(popup.safetyTipAnswers, [], "the pop-up's is its own")
    popup.simulateSafetyTip(nil)
    XCTAssertNil(runtime.popupCertificateWarning(for: popup)?.safetyTip, "left the site: gone")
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
    XCTAssertNotNil(runtime.errorCard(shownBy: p), "stopped before a page committed: the card stays")
    p.goBack()
    XCTAssertNil(runtime.errorCard(shownBy: p), "Back over it: the page before it committed")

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

  /// The bar's Open in: the Mac's default browser, any one (by its short name when listed), else Safari: when the default
  /// is Dew (any build) or can't be found.
  func testTheBarOpensInTheDefaultBrowserOrSafari() {
    let names = ["com.kagi.kagimacOS": "Orion", "org.chromium.Chromium": "Chromium"]
    let rows: [(name: String, default: String?, expected: String)] = [
      ("default Brave", "com.brave.Browser", "Brave"),
      ("default Edge: its short name", "com.microsoft.edgemac", "Edge"),
      ("default Safari", "com.apple.Safari", "Safari"),
      ("an unlisted default, by its own name", "com.kagi.kagimacOS", "Orion"),
      ("the default's id in another case", "com.google.chrome", "Chrome"),
      ("default Dew", "com.dewbrowser.macos", "Safari"),
      ("default a Dew dev copy", "com.dewbrowser.macos.dev", "Safari"),
      ("no default", nil, "Safari"),
      ("a default with no name", "com.example.gone", "Safari"),
    ]
    for row in rows {
      XCTAssertEqual(WebKitRouting.outsideBrowser(default: row.default, name: { names[$0] }).name, row.expected, row.name)
    }
  }

  /// The bar's first button, before Open in: Report once both engines failed (over an engine to try), else the engine the
  /// funnel offers, else none.
  func testTheBarsFirstButton() {
    let rows: [(name: String, offer: ProtectedVideoFunnel.BarOffer, report: String?, expected: ProtectedVideoBar.FirstButton?)] = [
      ("Chromium failed", .init(tryWebKit: true), nil, .tryIn(.webkit)),
      ("WebKit failed, the page stays", .init(tryChromium: true), nil, .tryIn(.chromium)),
      ("both failed", .init(report: true), "words", .report),
      ("nothing to try", .init(), nil, nil),
    ]
    for row in rows {
      let bar = ProtectedVideoBar(offer: row.offer, outsideBrowser: WebKitRouting.safari, serial: 1, reportText: row.report)
      XCTAssertEqual(bar.firstButton, row.expected, row.name)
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
    // Chromium fails too: back in WebKit, where the visit started, and the bar offers Report with what failed where.
    report(tab, chromiumFails)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "both failed: back where the visit started")
    let bar = tab.liveState.protectedVideoBar
    XCTAssertEqual(bar?.reason, .bothFailed)
    XCTAssertEqual(bar?.offer, .init(report: true), "tried in both: no Try, Report")
    XCTAssertEqual(bar?.outsideBrowser.name, "Safari", "Open in the default browser")
    XCTAssertEqual(bar?.firstButton, .report, "Report, the only other button")
    XCTAssertEqual(bar?.reportText, "Protected video on netflix.com doesn't play in Dew. Chromium: key request refused. WebKit: playback error.",
                   "the site and the kinds, nothing else")
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/1b")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "the visit stays where it went back to")
    // The next visit to the site goes to Chromium (until Dew updates).
    let next = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(page(next).pageEngine, .chromium)
    XCTAssertTrue(runtime.webKitRouting.openOutside(tab, bundleID: WebKitRouting.safariBundleID))
    XCTAssertEqual(opened.map(\.1), [WebKitRouting.safariBundleID])
    XCTAssertEqual(opened.first?.0, URL(string: "https://www.netflix.com/watch/1b")!)
    XCTAssertNil(tab.liveState.protectedVideoBar)
  }

  /// A license request no update answered (`licenseUnanswered`: a license server's refusal a player turns into its own
  /// error) on a Chromium page: the bar, as a stall's.
  func testAnUnansweredLicenseShowsTheBar() async {
    let unanswered = #"{"kind":"license-unanswered","keySystem":"com.widevine.alpha","waitedMs":15050,"everUsable":false,"trusted":true}"#
    let answered = #"{"kind":"license-answered","keySystem":"com.widevine.alpha","trusted":true}"#
    let tab = await openTab("https://example.com/video/1")
    report(tab, unanswered)
    XCTAssertEqual(tab.liveState.protectedVideoBar?.reason, .stalled)
    XCTAssertEqual(tab.liveState.protectedVideoBar?.offer, .init(tryWebKit: true))
    // The license came after all (the person pressed play on a player that asks only then): the bar goes.
    report(tab, answered)
    XCTAssertNil(tab.liveState.protectedVideoBar)

    // After WebKit failed on a listed site: both engines "failed", but an unanswered license never moves the page (it may
    // be a player waiting for play); the bar offers Report, and goes when the license comes.
    let listed = await openTab("https://www.netflix.com/watch/1")
    report(listed, webKitFails)
    await settle()
    let c = page(listed)
    XCTAssertEqual(c.pageEngine, .chromium)
    let left = URL(string: "https://www.netflix.com/watch/1")!
    XCTAssertEqual(runtime.webKitRouting.backEngine(for: listed, url: left, was: .webkit, browser: c), .chromium)
    report(listed, unanswered)
    await settle()
    XCTAssertTrue(page(listed) === c, "no move")
    XCTAssertEqual(listed.liveState.protectedVideoBar?.offer, .init(report: true))
    report(listed, answered)
    XCTAssertNil(listed.liveState.protectedVideoBar)
    XCTAssertEqual(runtime.webKitRouting.backEngine(for: listed, url: left, was: .webkit, browser: c), .chromium,
                   "the license came: Back doesn't pick the engine that failed")
    // Another failure's bar stays: only the unanswered license's goes with its answer, even when a license went
    // unanswered after that failure and then came.
    let refused = await openTab("https://example.com/video/2")
    report(refused, chromiumFails)
    report(refused, answered)
    XCTAssertNotNil(refused.liveState.protectedVideoBar)
    report(refused, unanswered)
    report(refused, answered)
    XCTAssertEqual(refused.liveState.protectedVideoBar?.reason, .failed, "the refused key request's bar stays")
    // An earlier page's failure doesn't keep the next page's license bar: that page's bar is the license wait's own.
    let lesson = await openTab("https://example.com/video/3")
    report(lesson, chromiumFails)
    XCTAssertEqual(lesson.liveState.protectedVideoBar?.reason, .failed)
    page(lesson).simulateNavigation(to: URL(string: "https://example.com/video/4")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertNil(lesson.liveState.protectedVideoBar, "the next page starts without the bar")
    report(lesson, unanswered)
    XCTAssertEqual(lesson.liveState.protectedVideoBar?.reason, .stalled)
    report(lesson, answered)
    XCTAssertNil(lesson.liveState.protectedVideoBar, "the next page's license came: its bar goes")
    // A stall's bar (no key came, like the license wait) goes when the license comes: a license server slower than 15 s.
    let slow = await openTab("https://example.com/video/5")
    report(slow, #"{"kind":"stall","stalledMs":15050,"advanced":false,"paused":false,"hidden":false,"keySystem":"com.widevine.alpha","trusted":true}"#)
    XCTAssertEqual(slow.liveState.protectedVideoBar?.reason, .stalled)
    report(slow, unanswered)
    report(slow, answered)
    XCTAssertNil(slow.liveState.protectedVideoBar, "the stall's bar goes with the license")
    // Both failed and put back where the visit started: the license coming there takes the Report bar away too.
    let back = await openTab("https://example.com/video/6")
    report(back, unanswered)
    runtime.webKitRouting.tryIn(back, .webkit)
    await settle()
    report(back, webKitFails)
    await settle()
    XCTAssertEqual(page(back).pageEngine, .chromium, "put back where the visit started")
    XCTAssertEqual(back.liveState.protectedVideoBar?.reason, .bothFailed)
    report(back, unanswered)
    report(back, answered)
    XCTAssertNil(back.liveState.protectedVideoBar, "the license came where the page was put back: the bar goes")
  }

  /// The switch off is only the automatic switch: Chromium's pages still watch, a failure shows the bar with Try in WebKit,
  /// which works and keeps the visit in WebKit; WebKit failing too undoes that Try: back in Chromium with Report (Dew
  /// still starts no switch by itself). A page with something typed stays with Report, and its next load on the site is
  /// Chromium's. The next site is Chromium's.
  func testOffStillWatchesAndTheBarOffersWebKit() async {
    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.webKitRouting.settingChanged()
    XCTAssertTrue(chromium.protectedPlaybackWatch, "off: still watched")
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .chromium, "off: nothing routes")
    report(tab, chromiumFails)
    XCTAssertEqual(tab.liveState.protectedVideoBar?.offer, .init(tryWebKit: true))
    runtime.webKitRouting.tryIn(tab, .webkit)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "Try in WebKit, the switch off")
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/2")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "the visit stays in WebKit")
    report(tab, webKitFails)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "both failed, off: back where the visit started")
    XCTAssertEqual(tab.liveState.protectedVideoBar?.reason, .bothFailed)
    XCTAssertEqual(tab.liveState.protectedVideoBar?.offer, .init(report: true))
    XCTAssertFalse(runtime.webKitRouting.failures.failed(site: "netflix.com", profile: .shared), "off: nothing saved")
    page(tab).simulateNavigation(to: URL(string: "https://example.com/")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "another site: Chromium's, as off")
    // Something typed: not loaded again, Report where it is; the Try's hold is over, so its next load on the site is
    // Chromium's.
    let typed = await openTab("https://www.netflix.com/watch/3")
    report(typed, chromiumFails)
    runtime.webKitRouting.tryIn(typed, .webkit)
    await settle()
    let k = page(typed)
    XCTAssertEqual(k.pageEngine, .webkit)
    k.simulateUserEdit()
    report(typed, webKitFails)
    await settle()
    XCTAssertTrue(page(typed) === k, "typed: it stays")
    XCTAssertEqual(typed.liveState.protectedVideoBar?.offer, .init(report: true))
    k.simulateNavigation(to: URL(string: "https://www.netflix.com/watch/4")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(typed).pageEngine, .chromium, "its next load on the site: Chromium's")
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
  /// WebKit; the bar's Try in WebKit holds against the site's saved failure; WebKit failing too goes back to Chromium,
  /// where the visit started; each document has its own bar.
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
    await settle()
    XCTAssertEqual(page(again).pageEngine, .chromium, "both failed: back where the visit started")
    XCTAssertEqual(again.liveState.protectedVideoBar?.offer, .init(report: true))
    page(again).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/4")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(again).pageEngine, .chromium)
    XCTAssertNil(again.liveState.protectedVideoBar, "the old document's bar went with it")
    report(again, chromiumFails)
    XCTAssertEqual(again.liveState.protectedVideoBar?.offer, .init(report: true), "a new document's failure shows its own")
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

  /// Lazy Search's spare page is made in the engine new pages default to: with WebKit for everything, a WebKit spare
  /// the next page takes; a page that routes to Chromium leaves it and gets a page of its own.
  func testTheSparePageIsInTheEngineNewPagesGoTo() async throws {
    TabRuntime.allowMockSpareForTesting = true
    defer { TabRuntime.allowMockSpareForTesting = false }
    runtime.webKitRouting.setDefaultChoice(.webkit)
    runtime.armSpareBrowser(for: .shared, preferredSize: CGSize(width: 800, height: 600), after: .zero)
    await settle()
    let spare = try XCTUnwrap(webKit.browsers.values.first, "a WebKit spare")
    XCTAssertEqual(spare.pageEngine, .webkit)
    let row = PagePreference(host: "example.com")
    row.engine = .chromium
    library.addPagePreference(row)
    // Only a page that opens in the spare's engine has it warm (the switch to it waits on its first draw then).
    let notYet = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://example.com/")!, switchToTab: false))
    XCTAssertFalse(runtime.hasWarmSpare(for: notYet), "a Chromium page: no warm spare")
    let fits = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://example.org/x")!, switchToTab: false))
    XCTAssertTrue(runtime.hasWarmSpare(for: fits), "a WebKit page: the spare")
    let chromiumPage = await openTab("https://example.com/")
    XCTAssertEqual(page(chromiumPage).pageEngine, .chromium)
    XCTAssertFalse(page(chromiumPage) === spare, "a Chromium page doesn't take the WebKit spare")
    let tab = await openTab("https://example.org/")
    XCTAssertTrue(page(tab) === spare, "the next WebKit page takes it")
    XCTAssertEqual(spare.loadedURLs.last, URL(string: "https://example.org/")!)

    // WebKit only for protected video: a Chromium spare.
    runtime.webKitRouting.setDefaultChoice(.chromiumWithProtectedVideoInWebKit)
    runtime.armSpareBrowser(for: .shared, preferredSize: CGSize(width: 800, height: 600), after: .zero)
    await settle()
    let made = chromium.browsers.count
    let next = await openTab("https://example.net/")
    XCTAssertEqual(page(next).pageEngine, .chromium)
    XCTAssertEqual(chromium.browsers.count, made, "it took the Chromium spare")
  }

  /// An extension sends a WebKit page to New Tab: a Chromium tab there, New Page over it, and Back returns to the page. A
  /// site that opens in WebKit, typed on a New Page an extension holds, still does.
  func testAWebKitPageSentToNewTabIsANewPageOverAChromiumTab() async throws {
    webKit.canDiscardPages = true
    webKit.webKitPagesCanBeFreed = true
    let netflix = URL(string: "https://www.netflix.com/watch/1")!
    let tab = await openTab(netflix.absoluteString)
    let left = page(tab)
    XCTAssertEqual(left.pageEngine, .webkit)
    runtime.openNewTab(in: tab)
    await settle()
    XCTAssertTrue(tab.isFreshNewPage && tab.liveState.keptForExtension)
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    XCTAssertNil(tab.title)
    XCTAssertTrue(runtime.canGoBack(tab))
    runtime.goBack(tab)
    await settle()
    XCTAssertTrue(page(tab) === left)
    XCTAssertEqual(tab.url, netflix)

    let fresh = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(runtime.openTab(behindNewPage: fresh)?.pageEngine, .chromium)
    runtime.navigate(fresh, to: netflix)
    await settle()
    XCTAssertEqual(page(fresh).pageEngine, .webkit)
    XCTAssertEqual(fresh.url, netflix)
    XCTAssertFalse(fresh.liveState.keptForExtension)
  }

  /// The page an engine switch left is frozen in place once it's off screen, not closed: Back from the new page's first
  /// entry brings it back with its whole history, Forward returns to the page Back left (frozen the same way), and a new
  /// entry at the end of the history closes what was ahead.
  func testBackAndForwardBringBackThePagesASwitchLeftWithTheirHistory() async throws {
    chromium.canDiscardPages = true
    webKit.canDiscardPages = true
    webKit.webKitPagesCanBeFreed = true
    let a = URL(string: "https://example.com/a")!, b = URL(string: "https://example.com/b")!
    let netflix = URL(string: "https://www.netflix.com/watch/1")!
    let tab = await openTab(a.absoluteString)
    let first = page(tab)
    first.simulateNavigation(to: b, userGesture: true, isRedirect: false)
    await settle()
    first.simulateNavigation(to: netflix, userGesture: true, isRedirect: false)
    await settle()
    let second = page(tab)
    XCTAssertEqual(second.pageEngine, .webkit)
    runtime.finishEngineSwitch(of: tab)  // the new page drew: the old one leaves the screen
    XCTAssertFalse(first.isClosed, "kept")
    XCTAssertTrue(first.state.isDiscarded, "frozen in place")
    XCTAssertTrue(first.ignoresMouseMoves, "shielded from the pointer while it was left")
    XCTAssertTrue(first.keptForBack, "kept for Back: no tab of its own meanwhile")
    XCTAssertEqual(runtime.frozenBack[tab.id]?.count, 1)
    XCTAssertTrue(runtime.canGoBack(tab))

    runtime.goBack(tab, toOpener: false)  // a mouse's Back button or a swipe reaches it too
    await settle()
    XCTAssertTrue(page(tab) === first, "the same page, back")
    XCTAssertFalse(first.state.isDiscarded)
    XCTAssertFalse(first.ignoresMouseMoves, "it takes the pointer again")
    XCTAssertFalse(first.keptForBack, "a tab again")
    XCTAssertEqual(first.loadedURLs.last, b, "at the entry it showed")
    XCTAssertEqual(first.state.url, b)
    runtime.goBack(tab)
    await settle()
    XCTAssertEqual(first.state.url, a, "its history kept: Back goes on in it")
    runtime.goForward(tab)
    await settle()
    XCTAssertEqual(first.state.url, b)
    runtime.finishEngineSwitch(of: tab)
    XCTAssertTrue(second.state.isDiscarded, "the page Back left, frozen too")
    XCTAssertTrue(tab.liveState.canGoForward)
    runtime.goForward(tab)
    await settle()
    XCTAssertTrue(page(tab) === second, "Forward brings it back")
    XCTAssertEqual(second.state.url, netflix)
    runtime.finishEngineSwitch(of: tab)

    // Back again, then a new entry at the end of its history: the page ahead closes.
    runtime.goBack(tab)
    await settle()
    runtime.finishEngineSwitch(of: tab)
    XCTAssertTrue(page(tab) === first)
    first.simulateNavigation(to: URL(string: "https://example.com/c")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertTrue(second.isClosed, "what was ahead goes")
    XCTAssertFalse(tab.liveState.canGoForward)
    XCTAssertNil(runtime.frozenForward[tab.id])

    // Unloaded, its frozen pages close with it.
    first.simulateNavigation(to: netflix, userGesture: true, isRedirect: false)
    await settle()
    runtime.finishEngineSwitch(of: tab)
    XCTAssertTrue(first.state.isDiscarded)
    runtime.unload(tab)
    XCTAssertTrue(first.isClosed)
  }

  /// Two switches (Chromium, WebKit, Chromium), Back to the WebKit page, then the first site set to WebKit: its frozen
  /// Chromium page no longer fits, so it closes, and Back loads its entry in the WebKit page rather than doing nothing.
  func testBackToAnOlderFrozenPageRoutingNoLongerFitsLoadsItsEntryInTheEngineRoutingGives() async throws {
    chromium.canDiscardPages = true
    webKit.canDiscardPages = true
    webKit.webKitPagesCanBeFreed = true
    let a = URL(string: "https://example.com/a")!, netflix = URL(string: "https://www.netflix.com/watch/1")!
    let org = PagePreference(host: "example.org")
    org.engine = .chromium
    library.addPagePreference(org)
    let tab = await openTab(a.absoluteString)
    let first = page(tab)
    first.simulateNavigation(to: netflix, userGesture: true, isRedirect: false)
    await settle()
    let second = page(tab)
    runtime.finishEngineSwitch(of: tab)
    second.simulateNavigation(to: URL(string: "https://example.org/")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .chromium)
    runtime.finishEngineSwitch(of: tab)
    XCTAssertEqual(runtime.frozenBack[tab.id]?.count, 2, "both pages the switches left are frozen")
    runtime.goBack(tab)
    await settle()
    runtime.finishEngineSwitch(of: tab)
    XCTAssertTrue(page(tab) === second, "Back: the WebKit page, brought back")

    let com = PagePreference(host: "example.com")
    com.engine = .webkit
    library.addPagePreference(com)
    XCTAssertTrue(runtime.canGoBack(tab), "Back is offered")
    runtime.goBack(tab)
    await settle()
    XCTAssertTrue(first.isClosed, "the frozen Chromium page no longer fits: it closes")
    // Routing gives WebKit, the page's engine already: Back loads the entry in it.
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(page(tab).loadedURLs.last, a, "Back goes somewhere: its entry, loaded again in the engine routing gives it")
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

  /// Turned off: WebKit pages load again in Chromium, the bars and their actions go (Chromium's pages still watch: it's
  /// only the automatic switch). A page with something typed stays with the bar's Load in Chromium (it works off too),
  /// and goes at its next navigation.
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
    XCTAssertTrue(chromium.protectedPlaybackWatch, "off: still watched")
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

  /// A runtime made for another account sets Chromium's watch itself, the switch off too (the engine an account switch
  /// reuses keeps the last flag; off is only the automatic switch), and an engine without WebKit pages watches nothing.
  func testANewAccountsRuntimeSetsTheWatch() throws {
    chromium.setProtectedPlaybackWatch(false)
    let off = Preferences(defaults: try XCTUnwrap(UserDefaults(suiteName: TestDefaults.name("webkit-routing-"))))
    off.playProtectedVideoWithWebKit = false  // that account turned it off (on by default)
    _ = TabRuntime(engine: routing, library: library, actions: actions, preferences: off, history: nil)
    XCTAssertTrue(chromium.protectedPlaybackWatch)
    let plain = MockBrowserEngine(loadDuration: .zero)
    plain.setProtectedPlaybackWatch(true)
    _ = TabRuntime(engine: plain, library: library, actions: actions, preferences: off, history: nil)
    XCTAssertFalse(plain.protectedPlaybackWatch, "no WebKit pages: nothing to watch for")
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

    // The reverse direction: the Chromium page that never showed closes at once (nothing reads through it), and the
    // WebKit page's request waits until the site's cookies are in WebKit's store.
    let netflixCookie = cookie(".netflix.com", "NetflixId")
    _ = await chromium.importCookies([netflixCookie], profile: .shared)
    for (label, address, hasCookies) in [
      ("no cookies of the site", "https://example.net/unlisted", false),
      ("Netflix", "https://www.netflix.com/watch/1", true),
    ] {
      let destination = URL(string: address)!
      let tab = await openShownWebKitTab()
      let shown = page(tab)
      runtime.switchEngine(tab, to: .chromium, url: URL(string: "https://pending.test/chromium")!)
      let source = page(tab)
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
      XCTAssertTrue(source.isClosed, "\(label): the Chromium page that never showed closes at once")
      XCTAssertTrue(shown.view.isDescendant(of: next.view), label)
      await fulfillment(of: [loaded], timeout: 5)
      if hasCookies { XCTAssertTrue(loadedWithCookie, "\(label): the destination loaded with Chromium's cookie in WebKit's store") }
      XCTAssertEqual(next.loadedURLs, [destination], label)
    }
  }

  /// A tab whose WebKit page loaded (after its site's join) and shows.
  private func openShownWebKitTab() async -> BrowserTab {
    let tab = openTabImmediately("https://example.com/")
    runtime.switchEngine(tab, to: .webkit, url: URL(string: "https://example.com/shown")!)
    runtime.setVisibleTabs([tab])
    await settleFollow()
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
      let read = SwitchReply<Void>()
      defer { draw.cancel(); laterDraw.cancel(); read.cancel(); self.chromium.allCookiesHold = nil }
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
        let asked = LoadGate()
        self.chromium.allCookiesHold = { asked.open(); try? await read.wait() }
        runtime.switchEngine(tab, to: .webkit, url: URL(string: "https://www.netflix.com/watch/1")!)
        // The join reads Chromium's store (held here).
        await asked.wait()
        XCTAssertTrue(read.isWaiting, label)
        XCTAssertTrue(chromium.isClosed, "\(label): the Chromium page that never drew closes at once (nothing reads through it)")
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
        self.chromium.allCookiesHold = nil
        try read.reply(.success(()))
        await settleFollow()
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
    page(tab).simulateNavigation(to: URL(string: "https://www.netflix.com/watch/1")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(webKit.cookieStores[.shared].map { Set($0.values.map(\.name)) }, ["NetflixId"], "read on the page it left")
    XCTAssertTrue(runtime.webKitRouting.follow.isJoined(site: "netflix.com", profile: .shared))
    let other = await openTab("https://example.com/b")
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
    _ = await chromium.importCookies([cookie(".example.org", "sid", "chromium-1", expires: Date().addingTimeInterval(86_400))], profile: .shared)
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
    runtime.webKitRouting.open(tab, in: .webkit)
    await settleFollow()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertNil(value(webKit, "sid"), "the sign-out reached WebKit")
    XCTAssertEqual(value(webKit, "theme"), "dark")
  }

  // MARK: Chromium's notices

  /// A joined site's cookie a Chromium page changed with no load (a script, a request's answer: Chromium says so, patch
  /// 0119) reaches the store of the site's open WebKit page without a load or the periodic check, and the site's WebKit
  /// loads check until it has.
  func testAChromiumChangeWithNoLoadReachesTheSitesOpenWebKitPage() async {
    chromium.reportsCookieChanges = true
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let later = Date().addingTimeInterval(86_400)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "anon", expires: later)], profile: .shared)
    _ = await openTab("https://example.org/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "anon", "joined")
    XCTAssertEqual(chromium.cookieWatches[.shared]?.sites, ["example.org"], "Chromium is asked about the joined site")
    let follow = runtime.webKitRouting.follow
    let next = URL(string: "https://example.org/next")!
    XCTAssertFalse(follow.needsWork(for: next, profile: .shared, in: .webkit))
    let read = LoadGate()
    chromium.allCookiesHold = { await read.wait() }
    chromium.pageSetCookie(cookie(".example.org", "sid", "signed-in", expires: later), profile: .shared)
    await drainWork()
    XCTAssertTrue(follow.needsWork(for: next, profile: .shared, in: .webkit), "a WebKit load checks until the change is in")
    chromium.allCookiesHold = nil
    read.open()
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "signed-in", "the open WebKit page's store has the sign-in, with no load")
    XCTAssertEqual(follow.reports.last?.kind, .notice)
    XCTAssertFalse(follow.needsWork(for: next, profile: .shared, in: .webkit), "and its loads wait for nothing again")
  }

  /// A check under way as the follow stops (the quit's last one past its time, a load's or a notice's) ends without
  /// asking Chromium about the joined sites again, and a stopped follow's `checkAll` (live sync's check before it reads
  /// the stores) reads nothing, nor does a report of WebKit's or a page's word: nothing of the follow runs against an
  /// engine shutting down.
  func testACheckUnderWayAsTheFollowStopsDoesntWatchAgain() async {
    chromium.reportsCookieChanges = true
    let later = Date().addingTimeInterval(86_400)
    _ = await openInBothEngines([cookie(".example.org", "sid", "a", expires: later)])
    XCTAssertEqual(chromium.cookieWatches[.shared]?.sites, ["example.org"], "joined and watched")
    let follow = runtime.webKitRouting.follow
    _ = await webKit.importCookies([cookie(".example.org", "sid", "w", expires: later)], profile: .shared)
    let read = LoadGate()
    chromium.allCookiesHold = { await read.wait() }
    let check = Task { await follow.checkAll() }
    await drainWork()
    follow.stop()
    XCTAssertNil(chromium.cookieWatches[.shared], "the stop unwatches")
    chromium.allCookiesHold = nil
    read.open()
    await check.value
    await settleFollow()
    XCTAssertNil(chromium.cookieWatches[.shared], "the check that outlived the stop doesn't watch again")
    let reads = chromium.allCookiesReads
    await follow.checkAll()
    XCTAssertEqual(chromium.allCookiesReads, reads, "a stopped follow's checkAll reads nothing")
    let looks = webKit.cookieLooks.count
    webKitPageSets(cookie(".example.org", "sid", "late", expires: later))
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.count, looks, "nor does a report of WebKit's")
    webKitPageSays()
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.count, looks, "nor a page's word")
  }

  /// A site's notice checks are spaced once 5 checks in a minute found it changed: then one every 10 s until fewer than 5
  /// changed checks fall within the last minute, and its last change still reaches its WebKit page (a trailing check).
  /// Checks that find nothing moved (the echo of the follow's own copy into Chromium) don't count, so a few quick changes
  /// with their echoes aren't slowed. Another site's change goes at once meanwhile, and a stopped follow starts afresh.
  func testABusySitesNoticeChecksAreSpacedOutAndItsLastChangeStillGoes() async {
    chromium.reportsCookieChanges = true
    for host in ["example.org", "example.net"] {
      let row = PagePreference(host: host)
      row.engine = .webkit
      library.addPagePreference(row)
    }
    let later = Date().addingTimeInterval(86_400)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "a", expires: later), cookie(".example.net", "sid2", "b", expires: later)],
                                     profile: .shared)
    _ = await openTab("https://example.org/")
    _ = await openTab("https://example.net/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid2"), "b", "both joined")
    let follow = runtime.webKitRouting.follow
    var clock = Date(timeIntervalSince1970: 1_000_000)
    var sleeps: [Duration] = []
    let gate = LoadGate()
    follow.now = { clock }
    follow.spacingSleep = { sleeps.append($0); await gate.wait() }

    // Three quick changes in WebKit, each copied into Chromium and echoed back as a notice, then two in Chromium.
    let reports = follow.reports.count
    for i in 1...3 {
      _ = await webKit.importCookies([cookie(".example.org", "sid", "w\(i)", expires: later)], profile: .shared)
      await follow.checkAll()
      await settleFollow()
      clock.addTimeInterval(1)
    }
    XCTAssertEqual(value(chromium, "sid"), "w3")
    XCTAssertEqual(follow.reports.dropFirst(reports).filter { $0.kind == .notice }.count, 3, "each copy's echo: a check that finds nothing")
    for i in 1...2 {
      chromium.pageSetCookie(cookie(".example.org", "sid", "c\(i)", expires: later), profile: .shared)
      await settleFollow()
      clock.addTimeInterval(1)
    }
    XCTAssertEqual(value(webKit, "sid"), "c2", "five changes, echoes aside: none waited")
    XCTAssertEqual(sleeps, [])

    // A sixth change and more within the minute: spaced, one trailing check 10 s after the last that found a change.
    for i in 1...3 {
      chromium.pageSetCookie(cookie(".example.org", "sid", "v\(i)", expires: later), profile: .shared)
      await settleFollow()
      clock.addTimeInterval(1)
    }
    XCTAssertEqual(value(webKit, "sid"), "c2", "spaced")
    XCTAssertEqual(sleeps, [.seconds(9)], "one trailing check")

    chromium.pageSetCookie(cookie(".example.net", "sid2", "c", expires: later), profile: .shared)
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid2"), "c", "another site's change goes at once")

    clock.addTimeInterval(7)
    gate.open()
    await drainUntil("the trailing check ran") { value(webKit, "sid") == "v3" }
    await settleFollow()

    clock.addTimeInterval(61)
    chromium.pageSetCookie(cookie(".example.org", "sid", "quiet", expires: later), profile: .shared)
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "quiet", "fewer than 5 changed checks in the last minute: at once again")
    XCTAssertEqual(sleeps.count, 1)

    // The follow stopped (another account's profiles open): every site starts afresh.
    guard let key = WebKitPlaybackFailures.key(site: "example.org", profile: .shared) else { return XCTFail("key") }
    for _ in 1...5 { follow.spacing.ran(key, at: clock) }
    XCTAssertGreaterThan(follow.spacing.wait(key, now: clock.addingTimeInterval(1)), 0)
    follow.stop()
    XCTAssertEqual(follow.spacing.wait(key, now: clock.addingTimeInterval(1)), 0)
  }

  /// Dew's own write into Chromium (the follow copying WebKit's change) comes back as Chromium's notice: its check finds
  /// the stores level and writes nothing, and nothing more follows. A notice that changes were missed (Chromium's network
  /// service restarted) checks every joined site.
  func testTheFollowsOwnWritesDontLoopAndAMissedNoticeChecksEveryJoinedSite() async {
    chromium.reportsCookieChanges = true
    for host in ["example.org", "example.net"] {
      let row = PagePreference(host: host)
      row.engine = .webkit
      library.addPagePreference(row)
    }
    let later = Date().addingTimeInterval(86_400)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "a", expires: later), cookie(".example.net", "sid2", "b", expires: later)],
                                     profile: .shared)
    _ = await openTab("https://example.org/")
    _ = await openTab("https://example.net/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid2"), "b", "both joined")
    let follow = runtime.webKitRouting.follow
    _ = await webKit.importCookies([cookie(".example.org", "sid", "webkit", expires: later)], profile: .shared)
    let reports = follow.reports.count, writes = chromium.importCookiesCalls + webKit.importCookiesCalls
    await follow.checkAll()
    XCTAssertEqual(value(chromium, "sid"), "webkit", "WebKit's sign-in reached Chromium")
    await settleFollow()
    let after = follow.reports.dropFirst(reports)
    XCTAssertEqual(after.filter { $0.kind == .notice }.count, 1, "its write's notice: one check")
    XCTAssertEqual(after.last?.written, 0, "which writes nothing")
    XCTAssertEqual(chromium.importCookiesCalls + webKit.importCookiesCalls, writes + 1, "the one copy, and nothing after it")

    chromium.reportsCookieChanges = false
    _ = await chromium.importCookies([cookie(".example.org", "sid", "c", expires: later), cookie(".example.net", "sid2", "d", expires: later)],
                                     profile: .shared)
    chromium.tellCookieChange(profile: .shared, sites: [], missed: true)
    await drainWork()
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "c", "missed: every joined site is checked")
    XCTAssertEqual(value(webKit, "sid2"), "d")
  }

  /// Chromium's notice for a joined site with no WebKit page open only marks it: nothing reads the stores then, so a page
  /// renewing its cookies costs no check while nothing in WebKit would see it. The site's next WebKit load checks before
  /// its request (a Chromium sign-out loads signed out), and so does the check of every site live sync runs before it
  /// reads. A missed notice does the same: sites with a WebKit page open are checked, the rest marked. A notice whose
  /// check was under way as the site's last WebKit page closed, or that came while its first was opening, isn't lost.
  func testANoticeForASiteWithNoWebKitPageOpenOnlyMarksIt() async {
    chromium.reportsCookieChanges = true
    for host in ["example.org", "example.net"] {
      let row = PagePreference(host: host)
      row.engine = .webkit
      library.addPagePreference(row)
    }
    let later = Date().addingTimeInterval(86_400), gone = Date(timeIntervalSince1970: 1)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "a", expires: later), cookie(".example.net", "sid2", "b", expires: later)],
                                     profile: .shared)
    let org = await openTab("https://example.org/")
    let net = await openTab("https://example.net/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid2"), "b", "both joined")
    let follow = runtime.webKitRouting.follow
    func notices(since count: Int) -> Int { follow.reports.dropFirst(count).filter { $0.kind == .notice }.count }

    // Org's only WebKit page closes; Chromium signs out of org, with no load.
    runtime.unload(org)
    await settleFollow()
    var reports = follow.reports.count
    chromium.pageSetCookie(cookie(".example.org", "sid", "", expires: gone), profile: .shared)
    await settleFollow()
    XCTAssertEqual(notices(since: reports), 0, "no WebKit page of org open: no check")
    XCTAssertEqual(value(webKit, "sid"), "a", "nothing read or written yet")
    let next = URL(string: "https://example.org/next")!
    XCTAssertTrue(follow.needsWork(for: next, profile: .shared, in: .webkit), "org's WebKit loads check")
    var webKitAtLoad: String?? = .none
    runtime.onDocumentLoaded = { [unowned self] _ in webKitAtLoad = .some(self.value(self.webKit, "sid")) }
    let org2 = await openTab("https://example.org/next")
    await settleFollow()
    runtime.onDocumentLoaded = nil
    XCTAssertEqual(page(org2).pageEngine, .webkit)
    XCTAssertEqual(webKitAtLoad, .some(nil), "the next WebKit load of org went signed out")
    XCTAssertFalse(follow.needsWork(for: next, profile: .shared, in: .webkit))

    // Net's page closes; a missed notice: org (open) is checked, net marked; the check before sync levels net.
    runtime.unload(net)
    await settleFollow()
    chromium.reportsCookieChanges = false
    _ = await chromium.importCookies([cookie(".example.org", "sid", "c", expires: later), cookie(".example.net", "sid2", "d", expires: later)],
                                     profile: .shared)
    chromium.tellCookieChange(profile: .shared, sites: [], missed: true)
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "c", "missed: the site with a WebKit page open is checked")
    XCTAssertEqual(value(webKit, "sid2"), "b", "and the one with none only marked")
    XCTAssertTrue(follow.needsWork(for: URL(string: "https://example.net/")!, profile: .shared, in: .webkit))
    await follow.checkAll()
    XCTAssertEqual(value(webKit, "sid2"), "d", "the check before live sync reads levels the marked site")

    // A notice's check under way as org's last WebKit page closes still lands.
    chromium.reportsCookieChanges = true
    let read = LoadGate()
    chromium.allCookiesHold = { await read.wait() }
    chromium.pageSetCookie(cookie(".example.org", "sid", "e", expires: later), profile: .shared)
    await drainUntil("the notice's check reads Chromium") { !follow.workUnderWay.checks.isEmpty }
    runtime.unload(org2)
    chromium.allCookiesHold = nil
    read.open()
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "e", "the closing page's notice wasn't lost")

    // A notice while net's first WebKit page is opening, its load's check under way: the page gets the change too.
    chromium.pageSetCookie(cookie(".example.net", "sid2", "f0", expires: later), profile: .shared)
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid2"), "d", "marked only")
    let webKitRead = LoadGate()
    webKit.allCookiesHold = { await webKitRead.wait() }
    reports = follow.reports.count
    let net2 = openTabImmediately("https://example.net/")
    await drainUntil("the load's check reads WebKit") { !follow.workUnderWay.checks.isEmpty }
    chromium.pageSetCookie(cookie(".example.net", "sid2", "f", expires: later), profile: .shared)
    await drainWork()
    webKit.allCookiesHold = nil
    webKitRead.open()
    await settleFollow()
    XCTAssertEqual(page(net2).pageEngine, .webkit)
    XCTAssertEqual(value(webKit, "sid2"), "f", "the opening page's store has the change, with no second load")
    XCTAssertGreaterThanOrEqual(notices(since: reports), 1)
  }

  /// A site being joined is watched from before its join reads Chromium (patch 0119): a change Chromium makes during the
  /// join shows against the new mark, and the joining page's store has it right after, with no second load.
  func testAChangeWhileASiteJoinsReachesItsPage() async {
    chromium.reportsCookieChanges = true
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let later = Date().addingTimeInterval(86_400)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "a", expires: later)], profile: .shared)
    let webKitRead = LoadGate()
    webKit.allCookiesHold = { await webKitRead.wait() }
    let reads = chromium.allCookiesReads
    let tab = openTabImmediately("https://example.org/")
    await drainUntil("the join reads Chromium") { chromium.allCookiesReads > reads }
    XCTAssertEqual(chromium.cookieWatches[.shared]?.sites, ["example.org"], "watched from before Chromium's read")
    chromium.pageSetCookie(cookie(".example.org", "sid", "b", expires: later), profile: .shared)
    await drainWork()
    webKit.allCookiesHold = nil
    webKitRead.open()
    await settleFollow()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(value(webKit, "sid"), "b", "the joined page's store has the change made during its join")
  }

  /// A profile whose partitions read as unknown (one still loading) isn't watched then, and is at the next commit once
  /// they're known.
  func testAProfileWhosePartitionsReadUnknownIsWatchedOnceTheyAreKnown() async {
    chromium.knowsPartitions = false
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    // Not Secure: with partitions unknown, Secure cookies stay out of the follow.
    let plain = CookieRecord(domain: ".example.org", name: "sid", path: "/", value: "a", isSecure: false, sameSite: .lax,
                             expiresDate: Date().addingTimeInterval(86_400), partitionKey: nil)
    _ = await chromium.importCookies([plain], profile: .shared)
    _ = await openTab("https://example.org/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "a", "joined")
    XCTAssertNil(chromium.cookieWatches[.shared], "partitions unknown: nothing watched")
    chromium.knowsPartitions = true
    runtime.webKitRouting.follow.documentCommitted(URL(string: "https://example.org/next")!, profile: .shared, engine: .webkit)
    XCTAssertEqual(chromium.cookieWatches[.shared]?.sites, ["example.org"], "watched at the next commit")
  }

  /// Chromium's read failing (`BrowserEngine.readCookies`) is never an empty store: the follow's check writes and marks
  /// nothing, so WebKit's set stays, and the next check that reads levels the stores.
  func testAFailedChromiumReadLeavesBothStoresAlone() async {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let later = Date().addingTimeInterval(86_400)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "a", expires: later)], profile: .shared)
    _ = await openTab("https://example.org/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "a", "joined")
    let follow = runtime.webKitRouting.follow
    chromium.cookieReadsFail = true
    _ = await chromium.importCookies([cookie(".example.org", "sid", "b", expires: later)], profile: .shared)
    follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .chromium)
    await follow.checkAll()
    XCTAssertEqual(value(webKit, "sid"), "a", "nothing taken from a read that failed")
    chromium.cookieReadsFail = false
    await follow.checkAll()
    XCTAssertEqual(value(webKit, "sid"), "b", "the next read levels them")
  }

  // MARK: WebKit's reports

  /// example.org joined, with a page open in each engine, and what WebKit's reports wait for in the test's hands: a
  /// report's gather ends at `letGo`.
  private func openInBothEngines(_ cookies: [CookieRecord]) async -> (webKit: BrowserTab, chromium: BrowserTab) {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    _ = await chromium.importCookies(cookies, profile: .shared)
    runtime.webKitRouting.follow.gatherSleep = { _ in }
    runtime.webKitRouting.follow.lookSleep = { _ in }
    let first = await openTab("https://example.org/"), second = await openTab("https://example.org/two")
    runtime.webKitRouting.tryIn(second, .chromium)  // this page alone: the site's Engine stays WebKit
    await settle()
    await settleFollow()
    XCTAssertEqual(page(first).pageEngine, .webkit)
    XCTAssertEqual(page(second).pageEngine, .chromium)
    return (first, second)
  }

  /// A page's cookie in WebKit, reported as WebKit does (which profile's store, nothing else).
  private func webKitPageSets(_ cookie: CookieRecord) {
    webKit.pageSetCookie(cookie, profile: .shared)
    webKit.cookieChanged?(.shared, nil)
  }

  /// A sign-in and a sign-out a server answers a WebKit page with (HttpOnly: no script sees them) each reach the store of
  /// the site's open Chromium page with no load. Reports gather: a burst is one check. A site that hasn't joined stays
  /// as it is, and with no joined site open in both engines nothing reads either store.
  func testAWebKitChangeWithNoLoadReachesTheSitesOpenChromiumPage() async {
    let later = Date().addingTimeInterval(86_400), gone = Date(timeIntervalSince1970: 1)
    func session(_ value: String, _ expires: Date, _ domain: String = ".example.org") -> CookieRecord {
      CookieRecord(domain: domain, name: domain == ".example.org" ? "sid" : "other", path: "/", value: value, isSecure: true,
                   isHTTPOnly: true, sameSite: .lax, expiresDate: expires, partitionKey: nil)
    }
    let tabs = await openInBothEngines([cookie(".example.org", "theme", "dark", expires: later)])
    let follow = runtime.webKitRouting.follow
    let gather = LoadGate()
    follow.gatherSleep = { _ in await gather.wait() }
    let before = follow.reports.count
    webKitPageSets(session("half", later))
    webKitPageSets(session("signed-in", later))
    webKitPageSets(session("v", later, ".example.net"))
    await drainWork()
    XCTAssertEqual(follow.reports.count, before, "the burst is gathered")
    gather.open()
    follow.gatherSleep = { _ in }
    await settleFollow()
    XCTAssertEqual(value(chromium, "sid"), "signed-in", "the open Chromium page's store has the sign-in, with no load")
    XCTAssertEqual(follow.reports.dropFirst(before).map(\.kind), [.notice], "one check")
    XCTAssertNil(value(chromium, "other"), "a site that hasn't joined stays WebKit's")
    webKitPageSets(session("", gone))
    await settleFollow()
    XCTAssertNil(value(chromium, "sid"), "the sign-out too")
    XCTAssertEqual(value(chromium, "theme"), "dark")

    var reads = 0
    chromium.allCookiesHold = { reads += 1 }
    webKit.allCookiesHold = { reads += 1 }
    for (open, tab) in [("Chromium", tabs.webKit), ("neither", tabs.chromium)] {
      runtime.unload(tab)
      await settleFollow()
      reads = 0
      webKitPageSets(session("again", later))
      await settleFollow()
      XCTAssertEqual(reads, 0, "the site open in \(open) alone: another WebKit page's change reads nothing")
    }
    XCTAssertTrue(follow.needsWork(for: URL(string: "https://example.org/three")!, profile: .shared, in: .chromium), "its next load there checks")
  }

  /// Before macOS 27 a page's word stands in for the store's report, which never comes.
  private func webKitPageSays(_ origins: [String] = [], loads: [String] = [], page: String = "https://example.org/") {
    webKit.cookieChanged?(.shared, PageCookieWord(page: URL(string: page)!, loads: loads.map { URL(string: $0)! },
                                                  origins: origins))
  }

  /// A page's word is looked into only where something acts on it: its site open in Chromium, or live sync. A look that
  /// sees the same cookies starts nothing, and one that sees a change is a report of the store's.
  func testAPagesWordIsLookedIntoOnlyWhileSomethingActsOnItAndIsAReportOnlyWhenCookiesChanged() async {
    let later = Date().addingTimeInterval(86_400)
    let tabs = await openInBothEngines([cookie(".example.org", "sid", "a", expires: later)])
    let routing = runtime.engine.routing!, follow = runtime.webKitRouting.follow
    webKitPageSays()
    await settleFollow()
    var (looks, reports, checks) = (webKit.cookieLooks.count, routing.webKitCookieReports, follow.reports.count)
    webKitPageSays(["https://example.org"])
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.last?.contains { $0.path.isEmpty }, false, "the page's address gets all its bare origin does")
    for loads in [["https://example.org/a"], ["https://example.org/a", "https://example.org/b"]] { webKitPageSays(loads: loads); await settleFollow() }
    XCTAssertEqual(webKit.cookieLooks.count, looks + 3, "a small read each")
    XCTAssertEqual(routing.webKitCookieReports, reports, "nothing changed: a cookie several addresses get is one cookie")
    XCTAssertEqual(follow.reports.count, checks)
    webKit.pageSetCookieUnreported(cookie(".example.org", "sid", "signed-in", expires: later), profile: .shared)
    webKitPageSays()
    await settleFollow()
    XCTAssertEqual(value(chromium, "sid"), "signed-in", "the open Chromium page's store has it, with no load")
    XCTAssertEqual(routing.webKitCookieReports, reports + 1)

    runtime.unload(tabs.chromium)
    await settleFollow()
    (looks, reports, checks) = (webKit.cookieLooks.count, routing.webKitCookieReports, follow.reports.count)
    webKit.pageSetCookieUnreported(cookie(".example.org", "sid", "b", expires: later), profile: .shared)
    webKitPageSays()
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.count, looks, "the site is open in WebKit alone, and nothing syncs")
    follow.syncedProfiles = [.shared]
    webKitPageSays()
    await settleFollow()
    XCTAssertEqual(routing.webKitCookieReports, reports + 1, "live sync hears it")
    XCTAssertEqual(follow.reports.count, checks, "and no page in Chromium needs it now")
  }

  /// A sign-in through another subdomain, whose cookie that subdomain alone gets, is seen through the origins a page
  /// names and the addresses its load went through. An origin of another site is ignored, whatever the page says, and
  /// takes no place from the site's own. A load that ends on another site has the site it came through looked at too.
  func testAPagesWordCoversTheSitesOtherSubdomainsAndNoOtherSite() async {
    let later = Date().addingTimeInterval(86_400)
    _ = await openInBothEngines([cookie(".example.org", "sid", "a", expires: later)])
    let origins = ["https://login.example.org", "https://sso.example.org"]
    webKitPageSays(origins)
    await settleFollow()
    let looks = webKit.cookieLooks.count
    webKit.pageSetCookieUnreported(cookie("login.example.org", "session", "in", expires: later), profile: .shared)
    webKit.pageSetCookieUnreported(cookie("example.net", "other", "in", expires: later), profile: .shared)
    webKitPageSays(["https://example.net", "https://example.org.example.net", "file:///etc", "nonsense", ""])
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.dropFirst(looks).flatMap { $0 }.compactMap { $0.host() }, ["example.org"], "its own host alone")
    XCTAssertNil(value(chromium, "session"), "nobody named that subdomain")
    webKitPageSays(origins)
    await settleFollow()
    XCTAssertEqual(value(chromium, "session"), "in", "a request's")
    let (before, reads) = (webKit.cookieLooks.count, webKit.allCookiesReads)
    webKitPageSays((0...PageCookieWord.cap).map { "https://h\($0).example.net" } + ["https://login.example.org"])
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.dropFirst(before).flatMap { $0 }.compactMap { $0.host() }.sorted(), ["example.org", "login.example.org"])
    XCTAssertEqual(webKit.allCookiesReads, reads, "no read of the whole store, by a look or a check")
    webKit.pageSetCookieUnreported(cookie("sso.example.org", "step", "done", expires: later), profile: .shared)
    webKitPageSays(loads: ["https://sso.example.org/return?to=home", "https://example.org/"])
    await settleFollow()
    XCTAssertEqual(value(chromium, "step"), "done", "a redirect's")
    webKit.pageSetCookieUnreported(cookie(".example.org", "sid", "out", expires: later), profile: .shared)
    webKitPageSays(["https://h1.example.org"], loads: ["https://example.org/logout", "https://idp.example.net/done"], page: "https://idp.example.net/done")
    await settleFollow()
    XCTAssertEqual(value(chromium, "sid"), "out", "a sign-out that ended on another site")
    XCTAssertEqual(webKit.cookieLooks.last.map { Set($0.compactMap { $0.host() }) }, ["example.org"], "its own look, without what the other site's page named")
    XCTAssertNil(value(chromium, "other"))
  }

  /// A word past the cap has its first origins looked at, never the whole store; words that come while a look reads share
  /// one more; and a look that doesn't answer isn't joined by another.
  func testAWordPastTheCapABurstOfWordsAndAStoreThatDoesntAnswerKeepTheLooksFew() async {
    let later = Date().addingTimeInterval(86_400)
    _ = await openInBothEngines([cookie(".example.org", "sid", "a", expires: later)])
    let many = (0...2 * PageCookieWord.cap).map { "https://h\($0).example.org" }
    webKitPageSays(many)
    await settleFollow()
    let (looks, reads) = (webKit.cookieLooks.count, webKit.allCookiesReads)
    webKitPageSays(many)
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.count, looks + 1 + PageCookieWord.cap, "the page's and the first ones")
    XCTAssertEqual(webKit.allCookiesReads, reads)

    webKitPageSays()
    await settleFollow()
    let before = webKit.cookieLooks.count, answer = LoadGate()
    webKit.cookieLookHold = { await answer.wait() }
    webKitPageSays()
    await drainUntil("the look reads") { webKit.cookieLooks.count == before + 1 }
    for _ in 1...5 { webKitPageSays() }
    webKit.pageSetCookieUnreported(cookie(".example.org", "sid", "late", expires: later), profile: .shared)
    webKit.cookieLookHold = nil
    answer.open()
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.count, before + 2)
    XCTAssertEqual(value(chromium, "sid"), "late")

    let never = LoadGate()
    webKit.cookieLookHold = { await never.wait() }
    runtime.webKitRouting.follow.lookWait = .zero
    for _ in 1...6 { webKitPageSays(); await settleFollow() }
    XCTAssertEqual(webKit.cookieLooks.count, before + 3, "one read out, however many words")
    never.open()
  }

  /// A page that loads from ever new subdomains of its site has their looks forgotten in time, not kept while it's open.
  func testLooksOfEverNewSubdomainsAreForgotten() async {
    _ = await openInBothEngines([cookie(".example.org", "sid", "a", expires: Date().addingTimeInterval(86_400))])
    let routing = runtime.engine.routing!, gate = LoadGate()
    runtime.webKitRouting.follow.spacingSleep = { _ in await gate.wait() }
    func says(_ names: [String]) async -> Int {
      let before = routing.webKitCookieReports
      webKitPageSays(names.map { "https://\($0).example.org" })
      await settleFollow()
      return routing.webKitCookieReports - before
    }
    _ = await says(["first"])
    var reports = await says(["first"])
    XCTAssertEqual(reports, 0, "remembered")
    for turn in 0..<10 { _ = await says((0..<PageCookieWord.cap).map { "n\(turn)-\($0)" }) }
    reports = await says(["first"])
    XCTAssertEqual(reports, 1, "nothing to compare with any more")
  }

  /// A look's report names its site, so it marks that one alone as last changed in WebKit: the cookies of another site
  /// open in both engines still lead from Chromium, where its page loaded last.
  func testAPagesWordMarksItsOwnSiteAlone() async {
    let later = Date().addingTimeInterval(86_400)
    let row = PagePreference(host: "example.net")
    row.engine = .webkit
    library.addPagePreference(row)
    _ = await openInBothEngines([cookie(".example.org", "sid", "0", expires: later), cookie(".example.net", "sid2", "0", expires: later)])
    _ = await openTab("https://example.net/")
    let inChromium = await openTab("https://example.net/two")
    runtime.webKitRouting.tryIn(inChromium, .chromium)
    await settle()
    await settleFollow()
    let follow = runtime.webKitRouting.follow
    XCTAssertEqual(follow.lead(site: "example.net", profile: .shared), .chromium)
    webKit.pageSetCookieUnreported(cookie(".example.org", "sid", "1", expires: later), profile: .shared)
    webKitPageSays()
    await settleFollow()
    XCTAssertEqual(value(chromium, "sid"), "1")
    XCTAssertEqual(follow.lead(site: "example.org", profile: .shared), .webkit)
    XCTAssertEqual(follow.lead(site: "example.net", profile: .shared), .chromium)
  }

  /// A page that changes a cookie with every word has its checks spaced as a busy page's reports are. Its looks are
  /// spaced too, once a second after the first five, and the words that come meanwhile share one.
  func testABusyPagesWordsAreSpacedOut() async {
    let later = Date().addingTimeInterval(86_400)
    _ = await openInBothEngines([cookie(".example.org", "sid", "0", expires: later)])
    let follow = runtime.webKitRouting.follow
    var sleeps: [Duration] = [], lookSleeps: [Duration] = []
    var clock = Date(timeIntervalSince1970: 1_000_000)
    let gate = LoadGate(), look = LoadGate()
    follow.now = { clock }
    follow.spacingSleep = { sleeps.append($0); await gate.wait() }
    follow.lookSleep = { lookSleeps.append($0) }
    for i in 1...7 {
      webKit.pageSetCookieUnreported(cookie(".example.org", "sid", "\(i)", expires: later), profile: .shared)
      webKitPageSays()
      await settleFollow()
    }
    XCTAssertEqual(value(chromium, "sid"), "5", "five at once, then spaced")
    XCTAssertEqual(sleeps.count, 1, "one check waits for the rest")
    XCTAssertEqual(lookSleeps, [.seconds(1), .seconds(1)])
    follow.lookSleep = { _ in await look.wait() }
    let looks = webKit.cookieLooks.count
    for _ in 1...5 { webKitPageSays(); await drainWork() }
    XCTAssertEqual(webKit.cookieLooks.count, looks)
    look.open()
    await settleFollow()
    XCTAssertEqual(webKit.cookieLooks.count, looks + 1)
    clock.addTimeInterval(10)
    gate.open()
    await drainUntil("the waiting check ran") { value(chromium, "sid") == "7" }
    await settleFollow()
  }

  /// Dew's own writes come back as reports from both engines, and a page of the site in each keeps changing cookies: each
  /// change is copied at most once, both changed at once is left as it is, and once the pages stop, so does the work.
  func testPagesInBothEnginesChangingCookiesDontBounceSetsBackAndForth() async {
    chromium.reportsCookieChanges = true
    let later = Date().addingTimeInterval(86_400)
    _ = await openInBothEngines([cookie(".example.org", "sid", "0", expires: later)])
    let follow = runtime.webKitRouting.follow
    func writes() -> Int { chromium.importCookiesCalls + webKit.importCookiesCalls }
    var clock = Date(timeIntervalSince1970: 1_000_000)
    follow.now = { clock }  // slow enough that no check is spaced out
    var before = writes()
    for turn in 1...4 {
      clock.addTimeInterval(30)
      webKitPageSets(cookie(".example.org", "w", "\(turn)", expires: later))
      await settleFollow()
      XCTAssertEqual(value(chromium, "w"), "\(turn)")
      chromium.pageSetCookie(cookie(".example.org", "c", "\(turn)", expires: later), profile: .shared)
      await settleFollow()
      XCTAssertEqual(value(webKit, "c"), "\(turn)")
    }
    XCTAssertEqual(writes() - before, 8, "eight changes, eight copies")
    before = writes()
    for turn in 1...4 {
      clock.addTimeInterval(30)
      webKit.pageSetCookie(cookie(".example.org", "w", "webkit-\(turn)", expires: later), profile: .shared)
      chromium.pageSetCookie(cookie(".example.org", "w", "chromium-\(turn)", expires: later), profile: .shared)
      webKit.cookieChanged?(.shared, nil)
      await settleFollow()
    }
    XCTAssertEqual(writes(), before, "both changed while both have the site open: neither is overwritten")
    let checks = follow.reports.count
    await settleFollow()
    XCTAssertEqual(follow.reports.count, checks, "the pages stopped: so did the checks")
  }

  /// A WebKit page that keeps changing cookies has its site's checks spaced as a Chromium page's are. A report names no
  /// site, so another joined site open in both engines is looked at with it: one that looks the same is checked once,
  /// then waits, and its sign-in still goes at once, in a check that leaves the busy site out.
  func testABusyWebKitPagesChecksAreSpacedOutAndAnotherSitesSignInIsNot() async {
    let later = Date().addingTimeInterval(86_400)
    let row = PagePreference(host: "example.net")
    row.engine = .webkit
    library.addPagePreference(row)
    _ = await openInBothEngines([cookie(".example.org", "sid", "0", expires: later), cookie(".example.net", "sid2", "0", expires: later)])
    _ = await openTab("https://example.net/")
    let inChromium = await openTab("https://example.net/two")
    runtime.webKitRouting.tryIn(inChromium, .chromium)
    await settle()
    await settleFollow()
    XCTAssertEqual(page(inChromium).pageEngine, .chromium)
    let follow = runtime.webKitRouting.follow
    var clock = Date(timeIntervalSince1970: 1_000_000), sleeps: [Duration] = []
    let gate = LoadGate()
    follow.now = { clock }
    follow.spacingSleep = { sleeps.append($0); await gate.wait() }
    let before = follow.reports.count
    for i in 1...7 {
      webKitPageSets(cookie(".example.org", "sid", "\(i)", expires: later))
      await settleFollow()
      clock.addTimeInterval(1)
    }
    XCTAssertEqual(value(chromium, "sid"), "5", "five at once, then spaced")
    XCTAssertEqual(follow.reports.dropFirst(before).map(\.sites), [2, 2, 1, 1, 1],
                   "the other site: with nothing to compare with yet, once when it looks the same, then not again")
    XCTAssertEqual(sleeps, [.seconds(9), .seconds(9)], "one trailing check for each: the other site's, then the busy one's")
    webKitPageSets(cookie(".example.net", "sid2", "signed-in", expires: later))
    await settleFollow()
    XCTAssertEqual(value(chromium, "sid2"), "signed-in", "another site's change goes at once")
    XCTAssertEqual(value(chromium, "sid"), "5", "and leaves the busy site out")
    clock.addTimeInterval(7)
    gate.open()
    await drainUntil("the trailing check ran") { value(chromium, "sid") == "7" }
    await settleFollow()
  }

  /// A look sees what the site's open pages can send. A cookie it can't see (another path's) comes with the first check
  /// at once, then with one every 10 s; a change that's seen goes ahead of that wait, one made while a look reads
  /// included; and a look that fails or never answers counts as a change.
  func testACookieNoOpenPageSeesWaitsAndOneThatIsSeenGoesAtOnce() async {
    let later = Date().addingTimeInterval(86_400)
    func elsewhere(_ value: String) -> CookieRecord {
      CookieRecord(domain: ".example.org", name: "account", path: "/account", value: value, isSecure: true, isHTTPOnly: true,
                   sameSite: .lax, expiresDate: later, partitionKey: nil)
    }
    _ = await openInBothEngines([cookie(".example.org", "sid", "0", expires: later)])
    let follow = runtime.webKitRouting.follow
    var clock = Date(timeIntervalSince1970: 1_000_000), sleeps: [Duration] = [], gate = LoadGate()
    follow.now = { clock }
    follow.spacingSleep = { [gate] in sleeps.append($0); await gate.wait() }
    webKitPageSets(cookie(".example.org", "sid", "1", expires: later))
    await settleFollow()
    webKitPageSets(elsewhere("a"))
    await settleFollow()
    XCTAssertEqual(value(chromium, "account"), "a", "the first time, at once")
    webKitPageSets(elsewhere("b"))
    await settleFollow()
    XCTAssertEqual(value(chromium, "account"), "a")
    XCTAssertEqual(sleeps, [.seconds(10)], "then it waits")

    webKit.cookieLookHold = { [self] in
      webKit.cookieLookHold = nil
      webKitPageSets(cookie(".example.org", "sid", "2", expires: later))
    }
    webKit.cookieChanged?(.shared, nil)
    await settleFollow()
    XCTAssertEqual(value(chromium, "sid"), "2", "a change made after the look's read has a look of its own, and doesn't wait")
    XCTAssertEqual(value(chromium, "account"), "b", "its check brings what was waiting")
    webKitPageSets(elsewhere("c"))
    await settleFollow()
    XCTAssertEqual(value(chromium, "account"), "b")
    clock.addTimeInterval(10)
    gate.open()
    await drainUntil("the waiting check ran") { value(chromium, "account") == "c" }
    await settleFollow()

    clock.addTimeInterval(61)
    gate = LoadGate()
    follow.spacingSleep = { [gate] in sleeps.append($0); await gate.wait() }
    webKitPageSets(elsewhere("d"))
    await settleFollow()
    let waits = sleeps.count
    webKit.cookieLooksFail = true
    webKitPageSets(elsewhere("e"))
    await settleFollow()
    XCTAssertEqual(value(chromium, "account"), "e", "a look that failed")
    webKit.cookieLooksFail = false
    let answer = LoadGate()
    webKit.cookieLookHold = { await answer.wait() }
    follow.lookWait = .zero
    webKitPageSets(elsewhere("f"))
    await settleFollow()
    XCTAssertEqual(value(chromium, "account"), "f", "a look that never answered")
    XCTAssertEqual(sleeps.count, waits, "neither waited")
    answer.open()
  }

  /// A site's first WebKit page can run before its join has its mark: what it changes then reaches the Chromium page that
  /// was already open, once the join ends.
  func testAWebKitChangeWhileASiteJoinsReachesItsOpenChromiumPage() async {
    let later = Date().addingTimeInterval(86_400)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "a", expires: later)], profile: .shared)
    let first = await openTab("https://example.org/"), second = await openTab("https://example.org/two")
    XCTAssertEqual(page(first).pageEngine, .chromium)
    let follow = runtime.webKitRouting.follow
    XCTAssertFalse(follow.isJoined(site: "example.org", profile: .shared))
    follow.gatherSleep = { _ in }
    let marking = LoadGate()
    var held = false
    follow.whileMarking = { held = true; await marking.wait() }
    runtime.webKitRouting.tryIn(second, .webkit)
    await drainUntil("the join takes its mark") { held }
    webKitPageSets(cookie(".example.org", "sid", "b", expires: later))
    await drainWork()
    follow.whileMarking = nil
    marking.open()
    await settleFollow()
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    XCTAssertEqual(value(chromium, "sid"), "b")
  }

  /// Chromium watches one list per profile (patch 0119): the follow's joined sites and live sync's every site share it.
  /// Each listener hears only its own sites, a notice that changes were missed reaches both, and the engine is asked
  /// again only when the list changes.
  func testTheFollowAndSyncShareChromiumsWatch() async {
    var followHeard: [CookieChangeNotice] = [], syncHeard: [CookieChangeNotice] = []
    XCTAssertTrue(routing.watchChromiumCookies(.follow, profile: .shared, sites: ["example.org"]) { followHeard.append($0) })
    XCTAssertEqual(chromium.cookieWatches[.shared]?.sites, ["example.org"])
    routing.watchChromiumCookies(.sync, profile: .shared, sites: nil) { syncHeard.append($0) }
    XCTAssertNotNil(chromium.cookieWatches[.shared])
    XCTAssertNil(chromium.cookieWatches[.shared]?.sites, "every site once sync listens")
    let calls = chromium.cookieWatchCalls[.shared]
    routing.watchChromiumCookies(.sync, profile: .shared, sites: nil) { syncHeard.append($0) }
    XCTAssertEqual(chromium.cookieWatchCalls[.shared], calls, "the same list: the engine isn't asked again")
    chromium.tellCookieChange(profile: .shared, sites: ["example.org", "example.net"])
    await drainMainQueue()
    XCTAssertEqual(followHeard, [CookieChangeNotice(sites: ["example.org"])])
    XCTAssertEqual(syncHeard, [CookieChangeNotice(sites: ["example.org", "example.net"])])
    chromium.tellCookieChange(profile: .shared, sites: ["example.net"])
    await drainMainQueue()
    XCTAssertEqual(followHeard.count, 1, "another site's change isn't the follow's")
    // Chromium's name for a private registry's host is narrower than Dew's site (or wider): the follow hears its own.
    XCTAssertTrue(routing.watchChromiumCookies(.follow, profile: .shared, sites: ["example.org", "myshopify.com", "blog.example.io"]) {
      followHeard.append($0)
    })
    chromium.tellCookieChange(profile: .shared, sites: ["shop.myshopify.com", "example.io"])
    await drainMainQueue()
    XCTAssertEqual(followHeard.last, CookieChangeNotice(sites: ["myshopify.com", "blog.example.io"]))
    XCTAssertEqual(syncHeard.last, CookieChangeNotice(sites: ["shop.myshopify.com", "example.io"]), "sync hears Chromium's names")
    chromium.tellCookieChange(profile: .shared, sites: [], missed: true)
    await drainMainQueue()
    XCTAssertEqual(followHeard.last, CookieChangeNotice(sites: [], missed: true))
    XCTAssertEqual(syncHeard.last, CookieChangeNotice(sites: [], missed: true))
    routing.unwatchChromiumCookies(.sync, profile: .shared)
    XCTAssertEqual(chromium.cookieWatches[.shared]?.sites, ["example.org", "myshopify.com", "blog.example.io"], "back to the follow's sites")
    XCTAssertFalse(routing.watchChromiumCookies(.sync, profile: .incognito(id: "p"), sites: nil) { _ in }, "never a private profile")
    chromium.knowsPartitions = false
    XCTAssertFalse(routing.watchChromiumCookies(.sync, profile: .isolated(id: "x"), sites: nil) { _ in }, "nor with an engine that can't")
  }

  // MARK: A copy is on disk before its mark

  /// A joined site signed in in both stores, on disk (the join flushes both before its mark), with its WebKit page open.
  private func joinedOnDisk() async {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "in", expires: Date().addingTimeInterval(86_400))], profile: .shared)
    _ = await openTab("https://example.org/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "in", "joined")
  }

  /// A sign-out in `engine`'s page, in its store's memory only (no engine writes a page's change to disk at once), then a
  /// check that copies it into the other store.
  private func signOutAndCheck(in engine: PageEngine) async {
    let store: MockBrowserEngine = engine == .webkit ? webKit : chromium
    _ = await store.importCookies([cookie(".example.org", "sid", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
    runtime.webKitRouting.follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: engine)
    await runtime.webKitRouting.follow.checkAll()
    XCTAssertNil(value(chromium, "sid"), "the sign-out reached Chromium's store")
    XCTAssertNil(value(webKit, "sid"), "and WebKit's")
  }

  /// The app killed (what no flush wrote is gone from each store), then the next run's check of the site.
  private func killAndCheckAgain() async {
    chromium.loseUnflushedCookies()
    webKit.loseUnflushedCookies()
    let nextRun = TabRuntime(engine: routing, library: library, actions: actions, preferences: runtime.preferences, history: nil)
    nextRun.webKitRouting.follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .chromium)
    await nextRun.webKitRouting.follow.checkAll()
  }

  /// A copy's mark is saved only once both stores have the site's new set on disk, the one it wrote and the one whose
  /// page changed it (Chromium writes its cookies to disk every 30 s, WebKit a few seconds after a change): the app killed
  /// right after a sign-out reached the other store comes back with both signed out, either way, and nothing copies the
  /// old sign-in back.
  func testAKillRightAfterACopyNeverBringsTheOldSignInBack() async {
    await joinedOnDisk()
    await signOutAndCheck(in: .webkit)
    await killAndCheckAgain()
    XCTAssertNil(value(chromium, "sid"), "WebKit's sign-out, copied into Chromium, is still there after the kill")
    XCTAssertNil(value(webKit, "sid"), "and WebKit isn't signed back in")
  }

  /// The same into WebKit, with a new sign-in (a deletion written into WebKit takes no mark: nothing of it is there to
  /// see): the copy lost to the kill, WebKit's old sign-in doesn't go back over Chromium's new one.
  func testAKillRightAfterACopyIntoWebKitNeverBringsTheOldSignInBack() async {
    await joinedOnDisk()
    _ = await chromium.importCookies([cookie(".example.org", "sid", "new", expires: Date().addingTimeInterval(86_400))], profile: .shared)
    await chromium.flushCookies(profile: .shared)
    runtime.webKitRouting.follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .chromium)
    await runtime.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(webKit, "sid"), "new", "Chromium's new sign-in reached WebKit")
    await killAndCheckAgain()
    XCTAssertEqual(value(chromium, "sid"), "new", "Chromium keeps its new sign-in after the kill")
    XCTAssertEqual(value(webKit, "sid"), "new", "and the lost copy is made again")
  }

  /// A store that doesn't confirm the copy is on disk (its flush fails, or doesn't answer in time): no mark is taken, so
  /// the old one tells the stores apart again. After a kill that lost the write, the store that changed leads; in the
  /// same run, the two stores are level and take the mark. Neither copies the old sign-in back.
  func testACopyNotConfirmedOnDiskTakesNoMarkAndTheNextCheckSettlesIt() async {
    await joinedOnDisk()
    chromium.cookieFlush = .fails
    await signOutAndCheck(in: .webkit)
    chromium.cookieFlush = .lands
    await killAndCheckAgain()
    XCTAssertNil(value(chromium, "sid"), "the lost copy is made again from WebKit's sign-out")
    XCTAssertNil(value(webKit, "sid"), "and WebKit isn't signed back in")
  }

  /// A Chromium sign-out copied into WebKit, then a check that finds both level and takes the mark: Chromium's own change
  /// is on disk first, so a kill after it doesn't bring WebKit's old sign-in back.
  func testALevelChecksMarkWaitsForTheStoreThatChangedOnItsOwn() async {
    await joinedOnDisk()
    let follow = runtime.webKitRouting.follow
    await signOutAndCheck(in: .chromium)
    follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .webkit)
    await follow.checkAll()
    await killAndCheckAgain()
    XCTAssertNil(value(webKit, "sid"), "WebKit stays signed out after the kill")
    XCTAssertNil(value(chromium, "sid"))
  }

  /// A WebKit with no flush to call (one without WebKit's private flush) never confirms a copy is on disk: the follow
  /// marks as before there was a flush, rather than never, and owes it no flush after.
  func testACopyIntoAWebKitWithNoFlushStillTakesItsMark() async {
    await joinedOnDisk()
    let follow = runtime.webKitRouting.follow
    webKit.cookieFlush = .missing
    let before = defaults.data(forKey: WebKitCookieFollow.marksKey)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "new", expires: Date().addingTimeInterval(86_400))], profile: .shared)
    follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .chromium)
    await follow.checkAll()
    XCTAssertEqual(value(webKit, "sid"), "new", "Chromium's new sign-in reached WebKit")
    XCTAssertNotEqual(defaults.data(forKey: WebKitCookieFollow.marksKey), before, "and the copy took its mark")
    let flushes = webKit.cookieFlushes
    follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .chromium)
    await follow.checkAll()
    XCTAssertEqual(webKit.cookieFlushes, flushes, "level and marked: no flush owed")
  }

  func testACopyWhoseFlushDoesntAnswerTakesNoMarkAndTheSameRunsNextCheckLevelsIt() async {
    await joinedOnDisk()
    let follow = runtime.webKitRouting.follow
    follow.flushWait = .zero
    webKit.cookieFlush = .hangs
    await signOutAndCheck(in: .chromium)
    webKit.cookieFlush = .lands
    follow.flushWait = .seconds(1)
    let flushes = webKit.cookieFlushes
    await follow.checkAll()
    XCTAssertEqual(webKit.cookieFlushes, flushes + 1, "level, nothing written: WebKit's owed flush before the mark")
    XCTAssertNil(value(webKit, "sid"))
    XCTAssertNil(value(chromium, "sid"), "nothing copied back")
    await killAndCheckAgain()
    XCTAssertNil(value(chromium, "sid"), "the mark the level check took holds after a kill")
    XCTAssertNil(value(webKit, "sid"))
  }

  /// Killed after the flush but before the mark was saved: both stores moved and agree, so the next run's check takes
  /// them as level, copies nothing and signs nothing back in.
  func testAKillAfterTheFlushButBeforeTheMarkLeavesBothSignedOut() async {
    await joinedOnDisk()
    let before = defaults.data(forKey: WebKitCookieFollow.marksKey)
    XCTAssertNotNil(before)
    await signOutAndCheck(in: .webkit)
    defaults.set(before, forKey: WebKitCookieFollow.marksKey)  // the mark never saved
    let writes = chromium.importCookiesCalls + webKit.importCookiesCalls
    await killAndCheckAgain()
    XCTAssertEqual(chromium.importCookiesCalls + webKit.importCookiesCalls, writes, "nothing copied")
    XCTAssertNil(value(chromium, "sid"))
    XCTAssertNil(value(webKit, "sid"))
  }

  /// A sign-out copied into WebKit takes its mark like any copy: its writes are deletes, and WebKit not having those
  /// cookies afterwards is the copy done. So a sign-in in Chromium after it with no page load (a script, a request's
  /// answer, an extension, another Mac's cookies) is the one change at the next check, and reaches WebKit: the sign-out's
  /// own copy isn't taken for a change in WebKit, which would copy WebKit's signed-out set back over the sign-in.
  func testASignInAfterASignOutCopiedIntoWebKitStays() async {
    await joinedOnDisk()
    let signedIn = chromium.cookieStores[.shared]?.values.first { $0.name == "sid" }
    XCTAssertNotNil(signedIn)
    _ = await chromium.importCookies([cookie(".example.org", "sid", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
    await runtime.webKitRouting.follow.checkAll()
    XCTAssertNil(value(webKit, "sid"), "the sign-out reached WebKit")
    for (sid, what) in [("in-again", "a new sign-in"), (signedIn?.value ?? "in", "the same cookie as before the sign-out")] {
      var back = signedIn ?? cookie(".example.org", "sid", sid, expires: Date().addingTimeInterval(86_400))
      back.value = sid
      _ = await chromium.importCookies([back], profile: .shared)
      await runtime.webKitRouting.follow.checkAll()
      XCTAssertEqual(value(chromium, "sid"), sid, "\(what) stays in Chromium")
      XCTAssertEqual(value(webKit, "sid"), sid, "and reaches WebKit")
      _ = await chromium.importCookies([cookie(".example.org", "sid", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
      await runtime.webKitRouting.follow.checkAll()
      XCTAssertNil(value(webKit, "sid"), "the next sign-out reached WebKit")
    }
  }

  /// The same the other way: another Mac's sign-out written into Chromium, copied into WebKit with no page of the site
  /// open, then a sign-in in WebKit with no load (a script, a request's answer). WebKit's sign-in is the one change at
  /// the next check and reaches Chromium; with the sign-out's copy taken for a change in WebKit, both stores would read as
  /// changed and the site's last engine, Chromium, would copy its signed-out set over it.
  func testAWebKitSignInAfterAnotherMacsSignOutCopiedIntoWebKitStays() async {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let sid = { (value: String) in
      self.cookie(".example.org", "sid", value, expires: value.isEmpty ? Date(timeIntervalSince1970: 1) : Date().addingTimeInterval(86_400))
    }
    _ = await chromium.importCookies([sid("in")], profile: .shared)
    let tab = await openTab("https://example.org/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "in", "joined")
    runtime.unload(tab)
    await settleFollow()
    let follow = runtime.webKitRouting.follow
    _ = await chromium.importCookies([sid("")], profile: .shared)
    follow.cookiesWritten([sid("")], profile: .shared, in: .chromium)
    await follow.checkAll()
    XCTAssertNil(value(webKit, "sid"), "the sign-out reached WebKit")
    _ = await webKit.importCookies([sid("webkit")], profile: .shared)
    await follow.checkAll()
    XCTAssertEqual(value(webKit, "sid"), "webkit", "WebKit's sign-in stays")
    XCTAssertEqual(value(chromium, "sid"), "webkit", "and reaches Chromium")
  }

  /// Both stores changed since the mark: a sign-in on a Chromium page (the protected, HttpOnly cookie its server's answer
  /// sets) while the site's open WebKit page changed a script cookie of its own. The engine whose protected cookies changed
  /// leads whatever pages are open: the WebKit page gets the sign-in at the next check, with no wait while both are open,
  /// and it stays once the Chromium page closes. A cookie the WebKit page sets during a check isn't overwritten, and the
  /// stores end up level, with nothing copied back and forth after.
  func testASignInOnAChromiumPageReachesTheSitesOpenWebKitPageThatChangedItsOwnCookies() async {
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let later = Date().addingTimeInterval(86_400)
    func site(_ name: String, _ value: String, httpOnly: Bool) -> CookieRecord {
      CookieRecord(domain: ".example.org", name: name, path: "/", value: value, isSecure: true, isHTTPOnly: httpOnly, sameSite: .lax,
                   expiresDate: later)
    }
    _ = await chromium.importCookies([site("sid", "anon", httpOnly: true), site("_ga", "1", httpOnly: false)], profile: .shared)
    _ = await openTab("https://example.org/")
    await settleFollow()
    XCTAssertEqual(value(webKit, "sid"), "anon", "joined")
    let account = await openTab("https://example.org/account")
    let loaded = expectation(description: "the Chromium page loaded")
    runtime.onDocumentLoaded = { id in if id == account.id { loaded.fulfill() } }
    runtime.webKitRouting.open(account, in: .chromium)
    await fulfillment(of: [loaded], timeout: 5)
    runtime.onDocumentLoaded = nil
    await settleFollow()
    XCTAssertEqual(page(account).pageEngine, .chromium)
    let follow = runtime.webKitRouting.follow

    _ = await chromium.importCookies([site("auth", "user", httpOnly: true)], profile: .shared)
    _ = await webKit.importCookies([site("_ga", "2", httpOnly: false)], profile: .shared)
    await follow.checkAll()
    XCTAssertEqual(value(webKit, "auth"), "user", "the open WebKit page gets the sign-in with both pages open")
    XCTAssertEqual(value(chromium, "auth"), "user")

    // Again, the WebKit page setting its cookie once the check has read WebKit's store, then the Chromium page closes.
    _ = await chromium.importCookies([site("auth", "user-2", httpOnly: true)], profile: .shared)
    _ = await webKit.importCookies([site("_ga", "3", httpOnly: false)], profile: .shared)
    let reads = webKit.allCookiesReads
    webKit.cookieSetAfterRead = { n in n == reads + 1 ? site("_ga", "4", httpOnly: false) : nil }
    await follow.checkAll()
    runtime.unload(account)
    await settleFollow()
    await follow.checkAll()
    await follow.checkAll()
    XCTAssertEqual(value(chromium, "auth"), "user-2", "the sign-in stays after its page closed")
    XCTAssertEqual(value(webKit, "auth"), "user-2")
    XCTAssertEqual(value(webKit, "_ga"), "4", "the WebKit page's cookie set during the copy isn't overwritten")
    XCTAssertEqual(value(chromium, "_ga"), "4", "and reaches Chromium: level")
    let writes = chromium.importCookiesCalls + webKit.importCookiesCalls
    await follow.checkAll()
    XCTAssertEqual(chromium.importCookiesCalls + webKit.importCookiesCalls, writes, "nothing copied back and forth")
  }

  /// A copy that deletes and sets (a sign-in that swaps one cookie for another) into a WebKit store that loses it and
  /// reads back empty isn't taken as done for its deletes: the site keeps its old mark, so once the store holds its
  /// cookies again the next check copies Chromium's set into it, rather than taking WebKit's old set for its change and
  /// copying it back over Chromium's.
  func testASwapCopiedIntoAWebKitStoreThatLosesItIsntTakenAsDone() async {
    await joinedOnDisk()
    _ = await chromium.importCookies([cookie(".example.org", "sid", "", expires: Date(timeIntervalSince1970: 1)),
                                      cookie(".example.org", "token", "new", expires: Date().addingTimeInterval(86_400))],
                                     profile: .shared)
    webKit.importCookiesHold = { [webKit] in
      webKit?.coldCookieStores[.shared] = .init(dropsWrites: true, readiedByEngine: false)
      webKit?.importCookiesHold = nil
    }
    await runtime.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(webKit, "sid"), "in", "the store lost the copy")
    webKit.coldCookieStores[.shared] = nil
    await runtime.webKitRouting.follow.checkAll()
    XCTAssertNil(value(chromium, "sid"), "Chromium's sign-in stays as it is")
    XCTAssertEqual(value(chromium, "token"), "new")
    XCTAssertNil(value(webKit, "sid"), "and reaches WebKit")
    XCTAssertEqual(value(webKit, "token"), "new")
  }

  /// A page an engine switch left, frozen, comes back with what the other engine's page changed of its site's cookies
  /// meanwhile: a sign-in in the WebKit page reaches the Chromium page Back brings back before it loads again, and a
  /// change in that Chromium page reaches the WebKit page Forward brings back before it loads again.
  func testAFrozenPageBroughtBackLoadsWithWhatTheOtherEnginesPageChanged() async {
    chromium.canDiscardPages = true
    webKit.canDiscardPages = true
    webKit.webKitPagesCanBeFreed = true
    let row = PagePreference(host: "watch.example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let later = Date().addingTimeInterval(86_400)
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax, expiresDate: later,
                   partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("chromium-1")], profile: .shared)
    let tab = await openTab("https://example.org/a")
    let first = page(tab)
    XCTAssertEqual(first.pageEngine, .chromium)
    first.simulateNavigation(to: URL(string: "https://watch.example.org/1")!, userGesture: true, isRedirect: false)
    await settleFollow()
    let second = page(tab)
    XCTAssertEqual(second.pageEngine, .webkit)
    XCTAssertEqual(value(webKit, "sid"), "chromium-1", "joined")
    runtime.finishEngineSwitch(of: tab)
    XCTAssertTrue(first.state.isDiscarded, "frozen")

    var atLoad: String?
    runtime.onDocumentLoaded = { [unowned self] id in
      guard id == tab.id, atLoad == nil else { return }
      atLoad = self.value(self.page(tab).pageEngine == .webkit ? self.webKit : self.chromium, "sid")
    }
    defer { runtime.onDocumentLoaded = nil }
    // A sign-in in the WebKit page, not reported yet (macOS 27, which reports a page's own changes late), then Back: the
    // page Back leaves is still the site's WebKit page, so the Chromium page's load reads WebKit first.
    await runtime.webKitRouting.follow.checkAll()
    webKit.pageSetCookieUnreported(sid("webkit-2"), profile: .shared)
    runtime.goBack(tab)
    XCTAssertTrue(first.state.isDiscarded, "shown again, it waits for the check before it loads")
    // Coming back, its load waiting for the check, it shows its old document: no page of the site that leads. The
    // latest document's engine does, should both stores have changed.
    XCTAssertEqual(runtime.webKitRouting.follow.lead(site: "example.org", profile: .shared), .webkit)
    await settleFollow()
    XCTAssertTrue(page(tab) === first, "the frozen Chromium page, back")
    XCTAssertEqual(first.loadedURLs.last, URL(string: "https://example.org/a")!)
    XCTAssertEqual(atLoad, "webkit-2", "WebKit's sign-in, before the Chromium page loaded again")

    // A change in the Chromium page, then Forward.
    atLoad = nil
    _ = await chromium.importCookies([sid("chromium-3")], profile: .shared)
    runtime.finishEngineSwitch(of: tab)
    XCTAssertTrue(second.state.isDiscarded, "the page Back left, frozen")
    runtime.goForward(tab)
    await settleFollow()
    XCTAssertTrue(page(tab) === second, "the frozen WebKit page, back")
    XCTAssertEqual(atLoad, "chromium-3", "Chromium's change, before the WebKit page loaded again")
  }

  /// With the switch off, the bar's Try in WebKit still opens the site signed in, and what its WebKit page changes comes
  /// back: the page put back in Chromium (both engines failed) and a new Chromium page of the site load with it.
  func testATryInWebKitWithTheSwitchOffOpensSignedInAndItsChangesComeBack() async {
    runtime.preferences.playProtectedVideoWithWebKit = false
    runtime.webKitRouting.settingChanged()
    XCTAssertFalse(runtime.webKitRouting.isOn)
    let later = Date().addingTimeInterval(86_400)
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax, expiresDate: later,
                   partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("chromium-1")], profile: .shared)
    let tab = await openTab("https://example.org/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .chromium, "off: nothing routes")
    report(tab, chromiumFails)
    runtime.webKitRouting.tryIn(tab, .webkit)
    await settleFollow()
    XCTAssertEqual(page(tab).pageEngine, .webkit, "Try in WebKit, the switch off")
    XCTAssertEqual(value(webKit, "sid"), "chromium-1", "signed in, as in Chromium")

    // A sign-in in the WebKit page; then WebKit fails too, and the page goes back to Chromium.
    _ = await webKit.importCookies([sid("webkit-2")], profile: .shared)
    var atLoad: [UUID: String?] = [:]
    runtime.onDocumentLoaded = { [unowned self] id in
      guard atLoad[id] == nil, let t = self.library.tab(withID: id), self.runtime.browser(for: t)?.pageEngine == .chromium else { return }
      atLoad[id] = self.value(self.chromium, "sid")
    }
    defer { runtime.onDocumentLoaded = nil }
    report(tab, webKitFails)
    await settleFollow()
    XCTAssertEqual(page(tab).pageEngine, .chromium, "both failed: back in Chromium")
    XCTAssertEqual(atLoad[tab.id], "webkit-2", "with the WebKit page's sign-in")

    // A sign-out in WebKit (the page put back, a WebKit page of the site again by its Try), then a new Chromium page.
    report(tab, chromiumFails)
    runtime.webKitRouting.tryIn(tab, .webkit)
    await settleFollow()
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    _ = await webKit.importCookies([CookieRecord(domain: ".example.org", name: "sid", path: "/", value: "", isSecure: false, sameSite: .lax,
                                                 expiresDate: Date(timeIntervalSince1970: 1), partitionKey: nil)], profile: .shared)
    // WebKit reports the change (a turn later) before the page opens; one reported after a load decided to go is the
    // reports' own delay.
    await settleFollow()
    let other = await openTab("https://example.org/b")
    XCTAssertEqual(page(other).pageEngine, .chromium)
    XCTAssertEqual(atLoad[other.id], .some(nil), "the sign-out reached Chromium before its page loaded")
  }

  /// An error card stays while a WebKit page's link away waits for its site's cookies: the wait comes before the request,
  /// and the card goes only once the next document has something to show (`errorHolds`), never at the wait.
  func testAnErrorCardStaysWhileALinkAwayWaitsForItsSitesCookies() async {
    // Both sites open in WebKit: the link stays in the page, and waits there for example.net's join.
    for host in ["example.org", "example.net"] {
      let row = PagePreference(host: host)
      row.engine = .webkit
      library.addPagePreference(row)
    }
    let tab = await openTab("https://example.org/")
    let k = page(tab)
    XCTAssertEqual(k.pageEngine, .webkit)
    k.simulateLoadError(code: -105, url: URL(string: "https://example.org/gone")!)
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105)
    let read = LoadGate()
    webKit.allCookiesHold = { await read.wait() }
    k.simulateNavigation(to: URL(string: "https://example.net/")!, userGesture: true, isRedirect: false)
    XCTAssertEqual(k.heldRequests, 1, "the link waits for example.net's cookies")
    await drainWork()
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105, "the card stays meanwhile")
    read.open()
    webKit.allCookiesHold = nil
    await settleFollow()
    XCTAssertEqual(k.heldRequests, 0)
    XCTAssertEqual(k.loadedURLs.last, URL(string: "https://example.net/")!)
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
    await settleFollow()
    XCTAssertEqual(page(chromiumTab).pageEngine, .webkit, "the site's Engine moves it")
    runtime.webKitRouting.tryIn(chromiumTab, .chromium)
    await settleFollow()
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
    let first = await openTab("https://example.org/")
    XCTAssertEqual(value(webKit, "session"), "v")
    runtime.unload(first)
    // The next run: WebKit lost its session cookies at quit; the marks come back from the account's settings.
    _ = await webKit.importCookies([cookie(".example.org", "session", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
    let nextRun = TabRuntime(engine: routing, library: library, actions: actions, preferences: runtime.preferences, history: nil)
    XCTAssertTrue(nextRun.webKitRouting.follow.isJoined(site: "example.org", profile: .shared))
    nextRun.webKitRouting.follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .webkit)
    await nextRun.webKitRouting.follow.checkAll()
    XCTAssertEqual(value(chromium, "session"), "v", "WebKit's losing it isn't a sign-out")
    let url = URL(string: "https://example.org/again")!
    XCTAssertTrue(nextRun.webKitRouting.follow.needsWork(for: url, profile: .shared, in: .webkit))
    await nextRun.webKitRouting.follow.ready(for: url, profile: .shared, in: .webkit)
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
    let first = await openTab("https://example.org/")
    XCTAssertEqual(value(webKit, "kept"), "v")
    runtime.unload(first)
    webKit.coldCookieStores[.shared] = .init()
    let nextRun = TabRuntime(engine: routing, library: library, actions: actions, preferences: runtime.preferences, history: nil)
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
    await nextRun.webKitRouting.follow.ready(for: url, profile: .shared, in: .webkit)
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
    let first = await openTab("https://example.org/")
    XCTAssertEqual(value(webKit, "kept"), "v")
    runtime.unload(first)
    // The site's data cleared in both engines, then a sign-in in a Chromium page of it.
    for engine in [chromium!, webKit!] {
      _ = await engine.importCookies([cookie(".example.org", "kept", "", expires: Date(timeIntervalSince1970: 1))], profile: .shared)
    }
    _ = await chromium.importCookies([cookie(".example.org", "sid", "new", expires: year)], profile: .shared)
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
    let read = LoadGate()
    let reading = LoadGate()
    chromium.allCookiesHold = { reading.open(); await read.wait() }
    runtime.webKitRouting.tryIn(tab, .webkit)
    await reading.wait()
    let held = page(tab)
    XCTAssertEqual(held.pageEngine, .webkit)
    XCTAssertEqual(held.heldRequests, 1, "the copy is waiting on Chromium's read")
    held.simulateUncommittedLoadEnd()
    held.simulateTitleChange("about:blank")
    XCTAssertTrue(tab.liveState.loadState.isLoading, "still loading: the page's load hasn't gone yet")
    XCTAssertEqual(tab.title, title)
    XCTAssertEqual(held.loadedURLs, [])
    chromium.allCookiesHold = nil
    read.open()
    await settleFollow()
    XCTAssertEqual(held.loadedURLs, [URL(string: "https://example.org/")!])
    XCTAssertEqual(value(webKit, "sid"), "v", "its cookies first")
    XCTAssertFalse(tab.liveState.loadState.isLoading, "then it loads and ends")
  }

  /// A copy that never ends (a store that doesn't answer) holds a page's load at most `loadWait`: then it loads as
  /// things are.
  func testACopyThatNeverEndsHoldsTheLoadOnlyAWhile() async {
    _ = await chromium.importCookies([cookie(".example.org", "sid")], profile: .shared)
    let tab = await openTab("https://example.org/")
    runtime.webKitRouting.follow.loadWaitSleep = { _ in }
    let never = LoadGate()
    chromium.allCookiesHold = { await never.wait() }
    runtime.webKitRouting.tryIn(tab, .webkit)
    await drainUntil("it loaded without waiting longer") { !page(tab).loadedURLs.isEmpty }
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    XCTAssertEqual(page(tab).loadedURLs, [URL(string: "https://example.org/")!], "it loaded without waiting longer")
    XCTAssertFalse(tab.liveState.loadState.isLoading)
    chromium.allCookiesHold = nil
    never.open()
    await settleFollow()
  }

  /// A WebKit load waits only while something goes into WebKit's store for it: a site with nothing in Chromium loads
  /// while WebKit's store is still being read, and its join ends after; one with a cookie in Chromium waits for WebKit's
  /// read and the copy.
  func testAWebKitLoadWaitsOnlyForWhatGoesIntoWebKit() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let live = await openTab("https://example.com/")
    _ = await chromium.importCookies([cookie(".example.org", "sid")], profile: .shared)
    let read = LoadGate()
    webKit.allCookiesHold = { await read.wait() }
    final class Done { var value = false }
    func load(_ url: String) -> (Task<Void, Never>, Done) {
      let done = Done()
      let task = Task { @MainActor in
        await follow.ready(for: URL(string: url)!, profile: .shared, in: .webkit)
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
    await settleFollow()
    XCTAssertTrue(follow.isJoined(site: "example.net", profile: .shared), "and example.net's join ended")
  }

  /// A new WebKit page starts at once, while its site's check runs: only its first request waits (at WebKit's policy
  /// answer), and the cookie copied from Chromium is in the page's store when that request goes.
  func testANewWebKitPageStartsAtOnceAndItsFirstRequestCarriesTheCopiedCookie() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    let live = await openTab("https://example.com/")
    _ = routing.webKitEngine()
    let read = LoadGate()
    webKit.allCookiesHold = { await read.wait() }
    let tab = openTabImmediately("https://www.netflix.com/watch/1")
    for _ in 0..<20 { await Task.yield() }
    await drainMainQueue()
    XCTAssertEqual(page(tab).heldRequests, 1, "the page started; its request waits for the check")
    XCTAssertTrue(page(tab).loadedURLs.isEmpty)
    read.open()
    await settleFollow()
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
    await settleFollow()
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

  /// A Chromium load of a joined site goes at once while WebKit's store is known unchanged since the site's mark (no
  /// change reported or written there since), without waiting for WebKit's read, which can take seconds while no WebKit
  /// page is on screen; the check still runs after it. Once WebKit reports a change, the next load waits for the read and
  /// goes with the cookie. WebKit reports a page's own change late (macOS 27) or not at all (macOS 15 and 26), so any
  /// WebKit page of the site open since the mark makes it wait as well: on screen, the one an engine switch leaves,
  /// hidden, or one closed just before the load, whose read lets the load after it go at once again.
  func testAChromiumLoadGoesAtOnceWhileWebKitIsKnownUnchangedAndWaitsAfterAReport() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("v")], profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await follow.ready(for: url, profile: .shared, in: .chromium)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await settleFollow()
    // A WebKit page of the site loaded since the mark: a check takes it again, the page gone.
    await follow.checkAll()
    final class Done { var value = false }
    func load() -> (Task<Void, Never>, Done) {
      let done = Done()
      return (Task { @MainActor in await follow.ready(for: url, profile: .shared, in: .chromium); done.value = true }, done)
    }
    let read = LoadGate()
    webKit.allCookiesHold = { await read.wait() }
    XCTAssertTrue(follow.needsWork(for: url, profile: .shared, in: .chromium), "WebKit loaded the site last")
    let (quiet, quietDone) = load()
    await quiet.value
    XCTAssertTrue(quietDone.value, "nothing changed in WebKit: the load goes while WebKit's store is read")
    // A page's own load: its request goes as the page is made, not a main-thread turn later.
    let quietPage = openTabImmediately(url.absoluteString)
    XCTAssertEqual(page(quietPage).loadedURLs, [url], "nothing changed in WebKit: the page's request goes at once")
    runtime.unload(quietPage)

    // WebKit reports a change just before the next load: it waits for the read and goes with the cookie.
    webKit.allCookiesHold = nil
    read.open()
    await settleFollow()
    let next = LoadGate()
    webKit.allCookiesHold = { await next.wait() }
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    _ = await webKit.importCookies([sid("signed-out")], profile: .shared)
    await drainWork()
    let (changed, changedDone) = load()
    for _ in 0..<20 { await Task.yield() }
    await drainMainQueue()
    XCTAssertFalse(changedDone.value, "a change came: the load waits for WebKit's read")
    next.open()
    await changed.value
    XCTAssertEqual(value(chromium, "sid"), "signed-out", "and goes with WebKit's cookie")
    webKit.allCookiesHold = nil
    await settleFollow()

    // A page's own change goes unreported (macOS 15 and 26) or is reported late (macOS 27): a WebKit page of the site
    // open since the mark holds the load too.
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let webKitPage = await openTab("https://example.org/")
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    webKit.pageSetCookieUnreported(sid("again"), profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .chromium)
    XCTAssertEqual(value(chromium, "sid"), "again", "a WebKit page was open: it waited for the read")
    // Marked while it's open; it signs out unreported and closes just before the next Chromium load.
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await follow.checkAll()
    webKit.pageSetCookieUnreported(sid("out"), profile: .shared)
    runtime.unload(webKitPage)
    XCTAssertFalse(follow.goesAtOnce(for: url, profile: .shared, in: .chromium), "a WebKit page was open since the mark")
    await follow.ready(for: url, profile: .shared, in: .chromium)
    XCTAssertEqual(value(chromium, "sid"), "out", "the load went with the sign-out")

    // A WebKit page of the site on screen signs out, not yet reported: the load waits for the read.
    let shown = await openTab("https://example.org/")
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await follow.checkAll()
    runtime.setVisibleTabs([shown])
    webKit.pageSetCookieUnreported(sid("out-27"), profile: .shared)
    XCTAssertFalse(follow.goesAtOnce(for: url, profile: .shared, in: .chromium), "a WebKit page of the site is on screen")
    // The page an engine switch leaves, no longer the tab's but live under the switch's cover, holds it as well: the
    // switch's own Chromium load goes with the sign-out.
    runtime.setVisibleTabs([])
    runtime.switchEngine(shown, to: .chromium, url: url)
    XCTAssertFalse(follow.goesAtOnce(for: url, profile: .shared, in: .chromium), "the page the switch leaves is the site's")
    await settleFollow()
    await follow.checkAll()
    XCTAssertEqual(value(chromium, "sid"), "out-27", "the switch's load went with the sign-out")
    runtime.finishEngineSwitch(of: shown)
    runtime.unload(shown)
    // A hidden one holds it too: a change it made within WebKit's report delay would otherwise go with the load as the
    // old cookie.
    let hidden = await openTab("https://example.org/")
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await follow.checkAll()
    runtime.setVisibleTabs([])
    webKit.pageSetCookieUnreported(sid("out-hidden"), profile: .shared)
    XCTAssertFalse(follow.goesAtOnce(for: url, profile: .shared, in: .chromium), "a hidden WebKit page of the site is open")
    await follow.ready(for: url, profile: .shared, in: .chromium)
    XCTAssertEqual(value(chromium, "sid"), "out-hidden", "the load read WebKit and went with the sign-in")
    // It signs out, not yet reported, and closes just before the next Chromium load: a WebKit page of the site was open
    // since the mark, so the load reads WebKit and goes with the sign-out, though none is open now and the site last
    // loaded in Chromium.
    webKit.pageSetCookieUnreported(sid("out-closed"), profile: .shared)
    runtime.unload(hidden)
    await follow.ready(for: url, profile: .shared, in: .chromium)
    XCTAssertEqual(value(chromium, "sid"), "out-closed", "the load after the page closed read WebKit")
    // That read's mark had no WebKit page of the site open: the load after it goes at once.
    XCTAssertFalse(follow.needsWork(for: url, profile: .shared, in: .chromium), "the next load has nothing to wait for")
    // A WebKit page of the site loads it (the site last loaded in WebKit) and closes: the first Chromium load after it
    // reads, and once that read took the mark again with no WebKit page of the site open, the next goes at once.
    let last = await openTab("https://example.org/")
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await follow.checkAll()
    runtime.unload(last)
    XCTAssertFalse(follow.goesAtOnce(for: url, profile: .shared, in: .chromium), "a WebKit page of the site was open since the mark")
    await follow.checkAll()
    XCTAssertTrue(follow.goesAtOnce(for: url, profile: .shared, in: .chromium), "no WebKit page of the site open since the mark")
    await follow.checkAll()
  }

  /// A follow check never reads a site another Mac's set is halfway through writing: a Chromium load's check that starts
  /// while live sync writes a site's set into WebKit's store cookie by cookie waits for that wave (the profile's cookie
  /// turn, `CookieTurns`), and the load goes with a whole set, never half of each.
  func testALoadsCheckDuringAnotherMacsWriteWaitsForItsWaveAndGoesWithAWholeSet() async throws {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    func cookie(_ name: String, _ value: String, _ domain: String = ".example.org") -> CookieRecord {
      CookieRecord(domain: domain, name: name, path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([cookie("sid", "a1"), cookie("tok", "a1")], profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await settleFollow()
    XCTAssertEqual(value(webKit, "tok"), "a1", "joined: WebKit has the site's set")
    // Another site changed in WebKit: the next Chromium load of this one waits for its check.
    _ = await webKit.importCookies([cookie("x", "1", ".example.net")], profile: .shared)
    await settleFollow()
    let profile = try XCTUnwrap(library.profiles.first)
    let cookies = LiveCookies(stores: [.chromium: EngineCookieStore(engine: routing),
                                       .webkit: EngineCookieStore(engine: routing, pageEngine: .webkit, routing: routing)])
    cookies.turns = runtime.webKitRouting.cookieTurns
    cookies.opensIn = { _, _ in .webkit }
    var plan = LiveApplyPlan()
    plan.upserts[LiveCookies.key(profileKey: LiveCookies.profileKey(profile), site: "example.org")] =
      [LiveCookies.field: .array([cookie("sid", "a2"), cookie("tok", "a2")].map(LiveCookies.value))]
    final class AtLoad { var value: [String?]?; var load: Task<Void, Never>? }
    let atLoad = AtLoad()
    webKit.afterEachImportedCookie = { [unowned self] in
      self.webKit.afterEachImportedCookie = nil
      // Halfway: WebKit has one of the two new cookies. A Chromium page of the site loads now.
      atLoad.load = Task { @MainActor in
        await follow.ready(for: url, profile: .shared, in: .chromium)
        atLoad.value = [self.value(self.chromium, "sid"), self.value(self.chromium, "tok")]
      }
      for _ in 0..<2000 where atLoad.value == nil { await Task.yield() }
    }
    _ = await cookies.apply(plan, profiles: library.profiles)
    await atLoad.load?.value
    let carried = try XCTUnwrap(atLoad.value, "the load went")
    XCTAssertTrue(carried == ["a1", "a1"] || carried == ["a2", "a2"], "the load went with a whole set, not half of each: \(carried)")

    // With nothing else changed in WebKit, a Chromium load of the site asking while the next set is being written doesn't
    // go at once with WebKit's old set: it waits for the wave and goes with the new one.
    await settleFollow()
    await follow.checkAll()
    var next = LiveApplyPlan()
    next.upserts[LiveCookies.key(profileKey: LiveCookies.profileKey(profile), site: "example.org")] =
      [LiveCookies.field: .array([cookie("sid", "a3"), cookie("tok", "a3")].map(LiveCookies.value))]
    let atNext = AtLoad()
    webKit.importCookiesHold = { [unowned self] in
      self.webKit.importCookiesHold = nil
      XCTAssertFalse(follow.goesAtOnce(for: url, profile: .shared, in: .chromium), "a set is being written into WebKit")
      atNext.load = Task { @MainActor in
        await follow.ready(for: url, profile: .shared, in: .chromium)
        atNext.value = [self.value(self.chromium, "sid"), self.value(self.chromium, "tok")]
      }
      for _ in 0..<2000 where atNext.value == nil { await Task.yield() }
    }
    _ = await cookies.apply(next, profiles: library.profiles)
    await atNext.load?.value
    XCTAssertEqual(try XCTUnwrap(atNext.value, "the load went"), ["a3", "a3"], "it went with the new set")
  }

  /// A store call that never answers holds the profile's cookie turn only until its lease ends (`CookieTurns.lease`, 10
  /// s): live sync's read goes then, and the follow check's late answer writes and marks nothing.
  func testAFollowCheckWhoseReadNeverAnswersHoldsTheStoresUntilItsLeaseAndThenWritesNothing() async throws {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("in")], profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await settleFollow()
    _ = await webKit.importCookies([sid("out")], profile: .shared)
    await settleFollow()
    let time = VirtualTime()
    runtime.webKitRouting.cookieTurns.sleep = { await time.sleep($0) }
    // The follow's next check reads WebKit's store, which never answers.
    let never = LoadGate()
    let reads = webKit.allCookiesReads
    webKit.allCookiesHold = { await never.wait() }
    let checking = Task { await follow.checkAll() }
    for _ in 0..<2000 where webKit.allCookiesReads == reads { await Task.yield() }
    XCTAssertGreaterThan(webKit.allCookiesReads, reads, "the check reads WebKit's store")
    webKit.allCookiesHold = nil
    let cookies = LiveCookies(stores: [.chromium: EngineCookieStore(engine: routing),
                                       .webkit: EngineCookieStore(engine: routing, pageEngine: .webkit, routing: routing)])
    cookies.turns = runtime.webKitRouting.cookieTurns
    final class Read { var whole: Bool? }
    let read = Read()
    Task { @MainActor in read.whole = await cookies.read(profiles: self.library.profiles, base: { _ in nil }).whole }
    await time.advance(by: .seconds(9))
    XCTAssertNil(read.whole, "live sync's read waits for the check's turn")
    await time.advance(by: .seconds(1))
    for _ in 0..<2000 where read.whole == nil { await Task.yield() }
    XCTAssertEqual(read.whole, true, "and goes once its lease ended")
    never.open()
    await checking.value
    // Leases on the real clock again (a finished virtual clock would end each at once).
    runtime.webKitRouting.cookieTurns.sleep = { try? await Task.sleep(for: $0) }
    time.finish()
    XCTAssertEqual(value(chromium, "sid"), "in", "the check's late answer wrote nothing")
    // Nor marked anything: the next check copies WebKit's sign-out.
    await follow.checkAll()
    XCTAssertEqual(value(chromium, "sid"), "out")
  }

  /// A Chromium load that waits behind a check of its site (one of every site) asks the at-once rule again once it has
  /// the turn: a load whose site that check left level, with nothing reported in WebKit since, goes with no read of its
  /// own (a hidden page's WebKit read can take seconds). It reads when WebKit reported a change while it waited.
  func testALoadWaitingBehindACheckOfItsSiteReadsAgainOnlyWhenWebKitChanged() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("in")], profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await settleFollow()
    await follow.checkAll()
    struct Case { let name: String; let changesWhileWaiting: Bool; let reads: Bool }
    let cases = [
      Case(name: "WebKit unchanged", changesWhileWaiting: false, reads: false),
      Case(name: "WebKit changed while it waited", changesWhileWaiting: true, reads: true),
    ]
    for (index, row) in cases.enumerated() {
      // A hidden WebKit page of the site loaded (the one whose changes follow): the site last loaded in WebKit.
      follow.documentCommitted(url, profile: .shared, engine: .webkit)
      await settleFollow()
      // What a check of every site reads for one WebKit change, with no load.
      _ = await webKit.importCookies([sid("base\(index)")], profile: .shared)
      await settleFollow()
      var reads = webKit.allCookiesReads
      await follow.checkAll()
      let checkReads = webKit.allCookiesReads - reads
      // The same check, its WebKit read held, and a Chromium load of the site meanwhile: WebKit changed since the mark,
      // so the load waits for the turn.
      _ = await webKit.importCookies([sid("held\(index)")], profile: .shared)
      await settleFollow()
      let read = LoadGate()
      webKit.allCookiesHold = { await read.wait() }
      reads = webKit.allCookiesReads
      let checking = Task { await follow.checkAll() }
      for _ in 0..<2000 where webKit.allCookiesReads == reads { await Task.yield() }
      final class Done { var value = false }
      let done = Done()
      let loading = Task { @MainActor in
        await follow.ready(for: url, profile: .shared, in: .chromium)
        done.value = true
      }
      for _ in 0..<200 { await Task.yield() }
      XCTAssertFalse(done.value, "\(row.name): the load waits for the check's turn")
      if row.changesWhileWaiting { _ = await webKit.importCookies([sid("late\(index)")], profile: .shared) }
      webKit.allCookiesHold = nil
      read.open()
      await checking.value
      await loading.value
      await settleFollow()
      let extra = webKit.allCookiesReads - reads - checkReads
      if row.reads {
        XCTAssertGreaterThan(extra, 0, "\(row.name): the load reads the stores itself")
      } else {
        XCTAssertEqual(extra, 0, "\(row.name): the load goes with no read of its own")
      }
      let latest = row.changesWhileWaiting ? "late\(index)" : "held\(index)"
      XCTAssertEqual(value(chromium, "sid"), latest, "\(row.name): Chromium has WebKit's latest set")
      XCTAssertEqual(value(webKit, "sid"), latest, row.name)
    }
  }

  /// A Chromium load of a level site that goes at once, while a hidden WebKit page of another site changes a cookie
  /// 40 ms later (WebKit's reports name only the profile): the load's answer rotates the session in Chromium, and the
  /// new session ends up in both engines. WebKit's set of the site didn't change, so nothing copies it back.
  func testAChromiumSessionRotatedWhileAnotherSitesWebKitCookieChangesEndsUpInBothEngines() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    func cookie(_ domain: String, _ name: String, _ value: String) -> CookieRecord {
      CookieRecord(domain: domain, name: name, path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([cookie(".example.org", "sid", "in")], profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await settleFollow()
    await follow.checkAll()
    XCTAssertTrue(follow.goesAtOnce(for: url, profile: .shared, in: .chromium), "the level site's load goes at once")
    _ = await webKit.importCookies([cookie(".other.net", "pref", "x")], profile: .shared)
    await settleFollow()
    // The load's answer rotates the session in Chromium; its document commits.
    _ = await chromium.importCookies([cookie(".example.org", "sid", "rotated")], profile: .shared)
    follow.documentCommitted(url, profile: .shared, engine: .chromium)
    await settleFollow()
    await follow.checkAll()
    await settleFollow()
    XCTAssertEqual(value(chromium, "sid"), "rotated", "Chromium keeps its new session")
    XCTAssertEqual(value(webKit, "sid"), "rotated", "and WebKit has it")
  }

  /// A waiting Chromium load's re-ask with the turn takes the same rule as the first ask: an engine switch to Chromium
  /// that joins its check leaves a WebKit page of the site, which signed out just before (not reported yet), so the
  /// check reads, and both loads go with the sign-out.
  func testALoadJoiningAWaitingCheckWhileLeavingAWebKitPageOfTheSiteReads() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("in")], profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    await settleFollow()
    await follow.checkAll()
    // A WebKit page of the site, which an engine switch leaves.
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let shown = await openTab("https://example.org/")
    runtime.setVisibleTabs([])
    await follow.checkAll()
    await settleFollow()
    // A WebKit change; a check of every site reads it with its WebKit read held, and a Chromium load of the site waits
    // behind it.
    _ = await webKit.importCookies([sid("held")], profile: .shared)
    await settleFollow()
    let read = LoadGate()
    webKit.allCookiesHold = { await read.wait() }
    let reads = webKit.allCookiesReads
    let checking = Task { await follow.checkAll() }
    for _ in 0..<2000 where webKit.allCookiesReads == reads { await Task.yield() }
    let first = Task { @MainActor in await follow.ready(for: url, profile: .shared, in: .chromium) }
    for _ in 0..<200 { await Task.yield() }
    // As that check takes its marks, the WebKit page signs out, unreported, and its tab switches to Chromium: the
    // switch's load joins.
    var switched = false
    follow.whileMarking = {
      follow.whileMarking = nil
      self.webKit.pageSetCookieUnreported(sid("out"), profile: .shared)
      self.runtime.switchEngine(shown, to: .chromium, url: url)
      switched = true
      for _ in 0..<200 { await Task.yield() }
    }
    webKit.allCookiesHold = nil
    read.open()
    await checking.value
    await first.value
    await settleFollow()
    await follow.checkAll()
    XCTAssertTrue(switched, "the switch's load joined")
    XCTAssertEqual(value(chromium, "sid"), "out", "the joined check read WebKit: the loads went with the sign-out")
    runtime.finishEngineSwitch(of: shown)
    runtime.unload(shown)
  }

  /// A check's marks are worked out off the main thread and kept only if each site's mark is still the one the check
  /// started from: a site forgotten meanwhile (its profile's data deleted) doesn't get its mark back.
  func testAMarkWorkedOutWhileItsSiteIsForgottenIsntKept() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    _ = await chromium.importCookies([CookieRecord(domain: ".example.org", name: "sid", path: "/", value: "v", isSecure: false,
                                                   sameSite: .lax, expiresDate: nil, partitionKey: nil)], profile: .shared)
    follow.whileMarking = { follow.forget(site: "example.org", profile: .shared) }
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.whileMarking = nil
    XCTAssertEqual(value(webKit, "sid"), "v", "the join copied the cookie")
    XCTAssertFalse(follow.isJoined(site: "example.org", profile: .shared), "and its mark, forgotten meanwhile, wasn't kept")
    await follow.ready(for: url, profile: .shared, in: .webkit)
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared), "the next load joins it again")
  }

  /// A Chromium load that joins a check under way whose WebKit read began before WebKit's latest change doesn't go with
  /// that check: it waits for it to end, then for a check of its own, and goes with the change.
  func testALoadJoiningACheckWhoseReadPredatesAReportWaitsForItsOwn() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    let sid = { (value: String) in
      CookieRecord(domain: ".example.org", name: "sid", path: "/", value: value, isSecure: false, sameSite: .lax,
                   expiresDate: Date().addingTimeInterval(3600), partitionKey: nil)
    }
    _ = await chromium.importCookies([sid("v")], profile: .shared)
    await follow.ready(for: url, profile: .shared, in: .webkit)
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    // A change of another site in WebKit: the next load can't take WebKit as unchanged, so it starts a check.
    _ = await webKit.importCookies([CookieRecord(domain: ".example.net", name: "x", path: "/", value: "1", isSecure: false,
                                                 sameSite: .lax, expiresDate: nil, partitionKey: nil)], profile: .shared)
    await settleFollow()
    let chromiumLast = LoadGate()
    chromium.allCookiesHold = { await chromiumLast.wait() }
    let first = Task { await follow.ready(for: url, profile: .shared, in: .chromium) }
    for _ in 0..<20 { await Task.yield() }
    await drainMainQueue()
    // WebKit's read is in; the site signs out in WebKit before the check goes on.
    _ = await webKit.importCookies([sid("signed-out")], profile: .shared)
    await drainWork()
    final class Done { var value = false }
    let done = Done()
    let second = Task { @MainActor in await follow.ready(for: url, profile: .shared, in: .chromium); done.value = true }
    for _ in 0..<20 { await Task.yield() }
    chromiumLast.open()
    chromium.allCookiesHold = nil
    await first.value
    await second.value
    XCTAssertTrue(done.value)
    XCTAssertEqual(value(chromium, "sid"), "signed-out", "the joining load waited for a check that read the sign-out")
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
    let held = LoadGate(), writing = LoadGate()
    chromium.importCookiesHold = { writes += 1; if writes == 1 { writing.open(); await held.wait() } }
    let copying = Task { await follow.ready(for: org, profile: .shared, in: .chromium) }
    await writing.wait()
    XCTAssertEqual(writes, 1, "the follow's own Chromium write is under way")
    _ = await routing.importCookies([plain(".example.net", "other-mac")], profile: .shared, in: .chromium)
    held.open()
    await copying.value
    chromium.importCookiesHold = nil
    XCTAssertEqual(chromium.cookieStores[.shared]?.values.first { $0.domain == ".example.org" }?.value, "webkit")
    XCTAssertTrue(follow.needsWork(for: net, profile: .shared, in: .webkit), "example.net's next WebKit load checks it")
  }

  /// A copy into WebKit still under way when its load stops waiting (`loadWait`): the page's request goes, and a cookie
  /// its answer sets isn't overwritten by the copy, while the rest of the copy is still written. The site keeps its old
  /// mark, nothing of the copy reaches live sync's check half done (which runs `checkAll` first), and the next check
  /// gives Chromium the page's cookie with the rest.
  func testACopyPastTheLoadsWaitLeavesThePagesOwnCookieAndCompletesTheRest() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let url = URL(string: "https://example.org/a")!
    let row = PagePreference(host: "example.org")
    row.engine = .webkit
    library.addPagePreference(row)
    let c = { (name: String, value: String) in self.cookie(".example.org", name, value, expires: Date().addingTimeInterval(86_400)) }
    _ = await chromium.importCookies([c("sid", "in"), c("theme", "light")], profile: .shared)
    let tab = await openTab("https://example.org/")
    XCTAssertEqual(value(webKit, "theme"), "light", "joined")
    // A Chromium page of the site signs in anew and changes the theme.
    _ = await chromium.importCookies([c("sid", "chromium"), c("theme", "dark")], profile: .shared)
    follow.documentCommitted(url, profile: .shared, engine: .chromium)
    runtime.unload(tab)
    let marks = defaults.data(forKey: WebKitCookieFollow.marksKey)
    // The load's wait runs out while the copy's write into WebKit is held.
    let held = LoadGate(), writing = LoadGate(), waitOver = LoadGate()
    follow.loadWaitSleep = { _ in await waitOver.wait() }
    webKit.importCookiesHold = {
      writing.open()
      await held.wait()
    }
    let loading = Task { await follow.ready(for: url, profile: .shared, in: .webkit) }
    await writing.wait()
    waitOver.open()
    await loading.value
    // The page's request went; its answer signs it in anew in WebKit before the held copy writes.
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    webKit.pageSetCookieUnreported(c("sid", "webkit-new"), profile: .shared)
    webKit.importCookiesHold = nil
    let syncCheck = Task { await follow.checkAll() }
    held.open()
    await syncCheck.value
    XCTAssertEqual(value(webKit, "sid"), "webkit-new", "the page's own sign-in stays")
    XCTAssertEqual(value(webKit, "theme"), "dark", "the rest of the copy was written")
    XCTAssertEqual(value(chromium, "sid"), "webkit-new", "the check after it gave Chromium the page's sign-in")
    XCTAssertEqual(value(chromium, "theme"), "dark")
    XCTAssertNotEqual(defaults.data(forKey: WebKitCookieFollow.marksKey), marks, "and marked the level stores")
  }

  /// The warm-up stops with the follow (an account's profiles closing), and one whose account closed meanwhile reads
  /// nothing.
  func testTheWarmUpEndsWithItsAccount() async {
    let follow = runtime.webKitRouting.follow
    _ = await chromium.importCookies([cookie(".example.org", "sid")], profile: .shared)
    let live = await openTab("https://example.com/")
    _ = routing.webKitEngine()
    await follow.ready(for: URL(string: "https://example.org/")!, profile: .shared, in: .webkit)
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    follow.startOverAsANewRun()
    follow.warmUpDelay = .zero
    let reads = chromium.allCookiesReads
    // Stopped before it ran.
    routing.onWebKitMade?()
    XCTAssertTrue(follow.warmUpStarted)
    follow.stop()
    await settleFollow()
    XCTAssertEqual(chromium.allCookiesReads, reads, "a stopped warm-up reads nothing")
    // Another account's profiles open before it runs (a new run's follow: a stopped one starts nothing).
    follow.startOverAsANewRun()
    routing.onWebKitMade?()
    routing.openProfiles(ofAccount: "another")
    await settleFollow()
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

  /// Chromium's read says which of its cookies are partitioned (patch 0119): a join copies the site's Secure cookies into
  /// WebKit with no Chromium page open to ask, and leaves its partitioned ones (another site's pages') out.
  func testAJoinCopiesSecureCookiesWithNoChromiumPageAndLeavesPartitionedOnesOut() async {
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    var partitioned = cookie(".example.org", "embedded")
    partitioned.partitionKey = "https://example.com"
    _ = await chromium.importCookies([cookie(".example.org", "sid"), partitioned], profile: .shared)
    let pages = runtime.liveBrowsers().count
    await follow.ready(for: URL(string: "https://example.org/")!, profile: .shared, in: .webkit)
    await settleFollow()
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    XCTAssertEqual(webKit.cookieStores[.shared].map { Set($0.values.map(\.name)) }, ["sid"], "the Secure one, not the partitioned one")
    XCTAssertEqual(runtime.liveBrowsers().count, pages, "and no page was made to read Chromium's")
  }

  /// An engine whose read can't tell partitioned cookies (no patch 0119) leaves every Secure cookie out of the follow,
  /// in both stores: none of Chromium's goes into WebKit, and a change in WebKit neither copies its own Secure cookies into
  /// Chromium nor deletes Chromium's for lacking in WebKit. The rest still follow both ways.
  func testWithoutPartitionsSecureCookiesStayOutOfTheFollowInBothStores() async {
    chromium.knowsPartitions = false
    let follow = runtime.webKitRouting.follow
    _ = routing.webKitEngine()
    let later = Date().addingTimeInterval(86_400)
    func plain(_ name: String, _ value: String) -> CookieRecord {
      CookieRecord(domain: ".example.org", name: name, path: "/", value: value, isSecure: false, sameSite: .lax, expiresDate: later, partitionKey: nil)
    }
    _ = await chromium.importCookies([cookie(".example.org", "sid", "chromium", expires: later), plain("theme", "light")], profile: .shared)
    await follow.ready(for: URL(string: "https://example.org/")!, profile: .shared, in: .webkit)
    await settleFollow()
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    XCTAssertEqual(value(webKit, "theme"), "light", "the plain cookie goes into WebKit")
    XCTAssertNil(value(webKit, "sid"), "the Secure one doesn't")
    // A sign-in in WebKit, with a plain cookie of its own.
    _ = await webKit.importCookies([cookie(".example.org", "webkit-sid", "w", expires: later), plain("theme", "dark")], profile: .shared)
    follow.documentCommitted(URL(string: "https://example.org/")!, profile: .shared, engine: .webkit)
    await follow.checkAll()
    XCTAssertEqual(value(chromium, "theme"), "dark", "WebKit's plain change reaches Chromium")
    XCTAssertEqual(value(chromium, "sid"), "chromium", "Chromium's Secure cookie isn't deleted for lacking in WebKit")
    XCTAssertNil(value(chromium, "webkit-sid"), "and WebKit's Secure one doesn't come over")
    XCTAssertNil(value(webKit, "sid"))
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
    await follow.ready(for: url, profile: .shared, in: .webkit)
    // Nothing of example.org in Chromium: its load went before its join ended.
    await settleFollow()
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    XCTAssertFalse(follow.needsWork(for: URL(string: "https://example.net/")!, profile: .shared, in: .chromium), "another site")
    follow.documentCommitted(url, profile: .shared, engine: .webkit)
    XCTAssertTrue(follow.needsWork(for: url, profile: .shared, in: .chromium), "the joined site, last loaded in WebKit")
  }

  /// Two pages entering a site at once share one join: one import into WebKit's store, then both load.
  func testTwoFirstEntriesShareOneJoin() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    let live = await openTab("https://example.com/")
    let urls = ["https://www.netflix.com/watch/1", "https://www.netflix.com/watch/2"].map { URL(string: $0)! }
    let tabs = urls.map { actions.createTab(in: ws, url: $0, switchToTab: true)! }
    for tab in tabs { runtime.ensureBrowser(for: tab) }
    await settle()
    XCTAssertEqual(webKit.importCookiesCalls, 1)
    XCTAssertEqual(webKit.cookieStores[.shared].map { Set($0.values.map(\.name)) }, ["NetflixId"])
    XCTAssertEqual(tabs.map { page($0).loadedURLs }, urls.map { [$0] })
  }

  /// A cookie a WebKit page sets between the check's read and its writes (a sign-in there while the check waits on
  /// Chromium) isn't overwritten: the store is read again just before the writes, and the site keeps no mark until the
  /// next check (here the one the page's own request waits for).
  func testACookieAWebKitPageSetsDuringTheCopyIsntOverwritten() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId"), cookie(".netflix.com", "SecureNetflixId")], profile: .shared)
    let live = await openTab("https://example.com/")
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
    _ = await openTab("https://www.netflix.com/watch/1")
    _ = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(webKit.cookieStores[.shared].map { Set($0.values.map(\.name)) }, ["NetflixId"], "the sign-in reached WebKit")
  }

  /// A join whose cookies WebKit can't take (none written) is done: it doesn't run again on each of the site's pages.
  func testAJoinThatWroteNothingIsDone() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    webKit.rejectCookie = { _ in true }
    let live = await openTab("https://example.com/")
    _ = await openTab("https://www.netflix.com/watch/1")
    _ = await openTab("https://www.netflix.com/watch/2")
    XCTAssertEqual(webKit.importCookiesCalls, 1, "one join, not one per page")
  }

    /// A copy begun for one account writes nothing once another account's profiles opened.
  func testTheCopyStaysWithItsAccount() async {
    _ = await chromium.importCookies([cookie(".netflix.com", "NetflixId")], profile: .shared)
    let live = await openTab("https://example.com/")
    let tab = actions.createTab(in: ws, url: URL(string: "https://www.netflix.com/watch/1")!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    routing.openProfiles(ofAccount: "other")
    await settle()
    XCTAssertNil(webKit.cookieStores[.shared], "nothing of the first account's in the store")
    XCTAssertEqual(page(tab).loadedURLs, [], "its load dropped")
    XCTAssertFalse(tab.liveState.loadState.isLoading, "and the tab doesn't read as loading for ever")
  }

  /// A deleted profile's sites leave the follow with its data: nothing of it readies that profile's WebKit store again
  /// (the warm-up readies the stores of profiles with joined sites), so the deletion can remove the store. Another
  /// profile's sites stay joined.
  func testADeletedProfilesSitesLeaveTheFollow() async {
    let named = ProfileKind.isolated(id: "deleted")
    let follow = runtime.webKitRouting.follow
    let url = URL(string: "https://example.org/")!
    for profile in [named, .shared] { await follow.ready(for: url, profile: profile, in: .webkit) }
    await settleFollow()  // a join's mark comes after its load may go (`check`'s `release`)
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: named))
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared))
    follow.forget(profile: named)
    XCTAssertFalse(follow.isJoined(site: "example.org", profile: named), "its marks went with it")
    XCTAssertTrue(follow.isJoined(site: "example.org", profile: .shared), "the other profile's stay")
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

  // MARK: Live sync's note

  /// A cookie change WebKit's store reports with no WebKit page open (a late response, a keepalive request or a service
  /// worker after the last page closed) sets live sync's note again after a check cleared it, so the next launch's first
  /// check reads WebKit's store.
  func testAWebKitStoreReportWithNoPageOpenSetsLiveSyncsNoteAgain() async {
    let note = runtime.webKitRouting.syncNote
    _ = routing.webKitEngine()
    note.note(.shared)
    note.sent(.shared, upTo: note.stamp(.shared))
    XCTAssertFalse(note.isSet(.shared), "a check sent everything: the note is clear")
    XCTAssertTrue(runtime.tabIDsWithBrowsers.isEmpty, "no page is open")

    _ = await webKit.importCookies([cookie(".example.com", "late")], profile: .shared)
    await settle()

    XCTAssertTrue(note.isSet(.shared), "the store's report sets the note")
    XCTAssertFalse(note.isSet(.isolated(id: UUID().uuidString)), "only the profile whose store reported")
  }

  /// A WebKit page's sign-in popup (no tab of its own) sets live sync's note at each document, as a page does, and
  /// counts as an open WebKit page while it's open, with the page that opened it asleep.
  func testAWebKitPopupsDocumentSetsLiveSyncsNoteAndCountsAsAnOpenPage() async throws {
    let note = runtime.webKitRouting.syncNote
    let tab = await openTab("https://www.netflix.com/watch/1")
    XCTAssertEqual(page(tab).pageEngine, .webkit)
    let host = PopupHost()
    runtime.host = host
    page(tab).simulateWindowOpen(url: URL(string: "https://accounts.example.com/signin")!, disposition: .newPopup,
                                 features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await settle()
    let popup = try XCTUnwrap(host.shown.first as? MockBrowserHandle)
    XCTAssertEqual(popup.pageEngine, .webkit, "the popup keeps its opener's engine")
    // The page that opened it is put to sleep; the popup stays.
    runtime.unload(tab)
    await settle()
    XCTAssertTrue(host.closed.isEmpty)
    note.sent(.shared, upTo: note.stamp(.shared))
    XCTAssertFalse(note.isSet(.shared))

    popup.simulateNavigation(to: URL(string: "https://accounts.example.com/signed-in")!, userGesture: true, isRedirect: false)
    await settle()
    XCTAssertTrue(note.isSet(.shared), "the popup's document set the note")
    XCTAssertTrue(runtime.webKitRouting.hasWebKitPage(profile: .shared), "the popup is an open WebKit page")
  }
}
