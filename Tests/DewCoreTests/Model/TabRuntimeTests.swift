import GRDB
import Observation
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
    var dialogAskers: [(tab: BrowserTab?, browser: (any BrowserHandle)?)] = []
    func present(jsDialog: any JSDialogRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) -> Bool {
      dialogs.append(jsDialog)
      dialogAskers.append((tab, browser))
      return true
    }
    var certificates: [(question: ClientCertificateQuestion, tab: BrowserTab?)] = []
    func present(clientCertificate: ClientCertificateQuestion, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
      certificates.append((clientCertificate, tab))
    }
    var choosing: [(interruption: ClientCertificateInterruption, isAnother: Bool, goOn: @MainActor () -> Void)] = []
    func confirmChoosingCertificate(interrupting interruption: ClientCertificateInterruption, isAnother: Bool, for tab: BrowserTab?,
                                    asking browser: any BrowserHandle, goOn: @escaping @MainActor @Sendable () -> Void) {
      choosing.append((interruption, isAnother, goOn))
    }
    var stoppedDownloads: [Int] = []
    func downloadsStoppedByCertificate(_ count: Int, for tab: BrowserTab?) { stoppedDownloads.append(count) }
    var subpageAsks: [(source: BrowserTab, decide: @MainActor (Bool) -> Void)] = []
    func confirmSubpage(from source: BrowserTab, decide: @escaping @MainActor (Bool) -> Void) -> Bool {
      subpageAsks.append((source, decide))
      return true
    }
    var redirected: [BrowserTab] = []
    func externalLinkDidRedirect(_ tab: BrowserTab) { redirected.append(tab) }
    var shownPopupPage: BrowserTab?
    func pageWithPopupShown() -> BrowserTab? { shownPopupPage }
    var focusedMiniWindowPage: BrowserTab?
    func pageInFocusedMiniWindow() -> BrowserTab? { focusedMiniWindowPage }
    var focusedWindowPage: BrowserTab?
    func pageInFocusedWindow() -> BrowserTab? { focusedWindowPage }
    var questionsEnded: [UUID] = []
    func pageQuestionsEnded(of tab: BrowserTab) { questionsEnded.append(tab.id) }
    var fullScreenPeeks: [any BrowserHandle] = []
    func peekWentFullScreen(_ popup: any BrowserHandle) { fullScreenPeeks.append(popup) }
    var frontPopup: (any BrowserHandle)?
    func popupInFront() -> (any BrowserHandle)? { frontPopup }
    var moved: [(any BrowserHandle, BrowserTab)] = []
    func movePopup(_ popup: any BrowserHandle, to source: BrowserTab) { moved.append((popup, source)) }
    var miniWindowsForward: [BrowserTab] = []
    func bringMiniWindowForward(of tab: BrowserTab) { miniWindowsForward.append(tab) }
    var broughtForward: [BrowserTab] = []
    func bringPageForward(_ tab: BrowserTab) { broughtForward.append(tab) }
    var newPagesShown: [BrowserTab] = []
    func extensionShowedNewPage(_ tab: BrowserTab) { newPagesShown.append(tab) }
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
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("rt-"))!), effects: effects)
    db = try AppDatabase.inMemory()
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: HistoryStore(database: db))
    host = Host()
    runtime.host = host
    // Its default reads the keys held right now on this Mac: a ⌘⌥ or a ⇧ pressed anywhere during a run changes where links open.
    runtime.linkClickModifiers = { [] }
  }

  override func tearDown() async throws {
    closedWindowTime.finish()
    try await super.tearDown()
  }

  func openTab(_ url: String) -> BrowserTab {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    return tab
  }

  func mock(_ tab: BrowserTab) -> MockBrowserHandle { runtime.browser(for: tab) as! MockBrowserHandle }

  private func nextTurn() async { await Task.yield(); try? await Task.sleep(for: .milliseconds(2)) }

  /// A held error card's cap and limit end when the test moves this scheduler past them.
  private func errorHoldScheduler() -> ManualScheduler {
    let scheduler = ManualScheduler()
    runtime.errorHoldScheduler = scheduler
    return scheduler
  }

  /// Lets a held error card's draw check answer and end what it ends, with no real wait.
  private func drainDrawCheck() async { for _ in 0..<20 { await Task.yield() } }

  /// The band's holds end when the test moves this scheduler past their deadline.
  private func holdScheduler() -> ManualScheduler {
    let scheduler = ManualScheduler()
    runtime.toolbarHoldScheduler = scheduler
    return scheduler
  }

  /// A key read while a view of Dew's own has the keyboard asks which page holds the responder
  /// (`AppState.browserHandle(containing:)`), among the pages with a browser: a page of an open workspace or a favorite,
  /// never a page of an archived workspace.
  func testPageBrowserContainingAViewFindsPagesOfOpenWorkspacesAndFavorites() {
    let page = openTab("https://a.example/")
    let inside = NSView()
    mock(page).view.addSubview(inside)
    XCTAssertTrue(runtime.pageBrowser(containing: inside) as? MockBrowserHandle === mock(page), "a view in the page")
    XCTAssertTrue(runtime.pageBrowser(containing: mock(page).view) as? MockBrowserHandle === mock(page), "the page's own view")
    XCTAssertNil(runtime.pageBrowser(containing: NSView()), "a view in no page")

    let favorite = BrowserTab(url: URL(string: "https://mail.example/")!, title: "Mail")
    library.insertFavorite(favorite, in: .shared)
    runtime.ensureBrowser(for: favorite)
    XCTAssertTrue(runtime.pageBrowser(containing: mock(favorite).view) as? MockBrowserHandle === mock(favorite), "an applet")

    let other = Workspace(title: "Later")
    library.addToWorkspaces(other)
    let archived = actions.createTab(in: other, url: URL(string: "https://b.example/")!, switchToTab: false)!
    runtime.ensureBrowser(for: archived)
    let archivedView = mock(archived).view
    XCTAssertTrue(runtime.pageBrowser(containing: archivedView) as? MockBrowserHandle === mock(archived), "open: found")
    WorkspaceArchivalUseCase.archive(other, in: library)
    XCTAssertNotNil(runtime.browser(for: archived), "its browser is still there")
    XCTAssertNil(runtime.pageBrowser(containing: archivedView), "a page of an archived workspace")
  }

  func testDocumentLifecycleIgnoresGenericLoadingUpdatesButIncludesReload() {
    var documents: [UUID] = []
    var loaded: [UUID] = []
    runtime.onDocumentLoadStarted = { id, _ in documents.append(id) }
    runtime.onDocumentLoaded = { loaded.append($0) }
    let tab = openTab("https://login.test/")
    let browser = mock(tab)
    XCTAssertEqual(documents, [tab.id])
    XCTAssertEqual(loaded, [tab.id])
    // Chromium also reports loading changes for subframes. They must not clear main-page password state
    // (`onDocumentLoadStarted` stays at the single main-document navigation), while a subframe load ending still
    // notifies `onDocumentLoaded` (see `testTheLoadedHooksRunOnceForEachLoadNotForEachReport`).
    browser.simulateLoading(true)
    browser.simulateLoading(false)
    XCTAssertEqual(documents, [tab.id])
    let loadedBeforeReload = loaded.count
    browser.reload(ignoringCache: false)
    XCTAssertEqual(documents, [tab.id, tab.id], "a same-URL reload is a new document")
    XCTAssertEqual(loaded.count, loadedBeforeReload + 1, "a same-URL reload fires onDocumentLoaded once it finishes")
  }

  func testCoalescedLoadedUpdateAfterMainDocumentCommitRestoresHasCompletedLoad() {
    let tab = openTab("https://example.test/one")
    let browser = mock(tab)
    XCTAssertTrue(tab.liveState.hasCompletedLoad)
    // Next document commits (bumping `documentGeneration`, which clears `hasCompletedLoad`) while Chromium coalesces
    // the load straight to `!isLoading` without an intermediate `.loading` report.
    browser.delegate?.browserDidStartMainDocument(browser)
    XCTAssertFalse(tab.liveState.hasCompletedLoad)
    XCTAssertEqual(tab.liveState.loadPhase, .loaded(nil))
    final class Counter: @unchecked Sendable { var value = 0 }
    let phaseWakes = Counter()
    withObservationTracking { _ = tab.liveState.loadPhase } onChange: { phaseWakes.value += 1 }
    browser.simulateLateLoadingEndNotification()
    XCTAssertTrue(tab.liveState.hasCompletedLoad, "TabRuntime.apply must restore completion even when loadPhase stays .loaded(nil)")
    XCTAssertEqual(phaseWakes.value, 0, "unchanged loadPhase must not wake phase readers")
  }

  func testDisplaysEditableFocusQuietDuringRapidScriptFlipsAndImmediateForPersonInput() {
    let tab = openTab("https://app.test/")
    let browser = mock(tab)
    var recentInput = false
    var pendingFire: (@MainActor () -> Void)?
    var pendingTask: Task<Void, Never>?
    runtime.isRecentPersonInput = { recentInput }
    runtime.scheduleEditableFocusDisplay = { fire in
      let task = Task<Void, Never> {}
      pendingTask = task
      pendingFire = { if !task.isCancelled { fire() } }
      return task
    }

    // Script-driven focus followed by blur within the settle window: logical state tracks immediately, display stays quiet.
    browser.simulateEditableFocus(true)
    XCTAssertTrue(tab.liveState.isEditableFocused)
    XCTAssertFalse(tab.liveState.displaysEditableFocused)
    browser.simulateEditableFocus(false)
    XCTAssertTrue(pendingTask?.isCancelled == true, "blurring cancels the pending script-focus display timer")
    pendingFire?()
    XCTAssertFalse(tab.liveState.isEditableFocused)
    XCTAssertFalse(tab.liveState.displaysEditableFocused)

    // Sustained script-driven focus surfaces once its settle window expires, and clears immediately on blur.
    browser.simulateEditableFocus(true)
    XCTAssertFalse(tab.liveState.displaysEditableFocused)
    pendingFire?()
    XCTAssertTrue(tab.liveState.displaysEditableFocused)
    browser.simulateEditableFocus(false)
    XCTAssertFalse(tab.liveState.displaysEditableFocused)

    // Recent user input surfaces immediately without waiting.
    recentInput = true
    browser.simulateEditableFocus(true)
    XCTAssertTrue(tab.liveState.displaysEditableFocused)
  }

  func testLazyBrowserMirrorsStateAndRecordsHistory() async throws {
    // The visit is written off the main actor: counted once it's in, however late a loaded Mac gets to it.
    let recorded = expectation(description: "the visit is written")
    recorded.assertForOverFulfill = false
    runtime.onVisitRecorded = { _, _ in recorded.fulfill() }
    let tab = openTab("https://github.com/dewbrowser")
    XCTAssertTrue(tab.liveState.hasBrowser)
    XCTAssertEqual(tab.title, "Github – dewbrowser")
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil))
    XCTAssertNotNil(tab.faviconURL)
    XCTAssertNotNil(tab.liveState.pageTopColor)
    await fulfillment(of: [recorded], timeout: 10)
    let count = try await HistoryStore(database: db).itemCount()
    XCTAssertEqual(count, 1)
  }

  /// Single-page app route changes (`history.pushState`, e.g. Slack channel switches) record visits without stamping
  /// the previous route's stale or coalesced title onto the new URL, update the exact visit once `document.title`
  /// arrives, ignore later unread-count flashes, and ignore non-app / query-only / fragment-only URL changes.
  func testSPARouteChangeRecordsHistoryAndUpdatesDelayedTitle() async throws {
    let store = HistoryStore(database: db)
    let index = HistoryIndex()
    await index.load(from: store)
    var onVisit: (() -> Void)?
    var onTitle: (() -> Void)?
    runtime.onVisitRecorded = { result, tabID in
      index.noteVisit(result, tabID: tabID)
      let done = onVisit; onVisit = nil; done?()
    }
    runtime.onHistoryTitleUpdated = { visitID, url, title in
      index.updateTitle(title, forVisitID: visitID, url: url)
      let done = onTitle; onTitle = nil; done?()
    }

    let general = URL(string: "https://app.slack.com/client/T01NORTH/C01GEN")!
    let roadmap = URL(string: "https://app.slack.com/client/T01NORTH/C02ROAD")!
    let tab = openTab("about:blank")
    let browser = mock(tab)
    // Initial Slack load starts with placeholder "Slack" title before React hydrates the channel title.
    browser.pageTitles[general] = "Slack"
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.load(general)
    }
    let generalPlaceholder = try await store.item(for: general)?.title
    XCTAssertNil(generalPlaceholder, "placeholder 'Slack' title is not stored")

    await withCheckedContinuation { cont in
      onTitle = { cont.resume() }
      browser.simulateTitleChange("general (Channel) - Northwind - Slack")
    }
    let generalTitle = try await store.item(for: general)?.title
    XCTAssertEqual(generalTitle, "general (Channel) - Northwind - Slack")

    // Later unread-count title flash must NOT overwrite the stored channel title (one-shot already disarmed).
    browser.simulateTitleChange("2 new items - Northwind - Slack")
    // Coalesced: A's unread title change + pushState to #roadmap in one run-loop turn must NOT stamp A's title onto B.
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.simulateTitleChange("3 new items - Northwind - Slack", deliver: false)
      browser.simulateAddressChange(to: roadmap)
    }
    let generalAfterFlash = try await store.item(for: general)?.title
    XCTAssertEqual(generalAfterFlash, "general (Channel) - Northwind - Slack", "unread flash must not overwrite channel")
    let beforeTitle = try await store.item(for: roadmap)
    XCTAssertNotNil(beforeTitle, "SPA pushState recorded a visit")
    XCTAssertNil(beforeTitle?.title, "coalesced previous route's title is not stamped onto the new URL")

    // An intermediate noise title or unread-mark variant of the previous route is ignored without disarming.
    browser.simulateTitleChange("1 new item - Northwind - Slack")
    browser.simulateTitleChange("* general (Channel) - Northwind - Slack")
    browser.simulateTitleChange("(2) * general (Channel) - Northwind - Slack")
    // A query/fragment change or subframe load while the title is still pending keeps it armed and writes to the
    // original visit URL even if the title arrives before the subframe finishes loading.
    browser.simulateAddressChange(to: URL(string: "https://app.slack.com/client/T01NORTH/C02ROAD?tab=messages")!)
    browser.simulateSubframeLoading(true)
    // React updates document.title during subframe load -> both HistoryStore and HistoryIndex get the real title.
    await withCheckedContinuation { cont in
      onTitle = { cont.resume() }
      browser.simulateTitleChange("roadmap (Channel) - Northwind - Slack")
    }
    browser.simulateSubframeLoading(false)
    let updatedTitle = try await store.item(for: roadmap)?.title
    XCTAssertEqual(updatedTitle, "roadmap (Channel) - Northwind - Slack")
    XCTAssertEqual(index.entries.first { $0.url == roadmap }?.lastVisitTitle, "roadmap (Channel) - Northwind - Slack")

    // Fast A -> B -> A before B ever changes `document.title` (CEF suppresses `.title` for unchanged text on return):
    // returning to A reuses A's retained real title without needing another title event.
    let bounced = URL(string: "https://app.slack.com/client/T01NORTH/C06BOUNCE")!
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.simulateAddressChange(to: bounced)
    }
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.simulateAddressChange(to: roadmap)
    }
    // No simulateTitleChange emitted here; verify the return visit to #roadmap already got its title!

    // Coalesced: channel A's real title arrives in the SAME batch as pushState to channel B -> A gets its title,
    // and B is recorded with no title (not A's title).
    let design = URL(string: "https://app.slack.com/client/T01NORTH/C04DESIGN")!
    let random = URL(string: "https://app.slack.com/client/T01NORTH/C05RANDOM")!
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.simulateAddressChange(to: design)
    }
    var designTitled = false
    await withCheckedContinuation { cont in
      onTitle = { designTitled = true }
      onVisit = { cont.resume() }
      browser.simulateTitleChange("design (Channel) - Northwind - Slack", deliver: false)
      browser.simulateAddressChange(to: random)
    }
    // Wait for both queued writes (title for design, then visit for random) — random's visit ran after design's title!
    XCTAssertTrue(designTitled, "pending channel A received its coalesced real title before B armed")
    let designTitle = try await store.item(for: design)?.title
    let randomTitle = try await store.item(for: random)?.title
    XCTAssertEqual(designTitle, "design (Channel) - Northwind - Slack")
    XCTAssertNil(randomTitle, "channel B must not inherit channel A's coalesced title")
    let roadmapVisits = try await store.visits(for: roadmap)
    XCTAssertEqual(roadmapVisits.count, 2)
    XCTAssertEqual(roadmapVisits.last?.title, "roadmap (Channel) - Northwind - Slack",
                   "A -> B -> A return visit before B got a title must still accept A's title")

    // Returning to #general via pushState + delayed title fills the NEW visit's title even though item.title already matches.
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.simulateAddressChange(to: general)
    }
    browser.simulateTitleChange("general (Channel) - Northwind - Slack")
    // Flush the serialized history queue by recording a subsequent load on a non-app site.
    let maps = URL(string: "https://maps.google.com/maps/@37.7,-122.4,15z")!
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.load(maps)
    }
    let generalVisits = try await store.visits(for: general)
    XCTAssertEqual(generalVisits.count, 2)
    XCTAssertEqual(generalVisits.last?.title, "general (Channel) - Northwind - Slack", "return visit gets its delayed title")

    // Non-app replaceState (Google Maps pan), fragment-only, and query-only changes must NOT record history.
    let countBeforeNoise = try await store.visitCount()
    browser.simulateAddressChange(to: URL(string: "https://maps.google.com/maps/@37.8,-122.5,15z")!)
    browser.simulateAddressChange(to: URL(string: "https://maps.google.com/maps/@37.8,-122.5,15z#section")!)
    browser.simulateAddressChange(to: URL(string: "https://maps.google.com/maps/@37.8,-122.5,15z?q=coffee")!)
    // Also query/fragment changes on a registered app (Slack) must NOT record history.
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.load(roadmap)
    }
    let countAfterSlackLoad = try await store.visitCount()
    XCTAssertEqual(countAfterSlackLoad, countBeforeNoise + 1, "maps pan/query/fragment recorded 0 visits")
    browser.simulateAddressChange(to: URL(string: "https://app.slack.com/client/T01NORTH/C02ROAD?tab=files")!)
    browser.simulateAddressChange(to: URL(string: "https://app.slack.com/client/T01NORTH/C02ROAD?tab=files#top")!)
    let countAfterQueryFrag = try await store.visitCount()
    XCTAssertEqual(countAfterQueryFrag, countAfterSlackLoad, "query/fragment pushState on Slack recorded 0 visits")

    // Distinct full main-document loads whose URLs differ only by query (e.g. Google Calendar events) BOTH record.
    let cal1 = URL(string: "https://calendar.google.com/calendar/u/0/r/eventedit?eid=one")!
    let cal2 = URL(string: "https://calendar.google.com/calendar/u/0/r/eventedit?eid=two")!
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.load(cal1)
    }
    await withCheckedContinuation { cont in
      onVisit = { cont.resume() }
      browser.load(cal2)
    }
    let cal1Item = try await store.item(for: cal1)
    let cal2Item = try await store.item(for: cal2)
    XCTAssertNotNil(cal1Item, "first full load recorded")
    XCTAssertNotNil(cal2Item, "second full load with different query recorded across main-document loads")

    // A late title from an older visit on Tab 1 must NOT overwrite a newer visit's title from Tab 2.
    let sharedURL = URL(string: "https://app.slack.com/client/T01NORTH/C09SHARED")!
    let olderVisit = try await store.recordVisit(.init(url: sharedURL, title: "", visitTime: Date(timeIntervalSince1970: 100)))!
    _ = try await store.recordVisit(.init(url: sharedURL, title: "shared-new (Channel) - Northwind - Slack",
                                          visitTime: Date(timeIntervalSince1970: 200)))!
    let changed = try await store.updateTitle("shared-old (Channel) - Northwind - Slack", forVisitID: olderVisit.visit.id!, url: sharedURL)
    XCTAssertFalse(changed, "older visit must not overwrite newer visit's item title")
    let sharedItemTitle = try await store.item(for: sharedURL)?.title
    XCTAssertEqual(sharedItemTitle, "shared-new (Channel) - Northwind - Slack")
    let olderVisits = try await store.visits(for: sharedURL)
    XCTAssertEqual(olderVisits.first?.title, "shared-old (Channel) - Northwind - Slack", "older visit row itself is updated")
  }

  /// Unified top bar: the card's band takes the page's top color, and keeps the previous page's while the next loads
  /// (the engine clears its colors at every load start; the band would flash on every link).
  func testToolbarColorFollowsThePageAndOutlivesTheNextLoad() async {
    let tab = openTab("https://theme.test/")
    let themed = MockPage.themeColor(for: URL(string: "https://theme.test/")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(themed), "the page's top color")
    mock(tab).load(URL(string: "https://slow.test/")!)
    XCTAssertTrue(tab.liveState.isLoading)
    XCTAssertNil(tab.liveState.pageTopColor, "the engine cleared the colors for the next page")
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
    let holds = holdScheduler()
    let tab = openTab("https://site.test/")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.samplesTopOnLoad = false
    // A busy top (sampled, nothing measurable) releases the hold at once.
    browser.load(URL(string: "https://site.test/busy")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header))
    browser.simulateColors(background: white, sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
    // No sample at all: the deadline gives the band the page's reported colors.
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.load(URL(string: "https://site.test/slow-sample")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header))
    holds.advance(by: .seconds(runtime.toolbarHoldDuration))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
  }

  func testAPageShownAgainStartsWithItsOwnLook() async throws {
    let holds = holdScheduler()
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
    holds.advance(by: .seconds(runtime.toolbarHoldDuration))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header), "…and past the same-site hold's deadline")
    browser.simulateColors(background: white, top: RGBA(hex: "0B2A6F")!, sampled: true)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(RGBA(hex: "0B2A6F")!), "sampled at its top again: the new look")
  }

  func testASampleAfterASameDocumentNavigationIsRememberedForThatPage() async throws {
    let holds = holdScheduler()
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
    holds.advance(by: .seconds(runtime.toolbarHoldDuration))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header))
  }

  func testAColorReportAfterASameDocumentNavigationIsntRememberedForThePreviousPage() async throws {
    let holds = holdScheduler()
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
    holds.advance(by: .seconds(runtime.toolbarHoldDuration))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
  }

  func testACaptureAndALaterReportDeliveredTogetherRememberTheCapturesColors() async throws {
    let holds = holdScheduler()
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
    holds.advance(by: .seconds(runtime.toolbarHoldDuration))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white), "/a remembered with its colors at the capture")
  }

  func testAnotherPageOfTheSameSiteIsntGivenThisPagesLookForLong() async throws {
    let holds = holdScheduler()
    let tab = openTab("https://site.test/a")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://site.test/never-seen#section")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header), "held briefly")
    holds.advance(by: .seconds(runtime.toolbarHoldDuration))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white), "then its own reported colors, not a's look")
  }

  func testOtherSitesAndUnsampledBandsAreNotHeld() async {
    let tab = openTab("https://site.test/")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://other.test/")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white), "another site's colors show as they arrive")
    // The band now shows colors reported before any sample: the next same-site link isn't held either.
    browser.simulateColors(theme: header, background: white, sampled: false)
    browser.load(URL(string: "https://other.test/2")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(white))
  }

  /// Scrolled from the top, the band follows what's under the bar as the page moves, changing color during the scroll
  /// rather than when it stops; back at the top, the top's look.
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
    let holds = holdScheduler()
    let tab = openTab("https://site.test/a")
    let browser = mock(tab)
    browser.simulateColors(background: white, top: header, sampled: true)
    browser.samplesTopOnLoad = false
    browser.load(URL(string: "https://site.test/b")!)
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(header), "held")
    let blue = RGBA(hex: "0B2A6F")!
    browser.simulateScroll(fromTop: true, underBar: .color(blue))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(blue), "opened scrolled: what's under the bar")
    holds.advance(by: .seconds(runtime.toolbarHoldDuration))
    XCTAssertEqual(tab.liveState.toolbarAppearance, .solid(blue), "the hold's deadline doesn't take it back")
  }

  /// The white that shows first while a page loads never reaches the band. A page that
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

    // Nor a page of a deleted workspace: Dew no longer lists it, so a browser made for it would never close.
    let gone = Workspace(title: "Gone")
    library.addToWorkspaces(gone)
    let shown = actions.createTab(in: gone, url: URL(string: "https://gone.test/")!)!
    runtime.ensureBrowser(for: shown)
    actions.deleteWorkspace(gone)
    runtime.unload(shown)
    XCTAssertNil(runtime.ensureBrowser(for: shown), "a stale pane must not resurrect a deleted workspace's page")
    XCTAssertEqual(runtime.loadedTabCount, 0)
    effects.undoStack.last?.undo()
    XCTAssertNotNil(runtime.ensureBrowser(for: shown), "Undo brings the workspace back, and its pages load again")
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
    let loaded = await pollUntil(timeout: 5) { tab.liveState.loadState == .loaded(nil) }
    XCTAssertTrue(loaded)
    XCTAssertFalse(tab.liveState.openingFromExternalLink, "over once the first page has loaded")
    engine.loadDuration = .zero
    mock(tab).load(URL(string: "https://example.com")!)
    await nextTurn()
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil))
    XCTAssertEqual(host.redirected.count, 1, "later navigations stay where the page is")
  }

  func testRedirectOfOtherPagesIsNotReported() async {
    engine.loadDuration = .milliseconds(200)
    let tab = openTab("https://redirect.test/r")
    mock(tab).load(URL(string: "https://github.com/x")!)
    await nextTurn()
    XCTAssertTrue(host.redirected.isEmpty)
  }

  /// A page can't open Dew's own pages (`dew://extensions` is Chromium's extension manager under Dew's name): no new
  /// page, so none keeps that address and loads it later.
  func testAPageCantOpenDewsOwnPages() async {
    let source = openTab("https://a.com")
    for url in ["dew://extensions", "dew://extensions/?id=x", "dew://newpage"] {
      mock(source).simulateWindowOpen(url: URL(string: url)!, disposition: .newForegroundTab)
    }
    await nextTurn()
    XCTAssertEqual(ws.tabs.count, 1, "\(ws.tabs.map { $0.url?.absoluteString ?? "nil" })")
    XCTAssertTrue(ws.primaryTab === source)
  }

  func testCommandClickOpensBackgroundChild() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await nextTurn()
    XCTAssertEqual(ws.tabs.count, 2)
    XCTAssertTrue(ws.primaryTab === source, "background child doesn't steal focus")
  }

  // MARK: A link's context menu ("Open Link as Subpage / as Side Page / in Separate Page")

  private func link(_ url: String) -> ContextMenuContext { ContextMenuContext(linkURL: URL(string: url)!) }

  func testALinksMenuOffersItsThreeOpenItems() {
    let source = openTab("https://a.com")
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: link("https://www.youtube.com/watch?v=x")).map(\.title),
                   ["Open Link as Subpage", "Open Link as Side Page", "Open Link in Separate Page"])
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

  // MARK: A selection's context menu ("Search <engine> for “…”")

  /// The person's engine names the item (Google until one is set); it goes with the selection's own items (after Dew's
  /// group, no separator), in a field too, and never for a selection of only spaces.
  func testASelectionsMenuSearchesThePersonsEngine() {
    let source = openTab("https://a.com")
    runtime.contextMenuProviders["dewAgent.chat"] = PageContextMenuProvider(items: { _, _ in [ContextMenuAction(id: "dewAgent.ask", title: "Ask Dew")] },
                                                                         perform: { _, _, _ in })
    let selection = ContextMenuContext(selectionText: "red  flowers")
    let items = runtime.contextMenuActions(for: source, context: selection)
    XCTAssertEqual(items.map(\.title), ["Ask Dew", "Search Google for “red flowers”"])
    XCTAssertEqual(items.map(\.placement), [.top, .selection])
    runtime.searchEngine = { .duckDuckGo }
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: ContextMenuContext(selectionText: "x", isEditable: true)).last?.title,
                   "Search DuckDuckGo for “x”", "in a field too")
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: ContextMenuContext(selectionText: " \n ")).map(\.title), ["Ask Dew"])
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: ContextMenuContext()).map(\.title), ["Ask Dew"])
  }

  /// A selection the address bar would open is "Go to <it>" instead of a search, as in Chrome: only a web address, and
  /// not the right-clicked link's own.
  func testASelectionThatIsAnAddressIsGoToInsteadOfSearch() {
    runtime.searchEngine = { .duckDuckGo }
    let source = openTab("https://a.com")
    let rows: [(selection: String, link: String?, title: String?)] = [
      ("example.com", nil, "Go to example.com"),
      (" https://example.com/a?b=1\n", nil, "Go to https://example.com/a?b=1"),
      ("localhost:8080/app", nil, "Go to localhost:8080/app"),
      ("red flowers", nil, "Search DuckDuckGo for “red flowers”"),
      ("example.com", "http://example.com/", nil),
      ("example.com", "https://other.com/", "Go to example.com"),
      ("mailto:a@example.com", nil, nil),
      ("javascript:alert(1)", nil, nil),
      ("data:text/plain,hi", nil, nil),
    ]
    for row in rows {
      let context = ContextMenuContext(linkURL: row.link.flatMap(URL.init(string:)), selectionText: row.selection)
      let items = runtime.contextMenuActions(for: source, context: context, keys: [TabRuntime.selectionContextMenuKey])
      XCTAssertEqual(items.map(\.title), row.title.map { [$0] } ?? [], "\(row.selection) on \(row.link ?? "no link")")
    }
    runtime.performContextMenuAction(TabRuntime.selectionGoToID, tab: source, context: ContextMenuContext(selectionText: "example.com"))
    XCTAssertEqual(ws.tabs.last?.url?.absoluteString, "http://example.com", "opened as the address bar would")
    XCTAssertTrue(ws.tabs.last?.parent === source, "a subpage of the page")
    XCTAssertTrue(ws.primaryTab === ws.tabs.last, "switched to")
  }

  /// Picking it opens the engine's results for the whole selection as a subpage of the page, switched to (Chrome opens
  /// it in a tab in front); from a mini-window, "Open subpage?" first, as a link's subpage.
  func testSearchingASelectionOpensASwitchedToSubpage() {
    runtime.searchEngine = { .duckDuckGo }
    let source = openTab("https://a.com")
    let selection = ContextMenuContext(selectionText: "red\nflowers")
    runtime.performContextMenuAction(TabRuntime.selectionSearchID, tab: source, context: selection)
    XCTAssertEqual(ws.tabs.count, 2)
    XCTAssertTrue(ws.tabs[1].parent === source, "a subpage of the page")
    XCTAssertEqual(ws.tabs[1].url?.absoluteString, "https://duckduckgo.com/?q=red%20flowers")
    XCTAssertTrue(ws.primaryTab === ws.tabs[1], "switched to")

    source.liveState.miniWindowID = UUID()
    runtime.performContextMenuAction(TabRuntime.selectionSearchID, tab: source, context: selection)
    XCTAssertEqual(host.subpageAsks.count, 1, "\"Open subpage?\" in the mini-window")
    XCTAssertEqual(ws.tabs.count, 2, "nothing opens before the answer")
  }

  // MARK: An image's context menu (the link's three open items, "Set as Workspace icon / Profile Photo")

  private func image(_ url: String, link: String? = nil) -> ContextMenuContext {
    ContextMenuContext(linkURL: link.flatMap(URL.init(string:)), imageURL: URL(string: url)!)
  }

  private let imageOpenItems = ["Open Image as Subpage", "Open Image as Side Page", "Open Image in Separate Page"]

  func testAnImagesMenuOpensItAsALinkAndUsesItAsTheWorkspaceIcon() {
    let source = openTab("https://a.com")
    XCTAssertEqual(runtime.contextMenuActions(for: source, context: image("https://i.com/p.png")).map(\.title),
                   imageOpenItems + ["", "Set as Workspace Icon"], "no profile photo without an account")
    XCTAssertTrue(runtime.contextMenuActions(for: source, context: image("data:image/png;base64,AAAA")).isEmpty, "not a data: image")

    let thumbnail = runtime.contextMenuActions(for: source, context: image("https://i.ytimg.com/t.jpg", link: "https://www.youtube.com/watch?v=x"))
    XCTAssertEqual(thumbnail.map(\.title), ["Open Link as Subpage", "Open Link as Side Page", "Open Link in Separate Page", ""]
                   + imageOpenItems + ["", "Set as Workspace Icon"], "a linked image: the link's items first")
    XCTAssertTrue(thumbnail[3].isSeparator)

    // Agent hub's icon is Dew's (`editWorkspace` leaves it): no item that would do nothing.
    let inHub = Fixture.tab("https://q.com", in: actions.ensureAgents())
    runtime.ensureBrowser(for: inHub)
    XCTAssertEqual(runtime.contextMenuActions(for: inHub, context: image("https://i.com/p.png")).map(\.title), imageOpenItems,
                   "no Set as Workspace Icon in Agent hub")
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

  /// Chromium remembers ⌘+ / ⌘− per site: a page going to another site leaves that site's zoom to it unless a row asks
  /// for one. The page's level is still the last site's as it arrives, so the last site's ⌘+ isn't read as the next's.
  func testAPageArrivingOnASiteSetsOnlyTheZoomARowAsksFor() async {
    let tab = openTab("https://a.com")
    let browser = mock(tab)
    runtime.setVisibleTabs([tab])
    await nextTurn()
    let cmdPlus = Foundation.log(1.1) / Foundation.log(1.2)
    browser.setZoomLevel(cmdPlus)  // ⌘+ on a.com
    browser.load(URL(string: "https://b.com/")!)
    await nextTurn()
    XCTAssertEqual(tab.url?.host(), "b.com")
    XCTAssertEqual(browser.state.zoomLevel, cmdPlus, accuracy: 0.0001, "b.com's own remembered zoom isn't set to 100 %")

    let site = PagePreference(host: "c.com")
    site.zoomFactor = 1.25
    library.addPagePreference(site)
    browser.load(URL(string: "https://c.com/")!)
    await nextTurn()
    XCTAssertEqual(browser.state.zoomLevel, Foundation.log(1.25) / Foundation.log(1.2), accuracy: 0.0001, "a site's own zoom")

    library.defaultPagePreference.zoomFactor = 0.9
    browser.load(URL(string: "https://d.com/")!)
    await nextTurn()
    XCTAssertEqual(browser.state.zoomLevel, Foundation.log(0.9) / Foundation.log(1.2), accuracy: 0.0001, "a default that isn't 100 %")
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

  // MARK: Peek

  private func pinnedTab(_ url: String) -> BrowserTab {
    let tab = openTab(url)
    tab.pinned = true
    tab.pinnedURL = tab.url
    return tab
  }

  func testAPinnedPagesLinkOpensInPeekAndNothingIsAdded() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    XCTAssertEqual(ws.tabs.count, 1, "no page added")
    XCTAssertEqual(host.popups.count, 1)
    let peek = try XCTUnwrap(runtime.popupHandle(for: source) as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertTrue(host.popups[0].1 === source)
    XCTAssertTrue(ws.primaryTab === source, "the locked page stays")
    // Its page's row shows the Peek in its icon's corner: its address, then its icon as the engine gives it.
    XCTAssertEqual(source.liveState.peekFace?.browserID, peek.id)
    peek.load(URL(string: "https://figma.test/file")!)
    await nextTurn()
    XCTAssertEqual(source.liveState.peekFace?.url?.host(), "figma.test")
    XCTAssertNotNil(source.liveState.peekFace?.image, "the engine's icon")
    // A link in it to another site: the last site's icon goes with its document, the new one's comes with its load.
    engine.holdsLoads = true
    peek.load(URL(string: "https://other.test/")!)
    XCTAssertEqual(source.liveState.peekFace?.url?.host(), "other.test")
    XCTAssertNil(source.liveState.peekFace?.image, "a new document drops the last one's icon")
    engine.holdsLoads = false
    // Another page's Peek is its own; closed, the row stops showing it.
    let other = pinnedTab("https://notes.test")
    XCTAssertNil(other.liveState.peekFace)
    runtime.closePeek(peek)
    XCTAssertNil(source.liveState.peekFace, "closed: no longer on its row")
  }

  /// A page has one Peek at a time (`TabRuntime.livePeek`): another link the page would peek meanwhile (a pinned page's
  /// script opening one) opens as a page, so the Peek there (and what was typed in it, waiting with its page while the
  /// window shows another) stays.
  func testAPagesSecondPeekOpensAsAPageWhileOneIsOpen() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    let first = try XCTUnwrap(runtime.livePeek(of: source))
    mock(source).simulateWindowOpen(url: URL(string: "https://docs.test/spec")!, disposition: .newForegroundTab)
    await nextTurn()
    XCTAssertTrue(runtime.livePeek(of: source) === first, "the open Peek stays")
    XCTAssertTrue(runtime.popupHandle(for: source) === first, "its page still links to it")
    XCTAssertEqual(ws.tabs.count, 2, "the second link opened as a page")
    // A site's own pop-up from the page meanwhile is its page's, and leaves the link to the Peek.
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.test")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    XCTAssertTrue(runtime.popupHandle(for: source) === first, "a pop-up doesn't take the Peek's place")
    XCTAssertEqual(source.liveState.peekFace?.browserID, first.id)
  }

  /// A Peek left waiting with its page doesn't keep the page loaded for good, as a site's own pop-up does: past its wait
  /// the page is freed like any other, and its Peek is closed with it.
  func testAPageWithAWaitingPeekIsStillFreedOnceIdle() async throws {
    let source = pinnedTab("https://roadmap.test")
    let shown = openTab("https://shown.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    XCTAssertNotNil(runtime.livePeek(of: source))
    let popup = openTab("https://mail.test/")
    mock(popup).simulateWindowOpen(url: URL(string: "https://accounts.test")!, disposition: .newPopup,
                                   features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    for page in [source, popup] { page.lastAccessed = Date(timeIntervalSince1970: 1) }
    runtime.setVisibleTabs([shown])
    runtime.runSuspensionPass()
    XCTAssertTrue(source.liveState.isDiscarded || runtime.browser(for: source) == nil, "its Peek doesn't keep it")
    XCTAssertNotNil(runtime.browser(for: popup), "a site's pop-up still keeps its page")
    XCTAssertFalse(popup.liveState.isDiscarded)
  }

  func testAPeeksFullScreenGoesToTheHostAfterTheEnginesReportAndNoOtherPagesDoes() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://video.test/watch")!, disposition: .newForegroundTab)
    let page = openTab("https://a.test")
    mock(page).simulateWindowOpen(url: URL(string: "https://accounts.test")!, disposition: .newPopup,
                                  features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source) as? MockBrowserHandle)
    let popup = try XCTUnwrap(runtime.popupHandle(for: page) as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertFalse(runtime.isPeek(popup))
    peek.simulateHTMLFullscreen(true)
    popup.simulateHTMLFullscreen(true)
    mock(page).simulateHTMLFullscreen(true)
    XCTAssertTrue(host.fullScreenPeeks.isEmpty, "not inside the engine's report: keeping it moves its view")
    await nextTurn()
    XCTAssertEqual(host.fullScreenPeeks.map(\.id), [peek.id], "only the Peek's, once")
    // Gone from Peek before the turn (closed with Esc, kept): nothing to make a page of.
    peek.simulateHTMLFullscreen(false)
    peek.simulateHTMLFullscreen(true)
    runtime.closePeek(peek)
    await nextTurn()
    XCTAssertEqual(host.fullScreenPeeks.count, 1, "a closed Peek isn't made a page")
    // In and out of full screen within the turn: it stays a Peek.
    mock(source).simulateWindowOpen(url: URL(string: "https://video.test/clip")!, disposition: .newForegroundTab)
    await nextTurn()
    let again = try XCTUnwrap(runtime.popupHandle(for: source) as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(again))
    again.simulateHTMLFullscreen(true)
    again.simulateHTMLFullscreen(false)
    await nextTurn()
    XCTAssertEqual(host.fullScreenPeeks.count, 1, "a page in and out of full screen within the turn stays a Peek")
  }

  func testANormalPagesLinkStillOpensAPageAndASitePopupIsNoPeek() async throws {
    let source = openTab("https://a.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://b.test")!, disposition: .newForegroundTab)
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.test")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    XCTAssertEqual(ws.tabs.count, 2, "target=_blank on a normal page: a subpage, as before")
    let popup = try XCTUnwrap(runtime.popupHandle(for: source))
    XCTAssertFalse(runtime.isPeek(popup), "a site's pop-up stays a pop-up")
  }

  func testCommandOptionClickPeeksOnAnyPageAndCommandClickDoesNot() async throws {
    let source = openTab("https://a.test")
    runtime.linkClickModifiers = { [.command, .option] }
    // Chromium 154 opens a ⌘⌥-click in its split view (a new window to the runtime).
    mock(source).simulateWindowOpen(url: URL(string: "https://b.test")!, disposition: .newWindow)
    await nextTurn()
    XCTAssertEqual(ws.tabs.count, 1)
    XCTAssertTrue(try runtime.isPeek(XCTUnwrap(runtime.popupHandle(for: source))), "⌘⌥-click: Peek")
    host.popups.removeAll()
    runtime.closePopup(try XCTUnwrap(runtime.popupHandle(for: source)))
    runtime.linkClickModifiers = { .command }
    mock(source).simulateWindowOpen(url: URL(string: "https://c.test")!, disposition: .newBackgroundTab)
    await nextTurn()
    XCTAssertTrue(host.popups.isEmpty)
    XCTAssertEqual(ws.tabs.count, 2, "⌘-click: a background subpage, as before")
    runtime.linkClickModifiers = { .shift }
    mock(source).simulateWindowOpen(url: URL(string: "https://d.test")!, disposition: .newWindow)
    await nextTurn()
    XCTAssertTrue(host.popups.isEmpty)
    XCTAssertTrue(ws.secondaryTab?.url?.host() == "d.test", "⇧-click: the split screen, as before")
  }

  func testAPlainClickToAnotherSiteOnAPinnedPagePeeksAndTheSameSiteNavigates() async throws {
    let source = pinnedTab("https://roadmap.test/board")
    let page = mock(source)
    page.simulateNavigation(to: URL(string: "https://roadmap.test/card/4")!, userGesture: true, isRedirect: false)
    XCTAssertEqual(page.loadedURLs.last?.path(), "/card/4", "the same site: it navigates, as before")
    XCTAssertTrue(host.popups.isEmpty)
    page.simulateNavigation(to: URL(string: "https://figma.test/file")!, userGesture: true, isRedirect: false)
    XCTAssertEqual(page.loadedURLs.last?.path(), "/card/4", "another site: the locked page stays")
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertEqual((peek as! MockBrowserHandle).loadedURLs.last?.host(), "figma.test")
    XCTAssertEqual(peek.profile, runtime.expectedProfile(for: source))
    XCTAssertEqual(ws.tabs.count, 1, "no page added")
  }

  func testOnlyARealClickWithoutKeysPeeksAndNeverASignInPage() async throws {
    let source = pinnedTab("https://roadmap.test")
    let page = mock(source)
    page.simulateNavigation(to: URL(string: "https://b.test/redirected")!)
    page.simulateNavigation(to: URL(string: "https://b.test/script")!, userGesture: false, isRedirect: false)
    page.simulateNavigation(to: URL(string: "https://accounts.google.test/o/oauth2")!, userGesture: true, isRedirect: false)
    page.simulateNavigation(to: URL(string: "https://idp.test/oauth/authorize")!, userGesture: true, isRedirect: false)
    page.simulateNavigation(to: URL(string: "https://company.okta.com/app/home")!, userGesture: true, isRedirect: false)
    page.simulateNavigation(to: URL(string: "https://git.test/sessions/two-factor")!, userGesture: true, isRedirect: false)
    runtime.linkClickModifiers = { .option }
    page.simulateNavigation(to: URL(string: "https://e.test/option")!, userGesture: true, isRedirect: false)
    XCTAssertTrue(host.popups.isEmpty, "a redirect, a script, a sign-in page, a key held: they navigate")
    XCTAssertEqual(page.loadedURLs.last?.path(), "/option")
    runtime.linkClickModifiers = { [] }
    actions.preferences.peekPinnedPageLinks = false
    page.simulateNavigation(to: URL(string: "https://c.test")!, userGesture: true, isRedirect: false)
    XCTAssertTrue(host.popups.isEmpty, "switched off")
    actions.preferences.peekPinnedPageLinks = true
    let normal = openTab("https://a.test")
    mock(normal).simulateNavigation(to: URL(string: "https://d.test")!, userGesture: true, isRedirect: false)
    XCTAssertTrue(host.popups.isEmpty, "a page that isn't locked navigates")
  }

  func testAClickThroughTheSitesOwnRedirectToAnotherSitePeeks() async throws {
    let source = pinnedTab("https://search.test")
    let page = mock(source)
    page.simulateNavigation(to: URL(string: "https://search.test/url?q=https://b.test/post")!, userGesture: true, isRedirect: false)
    XCTAssertTrue(host.popups.isEmpty, "the site's own tracker: the page goes there")
    page.simulateNavigation(to: URL(string: "https://b.test/post")!, userGesture: true, isRedirect: true)
    let peek = try XCTUnwrap(runtime.popupHandle(for: source), "it redirects to another site: Peek")
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertEqual((peek as! MockBrowserHandle).loadedURLs.last?.path(), "/post")
    XCTAssertEqual(page.loadedURLs.last?.host(), "search.test", "the page stays")
  }

  func testARedirectToASignInPageNavigates() {
    let source = pinnedTab("https://roadmap.test")
    let page = mock(source)
    page.simulateNavigation(to: URL(string: "https://accounts.b.test/signin")!, userGesture: true, isRedirect: true)
    XCTAssertTrue(host.popups.isEmpty)
    XCTAssertEqual(page.loadedURLs.last?.host(), "accounts.b.test")
  }

  func testTheOffSwitchesAndMiniWindowsOpenPages() async {
    let source = pinnedTab("https://roadmap.test")
    actions.preferences.peekPinnedPageLinks = false
    mock(source).simulateWindowOpen(url: URL(string: "https://b.test")!, disposition: .newForegroundTab)
    await nextTurn()
    XCTAssertTrue(host.popups.isEmpty, "switched off in Preferences › External links")
    XCTAssertEqual(ws.tabs.count, 2)
    actions.preferences.peekPinnedPageLinks = true
    source.liveState.miniWindowID = UUID()
    mock(source).simulateWindowOpen(url: URL(string: "https://c.test")!, disposition: .newForegroundTab)
    await nextTurn()
    XCTAssertEqual(host.popups.count, 1, "a mini-window's page peeks too, in its mini-window")
    XCTAssertTrue(runtime.popupHandle(for: source).map { runtime.isPeek($0) } ?? false)
    XCTAssertTrue(host.subpageAsks.isEmpty)
  }

  func testClosingAPeekShowsUndoWhichBringsItBack() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source)) as! MockBrowserHandle
    runtime.closePeek(peek)
    XCTAssertTrue(peek.isClosed)
    XCTAssertNil(source.liveState.popupBrowserID)
    XCTAssertFalse(runtime.isPeek(peek))
    XCTAssertEqual(effects.toasts.last?.title, "Peek closed")
    XCTAssertEqual(effects.toasts.last?.showsUndo, true)
    XCTAssertEqual(ws.tabs.count, 1, "nothing left behind")
    effects.performUndo()
    XCTAssertEqual(host.popups.count, 2, "shown again")
    let again = try XCTUnwrap(runtime.popupHandle(for: source))
    XCTAssertTrue(runtime.isPeek(again))
    XCTAssertEqual((again as! MockBrowserHandle).loadedURLs.last?.host(), "figma.test")
    XCTAssertEqual(again.profile, runtime.expectedProfile(for: source))
  }

  /// A Peek closed with its page's workspace (archived or deleted) opens again, loaded from its address, when the page
  /// shows after the workspace came back: once, and not before, nor over a newer Peek, a page closed since, in other
  /// cookies, or for a workspace gone for good.
  func testAPeekClosedWithItsWorkspaceOpensAgainOnceTheWorkspaceIsBack() async throws {
    enum Case: CaseIterable { case back, incognito, newerPeek, pageClosed, otherCookies, goneForGood }
    for c in Case.allCases {
      ws.isPrivate = c == .incognito
      let source = pinnedTab("https://roadmap.test")
      mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
      await nextTurn()
      let peek = try XCTUnwrap(runtime.livePeek(of: source) as? MockBrowserHandle, "\(c)")
      runtime.noteClosedPeek(of: source)
      runtime.closePopup(peek)
      XCTAssertTrue(peek.isClosed, "\(c)")
      WorkspaceArchivalUseCase.archive(ws, in: library)
      runtime.bringBackClosedPeek(over: source)
      XCTAssertNil(runtime.livePeek(of: source), "\(c): its workspace is away")
      // Away again before the page showed: what was noted stays.
      runtime.noteClosedPeek(of: source)
      WorkspaceArchivalUseCase.unarchive(ws, in: library)
      XCTAssertTrue(runtime.hasClosedPeek(toBringBackOver: source), "\(c)")

      switch c {
      case .back, .incognito: break
      case .newerPeek:
        mock(source).simulateWindowOpen(url: URL(string: "https://docs.test/newer")!, disposition: .newForegroundTab)
        await nextTurn()
      case .pageClosed: source.liveState.pendingDeletion = true
      case .otherCookies: ws.isPrivate = true
      case .goneForGood: runtime.forgetClosedPeek(of: source)
      }
      runtime.bringBackClosedPeek(over: source)
      let now = runtime.livePeek(of: source) as? MockBrowserHandle
      switch c {
      case .back, .incognito:
        XCTAssertEqual(now?.loadedURLs.last?.absoluteString, "https://figma.test/file")
        XCTAssertEqual(now?.profile, runtime.expectedProfile(for: source))
        XCTAssertEqual(now?.profile.isIncognito, c == .incognito)
      case .newerPeek: XCTAssertEqual(now?.loadedURLs.last?.host() ?? now?.state.url?.host(), "docs.test", "the newer one stays")
      default: XCTAssertNil(now, "\(c)")
      }
      // Once: closed by the person since, it doesn't come back.
      if let now { runtime.closePopup(now) }
      runtime.bringBackClosedPeek(over: source)
      XCTAssertNil(runtime.livePeek(of: source), "\(c): once")
      ws.isPrivate = false
    }
  }

  func testAKeptPeekIsASubpageOfItsPageAndShown() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    let kept = try XCTUnwrap(runtime.keepPeek(peek))
    XCTAssertTrue(kept.parent === source, "a subpage of the locked page")
    XCTAssertTrue(runtime.browser(for: kept) === peek, "the Peek's own browser: nothing reloads")
    XCTAssertTrue(kept.liveState.opener === source)
    XCTAssertTrue(ws.primaryTab === kept)
    XCTAssertFalse(runtime.isPeek(peek))
    XCTAssertNil(source.liveState.popupBrowserID)
  }

  /// A site's question (a permission, the camera) is its document's: Chromium drops it when another document commits
  /// (a reload, a link), its process ends or the browser goes, and its card goes then too (it stayed, its Allow
  /// answering nothing).
  func testAPagesQuestionsEndWithTheDocumentThatAsked() async {
    let tab = openTab("https://asks.test/")
    let other = openTab("https://quiet.test/")
    let browser = mock(tab)
    await nextTurn()
    host.questionsEnded = []
    runtime.reload(tab)
    await nextTurn()
    XCTAssertEqual(host.questionsEnded, [tab.id], "a reload")
    browser.load(URL(string: "https://asks.test/next")!)
    await nextTurn()
    XCTAssertEqual(host.questionsEnded, [tab.id, tab.id], "a link")
    browser.simulateCrash()
    XCTAssertEqual(host.questionsEnded, [tab.id, tab.id, tab.id], "its process ended")
    runtime.unload(tab)
    XCTAssertEqual(host.questionsEnded, [tab.id, tab.id, tab.id, tab.id], "its browser closed")
    XCTAssertFalse(host.questionsEnded.contains(other.id), "not another page's")
  }

  /// A right-click on a link in a Peek: Chrome's "Open link in new tab" is left out there too, so Dew's link items show
  /// and open the link from the page under the Peek, as a ⌘-click in it does. Not the page's own items (Dew Agent, agents).
  func testALinkInAPeekHasTheOpenLinkItems() async throws {
    let source = pinnedTab("https://roadmap.test")
    runtime.contextMenuProviders["dewAgent.chat"] = PageContextMenuProvider(items: { _, _ in [ContextMenuAction(id: "dewAgent.ask", title: "Ask Dew…")] },
                                                                         perform: { _, _, _ in })
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    let link = ContextMenuContext(linkURL: URL(string: "https://figma.test/other")!)
    let items = peek.delegate?.browser(peek, contextMenuActionsFor: link) ?? []
    XCTAssertEqual(items.map(\.title), ["Open Link as Subpage", "Open Link as Side Page", "Open Link in Separate Page"])
    peek.delegate?.browser(peek, didSelectContextMenuAction: "link.separatePage", context: link)
    XCTAssertTrue(ws.tabs.contains { $0.url?.absoluteString == "https://figma.test/other" }, "opened as a page")
    // A selection in the Peek: its search, from the page under it.
    let selection = ContextMenuContext(selectionText: "flowers")
    XCTAssertEqual((peek.delegate?.browser(peek, contextMenuActionsFor: selection) ?? []).map(\.title), ["Search Google for “flowers”"])
    peek.delegate?.browser(peek, didSelectContextMenuAction: TabRuntime.selectionSearchID, context: selection)
    XCTAssertTrue(ws.tabs.contains { $0.url?.host() == "www.google.com" }, "the results opened as a page")
  }

  /// A Peek's page has no tab: its find results go to the Peek's own find, which ends once it is kept as a page.
  func testAPeeksFindResultsAreItsOwnUntilItIsKept() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    let find = try XCTUnwrap(runtime.peekFind(for: peek))
    find.isFinding = true
    peek.find("figma", forward: true, matchCase: false, findNext: false)
    XCTAssertEqual(find.findResult?.activeMatchOrdinal, 1)
    XCTAssertGreaterThan(find.findResult?.matchCount ?? 0, 0)
    XCTAssertNil(source.liveState.findResult, "not the page under it")
    let kept = try XCTUnwrap(runtime.keepPeek(peek))
    XCTAssertNil(runtime.peekFind(for: peek))
    XCTAssertFalse(kept.liveState.isFinding)
  }

  func testAKeptPeekFromTheSplitScreensPageStaysInItsPane() async throws {
    let source = actions.createTab(in: ws, url: URL(string: "https://roadmap.test")!, switchToTab: true, displayInSideView: true)!
    runtime.ensureBrowser(for: source)
    source.pinned = true
    source.pinnedURL = source.url
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    let kept = try XCTUnwrap(runtime.keepPeek(try XCTUnwrap(runtime.popupHandle(for: source))))
    XCTAssertTrue(kept.parent === source, "a subpage of the side page")
    XCTAssertTrue(kept.displayInSideView, "in its parent's pane, as its links' pages are")
  }

  /// A pop-up popped out to a mini-window is a subpage of its page in that page's section, after its subpages, and the
  /// main window stays as it was: both panes keep their pages (the opener among them), the split screen and the focus
  /// stay. From a Side page it was a Main subpage of the Side page, shown in Main; then Side showed it (behind the
  /// mini-window), as Main did for a Main page's. Its DevTools docks again, as a page's does.
  func testAPopupPoppedOutIsASubpageInItsPagesSectionAfterItsSubpages() async throws {
    for inSide in [false, true] {
      let other = openTab("https://other.test")
      let source = actions.createTab(in: ws, url: URL(string: "https://app.test")!, switchToTab: true, displayInSideView: inSide)!
      let sub = actions.createTab(in: ws, url: URL(string: "https://app.test/sub")!, displayInSideView: inSide, parent: source)!
      if inSide { actions.setPrimary(other, in: ws) }
      runtime.ensureBrowser(for: source)
      mock(source).simulateWindowOpen(url: URL(string: "https://p.test")!, disposition: .newPopup,
                                      features: PopupFeatures(width: 400, height: 500, isPopup: true))
      await nextTurn()
      let popup = try XCTUnwrap(runtime.popupHandle(for: source))
      // As its card showed (`AppEffects.presentPopup`): its DevTools kept in a window of its own.
      (popup as! MockBrowserHandle).keepDevToolsInOwnWindow(true)
      let (primary, secondary, focused, split) = (ws.primaryTab, ws.secondaryTab, ws.liveState.focusedOn, effects.splitScreenOpen)
      let tab = try XCTUnwrap(runtime.adoptPopup(popup, inSide: false, asChildOf: source), "inSide \(inSide)")
      XCTAssertFalse((popup as! MockBrowserHandle).keepsDevToolsInOwnWindow, "inSide \(inSide): a page docks its DevTools again")
      XCTAssertTrue(tab.parent === source, "inSide \(inSide): a subpage of its page")
      XCTAssertEqual(tab.displayInSideView, inSide, "in its page's section")
      let order = ws.tabsArray
      XCTAssertEqual(order.firstIndex(of: tab), order.firstIndex(of: sub).map { $0 + 1 }, "inSide \(inSide): right after its page's subpages")
      XCTAssertTrue((inSide ? ws.secondaryTab : ws.primaryTab) === source, "inSide \(inSide): its section's pane keeps the opener")
      XCTAssertTrue(ws.primaryTab === primary && ws.secondaryTab === secondary, "inSide \(inSide): both panes keep their pages")
      if inSide { XCTAssertTrue(ws.primaryTab === other, "Main keeps its page") }
      XCTAssertEqual(ws.liveState.focusedOn, focused, "inSide \(inSide): the focus stays")
      XCTAssertEqual(effects.splitScreenOpen, split, "inSide \(inSide): the split screen stays")
    }
  }

  /// What agents reach as pages of their own (`dew tabs`, `--tab popup-<id>`): a page's Peek, then its pop-ups, each with
  /// its opener; by its browser's id; none once closed; kept as a page, its browser is that page's, which its ref then finds.
  /// A question the app asks for a browser by its id (`asker`, Dew's passkey store's Touch ID card) goes over the same page.
  func testAgentsReachAPagesPeekAndPopupUntilClosedOrKept() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.test")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    let other = openTab("https://b.test")
    await nextTurn()
    let listed = runtime.agentPopups(of: source)
    XCTAssertEqual(listed.map(\.isPeek), [true, false], "the Peek, then the pop-up")
    XCTAssertTrue(listed.allSatisfy { $0.opener === source })
    XCTAssertTrue(runtime.agentPopups(of: other).isEmpty, "another page's list is its own")
    let peek = try XCTUnwrap(listed.first), popup = try XCTUnwrap(listed.last)
    XCTAssertTrue(runtime.agentPopup(popup.id)?.handle === popup.handle)
    XCTAssertNil(runtime.tab(forBrowser: popup.id), "a pop-up is no page")
    XCTAssertTrue(runtime.asker(forBrowser: mock(source).id)?.tab === source, "the page asks for itself")
    for opened in [peek, popup] {
      let asker = try XCTUnwrap(runtime.asker(forBrowser: opened.id), "isPeek \(opened.isPeek)")
      XCTAssertTrue(asker.tab === source && asker.browser === opened.handle, "isPeek \(opened.isPeek): over its page, asking itself")
    }
    XCTAssertTrue(popup.openedVia.isEmpty, "the page's own pop-up: nothing between")
    // A pop-up the Peek's page opens acts for the Peek too: its chain has the Peek.
    (peek.handle as! MockBrowserHandle).simulateWindowOpen(url: URL(string: "https://pay.test")!, disposition: .newPopup,
                                                           features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    let fromPeek = try XCTUnwrap(runtime.agentPopups(of: source).first { !$0.isPeek && $0.id != popup.id })
    XCTAssertEqual(fromPeek.openedVia.map(\.id), [peek.id], "opened via the Peek")
    XCTAssertTrue(fromPeek.opener === source)
    (fromPeek.handle as! MockBrowserHandle).simulateWindowClose()
    let kept = try XCTUnwrap(runtime.adoptPopup(peek.handle, inSide: false, asChildOf: source))
    XCTAssertNil(runtime.agentPopup(peek.id), "kept: not a pop-up any more")
    XCTAssertTrue(runtime.tab(forBrowser: peek.id) === kept, "its browser is the page it became")
    XCTAssertTrue(runtime.asker(forBrowser: peek.id)?.tab === kept, "kept: it asks for itself")
    (popup.handle as! MockBrowserHandle).simulateWindowClose()
    XCTAssertNil(runtime.agentPopup(popup.id), "closed")
    XCTAssertNil(runtime.asker(forBrowser: popup.id), "closed: no one asks")
    XCTAssertTrue(runtime.agentPopups(of: source).isEmpty)
    // A link's Peek is registered before Chromium makes its browser, under its handle's id from then; the engine asks by
    // the browser's own id.
    let wiki = pinnedTab("https://wiki.test")
    mock(wiki).simulateWindowOpen(url: URL(string: "https://docs.test")!, disposition: .newForegroundTab)
    await nextTurn()
    let linkPeek = try XCTUnwrap(runtime.popupHandle(for: wiki) as? MockBrowserHandle)
    let registered = linkPeek.id
    linkPeek.simulateIdentifierDetached()
    XCTAssertNotEqual(linkPeek.id, registered)
    let late = try XCTUnwrap(runtime.asker(forBrowser: linkPeek.id), "by the browser's own id")
    XCTAssertTrue(late.tab === wiki && late.browser === linkPeek, "over its page, asking itself")
  }

  func testAPeekSentToTheSideIsNoLongerAPeekAndClosingItselfDismissesIt() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://b.test")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    let side = try XCTUnwrap(runtime.adoptPopup(peek, inSide: true, asChildOf: nil))
    XCTAssertTrue(side.displayInSideView)
    XCTAssertFalse(runtime.isPeek(peek))
    mock(source).simulateWindowOpen(url: URL(string: "https://c.test")!, disposition: .newForegroundTab)
    await nextTurn()
    let second = try XCTUnwrap(runtime.popupHandle(for: source)) as! MockBrowserHandle
    second.simulateWindowClose()
    XCTAssertTrue(host.closedPopups.contains { $0 === second }, "window.close() in a Peek dismisses it")
    XCTAssertFalse(runtime.isPeek(second))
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

  /// A pop-up's own document starting (a navigation in it) is told once each (`onPopupDocumentLoadStarted`): the app takes
  /// the open-app questions its document before asked down then. A page's own
  /// document isn't a pop-up's.
  func testAPopupsNextDocumentIsToldOnceEach() async {
    let source = openTab("https://a.com")
    var told: [ObjectIdentifier] = []
    runtime.onPopupDocumentLoadStarted = { told.append(ObjectIdentifier($0)) }
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.example.com")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    let popup = host.popups[0].0 as! MockBrowserHandle
    let atOpen = told.count
    popup.simulateNavigation(to: URL(string: "https://accounts.example.com/next")!)
    XCTAssertEqual(told.count, atOpen + 1, "its next document: told once")
    XCTAssertEqual(told.last, ObjectIdentifier(popup))
    mock(source).simulateNavigation(to: URL(string: "https://a.com/other")!)
    XCTAssertEqual(told.count, atOpen + 1, "the page's own document isn't a pop-up's")
  }

  func testTabWindowCloseAfterIdentifierChangeMarksTheTabDone() async {
    let tab = openTab("https://a.com")
    let browser = mock(tab)
    browser.simulateIdentifierDetached()
    XCTAssertTrue(runtime.tab(for: browser) === tab)
    browser.simulateWindowClose()
    XCTAssertFalse(ws.tabs.contains(tab), "window.close() from a page marks its tab done")
  }

  /// An extension's own page as the extension unloads: an ordinary one closes with an Undo, a pinned one and a favorite
  /// are freed and keep their place, name and address. None is left blank. A pop-up closes too.
  func testAPageWhoseExtensionUnloadedClosesOrIsFreedWhenPinned() async throws {
    let own = "chrome-extension://abcdefghijklmnopabcdefghijklmnop/page.html#/start"
    let next = openTab("https://next.test")
    let page = openTab(own)
    mock(page).simulateExtensionUnload()
    XCTAssertFalse(ws.tabs.contains(page), "closed, as in Chrome")
    XCTAssertTrue(ws.primaryTab === next, "the next page shows")
    effects.undoStack.last?.undo()
    XCTAssertTrue(ws.tabs.contains(page), "Undo brings it back")
    XCTAssertEqual(page.url?.absoluteString, own)

    let steps = effects.undoStack.count
    let pinned = pinnedTab(own)
    pinned.title = "Own page"
    mock(pinned).simulateExtensionUnload()
    XCTAssertNil(ws.primaryTab, "nothing takes its place")
    XCTAssertEqual(effects.sidebarsShownAfterUnload.count, 1, "a hidden sidebar comes in, as when freed by hand")
    XCTAssertTrue(ws.tabs.contains(pinned) && pinned.pinned)
    XCTAssertTrue(effects.unloaded.contains { $0 === pinned }, "freed")
    XCTAssertEqual(pinned.title, "Own page")
    XCTAssertEqual(pinned.url?.absoluteString, own)

    // Open, and away from its home address: it isn't sent back there.
    let favorite = openTab("chrome-extension://abcdefghijklmnopabcdefghijklmnop/home.html")
    XCTAssertTrue(actions.makeFavorite(favorite))
    XCTAssertFalse(favorite.pinned)
    favorite.url = URL(string: own)
    favorite.title = "Own page"
    mock(favorite).simulateExtensionUnload()
    XCTAssertTrue(favorite.isFavorite)
    XCTAssertTrue(effects.unloaded.contains { $0 === favorite }, "freed")
    XCTAssertNil(library.activeFavorite, "it leaves the pane")
    XCTAssertEqual(favorite.title, "Own page")
    XCTAssertEqual(favorite.url?.absoluteString, own)
    XCTAssertEqual(effects.undoStack.count, steps, "nobody freed them: no Undo")
    XCTAssertEqual(effects.sidebarsShownAfterUnload.count, 2, "a hidden sidebar comes in for the favorite too")

    mock(next).simulateWindowOpen(url: URL(string: own)!, disposition: .newPopup, features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    popup.simulateExtensionUnload()
    XCTAssertTrue(popup.isClosed)
  }

  /// A workspace switch turning an extension off frees its pages that stay before Chrome unloads it: only that
  /// extension's, and not those of a profile whose extensions don't follow the workspace. A page waiting for its
  /// extension loads once it's on.
  func testAWorkspaceSwitchFreesAnExtensionsPagesAndTheyWaitForIt() {
    let id = "abcdefghijklmnopabcdefghijklmnop"
    let own = "chrome-extension://\(id)/page.html"
    let kept = openTab(own), leaving = openTab(own), site = openTab("https://a.test")
    let other = openTab("chrome-extension://ponmlkjihgfedcbaponmlkjihgfedcba/page.html")
    runtime.freeExtensionPages(of: id) { $0 !== leaving }
    XCTAssertNil(runtime.browser(for: kept))
    XCTAssertTrue(ws.tabs.contains(kept))
    XCTAssertEqual(kept.url?.absoluteString, own)
    for tab in [leaving, site, other] { XCTAssertNotNil(runtime.browser(for: tab), "\(tab.url?.absoluteString ?? "")") }

    var isOff = true
    runtime.waitsForExtension = { _, url in isOff && ExtensionFrames.extensionID(of: url.absoluteString) == id }
    XCTAssertNil(runtime.ensureBrowser(for: kept), "its extension is off: nothing loads")
    isOff = false
    XCTAssertNotNil(runtime.ensureBrowser(for: kept))
    XCTAssertTrue(TabRuntime.followsWorkspace(.shared) && TabRuntime.followsWorkspace(.incognito(id: "p")))
    XCTAssertFalse(TabRuntime.followsWorkspace(.isolated(id: "x")) || TabRuntime.followsWorkspace(.incognito(id: "p", parent: "x")))
  }

  /// A pop-up popped out from a page shown in a mini-window (its card's button or command) is the page's subpage and
  /// leaves the main window alone, as any pop-out does: Main and Side keep their pages, the split screen isn't opened and
  /// the focus stays, also as the mini-windows' pages take the keyboard. A Main page and a Side page. (It became the main
  /// window's shown page, and a mini-window page's focus moved the main window's to its section.) Sent to the side from
  /// there, it's still Side's page, as that button is for.
  func testAPopupPoppedOutFromAMiniWindowsPageLeavesTheMainWindowAlone() async throws {
    for inSide in [false, true] {
      let shown = openTab("https://shown.test")
      let source = actions.createTab(in: ws, url: URL(string: "https://app.test")!, displayInSideView: inSide)!
      runtime.ensureBrowser(for: source)
      source.liveState.miniWindowID = UUID()
      let (primary, secondary, focused) = (ws.primaryTab, ws.secondaryTab, ws.liveState.focusedOn)
      mock(source).simulateWindowOpen(url: URL(string: "https://p.test")!, disposition: .newPopup,
                                      features: PopupFeatures(width: 400, height: 500, isPopup: true))
      await nextTurn()
      let popup = try XCTUnwrap(runtime.popupHandle(for: source), "inSide \(inSide)")
      let tab = try XCTUnwrap(runtime.adoptPopup(popup, inSide: false, asChildOf: source))
      // Its own mini-window opens and its page takes the keyboard there; a click into the first mini-window's page too.
      tab.liveState.miniWindowID = UUID()
      mock(tab).focusChanged(true)
      mock(source).focusChanged(true)
      XCTAssertTrue(tab.parent === source, "inSide \(inSide): the page's subpage")
      XCTAssertTrue(ws.primaryTab === primary && primary === shown, "inSide \(inSide): Main keeps its page")
      XCTAssertTrue(ws.secondaryTab === secondary, "inSide \(inSide): Side keeps its page")
      XCTAssertNil(effects.splitScreenOpen, "inSide \(inSide): the split screen isn't opened")
      XCTAssertEqual(ws.liveState.focusedOn, focused, "inSide \(inSide): the focus stays")
    }
    // "Open as side page" from a mini-window's pop-up still shows it in the main window's Side, with the split screen.
    let source = actions.createTab(in: ws, url: URL(string: "https://app.test/side")!)!
    runtime.ensureBrowser(for: source)
    source.liveState.miniWindowID = UUID()
    mock(source).simulateWindowOpen(url: URL(string: "https://p.test/side")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    let sent = try XCTUnwrap(runtime.adoptPopup(try XCTUnwrap(runtime.popupHandle(for: source)), inSide: true, asChildOf: nil))
    XCTAssertTrue(sent.displayInSideView && ws.secondaryTab === sent, "sent to the side: Side shows it")
    XCTAssertEqual(effects.splitScreenOpen, true, "in the split screen")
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

  func testErrorsBecomeLoadState() async {
    let hold = errorHoldScheduler()
    let tab = openTab("https://error.test/-105")
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105)
    // The card stays until the page has something else to show: over the next document until it has drawn, the page's
    // view under the card meanwhile.
    var draw: CheckedContinuation<String?, Never>?
    mock(tab).errorCardDrawReply = { await withCheckedContinuation { draw = $0 } }
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    mock(tab).load(URL(string: "https://b.test")!)
    XCTAssertNil(mock(tab).state.lastError, "committed")
    XCTAssertTrue(tab.liveState.loadErrorHeld, "the page draws under it meanwhile")
    runtime.errorHoldShown(tab)  // the pane put its view under the card
    mock(tab).simulateMainContent()
    await drainDrawCheck()
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105, "its main content is in but not drawn yet: the card stays")
    draw?.resume(returning: "1")
    await drainDrawCheck()
    XCTAssertNil(tab.liveState.loadState.error, "drawn: the page shows")
    XCTAssertFalse(tab.liveState.loadErrorHeld)
    XCTAssertTrue(tab.liveState.loadState.isLoading)
    hold.advance(by: TabRuntime.errorHoldCap)  // the cap and limit of a hold that's over do nothing
    XCTAssertNil(tab.liveState.loadState.error)
  }

  /// A held card whose page never says it drew still goes: at its cap from the commit, when nothing came that it can show
  /// (its DOMContentLoaded held up, loading for ever), and at its limit once the main content is in.
  func testAHeldCardGoesAtItsCapOrItsLimitWhenThePageNeverSaysItDrew() async {
    let hold = errorHoldScheduler()
    let tab = openTab("https://error.test/-105")
    var draws: [CheckedContinuation<String?, Never>] = []
    mock(tab).errorCardDrawReply = { await withCheckedContinuation { draws.append($0) } }
    defer { draws.forEach { $0.resume(returning: nil) } }
    mock(tab).load(URL(string: "https://nocontent.test")!)
    runtime.errorHoldShown(tab)
    await drainDrawCheck()
    hold.advance(by: TabRuntime.errorHoldCap - .milliseconds(1))
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105)
    hold.advance(by: .milliseconds(1))
    XCTAssertNil(tab.liveState.loadState.error, "at its cap: the page shows")
    XCTAssertFalse(tab.liveState.loadErrorHeld)
    XCTAssertTrue(tab.liveState.loadState.isLoading)

    mock(tab).simulateLoadError(code: -105, url: URL(string: "https://error.test/-105")!)
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    mock(tab).load(URL(string: "https://b.test")!)
    runtime.errorHoldShown(tab)
    await drainDrawCheck()
    hold.advance(by: .milliseconds(100))
    mock(tab).simulateMainContent()
    hold.advance(by: TabRuntime.errorHoldDrawLimit - .milliseconds(1))
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105, "its main content is in, not drawn yet")
    hold.advance(by: .milliseconds(1))
    XCTAssertNil(tab.liveState.loadState.error, "at its limit: the page shows")
  }

  /// A draw check with no answer (the document went before it drew: a redirect from its script) leaves the card up, and
  /// the next document is asked in turn.
  func testAHeldCardStaysThroughADrawCheckThatFailsAndAsksTheNextDocument() async {
    _ = errorHoldScheduler()
    let tab = openTab("https://error.test/-105")
    mock(tab).errorCardDrawReply = { throw CancellationError() }
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    mock(tab).load(URL(string: "https://b.test/")!)
    runtime.errorHoldShown(tab)
    await drainDrawCheck()
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105, "no answer: the card stays")
    XCTAssertTrue(tab.liveState.loadErrorHeld)
    mock(tab).errorCardDrawReply = { "1" }
    mock(tab).load(URL(string: "https://b.test/home")!)  // the redirect's document commits
    await drainDrawCheck()
    XCTAssertNil(tab.liveState.loadState.error, "the next document drew: the page shows")
  }

  /// A load that ends while the card is held over it ends as a load when the card goes: its end-of-load work runs then
  /// (a link from another app is over once its first page has loaded).
  func testALoadThatEndsUnderAHeldCardEndsAsALoadWhenTheCardGoes() async {
    _ = errorHoldScheduler()
    let tab = openTab("https://error.test/-105")
    tab.liveState.openingFromExternalLink = true
    var draw: CheckedContinuation<String?, Never>?
    mock(tab).errorCardDrawReply = { await withCheckedContinuation { draw = $0 } }
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    mock(tab).load(URL(string: "https://b.test")!)
    runtime.errorHoldShown(tab)
    mock(tab).simulateMainContent()
    mock(tab).simulateLoading(false, progress: 1)
    await drainDrawCheck()
    XCTAssertEqual(tab.liveState.loadState.error?.code, -105, "loaded, not drawn yet")
    XCTAssertTrue(tab.liveState.openingFromExternalLink)
    draw?.resume(returning: "1")
    await drainDrawCheck()
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil))
    XCTAssertFalse(tab.liveState.openingFromExternalLink, "its first page loaded")
  }

  /// A new page's first document stays covered until it draws, not from its commit (the engine shows white until then);
  /// the first load has started all the same, and a later load isn't covered.
  func testTheFirstDocumentStaysCoveredUntilItDraws() async {
    runtime.prePaintScheduler = ManualScheduler()
    var ended = 0
    runtime.onPrePaintCoverEnded = { _ in ended += 1 }
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    let tab = openTab("https://a.test")
    var draw: CheckedContinuation<String?, Never>?
    mock(tab).errorCardDrawReply = { await withCheckedContinuation { draw = $0 } }
    XCTAssertTrue(tab.liveState.startedFirstLoad, "committed: what waits for the first load goes on")
    mock(tab).simulateMainContent()
    await drainDrawCheck()
    XCTAssertTrue(tab.liveState.showsPrePaintCover, "its main content is in but not drawn yet")
    XCTAssertEqual(ended, 0)
    draw?.resume(returning: "1")
    await drainDrawCheck()
    XCTAssertFalse(tab.liveState.showsPrePaintCover, "drawn: the page shows")
    XCTAssertEqual(ended, 1)
    mock(tab).load(URL(string: "https://a.test/next")!)
    XCTAssertFalse(tab.liveState.showsPrePaintCover, "a later load in the page")
  }

  /// Every way out for a page that never says it drew.
  func testACoveredPageThatNeverSaysItDrewIsUncovered() async {
    let failed = URL(string: "https://a.test")!
    let ways: [(name: String, failsToAnswer: Bool, act: (BrowserTab, ManualScheduler) -> Void)] = [
      ("the limit", false, { _, clock in clock.advance(by: TabRuntime.prePaintCap) }),
      ("a failed load", false, { tab, _ in self.mock(tab).simulateLoadError(code: -105, url: failed) }),
      ("a crash", false, { tab, _ in self.mock(tab).simulateCrash() }),
      ("no answer, its main content in", true, { tab, _ in self.mock(tab).simulateMainContent() }),
    ]
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    for way in ways {
      let clock = ManualScheduler()
      runtime.prePaintScheduler = clock
      let tab = openTab("https://a.test")
      var draw: CheckedContinuation<String?, Never>?
      mock(tab).errorCardDrawReply = {
        if way.failsToAnswer { return nil }
        return await withCheckedContinuation { draw = $0 }
      }
      await drainDrawCheck()
      clock.advance(by: TabRuntime.prePaintCap - .milliseconds(1))
      XCTAssertTrue(tab.liveState.showsPrePaintCover, "\(way.name): covered before it")
      way.act(tab, clock)
      XCTAssertFalse(tab.liveState.showsPrePaintCover, way.name)
      draw?.resume(returning: nil)
    }
  }

  /// A load whose progress comes before its document (WebKit's): covered until that document draws, or until the load ends
  /// with none (a download). The limit counts from the commit, not from the progress.
  func testALoadThatStartsBeforeItsDocumentIsCoveredUntilThatDraws() async {
    let clock = ManualScheduler()
    runtime.prePaintScheduler = clock
    let tab = openTab("https://pending.test/slow")
    mock(tab).simulateLoading(true, progress: 0.3)
    XCTAssertTrue(tab.liveState.startedFirstLoad)
    clock.advance(by: TabRuntime.prePaintCap)
    XCTAssertTrue(tab.liveState.showsPrePaintCover, "no document yet")
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    mock(tab).load(URL(string: "https://a.test")!)
    XCTAssertTrue(tab.liveState.showsPrePaintCover, "committed, not drawn")
    await drainDrawCheck()
    XCTAssertFalse(tab.liveState.showsPrePaintCover, "drawn")

    let download = openTab("https://pending.test/file")
    mock(download).simulateLoading(true, progress: 0.3)
    XCTAssertTrue(download.liveState.showsPrePaintCover)
    mock(download).simulateLoading(false, progress: 1)
    XCTAssertFalse(download.liveState.showsPrePaintCover, "it ended with no document")
  }

  /// A document that went before it drew (a redirect from its script) leaves the cover to the next one, asked in turn; a
  /// page freed while covered keeps no hold for the document it loads next.
  func testTheCoverWaitsForTheDocumentThatFollows() async {
    let clock = ManualScheduler()
    runtime.prePaintScheduler = clock
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    let tab = openTab("https://a.test")
    mock(tab).errorCardDrawReply = { throw CancellationError() }
    await drainDrawCheck()
    XCTAssertTrue(tab.liveState.showsPrePaintCover, "no answer, nothing in: covered")
    mock(tab).errorCardDrawReply = { "1" }
    mock(tab).load(URL(string: "https://a.test/home")!)
    await drainDrawCheck()
    XCTAssertFalse(tab.liveState.showsPrePaintCover, "the next document drew")

    let other = openTab("https://b.test")
    var draws: [CheckedContinuation<String?, Never>] = []
    mock(other).errorCardDrawReply = { await withCheckedContinuation { draws.append($0) } }
    await drainDrawCheck()
    clock.advance(by: .milliseconds(1000))
    runtime.unload(other)
    XCTAssertFalse(other.liveState.prePaintHeld, "its browser went")
    runtime.ensureBrowser(for: other)
    mock(other).errorCardDrawReply = { await withCheckedContinuation { draws.append($0) } }
    await drainDrawCheck()
    clock.advance(by: .milliseconds(1000))
    XCTAssertTrue(other.liveState.showsPrePaintCover, "the last one's limit doesn't end this one's")
    draws.forEach { $0.resume(returning: "1") }
    await drainDrawCheck()
    XCTAssertFalse(other.liveState.showsPrePaintCover)
  }

  /// A page that goes to the other engine before it drew (a WebKit site's first page) is covered until the switch ends,
  /// however it ends: under the switch's cover is a page that hasn't drawn, and the new browser is blank at first.
  func testAPageThatSwitchesEngineBeforeItDrewIsCoveredUntilTheSwitchEnds() async {
    let next = URL(string: "https://pending.test/b")!
    var giveUp: (@MainActor () -> Void)?
    runtime.scheduleEngineSwitchCoverDeadline = { giveUp = $0 }
    runtime.prePaintScheduler = ManualScheduler()
    engine.holdsLoads = true
    defer { engine.holdsLoads = false }
    let ends: [(name: String, act: (BrowserTab) -> Void)] = [
      ("the new page drew", { self.mock($0).simulateNavigation(to: URL(string: "https://b.test")!, userGesture: false, isRedirect: false) }),
      ("its load failed", { self.mock($0).simulateLoadError(code: -105, url: next) }),
      ("it loads nothing", { _ in giveUp?() }),
    ]
    for committed in [true, false] {
      for end in ends {
        let name = "\(end.name), \(committed ? "after a document" : "before one")"
        let tab = openTab(committed ? "https://a.test" : "https://pending.test/a")
        var oldDraw: CheckedContinuation<String?, Never>?
        mock(tab).errorCardDrawReply = { await withCheckedContinuation { oldDraw = $0 } }
        if !committed { mock(tab).simulateLoading(true, progress: 0.3) }
        await drainDrawCheck()
        XCTAssertTrue(tab.liveState.prePaintHeld, "\(name): covered before the switch")
        var heldAtAttach: Bool?
        runtime.onBrowserAttached = { attached, _ in heldAtAttach = attached.liveState.prePaintHeld }
        runtime.switchEngine(tab, to: .webkit, url: next)
        XCTAssertEqual(heldAtAttach, true, "\(name): the new browser is blank")
        XCTAssertEqual(oldDraw != nil, committed, "\(name): the old document was asked")
        oldDraw?.resume(returning: "1")  // the old page draws now, under the switch's cover
        await drainDrawCheck()
        XCTAssertTrue(tab.liveState.showsPrePaintCover, "\(name): nothing drawn yet")
        end.act(tab)
        await drainDrawCheck()
        XCTAssertFalse(tab.liveState.showsPrePaintCover, name)
      }
    }
  }

  /// A page opened with its opener kept (`window.open`) comes with its address before its load starts: that's no load
  /// that ended, so it's covered as any new page is.
  func testAPageOpenedByAnotherIsCoveredFromItsStartUntilItDraws() async throws {
    let source = openTab("https://a.com")
    var child: BrowserTab?
    var draw: CheckedContinuation<String?, Never>?
    runtime.onBrowserAttached = { tab, _ in
      child = tab
      XCTAssertFalse(tab.liveState.startedFirstLoad, "nothing loaded yet")
      self.mock(tab).errorCardDrawReply = { await withCheckedContinuation { draw = $0 } }
    }
    let handle = engine.makeChild(of: mock(source), url: URL(string: "https://b.com")!)
    handle.simulateAddressBeforeStart()
    mock(source).delegate?.browser(mock(source), didOpenChild: handle, disposition: .newForegroundTab, features: PopupFeatures())
    let opened = try XCTUnwrap(child)
    handle.start()
    await drainDrawCheck()
    XCTAssertTrue(opened.liveState.showsPrePaintCover, "not drawn yet")
    try XCTUnwrap(draw).resume(returning: "1")
    await drainDrawCheck()
    XCTAssertFalse(opened.liveState.showsPrePaintCover)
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

  /// Its first page moved on by itself: the engine has an entry behind but won't go to it, so Back returns to the opener.
  func testBackOnOpenedTabTheEngineWontMoveReturnsToOpener() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await nextTurn()
    let child = ws.primaryTab!
    mock(child).simulateNavigation(to: URL(string: "https://c.com")!, isRedirect: false)  // a script moved it on
    mock(child).backSkipsEveryEntry = true
    XCTAssertTrue(mock(child).state.canGoBack, "an entry behind")
    // A mouse's Back button or a swipe goes along the page's history only: the page stays.
    runtime.goBack(child, toOpener: false)
    XCTAssertTrue(ws.tabs.contains(child), "a side button or swipe closes no page for its opener")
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

  func testACrashedPageOnScreenShowsTheCrashCardAndItsReloadKeepsItsHistory() {
    let tab = openTab("https://a.com")
    mock(tab).load(URL(string: "https://a.com/two")!)
    runtime.setVisibleTabs([tab])
    let handle = mock(tab)
    handle.simulateCrash()
    XCTAssertTrue(runtime.browser(for: tab) === handle, "not recreated: the card shows")
    XCTAssertEqual(handle.reloadCount, 0, "not reloaded by itself")
    XCTAssertTrue(tab.liveState.isCrashed)
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: false))
    runtime.reload(tab)   // the card's Reload
    XCTAssertTrue(runtime.browser(for: tab) === handle, "reloaded in place")
    XCTAssertEqual(handle.reloadCount, 1)
    XCTAssertFalse(tab.liveState.isCrashed)
    XCTAssertNil(tab.liveState.trouble, "the frost went once the page was in")
    XCTAssertTrue(tab.liveState.canGoBack, "Back still works")
    XCTAssertEqual(tab.url?.absoluteString, "https://a.com/two")
  }

  func testAPageThatCrashedWhileHiddenReloadsInPlaceWhenShown() {
    let shown = openTab("https://a.com"), hidden = openTab("https://b.com")
    mock(hidden).load(URL(string: "https://b.com/two")!)
    runtime.setVisibleTabs([shown])
    let handle = mock(hidden)
    handle.simulateCrash()
    XCTAssertEqual(handle.reloadCount, 0, "hidden: not reloaded yet")
    XCTAssertTrue(hidden.liveState.isCrashed)
    XCTAssertNil(hidden.liveState.trouble, "no card: it reloads when shown")
    runtime.setVisibleTabs([hidden])
    XCTAssertTrue(runtime.browser(for: hidden) === handle, "in place")
    XCTAssertEqual(handle.reloadCount, 1, "reloaded as it's shown")
    XCTAssertFalse(hidden.liveState.isCrashed)
    XCTAssertNil(hidden.liveState.trouble)
    XCTAssertTrue(hidden.liveState.canGoBack, "with its history")
    XCTAssertTrue(handle.isVisible)
    runtime.setVisibleTabs([shown])
    runtime.setVisibleTabs([hidden])
    XCTAssertEqual(handle.reloadCount, 1, "once")
  }

  /// An agent's page in the Agents hub is one size whenever nobody looks at it: its browser is told
  /// `AgentHub.hiddenPageSize` as it's made and each time it's hidden, not left at the size of where it last showed. Other
  /// pages keep theirs; a page moved out of the hub drops it the next time it's hidden.
  func testAHubPageTakesItsHiddenSizeAsItsMadeAndEachTimeItsHidden() {
    let hub = actions.ensureAgents()
    let page = actions.createTab(in: hub, url: URL(string: "https://agent.example")!, switchToTab: false)!
    runtime.ensureBrowser(for: page, startsHidden: true)
    let other = openTab("https://a.com")
    XCTAssertEqual(mock(page).detachedSize, AgentHub.hiddenPageSize, "as it's made")
    XCTAssertEqual(mock(other).detachedSize, .zero, "not a hub page: it keeps its size")

    runtime.setVisibleTabs([page])
    mock(page).setDetachedSize(.zero)
    runtime.setVisibleTabs([other])
    XCTAssertEqual(mock(page).detachedSize, AgentHub.hiddenPageSize, "hidden again after it was shown")

    runtime.setVisibleTabs([page])
    actions.moveTab(page, to: ws)
    runtime.setVisibleTabs([other])
    XCTAssertEqual(mock(page).detachedSize, .zero, "out of the hub: its last size again")
  }

  /// A workspace switch's turn: the show-only call shows the new page and leaves every other page as
  /// it is, the one left behind still shown; the full call after the commit hides it.
  func testAShowOnlyVisibleTabsCallLeavesTheOtherPagesAloneAndTheFullCallHidesThem() {
    let old = openTab("https://a.com"), new = openTab("https://b.com"), other = openTab("https://c.com")
    runtime.setVisibleTabs([old])
    XCTAssertTrue(mock(old).isVisible)
    XCTAssertFalse(mock(new).isVisible)
    let oldCalls = mock(old).setVisibleCalls, otherCalls = mock(other).setVisibleCalls
    runtime.setVisibleTabs([new], hidingOthers: false)
    XCTAssertTrue(mock(new).isVisible, "the new page is shown in the turn")
    XCTAssertTrue(mock(old).isVisible, "the page left behind is still shown")
    XCTAssertFalse(mock(other).isVisible, "a hidden page stays hidden")
    XCTAssertEqual(mock(old).setVisibleCalls, oldCalls, "the page left behind isn't touched")
    XCTAssertEqual(mock(other).setVisibleCalls, otherCalls, "nor is a hidden page set hidden again")
    XCTAssertEqual(runtime.visibleTabIDs, [old.id, new.id], "both count as on screen until the full call")
    let newCalls = mock(new).setVisibleCalls
    runtime.setVisibleTabs([new], hidingOthers: false)
    XCTAssertEqual(mock(new).setVisibleCalls, newCalls, "a page already shown isn't shown again")
    runtime.setVisibleTabs([new])
    XCTAssertFalse(mock(old).isVisible, "the full call hides the page left behind")
    XCTAssertTrue(mock(new).isVisible)
    XCTAssertFalse(mock(other).isVisible)
    XCTAssertEqual(runtime.visibleTabIDs, [new.id])
    XCTAssertGreaterThan(mock(other).setVisibleCalls, otherCalls, "the full call sets every hidden page hidden, as before")
  }

  /// The page a pane leaves in a switch's turn goes hidden in that turn (`hideNow`), ahead of the full call; switched
  /// back to before the full call, the show-only call shows it again.
  func testHideNowHidesThePageLeftInTheTurnAndAShowOnlyCallBringsItBack() {
    let old = openTab("https://a.com"), new = openTab("https://b.com")
    runtime.setVisibleTabs([old])
    runtime.setVisibleTabs([new], hidingOthers: false)
    runtime.hideNow([old.id])
    XCTAssertFalse(mock(old).isVisible, "hidden in the turn")
    XCTAssertEqual(runtime.visibleTabIDs, [new.id])
    runtime.hideNow([old.id])
    XCTAssertFalse(mock(old).isVisible, "a page already hidden stays so")
    runtime.setVisibleTabs([old], hidingOthers: false)
    XCTAssertTrue(mock(old).isVisible, "switched back before the full call: shown again")
    XCTAssertEqual(runtime.visibleTabIDs, [old.id, new.id])
    runtime.setVisibleTabs([old])
    XCTAssertTrue(mock(old).isVisible)
    XCTAssertFalse(mock(new).isVisible)
  }

  func testAShowOnlyCallReloadsAPageThatCrashedWhileHiddenAsItsShown() {
    let shown = openTab("https://a.com"), hidden = openTab("https://b.com")
    mock(hidden).load(URL(string: "https://b.com/two")!)
    runtime.setVisibleTabs([shown])
    mock(hidden).simulateCrash()
    XCTAssertEqual(mock(hidden).reloadCount, 0)
    runtime.setVisibleTabs([hidden], hidingOthers: false)
    XCTAssertEqual(mock(hidden).reloadCount, 1, "reloaded as it's shown, as the full call does")
    XCTAssertTrue(mock(hidden).isVisible)
    XCTAssertTrue(mock(shown).isVisible, "the page left behind waits for the full call")
  }

  /// A clock the crash window is measured on, moved by hand.
  private final class TestClock {
    var now = ContinuousClock.now
    func advance(_ d: Duration) { now += d }
  }

  /// `tab` crashes while hidden and is shown: reloaded (or not); then hidden again. Returns whether it was reloaded.
  @discardableResult
  private func crashWhileHiddenThenShow(_ tab: BrowserTab, besides shown: BrowserTab) -> Bool {
    runtime.setVisibleTabs([shown])
    let before = mock(tab).reloadCount
    mock(tab).simulateCrash()
    runtime.setVisibleTabs([tab])
    let reloaded = mock(tab).reloadCount != before
    runtime.setVisibleTabs([shown])
    return reloaded
  }

  func testAPageOnScreenThatCrashesAgainSoonAfterItsReloadSaysItCrashedAgain() {
    let clock = TestClock()
    runtime.crashClock = { clock.now }
    let tab = openTab("https://a.com")
    runtime.setVisibleTabs([tab])
    let handle = mock(tab)
    handle.simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: false))
    runtime.reload(tab)
    clock.advance(.seconds(29))
    handle.simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: true), "29 s after its reload: it crashed again")
    XCTAssertEqual(handle.reloadCount, 1, "and isn't reloaded by itself")
    runtime.reload(tab)
    clock.advance(.seconds(31))
    handle.simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: false), "31 s on the crash clock: a new crash")
    XCTAssertTrue(runtime.browser(for: tab) === handle, "never recreated")
  }

  func testTheCrashedAgainCardsGoBackGoesToThePreviousPageAndStartsTheWindowAfresh() {
    let clock = TestClock()
    runtime.crashClock = { clock.now }
    let tab = openTab("https://a.com")
    mock(tab).load(URL(string: "https://b.com")!)
    runtime.setVisibleTabs([tab])
    mock(tab).simulateCrash()
    runtime.reload(tab)
    mock(tab).simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: true))
    XCTAssertTrue(runtime.canGoBack(tab))
    runtime.goBack(tab)
    XCTAssertEqual(tab.url?.host(), "a.com")
    XCTAssertFalse(tab.liveState.isCrashed)
    XCTAssertNil(tab.liveState.trouble)
    mock(tab).simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: false), "the page went back to isn't the one that crashed")
  }

  func testAHiddenPageThatCrashesAgainSoonAfterItsCrashReloadIsLeftCrashedWithTheCard() {
    let clock = TestClock()
    runtime.crashClock = { clock.now }
    let shown = openTab("https://a.com"), tab = openTab("https://b.com")
    XCTAssertTrue(crashWhileHiddenThenShow(tab, besides: shown))
    clock.advance(.seconds(29))
    XCTAssertFalse(crashWhileHiddenThenShow(tab, besides: shown), "crashed again 29 s after its crash reload: left crashed")
    XCTAssertTrue(tab.liveState.isCrashed)
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: true), "shown, it says it crashed again")
    // Its Reload follows it again: on screen, a crash then is a crash again too.
    runtime.setVisibleTabs([tab])
    runtime.reload(tab)
    mock(tab).simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: true))
    // The window is measured on the crash clock, not the wall clock: 31 s on it is past the window.
    runtime.reload(tab)
    clock.advance(.seconds(31))
    XCTAssertTrue(crashWhileHiddenThenShow(tab, besides: shown), "31 s later it's a new crash")
    XCTAssertNil(tab.liveState.trouble)
  }

  func testGoingToAnotherPageOrReloadingByHandStartsTheCrashWindowAfresh() throws {
    let clock = TestClock()
    runtime.crashClock = { clock.now }
    let shown = openTab("https://a.com"), tab = openTab("https://b.com")
    // The user goes to another address (the address bar): its first crash is a new one.
    XCTAssertTrue(crashWhileHiddenThenShow(tab, besides: shown))
    runtime.navigate(tab, to: URL(string: "https://c.com")!)
    XCTAssertTrue(crashWhileHiddenThenShow(tab, besides: shown))
    // A link in the page (a new document the page started): the same.
    mock(tab).load(URL(string: "https://d.com")!)
    XCTAssertTrue(crashWhileHiddenThenShow(tab, besides: shown))
    // A reload by hand: the same.
    runtime.reload(tab)
    XCTAssertTrue(crashWhileHiddenThenShow(tab, besides: shown))
    // Nothing in between: the crash reload's own document doesn't start it afresh.
    XCTAssertFalse(crashWhileHiddenThenShow(tab, besides: shown))
  }

  func testACrashReloadsNavigationIsFollowedFromItsPlaceholderToItsPage() {
    typealias Reload = TabRuntime.CrashReload
    let reload = Reload(at: .now, host: "b.com")
    // The new browser's own empty first document isn't a page; a later about:blank is.
    let placeholder = reload.afterDocument(at: URL(string: "about:blank"))
    XCTAssertNotNil(placeholder)
    XCTAssertEqual(placeholder?.started, false)
    XCTAssertNil(placeholder?.afterDocument(at: URL(string: "about:blank")))
    XCTAssertEqual(placeholder?.afterLoad(failed: false)?.loaded, false, "the placeholder's load isn't the reload's")
    // The reload's page: then any other document is another page; an error after it loaded is another load's.
    let started = reload.afterDocument(at: URL(string: "https://b.com/x"))
    XCTAssertEqual(started?.started, true)
    XCTAssertNil(started?.afterDocument(at: URL(string: "https://b.com/x")))
    let loaded = started?.afterLoad(failed: false)
    XCTAssertEqual(loaded?.loaded, true)
    XCTAssertEqual(loaded?.afterLoad(failed: true), loaded)
    // Another site before the reload's document (an extension opened it, say): not the reload.
    XCTAssertNil(reload.afterDocument(at: URL(string: "https://c.com")))
    // Failed or canceled, before or after its document started: forgotten.
    XCTAssertNil(reload.afterLoad(failed: true))
    XCTAssertNil(started?.afterLoad(failed: true))
  }

  func testAFailedCrashReloadIsForgottenAndALaterAboutBlankIsAPage() {
    let clock = TestClock()
    runtime.crashClock = { clock.now }
    let shown = openTab("https://a.com"), failing = openTab("https://error.test/-105"), tab = openTab("https://b.com")
    // The reload fails (no network): the next crash is a new one, reloaded when shown.
    XCTAssertTrue(crashWhileHiddenThenShow(failing, besides: shown))
    XCTAssertTrue(crashWhileHiddenThenShow(failing, besides: shown))
    // about:blank after the reload's own page is a navigation like any other.
    XCTAssertTrue(crashWhileHiddenThenShow(tab, besides: shown))
    mock(tab).load(URL(string: "about:blank")!)
    XCTAssertTrue(crashWhileHiddenThenShow(tab, besides: shown))
    XCTAssertFalse(crashWhileHiddenThenShow(tab, besides: shown), "nothing in between: left crashed")
  }

  func testACrashReloadTheEngineCancelsIsForgotten() {
    let shown = openTab("https://a.com"), tab = openTab("https://slow.test/page")
    runtime.setVisibleTabs([shown])
    mock(tab).simulateCrash()
    runtime.setVisibleTabs([tab])   // reloaded as it's shown: the slow page is still loading
    XCTAssertTrue(runtime.isFollowingCrashReload(of: tab))
    mock(tab).simulateNavigationCancelled()   // stopped, or replaced by another navigation, before it loaded
    XCTAssertFalse(runtime.isFollowingCrashReload(of: tab))
    XCTAssertNil(tab.liveState.loadState.error, "no error shown for it")
  }

  func testEveryPageCrashIsCountedOnScreenOrHidden() {
    var crashes = 0
    runtime.onPageCrash = { _ in crashes += 1 }
    let shown = openTab("https://a.com"), hidden = openTab("https://b.com")
    runtime.setVisibleTabs([shown])
    mock(shown).simulateCrash()
    mock(hidden).simulateCrash()
    XCTAssertEqual(crashes, 2)
    runtime.unload(shown)
    XCTAssertEqual(crashes, 2, "Dew freeing a page isn't a crash")
  }

  func testAHiddenCrashedPageThatRecoveredOrWasFreedIsntReloadedAgainWhenShown() {
    let shown = openTab("https://a.com"), reloadedByHand = openTab("https://b.com"), freed = openTab("https://c.com")
    runtime.setVisibleTabs([shown])
    mock(reloadedByHand).simulateCrash()
    mock(freed).simulateCrash()
    runtime.reload(reloadedByHand)
    let recovered = runtime.browser(for: reloadedByHand)!.id
    runtime.unload(freed)
    // As `BrowserWindows.syncVisibility`: the shown pages' browsers first, then which are visible.
    let fresh = runtime.ensureBrowser(for: freed)?.id
    runtime.setVisibleTabs([reloadedByHand, freed])
    XCTAssertEqual(runtime.browser(for: reloadedByHand)?.id, recovered, "reloaded in place already")
    XCTAssertNotNil(fresh)
    XCTAssertEqual(runtime.browser(for: freed)?.id, fresh, "a freed page loads once, when shown")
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

  /// A key mini-window's page is activated (Chrome's active tab, for extensions) without being stamped as accessed; the
  /// main window's page is activated again once its window is key (otherwise Bitwarden offers another site's logins).
  func testActivationWithoutNotingAccessAndBack() {
    let main = openTab("https://a.com"), mini = openTab("https://b.com")
    runtime.setVisibleTabs([main, mini])
    runtime.activate(main)
    let stamp = Date(timeIntervalSinceNow: -3600)
    mini.lastAccessed = stamp
    runtime.activate(mini, notesAccess: false)
    XCTAssertTrue(mock(mini).isActive)
    XCTAssertFalse(mock(main).isActive)
    XCTAssertEqual(mini.lastAccessed, stamp, "not stamped as accessed")
    runtime.activate(main)
    XCTAssertTrue(mock(main).isActive, "activated again, not skipped as the browser activated last")
    XCTAssertFalse(mock(mini).isActive)
  }

  func testUnparentedBrowserBecomesTab() {
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext.example")!)
    XCTAssertEqual(ws.tabs.count, 1)
    XCTAssertTrue(ws.tabs[0].liveState.hasBrowser)
  }

  // MARK: Tabs behind New Pages

  /// An extension used on a New Page gives it a blank tab: the page and its row don't change, and a typed address loads in
  /// that same tab. Nothing is made before, a second use makes no other, and the search's spare is taken when it's there.
  func testAnExtensionUsedOnANewPageGivesItATabTheAddressLoadsIn() throws {
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertNil(runtime.browser(for: page), "none until an extension is used")
    runtime.setVisibleTabs([page])
    let behind = try XCTUnwrap(runtime.openTab(behindNewPage: page) as? MockBrowserHandle)
    XCTAssertTrue(page.isFreshNewPage && page.liveState.keptForExtension)
    XCTAssertTrue(behind.isVisible, "the page the person sees")
    XCTAssertTrue(behind.loadedURLs.isEmpty, "no document: no step Back would go to")
    XCTAssertTrue(runtime.openTab(behindNewPage: page) === behind)

    runtime.navigate(page, to: URL(string: "https://a.com")!)
    XCTAssertTrue(runtime.browser(for: page) === behind)
    XCTAssertEqual(behind.loadedURLs.map(\.absoluteString), ["https://a.com"])
    XCTAssertEqual(page.url?.host(), "a.com")
    XCTAssertFalse(page.liveState.keptForExtension)
    XCTAssertFalse(runtime.canGoBack(page))
    XCTAssertNil(runtime.openTab(behindNewPage: page), "a page has its own")
  }

  /// An extension's new tab is a New Page with its tab behind it, in front or behind, once it has stayed blank a moment.
  /// Sent to an address, it's that page; an about:blank asked for by name stays one, from the start or later.
  func testAnExtensionsNewTabIsANewPageUntilItGoesSomewhere() throws {
    let blank = URL(string: "about:blank")!, site = URL(string: "https://a.com/x")!
    let clock = ManualScheduler()
    runtime.prePaintScheduler = clock
    func opened(_ disposition: OpenDisposition = .newForegroundTab, newTab: Bool = true) throws -> (MockBrowserHandle, BrowserTab) {
      let tab = engine.simulateUnparentedBrowser(url: blank, disposition: disposition, newTab: newTab)
      return (tab, try XCTUnwrap(ws.tabs.first { runtime.browser(for: $0) === tab }))
    }
    for front in [true, false] {
      host.newPagesShown = []
      let (tab, page) = try opened(front ? .newForegroundTab : .newBackgroundTab)
      XCTAssertEqual(page.url, blank, "blank first")
      XCTAssertEqual(ws.primaryTab === page, front)
      clock.advance(by: TabRuntime.newTabHold)
      XCTAssertTrue(page.isFreshNewPage && page.liveState.keptForExtension, "front \(front)")
      XCTAssertEqual(page.title ?? "", "")
      XCTAssertNil(page.faviconURL)
      XCTAssertEqual(host.newPagesShown, front ? [page] : [], "its search opens only in front")
      tab.simulateNavigation(to: site, isRedirect: false)
      XCTAssertEqual(page.url, site)
      XCTAssertEqual(page.title, tab.state.title)
      XCTAssertFalse(page.liveState.keptForExtension)
      XCTAssertEqual(page.liveState.loadPhase, .loaded(nil))
      actions.removeTab(page, userInitiated: false, canUndo: false)
    }
    // Sent on before that: never a New Page, also when its address takes longer than the wait to come.
    host.newPagesShown = []
    let (quick, sent) = try opened()
    quick.simulatePendingNavigation(true)
    clock.advance(by: TabRuntime.newTabHold)
    XCTAssertEqual(sent.url, blank, "on its way")
    quick.simulateNavigation(to: site, isRedirect: false)
    XCTAssertEqual(sent.url, site)
    // One that came to nothing (a download) leaves an empty tab: a New Page.
    let (idle, stays) = try opened()
    idle.simulatePendingNavigation(true)
    clock.advance(by: TabRuntime.newTabHold)
    XCTAssertEqual(stays.url, blank)
    XCTAssertEqual(host.newPagesShown, [])
    idle.simulatePendingNavigation(false)
    XCTAssertTrue(stays.isFreshNewPage)

    // Given up, it goes back to the favorite it covered.
    let favorite = BrowserTab(url: URL(string: "https://mail.example/")!, title: "Mail")
    library.insertFavorite(favorite, in: .shared)
    actions.goToFavorite(favorite)
    let (_, over) = try opened()
    clock.advance(by: TabRuntime.newTabHold)
    XCTAssertTrue(over.isFreshNewPage && library.activeFavorite == nil)
    actions.discardNewPage(over)
    XCTAssertTrue(library.activeFavorite === favorite)

    let (_, named) = try opened(newTab: false)
    clock.advance(by: TabRuntime.newTabHold)
    XCTAssertEqual(named.url, blank, "asked for by name")
    let (other, page) = try opened()
    clock.advance(by: TabRuntime.newTabHold)
    other.simulateNavigation(to: blank, isRedirect: false)
    XCTAssertEqual(page.url, blank, "sent to one by name")
  }

  /// A website an extension sends to New Tab: a New Page with nothing of the site left in its row, Back returning to it,
  /// Forward to the New Page. A pinned page, a favorite and a page in a mini-window stay the blank page they were.
  func testAWebsiteSentToNewTabIsANewPageAndBackReturns() throws {
    let tab = openTab("https://a.com")
    let browser = mock(tab)
    tab.liveState.faviconImage = NSImage()
    browser.openNewTabPage()
    XCTAssertTrue(tab.isFreshNewPage && tab.liveState.keptForExtension)
    XCTAssertNil(tab.title)
    XCTAssertNil(tab.faviconURL)
    XCTAssertNil(tab.liveState.faviconImage)
    XCTAssertEqual(tab.liveState.loadPhase, .notLoaded)
    XCTAssertEqual(host.newPagesShown, [tab])
    XCTAssertTrue(runtime.canGoBack(tab))
    runtime.goBack(tab)
    XCTAssertEqual(tab.url?.host(), "a.com")
    XCTAssertEqual(tab.title, browser.state.title)
    XCTAssertNotNil(tab.faviconURL)
    runtime.goForward(tab)
    XCTAssertTrue(tab.isFreshNewPage)
    runtime.navigate(tab, to: URL(string: "https://b.com")!)
    XCTAssertTrue(mock(tab) === browser)
    XCTAssertEqual(tab.url?.host(), "b.com")

    let pinned = openTab("https://pinned.com"), mini = openTab("https://mini.com")
    pinned.pinned = true
    mini.liveState.miniWindowID = UUID()
    for page in [pinned, mini] {
      mock(page).openNewTabPage()
      XCTAssertFalse(page.isNewPage)
      XCTAssertFalse(page.liveState.keptForExtension)
    }
  }

  /// The tab behind a New Page goes without a word: crashed, or freed for memory, the New Page stays as it is, and the next
  /// use of an extension makes another.
  func testANewPageOutlivesTheTabBehindIt() async throws {
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    let first = try XCTUnwrap(runtime.openTab(behindNewPage: page) as? MockBrowserHandle)
    first.simulateCrash()
    await drainDrawCheck()
    for _ in 0..<1_000 where runtime.browser(for: page) != nil { await Task.yield() }
    XCTAssertNil(runtime.browser(for: page))
    XCTAssertFalse(page.liveState.isCrashed)
    XCTAssertTrue(page.isFreshNewPage && page.liveState.keptForExtension)
    let second = try XCTUnwrap(runtime.openTab(behindNewPage: page))
    XCTAssertFalse(second === first)
  }

  /// An extension's copy of a page (`tabs.duplicate`) is a page right after the one it's a copy of, wherever the person
  /// is, with Chrome's browser (its Back history); pinned, in the same folder, when that page is. It isn't held as a tab
  /// Chrome made alone is, and a pop-up's copy is still a card.
  func testChromesCopyOfAPageGoesBesideIt() throws {
    runtime.fateOfChromeMadeTab = { _, disposition in disposition == .newPopup ? .show : .hold }
    let pages = ["https://a.com", "https://b.com", "https://c.com"].map(openTab)
    let original = pages[1]
    actions.goToTab(pages[0])
    let order = ws.tabs.map(\.id)
    let browser = engine.simulateUnparentedBrowser(url: URL(string: "https://b.com")!, copiedFrom: mock(original))
    XCTAssertTrue(runtime.heldChromeMadeTabs.isEmpty, "not held")
    let copy = try XCTUnwrap(ws.tabs.first { !order.contains($0.id) }, "a page")
    XCTAssertTrue(runtime.browser(for: copy) === browser, "with Chrome's browser")
    XCTAssertEqual(ws.tabs.firstIndex(of: copy), ws.tabs.firstIndex(of: original).map { $0 + 1 }, "right after its original, not the page in front")
    XCTAssertTrue(ws.primaryTab === copy, "in front")
    XCTAssertFalse(copy.pinned)

    let folder = try XCTUnwrap(actions.createFolder(in: ws))
    actions.move([pages[2]], into: folder)
    for (page, inFolder) in [(original, false), (pages[2], true)] {
      if inFolder { actions.setPinned(true, for: folder) } else { actions.togglePin(page) }
      let home = try XCTUnwrap(page.pinnedURL)
      let before = Set(ws.tabs.map(\.id))
      page.url = URL(string: "https://elsewhere.example")!
      engine.simulateUnparentedBrowser(url: page.url!, copiedFrom: mock(page))
      let copy = try XCTUnwrap(ws.tabs.first { !before.contains($0.id) })
      XCTAssertTrue(copy.pinned, "pinned as its original is")
      XCTAssertEqual(copy.pinnedURL, home, "back to the same address")
      XCTAssertEqual(copy.folderID, page.folderID)
      XCTAssertEqual(ws.tabs.firstIndex(of: copy), ws.tabs.firstIndex(of: page).map { $0 + 1 })
    }

    // A New Page an extension is used on: its copy is a New Page too, and goes where it's sent.
    let newPage = try XCTUnwrap(actions.newPage(openCommandBar: false))
    let behind = try XCTUnwrap(runtime.openTab(behindNewPage: newPage))
    let blank = engine.simulateUnparentedBrowser(url: URL(string: "about:blank")!, copiedFrom: behind)
    let newCopy = try XCTUnwrap(ws.tabs.first { runtime.browser(for: $0) === blank })
    XCTAssertTrue(newCopy.isFreshNewPage && newCopy.liveState.keptForExtension)
    blank.simulateNavigation(to: URL(string: "https://a.com/x")!, isRedirect: false)
    XCTAssertEqual(newCopy.url?.path, "/x")

    let other = actions.createWorkspace(title: "B", icon: "b", goTo: true)
    let count = ws.tabs.count
    engine.simulateUnparentedBrowser(url: URL(string: "https://a.com")!, copiedFrom: mock(pages[0]))
    XCTAssertEqual(ws.tabs.count, count + 1, "in its original's workspace")
    XCTAssertTrue(other.tabs.allSatisfy { $0.url?.host() != "a.com" })
    XCTAssertTrue(library.currentWorkspace === ws, "switched to")

    host.focusedWindowPage = pages[0]
    engine.simulateUnparentedBrowser(url: URL(string: "https://a.com")!, disposition: .newPopup, copiedFrom: mock(pages[0]))
    XCTAssertEqual(ws.tabs.count, count + 1, "a pop-up's copy isn't a page")
    XCTAssertEqual(host.popups.count, 1)
  }

  /// While the app holds them (Set Up and the tour after it), a tab Chrome made by itself waits, alive, not a page; let
  /// go, the held ones come as pages in the order they came, behind but for the one asked in front. One the app closes
  /// never shows; the app is told a pop-up window from a tab; a page's pop-up (it has its asker) is never held; one
  /// closed while held is gone; one picked out is closed.
  func testChromeMadeTabsWaitWhileHeldThenComeInOrder() throws {
    let page = openTab("https://a.com")
    var holding = true
    var changes = 0
    runtime.fateOfChromeMadeTab = { browser, disposition in
      browser.extensionOpener?.extensionID == "moot-at-once" ? .close : holding && disposition != .newPopup ? .hold : .show
    }
    runtime.heldChromeMadeTabsChanged = { changes += 1 }

    let first = engine.simulateUnparentedBrowser(url: URL(string: "https://welcome.example")!)
    let second = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://abc/start.html")!)
    let gone = engine.simulateUnparentedBrowser(url: URL(string: "https://gone.example")!)
    let moot = engine.simulateUnparentedBrowser(url: URL(string: "https://moot.example")!)
    XCTAssertEqual(ws.tabs.count, 1, "nothing becomes a page while held")
    XCTAssertEqual(runtime.heldChromeMadeTabs.map { $0.browser.id }, [first.id, second.id, gone.id, moot.id])
    XCTAssertGreaterThanOrEqual(changes, 4, "each hold is told")

    // An imported extension's own page, its data come over: closed unseen.
    let closed = engine.simulateUnparentedBrowser(url: URL(string: "https://closed.example")!,
                                                  extensionOpener: ExtensionOpener(extensionID: "moot-at-once", byClick: false, isTagged: true))
    XCTAssertTrue(closed.isClosed, "closed unseen")
    XCTAssertFalse(runtime.heldChromeMadeTabs.contains { $0.browser === closed })

    // An extension's pop-up window, nothing in Dew asking: the app is told it's a pop-up window (it shows it).
    let window = engine.simulateUnparentedBrowser(url: URL(string: "https://unlock.example")!, disposition: .newPopup)
    XCTAssertFalse(runtime.heldChromeMadeTabs.contains { $0.browser === window }, "its pop-up window, told apart from a tab")

    // Asked for by a page (its pop-up's asker): never held.
    let popup = engine.simulateUnparentedBrowser(url: URL(string: "https://accounts.example")!, disposition: .newPopup,
                                                 opener: runtime.browser(for: page))
    XCTAssertFalse(runtime.heldChromeMadeTabs.contains { $0.browser === popup })

    gone.close(force: true)
    XCTAssertFalse(runtime.heldChromeMadeTabs.contains { $0.browser === gone }, "closed while held: gone")
    runtime.closeHeldChromeMadeTabs { $0 === moot }
    XCTAssertFalse(runtime.heldChromeMadeTabs.contains { $0.browser === moot })

    holding = false
    XCTAssertEqual(runtime.releaseHeldChromeMadeTabs(front: true), 2)
    XCTAssertTrue(runtime.heldChromeMadeTabs.isEmpty)
    let hosts = ws.tabs.compactMap { $0.url?.absoluteString }
    let welcome = try XCTUnwrap(hosts.firstIndex(of: "https://welcome.example"))
    let start = try XCTUnwrap(hosts.firstIndex(of: "chrome-extension://abc/start.html"))
    XCTAssertFalse(hosts.contains("https://gone.example") || hosts.contains("https://moot.example"))
    XCTAssertTrue(runtime.browser(for: ws.tabs[welcome]) === first, "the extension's own tab, not a copy")
    XCTAssertTrue(runtime.browser(for: ws.tabs[start]) === second)
    XCTAssertTrue(ws.primaryTab === ws.tabs[welcome], "the first one in front, the rest behind")

    // One let go behind stays there when Chrome asks to bring its window forward as it's shown.
    holding = true
    let behind = engine.simulateUnparentedBrowser(url: URL(string: "https://behind.example")!)
    holding = false
    XCTAssertEqual(runtime.releaseHeldChromeMadeTabs(), 1)
    let behindPage = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "behind.example" })
    behind.delegate?.browser(behind, requestsActivation: .pageFocus)
    XCTAssertTrue(ws.primaryTab === ws.tabs[welcome], "still behind")
    XCTAssertFalse(ws.primaryTab === behindPage)

    // Not held any more: straight to a page.
    engine.simulateUnparentedBrowser(url: URL(string: "https://later.example")!)
    XCTAssertTrue(ws.tabs.contains { $0.url?.host() == "later.example" })
  }

  /// An extension's tab (`chrome.tabs.create`) never lands with agents' chats and their pages, even with that store left
  /// current: it goes to the ordinary workspace used last, switched to unless opened in the background, else where pages
  /// without a home go.
  func testUnparentedBrowserNeverLandsWithAgentsChats() throws {
    let other = actions.createWorkspace(title: "B", icon: "b", goTo: false)
    ws.liveState.lastAccessed = Date(timeIntervalSince1970: 1)
    other.liveState.lastAccessed = Date(timeIntervalSince1970: 2)
    let hub = library.ensureAgents()
    library.currentWorkspace = hub

    let ext = engine.simulateUnparentedBrowser(url: URL(string: "https://ext.example")!)
    XCTAssertFalse(hub.tabs.contains { $0.url?.host() == "ext.example" }, "never with agents' chats")
    let page = try XCTUnwrap(other.tabs.first { $0.url?.host() == "ext.example" }, "the workspace used last")
    XCTAssertTrue(runtime.browser(for: page) === ext)
    XCTAssertTrue(library.currentWorkspace === other, "switched to")

    library.currentWorkspace = hub
    let behind = engine.simulateUnparentedBrowser(url: URL(string: "https://ext2.example")!, disposition: .newBackgroundTab)
    let back = try XCTUnwrap(other.tabs.first { $0.url?.host() == "ext2.example" })
    XCTAssertTrue(runtime.browser(for: back) === behind)
    XCTAssertTrue(library.currentWorkspace === hub, "in the background: nothing switched")

    // No ordinary workspace on the shared profile: where pages without a home go.
    ws.profileID = UUID()
    other.profileID = UUID()
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext3.example")!)
    let homeless = try XCTUnwrap(library.allTabs.first { $0.url?.host() == "ext3.example" })
    XCTAssertEqual(homeless.workspace?.isBuiltIn, false, "never with agents' chats")
  }

  func testUnparentedBrowserShowsOverTheSignInPopup() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.example.com")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    let signIn = host.popups[0].0 as! MockBrowserHandle
    host.shownPopupPage = source
    engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    XCTAssertEqual(ws.tabs.count, 1, "not a page in the sidebar, behind the popup")
    XCTAssertEqual(host.popups.count, 2)
    let ext = host.popups[1].0
    XCTAssertTrue(host.popups[1].1 === source, "over the popup's page")
    XCTAssertTrue(runtime.popupSource(of: ext) === source)
    XCTAssertEqual(source.liveState.popupBrowserID, signIn.id, "the page's own popup stays its popup")
    ext.close(force: true)
    XCTAssertTrue(host.closedPopups.contains { $0 === ext }, "its card goes when the extension closes its window")
    XCTAssertEqual(source.liveState.popupBrowserID, signIn.id, "the sign-in popup below comes back")
    XCTAssertFalse(signIn.isClosed)
  }

  func testUnparentedTabIsAPageEvenOverAPopupOrMiniWindow() {
    let source = openTab("https://a.com")
    host.shownPopupPage = source
    host.focusedMiniWindowPage = source
    host.focusedWindowPage = source
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext.example")!)
    XCTAssertEqual(ws.tabs.count, 2, "an extension's tab is a page in the sidebar")
    XCTAssertTrue(host.popups.isEmpty, "no card over the page")
  }

  func testUnparentedPopupWindowIsAPageWithNothingInFocus() {
    _ = openTab("https://a.com")
    engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    XCTAssertEqual(ws.tabs.count, 2)
    XCTAssertTrue(host.popups.isEmpty)
  }

  func testUnparentedPopupWindowShowsOverTheMainWindowPage() {
    let page = openTab("https://a.com")
    host.focusedWindowPage = page
    let ext = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    XCTAssertEqual(ws.tabs.count, 1, "not a new page in the sidebar")
    XCTAssertEqual(host.popups.count, 1)
    XCTAssertTrue(host.popups[0].1 === page, "a card over the main window's page")
    XCTAssertNil(page.liveState.popupBrowserID, "not the page's own popup")
    ext.close(force: true)
    XCTAssertTrue(host.closedPopups.contains { $0 === ext }, "its card goes when the extension closes its window")
  }

  func testUnparentedPopupWindowPrefersTheMiniWindowOverTheMainWindow() {
    let main = openTab("https://a.com"), mini = openTab("https://b.com")
    host.focusedWindowPage = main
    host.focusedMiniWindowPage = mini
    engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    XCTAssertEqual(host.popups.count, 1)
    XCTAssertTrue(host.popups[0].1 === mini, "the mini-window in focus comes first")
  }

  /// FedCM's sign-in pop-up: the engine knows the page that asked, and the card goes over that page, not over the page
  /// in focus (the other pane of a split, a mini-window).
  func testEngineMadePopupShowsOverThePageThatAskedNotTheFocusedOne() {
    let asker = openTab("https://a.com"), focused = openTab("https://b.com")
    host.focusedWindowPage = focused
    host.focusedMiniWindowPage = focused
    let signIn = engine.simulateUnparentedBrowser(url: URL(string: "https://accounts.example.com/gsi/fedcm/signin")!,
                                                  disposition: .newPopup, opener: mock(asker))
    XCTAssertEqual(ws.tabs.count, 2, "not a page in the sidebar")
    XCTAssertEqual(host.popups.count, 1)
    XCTAssertTrue(host.popups[0].1 === asker, "over the page that asked")
    XCTAssertTrue(runtime.popupSource(of: signIn) === asker)
  }

  func testUnparentedPopupWindowCardTakesTheSizeItAskedFor() {
    let page = openTab("https://a.com")
    host.focusedWindowPage = page
    let asked = CGSize(width: 380, height: 602)
    let ext = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup,
                                               size: asked)
    XCTAssertEqual(runtime.popupContentSize(of: ext), asked, "known when it's handed over")
    ext.simulatePreferredSize(CGSize(width: 420, height: 500))
    XCTAssertEqual(runtime.popupContentSize(of: ext), CGSize(width: 420, height: 500), "follows a resize")
    ext.close(force: true)
    XCTAssertTrue(page.liveState.popupContentSizes.isEmpty, "forgotten with the popup")
  }

  /// Bitwarden's "Unlock account" focuses the unlock window it has open (`chrome.windows.update(id, {focused: true})`)
  /// instead of opening another: left on a page out of sight, every later click would do nothing.
  func testAnExtensionBringingItsWindowForwardMovesItToThePageInFront() {
    let a = openTab("https://a.com"), b = openTab("https://b.com")
    host.focusedWindowPage = a
    let asked = CGSize(width: 380, height: 602)
    let ext = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup, size: asked)
    XCTAssertTrue(host.popups[0].1 === a)

    host.focusedWindowPage = b
    ext.delegate?.browser(ext, requestsActivation: .pageFocus)
    XCTAssertEqual(host.moved.count, 1)
    XCTAssertTrue(host.moved[0].0 === ext && host.moved[0].1 === b, "over the page in front now")
    XCTAssertTrue(runtime.popupSource(of: ext) === b, "its questions are that page's")
    XCTAssertEqual(runtime.popupContentSize(of: ext), asked, "its size goes with it")
    XCTAssertTrue(a.liveState.popupContentSizes.isEmpty)
    XCTAssertEqual(ws.tabs.count, 2, "not a page")

    // Already the card in front: it stays.
    host.frontPopup = ext
    ext.delegate?.browser(ext, requestsActivation: .pageFocus)
    XCTAssertEqual(host.moved.count, 1)
    ext.close(force: true)
    XCTAssertTrue(b.liveState.popupContentSizes.isEmpty, "forgotten with the window")
  }

  func testAnExtensionWindowOpenedOverAPeekIsThePeeksAndGoesDownToItsPageWhenThePeekGoes() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://bank.test/login")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    XCTAssertTrue(runtime.isPeek(peek))
    host.frontPopup = peek
    host.shownPopupPage = source
    host.focusedWindowPage = source

    let ext = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    XCTAssertTrue(host.popups.last?.0 === ext && host.popups.last?.1 === source)
    XCTAssertTrue(runtime.isOverPeek(ext), "over the Peek, not on the page under it")

    // The Peek goes: the window stays open, over the page in front.
    runtime.closePopup(peek)
    host.frontPopup = nil
    host.shownPopupPage = nil
    XCTAssertFalse(runtime.isOverPeek(ext))
    await nextTurn()
    XCTAssertTrue(host.moved.last?.0 === ext && host.moved.last?.1 === source)
    XCTAssertFalse(ext.isClosed)

    // Brought forward while another Peek is up: over that one.
    let other = pinnedTab("https://wiki.test")
    mock(other).simulateWindowOpen(url: URL(string: "https://docs.test/a")!, disposition: .newForegroundTab)
    await nextTurn()
    let second = try XCTUnwrap(runtime.popupHandle(for: other))
    host.frontPopup = second
    host.shownPopupPage = other
    ext.delegate?.browser(ext, requestsActivation: .pageFocus)
    XCTAssertTrue(host.moved.last?.0 === ext && host.moved.last?.1 === other)
    XCTAssertTrue(runtime.isOverPeek(ext))
  }

  /// A Peek's page's pop-up (a sized `window.open`: Apple Pay's code window) is the Peek's: over it, not on the page
  /// under it, and so is one that pop-up opens; the page keeps its link to the Peek through the pop-up closing itself.
  /// The pop-ups close with the Peek, and Undo brings back the Peek alone.
  func testAPeeksPagesPopUpsShowOverItKeepThePagesLinkAndCloseWithIt() async throws {
    let source = pinnedTab("https://shop.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://checkout.test/cart")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source)) as! MockBrowserHandle
    XCTAssertTrue(runtime.isPeek(peek))
    let sized = PopupFeatures(width: 640, height: 617, isPopup: true)

    peek.simulateWindowOpen(url: URL(string: "https://applepay.test/code")!, disposition: .newPopup, features: sized)
    await nextTurn()
    let pay = try XCTUnwrap(host.popups.last?.0) as! MockBrowserHandle
    XCTAssertTrue(host.popups.last?.1 === source, "its page's pop-up")
    XCTAssertTrue(runtime.isOverPeek(pay), "over the Peek, not on the page under it")
    XCTAssertTrue(runtime.popupSource(of: pay) === source)
    XCTAssertTrue(runtime.popupHandle(for: source) === peek, "the page still links to its Peek")
    pay.simulateWindowOpen(url: URL(string: "https://bank.test/3ds")!, disposition: .newPopup, features: sized)
    await nextTurn()
    let bank = try XCTUnwrap(host.popups.last?.0) as! MockBrowserHandle
    XCTAssertTrue(runtime.isOverPeek(bank), "a pop-up's own pop-up is over the Peek too")
    bank.simulateJSDialog(.alert, message: "Approve?")
    XCTAssertTrue(host.dialogAskers.last?.tab === source, "its alert is asked for the Peek's page")
    XCTAssertTrue(host.dialogAskers.last?.browser === bank, "by the pop-up over the Peek: it shows over that pop-up")

    pay.simulateWindowClose()
    XCTAssertTrue(pay.isClosed)
    XCTAssertTrue(runtime.popupHandle(for: source) === peek, "still linked to its Peek once the pop-up closed")
    XCTAssertTrue(runtime.isOverPeek(bank))

    runtime.closePeek(peek)
    XCTAssertTrue(bank.isClosed, "closed with the Peek")
    XCTAssertTrue(host.closedPopups.contains { $0 === bank }, "its card goes")
    XCTAssertNil(runtime.popupSource(of: bank))
    let shown = host.popups.count
    effects.performUndo()
    XCTAssertEqual(host.popups.count, shown + 1, "Undo shows the Peek alone")
    XCTAssertTrue(runtime.popupHandle(for: source).map(runtime.isPeek) ?? false)
  }

  /// A kept profile's window is never a private page's pop-up (`unparented`'s rule): brought forward with a private page
  /// in front, it stays where it is. An engine-made pop-up for a page (FedCM's sign-in) stays with that page.
  func testAWindowBroughtForwardStaysPutOverAPrivatePageAndAPagesOwnSignInStaysWithIt() throws {
    let a = openTab("https://a.com")
    host.focusedWindowPage = a
    let ext = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    let signIn = engine.simulateUnparentedBrowser(url: URL(string: "https://accounts.example.com/gsi/fedcm/signin")!,
                                                  disposition: .newPopup, opener: mock(a))
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true, goTo: true)
    let privatePage = try XCTUnwrap(actions.createTab(in: priv, url: URL(string: "https://p.test")!))
    XCTAssertTrue(privatePage.isPrivatePage)
    host.focusedWindowPage = privatePage
    ext.delegate?.browser(ext, requestsActivation: .pageFocus)
    XCTAssertTrue(host.moved.isEmpty, "not a private page's pop-up")
    XCTAssertTrue(runtime.popupSource(of: ext) === a)

    library.currentWorkspace = ws
    let b = openTab("https://b.com")
    host.focusedWindowPage = b
    signIn.delegate?.browser(signIn, requestsActivation: .pageFocus)
    XCTAssertTrue(host.moved.isEmpty, "the sign-in stays with the page that asked")
    XCTAssertTrue(runtime.popupSource(of: signIn) === a)
  }

  /// Kept as a page while an extension's window is over it: the window goes over the kept page, which is in front then,
  /// not the page the Peek was over (the window is still the card in front when it moves, and isn't what it shows over).
  func testAnExtensionWindowOverAPeekKeptAsAPageGoesOverTheKeptPage() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://bank.test/login")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    host.frontPopup = peek
    host.shownPopupPage = source
    host.focusedWindowPage = source
    let ext = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    XCTAssertTrue(runtime.isOverPeek(ext))
    // The Peek's page's pop-ups, the last one a pop-up's own.
    var pagePopups: [MockBrowserHandle] = []
    for n in 0..<4 {
      let opener = n == 3 ? pagePopups[2] : peek as! MockBrowserHandle
      opener.simulateWindowOpen(url: URL(string: "https://pay.test/\(n)")!, disposition: .newPopup, features: PopupFeatures(width: 500, isPopup: true))
      await nextTurn()
      pagePopups.append(try XCTUnwrap(host.popups.last?.0) as! MockBrowserHandle)
    }
    XCTAssertTrue(pagePopups.allSatisfy { runtime.isOverPeek($0) })
    // As the app answers then: the extension's window is the card in front, its page the Peek's.
    host.frontPopup = ext
    let movedBefore = host.moved.count
    let kept = try XCTUnwrap(runtime.keepPeek(peek))
    // The page's pop-ups go with it at once, in the order they opened (the last on top), the kept page linked to the last.
    XCTAssertEqual(host.moved.dropFirst(movedBefore).map { ObjectIdentifier($0.0) }, pagePopups.map { ObjectIdentifier($0) })
    XCTAssertTrue(host.moved.dropFirst(movedBefore).allSatisfy { $0.1 === kept })
    XCTAssertTrue(pagePopups.allSatisfy { runtime.popupSource(of: $0) === kept && !runtime.isOverPeek($0) && !$0.isClosed })
    XCTAssertTrue(runtime.popupHandle(for: kept) === pagePopups.last)
    XCTAssertTrue(runtime.popupHandle(for: source) == nil, "the page the Peek was over links to nothing")
    XCTAssertEqual(source.liveState.popupRequestedWidths[pagePopups[0].id], nil)
    XCTAssertEqual(kept.liveState.popupRequestedWidths[pagePopups[0].id], 500, "its asked-for width goes with it")
    host.focusedWindowPage = ws.primaryTab
    XCTAssertTrue(ws.primaryTab === kept)
    await nextTurn()
    XCTAssertTrue(host.moved.last?.0 === ext && host.moved.last?.1 === kept, "over the kept page")
    XCTAssertTrue(runtime.popupSource(of: ext) === kept)
  }

  /// A Peek whose browser goes without being closed (`didClose`): the window over it leaves the Peek's place too.
  func testAnExtensionWindowOverAPeekWhoseBrowserWentGoesDownToItsPage() async throws {
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://bank.test/login")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    host.frontPopup = peek
    host.focusedWindowPage = source
    let ext = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    XCTAssertTrue(runtime.isOverPeek(ext))
    (peek as! MockBrowserHandle).simulateWindowOpen(url: URL(string: "https://pay.test/code")!, disposition: .newPopup,
                                                    features: PopupFeatures(width: 640, height: 617, isPopup: true))
    await nextTurn()
    let pay = try XCTUnwrap(host.popups.last?.0) as! MockBrowserHandle
    XCTAssertTrue(runtime.isOverPeek(pay))
    host.frontPopup = ext
    peek.close(force: true)
    XCTAssertTrue(pay.isClosed, "its page's pop-up closes with it")
    XCTAssertTrue(host.closedPopups.contains { $0 === pay })
    XCTAssertFalse(runtime.isOverPeek(ext))
    await nextTurn()
    XCTAssertTrue(host.moved.last?.0 === ext && host.moved.last?.1 === source, "on the page it was over, out of the Peek's place")
    XCTAssertFalse(ext.isClosed)
  }

  func testAnExtensionWindowSentToAMiniWindowComesForwardThere() throws {
    let page = openTab("https://a.com")
    host.focusedWindowPage = page
    let ext = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    let tab = try XCTUnwrap(runtime.adoptPopup(ext, inSide: false, asChildOf: page))
    tab.liveState.miniWindowID = UUID()
    XCTAssertTrue(ws.primaryTab === page)
    ext.delegate?.browser(ext, requestsActivation: .pageFocus)
    XCTAssertEqual(host.miniWindowsForward.map(\.id), [tab.id], "its mini-window comes forward")
    XCTAssertTrue(ws.primaryTab === page, "not the main window's placeholder for it")
  }

  /// An extension's popup or side panel opens a window: Chromium's own when the extension may keep hold of it, else a page
  /// the caller opens by its address. A private page's links never leave its cookie jar.
  func testWhichWindowsAnExtensionsPopupKeeps() throws {
    let page = mock(openTab("https://a.com"))
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true)
    let privateTab = try XCTUnwrap(actions.createTab(in: priv, url: URL(string: "https://p.com")!, switchToTab: false))
    let privatePage = try XCTUnwrap(runtime.ensureBrowser(for: privateTab))
    let popup = MockBrowserHandle(config: BrowserConfig(initialURL: nil, profile: page.profile), engine: engine)
    let privatePopup = MockBrowserHandle(config: BrowserConfig(initialURL: nil, profile: privatePage.profile), engine: engine)
    let web = "https://accounts.example.com"
    let rows: [(String, MockBrowserHandle, (any BrowserHandle)?, String?, OpenDisposition, Bool)] = [
      ("a sized window", popup, page, web, .newPopup, true),
      ("a window with no size, or a link", popup, page, web, .newForegroundTab, true),
      ("a blank window, its address set later", popup, page, "about:blank", .newPopup, true),
      ("a window with no address", popup, page, nil, .newPopup, true),
      ("the extension's own page", popup, page, "chrome-extension://abc/unlock.html", .newPopup, true),
      ("a popup over a private page, in its jar", privatePopup, privatePage, web, .newPopup, true),
      ("a popup over a private page, in another jar", popup, privatePage, web, .newForegroundTab, false),
      ("no page to be over", popup, nil, web, .newPopup, false),
      ("a ⌘-clicked link", popup, page, web, .newBackgroundTab, false),
      ("a ⇧-clicked link", popup, page, web, .newWindow, false),
      ("another app's address", popup, page, "mailto:a@example.com", .newForegroundTab, false),
      ("one of Dew's pages", popup, page, "dew://settings", .newForegroundTab, false),
    ]
    for (name, from, over, url, disposition, kept) in rows {
      XCTAssertEqual(runtime.keepsWindow(openedBy: from, over: over, url: url.flatMap { URL(string: $0) }, disposition: disposition),
                     kept, name)
    }
  }

  func testAnExtensionsSizedWindowIsACardOverThePageAndAnotherIsAPage() throws {
    let page = openTab("https://a.com")
    host.focusedWindowPage = page
    // Pages an extension opens by itself may wait; one the person clicked for doesn't.
    runtime.fateOfChromeMadeTab = { _, _ in .hold }
    let web = URL(string: "https://accounts.example.com")!
    let window = engine.makeChild(of: mock(page), url: web)
    runtime.extensionPageOpened(window, disposition: .newPopup, features: PopupFeatures(width: 500, height: 600, isPopup: true))
    XCTAssertEqual(ws.tabs.count, 1, "not a page in the sidebar")
    XCTAssertTrue(host.popups.first?.0 === window, "the extension's own window, not another at its address")
    XCTAssertTrue(host.popups.first?.1 === page)
    XCTAssertEqual(runtime.popupRequestedWidth(of: window), 500)
    window.simulateWindowClose()
    XCTAssertTrue(host.closedPopups.contains { $0 === window }, "it closes itself once it's done")

    let tab = engine.makeChild(of: mock(page), url: web)
    runtime.extensionPageOpened(tab, disposition: .newForegroundTab, features: PopupFeatures())
    XCTAssertEqual(ws.tabs.count, 2)
    XCTAssertTrue(ws.tabs.contains { runtime.browser(for: $0) === tab })
    XCTAssertTrue(runtime.heldChromeMadeTabs.isEmpty)
  }

  func testAnExtensionsCommandClickOpensASeparatePageBehindAndItsShiftClickTheOtherPane() async throws {
    let main = openTab("https://a.com"), web = try XCTUnwrap(URL(string: "https://link.example.com"))
    let side = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://side.com")!, switchToTab: true, displayInSideView: true))
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true)
    let privateTab = try XCTUnwrap(actions.createTab(in: priv, url: URL(string: "https://p.com")!, switchToTab: false))
    for tab in [main, side, privateTab] { runtime.ensureBrowser(for: tab) }
    let rows: [(String, BrowserTab, OpenDisposition, inSide: Bool, front: Bool)] = [
      ("⌘ over a main page", main, .newBackgroundTab, false, false), ("⇧ over a main page", main, .newWindow, true, true),
      ("⌘ over a side page", side, .newBackgroundTab, false, false), ("⇧ over a side page", side, .newWindow, false, true),
      ("⌘ over a private page", privateTab, .newBackgroundTab, false, false),
    ]
    var hinted = 0
    actions.hints.sink = { if case .signal(.linkOpenedPage) = $0 { hinted += 1 } }
    for (name, page, disposition, inSide, front) in rows {
      actions.goToTab(main)
      let workspace = try XCTUnwrap(page.workspace)
      let before = Set(workspace.tabs.map(\.id))
      runtime.openExtensionLink(web, disposition: disposition, over: runtime.browser(for: page))
      XCTAssertEqual(Set(workspace.tabs.map(\.id)), before, "\(name): not inside the engine's callback")
      await nextTurn()
      let opened = workspace.tabs.filter { !before.contains($0.id) }
      XCTAssertEqual(opened.count, 1, name)
      let tab = try XCTUnwrap(opened.first, name)
      XCTAssertEqual(tab.displayInSideView, inSide, name)
      XCTAssertEqual(tab === workspace.primaryTab || tab === workspace.secondaryTab, front, name)
      XCTAssertNil(tab.parent, "\(name): not a subpage")
      if disposition == .newBackgroundTab, workspace === ws {
        let tabs = workspace.tabsArray
        XCTAssertEqual(tabs.firstIndex(of: tab), tabs.firstIndex(of: main).map { $0 + 1 }, "\(name): below the main page shown")
      }
      XCTAssertEqual(tab.isPrivatePage, workspace.isPrivate, name)
      XCTAssertNotNil(runtime.browser(for: tab), "\(name): it loads")
    }
    XCTAssertEqual(hinted, 0, "none offers Peek, which an extension's link can't open in")
    for (address, disposition, opens) in [("https://a.com", OpenDisposition.newBackgroundTab, true), ("https://a.com", .newForegroundTab, false),
                                          ("chrome-extension://abc/a.html", .newWindow, true), ("mailto:a@example.com", .newBackgroundTab, false),
                                          ("dew://settings", .newWindow, false)] {
      XCTAssertEqual(TabRuntime.opensExtensionLink(URL(string: address)!, disposition: disposition), opens, address)
    }
  }

  /// The page is the extension's, not the one it was over: it stays as that one closes, and a popped-out page isn't asked
  /// about a subpage. It opens in that page's profile.
  func testAnExtensionsCommandClickedPageStaysAsThePageInFrontCloses() async throws {
    library.perPageProfiles = true
    let source = openTab("https://a.com"), work = actions.createProfile(name: "Work")
    actions.setPageProfile(work.id, for: [source])
    runtime.ensureBrowser(for: source)
    source.liveState.miniWindowID = UUID()
    runtime.openExtensionLink(URL(string: "https://link.example.com")!, disposition: .newBackgroundTab, over: runtime.browser(for: source))
    await nextTurn()
    XCTAssertTrue(host.subpageAsks.isEmpty, "no \"Open subpage?\"")
    XCTAssertEqual(ws.tabs.map { $0.url?.host() }, ["a.com", "link.example.com"], "right below the page")
    let opened = try XCTUnwrap(ws.tabs.last)
    XCTAssertEqual(opened.profileID, work.id)
    source.liveState.miniWindowID = nil
    actions.removeTab(source, userInitiated: true)
    XCTAssertTrue(ws.tabs.contains { $0 === opened } && !opened.liveState.pendingDeletion, "it stays")
    XCTAssertFalse(ws.tabs.contains { $0 === source })
  }

  func testAPagesOwnPopupHasNoRequestedSize() async {
    let source = openTab("https://a.com")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.example.com")!, disposition: .newPopup,
                                    features: PopupFeatures(width: 400, height: 500, isPopup: true))
    await nextTurn()
    let signIn = host.popups[0].0 as! MockBrowserHandle
    signIn.simulatePreferredSize(CGSize(width: 300, height: 300))
    XCTAssertNil(runtime.popupContentSize(of: signIn), "a site's pop-up keeps the standard card")
  }

  func testUnparentedBrowserShowsOverAMiniWindowPage() {
    let source = openTab("https://a.com")
    host.focusedMiniWindowPage = source
    engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://bw/popout.html")!, disposition: .newPopup)
    XCTAssertEqual(ws.tabs.count, 1, "not a page in the sidebar, in the main window behind the mini-window")
    XCTAssertEqual(host.popups.count, 1)
    let ext = host.popups[0].0
    XCTAssertTrue(host.popups[0].1 === source, "over the mini-window's page")
    XCTAssertTrue(runtime.popupSource(of: ext) === source)
    XCTAssertNil(source.liveState.popupBrowserID, "not the page's own popup")
    ext.close(force: true)
    XCTAssertTrue(host.closedPopups.contains { $0 === ext }, "its card goes when the extension closes its window")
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

    // "Keep loaded": kept past the wait and outside the 10 most recent, yet it takes one of the 10 (it uses memory).
    var keptOld = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-13 * 3600), isVisible: false)
    keptOld.keepLoaded = true
    var keptRecent = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(30), isVisible: false)
    keptRecent.keepLoaded = true
    let withKept = Set(SuspensionPolicy.tabsToSuspend(candidates + [old, keptOld, keptRecent], now: now))
    XCTAssertFalse(withKept.contains(keptOld.id), "kept loaded: idle > 12 h and not among the 10 most recent, it stays")
    XCTAssertFalse(withKept.contains(keptRecent.id))
    XCTAssertTrue(withKept.contains(candidates[9].id), "the kept page took one of the 10 most recent")
    XCTAssertNil(SuspensionPolicy.nextDeadline([keptOld, keptRecent], now: now), "nothing waits to free a kept page")
    XCTAssertEqual(SuspensionPolicy.closedWindowKeepReason(keptOld), .keepLoaded)
    XCTAssertEqual(SuspensionPolicy.pressureKeepReason(keptOld, level: .budget), .keepLoaded)
    XCTAssertEqual(SuspensionPolicy.pressureKeepReason(keptOld, level: .warning), .keepLoaded)
    XCTAssertNil(SuspensionPolicy.pressureKeepReason(keptOld, level: .critical), "macOS's critical memory frees it")
    // A reason that ends comes first, and holds at critical: a call, sound.
    var keptOnCall = keptOld
    keptOnCall.isCapturingMedia = true
    XCTAssertEqual(SuspensionPolicy.closedWindowKeepReason(keptOnCall), .capturing)
    XCTAssertEqual(SuspensionPolicy.pressureKeepReason(keptOnCall, level: .critical), .capturing)
    var keptPlaying = keptOld
    keptPlaying.isPlayingAudio = true
    XCTAssertEqual(SuspensionPolicy.pressureKeepReason(keptPlaying, level: .warning), .audible)
    XCTAssertEqual(SuspensionPolicy.pressureKeepReason(keptPlaying, level: .critical), .audible)

    // What keeps a page whatever its wait (the busiest renderer's `kr`): one row per reason, on a page the pass would
    // free otherwise (idle > 12 h). A page is kept exactly when it has a reason.
    let rows: [(SuspensionPolicy.StayReason?, (inout SuspensionPolicy.Candidate) -> Void)] = [
      (nil, { _ in }),
      (.keepLoaded, { $0.keepLoaded = true }), (.shown, { $0.isVisible = true }), (.audible, { $0.isPlayingAudio = true }),
      (.miniWindow, { $0.inMiniWindow = true }), (.capturing, { $0.isCapturingMedia = true }),
      (.notifications, { $0.notificationsAlwaysAllowed = true }), (.popup, { $0.hasPopup = true }), (.nextUp, { $0.isNextUp = true }),
      (.edits, { $0.hasEdits = true }), (.pictureInPicture, { $0.isInPictureInPicture = true }),
      (.download, { $0.hasActiveDownload = true }), (.pausedMedia, { $0.pausedMediaSince = now.addingTimeInterval(-60) }),
      (nil, { $0.pausedMediaSince = now.addingTimeInterval(-SuspensionPolicy.pausedMediaKeep - 1) }),
      (.history, { $0.hasHistory = true }), (nil, { $0.hasHistory = true; $0.keepsHistoryWhenFreed = true }),
    ]
    for (reason, set) in rows {
      var c = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-13 * 3600), isVisible: false)
      set(&c)
      XCTAssertEqual(SuspensionPolicy.stayReason(c, now: now), reason)
      XCTAssertEqual(SuspensionPolicy.tabsToSuspend([c], now: now).isEmpty, reason != nil, "\(String(describing: reason))")
    }
  }

  /// "Unload after" counts from when the page was left, not from its last use: read for 10 minutes and left 5 s ago, a
  /// page stays with a 3-minute wait; left 3 minutes ago it goes, even as one of the 10 most recent (a Mac short of
  /// memory with a few pages).
  func testUnloadAfterCountsFromWhenThePageWasLeftAndFreesRecentPages() {
    let now = Date(), wait = PageUnloadDelay.threeMinutes.seconds
    let readThenLeft = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-600), isVisible: false,
                                                  leftAt: now.addingTimeInterval(-5))
    let leftLongAgo = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-600), isVisible: false,
                                                 leftAt: now.addingTimeInterval(-wait - 1))
    let openedInBackground = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-60), isVisible: false)
    let suspended = Set(SuspensionPolicy.tabsToSuspend([readThenLeft, leftLongAgo, openedInBackground], now: now, maxIdle: wait))
    XCTAssertEqual(suspended, [leftLongAgo.id], "only the page left over 3 minutes ago, though all 3 are among the 10 most recent")
    XCTAssertTrue(SuspensionPolicy.tabsToSuspend([readThenLeft], now: now.addingTimeInterval(wait), maxIdle: wait).contains(readThenLeft.id),
                  "3 minutes after it was left")
    XCTAssertTrue(SuspensionPolicy.tabsToSuspend([readThenLeft, leftLongAgo], now: now).isEmpty, "the 12 h default keeps both")
  }

  /// The timer's next pass: when the next page kept only for its wait is due (its media's pause too); nil when every
  /// hidden page is kept for something else, or goes at the next pass anyway (not among the 10 most recent).
  func testTheNextDeadlineIsTheNextPageKeptOnlyForItsWait() {
    let now = Date(), wait = PageUnloadDelay.fiveMinutes.seconds
    let left = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-600), isVisible: false, leftAt: now.addingTimeInterval(-60))
    let later = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-30), isVisible: false)
    XCTAssertEqual(SuspensionPolicy.nextDeadline([left, later], now: now, maxIdle: wait), now.addingTimeInterval(wait - 60))
    var playing = left
    playing.isPlayingAudio = true
    var typed = left
    typed.hasEdits = true
    XCTAssertNil(SuspensionPolicy.nextDeadline([playing, typed], now: now, maxIdle: wait), "kept for what it does, not its wait")
    var paused = left
    paused.pausedMediaSince = now.addingTimeInterval(-60)
    XCTAssertEqual(SuspensionPolicy.nextDeadline([paused], now: now, maxIdle: wait),
                   now.addingTimeInterval(SuspensionPolicy.pausedMediaKeep - 60), "its paused media keeps it longer than the wait")
    let many = (0..<11).map { i in
      SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-Double(i)), isVisible: false)
    }
    XCTAssertEqual(SuspensionPolicy.nextDeadline(many, now: now, maxIdle: wait), now.addingTimeInterval(wait - 9),
                   "the 10th most recent's (the 11th, due a second sooner, goes at the next pass: only the 10 most recent wait)")
  }

  /// The pass follows Settings' "Unload after": a page shown, then left, goes its wait after it was left, freed in place;
  /// a page whose field only had the focus (a search box focusing itself) goes too, while a typed-in one stays.
  func testTheSuspensionPassFollowsUnloadAfterFromWhenThePageWasLeft() {
    engine.canDiscardPages = true
    actions.preferences.pageUnloadDelay = .threeMinutes
    let read = openTab("https://read.test/one")
    mock(read).load(URL(string: "https://read.test/two")!)
    let focused = openTab("https://search.test/")
    mock(focused).simulateEditableFocus(true)
    let typed = openTab("https://form.test/")
    mock(typed).simulateEditableFocus(true)
    mock(typed).simulateUserEdit()
    let filled = openTab("https://login.test/")
    mock(filled).simulateEditableFocus(true)
    runtime.notePageFilled(tabID: filled.id)   // a saved login filled by Dew: its script's input events aren't trusted
    let kept = openTab("https://kept.test/")
    kept.keepLoaded = true
    let shown = openTab("https://shown.test/")
    for page in [read, focused, typed, filled, kept] { page.lastAccessed = Date().addingTimeInterval(-600); runtime.forgetWhenShown(page) }
    runtime.setVisibleTabs([read, focused, typed, filled, kept])
    runtime.setVisibleTabs([shown])
    let left = Date()
    let due = try? XCTUnwrap(runtime.nextSuspensionDeadline())
    XCTAssertEqual(due?.timeIntervalSince(left) ?? 0, 180, accuracy: 2, "3 minutes after they were left")
    runtime.runSuspensionPass(now: left.addingTimeInterval(170))
    XCTAssertFalse(read.liveState.isDiscarded, "read 10 minutes, left under 3 minutes ago: stays")
    runtime.runSuspensionPass(now: left.addingTimeInterval(182))
    XCTAssertTrue(read.liveState.isDiscarded, "freed in place")
    XCTAssertTrue(read.liveState.canGoBack, "with its history")
    XCTAssertTrue(focused.liveState.isDiscarded, "a field only focused doesn't keep the page")
    XCTAssertFalse(typed.liveState.isDiscarded, "typed into: kept")
    XCTAssertFalse(filled.liveState.isDiscarded, "filled by Dew: kept as typed into")
    XCTAssertFalse(kept.liveState.isDiscarded, "kept loaded: stays past its wait")
    XCTAssertNotNil(runtime.browser(for: kept))
    XCTAssertNotNil(runtime.browser(for: shown))
    actions.preferences.enableAutomaticPageSuspension = false
    XCTAssertNil(runtime.nextSuspensionDeadline(), "off: no deadline")
  }
  // MARK: Profiles

  func testAutomaticSuspensionPreservesFormsHistoryPiPAndDownloads() async {
    let form = openTab("https://form.test/")
    let history = openTab("https://history.test/one")
    let pip = openTab("https://video.test/video")
    let downloading = openTab("https://download.test/")
    let control = openTab("https://control.test/")
    mock(form).simulateEditableFocus(true)
    mock(form).simulateUserEdit()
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

  /// Marking a list's pages as done one after the other never shows the next page blank or half drawn while it loads
  /// from nothing (not opened since launch, or freed). Once the page on screen has loaded, the page
  /// marking it as done shows loads hidden, unstamped; suspension keeps it while it's next, and it's shown as it is.
  /// Nothing loads ahead before the person's first input since launch, nor while memory is short.
  func testThePageAfterTheOneOnScreenLoadsAheadAndStaysLoadedWhileItsNext() async throws {
    runtime.loadsPageAfterClosing = true
    runtime.pageAfterClosingDelay = .zero
    final class Gates { var short = false; var input: TimeInterval? }
    let gates = Gates()
    runtime.memoryIsShort = { gates.short }
    runtime.sinceLastInput = { gates.input }
    func settle() async { await runtime.finishPageAfterClosing() }
    let pages = ["https://a.test/", "https://b.test/", "https://c.test/"].map { Fixture.tab($0, in: ws) }
    let (a, b, c) = (pages[0], pages[1], pages[2])
    // Used long ago, as after a restart: none loaded.
    for page in pages { page.lastAccessed = Date(timeIntervalSince1970: 1) }
    actions.goToTab(a)
    runtime.ensureBrowser(for: a)
    runtime.setVisibleTabs([a])
    await settle()
    XCTAssertEqual(runtime.nextUpTabIDs, [b.id], "b is next")
    XCTAssertNil(runtime.browser(for: b), "no input since launch: nothing loads ahead")
    gates.input = 60
    gates.short = true
    runtime.setVisibleTabs([])
    runtime.setVisibleTabs([a])
    await settle()
    XCTAssertNil(runtime.browser(for: b), "memory short: nothing loads ahead")

    gates.short = false
    runtime.setVisibleTabs([])
    runtime.setVisibleTabs([a])
    await settle()
    let ahead = try XCTUnwrap(runtime.browser(for: b) as? MockBrowserHandle, "b loads ahead")
    XCTAssertFalse(ahead.isVisible, "hidden")
    XCTAssertNil(runtime.browser(for: c), "only the next page")
    XCTAssertEqual(b.lastAccessed, Date(timeIntervalSince1970: 1), "not stamped as used")
    XCTAssertEqual(runtime.pagesLoadedAhead, 1)

    runtime.ensureBrowser(for: c, startsHidden: true)
    runtime.runSuspensionPass()
    XCTAssertNil(runtime.browser(for: c), "idle 12 h: freed")
    XCTAssertTrue(runtime.browser(for: b) === ahead, "next: kept")

    actions.removeTab(a)
    XCTAssertTrue(ws.primaryTab === b)
    runtime.setVisibleTabs([b])
    XCTAssertTrue(runtime.browser(for: b) === ahead, "shown as it loaded, not loaded again")
    await settle()
    XCTAssertEqual(runtime.nextUpTabIDs, [c.id])
    XCTAssertNotNil(runtime.browser(for: c), "and now the page after it")

    // Unloaded by hand (Task Manager's Unload): not loaded ahead again until it's shown.
    TaskManager(runtime: runtime, library: library) { nil }.unload([c], actions: actions)
    XCTAssertNil(runtime.browser(for: c))
    runtime.setVisibleTabs([])
    runtime.setVisibleTabs([b])
    await settle()
    XCTAssertNil(runtime.browser(for: c), "the person unloaded it: it stays so")
  }

  /// A page loaded ahead that isn't next any more (another page shown, the page on screen pinned) is freed again: at most
  /// one page per pane is ever loaded ahead.
  func testAPageLoadedAheadIsFreedWhenItIsntNextAnyMore() async throws {
    runtime.loadsPageAfterClosing = true
    runtime.pageAfterClosingDelay = .zero
    runtime.memoryIsShort = { false }
    runtime.sinceLastInput = { 60 }
    func settle() async { await runtime.finishPageAfterClosing() }
    let pages = ["https://a.test/", "https://b.test/", "https://c.test/", "https://d.test/"].map { Fixture.tab($0, in: ws) }
    let (a, b, c, d) = (pages[0], pages[1], pages[2], pages[3])
    for page in pages { page.lastAccessed = Date(timeIntervalSince1970: 1) }
    actions.goToTab(a)
    runtime.ensureBrowser(for: a)
    runtime.setVisibleTabs([a])
    await settle()
    XCTAssertNotNil(runtime.browser(for: b))

    actions.goToTab(c)
    runtime.ensureBrowser(for: c)
    runtime.setVisibleTabs([c])
    await settle()
    XCTAssertEqual(runtime.nextUpTabIDs, [d.id])
    XCTAssertNil(runtime.browser(for: b), "b isn't next: freed")
    XCTAssertNotNil(runtime.browser(for: d), "d is")
    XCTAssertEqual(runtime.pagesLoadedAhead, 2)

    c.pinned = true
    runtime.setVisibleTabs([])
    runtime.setVisibleTabs([c])
    await settle()
    XCTAssertEqual(runtime.nextUpTabIDs, [], "a locked page isn't marked as done without asking: nothing is next")
    XCTAssertNil(runtime.browser(for: d), "freed")
    XCTAssertNotNil(runtime.browser(for: a), "a page the person opened stays as the passes say")
  }

  /// A page loaded ahead never asks over the page the person reads (a sign-in box, a permission, a dialog would show
  /// over it): it's answered no, and the page loads again as it's shown (its history kept), asking then.
  func testAPageLoadedAheadThatAsksSomethingIsAnsweredNoAndLoadsAgainWhenShown() async throws {
    runtime.loadsPageAfterClosing = true
    runtime.pageAfterClosingDelay = .zero
    runtime.memoryIsShort = { false }
    runtime.sinceLastInput = { 60 }
    func settle() async { await runtime.finishPageAfterClosing() }
    let a = Fixture.tab("https://a.test/", in: ws), b = Fixture.tab("https://b.test/", in: ws)
    actions.goToTab(a)
    runtime.ensureBrowser(for: a)
    runtime.setVisibleTabs([a])
    await settle()
    let ahead = try XCTUnwrap(runtime.browser(for: b) as? MockBrowserHandle)
    let dialog = ahead.simulateJSDialog(.alert, message: "Welcome!")
    let permission = ahead.simulatePermissionRequest([.notifications])
    XCTAssertTrue(host.dialogs.isEmpty, "nothing shown over the page on screen")
    XCTAssertEqual(dialog.response?.accept, false, "the dialog answered")
    XCTAssertTrue(permission.dismissedUnseen, "answered no by Dew, not counted toward the site's block")
    let reloads = ahead.reloadCount
    await settle()

    actions.goToTab(b)
    runtime.setVisibleTabs([b])
    XCTAssertTrue(runtime.browser(for: b) === ahead, "the same page")
    XCTAssertEqual(ahead.reloadCount, reloads + 1, "loaded again as it's shown")
    _ = ahead.simulateJSDialog(.alert, message: "Welcome!")
    XCTAssertEqual(host.dialogs.count, 1, "shown, it asks over its own page")
  }

  @MainActor private final class CertificateRequest: ClientCertificateRequest {
    let host: String, port: Int, isProxy = false, certificates = [Data([1]), Data([2])]
    private(set) var answers: [Int?] = []
    init(_ host: String, port: Int = 443) { self.host = host; self.port = port }
    func respond(selectedIndex: Int?) { answers.append(selectedIndex) }
  }

  /// A page loaded ahead whose server asks for a certificate holds the question, unanswered, until the page is shown;
  /// freed instead, it goes without one, and the engine forgets that before a page goes there again.
  func testAPageLoadedAheadHoldsItsCertificateQuestionUntilItsShown() async throws {
    runtime.loadsPageAfterClosing = true
    runtime.pageAfterClosingDelay = .zero
    runtime.memoryIsShort = { false }
    runtime.sinceLastInput = { 60 }
    let tabs = ["https://a.test/", "https://b.test/", "https://c.test/"].map { Fixture.tab($0, in: ws) }
    actions.goToTab(tabs[0])
    runtime.ensureBrowser(for: tabs[0])
    runtime.setVisibleTabs([tabs[0]])
    await runtime.finishPageAfterClosing()
    let ahead = try XCTUnwrap(runtime.browser(for: tabs[1]) as? MockBrowserHandle)
    let asked = CertificateRequest("b.test")
    ahead.delegate?.browser(ahead, requestsClientCertificate: asked)
    XCTAssertTrue(host.certificates.isEmpty, "nothing over the page on screen")
    XCTAssertEqual(asked.answers, [], "nor answered: its load waits")

    // Another of its server's, answered on the page on screen meanwhile: its card never shows.
    let same = CertificateRequest("a.test")
    ahead.delegate?.browser(ahead, requestsClientCertificate: same)
    mock(tabs[0]).delegate?.browser(mock(tabs[0]), requestsClientCertificate: CertificateRequest("a.test"))
    host.certificates.first?.question.choose(0)
    XCTAssertEqual(same.answers, [0], "the same server's answer")
    host.certificates = []

    // The page on screen goes to its server: the same question's card shows there. Leaving unanswered only takes it back.
    let shown = mock(tabs[0]), other = try XCTUnwrap(URL(string: "https://z.test/")), its = try XCTUnwrap(URL(string: "https://b.test/other"))
    shown.simulateNavigation(to: try XCTUnwrap(URL(string: "https://b.test:444/")), isRedirect: false)
    XCTAssertTrue(host.certificates.isEmpty, "another port is another server")
    runtime.navigationInterceptor = { _, _ in true }
    shown.simulateNavigation(to: its, isRedirect: false)
    XCTAssertTrue(host.certificates.isEmpty, "a navigation that doesn't go ahead shows no card")
    runtime.navigationInterceptor = nil
    // Already on its way there (a server that never answers) when the hidden page's question comes.
    shown.simulateNavigation(to: try XCTUnwrap(URL(string: "https://pending.test/")), isRedirect: false)
    let late = CertificateRequest("pending.test")
    ahead.delegate?.browser(ahead, requestsClientCertificate: late)
    XCTAssertEqual(host.certificates.map(\.question.server.host), ["pending.test"])
    XCTAssertTrue(host.certificates.first?.tab === tabs[0], "over the page on screen")
    host.certificates.first?.question.choose(1)
    XCTAssertEqual(late.answers, [1])
    host.certificates = []
    shown.simulateNavigation(to: try XCTUnwrap(URL(string: "https://pending.test:444/")), isRedirect: false)
    let first = CertificateRequest("pending.test", port: 444), second = CertificateRequest("pending.test", port: 444)
    shown.delegate?.browser(shown, requestsClientCertificate: first)
    ahead.delegate?.browser(ahead, requestsClientCertificate: second)
    XCTAssertEqual(host.certificates.count, 1, "it asked for itself first: one card")
    host.certificates.first?.question.choose(0)
    XCTAssertEqual(first.answers + second.answers, [0, 0])
    for leave in [{ shown.simulateNavigation(to: other, isRedirect: false) }, { self.host.certificates.last?.question.dismissUnseen() }] {
      host.certificates = []
      shown.simulateNavigation(to: its, isRedirect: false)
      XCTAssertEqual(host.certificates.map(\.question.server.host), ["b.test"])
      XCTAssertTrue(host.certificates.first?.tab === tabs[0], "over the page on screen")
      let own = CertificateRequest("b.test")
      shown.delegate?.browser(shown, requestsClientCertificate: own)
      XCTAssertEqual(host.certificates.count, 1, "its own request is the same question")
      var closed = 0
      host.certificates.first?.question.onClose = { closed += 1 }
      leave()
      XCTAssertEqual(closed, 1, "its card goes")
      XCTAssertEqual(asked.answers, [], "nobody answered: it waits on")
      XCTAssertEqual(own.answers, [])
    }
    host.certificates = []

    actions.goToTab(tabs[1])
    runtime.setVisibleTabs([tabs[1]])
    XCTAssertEqual(host.certificates.map(\.question.server.host), ["b.test"], "shown, it asks over its own page, and only what nobody answered")
    host.certificates.first?.question.choose(1)
    XCTAssertEqual(asked.answers, [1])

    await runtime.finishPageAfterClosing()
    let next = try XCTUnwrap(runtime.browser(for: tabs[2]) as? MockBrowserHandle)
    let unseen = CertificateRequest("c.test")
    next.delegate?.browser(next, requestsClientCertificate: unseen)
    tabs[1].pinned = true
    runtime.setVisibleTabs([])
    runtime.setVisibleTabs([tabs[1]])
    await runtime.finishPageAfterClosing()
    XCTAssertNil(runtime.browser(for: tabs[2]), "freed")
    XCTAssertEqual(unseen.answers, [nil])
    XCTAssertEqual(host.certificates.count, 1, "never shown")
    let forgotten = engine.forgottenClientCertificates.count
    mock(tabs[0]).simulateNavigation(to: URL(string: "https://c.test/")!, isRedirect: false)
    XCTAssertEqual(engine.forgottenClientCertificates.count, forgotten + 1)
    XCTAssertNil(engine.forgottenClientCertificates.last?.choosingFor, "nobody chose: the profile's other loads go on")
  }

  /// Change and Choose forget the server's answer, in the engine too, and load the page again; a page that navigates
  /// takes its card with it, and a private page's answers go when it closes.
  func testChoosingACertificateAgainForgetsTheAnswerAndLoadsThePage() {
    let tab = openTab("https://a.test/")
    let page = mock(tab)
    func ask() -> CertificateRequest {
      let request = CertificateRequest("a.test")
      page.delegate?.browser(page, requestsClientCertificate: request)
      return request
    }
    XCTAssertNil(runtime.clientCertificateStatus(of: tab), "it never asked")
    _ = ask()
    host.certificates.last?.question.choose(nil)
    XCTAssertEqual(runtime.clientCertificateStatus(of: tab), .init(answer: .withoutOne, canChoose: true))
    XCTAssertEqual(ask().answers, [nil], "one Cancel, one card, whatever asks next")
    XCTAssertEqual(host.certificates.count, 1)

    let reloads = page.reloadCount
    engine.downloadsStoppedByForgetting = 2
    runtime.chooseClientCertificate(tab)
    XCTAssertEqual(host.stoppedDownloads, [2], "told once, for all of them")
    engine.downloadsStoppedByForgetting = 0
    XCTAssertEqual(engine.forgottenClientCertificates.map(\.choosingFor), [.init(profile: .shared, host: "a.test", port: 443)])
    XCTAssertEqual(page.reloadCount, reloads + 1)
    let second = ask()
    XCTAssertEqual(host.certificates.count, 2, "the card is back")

    page.simulateNavigation(to: URL(string: "https://a.test/sent")!, isRedirect: false, method: "POST")
    page.delegate?.browserDidStartMainDocument(page)
    let sent = page.reloadCount
    runtime.chooseClientCertificate(tab)
    XCTAssertEqual(page.reloadCount, sent, "a reload would send the form again: its address is loaded instead")
    page.simulateNavigation(to: URL(string: "https://a.test/")!, isRedirect: false)
    page.delegate?.browserDidStartMainDocument(page)
    runtime.chooseClientCertificate(tab)
    XCTAssertEqual(page.reloadCount, sent + 1, "a page no form opened")
    page.simulateNavigation(to: URL(string: "https://elsewhere.test/")!, isRedirect: false)
    XCTAssertEqual(second.answers, [nil], "the page left")
    let third = ask()
    XCTAssertEqual(host.certificates.count, 3, "that wasn't a Cancel")
    host.certificates.last?.question.choose(0)
    XCTAssertEqual(third.answers, [0])

    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true, goTo: false)
    let hidden = actions.createTab(in: priv, url: URL(string: "https://a.test/")!, switchToTab: false)!
    runtime.ensureBrowser(for: hidden)
    let privatePage = mock(hidden), profile = privatePage.profile
    privatePage.delegate?.browser(privatePage, requestsClientCertificate: CertificateRequest("a.test"))
    XCTAssertEqual(host.certificates.count, 4, "a private page asks for itself")
    host.certificates.last?.question.choose(0)
    let server = ClientCertificateChoices.Server(profile: profile, host: "a.test", port: 443)
    XCTAssertNotNil(runtime.clientCertificates.status(of: server))
    runtime.chooseClientCertificate(hidden)
    XCTAssertEqual(host.stoppedDownloads, [2], "nothing was downloading: nothing is said")
    runtime.unload(hidden)
    XCTAssertNil(runtime.clientCertificates.status(of: server), "gone with its session")
  }

  /// Choosing again when that interrupts something changes nothing until the person says yes, nor after the page has gone
  /// elsewhere, whichever engine the page uses; with nothing to interrupt it goes straight on.
  func testChoosingACertificateAgainAsksBeforeItInterruptsAnything() throws {
    let interruption = try XCTUnwrap(ClientCertificateInterruption(downloads: ["a.zip"]))
    for (pageEngine, stake, asks) in [(PageEngine.chromium, nil, false), (.chromium, interruption, true), (.webkit, nil, false), (.webkit, interruption, true)]
      as [(PageEngine, ClientCertificateInterruption?, Bool)] {
      let tab = openTab("https://\(pageEngine).test/")
      if pageEngine == .webkit { runtime.switchEngine(tab, to: .webkit, url: try XCTUnwrap(tab.url)) }
      let page = mock(tab)
      XCTAssertEqual(page.pageEngine, pageEngine)
      engine.interruption = stake
      page.delegate?.browser(page, requestsClientCertificate: CertificateRequest("\(pageEngine).test"))
      host.certificates.last?.question.choose(0)
      let status = runtime.clientCertificateStatus(of: tab), forgotten = engine.forgottenClientCertificates.count, reloads = page.reloadCount
      host.choosing = []
      runtime.chooseClientCertificate(tab)
      XCTAssertEqual(host.choosing.map(\.interruption), asks ? [interruption] : [], "\(pageEngine)")
      if asks {
        XCTAssertEqual(host.choosing.first?.isAnother, true)
        XCTAssertEqual(runtime.clientCertificateStatus(of: tab), status, "the answer stays")
        XCTAssertEqual([engine.forgottenClientCertificates.count, page.reloadCount], [forgotten, reloads], "nothing restarted or loaded")
        let url = try XCTUnwrap(tab.url)
        page.simulateNavigation(to: URL(string: "https://elsewhere.test/")!, isRedirect: false)
        host.choosing.first?.goOn()
        XCTAssertEqual(engine.forgottenClientCertificates.count, forgotten, "a yes for a page that left")
        page.simulateNavigation(to: url, isRedirect: false)
        host.choosing.first?.goOn()
      }
      XCTAssertEqual(engine.forgottenClientCertificates.count, forgotten + 1)
      XCTAssertEqual(page.reloadCount, reloads + 1)
    }
  }

  func testAPageOpenedInTheBackgroundCountsAsJustUsedAndSurvivesTheNextPass() async throws {
    let source = openTab("https://a.com")
    runtime.setVisibleTabs([source])
    mock(source).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await nextTurn()
    let child = try XCTUnwrap(ws.tabs.first { $0 !== source })
    XCTAssertNotNil(runtime.browser(for: child))
    let candidate = try XCTUnwrap(runtime.suspensionCandidates.first { $0.id == child.id })
    let opened = try XCTUnwrap(candidate.lastAccessed, "a ⌘-clicked page counts as used when it opens")
    XCTAssertLessThan(Date().timeIntervalSince(opened), 5)
    runtime.setVisibleTabs([source])
    runtime.runSuspensionPass()
    XCTAssertNotNil(runtime.browser(for: child), "not unloaded a minute after it opened")
    // Left unused for more than 12 h, it's unloaded like any idle page.
    runtime.runSuspensionPass(now: opened.addingTimeInterval(SuspensionPolicy.maxIdle + 60))
    XCTAssertNil(runtime.browser(for: child))
    XCTAssertNotNil(runtime.browser(for: source), "the page on screen stays")
  }

  func testAPageOpenedInTheBackgroundIsntARecentPageUntilShown() async throws {
    let source = openTab("https://a.com")
    runtime.setVisibleTabs([source])
    mock(source).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await nextTurn()
    let child = try XCTUnwrap(ws.tabs.first { $0 !== source })
    runtime.runSuspensionPass()
    XCTAssertNotNil(runtime.browser(for: child))
    XCTAssertNil(child.lastAccessed, "its last-used time stays unset, as before")
    // Lazy Search's Recent Pages (a blank search) lists pages by that time, as the app summarizes them.
    let context = PreviewCommandContext.sample()
    let workspace = try XCTUnwrap(context.currentWorkspaceID)
    context.tabs.append(TabSummary(id: child.id, workspaceID: workspace, title: "Opened in the background", url: child.url,
                                   lastAccessed: child.lastAccessed))
    context.tabs.append(TabSummary(workspaceID: workspace, title: "Shown a moment ago", url: URL(string: "https://shown.test")!,
                                   lastAccessed: Date()))
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let request = LazySearchRequest()
    env.modals.present(.lazySearch(request))
    let model = LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
    let recent = try XCTUnwrap(model.sections.first { $0.title == "Recent pages" }).options.map(\.title)
    XCTAssertEqual(recent.first, "Shown a moment ago")
    XCTAssertFalse(recent.contains("Opened in the background"), "\(recent)")
    // Shown, it's a recent page like any other.
    runtime.activate(child)
    XCTAssertNotNil(child.lastAccessed)
  }

  /// A page Dew loads behind by itself (Open link as page, `dew`), with no child from the engine, isn't one either.
  func testAPageLoadedHiddenIsntAPageUsedUntilShown() {
    let source = openTab("https://a.com")
    runtime.setVisibleTabs([source])
    let behind = actions.createTab(in: ws, url: URL(string: "https://c.com")!, switchToTab: false)!
    runtime.ensureBrowser(for: behind, startsHidden: true)
    XCTAssertNil(behind.lastAccessed)
    XCTAssertNotNil(runtime.suspensionCandidates.first { $0.id == behind.id }?.lastAccessed, "just opened, not idle")
    runtime.activate(behind)
    XCTAssertNotNil(behind.lastAccessed)
  }

  func testAPageOpenedInTheBackgroundIsRankedByWhenItOpenedWhenPagesAreFreedInPlace() async throws {
    engine.canDiscardPages = true
    let source = openTab("https://a.com")
    runtime.setVisibleTabs([source])
    mock(source).simulateWindowOpen(url: URL(string: "https://c.com/one")!, disposition: .newBackgroundTab)
    await nextTurn()
    let child = try XCTUnwrap(ws.tabs.first { $0 !== source })
    mock(child).load(URL(string: "https://c.com/two")!)   // history: it can go only freed in place
    XCTAssertTrue(child.liveState.canGoBack)
    let opened = try XCTUnwrap(runtime.suspensionCandidates.first { $0.id == child.id }?.lastAccessed)
    runtime.setVisibleTabs([source])
    runtime.runSuspensionPass()
    XCTAssertFalse(child.liveState.isDiscarded, "just opened: not freed")
    runtime.runSuspensionPass(now: opened.addingTimeInterval(SuspensionPolicy.maxIdle + 60))
    XCTAssertTrue(child.liveState.isDiscarded, "unused for more than 12 h: freed in place")
    XCTAssertTrue(child.liveState.canGoBack, "with its history")
    XCTAssertNil(child.lastAccessed, "still not a recent page")
  }

  func testLoadingALongUnusedPageInTheBackgroundDoesntMakeItRecent() {
    let shown = openTab("https://shown.test/")
    let old = actions.createTab(in: ws, url: URL(string: "https://old.test/")!, switchToTab: false)!
    let long = Date(timeIntervalSince1970: 1)
    old.lastAccessed = long
    runtime.ensureBrowser(for: old, startsHidden: true)
    XCTAssertEqual(old.lastAccessed, long)
    runtime.setVisibleTabs([shown])
    runtime.runSuspensionPass()
    XCTAssertNil(runtime.browser(for: old), "idle for more than 12 h")
  }

  // MARK: Pages of closed windows are freed

  /// A workspace a closed window showed, with loaded pages (all hidden: no window shows it).
  private func closedWindowWorkspace(_ urls: [String]) -> (Workspace, [BrowserTab]) {
    let closed = Workspace(title: "Closed")
    library.addToWorkspaces(closed)
    let tabs = urls.map { url -> BrowserTab in
      let tab = actions.createTab(in: closed, url: URL(string: url)!, switchToTab: false)!
      runtime.ensureBrowser(for: tab)
      tab.lastAccessed = Date()
      return tab
    }
    runtime.setVisibleTabs([])
    runtime.closedWindowGracePeriod = .milliseconds(100)
    runtime.closedWindowReleaseSpacing = .zero
    let time = closedWindowTime
    runtime.closedWindowNow = { time.now }
    runtime.closedWindowSleep = { duration in
      await time.sleep(duration)
      if time.isFinished { throw CancellationError() }  // the test is over: no pass after it
    }
    return (closed, tabs)
  }

  /// The closed windows' passes' clock (`closedWindowWorkspace` puts the runtime on it).
  private let closedWindowTime = VirtualTime()

  /// Four grace periods go by: the pass at the end of the first, and the looks again after it.
  private func waitForClosedWindowRelease() async { await closedWindowTime.advance(by: .milliseconds(400)) }

  func testClosedWindowFreesItsWorkspacesPagesAfterTheGracePeriodWithHistoryAndRecentPages() async {
    let (closed, tabs) = closedWindowWorkspace(["https://a.test/", "https://b.test/one", "https://c.test/"])
    mock(tabs[1]).load(URL(string: "https://b.test/two")!)
    XCTAssertTrue(tabs[1].liveState.canGoBack)
    actions.preferences.enableAutomaticPageSuspension = false
    let handles = tabs.map(mock)
    let rows = closed.tabs.map(\.id)
    let titles = tabs.map(\.title), urls = tabs.map(\.url), icons = tabs.map(\.faviconURL)

    runtime.releasePagesOfClosedWindow(showing: closed)
    runtime.runSuspensionPass()
    XCTAssertEqual(tabs.filter { runtime.browser(for: $0) != nil }.count, 3, "nothing goes during the grace period")
    await waitForClosedWindowRelease()

    for (tab, handle) in zip(tabs, handles) {
      XCTAssertNil(runtime.browser(for: tab), "freed: \(tab.url!)")
      XCTAssertTrue(handle.isClosed, "its browser closed")
      XCTAssertFalse(tab.liveState.hasBrowser)
    }
    XCTAssertEqual(runtime.lastClosedWindowRelease.freed, 3, "history, recency and the suspension preference don't keep them")
    XCTAssertEqual(tabs.map(\.title), titles)
    XCTAssertEqual(tabs.map(\.url), urls, "the page with history reloads at its URL")
    XCTAssertEqual(tabs.map(\.faviconURL), icons)
    XCTAssertEqual(closed.tabs.map(\.id), rows, "same pages, same places in the sidebar")
    XCTAssertTrue(runtime.closedWorkspaceIDs.isEmpty)

    // Opened again: the page loads at its URL.
    runtime.activate(tabs[1])
    XCTAssertEqual(runtime.browser(for: tabs[1])?.state.url, URL(string: "https://b.test/two")!)
  }

  /// A closed window's kept page stays, and the workspace is done: nothing looks at it again every grace period.
  func testAClosedWindowLeavesAKeptLoadedPageAndIsDone() async {
    let (closed, tabs) = closedWindowWorkspace(["https://a.test/", "https://kept.test/", "https://c.test/"])
    tabs[1].keepLoaded = true
    runtime.releasePagesOfClosedWindow(showing: closed)
    await waitForClosedWindowRelease()
    XCTAssertNil(runtime.browser(for: tabs[0]))
    XCTAssertNotNil(runtime.browser(for: tabs[1]), "kept loaded")
    XCTAssertNil(runtime.browser(for: tabs[2]))
    XCTAssertEqual(runtime.lastClosedWindowRelease.kept, [.keepLoaded: 1])
    XCTAssertTrue(runtime.closedWorkspaceIDs.isEmpty, "done: a kept page isn't looked at again")
  }

  /// The quit silences every page playing sound, in the engine; quiet pages aren't touched, and none comes back muted
  /// from the saved session.
  func testTheQuitMutesPlayingPagesAndTheSavedSessionComesBackUnmuted() async throws {
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let music = openTab("https://music.test/audio"), quiet = openTab("https://quiet.test/")
    for _ in 0..<50 where !music.liveState.isPlayingAudio { await nextTurn() }
    XCTAssertTrue(music.liveState.isPlayingAudio)
    store.flushSynchronously()
    await store.waitForWrites()
    let database: AppDatabase = db
    let rows = { try await database.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM tab ORDER BY id").map(\.description) } }
    let before = try await rows()

    runtime.muteForQuit()
    XCTAssertTrue(mock(music).state.isMuted, "the playing page, muted in the engine")
    XCTAssertFalse(mock(quiet).state.isMuted)
    store.flushSynchronously()
    await store.waitForWrites()

    let after = try await rows()
    XCTAssertEqual(after, before, "the saved pages, as before")
    let loaded = try SessionStore.loadLibrary(from: db)
    let nextActions = BrowserActions(library: loaded, preferences: actions.preferences, effects: RecordingEffects())
    let next = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: loaded, actions: nextActions,
                          preferences: actions.preferences, history: HistoryStore(database: db))
    let again = try XCTUnwrap(loaded.allTabs.first { $0.id == music.id })
    XCTAssertFalse(again.liveState.isMuted)
    next.ensureBrowser(for: again)
    XCTAssertEqual(next.browser(for: again)?.state.isMuted, false, "the next launch plays it")
  }

  func testClosedWindowKeepsWhatTheUserSeesOrWouldLoseNotItsSound() async {
    let (closed, tabs) = closedWindowWorkspace([
      "https://shown.test/", "https://mini.test/", "https://fullscreen.test/video", "https://pip.test/video",
      "https://camera.test/", "https://music.test/audio", "https://form.test/", "https://muted.test/audio",
      "https://control.test/",
    ])
    let (shown, mini, fullscreen, pip, camera, music, form, muted, control) =
      (tabs[0], tabs[1], tabs[2], tabs[3], tabs[4], tabs[5], tabs[6], tabs[7], tabs[8])
    runtime.setVisibleTabs([shown])
    mini.liveState.miniWindowID = UUID()
    fullscreen.liveState.inFullscreenWindow = true
    mock(pip).togglePictureInPicture()
    mock(camera).simulateCapture(camera: true)
    XCTAssertTrue(music.liveState.isPlayingAudio)
    mock(form).simulateEditableFocus(true)
    mock(form).simulateKeyDown("h")
    mock(form).simulateEditableFocus(false)
    mock(muted).setAudioMuted(true)
    // Focused fields that weren't typed into (pages focus their own as they load), or keys that didn't type.
    let focusedOnly = actions.createTab(in: closed, url: URL(string: "https://search.test/")!, switchToTab: false)!
    runtime.ensureBrowser(for: focusedOnly)
    mock(focusedOnly).simulateEditableFocus(true)
    mock(focusedOnly).simulateKeyDown("\t")
    mock(focusedOnly).simulateKeyDown("c", modifiers: .command)
    mock(focusedOnly).simulateKeyDown(String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)))
    mock(control).simulateKeyDown("a")
    // A site always allowed to notify: its notifications come again once its workspace is open.
    let notifying = PagePreference(host: "notify.test")
    notifying.notifications = .always
    library.addPagePreference(notifying)
    let notify = actions.createTab(in: closed, url: URL(string: "https://notify.test/")!, switchToTab: false)!
    runtime.ensureBrowser(for: notify)
    XCTAssertTrue(runtime.suspensionCandidates.first { $0.id == notify.id }!.notificationsAlwaysAllowed)

    runtime.releasePagesOfClosedWindow(showing: closed)
    await waitForClosedWindowRelease()

    for tab in [shown, mini, fullscreen, pip, camera, form] {
      XCTAssertNotNil(runtime.browser(for: tab), "kept: \(tab.url!)")
    }
    XCTAssertNil(runtime.browser(for: music), "playing sound: it stops with its window")
    XCTAssertNil(runtime.browser(for: muted), "muted: freed too")
    XCTAssertNil(runtime.browser(for: focusedOnly), "focused, not typed into: freed")
    XCTAssertNil(runtime.browser(for: notify), "allowed to notify: freed")
    XCTAssertNil(runtime.browser(for: control))
    XCTAssertEqual(runtime.lastClosedWindowRelease.kept,
                   [.shown: 3, .pictureInPicture: 1, .capturing: 1, .edits: 1])
    XCTAssertEqual(runtime.closedWorkspaceIDs, [closed.id], "looked at again every grace period while pages are kept")

    // Once the camera is off and the mini-window is back: the next pass frees them.
    mock(camera).simulateCapture()
    mini.liveState.miniWindowID = nil
    await waitForClosedWindowRelease()
    XCTAssertNil(runtime.browser(for: camera))
    XCTAssertNil(runtime.browser(for: mini))
    XCTAssertNotNil(runtime.browser(for: form), "typed-in pages stay")

    // Away and back: Back can bring the draft back from the back/forward cache, so the page stays typed into.
    mock(form).load(URL(string: "https://form.test/elsewhere")!)
    await waitForClosedWindowRelease()
    XCTAssertNotNil(runtime.browser(for: form), "typed into for the browser's lifetime")
  }

  /// A page sharing another page: both rows show it (`screenShare`, `sharedBy`), a switch moves the mark, either row's
  /// Stop reaches the sharing page, "Share this page instead" is offered on other live pages only while the share can
  /// switch, and the page shown is never freed meanwhile.
  func testScreenShareMarksStopAndSwitch() async throws {
    let (closed, tabs) = closedWindowWorkspace(["https://meet.test/", "https://docs.test/", "https://board.test/", "https://idle.test/"])
    let (meet, docs, board, idle) = (tabs[0], tabs[1], tabs[2], tabs[3])
    let docsID = mock(docs).id, boardID = mock(board).id
    XCTAssertNil(runtime.shareInsteadOwner(for: board), "no share running")

    mock(meet).simulateCapture(screen: true)  // the engine's capture state, as a real share has
    mock(meet).simulateScreenShare(ScreenShareState(id: 7, kind: .page, sharedPage: docsID, canSwitch: true))
    XCTAssertEqual(meet.liveState.screenShare?.sharedPage, docsID)
    XCTAssertEqual(docs.liveState.sharedBy, meet.id)
    XCTAssertTrue(runtime.shareInsteadOwner(for: board) === meet)
    XCTAssertNil(runtime.shareInsteadOwner(for: docs), "the page shown now")
    XCTAssertNil(runtime.shareInsteadOwner(for: meet), "the page that shares")

    runtime.stopScreenShare(involving: docs)
    runtime.stopScreenShare(involving: meet)
    XCTAssertEqual(mock(meet).screenShareStops, 2, "Stop on either row ends the sharing page's share")
    runtime.shareInstead(board)
    XCTAssertEqual(mock(meet).sharedInstead, [boardID])

    // The engine reports the switch: the mark moves.
    mock(meet).simulateScreenShare(ScreenShareState(id: 7, kind: .page, sharedPage: boardID, canSwitch: true))
    XCTAssertNil(docs.liveState.sharedBy)
    XCTAssertEqual(board.liveState.sharedBy, meet.id)

    // Freed with its window's other pages? Not while shown in the share.
    runtime.releasePagesOfClosedWindow(showing: closed)
    await waitForClosedWindowRelease()
    XCTAssertNotNil(runtime.browser(for: board), "shown in a share")
    XCTAssertNil(runtime.browser(for: idle))

    // The page shown loses its browser (unloaded) and then the engine reports the end: no mark left behind, so it can be
    // freed and offered again.
    runtime.unload(board)
    mock(meet).simulateScreenShare(nil)
    XCTAssertNil(board.liveState.sharedBy, "the mark goes with the share, its browser gone first")
    runtime.ensureBrowser(for: board)
    XCTAssertTrue(runtime.shareInsteadOwner(for: board) == nil, "no share runs")

    // Two meetings share one page: the first to end leaves the mark while the other still shares it.
    let other = actions.createTab(in: closed, url: URL(string: "https://call.test/")!, switchToTab: false)!
    runtime.ensureBrowser(for: other)
    mock(other).simulateCapture(screen: true)
    let docsNow = try XCTUnwrap(runtime.ensureBrowser(for: docs)).id  // freed with its window above: a new browser
    mock(meet).simulateScreenShare(ScreenShareState(id: 7, kind: .page, sharedPage: docsNow, canSwitch: true))
    mock(other).simulateScreenShare(ScreenShareState(id: 8, kind: .page, sharedPage: docsNow, canSwitch: true))
    XCTAssertNotNil(docs.liveState.sharedBy)
    mock(meet).simulateScreenShare(nil)
    XCTAssertEqual(docs.liveState.sharedBy, other.id, "still shown in the other meeting's share")
    mock(other).simulateScreenShare(nil)
    XCTAssertNil(docs.liveState.sharedBy)

    // A share that can't switch (a window, or the page turned switching off) offers nothing.
    mock(meet).simulateScreenShare(ScreenShareState(id: 7, kind: .window))
    XCTAssertNil(board.liveState.sharedBy)
    XCTAssertNil(runtime.shareInsteadOwner(for: docs))
    mock(meet).simulateScreenShare(nil)
    XCTAssertNil(meet.liveState.screenShare)
  }

  /// A page an extension captures (`isCapturedByExtension`): its row carries the sharing mark and Stop ends the capture,
  /// other pages aren't offered in its place, it's never freed meanwhile, and the mark goes with the capture or the
  /// page's browser. Also shared by a site, the one mark stops both and stays until both have ended.
  func testExtensionCaptureMarksItsPage() {
    let (_, tabs) = closedWindowWorkspace(["https://talk.test/", "https://meet.test/"])
    let (talk, meet) = (tabs[0], tabs[1])
    mock(talk).simulateExtensionCapture(true)
    XCTAssertTrue(talk.liveState.showsSharingMark)
    XCTAssertEqual(talk.liveState.sharingStopTitle, "Stop capturing", "nothing is shared")
    XCTAssertFalse(meet.liveState.showsSharingMark)
    XCTAssertNil(runtime.shareInsteadOwner(for: meet), "a capture can't move to another page")
    XCTAssertEqual(runtime.suspensionCandidates.first { $0.id == talk.id }?.isCapturingMedia, true)
    runtime.stopScreenShare(involving: talk)
    XCTAssertEqual(mock(talk).extensionCaptureStops, 1)
    XCTAssertTrue(talk.liveState.showsSharingMark, "until the engine says it ended")

    mock(meet).simulateScreenShare(ScreenShareState(id: 7, kind: .page, sharedPage: mock(talk).id, canSwitch: true))
    XCTAssertEqual([talk, meet].map(\.liveState.sharingStopTitle), ["Stop sharing", "Stop sharing"], "shared too, and the page that shares")
    runtime.stopScreenShare(involving: talk)
    XCTAssertEqual([mock(talk).extensionCaptureStops, mock(meet).screenShareStops], [2, 1], "both")
    runtime.stopScreenShare(involving: meet)
    XCTAssertEqual([mock(talk).extensionCaptureStops, mock(meet).screenShareStops], [2, 2], "the sharing page's own Stop leaves the capture")
    mock(meet).simulateScreenShare(nil)
    XCTAssertTrue(talk.liveState.showsSharingMark, "still captured")
    XCTAssertEqual(talk.liveState.sharingStopTitle, "Stop capturing", "and only that")
    mock(talk).simulateExtensionCapture(false)
    XCTAssertFalse(talk.liveState.showsSharingMark)

    mock(talk).simulateExtensionCapture(true)
    runtime.unload(talk)
    XCTAssertFalse(talk.liveState.showsSharingMark, "gone with its browser")
  }

  func testTextPastedOrDroppedWithoutAKeyKeepsThePage() async {
    let (closed, tabs) = closedWindowWorkspace(["https://pasted.test/", "https://control.test/"])
    mock(tabs[0]).simulateUserEdit()   // Edit › Paste, a drop, dictation: the page's input event, no key
    runtime.releasePagesOfClosedWindow(showing: closed)
    await waitForClosedWindowRelease()
    XCTAssertNotNil(runtime.browser(for: tabs[0]))
    XCTAssertNil(runtime.browser(for: tabs[1]))
    XCTAssertEqual(runtime.lastClosedWindowRelease.kept, [.edits: 1])
  }

  func testAWorkspaceThatBecomesDueWhileAnotherIsFreedIsFreedToo() async {
    // A workspace with many pages takes a while; another closed 50 ms after it is due while that pass runs.
    let (first, firstTabs) = closedWindowWorkspace((0..<10).map { "https://first\($0).test/" })
    runtime.closedWindowReleaseSpacing = .milliseconds(40)
    let second = Workspace(title: "Second")
    library.addToWorkspaces(second)
    let secondTabs = (0..<3).map { i -> BrowserTab in
      let tab = actions.createTab(in: second, url: URL(string: "https://second\(i).test/")!, switchToTab: false)!
      runtime.ensureBrowser(for: tab)
      return tab
    }
    runtime.setVisibleTabs([])
    runtime.releasePagesOfClosedWindow(showing: first)
    await closedWindowTime.advance(by: .milliseconds(50))
    runtime.releasePagesOfClosedWindow(showing: second)
    await closedWindowTime.advance(by: .milliseconds(1_200))
    XCTAssertTrue((firstTabs + secondTabs).allSatisfy { runtime.browser(for: $0) == nil }, "both freed")
    XCTAssertTrue(runtime.closedWorkspaceIDs.isEmpty)
  }

  func testAWorkspaceShownAndClosedAgainDuringItsPassGetsAWholeNewGracePeriod() async {
    let (closed, tabs) = closedWindowWorkspace((0..<10).map { "https://p\($0).test/" })
    runtime.closedWindowReleaseSpacing = .milliseconds(40)
    runtime.closedWindowGracePeriod = .milliseconds(300)
    runtime.releasePagesOfClosedWindow(showing: closed)
    // The pass has started and freed a page; the workspace comes to a window and its window closes again.
    await closedWindowTime.run(until: { tabs.contains { self.runtime.browser(for: $0) == nil } })
    XCTAssertEqual(tabs.filter { runtime.browser(for: $0) == nil }.count, 1, "the pass is under way")
    library.otherWindowsWorkspaces = [closed]
    library.otherWindowsWorkspaces = []
    runtime.releasePagesOfClosedWindow(showing: closed)
    let loaded = tabs.filter { runtime.browser(for: $0) != nil }.count
    await closedWindowTime.advance(by: .milliseconds(290))
    XCTAssertEqual(tabs.filter { runtime.browser(for: $0) != nil }.count, loaded, "nothing more goes before the new grace period ends")
    await closedWindowTime.advance(by: .milliseconds(1_000))
    XCTAssertTrue(tabs.allSatisfy { runtime.browser(for: $0) == nil }, "then everything goes")
    XCTAssertTrue(runtime.closedWorkspaceIDs.isEmpty)
  }

  func testAClosedWindowsPageWaitingForUndoKeepsItsBrowser() async {
    let (closed, tabs) = closedWindowWorkspace(["https://deleted.test/", "https://control.test/"])
    tabs[0].liveState.pendingDeletion = true
    runtime.releasePagesOfClosedWindow(showing: closed)
    await waitForClosedWindowRelease()
    XCTAssertNotNil(runtime.browser(for: tabs[0]), "Undo's to decide")
    XCTAssertNil(runtime.browser(for: tabs[1]))
  }

  private func pollUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }

  func testTypingIntoAPageCountsOnlyKeysThatReachAFocusedField() {
    let page = openTab("https://editor.test/")
    let candidate = { self.runtime.suspensionCandidates.first { $0.id == page.id }! }
    mock(page).simulateKeyDown("a")
    XCTAssertFalse(candidate().hasEdits, "no field has the focus")
    mock(page).simulateEditableFocus(true)
    XCTAssertFalse(candidate().hasEdits, "focused only")
    mock(page).simulateKeyDown("v", modifiers: .command)
    XCTAssertTrue(candidate().hasEdits, "pasted")
  }

  func testClosedWindowReleaseIsCancelledWhenTheWorkspaceComesBackToAWindow() async {
    let (closed, tabs) = closedWindowWorkspace(["https://a.test/", "https://b.test/"])
    runtime.releasePagesOfClosedWindow(showing: closed)
    // Another window shows it before the grace period ends, then switches away from it: an ordinary switch now.
    library.otherWindowsWorkspaces = [closed]
    await nextTurn()
    library.otherWindowsWorkspaces = []
    await waitForClosedWindowRelease()
    XCTAssertEqual(tabs.filter { runtime.browser(for: $0) != nil }.count, 2, "kept: it came back to a window")
    XCTAssertTrue(runtime.closedWorkspaceIDs.isEmpty)

    // The active window going to it cancels too.
    runtime.releasePagesOfClosedWindow(showing: closed)
    library.currentWorkspace = closed
    await waitForClosedWindowRelease()
    XCTAssertEqual(tabs.filter { runtime.browser(for: $0) != nil }.count, 2)

    // A workspace a window still shows is never freed.
    runtime.releasePagesOfClosedWindow(showing: closed)
    XCTAssertTrue(runtime.closedWorkspaceIDs.isEmpty)
    library.currentWorkspace = ws
    await waitForClosedWindowRelease()
    XCTAssertEqual(tabs.filter { runtime.browser(for: $0) != nil }.count, 2)
  }

  func testClosedWindowReleaseLeavesOtherWorkspacesAlone() async {
    let other = openTab("https://current.test/")
    let (closed, tabs) = closedWindowWorkspace(["https://a.test/"])
    runtime.releasePagesOfClosedWindow(showing: closed)
    await waitForClosedWindowRelease()
    XCTAssertNil(runtime.browser(for: tabs[0]))
    XCTAssertNotNil(runtime.browser(for: other), "the hidden page of a shown workspace is the suspension timer's")
  }

  // MARK: Freeing in place, keeping the history (Chromium patch 0009)

  func testAPageWithHistoryIsSuspendedOnlyWhenItIsFreedInPlace() {
    let now = Date()
    let old = now.addingTimeInterval(-13 * 3600)
    let history = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: old, isVisible: false, hasHistory: true)
    let kept = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: old, isVisible: false, hasHistory: true, keepsHistoryWhenFreed: true)
    let pip = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: old, isVisible: false, keepsHistoryWhenFreed: true, isInPictureInPicture: true)
    let audio = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: old, isVisible: false, isPlayingAudio: true, keepsHistoryWhenFreed: true)
    let suspended = Set(SuspensionPolicy.tabsToSuspend([history, kept, pip, audio], now: now))
    XCTAssertFalse(suspended.contains(history.id), "closing the browser would lose its history")
    XCTAssertTrue(suspended.contains(kept.id), "freed in place it keeps its history")
    XCTAssertFalse(suspended.contains(pip.id))
    XCTAssertFalse(suspended.contains(audio.id))
  }

  func testATypedIntoPageWithHistoryIsNeverSuspendedEvenWhenItIsFreedInPlace() {
    // A changed checkbox or slider is an edit (the page's trusted input) without a focused text field.
    let now = Date()
    let edited = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: now.addingTimeInterval(-13 * 3600), isVisible: false,
                                            hasHistory: true, keepsHistoryWhenFreed: true,
                                            hasEdits: true)
    XCTAssertTrue(SuspensionPolicy.tabsToSuspend([edited], now: now).isEmpty)
    XCTAssertEqual(SuspensionPolicy.closedWindowKeepReason(edited), .edits)
    XCTAssertEqual(SuspensionPolicy.pressureKeepReason(edited, level: .warning), .edits)
  }

  func testAPageWithAChangedCheckboxAndHistoryStaysThroughEveryPass() async {
    engine.canDiscardPages = true
    let page = openTab("https://form.test/one")
    mock(page).load(URL(string: "https://form.test/two")!)
    mock(page).simulateUserEdit()   // the page's trusted input event: a checkbox ticked, no text field focused
    page.lastAccessed = Date(timeIntervalSince1970: 1)
    runtime.setVisibleTabs([])
    runtime.runSuspensionPass()
    XCTAssertFalse(page.liveState.isDiscarded, "suspension keeps it")
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .zero
    mock(page).simulatedRendererPIDs = [2]
    let pass = await runtime.relieveMemoryPressure(.critical, census: census([2]))
    XCTAssertTrue(pass.freed.isEmpty, "memory pressure keeps it")
    XCTAssertTrue(page.isLoaded)
  }

  func testSuspensionFreesPagesInPlaceKeepingTheirHistoryAndKeepsWhatItAlwaysKept() async {
    engine.canDiscardPages = true
    XCTAssertTrue(runtime.keepsHistoryWhenFreeing)
    let history = openTab("https://history.test/one")
    let control = openTab("https://control.test/")
    let form = openTab("https://form.test/")
    let pip = openTab("https://video.test/video")
    let downloading = openTab("https://download.test/")
    let music = openTab("https://music.test/audio")
    mock(history).load(URL(string: "https://history.test/two")!)
    mock(form).simulateEditableFocus(true)
    mock(form).simulateUserEdit()
    mock(form).simulateEditableFocus(false)
    mock(pip).togglePictureInPicture()
    let download = engine.simulateDownload(filename: "test.bin", duration: .seconds(600), from: mock(downloading).id)
    download.pause()
    let tabs = [history, control, form, pip, downloading, music]
    for tab in tabs { tab.lastAccessed = Date(timeIntervalSince1970: 1) }
    let handles = tabs.map(mock)
    runtime.setVisibleTabs([])
    runtime.runSuspensionPass()

    for tab in [history, control] {
      XCTAssertTrue(tab.liveState.isDiscarded, "freed in place: \(tab.url!)")
      XCTAssertEqual(tab.liveState.loadState, .notLoaded)
      XCTAssertTrue(tab.liveState.hasBrowser)
      XCTAssertFalse(mock(tab).isClosed, "same browser")
    }
    XCTAssertTrue(history.liveState.canGoBack, "its history stays")
    for tab in [form, pip, downloading, music] {
      XCTAssertFalse(tab.liveState.isDiscarded, "kept: \(tab.url!)")
      XCTAssertEqual(mock(tab).discardCount, 0)
    }
    XCTAssertTrue(zip(tabs, handles).allSatisfy { runtime.browser(for: $0.0) === $0.1 }, "no browser closed")
    XCTAssertEqual(runtime.discardedCount, 2)
    XCTAssertFalse(runtime.suspensionCandidates.contains { $0.id == history.id || $0.id == control.id }, "freed pages aren't candidates again")
    XCTAssertEqual(runtime.loadedTabCount, 4)

    runtime.runSuspensionPass()
    XCTAssertEqual(mock(history).discardCount, 1, "not freed twice")
    download.cancel()
  }

  func testAFreedPageComesBackWithItsHistoryWhenShown() async {
    engine.canDiscardPages = true
    let page = openTab("https://history.test/one")
    mock(page).load(URL(string: "https://history.test/two")!)
    let other = openTab("https://other.test/")
    runtime.setVisibleTabs([other])
    let handle = mock(page)
    XCTAssertTrue(runtime.discard(page))
    XCTAssertTrue(page.liveState.isDiscarded)
    XCTAssertEqual(page.url, URL(string: "https://history.test/two")!)

    runtime.setVisibleTabs([page])
    await nextTurn()
    XCTAssertTrue(runtime.browser(for: page) === handle, "the same browser loads it again")
    XCTAssertFalse(page.liveState.isDiscarded)
    XCTAssertEqual(page.liveState.loadState, .loaded(nil))
    XCTAssertEqual(handle.state.url, URL(string: "https://history.test/two")!, "where it was")
    XCTAssertTrue(page.liveState.canGoBack)
    runtime.goBack(page)
    XCTAssertEqual(handle.state.url, URL(string: "https://history.test/one")!, "Back works")

    // Freed and shown again, several times.
    for _ in 0..<3 {
      runtime.setVisibleTabs([other])
      XCTAssertTrue(runtime.discard(page))
      runtime.setVisibleTabs([page])
      XCTAssertFalse(page.liveState.isDiscarded)
    }
    XCTAssertEqual(handle.discardCount, 4)
    XCTAssertTrue(page.liveState.canGoForward)
  }

  func testAShownOrLoadingPageIsNeverFreedInPlace() async {
    engine.canDiscardPages = true
    let shown = openTab("https://shown.test/")
    runtime.setVisibleTabs([shown])
    XCTAssertFalse(runtime.discard(shown))
    engine.loadDuration = .seconds(2)
    let loading = openTab("https://loading.test/")
    runtime.setVisibleTabs([shown])
    XCTAssertTrue(mock(loading).state.isLoading)
    XCTAssertFalse(runtime.discard(loading), "a navigation in flight would be cut off")
    XCTAssertFalse(loading.liveState.isDiscarded)
    engine.canDiscardPages = false
    engine.loadDuration = .zero
    let page = openTab("https://page.test/")
    runtime.setVisibleTabs([shown])
    XCTAssertFalse(runtime.discard(page), "an engine without patch 0009")
  }

  func testAPageTheEngineWontFreeInPlaceIsClosedOnlyWhenItHasNoHistory() async {
    engine.canDiscardPages = true
    let history = openTab("https://history.test/one")
    mock(history).load(URL(string: "https://history.test/two")!)
    let plain = openTab("https://plain.test/")
    for tab in [history, plain] {
      tab.lastAccessed = Date(timeIntervalSince1970: 1)
      mock(tab).refusesDiscard = true
    }
    runtime.setVisibleTabs([])
    runtime.runSuspensionPass()
    XCTAssertNotNil(runtime.browser(for: history), "its history stays: tried again at the next pass")
    XCTAssertFalse(history.liveState.isDiscarded)
    XCTAssertNil(runtime.browser(for: plain), "nothing to lose: closed, as before")

    // A closed window's page goes anyway (history never kept those): closed.
    let (closed, tabs) = closedWindowWorkspace(["https://refusing.test/one"])
    mock(tabs[0]).load(URL(string: "https://refusing.test/two")!)
    mock(tabs[0]).refusesDiscard = true
    runtime.releasePagesOfClosedWindow(showing: closed)
    await waitForClosedWindowRelease()
    XCTAssertNil(runtime.browser(for: tabs[0]))
  }

  func testAClosedWindowsPagesAreFreedInPlaceAndComeBackWithTheirHistory() async {
    engine.canDiscardPages = true
    let (closed, tabs) = closedWindowWorkspace(["https://a.test/", "https://b.test/one", "https://form.test/"])
    mock(tabs[1]).load(URL(string: "https://b.test/two")!)
    mock(tabs[2]).simulateEditableFocus(true)
    mock(tabs[2]).simulateKeyDown("h")
    let handles = tabs.map(mock)
    runtime.releasePagesOfClosedWindow(showing: closed)
    await waitForClosedWindowRelease()
    XCTAssertTrue(tabs[0].liveState.isDiscarded && tabs[1].liveState.isDiscarded)
    XCTAssertFalse(tabs[2].liveState.isDiscarded, "typed into: kept")
    XCTAssertEqual(runtime.closedWindowFreedCount, 2)
    XCTAssertEqual(runtime.lastClosedWindowRelease.kept, [.edits: 1])
    XCTAssertFalse(handles.contains { $0.isClosed })
    XCTAssertEqual(runtime.closedWorkspaceIDs, [closed.id], "the typed-in page is looked at again")

    runtime.activate(tabs[1])
    runtime.setVisibleTabs([tabs[1]])
    XCTAssertTrue(runtime.browser(for: tabs[1]) === handles[1])
    XCTAssertEqual(handles[1].state.url, URL(string: "https://b.test/two")!)
    XCTAssertTrue(tabs[1].liveState.canGoBack)
  }

  func testMemoryPressureFreesPagesInPlace() async {
    engine.canDiscardPages = true
    let shown = openTab("https://shown.test/")
    let heavy = openTab("https://heavy.test/one")
    mock(heavy).load(URL(string: "https://heavy.test/two")!)
    mock(shown).simulatedRendererPIDs = [1]
    mock(heavy).simulatedRendererPIDs = [2, 3]
    runtime.setVisibleTabs([shown])
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .zero
    let pass = await runtime.relieveMemoryPressure(.critical, census: census([1, 2, 3]))
    XCTAssertEqual(pass.freed, [heavy.id])
    XCTAssertEqual(pass.renderers, 2)
    XCTAssertTrue(heavy.liveState.isDiscarded && heavy.liveState.canGoBack)
    XCTAssertFalse(mock(heavy).isClosed)
    let again = await runtime.relieveMemoryPressure(.critical, census: census([1]))
    XCTAssertTrue(again.freed.isEmpty, "a page freed in place isn't freed again")
    let pids = await runtime.rendererProcessIDsByPage()
    XCTAssertNil(pids[heavy.id], "a freed page has no renderer to ask")
  }

  func testReadingAFreedPageLoadsItAgainHidden() async {
    engine.canDiscardPages = true
    let page = openTab("https://read.test/")
    runtime.setVisibleTabs([])
    XCTAssertTrue(runtime.discard(page))
    XCTAssertTrue(runtime.ensureBrowser(for: page, startsHidden: true) === mock(page))
    XCTAssertFalse(page.liveState.isDiscarded)
    XCTAssertEqual(page.liveState.loadState, .loaded(nil))
    XCTAssertFalse(mock(page).isVisible)
  }

  func testClosingOrUnloadingAFreedPageClosesItsBrowser() async {
    engine.canDiscardPages = true
    let page = openTab("https://gone.test/")
    runtime.setVisibleTabs([])
    XCTAssertTrue(runtime.discard(page))
    let handle = mock(page)
    runtime.unload(page)
    XCTAssertTrue(handle.isClosed)
    XCTAssertFalse(page.liveState.isDiscarded)
    XCTAssertFalse(page.liveState.hasBrowser)
  }

  func testWithoutFreeingInPlaceTheOldPathStays() async {
    engine.canDiscardPages = true
    runtime.discardsPages = false
    XCTAssertFalse(runtime.keepsHistoryWhenFreeing)
    let history = openTab("https://history.test/one")
    mock(history).load(URL(string: "https://history.test/two")!)
    history.lastAccessed = Date(timeIntervalSince1970: 1)
    runtime.setVisibleTabs([])
    runtime.runSuspensionPass()
    XCTAssertNotNil(runtime.browser(for: history), "history protects it again")
    XCTAssertEqual(mock(history).discardCount, 0)
  }

  // MARK: Pages that stop working

  func testAStuckPageShowsTheCardWaitHidesItAndItsAskedOnceMoreThenNotUntilItRecovers() {
    let tab = openTab("https://a.com")
    runtime.setVisibleTabs([tab])
    let first = mock(tab).simulateUnresponsive()
    XCTAssertEqual(tab.liveState.trouble, .notResponding)
    runtime.waitForUnresponsivePage(tab)
    XCTAssertNil(tab.liveState.trouble, "Wait hides the card")
    XCTAssertEqual(first.waits, 1, "the engine keeps watching")
    let second = mock(tab).simulateUnresponsive()   // still stuck 15 s later
    XCTAssertEqual(tab.liveState.trouble, .notResponding, "asked once more")
    runtime.waitForUnresponsivePage(tab)
    XCTAssertEqual(second.waits, 0, "not watched for another ask")
    mock(tab).simulateUnresponsive()
    XCTAssertNil(tab.liveState.trouble, "not asked a third time")
    mock(tab).simulateResponsive()
    mock(tab).simulateUnresponsive()
    XCTAssertEqual(tab.liveState.trouble, .notResponding, "recovered, then stuck again: a new spell")
    mock(tab).simulateResponsive()
    XCTAssertNil(tab.liveState.trouble, "the frost goes when it answers")
    XCTAssertEqual(mock(tab).reloadCount, 0)
  }

  func testTheStuckCardsReloadEndsTheRendererAndReloadsInPlaceNotAsACrash() {
    var crashes = 0
    runtime.onPageCrash = { _ in crashes += 1 }
    let tab = openTab("https://a.com")
    mock(tab).load(URL(string: "https://a.com/two")!)
    runtime.setVisibleTabs([tab])
    let handle = mock(tab)
    let request = handle.simulateUnresponsive()
    runtime.reloadUnresponsivePage(tab)
    XCTAssertEqual(request.terminations, 1, "its renderer is ended")
    XCTAssertTrue(runtime.browser(for: tab) === handle, "in place")
    XCTAssertEqual(handle.reloadCount, 1)
    XCTAssertEqual(crashes, 0, "not a crash")
    XCTAssertNil(tab.liveState.trouble)
    XCTAssertFalse(tab.liveState.isCrashed)
    XCTAssertTrue(tab.liveState.canGoBack, "Back still works")
    XCTAssertFalse(runtime.isFollowingCrashReload(of: tab), "a crash later isn't a crash again")
    handle.simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: false))
  }

  func testEndingAStuckRendererIsNoCrashForAnyPageThatSharedIt() {
    var crashes = 0
    runtime.onPageCrash = { _ in crashes += 1 }
    // Pages of one site can share a renderer: two on screen (split screen), one hidden.
    let stuck = openTab("https://a.com/one"), shown = openTab("https://a.com/two"), hidden = openTab("https://a.com/three")
    runtime.setVisibleTabs([stuck, shown])
    let request = mock(stuck).simulateUnresponsive()
    runtime.reloadUnresponsivePage(stuck)
    XCTAssertEqual(request.terminations, 1)
    // The engine tells every page in that renderer it was ended, not crashed.
    mock(shown).simulateCrash(reason: RenderTermination.endedStuck)
    mock(hidden).simulateCrash(reason: RenderTermination.endedStuck)
    XCTAssertEqual(crashes, 0, "no page crash counted")
    for tab in [stuck, shown, hidden] { XCTAssertNil(tab.liveState.trouble, "no crash card") }
    XCTAssertEqual(mock(stuck).reloadCount, 1)
    XCTAssertEqual(mock(shown).reloadCount, 1, "the other page on screen reloads now")
    XCTAssertEqual(mock(hidden).reloadCount, 0, "the hidden one when it's shown")
    runtime.setVisibleTabs([hidden])
    XCTAssertEqual(mock(hidden).reloadCount, 1)
    XCTAssertFalse(hidden.liveState.isCrashed)
    XCTAssertFalse(runtime.isFollowingCrashReload(of: hidden), "a new start: a crash later isn't a crash again")
    mock(hidden).simulateCrash()
    XCTAssertEqual(hidden.liveState.trouble, .crashed(again: false))
    XCTAssertEqual(crashes, 1, "a real crash still counts")
  }

  /// An engine request whose answers change nothing (the renderer never goes).
  private final class StuckRequest: UnresponsivePageRequest {
    var waits = 0, terminations = 0
    func wait() { waits += 1 }
    func terminate() { terminations += 1 }
  }

  func testTheStuckCardsReloadRecreatesThePageWhenItsRendererDoesntGo() async {
    runtime.hangReloadLimit = .milliseconds(20)
    let tab = openTab("https://a.com")
    runtime.setVisibleTabs([tab])
    let handle = mock(tab)
    let request = StuckRequest()
    handle.delegate?.browser(handle, becameUnresponsive: request)
    runtime.reloadUnresponsivePage(tab)
    XCTAssertEqual(request.terminations, 1)
    XCTAssertEqual(tab.liveState.trouble, .reloading, "the frost stays meanwhile")
    let deadline = Date().addingTimeInterval(2)
    while runtime.browser(for: tab) === handle, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(runtime.browser(for: tab) === handle, "recreated")
    XCTAssertNotNil(runtime.browser(for: tab))
    XCTAssertNil(tab.liveState.trouble)
  }

  func testAStuckPageThatCrashesShowsTheCrashCard() {
    let tab = openTab("https://a.com")
    runtime.setVisibleTabs([tab])
    mock(tab).simulateUnresponsive()
    mock(tab).simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: false))
    mock(tab).simulateResponsive()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: false), "an old answer doesn't take the crash card down")
    runtime.waitForUnresponsivePage(tab)
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: false))
  }

  private func picture() -> CGImage {
    let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return context.makeImage()!
  }

  func testACrashedPagesCardShowsItsLastPictureOnlyWhenItsOfThatPage() {
    let tab = openTab("https://a.com/x")
    runtime.setVisibleTabs([tab])
    let image = picture()
    mock(tab).lastPicture = PagePicture(image: image, url: URL(string: "https://a.com/x#top"))
    mock(tab).simulateCrash()
    XCTAssertTrue(tab.liveState.troublePicture === image, "the same page (another #part of it)")
    runtime.reload(tab)
    XCTAssertNil(tab.liveState.troublePicture, "gone with the frost")
    mock(tab).lastPicture = PagePicture(image: image, url: URL(string: "https://a.com/other"))
    mock(tab).simulateCrash()
    XCTAssertEqual(tab.liveState.trouble, .crashed(again: true))
    XCTAssertNil(tab.liveState.troublePicture, "another page's picture isn't shown: the card stands on its own")
  }

  func testAfterBothWaitsReloadByHandStillEndsTheStuckRendererKeepingBack() {
    var crashes = 0
    runtime.onPageCrash = { _ in crashes += 1 }
    let tab = openTab("https://a.com")
    mock(tab).load(URL(string: "https://a.com/two")!)
    runtime.setVisibleTabs([tab])
    let handle = mock(tab)
    let first = handle.simulateUnresponsive()
    runtime.waitForUnresponsivePage(tab)
    let second = handle.simulateUnresponsive()
    runtime.waitForUnresponsivePage(tab)
    XCTAssertNil(tab.liveState.trouble, "no card any more, though it's still stuck")
    runtime.reload(tab)   // ⌘R, the top bar's Reload
    XCTAssertEqual(second.terminations, 1, "the stuck renderer is ended, with the latest request")
    XCTAssertEqual(first.terminations, 0)
    XCTAssertTrue(runtime.browser(for: tab) === handle, "in place, not recreated")
    XCTAssertEqual(handle.reloadCount, 1)
    XCTAssertNil(tab.liveState.trouble)
    XCTAssertEqual(crashes, 0)
    XCTAssertTrue(tab.liveState.canGoBack, "Back is there")
    // After one Wait too.
    let again = handle.simulateUnresponsive()
    runtime.waitForUnresponsivePage(tab)
    runtime.reload(tab)
    XCTAssertEqual(again.terminations, 1)
    XCTAssertEqual(handle.reloadCount, 2)
    // Answered since: Reload is a plain reload again.
    handle.simulateUnresponsive()
    handle.simulateResponsive()
    runtime.reload(tab)
    XCTAssertEqual(handle.reloadCount, 3)
    XCTAssertEqual(crashes, 0)
  }

  func testAPictureGoesWithTheTroubleItWasFor() {
    let shown = openTab("https://a.com")
    let tab = openTab("https://nocontent.test/x")
    runtime.setVisibleTabs([tab])
    let image = picture()
    mock(tab).lastPicture = PagePicture(image: image, url: URL(string: "https://nocontent.test/x"))
    mock(tab).simulateCrash()
    runtime.reload(tab)   // its main content never comes: the frost stays, over its picture
    XCTAssertEqual(tab.liveState.trouble, .reloading)
    XCTAssertTrue(tab.liveState.troublePicture === image)
    // It gets stuck while reloading, and the person waits: the card and the picture go.
    mock(tab).simulateUnresponsive()
    XCTAssertEqual(tab.liveState.trouble, .notResponding)
    runtime.waitForUnresponsivePage(tab)
    XCTAssertNil(tab.liveState.trouble)
    XCTAssertNil(tab.liveState.troublePicture, "gone with the trouble it was for")
    // At another address it crashes while hidden: reloaded when shown under its own picture or none, never the old one.
    mock(tab).lastPicture = nil
    runtime.navigate(tab, to: URL(string: "https://nocontent.test/y")!)
    runtime.setVisibleTabs([shown])
    mock(tab).simulateCrash()
    runtime.setVisibleTabs([tab])
    XCTAssertEqual(tab.liveState.trouble, .reloading)
    XCTAssertNil(tab.liveState.troublePicture)
    // The same after the page answers again.
    mock(tab).simulateUnresponsive()
    mock(tab).simulateResponsive()
    XCTAssertNil(tab.liveState.trouble)
    XCTAssertNil(tab.liveState.troublePicture)
  }

  func testReloadingAStuckPageByHandEndsItsRendererLikeItsCardsReload() {
    var crashes = 0
    runtime.onPageCrash = { _ in crashes += 1 }
    let tab = openTab("https://a.com")
    mock(tab).load(URL(string: "https://a.com/two")!)
    runtime.setVisibleTabs([tab])
    let request = mock(tab).simulateUnresponsive()
    runtime.reload(tab)   // ⌘R, the top bar's Reload
    XCTAssertEqual(request.terminations, 1, "its renderer is ended: a plain reload can't commit in it")
    XCTAssertEqual(mock(tab).reloadCount, 1)
    XCTAssertNil(tab.liveState.trouble)
    XCTAssertEqual(crashes, 0)
    XCTAssertTrue(tab.liveState.canGoBack)
  }

  func testTheFrostStaysOverAReloadingCrashedPageUntilItsMainContentIsInOrForAWhileAtMost() async {
    let tab = openTab("https://stalled.test/")
    runtime.setVisibleTabs([tab])
    mock(tab).simulateCrash()
    runtime.reload(tab)
    XCTAssertTrue(tab.liveState.loadState.isLoading, "one of its resources never finishes")
    XCTAssertNil(tab.liveState.trouble, "its main content is in: the frost went")

    runtime.reloadingCoverLimit = .milliseconds(30)
    let never = openTab("https://nocontent.test/")
    runtime.setVisibleTabs([never])
    mock(never).simulateCrash()
    runtime.reload(never)
    XCTAssertEqual(never.liveState.trouble, .reloading, "no main content yet")
    let deadline = Date().addingTimeInterval(2)
    while never.liveState.trouble != nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    XCTAssertNil(never.liveState.trouble, "not for ever")
  }

  func testHangSpellAsksTwiceAndWatchesAfterTheFirstWaitOnly() {
    var spell = HangSpell()
    XCTAssertTrue(spell.reported())
    XCTAssertTrue(spell.watchesAfterWait)
    XCTAssertTrue(spell.reported())
    XCTAssertFalse(spell.watchesAfterWait)
    XCTAssertFalse(spell.reported())
    XCTAssertEqual(spell.asked, 2)
  }

  func testSamePageIgnoresTheFragmentOnly() {
    XCTAssertTrue(TabRuntime.samePage(URL(string: "https://a.com/x#one"), URL(string: "https://a.com/x")))
    XCTAssertFalse(TabRuntime.samePage(URL(string: "https://a.com/x?q=1"), URL(string: "https://a.com/x")))
    XCTAssertFalse(TabRuntime.samePage(nil, URL(string: "https://a.com/x")))
  }

  // MARK: Freed in place vs crashed while hidden

  func testAFreedPageIsNeverCountedAsCrashed() {
    engine.canDiscardPages = true
    var crashes = 0
    runtime.onPageCrash = { _ in crashes += 1 }
    let shown = openTab("https://a.com")
    let page = openTab("https://freed.test/one")
    mock(page).load(URL(string: "https://freed.test/two")!)
    runtime.setVisibleTabs([shown])
    XCTAssertTrue(runtime.discard(page))
    let handle = mock(page)
    handle.simulateCrash()   // a renderer it shared with another page went: the engine doesn't report it (DewBrowser)
    XCTAssertFalse(page.liveState.isCrashed, "not shown as crashed")
    XCTAssertNil(page.liveState.trouble, "no crash card")
    XCTAssertEqual(crashes, 0, "not a page crash")
    runtime.setVisibleTabs([page])
    XCTAssertTrue(runtime.browser(for: page) === handle, "loaded again in place, not recreated as a crashed page")
    XCTAssertFalse(runtime.isFollowingCrashReload(of: page))
    XCTAssertTrue(page.liveState.canGoBack, "with its history")
  }

  func testAHiddenCrashedPageIsRecoveredWhenShownNeverAlsoFreedInPlace() {
    engine.canDiscardPages = true
    let shown = openTab("https://a.com")
    let page = openTab("https://crashed.test/one")
    mock(page).load(URL(string: "https://crashed.test/two")!)
    runtime.setVisibleTabs([shown])
    let crashed = runtime.browser(for: page)!.id
    mock(page).simulateCrash()
    XCTAssertFalse(runtime.discard(page), "no renderer to free: it's reloaded when shown")
    page.lastAccessed = Date(timeIntervalSince1970: 1)
    runtime.runSuspensionPass()
    XCTAssertFalse(page.liveState.isDiscarded)
    XCTAssertEqual(runtime.browser(for: page)?.id, crashed, "kept: its history keeps it from being closed")
    runtime.setVisibleTabs([page])
    XCTAssertEqual(runtime.browser(for: page)?.id, crashed, "recovered in place as it's shown")
    XCTAssertEqual(mock(page).reloadCount, 1)
    XCTAssertTrue(runtime.isFollowingCrashReload(of: page))
    XCTAssertFalse(page.liveState.isDiscarded)
    XCTAssertEqual(mock(page).discardCount, 0)
  }

  func testMemoryPressureClosesAHiddenCrashedPageInsteadOfFreeingItInPlace() async {
    engine.canDiscardPages = true
    let shown = openTab("https://a.com")
    let page = openTab("https://crashed.test/")
    runtime.setVisibleTabs([shown])
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .zero
    mock(page).simulateCrash()
    let pass = await runtime.relieveMemoryPressure(.critical, census: census([]))
    XCTAssertEqual(pass.freed, [page.id])
    XCTAssertNil(runtime.browser(for: page), "closed, as before: never left blank")
    XCTAssertFalse(page.liveState.isDiscarded)
    let fresh = runtime.ensureBrowser(for: page)?.id
    runtime.setVisibleTabs([page])
    XCTAssertEqual(runtime.browser(for: page)?.id, fresh, "opens once, not as a crash reload")
    XCTAssertFalse(runtime.isFollowingCrashReload(of: page))
  }

  func testAFreedPagesReloadIsntTakenForACrashReloadNorTheOtherWayRound() {
    engine.canDiscardPages = true
    let other = openTab("https://a.com")
    let page = openTab("https://b.test/")
    runtime.setVisibleTabs([page])
    mock(page).simulateCrash()   // on screen: the card; its Reload is followed
    runtime.reload(page)
    XCTAssertTrue(runtime.isFollowingCrashReload(of: page))
    XCTAssertFalse(page.liveState.isDiscarded, "a crash reload isn't a discard's")
    XCTAssertEqual(mock(page).discardCount, 0)
    runtime.setVisibleTabs([other])
    XCTAssertTrue(runtime.discard(page))
    XCTAssertFalse(runtime.isFollowingCrashReload(of: page), "its reload when shown is the discard's")
    runtime.setVisibleTabs([page])
    XCTAssertFalse(runtime.isFollowingCrashReload(of: page))
    // Crashing again while hidden, within the crash window of the old crash reload: a new crash, reloaded when shown.
    runtime.setVisibleTabs([other])
    let before = mock(page).reloadCount
    mock(page).simulateCrash()
    runtime.setVisibleTabs([page])
    XCTAssertEqual(mock(page).reloadCount, before + 1, "reloaded as it's shown, not left crashed")
  }

  func testAFreedPageHasNoMainContentUntilItLoadsAgain() {
    engine.canDiscardPages = true
    let shown = openTab("https://a.com"), page = openTab("https://read.test/")
    XCTAssertNotNil(page.liveState.mainContentLoadedAt)
    runtime.setVisibleTabs([shown])
    XCTAssertTrue(runtime.discard(page))
    XCTAssertNil(page.liveState.mainContentLoadedAt, "its document is gone")
    XCTAssertNil(page.liveState.navigationPendingSince)
    runtime.ensureBrowser(for: page, startsHidden: true)
    XCTAssertFalse(page.liveState.isDiscarded)
    XCTAssertNotNil(page.liveState.mainContentLoadedAt, "loaded again")
  }

  func testUnloadingClearsAFreedAndACrashedPagesState() {
    engine.canDiscardPages = true
    let shown = openTab("https://a.com"), freed = openTab("https://f.test/"), crashed = openTab("https://c.test/")
    runtime.setVisibleTabs([shown])
    XCTAssertTrue(runtime.discard(freed))
    mock(crashed).simulateCrash()
    runtime.unload(freed)
    runtime.unload(crashed)
    XCTAssertFalse(freed.liveState.isDiscarded)
    XCTAssertFalse(freed.liveState.hasBrowser)
    let fresh = runtime.ensureBrowser(for: crashed)?.id
    let freedFresh = runtime.ensureBrowser(for: freed)?.id
    runtime.setVisibleTabs([freed, crashed])
    XCTAssertEqual(runtime.browser(for: crashed)?.id, fresh, "not reloaded again as crashed")
    XCTAssertEqual(runtime.browser(for: freed)?.id, freedFresh)
    XCTAssertFalse(freed.liveState.isDiscarded)
    XCTAssertFalse(runtime.isFollowingCrashReload(of: crashed))
  }

  // MARK: Memory pressure (proposal B)

  private func census(_ renderers: [Int32], mbEach: UInt64 = 100, mainMB: UInt64 = 500) -> ProcessCensus {
    ProcessCensus(processes: [.init(pid: 99_999, type: "", footprintBytes: mainMB << 20)]
                  + renderers.map { .init(pid: $0, type: "renderer", footprintBytes: mbEach << 20) })
  }

  func testMemoryPressureFreesFirstTheHiddenPageWhoseOwnRenderersHoldTheMost() async {
    let visible = openTab("https://visible.test/")
    let iframes = openTab("https://iframes.test/")
    let light = openTab("https://light.test/")
    let sharing = openTab("https://sharing.test/")
    let typed = openTab("https://typed.test/")
    let audio = openTab("https://music.test/audio")
    mock(visible).simulatedRendererPIDs = [1]
    mock(iframes).simulatedRendererPIDs = [2, 3, 4, 5]   // a page full of other sites' iframes: one renderer each
    mock(light).simulatedRendererPIDs = [6]
    mock(sharing).simulatedRendererPIDs = [1]            // the visible page's renderer: nothing of its own
    mock(typed).simulatedRendererPIDs = [7, 8]
    mock(audio).simulatedRendererPIDs = [9, 10]
    mock(typed).simulateEditableFocus(true)
    mock(typed).simulateKeyDown("x")
    runtime.setVisibleTabs([visible])
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .zero
    let all = census(Array(1...10))   // 1,500 MB

    // Over a 1,300 MB budget, down to its 85 % (1,105 MB): 395 MB to free; the page with 4 renderers of its own is enough.
    let first = await runtime.relieveMemoryPressure(.budget, census: all, budget: 1_300 << 20)
    XCTAssertEqual(first.freed, [iframes.id])
    XCTAssertEqual(first.renderers, 4)
    XCTAssertEqual(first.estimatedBytes, 400 << 20)
    XCTAssertEqual(first.candidates, 2, "visible, typed-in and playing pages aren't candidates, nor in a budget pass one with no renderer of its own")
    XCTAssertTrue(iframes.liveState.hasBrowser == false && iframes.url == URL(string: "https://iframes.test/"))

    // Under the budget: nothing.
    let under = await runtime.relieveMemoryPressure(.budget, census: census([1, 6, 7, 8, 9, 10]), budget: 1_300 << 20)
    XCTAssertTrue(under.freed.isEmpty)
    XCTAssertNotNil(runtime.browser(for: light))

    // Critical: every page that may be freed, own renderers first.
    let critical = await runtime.relieveMemoryPressure(.critical, census: census([1, 6, 7, 8, 9, 10]))
    XCTAssertEqual(critical.freed, [light.id, sharing.id])
    for tab in [visible, typed, audio] { XCTAssertNotNil(runtime.browser(for: tab), "kept: \(tab.url!)") }
  }

  // MARK: Task Manager

  /// Task Manager's list: each loaded page with every renderer it uses (its main one first), a page with none listed
  /// unmeasured, Dew's own processes a row each, heaviest first; a freed page isn't in it.
  ///
  /// End process ends only what it was listed for, checked again as it runs: a page's main renderer once the page has
  /// said which it is (never a guess, which could be an embedded frame's), an extension's process; never Dew, its GPU,
  /// its services or a spare renderer; not a process that started again under the same pid, nor a page's old renderer
  /// after it moved to another. The pages in it hear what they hear for a stuck renderer Dew ended: no crash.
  func testTaskManagerListsPagesAndDewsProcessesAndEndsOnlyWhatItListed() async {
    var crashes = 0
    runtime.onPageCrash = { _ in crashes += 1 }
    let shown = openTab("https://shown.test/"), heavy = openTab("https://heavy.test/"), sharing = openTab("https://heavy.test/two")
    let freed = openTab("https://freed.test/"), framed = openTab("https://framed.test/"), outside = openTab("https://outside.test/")
    mock(shown).simulatedRendererPIDs = [10]
    mock(heavy).simulatedRendererPIDs = [11, 12]  // its own and an iframe's
    mock(sharing).simulatedRendererPIDs = [11]    // a page of the same site in the same renderer
    mock(freed).simulatedRendererPIDs = [13]
    mock(framed).simulatedRendererPIDs = [12, 15]  // hasn't said its main renderer: 12 is heavy's iframe's
    mock(framed).mainRendererPIDKnown = false
    mock(outside).simulatedRendererPIDs = []      // its processes aren't Dew's (WebKit's)
    runtime.setVisibleTabs([shown])
    XCTAssertTrue(runtime.freeHiddenPage(freed))
    func process(_ pid: Int32, _ type: String, _ mb: UInt64, service: String = "", ext: Bool = false, started: UInt64? = nil) -> ProcessCensus.Process {
      var p = ProcessCensus.Process(pid: pid, type: type, footprintBytes: mb << 20)
      p.service = service
      p.isExtension = ext
      p.startTime = started ?? UInt64(pid) * 1_000
      return p
    }
    final class Census: @unchecked Sendable { var now = ProcessCensus(processes: []) }
    let census = Census()
    census.now = ProcessCensus(processes: [
      process(99_999, "", 400), process(1_000, "gpu-process", 150), process(1_001, "utility", 30, service: "network.mojom.NetworkService"),
      process(10, "renderer", 100), process(11, "renderer", 300), process(12, "renderer", 50), process(13, "renderer", 5),
      process(15, "renderer", 7), process(20, "renderer", 80, ext: true), process(30, "renderer", 20),
    ])
    let manager = TaskManager(runtime: runtime, library: library) { nil }
    manager.census = { census.now }
    manager.root = 99_999
    let list = await manager.list()

    XCTAssertEqual(list.rows.map(\.id), ["process:99999", "page:\(heavy.id)", "page:\(sharing.id)", "process:1000", "page:\(shown.id)",
                                         "process:20", "page:\(framed.id)", "process:1001", "process:30", "process:13", "page:\(outside.id)"],
                   "heaviest first; the freed page's renderer, still going, is no page's now; the unmeasured page last")
    XCTAssertEqual(list.row("page:\(heavy.id)")?.pids, [11, 12])
    XCTAssertEqual(list.row("page:\(heavy.id)")?.memoryBytes, 350 << 20)
    XCTAssertEqual(list.row("page:\(heavy.id)")?.sharesProcessWith, 1)
    XCTAssertEqual(list.row("page:\(shown.id)")?.isShown, true)
    XCTAssertEqual(list.row("page:\(sharing.id)")?.isShown, false)
    XCTAssertEqual(list.row("page:\(framed.id)")?.pids, [12, 15])
    XCTAssertNil(list.row("page:\(framed.id)")?.endTarget, "its main renderer unknown: nothing to end, not its iframe's renderer")
    XCTAssertEqual(list.row("page:\(outside.id)")?.measured, false)
    XCTAssertNil(list.row("page:\(outside.id)")?.endTarget)
    XCTAssertTrue(list.row("page:\(outside.id)")?.canUnload == true, "still unloadable")
    XCTAssertEqual(list.rows.filter { $0.kind != .page }.map(\.label),
                   ["Dew", "GPU", "Extension", "Utility: Network", "Spare page process", "Spare page process"])
    for id in ["process:99999", "process:1000", "process:1001", "process:30", "process:13"] {
      XCTAssertNil(list.row(id)?.endTarget, "\(id): Dew's own, never ended")
    }
    XCTAssertEqual(list.memoryBytes, 1_142 << 20, "each process once")
    XCTAssertNil(list.cpu, "no rate before a second list")

    // Ends only what's still as listed.
    engine.endableProcesses = [20]
    guard let heavyEnd = list.row("page:\(heavy.id)")?.endTarget, let extensionEnd = list.row("process:20")?.endTarget,
          let shownEnd = list.row("page:\(shown.id)")?.endTarget else { return XCTFail("end targets") }
    // The shown page's renderer started again under the same pid: another process.
    census.now.processes[3].startTime += 1
    var ended = await manager.end([shownEnd])
    XCTAssertEqual(ended, [], "a pid used again isn't the process listed")
    ended = await manager.end([heavyEnd, extensionEnd])
    XCTAssertEqual(ended.map(\.pid), [11, 20])
    XCTAssertEqual(engine.endedRendererProcesses, [11, 20])
    XCTAssertEqual(crashes, 0, "the person ended it: no page crash counted")
    for tab in [heavy, sharing] { XCTAssertNil(tab.liveState.trouble, "no crash card") }
    XCTAssertEqual(mock(heavy).reloadCount + mock(sharing).reloadCount, 0, "hidden: they load again when shown")
    runtime.setVisibleTabs([heavy])
    XCTAssertEqual(mock(heavy).reloadCount, 1)

    // A page that moved to another renderer since the list: its old one isn't its any more.
    let shownNow = await manager.list().row("page:\(shown.id)")?.endTarget
    mock(shown).simulatedRendererPIDs = [16]
    guard let shownNow else { return XCTFail("the shown page's end target") }
    ended = await manager.end([shownNow])
    XCTAssertEqual(ended, [], "the page's renderer isn't that one now")
    XCTAssertEqual(engine.endedRendererProcesses, [11, 20])

    // A page that joined a process since a card named what's in it (here a frame of the extension's in a page): left alone.
    mock(outside).simulatedRendererPIDs = [20]
    ended = await manager.end([extensionEnd], onlyHolding: [20: []])
    XCTAssertEqual(ended, [], "a page the card didn't name is in it now")
    ended = await manager.end([extensionEnd], onlyHolding: [20: [outside.id]])
    XCTAssertEqual(ended.map(\.pid), [20], "only the pages named in it")

    // A favorite open in another window, whose workspace is private: private here too, whichever window is in front.
    XCTAssertTrue(actions.makeFavorite(shown))
    XCTAssertFalse(manager.isOffLimits(shown), "a favorite open in no private workspace")
    manager.favoriteShownPrivately = { $0 === shown }
    let favorite = await manager.list().row("page:\(shown.id)")
    XCTAssertEqual(favorite?.isPrivate, true)
    XCTAssertTrue(manager.isOffLimits(shown))

    // A page the caller may not act on now (made private since): the process it's in is left alone, asked just before.
    ended = await manager.end([extensionEnd], onlyHolding: [20: [outside.id]], refusing: { $0 === outside })
    XCTAssertEqual(ended, [], "a page in it the caller may not act on now")
    // A page in no list (a link's mini-window) is listed, not unloaded from here, and counts as a page in its process.
    let mini = BrowserTab(url: URL(string: "https://mini.test/")!, title: "Mini")
    let miniHandle = engine.createBrowser(BrowserConfig(initialURL: URL(string: "https://mini.test/")!)) as! MockBrowserHandle
    runtime.attach(miniHandle, to: mini)
    miniHandle.simulatedRendererPIDs = [20]
    let listed = await manager.list().row("page:\(mini.id)")
    XCTAssertEqual(listed?.title, "Mini")
    XCTAssertEqual(listed?.canUnload, false, "its window holds it")
    ended = await manager.end([extensionEnd], onlyHolding: [20: [outside.id]])
    XCTAssertEqual(ended, [], "the mini-window's page wasn't seen in it")
  }

  /// Extension processes are named as the engine says (Chrome's ProcessMap), each with the profile whose copy it is:
  /// built-in extensions too, a workspace with its own sign-ins' copies as theirs, and no page is ever asked. One the
  /// engine has no name for, and every one on an engine that can't tell, stays a plain extension process. End process on
  /// a copy loads it again in its own profile when Chromium stopped it, through the engine.
  func testTaskManagerNamesExtensionProcessesAsTheEngineSays() async {
    let extensions = engine.mockExtensions
    let work = ProfileKind.isolated(id: "work")
    extensions.processes = [
      ExtensionProcess(clientID: 9, pid: 20, extensionID: "reader", name: "Reader"),
      ExtensionProcess(clientID: 12, pid: 21, extensionID: "reader", name: "Reader", profile: work),
      ExtensionProcess(clientID: 13, pid: 22, extensionID: "gemini", name: "Gemini in Chrome", isComponent: true),
      ExtensionProcess(clientID: 14, pid: 23, extensionID: "gone", name: ""),
      ExtensionProcess(clientID: 99, pid: 99, extensionID: "ended", name: "Ended"),
    ]
    func renderer(_ pid: Int32, client: Int) -> ProcessCensus.Process {
      var p = ProcessCensus.Process(pid: pid, type: "renderer", footprintBytes: 10 << 20)
      p.isExtension = true
      p.clientID = client
      p.startTime = UInt64(pid)
      return p
    }
    let census = ProcessCensus(processes: [renderer(20, client: 9), renderer(21, client: 12), renderer(22, client: 13),
                                           renderer(23, client: 14)])
    let manager = TaskManager(runtime: runtime, library: library) { extensions }
    manager.census = { census }
    var list = await manager.list()
    XCTAssertEqual(list.row("extension:reader:20")?.extensionProfile, .shared)
    XCTAssertEqual(list.row("extension:reader:21")?.label, "Extension: Reader", "the workspace profile's copy is named")
    XCTAssertEqual(list.row("extension:reader:21")?.extensionProfile, work)
    XCTAssertEqual(list.row("extension:gemini:22")?.label, "Extension: Gemini in Chrome", "a built-in one is named")
    XCTAssertEqual(list.row("process:23")?.label, "Extension", "no name from the engine: not guessed")
    XCTAssertNil(list.rows.first { $0.extensionID == "ended" }, "a process gone isn't listed")
    XCTAssertEqual(extensions.managementPageScripts, [], "no extensions page asked")

    // End process on the workspace's copy: Chromium stopped it, so it's loaded again there; the shared copy, still
    // running, isn't touched.
    engine.endableProcesses = [21]
    manager.restartDelays = [.zero]
    extensions.stopped = [work: ["reader"]]
    guard let target = list.row("extension:reader:21")?.endTarget else { return XCTFail("the copy's end target") }
    let ended = await manager.end([target])
    XCTAssertEqual(ended.map(\.pid), [21])
    for _ in 0..<1_000 where extensions.reloads.isEmpty { await Task.yield() }
    XCTAssertEqual(extensions.reloads.map(\.id), ["reader"])
    XCTAssertEqual(extensions.reloads.map(\.profile), [work], "in its own profile")

    // An engine that can't tell: every extension process is listed, none named.
    extensions.processes = nil
    list = await manager.list()
    XCTAssertEqual(list.rows.filter { $0.kind == .extensionProcess }.map(\.label), Array(repeating: "Extension", count: 4))
  }

  /// Task Manager's Unload: a hidden page as Dew's own unloading frees one, a shown main page with its side page beside it
  /// (as the page menu's Free does, and named for a card first), never a page already asleep.
  func testTaskManagerUnloadsWhatItSaysAndLeavesAPageAlreadyAsleep() {
    let main = openTab("https://main.test/"), hidden = openTab("https://hidden.test/"), side = openTab("https://side.test/")
    side.displayInSideView = true
    side.attachedToID = main.id
    ws.primaryTab = main
    ws.secondaryTab = side
    runtime.setVisibleTabs([main, side])
    let manager = TaskManager(runtime: runtime, library: library) { nil }
    XCTAssertEqual(manager.unloadPlan([hidden]).map(\.id), [hidden.id])
    XCTAssertEqual(Set(manager.unloadPlan([main]).map(\.id)), [main.id, side.id], "the side page goes with its main page")
    XCTAssertEqual(manager.unload([hidden], actions: actions).map(\.id), [hidden.id])
    XCTAssertNil(runtime.browser(for: hidden), "freed")
    XCTAssertEqual(manager.unloadPlan([hidden]), [], "asleep: nothing more to unload")
    // A card that named the main page alone (its side page attached since): the side page stays loaded.
    XCTAssertEqual(manager.unload([main], actions: actions, within: [main]).map(\.id), [main.id])
    XCTAssertEqual(effects.unloaded.map(\.id), [main.id], "only what the card named")

    // A side page asleep in place keeps its history: its main page's Unload leaves it so.
    let main2 = openTab("https://main2.test/"), side2 = openTab("https://side2.test/")
    side2.displayInSideView = true
    side2.attachedToID = main2.id
    ws.primaryTab = main2
    ws.secondaryTab = side2
    engine.canDiscardPages = true
    runtime.setVisibleTabs([main2])
    XCTAssertTrue(runtime.discard(side2))
    XCTAssertEqual(manager.unloadPlan([main2]).map(\.id), [main2.id])
    XCTAssertEqual(manager.unload([main2], actions: actions).map(\.id), [main2.id])
    XCTAssertEqual(effects.unloaded.map(\.id), [main.id, main2.id], "the side page asleep in place isn't unloaded")
    XCTAssertTrue(side2.liveState.isDiscarded)
  }

  func testMemoryPressureLeavesPagesHiddenMomentsAgoUnlessCritical() async {
    let shown = openTab("https://shown.test/")
    let left = openTab("https://left.test/")
    mock(left).simulatedRendererPIDs = [2]
    runtime.setVisibleTabs([shown])
    runtime.closedWindowReleaseSpacing = .zero
    let warning = await runtime.relieveMemoryPressure(.warning, census: census([1, 2]))
    XCTAssertTrue(warning.freed.isEmpty, "hidden for less than a minute")
    let critical = await runtime.relieveMemoryPressure(.critical, census: census([1, 2]))
    XCTAssertEqual(critical.freed, [left.id])
  }

  /// The flight recorder's renderer labels: which renderers a page uses is remembered between lookups, whether it's
  /// really on screen is as of each sample, and a freed page's renderer is no longer its. (A frame too busy to answer is
  /// the engine's: it counts that frame with its last answer.)
  func testRendererLabelsSayWhetherThePageIsOnScreenNow() async {
    engine.canDiscardPages = true
    let shown = openTab("https://shown.test/")
    let busy = openTab("https://busy.test/")
    mock(shown).simulatedRendererPIDs = [1]
    mock(busy).simulatedRendererPIDs = [2]
    runtime.setVisibleTabs([shown])
    var labels = await runtime.rendererLabels(refresh: true)
    XCTAssertEqual(labels[1], .init(site: "shown.test", shown: true))
    XCTAssertEqual(labels[2], .init(site: "busy.test", shown: false))

    runtime.setVisibleTabs([busy])
    labels = await runtime.rendererLabels(refresh: false)
    XCTAssertEqual(labels[2]?.shown, true, "shown as of this sample, without asking again")
    XCTAssertEqual(labels[1]?.shown, false)
    runtime.isOnScreen = { _ in false }  // its window minimized, covered or on another desktop, or Dew hidden
    labels = await runtime.rendererLabels(refresh: false)
    XCTAssertEqual(labels[2]?.shown, false, "shown in its window isn't on screen")
    runtime.isOnScreen = { _ in true }

    // What keeps the busiest renderer's pages loaded.
    runtime.setVisibleTabs([shown])
    XCTAssertEqual(runtime.rendererKeep(1), .init(favorite: false, keepLoaded: false, reasons: []), "shown: nothing to keep it")
    XCTAssertEqual(runtime.rendererKeep(2)?.reasons, ["waiting"], "hidden, one of the 10 most recent, left just now")
    busy.keepLoaded = true
    XCTAssertEqual(runtime.rendererKeep(2), .init(favorite: false, keepLoaded: true, reasons: ["keep-loaded"]))
    XCTAssertNil(runtime.rendererKeep(9), "no page of Dew's uses it")
    busy.keepLoaded = false
    let later = Date().addingTimeInterval(runtime.preferences.pageUnloadDelay.seconds + 60)
    XCTAssertEqual(runtime.rendererKeep(2, now: later)?.reasons, ["due"], "past Unload after: the pass would free it")
    runtime.preferences.enableAutomaticPageSuspension = false
    XCTAssertEqual(runtime.rendererKeep(2, now: later)?.reasons, ["unloading-off"], "no pass runs: neither due nor waiting")
    runtime.preferences.enableAutomaticPageSuspension = true

    XCTAssertTrue(runtime.discard(busy))
    labels = await runtime.rendererLabels(refresh: false)
    XCTAssertNil(labels[2], "a freed page's renderer isn't its any more")
    XCTAssertNil(runtime.rendererKeep(2))
  }

  /// "Keep loaded" holds through macOS's warning while an ordinary hidden page goes; its critical frees it too (the mark
  /// stays for when it's next shown), but not a kept page that's typed into.
  func testMemoryPressureFreesAKeptLoadedPageOnlyWhenCritical() async {
    engine.canDiscardPages = true
    let shown = openTab("https://shown.test/")
    let kept = openTab("https://kept.test/")
    let keptTyped = openTab("https://kept-form.test/")
    let plain = openTab("https://plain.test/")
    kept.keepLoaded = true
    keptTyped.keepLoaded = true
    mock(keptTyped).simulateEditableFocus(true)
    mock(keptTyped).simulateUserEdit()
    for (pid, tab) in zip(Int32(1)..., [shown, kept, keptTyped, plain]) { mock(tab).simulatedRendererPIDs = [pid] }
    // The kept pages hold the most: they'd go first if they could.
    let pressure = ProcessCensus(processes: [.init(pid: 99_999, type: "", footprintBytes: 500 << 20),
                                             .init(pid: 1, type: "renderer", footprintBytes: 100 << 20),
                                             .init(pid: 2, type: "renderer", footprintBytes: 900 << 20),
                                             .init(pid: 3, type: "renderer", footprintBytes: 800 << 20),
                                             .init(pid: 4, type: "renderer", footprintBytes: 100 << 20)])
    runtime.setVisibleTabs([shown])
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .zero
    let warning = await runtime.relieveMemoryPressure(.warning, census: pressure)
    XCTAssertEqual(warning.freed, [plain.id], "warning: the ordinary page goes, the kept ones stay")
    let critical = await runtime.relieveMemoryPressure(.critical, census: pressure)
    XCTAssertEqual(critical.freed, [kept.id], "critical: the kept page goes, the typed-into one stays")
    XCTAssertTrue(kept.liveState.isDiscarded)
    XCTAssertTrue(kept.keepLoaded, "the mark stays for when it's next shown")
    XCTAssertFalse(keptTyped.liveState.isDiscarded)
  }

  func testABudgetPassLeavesPagesWithNoRendererOfTheirOwn() async {
    // The browser and shared processes alone are over the budget: freeing pages that share their renderer gives nothing.
    let shown = openTab("https://shown.test/")
    let sharing = openTab("https://sharing.test/")
    mock(shown).simulatedRendererPIDs = [1]
    mock(sharing).simulatedRendererPIDs = [1]
    runtime.setVisibleTabs([shown])
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .zero
    let pass = await runtime.relieveMemoryPressure(.budget, census: census([1], mainMB: 2_000), budget: 1_000 << 20)
    XCTAssertTrue(pass.freed.isEmpty)
    XCTAssertNotNil(runtime.browser(for: sharing))
    let warning = await runtime.relieveMemoryPressure(.warning, census: census([1], mainMB: 2_000), budget: 1_000 << 20)
    XCTAssertEqual(warning.freed, [sharing.id], "macOS's warning frees it")
  }

  func testCriticalPressureDuringAPassRunsOnceThatPassEnds() async {
    let shown = openTab("https://shown.test/")
    let pages = (0..<4).map { openTab("https://p\($0).test/") }
    for (i, page) in pages.enumerated() { mock(page).simulatedRendererPIDs = [Int32(10 + i)] }
    mock(shown).simulatedRendererPIDs = [1]
    runtime.setVisibleTabs([shown])
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .milliseconds(50)
    // A budget pass that frees two pages (1,000 MB over a 950 MB budget, each page 100 MB of its own); macOS says
    // critical meanwhile. The pass after it takes this census, not the test process's.
    let snapshot = census([1, 10, 11, 12, 13])
    runtime.pressureCensus = { snapshot }
    let budget = Task { await self.runtime.relieveMemoryPressure(.budget, census: snapshot, budget: 950 << 20) }
    let started = await pollUntil(timeout: 5) { self.runtime.isRelievingPressure }
    XCTAssertTrue(started, "the budget pass started")
    let dropped = await runtime.relieveMemoryPressure(.critical, census: snapshot)
    XCTAssertTrue(dropped.freed.isEmpty, "a pass is running")
    _ = await budget.value
    // Its census is taken at utility priority: usually a fraction of a second, over 5 s on a very busy Mac.
    let ranAfter = await pollUntil(timeout: 30) { self.runtime.pressurePassesFinished >= 2 }
    XCTAssertTrue(ranAfter, "a second pass ran")
    XCTAssertTrue(pages.allSatisfy { runtime.browser(for: $0) == nil }, "critical ran after it")
    XCTAssertNotNil(runtime.browser(for: shown))
  }

  func testAPressurePassChecksEachPageAgainBeforeFreeingIt() async {
    let shown = openTab("https://shown.test/")
    let first = openTab("https://first.test/")
    let second = openTab("https://second.test/")
    mock(first).simulatedRendererPIDs = [2, 3]
    mock(second).simulatedRendererPIDs = [4]
    runtime.setVisibleTabs([shown])
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .milliseconds(100)
    // The pass holds in its spacing after the first page it frees (on a clock only the test moves), so the test acts
    // there without a wall-clock wait.
    let (paused, pausing) = AsyncStream.makeStream(of: Void.self)
    let time = VirtualTime()
    runtime.pressureReleaseSleep = { duration in
      pausing.yield()
      await time.sleep(duration)
    }
    let pass = Task { await self.runtime.relieveMemoryPressure(.warning, census: self.census([2, 3, 4])) }
    // A pass that never frees a page ends the wait: the checks below fail rather than hang.
    Task { _ = await pass.value; pausing.finish() }
    for await _ in paused { break }
    // While the first page closes, the second is shown, then hidden again moments later.
    runtime.setVisibleTabs([second])
    runtime.pressureMinimumHidden = 60
    runtime.setVisibleTabs([shown])
    time.finish()  // the pass goes on, and any later spacing runs out by itself
    let result = await pass.value
    XCTAssertEqual(result.freed, [first.id])
    XCTAssertNotNil(runtime.browser(for: second), "hidden moments ago when its turn came")
  }

  func testPressureReliefExcessAndOrder() {
    let gb: UInt64 = 1 << 30
    XCTAssertEqual(PressureRelief.excess(at: .budget, footprint: 5 * gb, budget: 6 * gb), 0, "under the budget")
    XCTAssertEqual(PressureRelief.excess(at: .budget, footprint: 7 * gb, budget: 6 * gb), 7 * gb - PressureRelief.targetBytes(budget: 6 * gb))
    XCTAssertEqual(PressureRelief.excess(at: .warning, footprint: 1 * gb, budget: 6 * gb), PressureRelief.warningMinimumBytes)
    XCTAssertNil(PressureRelief.excess(at: .critical, footprint: 1 * gb, budget: 6 * gb))
    let old = Date(timeIntervalSince1970: 1), new = Date()
    let a = PressureRelief.Page(id: UUID(), reclaimableBytes: 0, ownRenderers: 0, lastAccessed: old)
    let b = PressureRelief.Page(id: UUID(), reclaimableBytes: 300, ownRenderers: 3, lastAccessed: new)
    let c = PressureRelief.Page(id: UUID(), reclaimableBytes: 0, ownRenderers: 0, lastAccessed: new)
    XCTAssertEqual(PressureRelief.pagesToFree([c, a, b], excessBytes: nil), [b.id, a.id, c.id])
    XCTAssertEqual(PressureRelief.pagesToFree([c, a, b], excessBytes: 200), [b.id])
  }

  /// A Mac with 8 GB or less: a 2.1 GB budget (passes free down to 1.78 GB) checked first 25 s after launch; above, a
  /// third of its memory at 75 s. `DEW_MEMORY_BUDGET_MIB` / `DEW_MEMORY_FIRST_CHECK_S` set either for an A/B run.
  func testPressureBudgetAndFirstCheckFollowTheMacsMemory() {
    let gb: UInt64 = 1 << 30, mb: UInt64 = 1 << 20
    let rows: [(memory: UInt64, budget: UInt64, firstCheck: TimeInterval)] = [
      (4 * gb, 2_150 * mb, 25),
      (8 * gb, 2_150 * mb, 25),
      (16 * gb, 16 * gb / 3, 75),
      (24 * gb, 8 * gb, 75),
    ]
    for row in rows {
      XCTAssertEqual(PressureRelief.budget(forMemory: row.memory), row.budget, "\(row.memory / gb) GB")
      XCTAssertEqual(PressureRelief.firstCheckDelay(forMemory: row.memory), row.firstCheck, "\(row.memory / gb) GB")
    }
    XCTAssertEqual(PressureRelief.targetBytes(budget: 2_150 * mb) / mb, 1_827, "8 GB: down to 1.78 GB")
    XCTAssertEqual(PressureRelief.budget(forMemory: 8 * gb, overrideMiB: "2731"), 2_731 * mb, "8 GB's old third, for an A/B run")
    XCTAssertEqual(PressureRelief.budget(forMemory: 24 * gb, overrideMiB: "2150"), 2_150 * mb)
    XCTAssertEqual(PressureRelief.budget(forMemory: 8 * gb, overrideMiB: "256"), 256 * mb, "lowest accepted")
    XCTAssertEqual(PressureRelief.budget(forMemory: 8 * gb, overrideMiB: "32768"), 32 * gb, "highest accepted")
    XCTAssertEqual(PressureRelief.firstCheckDelay(forMemory: 8 * gb, overrideSeconds: "1"), 1, "lowest accepted")
    XCTAssertEqual(PressureRelief.firstCheckDelay(forMemory: 8 * gb, overrideSeconds: "3600"), 3_600, "highest accepted")
    XCTAssertEqual(PressureRelief.firstCheckDelay(forMemory: 8 * gb, overrideSeconds: "75"), 75)
    let overflow = "99999999999999999999999"
    for bad in ["", "0", "-1", "2.5", "lots", "255", "32769", overflow] {
      XCTAssertEqual(PressureRelief.budget(forMemory: 8 * gb, overrideMiB: bad), 2_150 * mb, "ignored: \(bad)")
    }
    for bad in ["", "0", "-1", "2.5", "lots", "3601", overflow] {
      XCTAssertEqual(PressureRelief.firstCheckDelay(forMemory: 8 * gb, overrideSeconds: bad), 25, "ignored: \(bad)")
    }
  }

  /// A pass gives back idle engine memory first, the Lazy Search spare and a page loaded ahead (neither one the person
  /// looked at), and frees a hidden page they left only when that wasn't enough.
  func testAPressurePassFreesIdleEngineMemoryBeforeAPageThePersonLeft() async throws {
    let saved = TabRuntime.allowMockSpareForTesting
    TabRuntime.allowMockSpareForTesting = true
    defer { TabRuntime.allowMockSpareForTesting = saved }
    let (a, b, left, ahead) = try await pageLoadedAheadAndPageLeft()
    runtime.preloadInSpareBrowser(url: URL(string: "https://guess.test/")!, for: ws.profileKind(forPage: UUID()),
                                  preferredSize: CGSize(width: 1200, height: 800))
    let spare = try XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
    spare.simulatedRendererPIDs = [2, 4]   // b's renderer too: given back once both have closed

    // 900 MB over an 850 MB budget: ~178 MB to free down to 85 %; the spare and b's 200 MB are enough.
    let idleOnly = await runtime.relieveMemoryPressure(.budget, census: census([1, 2, 3, 4]), budget: 850 << 20)
    XCTAssertEqual(idleOnly.idleReclaimed, 2)
    XCTAssertEqual(idleOnly.idleBytes, 200 << 20)
    XCTAssertTrue(idleOnly.freed.isEmpty, "no page the person left reloads")
    XCTAssertTrue(spare.isClosed)
    XCTAssertNil(runtime.browser(for: b), "loaded ahead: freed")
    XCTAssertNotNil(runtime.browser(for: left))
    XCTAssertTrue(ahead.isClosed || ahead.state.isDiscarded, "its browser went")

    // Nothing idle left: macOS's warning frees the page that was left.
    let warning = await runtime.relieveMemoryPressure(.warning, census: census([1, 3]))
    XCTAssertEqual(warning.idleReclaimed, 0)
    XCTAssertEqual(warning.freed, [left.id])
    XCTAssertNotNil(runtime.browser(for: a))
  }

  /// A page loaded ahead that becomes a favorite while the pass waits on its renderers is kept as any favorite is.
  func testAPageLoadedAheadThatBecomesAFavoriteMidPassStays() async throws {
    let (_, b, left, ahead) = try await pageLoadedAheadAndPageLeft()
    final class Hold { var waiting: CheckedContinuation<Void, Never>? }
    let hold = Hold()
    let (asked, signal) = AsyncStream<Void>.makeStream()
    ahead.rendererProcessIDsGate = {
      await withCheckedContinuation { hold.waiting = $0; signal.yield() }
    }
    // 800 MB over a 700 MB budget: ~205 MB to free.
    // The stream ends with the pass, so a pass that never asks fails here instead of waiting for ever.
    let pass = Task {
      let result = await self.runtime.relieveMemoryPressure(.budget, census: self.census([1, 2, 3]), budget: 700 << 20)
      signal.finish()
      return result
    }
    var askedIterator = asked.makeAsyncIterator()
    guard await askedIterator.next() != nil, hold.waiting != nil else {
      return XCTFail("the pass never asked b's renderers")
    }
    XCTAssertTrue(actions.makeFavorite(b))
    XCTAssertTrue(b.isFavorite)
    ahead.rendererProcessIDsGate = nil
    hold.waiting?.resume()
    let result = await pass.value
    XCTAssertEqual(result.idleReclaimed, 0, "a favorite isn't idle memory")
    XCTAssertTrue(runtime.browser(for: b) === ahead, "kept, not loaded again")
    XCTAssertEqual(result.freed, [left.id], "a page the person left goes instead")
  }

  /// a shown with b loaded ahead after it (renderers 1 and 2), and a hidden page left (renderer 3), each 100 MB.
  private func pageLoadedAheadAndPageLeft() async throws -> (BrowserTab, BrowserTab, BrowserTab, MockBrowserHandle) {
    runtime.loadsPageAfterClosing = true
    runtime.pageAfterClosingDelay = .zero
    runtime.memoryIsShort = { false }
    runtime.sinceLastInput = { 60 }
    runtime.pressureMinimumHidden = 0
    runtime.closedWindowReleaseSpacing = .zero
    func settle() async { await runtime.finishPageAfterClosing() }
    let pages = ["https://a.test/", "https://b.test/", "https://left.test/"].map { Fixture.tab($0, in: ws) }
    let (a, b, left) = (pages[0], pages[1], pages[2])
    for page in pages { page.lastAccessed = Date(timeIntervalSince1970: 1) }
    actions.goToTab(a)
    runtime.ensureBrowser(for: a)
    runtime.ensureBrowser(for: left, startsHidden: true)
    runtime.setVisibleTabs([a])
    await settle()
    let ahead = try XCTUnwrap(runtime.browser(for: b) as? MockBrowserHandle, "b loads ahead")
    mock(a).simulatedRendererPIDs = [1]
    ahead.simulatedRendererPIDs = [2]
    mock(left).simulatedRendererPIDs = [3]
    return (a, b, left, ahead)
  }

  func testProfilePerPage_sharedByDefault_separatePerWorkspace_privatePerPage() async {
    let a = openTab("https://a.com"), b = openTab("https://b.com")
    XCTAssertEqual(mock(a).profile, .shared)
    XCTAssertEqual(mock(b).profile, .shared)

    let separate = actions.createWorkspace(title: "S", icon: "s", ownProfile: true, goTo: false)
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

  func testTogglingAWorkspacesOwnProfileMovesOpenPagesAtOnce() {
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

  /// Per-page profiles (labs): a loaded page set to another profile reloads in it (the one on screen at once, others
  /// when next shown), the rest of its workspace stays; a page it opens takes its profile, so the opener and the new
  /// page share one cookie jar; the switch turned off moves it back.
  func testAPageSetToItsOwnProfileMovesAloneAndPagesItOpensFollow() async throws {
    library.perPageProfiles = true
    let work = actions.createProfile(name: "Work")
    let shown = openTab("https://shown.com"), other = openTab("https://other.com")
    runtime.setVisibleTabs([shown])
    let old = mock(shown), otherBrowser = mock(other)
    actions.setPageProfile(work.id, for: [shown])
    XCTAssertEqual(runtime.pageProfilesDidChange([shown, other]).map(\.id), [shown.id])
    XCTAssertTrue(old.isClosed)
    XCTAssertEqual(mock(shown).profile, .isolated(id: work.id.uuidString), "on screen: reloads in its profile at once")
    XCTAssertEqual(mock(shown).loadedURLs.last?.host(), "shown.com")
    XCTAssertTrue(runtime.browser(for: other) === otherBrowser, "the other page keeps its browser")
    XCTAssertEqual(runtime.pageProfilesDidChange([shown]), [], "nothing left to move")

    mock(shown).simulateWindowOpen(url: URL(string: "https://sso.com")!, disposition: .newBackgroundTab)
    await nextTurn()
    let child = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "sso.com" })
    XCTAssertEqual(child.profileID, work.id)
    XCTAssertEqual(runtime.browser(for: child)?.profile, mock(shown).profile, "the opener's cookie jar")

    library.perPageProfiles = false
    XCTAssertEqual(Set(runtime.pageProfilesDidChange([shown, child]).map(\.id)), [shown.id, child.id])
    XCTAssertEqual(mock(shown).profile, .shared, "off: back in the workspace's")

    // A Peek open from a page whose profile changes closes with its browser: none stays in the old cookie jar to be kept.
    library.perPageProfiles = true
    let source = pinnedTab("https://roadmap.test")
    mock(source).simulateWindowOpen(url: URL(string: "https://figma.test/file")!, disposition: .newForegroundTab)
    await nextTurn()
    let peek = try XCTUnwrap(runtime.popupHandle(for: source))
    actions.setPageProfile(work.id, for: [source])
    runtime.pageProfilesDidChange([source])
    XCTAssertTrue((peek as! MockBrowserHandle).isClosed)
    XCTAssertNil(runtime.popupHandle(for: source))
  }

  func testAPrivatePageIsOffTheRecordOfItsWorkspacesProfileAndMovesWithIt() {
    let work = actions.createProfile(name: "Work")
    actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
    let shown = openTab("https://shown.com")
    runtime.setVisibleTabs([shown])
    XCTAssertEqual(mock(shown).profile, .incognito(id: shown.id.uuidString), "on Personal: off the record of the shared profile")

    let before = effects.profileChanges.count
    actions.setProfile(work.id, for: ws)
    XCTAssertEqual(effects.profileChanges.count, before + 1, "a private workspace put on another profile moves its pages")
    XCTAssertEqual(runtime.workspaceProfileDidChange(ws).map(\.id), [shown.id])
    XCTAssertEqual(mock(shown).profile, .incognito(id: shown.id.uuidString, parent: work.id.uuidString),
                   "off the record of the workspace's profile, as Chrome's incognito is a profile's")
    XCTAssertEqual(runtime.workspaceProfileDidChange(ws), [], "nothing left to move")
    actions.setProfile(work.id, for: ws)
    XCTAssertEqual(effects.profileChanges.count, before + 1, "the same profile again moves nothing")
    XCTAssertFalse(ProfileKind.incognito(id: "a", parent: "w").isSameJar(as: .incognito(id: "a")))
    XCTAssertTrue(ProfileKind.incognito(id: "a", parent: "w").isSameJar(as: .incognito(id: "b", parent: "w")), "popups share their opener's")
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
    let separate = actions.createWorkspace(title: "S", icon: "s", ownProfile: true, goTo: false)
    actions.moveTab(tab, to: separate)
    XCTAssertEqual(runtime.browser(for: tab)?.profile, .shared,
                   "a moved page keeps its web view until reloaded")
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

  /// With Chromium patch 0052, an extension's tab (`chrome.tabs.create`) in a kept profile while a private workspace is
  /// current (one not allowed in Incognito, or an extension page) keeps Chrome's browser, so the extension still reaches
  /// it by its id (Dashlane's security check messages the tab it created): never a private page, it goes to the
  /// workspace on its profile used last, switched to unless opened in the background. Without the patch, as before.
  func testChromeCreatedTabInAKeptProfileLeavesAPrivateWorkspaceWithItsBrowser() throws {
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true, goTo: true)
    // An engine without Chromium patch 0052 (today's release engine): as before, a private page, its browser closed, the
    // page loading its URL in its own context. Nothing changes until the engine can open an allowed extension's tabs in
    // the private page's context.
    engine.extensionsSeePrivatePages = false
    let old = engine.simulateUnparentedBrowser(url: URL(string: "https://ext0.example")!, profile: .shared)
    let oldPage = try XCTUnwrap(priv.tabs.first { $0.url?.host() == "ext0.example" })
    XCTAssertFalse(ws.tabs.contains { $0.url?.host() == "ext0.example" })
    XCTAssertTrue(oldPage.isPrivatePage)
    XCTAssertNil(runtime.browser(for: oldPage))
    XCTAssertTrue(old.isClosed)
    XCTAssertEqual(runtime.ensureBrowser(for: oldPage)?.profile, .incognito(id: oldPage.id.uuidString))
    XCTAssertTrue(library.currentWorkspace === priv)

    // With the patch: the new way.
    engine.extensionsSeePrivatePages = true
    let ext = engine.simulateUnparentedBrowser(url: URL(string: "https://ext.example")!, profile: .shared)
    XCTAssertFalse(priv.tabs.contains { $0.url?.host() == "ext.example" }, "never a private page")
    let page = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "ext.example" })
    XCTAssertTrue(runtime.browser(for: page) === ext, "Chrome's browser is kept: the extension's tab id stays valid")
    XCTAssertTrue(engine.browsers[ext.id] === ext)
    XCTAssertTrue(library.currentWorkspace === ws, "switched to")
    XCTAssertTrue(ws.primaryTab === page)

    // Its popup window over a private page (a password manager's "Open vault" window from its toolbar popup there): not
    // shown over the private page in its kept profile, but a page like its tabs, with its browser, in the normal
    // workspace, switched to.
    actions.goToWorkspace(priv)
    let privatePageInFront = try XCTUnwrap(actions.createTab(in: priv, url: URL(string: "https://p.com")!, switchToTab: true))
    host.focusedWindowPage = privatePageInFront
    let popupsBefore = host.popups.count
    let window = engine.simulateUnparentedBrowser(url: URL(string: "chrome-extension://pm/vault.html")!, profile: .shared, disposition: .newPopup)
    XCTAssertEqual(host.popups.count, popupsBefore, "not over the private page")
    XCTAssertFalse(priv.tabs.contains { $0.url?.scheme == "chrome-extension" })
    let vault = try XCTUnwrap(ws.tabs.first { $0.url?.scheme == "chrome-extension" })
    XCTAssertTrue(runtime.browser(for: vault) === window)
    XCTAssertTrue(library.currentWorkspace === ws)
    host.focusedWindowPage = nil

    // In the background: there too, the private workspace stays current.
    actions.goToWorkspace(priv)
    let behind = engine.simulateUnparentedBrowser(url: URL(string: "https://ext2.example")!, profile: .shared, disposition: .newBackgroundTab)
    let back = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "ext2.example" })
    XCTAssertTrue(runtime.browser(for: back) === behind)
    XCTAssertTrue(library.currentWorkspace === priv)

    // A separate profile's extension: its own workspace, not the current private one.
    let separate = actions.createWorkspace(title: "S", icon: "s", ownProfile: true, goTo: false)
    let isolated = engine.simulateUnparentedBrowser(url: URL(string: "https://ext3.example")!, profile: .isolated(id: separate.id.uuidString))
    let own = try XCTUnwrap(separate.tabs.first { $0.url?.host() == "ext3.example" })
    XCTAssertTrue(runtime.browser(for: own) === isolated)
    XCTAssertTrue(library.currentWorkspace === separate)

    // A separate profile no normal workspace is on (its workspace deleted): the one case left that lands in the private
    // workspace, where a private page never keeps a browser that isn't off the record (`adopt`): it's closed and the page
    // loads its URL in its own context.
    let gone = actions.createWorkspace(title: "G", icon: "g", ownProfile: true, goTo: false)
    let goneProfile = ProfileKind.isolated(id: gone.id.uuidString)
    actions.deleteWorkspace(gone, undoable: false)
    actions.goToWorkspace(priv)
    let orphan = engine.simulateUnparentedBrowser(url: URL(string: "https://ext6.example")!, profile: goneProfile)
    let privatePage = try XCTUnwrap(priv.tabs.first { $0.url?.host() == "ext6.example" })
    XCTAssertTrue(privatePage.isPrivatePage)
    XCTAssertNil(runtime.browser(for: privatePage), "the kept profile's browser isn't kept by a private page")
    XCTAssertTrue(orphan.isClosed)
    XCTAssertNil(engine.browsers[orphan.id], "it's closed")
    XCTAssertEqual(runtime.ensureBrowser(for: privatePage)?.profile, .incognito(id: privatePage.id.uuidString))

    // No normal workspace on the shared profile: where pages without a home go.
    actions.goToWorkspace(priv)
    ws.profileID = UUID()
    let homeless = engine.simulateUnparentedBrowser(url: URL(string: "https://ext4.example")!, profile: .shared)
    let loose = try XCTUnwrap(library.allTabs.first { $0.url?.host() == "ext4.example" })
    XCTAssertTrue(runtime.browser(for: loose) === homeless)
    XCTAssertEqual(loose.workspace?.isPrivate, false)

    // In a normal workspace it's kept there, as before.
    ws.profileID = nil
    actions.goToWorkspace(ws)
    engine.simulateUnparentedBrowser(url: URL(string: "https://ext5.example")!, profile: .shared)
    let normal = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "ext5.example" })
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

  // The quit (AppDelegate sets `quitting` unless DEW_QUIT_FOCUS_OLD=1): a page Chromium brings forward as it closes it
  // (Picture in Picture's "back to tab", window.focus) doesn't switch the current workspace the session saves last.
  func testWhileQuittingAPageAskingToComeForwardDoesNotSwitchTheWorkspace() throws {
    let shown = openTab("https://shown.test/")
    let other = Workspace(title: "A")
    library.addToWorkspaces(other)
    let page = actions.createTab(in: other, url: URL(string: "https://pip.test")!)!
    runtime.ensureBrowser(for: page)
    let handle = try XCTUnwrap(runtime.browser(for: page) as? MockBrowserHandle)
    XCTAssertTrue(library.currentWorkspace === ws)

    runtime.quitting = true
    for reason in [ActivationReason.pictureInPictureReturn, .pageFocus] {
      handle.delegate?.browser(handle, requestsActivation: reason)
      XCTAssertTrue(library.currentWorkspace === ws, "\(reason) during the quit keeps the workspace")
      XCTAssertTrue(ws.primaryTab === shown)
    }

    // Not quitting (as with DEW_QUIT_FOCUS_OLD=1): the same request goes to that page and its workspace.
    runtime.quitting = false
    handle.delegate?.browser(handle, requestsActivation: .pictureInPictureReturn)
    XCTAssertTrue(library.currentWorkspace === other)
    XCTAssertTrue(other.primaryTab === page)
  }

  // A page's own `window.focus()` (or an extension's `tabs.update`) with its workspace in another window: it's that
  // workspace's page there, and the active window's workspace stays (that window isn't brought forward). Back to tab
  // from its floating video still goes there.
  func testAPageAskingToBeShownInAnotherWindowStaysThere() throws {
    let shown = openTab("https://shown.test/")
    let other = Workspace(title: "B")
    library.addToWorkspaces(other)
    let first = actions.createTab(in: other, url: URL(string: "https://first.test")!, switchToTab: false)!
    let page = actions.createTab(in: other, url: URL(string: "https://asks.test")!, switchToTab: false)!
    actions.setPrimary(first, in: other)
    library.currentWorkspace = ws
    library.otherWindowsWorkspaces = [other]
    runtime.ensureBrowser(for: page)
    let handle = try XCTUnwrap(runtime.browser(for: page) as? MockBrowserHandle)

    handle.delegate?.browser(handle, requestsActivation: .pageFocus)
    XCTAssertTrue(library.currentWorkspace === ws, "the active window keeps its workspace")
    XCTAssertTrue(ws.primaryTab === shown)
    XCTAssertTrue(other.primaryTab === page, "shown in its own window")

    handle.delegate?.browser(handle, requestsActivation: .pictureInPictureReturn)
    XCTAssertTrue(library.currentWorkspace === other, "back to tab goes to its window")
  }

  // A click on a site's notification: the one page of that site that then asks to come forward (from the notification's
  // click handler or the site's worker) comes forward with its window and Dew, once, as in Chrome. Any other request to
  // come forward only switches to the page.
  func testAPageComingForwardAfterItsSitesNotificationClickBringsItsWindowForwardOnce() throws {
    var now: TimeInterval = 50
    let clicks = SiteNotificationClicks(now: { now })
    runtime.notificationClicks = clicks
    _ = openTab("https://shown.test/")
    let other = Workspace(title: "A")
    library.addToWorkspaces(other)
    let mail = actions.createTab(in: other, url: URL(string: "https://mail.example.com/inbox")!)!
    let news = actions.createTab(in: other, url: URL(string: "https://news.example.com/")!)!
    runtime.ensureBrowser(for: mail)
    runtime.ensureBrowser(for: news)
    func ask(_ tab: BrowserTab, _ reason: ActivationReason) {
      let handle = mock(tab)
      handle.delegate?.browser(handle, requestsActivation: reason)
    }

    ask(mail, .pageFocus)
    XCTAssertTrue(other.primaryTab === mail, "the page shows, as before")
    XCTAssertTrue(host.broughtForward.isEmpty, "no click: a page's own focus brings no window forward")

    clicks.clicked(userInfo: ["notificationId": "n#https://mail.example.com/#1", "notificationOrigin": "https://mail.example.com/"])
    ask(news, .pageFocus)
    XCTAssertTrue(host.broughtForward.isEmpty, "another site's page")
    now += 0.2
    ask(mail, .pageFocus)
    XCTAssertEqual(host.broughtForward.map(\.id), [mail.id], "the clicked site's page")
    ask(mail, .pageFocus)
    XCTAssertEqual(host.broughtForward.count, 1, "once")

    clicks.clicked(userInfo: ["notificationId": "p#https://mail.example.com/#2", "notificationOrigin": "https://mail.example.com/"])
    now += SiteNotificationClicks.lifetime + 1
    ask(mail, .pageFocus)
    XCTAssertEqual(host.broughtForward.count, 1, "a worker's focus after the click stopped counting")

    // A WebKit page's (its notification's click, its worker's `client.focus()`) comes labeled.
    ask(news, .notificationClick)
    XCTAssertEqual(host.broughtForward.map(\.id), [mail.id, news.id])

    // A page Chrome opens for the click, nothing in Dew asking (a worker's `clients.openWindow()`, of any site): it comes
    // forward once. One a page opened, or one opened with no click counting, only shows.
    _ = engine.simulateUnparentedBrowser(url: URL(string: "https://elsewhere.example/")!, disposition: .newForegroundTab)
    XCTAssertEqual(host.broughtForward.count, 2, "no click counting")
    clicks.clicked(userInfo: ["notificationId": "p#https://mail.example.com/#3", "notificationOrigin": "https://mail.example.com/"])
    _ = engine.simulateUnparentedBrowser(url: URL(string: "https://mail.example.com/a")!, disposition: .newForegroundTab,
                                         opener: mock(news))
    XCTAssertEqual(host.broughtForward.count, 2, "a page's own pop-up")
    _ = engine.simulateUnparentedBrowser(url: URL(string: "https://app.example.net/thread")!, disposition: .newForegroundTab)
    XCTAssertEqual(host.broughtForward.last?.url?.host(), "app.example.net", "the page the worker opened")
    _ = engine.simulateUnparentedBrowser(url: URL(string: "https://app.example.net/again")!, disposition: .newForegroundTab)
    XCTAssertEqual(host.broughtForward.count, 3, "once")
  }
}
