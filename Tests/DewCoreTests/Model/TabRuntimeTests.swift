import XCTest
@testable import DewCore

@MainActor
final class TabRuntimeTests: XCTestCase {
  private final class Host: TabRuntimeHost {
    var popups: [(any BrowserHandle, BrowserTab)] = []
    var closedPopups: [any BrowserHandle] = []
    var dialogs: [any JSDialogRequest] = []
    func presentPopup(_ popup: any BrowserHandle, for source: BrowserTab) { popups.append((popup, source)) }
    func popupDidClose(_ popup: any BrowserHandle) { closedPopups.append(popup) }
    func present(jsDialog: any JSDialogRequest, for tab: BrowserTab?) -> Bool { dialogs.append(jsDialog); return true }
    var subpageAsks: [(source: BrowserTab, decide: @MainActor (Bool) -> Void)] = []
    func confirmSubpage(from source: BrowserTab, decide: @escaping @MainActor (Bool) -> Void) -> Bool {
      subpageAsks.append((source, decide))
      return true
    }
    var redirected: [BrowserTab] = []
    func externalLinkDidRedirect(_ tab: BrowserTab) { redirected.append(tab) }
  }

  var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  var runtime: TabRuntime!
  private var host: Host!
  private var effects: RecordingEffects!
  private var db: AppDatabase!

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "rt-\(UUID())")!), effects: effects)
    db = try AppDatabase.inMemory()
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: HistoryStore(database: db))
    host = Host()
    runtime.host = host
  }

  private func openTab(_ url: String) -> BrowserTab {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    return tab
  }

  func mock(_ tab: BrowserTab) -> MockBrowserHandle { runtime.browser(for: tab) as! MockBrowserHandle }

  private func nextTurn() async { await Task.yield(); try? await Task.sleep(for: .milliseconds(10)) }

  func testDocumentLifecycleIgnoresGenericLoadingUpdatesButIncludesReload() {
    var documents: [UUID] = []
    runtime.onDocumentLoadStarted = { documents.append($0) }
    let tab = openTab("https://login.test/")
    let browser = mock(tab)
    XCTAssertEqual(documents, [tab.id])
    // Chromium also reports loading changes for subframes. They must not clear main-page password state.
    browser.delegate?.browserDidUpdateState(browser, changed: .loading)
    XCTAssertEqual(documents, [tab.id])
    browser.reload(ignoringCache: false)
    XCTAssertEqual(documents, [tab.id, tab.id], "a same-URL reload is a new document")
  }

  func testLazyBrowserMirrorsStateAndRecordsHistory() async throws {
    let tab = openTab("https://github.com/dewbrowser")
    XCTAssertTrue(tab.liveState.hasBrowser)
    XCTAssertEqual(tab.title, "Github – dewbrowser")
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil))
    XCTAssertNotNil(tab.faviconURL)
    XCTAssertNotNil(tab.liveState.pageTopColor)
    try await Task.sleep(for: .milliseconds(100))
    let count = try await HistoryStore(database: db).itemCount()
    XCTAssertEqual(count, 1)
  }

  /// Unified top bar: the card's band takes the page's top colour, and keeps the previous page's while the next loads
  /// (the engine clears its colours at every load start; the band would flash on every link).
  func testToolbarColourFollowsThePageAndOutlivesTheNextLoad() async {
    let tab = openTab("https://theme.test/")
    let themed = MockPage.themeColor(for: URL(string: "https://theme.test/")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(themed), "the page's top colour")
    mock(tab).load(URL(string: "https://slow.test/")!)
    XCTAssertTrue(tab.liveState.isLoading)
    XCTAssertNil(tab.liveState.pageTopColor, "the engine cleared the colours for the next page")
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(themed), "…the band keeps the previous page's until they arrive")
  }

  /// A dark header over a white page (Slack): its background is reported before its top is sampled.
  private let header = RGBA(hex: "4A154B")!
  private let white = RGBA(r: 1, g: 1, b: 1)
  private func gradientEdge() -> PageTopEdge {
    let a = RGBA(hex: "7A2501")!, b = RGBA(hex: "310104")!
    return PageTopEdge(columns: (0..<32).map { PageTopEdge.Column(mean: a.mixed(with: b, fraction: (Double($0) + 0.5) / 32)) },
                       leading: a, trailing: b)
  }

  func testSameSiteLinkHoldsTheBandUntilTheNextTopIsSampled() async {
    let tab = openTab("https://site.test/")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header))
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://site.test/next")!)
    XCTAssertEqual(tab.liveState.pageBackgroundColor, white, "the Magic inputs still follow the page")
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header), "not the next page's white background before its top is sampled")
    browser.simulateColors(background: white, edge: gradientEdge(), sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, gradientEdge().toolbarAppearance(), "the sampled top replaces it")
    if case .gradient? = tab.liveState.toolbarAppearance {} else { XCTFail("a gradient band") }
  }

  func testHoldEndsWithABusyTopOrTheDeadline() async throws {
    runtime.toolbarHoldDuration = 0.05
    let tab = openTab("https://site.test/")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.samplesTopOnLoad = false
    // A busy top (sampled, nothing measurable) releases the hold at once.
    browser.load(URL(string: "https://site.test/busy")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header))
    browser.simulateColors(background: white, sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
    // No sample at all: the deadline gives the band the page's reported colours.
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.load(URL(string: "https://site.test/slow-sample")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header))
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
  }

  func testAPageShownAgainStartsWithItsOwnLook() async throws {
    runtime.toolbarHoldDuration = 0.05
    let tab = openTab("https://site.test/a")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header))
    browser.load(URL(string: "https://site.test/b")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white), "page b: its own white top")
    // Back to a, restored scrolled down: its top isn't sampled until it gets there, but it was seen before.
    browser.samplesTopOnLoad = false
    browser.goBack()
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header), "a's own look at once")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header), "…and past the same-site hold's deadline")
    browser.simulateColors(background: white, top: RGBA(hex: "0B2A6F")!, sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(RGBA(hex: "0B2A6F")!), "sampled at its top again: the new look")
  }

  func testASampleAfterASameDocumentNavigationIsRememberedForThatPage() async throws {
    runtime.toolbarHoldDuration = 0.05
    let tab = openTab("https://app.test/a")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    // pushState to /b (the document's URL stays /a): b's header is blue.
    let blue = RGBA(hex: "0B2A6F")!
    browser.simulateColors(background: white, top: blue, sampled: true, page: URL(string: "https://app.test/b")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(blue))
    // /a loaded again, restored scrolled down: its own black, not b's blue.
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://app.test/a")!)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header))
  }

  func testAColourReportAfterASameDocumentNavigationIsntRememberedForThePreviousPage() async throws {
    runtime.toolbarHoldDuration = 0.05
    let tab = openTab("https://app.test/a")
    let browser = mock(tab)
    // /a's top is busy: its look comes from its background.
    browser.simulateColors(background: white, sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
    // pushState to /b, whose background is reported before its top is captured.
    let blue = RGBA(hex: "0B2A6F")!
    browser.simulateColorReport(background: blue)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(blue), "the band follows the report")
    // /a loaded again, restored scrolled down: /a's own look, not /b's background.
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://app.test/a")!)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
  }

  func testACaptureAndALaterReportDeliveredTogetherRememberTheCapturesColours() async throws {
    runtime.toolbarHoldDuration = 0.05
    let tab = openTab("https://app.test/a")
    let browser = mock(tab)
    // /a's busy top accepted (its background white), then, before the engine's notification goes out, a pushState and
    // /b's blue background: one notification for both.
    let blue = RGBA(hex: "0B2A6F")!
    browser.simulateColors(background: white, sampled: true, deliver: false)
    browser.simulateColorReport(background: blue)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(blue), "the band shows what the page reports now")
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://app.test/a")!)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white), "/a remembered with its colours at the capture")
  }

  func testAnotherPageOfTheSameSiteIsntGivenThisPagesLookForLong() async throws {
    runtime.toolbarHoldDuration = 0.05
    let tab = openTab("https://site.test/a")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://site.test/never-seen#section")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header), "held briefly")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white), "then its own reported colours, not a's look")
  }

  func testOtherSitesAndUnsampledBandsAreNotHeld() async {
    let tab = openTab("https://site.test/")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://other.test/")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white), "another site's colours show as they arrive")
    // The band now shows colours reported before any sample: the next same-site link isn't held either.
    browser.simulateColors(theme: header, background: white, sampled: false)
    browser.load(URL(string: "https://other.test/2")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
  }

  /// Scrolled from the top, the band follows what's under the bar as the page moves; back at the top, the top's look.
  func testScrolledTheBandFollowsWhatsUnderTheBar() {
    let tab = openTab("https://site.test/")
    let browser = mock(tab)
    browser.simulateColors(background: white, edge: gradientEdge(), sampled: true)
    let top = gradientEdge().toolbarAppearance()
    XCTAssertEqual(tab.liveState.toolbarAppearance, top)
    browser.simulateScroll(fromTop: true, underBar: .top)
    XCTAssertEqual(tab.liveState.toolbarAppearance, top, "the header still under the bar: the top's measured look")
    let feed = RGBA(hex: "F5F5F5")!
    browser.simulateScroll(fromTop: true, underBar: .color(feed))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(feed), "the header gone: the page under the bar")
    browser.simulateScroll(fromTop: true, underBar: nil)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(feed), "unknown there (an image): what's shown stays")
    browser.simulateScroll(fromTop: true, underBar: .top)
    XCTAssertEqual(tab.liveState.toolbarAppearance, top, "the header back under the bar")
    browser.simulateScroll(fromTop: true, underBar: .color(header))
    browser.simulateScroll(fromTop: false)
    XCTAssertEqual(tab.liveState.toolbarAppearance, top, "at the top: the top's look")
  }

  func testAPageOpenedScrolledShowsWhatsUnderTheBarRatherThanAHold() async throws {
    runtime.toolbarHoldDuration = 0.05
    let tab = openTab("https://site.test/a")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://site.test/b")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header), "held")
    let blue = RGBA(hex: "0B2A6F")!
    browser.simulateScroll(fromTop: true, underBar: .color(blue))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(blue), "opened scrolled: what's under the bar")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(blue), "the hold's deadline doesn't take it back")
  }

  /// No sudden white may show first while the page is loading. A page that
  /// sets no background reports the default canvas (white): the band never takes it.
  func testTheBandNeverTakesTheDefaultCanvas() {
    let tab = openTab("https://chat.test/")
    let browser = mock(tab)
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://work.test/client")!)
    let loading = RGBA(hex: "1A1D21")!
    browser.simulateColorReport(background: loading)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(loading), "the loading screen's own background")
    browser.simulateColorReport(background: white, defaultBackground: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(loading), "not the default white once the app clears it")
    browser.simulateColors(background: white, top: white, sampled: true, provisional: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(loading), "nor a capture of it while loading")
    browser.simulateColors(background: white, edge: gradientEdge(), sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, gradientEdge().toolbarAppearance(), "the measured top")
  }

  func testNewPagesHaveNoBrowser() {
    let tab = actions.createTab(in: ws, url: BrowserTab.newPageURL, switchToTab: true)!
    XCTAssertNil(runtime.ensureBrowser(for: tab))
    XCTAssertFalse(tab.liveState.hasBrowser)
  }

  func testClosedPageCannotRecreateItsBrowserBeforeThePaneUpdates() {
    let tab = openTab("https://closed.test/")
    tab.liveState.pendingDeletion = true
    runtime.unload(tab)
    XCTAssertNil(runtime.ensureBrowser(for: tab), "a stale pane must not resurrect a page marked done")
    XCTAssertFalse(tab.liveState.hasBrowser)
    XCTAssertEqual(runtime.loadedTabCount, 0)
  }

  func testTargetBlankOpensForegroundChildTabKeepingTheBrowser() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await nextTurn()
    XCTAssertEqual(ws.tabs.count, 2)
    let child = ws.tabs[1]
    XCTAssertTrue(child.parent === source, "opened pages are sub-pages of their opener")
    XCTAssertTrue(ws.primaryTab === child)
    XCTAssertTrue(child.liveState.hasBrowser, "the engine-created browser is adopted (window.opener survives)")
    XCTAssertTrue(child.liveState.opener === source)
    XCTAssertEqual(child.url?.host(), "b.com")
  }

  /// A link from another app that goes to another URL before its first page
  /// has loaded asks the host to re-apply the "open in" rule, once; navigations after that first load don't.
  func testExternalLinkRedirectBeforeTheFirstLoadIsReported() async throws {
    engine.loadDuration = .milliseconds(200)
    let tab = actions.createTab(in: ws, url: URL(string: "https://redirect.test/r")!)!
    tab.liveState.openingFromExternalLink = true
    runtime.ensureBrowser(for: tab)
    await nextTurn()
    XCTAssertTrue(host.redirected.isEmpty, "the link's own URL is no redirect")
    mock(tab).load(URL(string: "https://github.com/x")!)
    await nextTurn()
    XCTAssertEqual(host.redirected.count, 1)
    XCTAssertTrue(host.redirected.first === tab)
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil))
    XCTAssertFalse(tab.liveState.openingFromExternalLink, "over once the first page has loaded")
    mock(tab).load(URL(string: "https://example.com")!)
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertEqual(host.redirected.count, 1, "later navigations stay where the page is")
  }

  func testRedirectOfOtherPagesIsNotReported() async {
    engine.loadDuration = .milliseconds(200)
    let tab = openTab("https://redirect.test/r")
    mock(tab).load(URL(string: "https://github.com/x")!)
    await nextTurn()
    XCTAssertTrue(host.redirected.isEmpty)
  }

  func testCommandClickOpensBackgroundChild() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await nextTurn()
    XCTAssertEqual(ws.tabs.count, 2)
    XCTAssertTrue(ws.primaryTab === source, "background child doesn't steal focus")
  }

  // MARK: A link's context menu ("Open Link as Subpage / in Split Screen / in Separate Page")

  private func link(_ url: String) -> ContextMenuContext { ContextMenuContext(linkURL: URL(string: url)!) }

  func testALinksMenuOffersItsThreeOpenItems() {
    let source = openTab("https://a.com")
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: link("https://www.youtube.com/watch?v=x")).map(\.title),
                   ["Open Link as Subpage", "Open Link in Split Screen", "Open Link in Separate Page"])
    XCTAssertTrue(runtime.contextMenuActions(for: source, context: ContextMenuContext()).isEmpty, "not without a link")
    XCTAssertTrue(runtime.contextMenuActions(for: source, context: link("mailto:a@b.com")).isEmpty, "not for a mail link")
    XCTAssertTrue(runtime.contextMenuActions(for: source, context: link("javascript:void(0)")).isEmpty, "not for a script")
  }

  func testOpenLinkAsSubpageOpensAChildInTheBackground() {
    let source = openTab("https://a.com")
    runtime.performContextMenuAction("link.subpage", tab: source, context: link("https://b.com"))
    XCTAssertEqual(ws.tabs.count, 2)
    let child = ws.tabs[1]
    XCTAssertTrue(child.parent === source)
    XCTAssertFalse(child.displayInSideView)
    XCTAssertEqual(child.url?.host(), "b.com")
    XCTAssertTrue(ws.primaryTab === source, "stays on the page, as a ⌘-click")
    XCTAssertNotNil(runtime.browser(for: child), "loads in the background, as a ⌘-click's page")

    let side = actions.createTab(in: ws, url: URL(string: "https://c.com")!, switchToTab: true, displayInSideView: true)!
    runtime.performContextMenuAction("link.subpage", tab: side, context: link("https://d.com"))
    let sideChild = ws.tabs.first { $0.url?.host() == "d.com" }
    XCTAssertTrue(sideChild?.parent === side)
    XCTAssertEqual(sideChild?.displayInSideView, true, "in the page's pane")
    XCTAssertTrue(ws.secondaryTab === side)
  }

  func testOpenLinkInSplitScreenShowsASidePage() {
    let source = openTab("https://a.com")
    runtime.performContextMenuAction("link.splitScreen", tab: source, context: link("https://b.com"))
    let opened = ws.tabs.first { $0 !== source }
    XCTAssertEqual(opened?.displayInSideView, true)
    XCTAssertNil(opened?.parent)
    XCTAssertTrue(ws.secondaryTab === opened, "shown in the split screen")
    XCTAssertTrue(ws.primaryTab === source)

    let side = opened!
    runtime.performContextMenuAction("link.splitScreen", tab: side, context: link("https://c.com"))
    let fromSide = ws.tabs.first { $0.url?.host() == "c.com" }
    XCTAssertEqual(fromSide?.displayInSideView, true)
    XCTAssertTrue(ws.secondaryTab === side, "from a side page it opens in the background")
  }

  func testOpenLinkInSeparatePageOpensAMainPageBelowInTheBackground() {
    let source = openTab("https://a.com")
    let shown = openTab("https://z.com")
    XCTAssertTrue(ws.primaryTab === shown)
    runtime.performContextMenuAction("link.separatePage", tab: source, context: link("https://b.com"))
    XCTAssertEqual(ws.tabs.map { $0.url?.host() }, ["a.com", "b.com", "z.com"], "right below the page, not the shown one")
    XCTAssertNil(ws.tabs[1].parent)
    XCTAssertFalse(ws.tabs[1].displayInSideView)
    XCTAssertTrue(ws.primaryTab === shown, "in the background")
    XCTAssertNotNil(runtime.browser(for: ws.tabs[1]), "loads in the background")

    let side = actions.createTab(in: ws, url: URL(string: "https://s.com")!, switchToTab: true, displayInSideView: true)!
    runtime.performContextMenuAction("link.separatePage", tab: side, context: link("https://m.com"))
    let fromSide = ws.tabs.first { $0.url?.host() == "m.com" }
    XCTAssertEqual(fromSide?.displayInSideView, false, "a main page")
    XCTAssertNil(fromSide?.parent)
  }

  func testOpenLinkAsSubpageInAMiniWindowAsksFirstAsACommandClick() {
    let source = openTab("https://a.com")
    source.liveState.miniWindowID = UUID()
    runtime.performContextMenuAction("link.subpage", tab: source, context: link("https://b.com"))
    XCTAssertEqual(host.subpageAsks.count, 1, "\"Open subpage?\" in the mini-window")
    XCTAssertTrue(host.subpageAsks.first?.source === source)
    XCTAssertEqual(ws.tabs.count, 1, "nothing opens before the answer")
    host.subpageAsks[0].decide(false)
    XCTAssertEqual(ws.tabs.count, 1, "Cancel: nothing opens")

    runtime.performContextMenuAction("link.subpage", tab: source, context: link("https://b.com"))
    source.liveState.miniWindowID = nil   // the host returns the mini-window before answering yes
    host.subpageAsks[1].decide(true)
    XCTAssertEqual(ws.tabs.count, 2)
    XCTAssertTrue(ws.tabs[1].parent === source, "a subpage of the page")
    XCTAssertEqual(ws.tabs[1].url?.host(), "b.com")
    XCTAssertTrue(ws.primaryTab === ws.tabs[1], "switched to, as a ⌘-click's")
  }

  // MARK: An image's context menu (the link's three open items, "Set as Workspace icon / Profile Photo")

  private func image(_ url: String, link: String? = nil) -> ContextMenuContext {
    ContextMenuContext(linkURL: link.flatMap(URL.init(string:)), imageURL: URL(string: url)!)
  }

  private let imageOpenItems = ["Open Image as Subpage", "Open Image in Split Screen", "Open Image in Separate Page"]

  func testAnImagesMenuOpensItAsALinkAndUsesItAsTheWorkspaceIcon() {
    let source = openTab("https://a.com")
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: image("https://i.com/p.png")).map(\.title),
                   imageOpenItems + ["", "Set as Workspace Icon"], "no profile photo without an account")
    XCTAssertTrue(runtime.contextMenuActions(for: source, context: image("data:image/png;base64,AAAA")).isEmpty, "not a data: image")

    let thumbnail = runtime.contextMenuActions(for: source, context: image("https://i.ytimg.com/t.jpg", link: "https://www.youtube.com/watch?v=x"))
    XCTAssertEqual(thumbnail.map(\.title), ["Open Link as Subpage", "Open Link in Split Screen", "Open Link in Separate Page", ""]
                   + imageOpenItems + ["", "Set as Workspace Icon"], "a linked image: the link's items first")
    XCTAssertTrue(thumbnail[3].isSeparator)
  }

  func testOnlyAWebImageOnAPageThatIsntPrivateIsSentOut() {
    let isAvailable: @MainActor () -> Bool = { true }
    let set: @MainActor (URL) -> Void = { _ in }
    runtime.profilePhoto = (isAvailable, set)
    let source = openTab("https://a.com")
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: image("https://i.com/p.png")).map(\.title),
                   imageOpenItems + ["", "Set as Workspace Icon", "Set as Profile Photo"])
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: image("file:///Users/me/p.png")).map(\.title), imageOpenItems,
                   "a local file's path stays on the Mac")
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true)
    let page = actions.createTab(in: priv, url: URL(string: "https://private.example")!, switchToTab: true)!
    runtime.ensureBrowser(for: page)
    XCTAssertEqual(runtime.contextMenuActions(for: page, context: image("https://i.com/p.png")).map(\.title), imageOpenItems,
                   "nothing of a private page goes to the icon loader or the account")
  }

  func testAnImageOpensAsALinkDoes() {
    let source = openTab("https://a.com")
    let shown = openTab("https://z.com")
    runtime.performContextMenuAction("image.subpage", tab: source, context: image("https://i.com/sub.png"))
    let child = ws.tabs.first { $0.url?.lastPathComponent == "sub.png" }
    XCTAssertTrue(child?.parent === source)
    XCTAssertTrue(ws.primaryTab === shown, "a subpage in the background")

    runtime.performContextMenuAction("image.separatePage", tab: source, context: image("https://i.com/page.png"))
    let page = ws.tabs.first { $0.url?.lastPathComponent == "page.png" }
    XCTAssertNil(page?.parent)
    XCTAssertEqual(page?.displayInSideView, false)
    XCTAssertTrue(ws.primaryTab === shown, "a separate page in the background")

    runtime.performContextMenuAction("image.splitScreen", tab: source, context: image("https://i.com/side.png"))
    let side = ws.tabs.first { $0.url?.lastPathComponent == "side.png" }
    XCTAssertEqual(side?.displayInSideView, true)
    XCTAssertTrue(ws.secondaryTab === side, "shown in the split screen")
  }

  func testSetAsWorkspaceIconUsesTheImage() {
    let source = openTab("https://a.com")
    runtime.performContextMenuAction("image.workspaceIcon", tab: source, context: image("https://i.com/p.png"))
    XCTAssertEqual(ws.iconURL?.absoluteString, "https://i.com/p.png")
  }

  func testSetAsProfilePhotoIsTheAccountsWhileSignedIn() {
    let source = openTab("https://a.com")
    var signedIn = true
    var photos: [URL] = []
    let isAvailable: @MainActor () -> Bool = { signedIn }
    let set: @MainActor (URL) -> Void = { photos.append($0) }
    runtime.profilePhoto = (isAvailable, set)
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: image("https://i.com/p.png")).last?.title, "Set as Profile Photo")
    runtime.performContextMenuAction("image.profilePhoto", tab: source, context: image("https://i.com/p.png"))
    XCTAssertEqual(photos.map(\.absoluteString), ["https://i.com/p.png"])

    signedIn = false
    XCTAssertFalse(runtime.contextMenuActions(for: source, context: image("https://i.com/p.png")).contains { $0.title == "Set as Profile Photo" })
    runtime.performContextMenuAction("image.profilePhoto", tab: source, context: image("https://i.com/q.png"))
    XCTAssertEqual(photos.count, 1, "not once signed out")
  }

  // MARK: Links in a popped-out page ("Open subpage?", old openSubpagePopOutTab)

  func testLinkInMiniWindowAsksAndOpensTheSubpageKeepingTheBrowser() async {
    let source = openTab("https://a.com")
    source.liveState.miniWindowID = UUID()
    mock(source).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newBackgroundTab)
    await nextTurn()
    XCTAssertEqual(host.subpageAsks.count, 1, "a ⌘-click in a mini-window asks first")
    XCTAssertTrue(host.subpageAsks.first?.source === source)
    XCTAssertEqual(ws.tabs.count, 1, "nothing opens before the answer")
    XCTAssertEqual(runtime.pendingSubpageCount, 1)
    source.liveState.miniWindowID = nil   // the host returns the mini-window before answering yes
    host.subpageAsks[0].decide(true)
    XCTAssertEqual(ws.tabs.count, 2)
    let child = ws.tabs[1]
    XCTAssertTrue(child.parent === source, "opened as a sub-page of the popped-out page")
    XCTAssertTrue(ws.primaryTab === child, "switched to, even for a ⌘-click")
    XCTAssertTrue(child.liveState.hasBrowser, "Chromium's child browser is kept (window.opener survives)")
    XCTAssertTrue(child.liveState.opener === source)
    XCTAssertEqual(child.url?.host(), "b.com")
    XCTAssertEqual(runtime.pendingSubpageCount, 0)
  }

  func testLinkInMiniWindowCancelledClosesTheChild() async {
    let source = openTab("https://a.com")
    source.liveState.miniWindowID = UUID()
    mock(source).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await nextTurn()
    XCTAssertEqual(host.subpageAsks.count, 1, "target=_blank in a mini-window asks first")
    let child = engine.browsers.values.first { $0.state.url?.host() == "b.com" }
    XCTAssertNotNil(child)
    host.subpageAsks[0].decide(false)
    XCTAssertEqual(ws.tabs.count, 1)
    XCTAssertEqual(child?.isClosed, true, "the engine-created child is closed")
    XCTAssertEqual(runtime.pendingSubpageCount, 0)
  }

  func testShiftClickAndPopupsInMiniWindowDoNotAsk() async {
    let source = openTab("https://a.com")
    source.liveState.miniWindowID = UUID()
    mock(source).simulateWindowOpen(url: URL(string: "https://d.com")!, disposition: .newWindow)
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.example.com")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    XCTAssertTrue(host.subpageAsks.isEmpty)
    XCTAssertEqual(ws.tabs.count, 2, "⇧-click opens in the other pane as usual")
    XCTAssertEqual(host.popups.count, 1)
  }

  func testShiftClickOpensInTheOtherPane() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://d.com")!, disposition: .newWindow)
    await nextTurn()
    let opened = ws.tabs.first { $0 !== source }!
    XCTAssertTrue(opened.displayInSideView)
    XCTAssertNil(opened.parent)
    XCTAssertTrue(ws.secondaryTab === opened)
  }

  func testWindowOpenWithFeaturesPresentsPopupModalAndCloseReturns() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.example.com")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    XCTAssertEqual(host.popups.count, 1)
    XCTAssertTrue(host.popups.first?.1 === source)
    XCTAssertNotNil(source.liveState.popupBrowserID)
    XCTAssertEqual(ws.tabs.count, 1, "popups are not tabs")
    let popup = host.popups[0].0 as! MockBrowserHandle
    popup.simulateWindowClose()
    XCTAssertNil(source.liveState.popupBrowserID)
    XCTAssertTrue(popup.isClosed)
  }

  /// Real engine: a handle's id changes once Chromium's browser is gone, i.e. in the close notifications.
  func testPopupClosedAfterIdentifierChangeStillDismissesAndUnlinks() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.example.com")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    let popup = host.popups[0].0 as! MockBrowserHandle
    popup.simulateIdentifierDetached()
    XCTAssertTrue(runtime.popupSource(of: popup) === source, "resolved by identity")
    popup.simulateWindowClose()
    XCTAssertEqual(host.closedPopups.count, 1, "modal dismissed")
    XCTAssertTrue(host.closedPopups.first === popup)
    XCTAssertNil(source.liveState.popupBrowserID, "source tab's popup link cleared")
    XCTAssertNil(runtime.popupHandle(for: source))
    XCTAssertTrue(popup.isClosed)
  }

  func testTabWindowCloseAfterIdentifierChangeMarksTheTabDone() async {
    let tab = openTab("https://a.com")
    let browser = mock(tab)
    browser.simulateIdentifierDetached()
    XCTAssertTrue(runtime.tab(for: browser) === tab)
    browser.simulateWindowClose()
    XCTAssertFalse(ws.tabs.contains(tab), "window.close() from a page marks its tab done")
  }

  func testPopupCanBeSentToSide() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://p.com")!, disposition: .newPopup, features: PopupFeatures(width: 1, height: 1, isPopup: true))
    await nextTurn()
    let tab = runtime.adoptPopup(host.popups[0].0, inSide: true, asChildOf: nil)
    XCTAssertNotNil(tab)
    XCTAssertTrue(tab!.displayInSideView)
    XCTAssertTrue(tab!.liveState.hasBrowser)
  }

  func testPageWindowCloseMarksTabDone() {
    let a = openTab("https://a.com")
    _ = openTab("https://b.com")
    mock(a).simulateWindowClose()
    XCTAssertFalse(ws.tabs.contains(a))
  }

  func testJSDialogGoesToHost() {
    let a = openTab("https://a.com")
    mock(a).simulateJSDialog(.confirm, message: "Sure?")
    XCTAssertEqual(host.dialogs.count, 1)
  }

  func testErrorsBecomeLoadState() {
    let tab = openTab("https://error.test/-105")
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105)
  }

  func testBackOnOpenedTabReturnsToOpener() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await nextTurn()
    let child = ws.primaryTab!
    XCTAssertTrue(runtime.canGoBack(child))
    runtime.goBack(child)
    XCTAssertTrue(ws.primaryTab === source)
    XCTAssertFalse(ws.tabs.contains(child))
  }

  func testUnloadDropsBrowserButKeepsURL() {
    let tab = openTab("https://a.com")
    runtime.unload(tab)
    XCTAssertFalse(tab.liveState.hasBrowser)
    XCTAssertEqual(tab.url?.host(), "a.com")
    XCTAssertNil(runtime.browser(for: tab))
  }

  func testCrashOfVisibleTabRecreatesBrowser() {
    let tab = openTab("https://a.com")
    runtime.setVisibleTabs([tab])
    let before = runtime.browser(for: tab)!.id
    mock(tab).simulateCrash()
    XCTAssertNotEqual(runtime.browser(for: tab)?.id, before)
    XCTAssertTrue(tab.liveState.hasBrowser)
  }

  func testVisibilityAndActivation() {
    let a = openTab("https://a.com"), b = openTab("https://b.com")
    runtime.setVisibleTabs([a])
    XCTAssertTrue(mock(a).isVisible)
    XCTAssertFalse(mock(b).isVisible)
    runtime.activate(b)
    XCTAssertTrue(mock(b).isActive)
    XCTAssertFalse(mock(a).isActive, "exactly one active browser per profile")
  }

  func testUnparentedBrowserBecomesTab() {
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext.example")!)
    XCTAssertEqual(ws.tabs.count, 1)
    XCTAssertTrue(ws.tabs[0].liveState.hasBrowser)
  }

  func testSuspensionPolicy() {
    let now = Date()
    var candidates = (0..<14).map { i in
      SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-Double(i) * 60), isVisible: false)
    }
    candidates[12].isPlayingAudio = true
    candidates[13].inMiniWindow = true
    candidates[0].isVisible = true
    let old = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-13 * 3600), isVisible: false)
    let suspended = Set(SuspensionPolicy.tabsToSuspend(candidates + [old], now: now))
    XCTAssertTrue(suspended.contains(old.id), "idle > 12 h")
    XCTAssertFalse(suspended.contains(candidates[0].id), "visible never")
    XCTAssertFalse(suspended.contains(candidates[5].id), "among the 10 most recent")
    XCTAssertTrue(suspended.contains(candidates[11].id), "not among the 10 most recent")
    XCTAssertFalse(suspended.contains(candidates[12].id), "audio exempt")
    XCTAssertFalse(suspended.contains(candidates[13].id), "mini-window exempt")
  }
  // MARK: Profiles

  func testAutomaticSuspensionPreservesFormsHistoryPiPAndDownloads() async {
    let form = openTab("https://form.test/")
    let history = openTab("https://history.test/one")
    let pip = openTab("https://video.test/video")
    let downloading = openTab("https://download.test/")
    let control = openTab("https://control.test/")
    mock(form).simulateEditableFocus(true)
    mock(form).simulateEditableFocus(false)
    mock(history).load(URL(string: "https://history.test/two")!)
    mock(pip).togglePictureInPicture()
    let download = engine.simulateDownload(filename: "test.bin", duration: .seconds(600), from: mock(downloading).id)
    download.pause()
    for tab in [form, history, pip, downloading, control] { tab.lastAccessed = Date(timeIntervalSince1970: 1) }
    runtime.setVisibleTabs([])
    runtime.runSuspensionPass()
    for tab in [form, history, pip, downloading] {
      XCTAssertNotNil(runtime.browser(for: tab), "Protected page must survive URL-only suspension: \(tab.url!)")
    }
    XCTAssertNil(runtime.browser(for: control), "An independent eligible page really unloads")
    download.cancel()
    runtime.runSuspensionPass()
    XCTAssertNil(runtime.browser(for: downloading), "A finished download no longer protects its page")
    XCTAssertNotNil(runtime.browser(for: form), "Blur must not lose form protection")
  }

  func testProfilePerPage_sharedByDefault_separatePerWorkspace_privatePerPage() async {
    let a = openTab("https://a.com"), b = openTab("https://b.com")
    XCTAssertEqual(mock(a).profile, .shared)
    XCTAssertEqual(mock(b).profile, .shared)

    let separate = actions.createWorkspace(title: "S", icon: "s", separateCookies: true, goTo: false)
    let s1 = actions.createTab(in: separate, url: URL(string: "https://s1.com")!, switchToTab: false)!
    let s2 = actions.createTab(in: separate, url: URL(string: "https://s2.com")!, switchToTab: false)!
    runtime.ensureBrowser(for: s1); runtime.ensureBrowser(for: s2)
    XCTAssertEqual(mock(s1).profile, .isolated(id: separate.id.uuidString))
    XCTAssertEqual(mock(s2).profile, mock(s1).profile, "one profile for the workspace")

    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true, goTo: false)
    let p1 = actions.createTab(in: priv, url: URL(string: "https://p.com")!, switchToTab: false)!
    let p2 = actions.createTab(in: priv, url: URL(string: "https://p.com")!, switchToTab: false)!
    runtime.ensureBrowser(for: p1); runtime.ensureBrowser(for: p2)
    XCTAssertEqual(mock(p1).profile, .incognito(id: p1.id.uuidString))
    XCTAssertEqual(mock(p2).profile, .incognito(id: p2.id.uuidString))
    XCTAssertNotEqual(mock(p1).profile, mock(p2).profile, "every private page has its own store")

    // window.open / target=_blank from a private page: the child stays in its opener's context (window.opener).
    mock(p1).simulateWindowOpen(url: URL(string: "https://p.com/child")!, disposition: .newForegroundTab)
    await nextTurn()
    let child = priv.tabs.first { $0.url?.path == "/child" }
    XCTAssertNotNil(child)
    XCTAssertEqual(child.flatMap { runtime.browser(for: $0)?.profile }, .incognito(id: p1.id.uuidString))
  }

  func testPrivateWorkspaceSavesNoHistory() async throws {
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true)
    let tab = actions.createTab(in: priv, url: URL(string: "https://private.example")!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil))
    try await Task.sleep(for: .milliseconds(100))
    let count = try await HistoryStore(database: db).itemCount()
    XCTAssertEqual(count, 0, "History won't be saved in an Incognito workspace")
  }

  func testTogglingSeparateProfilesMovesOpenPagesAtOnce() {
    let shown = openTab("https://shown.com"), hidden = openTab("https://hidden.com")
    runtime.setVisibleTabs([shown])
    let oldShown = mock(shown), oldHidden = mock(hidden)
    let generation = shown.liveState.browserGeneration

    actions.editWorkspace(ws, ownProfile: true, userInitiated: false)
    XCTAssertEqual(effects.profileChanges.map(\.id), [ws.id], "the model asks for the move")
    let moved = runtime.workspaceProfileDidChange(ws)
    XCTAssertEqual(Set(moved.map(\.id)), [shown.id, hidden.id])
    XCTAssertTrue(oldShown.isClosed && oldHidden.isClosed, "old browsers closed")
    XCTAssertEqual(mock(shown).profile, .isolated(id: ws.id.uuidString), "the page on screen reloads in the new profile at once")
    XCTAssertEqual(mock(shown).loadedURLs.last?.host(), "shown.com")
    XCTAssertTrue(mock(shown).isVisible)
    XCTAssertGreaterThan(shown.liveState.browserGeneration, generation, "host views embed the new browser")
    XCTAssertNil(runtime.browser(for: hidden), "the others come back lazily")
    XCTAssertEqual(runtime.ensureBrowser(for: hidden)?.profile, .isolated(id: ws.id.uuidString))

    // Off again: back to the shared cookies (the isolated profile's data stays for next time).
    actions.editWorkspace(ws, ownProfile: false, userInitiated: false)
    runtime.workspaceProfileDidChange(ws)
    XCTAssertEqual(mock(shown).profile, .shared)
    XCTAssertEqual(runtime.workspaceProfileDidChange(ws), [], "nothing left to move")

    // Incognito: every page gets a context of its own.
    actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
    runtime.workspaceProfileDidChange(ws)
    XCTAssertEqual(mock(shown).profile, .incognito(id: shown.id.uuidString))
    XCTAssertEqual(effects.profileChanges.count, 3)

    // Edits that don't change the profile move nothing.
    actions.editWorkspace(ws, title: "Renamed", ownProfile: true, userInitiated: false)
    XCTAssertEqual(effects.profileChanges.count, 3, "separate cookies while private: same (private) profile")
  }

  func testPrivatePopupChildrenAreNotMovedWithinThePrivateWorkspace() async {
    actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await nextTurn()
    let child = ws.tabs.first { $0.url?.host() == "b.com" }!
    let childBrowser = runtime.browser(for: child)
    XCTAssertEqual(childBrowser?.profile, .incognito(id: source.id.uuidString))
    XCTAssertEqual(runtime.workspaceProfileDidChange(ws), [], "an opener's context is still off the record: same jar")
    XCTAssertTrue(runtime.browser(for: child) === childBrowser)
  }

  func testReloadOfAPageMovedToAnotherProfileRecreatesIt() {
    let tab = openTab("https://a.com")
    runtime.setVisibleTabs([tab])
    let separate = actions.createWorkspace(title: "S", icon: "s", separateCookies: true, goTo: false)
    actions.moveTab(tab, to: separate)
    XCTAssertEqual(runtime.browser(for: tab)?.profile, .shared, "a moved page keeps its web view until reloaded")
    runtime.reload(tab)
    XCTAssertEqual(runtime.browser(for: tab)?.profile, .isolated(id: separate.id.uuidString))
  }

  func testChromeCreatedTabInAClosedPrivatePagesContextNeverJoinsANormalWorkspace() async throws {
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true, goTo: false)
    let page = actions.createTab(in: priv, url: URL(string: "https://p.com")!, switchToTab: false)!
    runtime.ensureBrowser(for: page)
    let keep = actions.createTab(in: priv, url: URL(string: "https://keep.com")!, switchToTab: false)!
    actions.removeTab(page)
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext.example")!, profile: .incognito(id: page.id.uuidString))
    let adopted = try XCTUnwrap(priv.tabs.first { $0.url?.host() == "ext.example" }, "the workspace it was closed from")
    XCTAssertFalse(ws.tabs.contains { $0.url?.host() == "ext.example" })

    // No private workspace at all: a new one, never the (normal) current workspace.
    actions.deleteWorkspace(priv, undoable: false)
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext2.example")!, profile: .incognito(id: UUID().uuidString))
    XCTAssertFalse(ws.tabs.contains { $0.url?.host() == "ext2.example" })
    let landed = try XCTUnwrap(library.workspaces.flatMap(\.tabs).first { $0.url?.host() == "ext2.example" })
    XCTAssertEqual(landed.workspace?.isPrivate, true)
    XCTAssertTrue(runtime.isPrivate(landed))
    try await Task.sleep(for: .milliseconds(100))
    let count = try await HistoryStore(database: db).itemCount()
    XCTAssertEqual(count, 0, "an off-the-record page saves no history")
    _ = (adopted, keep)
  }

  func testAShiftClickOrASidePopupFromAMiniWindowOfAnotherWorkspaceIsShownThere() async throws {
    let other = Workspace(title: "A")
    library.addToWorkspaces(other)
    let page = actions.createTab(in: other, url: URL(string: "https://a.com")!)!
    runtime.ensureBrowser(for: page)
    page.liveState.miniWindowID = UUID()
    XCTAssertTrue(library.currentWorkspace === ws)
    let handle = try XCTUnwrap(runtime.browser(for: page) as? MockBrowserHandle)
    // ⇧-click: the other pane of its workspace, switched to.
    handle.simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newWindow)
    try await Task.sleep(for: .milliseconds(20))
    let side = try XCTUnwrap(other.tabs.first { $0.url?.host() == "b.com" })
    XCTAssertTrue(side.displayInSideView)
    XCTAssertTrue(other.secondaryTab === side)
    XCTAssertTrue(library.currentWorkspace === other)
    XCTAssertTrue(runtime.browser(for: side)?.id == engine.browsers.values.first { $0.state.url?.host() == "b.com" }?.id)
    // Its popup sent to the side: the same.
    actions.goToWorkspace(ws)
    handle.simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newPopup)
    try await Task.sleep(for: .milliseconds(20))
    let popup = try XCTUnwrap(runtime.popupHandle(for: page))
    let adopted = try XCTUnwrap(runtime.adoptPopup(popup, inSide: true, asChildOf: nil))
    XCTAssertTrue(adopted.workspace === other)
    XCTAssertTrue(other.secondaryTab === adopted)
    XCTAssertTrue(library.currentWorkspace === other)
    XCTAssertTrue(runtime.browser(for: adopted) === popup)
  }

  func testChromeCreatedTabInTheSharedProfileIsOffTheRecordInAPrivateWorkspace() throws {
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true, goTo: true)
    let before = Set(engine.browsers.keys)
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext.example")!, profile: .shared)
    let page = try XCTUnwrap(priv.tabs.first { $0.url?.host() == "ext.example" })
    XCTAssertTrue(page.isPrivatePage)
    XCTAssertNil(runtime.browser(for: page), "the shared profile's browser isn't kept by a private page")
    XCTAssertEqual(Set(engine.browsers.keys), before, "it's closed")
    XCTAssertEqual(runtime.ensureBrowser(for: page)?.profile, .incognito(id: page.id.uuidString))
    // In a normal workspace it's kept, as before.
    actions.goToWorkspace(ws)
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext2.example")!, profile: .shared)
    let normal = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "ext2.example" })
    XCTAssertEqual(runtime.browser(for: normal)?.profile, .shared)
  }

  func testChromeCreatedTabInAPrivatePagesContextJoinsThatPagesWorkspace() {
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true, goTo: false)
    let page = actions.createTab(in: priv, url: URL(string: "https://p.com")!, switchToTab: false)!
    runtime.ensureBrowser(for: page)
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext.example")!, profile: .incognito(id: page.id.uuidString))
    XCTAssertTrue(priv.tabs.contains { $0.url?.host() == "ext.example" })
    XCTAssertFalse(ws.tabs.contains { $0.url?.host() == "ext.example" })
  }
}
