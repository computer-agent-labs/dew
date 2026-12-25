import AppKit
import XCTest
@testable import DewCore

@MainActor
final class CommandBarPreloadPolicyTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  private func makeModel(_ request: LazySearchRequest = LazySearchRequest()) -> LazySearchModel {
    env.modals.present(.lazySearch(request))
    return LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
  }

  func testTypedKnownAndExplicitDomainsPreloadAsHTTPS() {
    let model = makeModel()
    model.searchText = "youtube.com"
    let candidate = CommandBarPreloadPolicy.candidate(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertEqual(candidate?.absoluteString, "https://youtube.com",
                   "bare typed website upgrades to HTTPS for speculative preload")

    model.searchText = "en.wikipedia.org/wiki/Swift"
    let wiki = CommandBarPreloadPolicy.candidate(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertEqual(wiki?.absoluteString, "https://en.wikipedia.org/wiki/Swift")
  }

  func testSafetyGatesBlockPrivateToggleOffSearchLocalAndMutatingURLs() {
    let model = makeModel()
    model.searchText = "youtube.com"
    XCTAssertNil(CommandBarPreloadPolicy.candidate(for: model, preloadEnabled: false, targetWorkspaceIsPrivate: false),
                 "Settings toggle off disables preloading")
    XCTAssertNil(CommandBarPreloadPolicy.candidate(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: true),
                 "private workspace disables preloading")

    let privateModel = makeModel(LazySearchRequest(isPrivate: true))
    privateModel.searchText = "youtube.com"
    XCTAssertNil(CommandBarPreloadPolicy.candidate(for: privateModel, preloadEnabled: true, targetWorkspaceIsPrivate: false),
                 "private request disables preloading")

    // Search queries must never be speculatively fetched.
    model.searchText = "best espresso grinder"
    XCTAssertNil(CommandBarPreloadPolicy.candidate(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false),
                 "search queries never preload")

    // Explicit cleartext HTTP, localhost, LAN IPs, credentials, and mutating endpoints are rejected.
    let domains: Set<String> = ["example.com", "localhost", "192.168.1.1"]
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "http://example.com")!, typedText: "http://example.com", fromHistory: false, knownDomains: domains))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://localhost:3000/app")!, typedText: "localhost:3000/app", fromHistory: false, knownDomains: domains))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://127.0.0.1:8080/")!, typedText: "127.0.0.1:8080", fromHistory: false, knownDomains: domains))
    // A typed `.test` name is a local dev server (Valet, Herd), as `.local` is a LAN device: never preloaded.
    // Typed bare (upgraded to https otherwise), and a secured one visited before.
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "http://myapp.test")!, typedText: "myapp.test", fromHistory: false, knownDomains: domains.union(["myapp.test"])))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://myapp.test/")!, typedText: "myapp.test", fromHistory: true, knownDomains: domains.union(["myapp.test"])))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://192.168.1.1/admin")!, typedText: "192.168.1.1/admin", fromHistory: false, knownDomains: domains))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://example.com/account/logout")!, typedText: "example.com/account/logout", fromHistory: true, knownDomains: domains))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://example.com/checkout")!, typedText: "example.com/checkout", fromHistory: true, knownDomains: domains))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://user:pass@example.com/")!, typedText: "example.com", fromHistory: true, knownDomains: domains))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://[::ffff:127.0.0.1]/")!, typedText: "[::ffff:127.0.0.1]", fromHistory: true, knownDomains: domains))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://100.64.1.5/")!, typedText: "100.64.1.5", fromHistory: true, knownDomains: domains))
    XCTAssertNil(CommandBarPreloadPolicy.safePreloadURL(from: URL(string: "https://example.com/auth?token=abc")!, typedText: "example.com/auth?token=abc", fromHistory: true, knownDomains: domains))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "http://example.com/")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://192.168.1.1/login")!))
    XCTAssertTrue(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!))
    // Token-boundary matching avoids false positives on words containing unsafe substrings (`buyer`, `postcode=`)
    // while still blocking unsafe query values and compound logout paths (`?task=user.logout`, `Special:UserLogout`).
    XCTAssertTrue(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://shop.example.com/buyer-guide?postcode=94107")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://shop.example.com/buy/item?code=abc")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://example.com/index.php?task=user.logout")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://example.com/index.php?task=user.log-out")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://example.com/index.php?task=user_log_out")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://example.com/?next=/account/delete")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://en.wikipedia.org/wiki/Special:UserLogout")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://app.example.com/#/logout")!))
    XCTAssertTrue(CommandBarPreloadPolicy.isSafePreloadRedirectURL(URL(string: "https://en.wikipedia.org/wiki/Swift#History")!))
  }

  func testExactMatchingAndDeliberateHTTPSUpgradeAndVerifiedRedirects() {
    let preloaded = URL(string: "https://youtube.com")!
    let redirected = URL(string: "https://www.youtube.com/")!
    let bareSearchNav = URL(string: "http://youtube.com")!

    // Bare typed host: deliberate http -> https upgrade matches ONLY when allowHTTPSUpgrade is true.
    XCTAssertTrue(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: preloaded, committedURL: nil,
                                                           targetURL: bareSearchNav, allowHTTPSUpgrade: true))
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: preloaded, committedURL: nil,
                                                            targetURL: bareSearchNav, allowHTTPSUpgrade: false))

    // Verified redirect via committedURL matches the redirected target; unverified www mismatch does not.
    XCTAssertTrue(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: preloaded, committedURL: redirected,
                                                           targetURL: redirected, allowHTTPSUpgrade: true))
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: preloaded, committedURL: nil,
                                                            targetURL: redirected, allowHTTPSUpgrade: true))

    // Distinct non-root trailing slashes must NOT be folded (`/docs` != `/docs/`).
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: URL(string: "https://example.com/docs")!,
                                                            committedURL: nil,
                                                            targetURL: URL(string: "https://example.com/docs/")!))
    XCTAssertTrue(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: URL(string: "https://example.com/docs")!,
                                                           committedURL: URL(string: "https://example.com/docs/")!,
                                                           targetURL: URL(string: "https://example.com/docs/")!))

    // Different host never matches.
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: preloaded, committedURL: redirected,
                                                            targetURL: URL(string: "https://en.wikipedia.org/")!))
    // Non-HTTP(S) target URLs must never match `nil == nil` even while the spare's committedURL is still `about:blank`.
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: preloaded, committedURL: URL(string: "about:blank")!,
                                                            targetURL: URL(string: "file:///tmp/test.html")!))
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: preloaded, committedURL: URL(string: "about:blank")!,
                                                            targetURL: URL(string: "about:blank")!))
    // Distinct `#fragment` targets / SPA hash routes must not collide with the base page.
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: URL(string: "https://example.com/doc")!,
                                                            committedURL: URL(string: "https://example.com/doc")!,
                                                            targetURL: URL(string: "https://example.com/doc#section")!))
    XCTAssertTrue(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: URL(string: "https://example.com/doc#section")!,
                                                           committedURL: URL(string: "https://example.com/doc#section")!,
                                                           targetURL: URL(string: "https://example.com/doc#section")!))
    // Credentialed submissions must never adopt an anonymous preload.
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: URL(string: "https://example.com/")!,
                                                            committedURL: URL(string: "https://example.com/")!,
                                                            targetURL: URL(string: "https://user:pass@example.com/")!))
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: URL(string: "https://example.com/")!,
                                                            committedURL: URL(string: "https://example.com/")!,
                                                            targetURL: URL(string: "https://user@example.com/")!))
    // Trailing-dot hostnames are distinct browser origins and must not match non-dotted hosts.
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: URL(string: "https://example.com.")!,
                                                            committedURL: nil,
                                                            targetURL: URL(string: "https://example.com/")!))
    XCTAssertFalse(CommandBarPreloadPolicy.matchesPreloaded(preloadedURL: URL(string: "https://example.com/")!,
                                                            committedURL: nil,
                                                            targetURL: URL(string: "https://example.com.")!))
  }

  func testTabRuntimeAdoptsPreloadedSpareOnlyForCommandBarSubmissionAndFiresCallbacksOnce() {
    let saved = TabRuntime.allowMockSpareForTesting
    TabRuntime.allowMockSpareForTesting = true
    defer { TabRuntime.allowMockSpareForTesting = saved }

    let engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    let defaults = UserDefaults(suiteName: TestDefaults.name("preload-test-"))!
    let preferences = Preferences(defaults: defaults)
    let actions = BrowserActions(library: library, preferences: preferences)
    let workspace = actions.createWorkspace(title: "Main", icon: "globe")
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: preferences, history: nil)

    var loadStartedCount = 0
    var loadFinishedCount = 0
    runtime.onDocumentLoadStarted = { _, _ in loadStartedCount += 1 }
    runtime.onDocumentLoaded = { _ in loadFinishedCount += 1 }

    let profile = workspace.profileKind(forPage: UUID())
    let preloadURL = URL(string: "https://youtube.com")!
    runtime.preloadInSpareBrowser(url: preloadURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
    XCTAssertEqual(engine.browsers.count, 1, "creates one hidden spare browser")
    let spareHandle = try! XCTUnwrap(engine.browsers.values.first)
    XCTAssertEqual(spareHandle.loadedURLs, [preloadURL], "spare preloads the candidate URL once")
    XCTAssertTrue(spareHandle.state.isMuted, "preloaded spare starts audio-muted")
    XCTAssertTrue(spareHandle.speculativePreload, "preloaded spare enables strict subframe policy")
    XCTAssertTrue(spareHandle.notificationsMuted, "preloaded spare starts notification-muted")

    // Unrelated tab creation (without bindCommandBarSubmission) must NOT claim or close the preloaded spare.
    let unrelatedTab = actions.createTab(in: workspace, url: URL(string: "http://youtube.com")!, switchToTab: true)!
    let unrelatedHandle = runtime.ensureBrowser(for: unrelatedTab)
    XCTAssertFalse(unrelatedHandle === spareHandle, "unrelated tab creation cannot claim a command-bar preloaded spare")
    XCTAssertFalse(spareHandle.isClosed, "unrelated tab creation leaves an active command-bar preload undisturbed")

    // Command-bar submission of bare `youtube.com` (`SearchNavigation` yields `http://youtube.com`, allowHTTPSUpgrade: true)
    // adopts the finished spare without reloading, restores flags, and fires start/load callbacks once — even after an
    // SPA pushState route change + late subframe load-end.
    let spaRoute = URL(string: "https://youtube.com/feed/subscriptions")!
    spareHandle.simulateSPARouteChange(to: spaRoute)
    loadStartedCount = 0
    loadFinishedCount = 0
    let submittedURL = URL(string: "http://youtube.com")!
    let tab = actions.createTab(in: workspace, url: submittedURL, switchToTab: true)!
    runtime.bindCommandBarSubmission(tabID: tab.id, url: submittedURL, allowHTTPSUpgrade: true)
    let adopted = runtime.ensureBrowser(for: tab)
    XCTAssertTrue(adopted === spareHandle, "adopts the preloaded spare browser for matching command-bar submission")
    XCTAssertEqual(spareHandle.loadedURLs.count, 1, "matching preload skips calling load(url) a second time")
    XCTAssertFalse(spareHandle.state.isMuted, "adopted tab unmutes to match tab state")
    XCTAssertFalse(spareHandle.speculativePreload, "adoption clears speculativePreload flag")
    XCTAssertFalse(spareHandle.notificationsMuted, "adoption restores effective notification policy")
    XCTAssertTrue(tab.liveState.startedFirstLoad, "a committed finished preload's first load started")
    XCTAssertTrue(tab.liveState.showsPrePaintCover, "hidden until now, it has drawn nothing: covered until it has")
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil), "finished preload reports loaded state")
    XCTAssertEqual(loadStartedCount, 1, "onDocumentLoadStarted fires once on adoption of a committed preload")
    XCTAssertEqual(loadFinishedCount, 1, "onDocumentLoaded fires once (not twice) for a finished preload")
    spareHandle.simulateLateLoadingEndNotification()
    XCTAssertEqual(loadFinishedCount, 1, "late subframe load-end after SPA pushState does not double-fire onDocumentLoaded")

    // Explicit `http://` submission (`allowHTTPSUpgrade: false`) must NOT claim an earlier HTTPS preload and discards it.
    runtime.preloadInSpareBrowser(url: preloadURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
    let explicitHTTPSpare = try! XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
    let explicitHTTPTab = actions.createTab(in: workspace, url: submittedURL, switchToTab: true)!
    runtime.bindCommandBarSubmission(tabID: explicitHTTPTab.id, url: submittedURL, allowHTTPSUpgrade: false)
    let explicitHTTPBrowser = runtime.ensureBrowser(for: explicitHTTPTab)
    XCTAssertFalse(explicitHTTPBrowser === explicitHTTPSpare, "explicit http:// submission never reuses an https:// preload")
    XCTAssertTrue(explicitHTTPSpare.isClosed, "rejected spare on explicit http:// submission is closed")

    // Regression guard: adopting an in-flight uncommitted spare with stale `mainContentLoadedAt` and
    // active `navigationPendingSince` must keep the pre-paint cover, keep `navigationPendingSince` (slow-page UI), and
    // fire no history visit or load callbacks until commit.
    loadStartedCount = 0
    loadFinishedCount = 0
    var visitsRecorded = 0
    runtime.onVisitRecorded = { _, _ in visitsRecorded += 1 }
    let pendingURL = URL(string: "https://pending.test/")!
    runtime.preloadInSpareBrowser(url: pendingURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
    let uncommittedSpare = try! XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
    uncommittedSpare.simulatePreCommitState(url: pendingURL)
    let pendingTab = actions.createTab(in: workspace, url: pendingURL, switchToTab: true)!
    runtime.bindCommandBarSubmission(tabID: pendingTab.id, url: pendingURL, allowHTTPSUpgrade: false)
    let adoptedPending = runtime.ensureBrowser(for: pendingTab)
    XCTAssertTrue(adoptedPending === uncommittedSpare)
    XCTAssertFalse(pendingTab.liveState.startedFirstLoad, "uncommitted preload keeps pre-paint cover until real commit")
    XCTAssertNotNil(pendingTab.liveState.navigationPendingSince, "uncommitted preload preserves navigationPendingSince for slow-page UI")
    XCTAssertEqual(pendingTab.liveState.loadState, .loading(0.1), "uncommitted preload reports loading state")
    XCTAssertEqual(visitsRecorded, 0, "uncommitted preload records no history visit")
    XCTAssertEqual(loadStartedCount, 0, "uncommitted preload does not fire onDocumentLoadStarted")
    XCTAssertEqual(loadFinishedCount, 0, "uncommitted preload does not fire onDocumentLoaded")

    // Regression guard: a preload that ends without committing a document (e.g. HTTP 204) must be rejected and
    // closed instead of being adopted and leaving the tab stuck in `.loading(0)`.
    runtime.preloadInSpareBrowser(url: pendingURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
    let noContentSpare = try! XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
    noContentSpare.simulateUncommittedLoadEnd()
    let noContentTab = actions.createTab(in: workspace, url: pendingURL, switchToTab: true)!
    runtime.bindCommandBarSubmission(tabID: noContentTab.id, url: pendingURL, allowHTTPSUpgrade: false)
    let noContentBrowser = runtime.ensureBrowser(for: noContentTab)
    XCTAssertFalse(noContentBrowser === noContentSpare, "preload that ended without committing a document is not adopted")
    XCTAssertTrue(noContentSpare.isClosed, "rejected uncommitted-end spare is closed")

    // A tainted spare (e.g. preapproved media capture while hidden) must be discarded instead of reused.
    let wikiURL = URL(string: "https://en.wikipedia.org/wiki/Main_Page")!
    runtime.preloadInSpareBrowser(url: wikiURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
    let secondSpare = try! XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
    XCTAssertTrue(secondSpare.delegate?.browserSuppressesPreapprovedMedia(secondSpare) == true,
                  "hidden spare suppresses preapproved camera/mic capture and taints itself")
    let secondTab = actions.createTab(in: workspace, url: wikiURL, switchToTab: true)!
    runtime.bindCommandBarSubmission(tabID: secondTab.id, url: wikiURL, allowHTTPSUpgrade: false)
    let fresh = runtime.ensureBrowser(for: secondTab)
    XCTAssertFalse(fresh === secondSpare, "tainted spare is discarded in favor of a clean visible browser")
    XCTAssertTrue(secondSpare.isClosed, "tainted spare is closed")

    // Submitting a different URL than the preloaded one must discard and close the preloaded spare.
    let ghURL = URL(string: "https://github.com/")!
    runtime.preloadInSpareBrowser(url: ghURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
    let thirdSpare = try! XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
    let otherURL = URL(string: "https://example.org/")!
    let otherTab = actions.createTab(in: workspace, url: otherURL, switchToTab: true)!
    runtime.bindCommandBarSubmission(tabID: otherTab.id, url: otherURL, allowHTTPSUpgrade: false)
    let otherBrowser = runtime.ensureBrowser(for: otherTab)
    XCTAssertFalse(otherBrowser === thirdSpare, "mismatched preloaded spare is not reused")
    XCTAssertTrue(thirdSpare.isClosed, "mismatched preloaded spare is closed")

    // Unsafe redirect, POST request, unsafe iframe, and intercepted sign-in URL all cancel and taint the spare.
    runtime.isInterceptedURL = { $0.path.hasPrefix("/magic-signin") }
    for request in [
      NavigationRequest(url: URL(string: "http://127.0.0.1:8080/secret")!, isMainFrame: true, userGesture: false, isRedirect: true, transition: "link"),
      NavigationRequest(url: URL(string: "https://github.com/submit")!, isMainFrame: true, userGesture: false, isRedirect: false, transition: "form", method: "POST", hasBody: true),
      NavigationRequest(url: URL(string: "http://tracker.example.com/frame")!, isMainFrame: false, userGesture: false, isRedirect: false, transition: "link"),
      NavigationRequest(url: URL(string: "https://app.dew.dev/magic-signin")!, isMainFrame: true, userGesture: false, isRedirect: true, transition: "link"),
    ] {
      runtime.preloadInSpareBrowser(url: ghURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
      let candidateSpare = try! XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
      XCTAssertEqual(candidateSpare.delegate?.browser(candidateSpare, decidePolicyFor: request), .cancel)
      let checkTab = actions.createTab(in: workspace, url: ghURL, switchToTab: true)!
      runtime.bindCommandBarSubmission(tabID: checkTab.id, url: ghURL, allowHTTPSUpgrade: false)
      let checkBrowser = runtime.ensureBrowser(for: checkTab)
      XCTAssertFalse(checkBrowser === candidateSpare, "spare tainted by blocked request is discarded")
      XCTAssertTrue(candidateSpare.isClosed, "tainted spare is closed")
    }
  }

  func testNonResettingSchedulerAndConfidenceTiersForAutofillAndSubpaths() {
    // 1. Continuous typing of an autofilled domain (`y` -> `yo` -> `you` -> `yout`...`youtube.com`)
    // locks in at char 3 (`95 ms`) and NEVER resets on subsequent characters of the same host.
    let model = makeModel()
    var scheduler = CommandBarPreloadPolicy.SchedulerState()

    model.searchText = "y"
    model.setAutocompleteSuggestion("youtube.com")
    let planY = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertEqual(planY?.delayMilliseconds, 200)
    XCTAssertEqual(planY?.isStable, false)
    XCTAssertEqual(scheduler.update(plan: planY, alreadyPreloadingMatch: false, nowMs: 0),
                   .schedule(url: URL(string: "https://youtube.com")!, key: "https://youtube.com/", waitMilliseconds: 200))

    model.searchText = "yo"
    model.setAutocompleteSuggestion("youtube.com")
    let planYo = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertEqual(planYo?.delayMilliseconds, 160)
    XCTAssertEqual(planYo?.isStable, false)
    XCTAssertEqual(scheduler.update(plan: planYo, alreadyPreloadingMatch: false, nowMs: 60),
                   .schedule(url: URL(string: "https://youtube.com")!, key: "https://youtube.com/", waitMilliseconds: 160))

    model.searchText = "you"
    model.setAutocompleteSuggestion("youtube.com")
    let planYou = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertEqual(planYou?.delayMilliseconds, 95)
    XCTAssertEqual(planYou?.isStable, true)
    XCTAssertEqual(scheduler.update(plan: planYou, alreadyPreloadingMatch: false, nowMs: 120),
                   .schedule(url: URL(string: "https://youtube.com")!, key: "https://youtube.com/", waitMilliseconds: 95))
    XCTAssertEqual(scheduler.pendingDeadlineMs, 215)

    // Subsequent matching characters MUST keep the existing 215 ms deadline instead of resetting.
    model.searchText = "yout"
    model.setAutocompleteSuggestion("youtube.com")
    let planYout = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertEqual(scheduler.update(plan: planYout, alreadyPreloadingMatch: false, nowMs: 180), .keepExisting)
    XCTAssertEqual(scheduler.pendingDeadlineMs, 215)

    // Once fired and preloading, further matching characters do not reschedule.
    scheduler.markFired(key: "https://youtube.com/")
    model.searchText = "youtube.com"
    model.setAutocompleteSuggestion(nil)
    let planFull = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertEqual(scheduler.update(plan: planFull, alreadyPreloadingMatch: true, nowMs: 600), .cancelPending)

    // 2. False-prefix words (`git status`) cancel before their 215 ms deadline fires.
    var falseScheduler = CommandBarPreloadPolicy.SchedulerState()
    model.searchText = "g"
    model.setAutocompleteSuggestion("google.com")
    let pG = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    _ = falseScheduler.update(plan: pG, alreadyPreloadingMatch: false, nowMs: 0)
    model.searchText = "gi"
    model.setAutocompleteSuggestion("github.com")
    let pGi = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    _ = falseScheduler.update(plan: pGi, alreadyPreloadingMatch: false, nowMs: 60)
    model.searchText = "git"
    model.setAutocompleteSuggestion("github.com")
    let pGit = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    _ = falseScheduler.update(plan: pGit, alreadyPreloadingMatch: false, nowMs: 120)
    XCTAssertEqual(falseScheduler.pendingDeadlineMs, 215)
    model.searchText = "git "
    model.setAutocompleteSuggestion(nil)
    let pGitSpace = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertNil(pGitSpace)
    XCTAssertEqual(falseScheduler.update(plan: pGitSpace, alreadyPreloadingMatch: false, nowMs: 180), .cancelPending)
    XCTAssertNil(falseScheduler.pendingDeadlineMs)

    // 3. Non-history subpaths and trailing `/` use 150 ms tentative delay so typing `youtube.com/`, `/w`, `/wa` resets
    // instead of preloading 404s; visited history subpaths lock in immediately at 95 ms.
    let trailingSlashTiming = CommandBarPreloadPolicy.debounceTiming(for: URL(string: "https://youtube.com/")!,
                                                                     typedText: "youtube.com/", fromHistory: false)
    XCTAssertEqual(trailingSlashTiming.delayMs, 150)
    XCTAssertFalse(trailingSlashTiming.isStable)
    let subTiming = CommandBarPreloadPolicy.debounceTiming(for: URL(string: "https://youtube.com/w")!,
                                                           typedText: "youtube.com/w", fromHistory: false)
    XCTAssertEqual(subTiming.delayMs, 150)
    XCTAssertFalse(subTiming.isStable)
    let schemeSubTiming = CommandBarPreloadPolicy.debounceTiming(for: URL(string: "https://en.wikipedia.org/wiki/Swift")!,
                                                                 typedText: "https://en.wikipedia.org/wiki/Swift", fromHistory: false)
    XCTAssertEqual(schemeSubTiming.delayMs, 150)
    XCTAssertFalse(schemeSubTiming.isStable)
    let historySubTiming = CommandBarPreloadPolicy.debounceTiming(for: URL(string: "https://en.wikipedia.org/wiki/Swift")!,
                                                                  typedText: "en.wikipedia.org/wiki/Swift", fromHistory: true)
    XCTAssertEqual(historySubTiming.delayMs, 95)
    XCTAssertTrue(historySubTiming.isStable)
  }

  func testCustomHistoryDomainAutofillAndCmdLReplaceOnUnloadedTab() {
    // 1. Custom domain from user history (not in `defaultDomains`) autocompletes and locks in at 3 chars,
    // while visited search-engine result/prompt pages (Google, Brave, ChatGPT, and configured custom engines)
    // are never speculatively preloaded — including on an unloaded Replace tab.
    let braveSearchURL = URL(string: "https://search.brave.com/search?q=swift+concurrency")!
    let chatGPTSearchURL = URL(string: "https://chatgpt.com/?q=swift+concurrency&hints=search")!
    let googleSearchURL = URL(string: "https://www.google.com/search?q=swift+concurrency")!
    let amazonSearchURL = URL(string: "https://www.amazon.com/s/?field-keywords=espresso+grinder")!
    let mapsSearchURL = URL(string: "https://www.google.com/maps?q=espresso+grinder")!
    let customSearchEngine = SearchEngine.custom("https://find.example.org/query?term=%s")
    let customSearchURL = URL(string: "https://find.example.org/query?term=swift+concurrency")!
    let customKeyParamEngine = SearchEngine.custom("https://keyfind.example.org/q?%s")
    let customKeyParamURL = URL(string: "https://keyfind.example.org/q?espresso+grinder")!
    let customShortcutTemplate = "https://docs.example.org/lookup?k=%s"
    let customShortcutURL = URL(string: "https://docs.example.org/lookup?k=espresso+grinder")!
    env.settings.settings.preferredSearchEngine = customSearchEngine
    env.settings.settings.siteSearchShortcuts["docs"] = customShortcutTemplate
    context.history = [
      HistoryEntry(url: URL(string: "https://linear.app/dew/active")!, lastVisitTitle: "Dew Active", visitScore: 20, lastVisit: Date()),
      HistoryEntry(url: braveSearchURL, lastVisitTitle: "swift concurrency - Brave Search", visitScore: 500, lastVisit: Date()),
      HistoryEntry(url: chatGPTSearchURL, lastVisitTitle: "swift concurrency - ChatGPT", visitScore: 480, lastVisit: Date()),
      HistoryEntry(url: customSearchURL, lastVisitTitle: "swift concurrency - Custom Find", visitScore: 460, lastVisit: Date()),
      HistoryEntry(url: googleSearchURL, lastVisitTitle: "swift concurrency - Google Search", visitScore: 400, lastVisit: Date()),
      HistoryEntry(url: amazonSearchURL, lastVisitTitle: "espresso grinder - Amazon", visitScore: 500, lastVisit: Date()),
      HistoryEntry(url: mapsSearchURL, lastVisitTitle: "espresso grinder - Google Maps", visitScore: 480, lastVisit: Date()),
      HistoryEntry(url: customShortcutURL, lastVisitTitle: "espresso grinder - Docs Shortcut", visitScore: 460, lastVisit: Date()),
    ]
    let model = makeModel()
    model.searchText = "lin"
    model.setAutocompleteSuggestion("linear.app")
    let customPlan = CommandBarPreloadPolicy.plan(for: model, preloadEnabled: true, targetWorkspaceIsPrivate: false)
    XCTAssertEqual(customPlan?.url.absoluteString, "https://linear.app")
    XCTAssertEqual(customPlan?.delayMilliseconds, 95)
    XCTAssertEqual(customPlan?.isStable, true)

    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(braveSearchURL))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(chatGPTSearchURL))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(googleSearchURL))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(amazonSearchURL))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(mapsSearchURL))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(customSearchURL, configuredEngine: customSearchEngine))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(customKeyParamURL, configuredEngine: customKeyParamEngine))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(customShortcutURL, customTemplates: [customShortcutTemplate]))
    // Multi-placeholder, name+value placeholder, and hostname placeholder templates tested against Dew's own generator.
    let multiPathTpl = "https://multi.example.org/find/%s/in/%s"
    let multiNameTpl = "https://multi.example.org/q?%s_%s=1"
    let multiFragTpl = "https://multi.example.org/#s/%s/%s"
    let bothNameValTpl = "https://both.example.org/q?k_%s=v_%s"
    let hostWildcardTpl = "https://%s.lookup.example.org/"
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(
      SearchEngine.custom(multiPathTpl).searchURL(for: "swift")!, customTemplates: [multiPathTpl]
    ))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(
      SearchEngine.custom(multiNameTpl).searchURL(for: "swift")!, customTemplates: [multiNameTpl]
    ))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(
      SearchEngine.custom(multiFragTpl).searchURL(for: "swift")!, customTemplates: [multiFragTpl]
    ))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(
      SearchEngine.custom(bothNameValTpl).searchURL(for: "swift concurrency")!, customTemplates: [bothNameValTpl]
    ))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(
      URL(string: "https://both.example.org/q")!, customTemplates: [bothNameValTpl]
    ))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(
      SearchEngine.custom(hostWildcardTpl).searchURL(for: "swift")!, customTemplates: [hostWildcardTpl]
    ))
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(
      SearchEngine.custom(hostWildcardTpl).searchURL(for: "www")!, customTemplates: [hostWildcardTpl]
    ))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(
      URL(string: "https://lookup.example.org/")!, customTemplates: [hostWildcardTpl]
    ))
    // Redirect dropping a secondary query placeholder while keeping the path placeholder still blocks preloading.
    let pathAndQueryTpl = "https://redir.example.org/search/%s?q=%s"
    XCTAssertTrue(CommandBarPreloadPolicy.isSearchResultsURL(
      URL(string: "https://redir.example.org/search/swift")!, customTemplates: [pathAndQueryTpl]
    ))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(
      URL(string: "https://redir.example.org/search/")!, customTemplates: [pathAndQueryTpl]
    ))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(URL(string: "https://keyfind.example.org/q")!, configuredEngine: customKeyParamEngine))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(URL(string: "https://chatgpt.com/")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(URL(string: "https://brave.com/")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(URL(string: "https://www.amazon.com/")!))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(URL(string: "https://docs.example.org/lookup")!, customTemplates: [customShortcutTemplate]))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(URL(string: "https://find.example.org/")!, configuredEngine: customSearchEngine))
    XCTAssertFalse(CommandBarPreloadPolicy.isSearchResultsURL(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!))

    // Use a real Replace (`.here`) model and highlight each `.historyItem` search/Site-Search row to verify Replace
    // never speculatively resends prior search queries or AI prompts before Enter.
    let replaceSearchModel = makeModel(LazySearchRequest(text: "https://example.com/", modifiers: .here))
    replaceSearchModel.searchText = "swift concurrency"
    replaceSearchModel.setAutocompleteSuggestion(nil)
    for searchURL in [braveSearchURL, chatGPTSearchURL, customSearchURL] {
      let idx = replaceSearchModel.flatOptions.firstIndex { option in
        if case let .historyItem(url, _, _) = option.action { return url == searchURL }
        return false
      }
      XCTAssertNotNil(idx, "expected history row for \(searchURL.absoluteString)")
      if let idx {
        replaceSearchModel.highlightedIndex = idx
        XCTAssertTrue(replaceSearchModel.highlightedOptionReplacesCurrentTab,
                      "Replace request must actually activate Replace mode on highlighted history row")
        XCTAssertNil(CommandBarPreloadPolicy.plan(for: replaceSearchModel, preloadEnabled: true, targetWorkspaceIsPrivate: false,
                                                  targetTabHasLiveBrowser: false, targetTabURL: BrowserTab.newPageURL),
                     "visited search/prompt history row must never speculatively preload: \(searchURL.absoluteString)")
      }
    }
    replaceSearchModel.searchText = "espresso grinder"
    replaceSearchModel.setAutocompleteSuggestion(nil)
    for siteSearchURL in [amazonSearchURL, mapsSearchURL, customShortcutURL] {
      let idx = replaceSearchModel.flatOptions.firstIndex { option in
        if case let .historyItem(url, _, _) = option.action { return url == siteSearchURL }
        return false
      }
      XCTAssertNotNil(idx, "expected Site Search history row for \(siteSearchURL.absoluteString)")
      if let idx {
        replaceSearchModel.highlightedIndex = idx
        XCTAssertTrue(replaceSearchModel.highlightedOptionReplacesCurrentTab)
        XCTAssertNil(CommandBarPreloadPolicy.plan(for: replaceSearchModel, preloadEnabled: true, targetWorkspaceIsPrivate: false,
                                                  targetTabHasLiveBrowser: false, targetTabURL: BrowserTab.newPageURL),
                     "visited Site Search history row must never speculatively preload: \(siteSearchURL.absoluteString)")
      }
    }
    replaceSearchModel.searchText = googleSearchURL.absoluteString
    replaceSearchModel.setAutocompleteSuggestion(nil)
    XCTAssertNil(CommandBarPreloadPolicy.plan(for: replaceSearchModel, preloadEnabled: true, targetWorkspaceIsPrivate: false,
                                              targetTabHasLiveBrowser: false, targetTabURL: BrowserTab.newPageURL),
                 "Google Search results URL must never speculatively preload")

    // 2. Replace (⌘L) mode: unedited prefilled text never preloads; edited text preloads ONLY when the target tab
    // has no live browser yet (New Page / unloaded tab) and the URL differs from the tab's current URL.
    let replaceModel = makeModel(LazySearchRequest(text: "https://example.com/", modifiers: .here))
    XCTAssertNil(CommandBarPreloadPolicy.plan(for: replaceModel, preloadEnabled: true, targetWorkspaceIsPrivate: false,
                                              targetTabHasLiveBrowser: false, targetTabURL: URL(string: "https://example.com/")!),
                 "unedited prefilled Cmd+L text must not preload")
    replaceModel.searchText = "example.com"
    XCTAssertNil(CommandBarPreloadPolicy.plan(for: replaceModel, preloadEnabled: true, targetWorkspaceIsPrivate: false,
                                              targetTabHasLiveBrowser: false, targetTabURL: URL(string: "https://example.com/")!),
                 "same HTTPS URL as target tab reloads rather than preloading")
    XCTAssertNil(CommandBarPreloadPolicy.plan(for: replaceModel, preloadEnabled: true, targetWorkspaceIsPrivate: false,
                                              targetTabHasLiveBrowser: false, targetTabURL: URL(string: "http://example.com")!),
                 "same HTTP URL as unloaded target tab reloads rather than triggering wasted HTTPS preload")
    replaceModel.searchText = "youtube.com"
    XCTAssertNil(CommandBarPreloadPolicy.plan(for: replaceModel, preloadEnabled: true, targetWorkspaceIsPrivate: false,
                                              targetTabHasLiveBrowser: true, targetTabURL: URL(string: "https://example.com/")!),
                 "loaded tab with live browser never preloads on Cmd+L (preserves Back/Forward history)")
    let unloadedPlan = CommandBarPreloadPolicy.plan(for: replaceModel, preloadEnabled: true, targetWorkspaceIsPrivate: false,
                                                    targetTabHasLiveBrowser: false, targetTabURL: BrowserTab.newPageURL)
    XCTAssertEqual(unloadedPlan?.url.absoluteString, "https://youtube.com",
                   "Cmd+L on a New Page or unloaded tab preloads the edited target")

    // 3. TabRuntime.navigate adopts a preloaded spare on an unloaded New Page tab and never replaces a live browser.
    let saved = TabRuntime.allowMockSpareForTesting
    TabRuntime.allowMockSpareForTesting = true
    defer { TabRuntime.allowMockSpareForTesting = saved }

    let engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    let defaults = UserDefaults(suiteName: TestDefaults.name("preload-cmdl-test-"))!
    let preferences = Preferences(defaults: defaults)
    let actions = BrowserActions(library: library, preferences: preferences)
    let workspace = actions.createWorkspace(title: "Main", icon: "globe")
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: preferences, history: nil)

    let newPage = actions.createTab(in: workspace, url: BrowserTab.newPageURL, switchToTab: true)!
    XCTAssertNil(runtime.browser(for: newPage), "New Page starts with no browser")
    let profile = workspace.profileKind(forPage: newPage.id)
    let preloadURL = URL(string: "https://youtube.com")!
    runtime.preloadInSpareBrowser(url: preloadURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
    XCTAssertTrue(runtime.isPreloadingSpare(matching: preloadURL, for: profile))
    let spareHandle = try! XCTUnwrap(engine.browsers.values.first)

    let submitted = URL(string: "http://youtube.com")!
    runtime.bindCommandBarSubmission(tabID: newPage.id, url: submitted, allowHTTPSUpgrade: true)
    runtime.navigate(newPage, to: submitted, startsHidden: false)
    XCTAssertTrue(runtime.browser(for: newPage) === spareHandle,
                  "Cmd+L navigate on an unloaded New Page adopts the preloaded spare without reloading")
    XCTAssertEqual(spareHandle.loadedURLs.count, 1)
    XCTAssertFalse(runtime.isPreloadingSpare(matching: preloadURL, for: profile))

    // Navigating an already-live tab keeps its existing browser (and Back/Forward history) and leaves any spare alone.
    let otherURL = URL(string: "https://example.org/")!
    runtime.preloadInSpareBrowser(url: otherURL, for: profile, preferredSize: CGSize(width: 1200, height: 800))
    let secondSpare = try! XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
    runtime.navigate(newPage, to: otherURL, startsHidden: false)
    XCTAssertTrue(runtime.browser(for: newPage) === spareHandle, "live tab keeps its own browser on navigate")
    XCTAssertFalse(secondSpare.isClosed, "live tab navigate does not steal an unrelated spare")

    // 4. The 2-replacement cap per session stays enforced after exhaustion (4th distinct URL discards the spare and
    // blocks further preloads until the next command-bar session resets it).
    runtime.armSpareBrowser(for: profile, preferredSize: CGSize(width: 1200, height: 800), after: .zero)
    let urls = [
      URL(string: "https://one.example/")!,
      URL(string: "https://two.example/")!,
      URL(string: "https://three.example/")!,
      URL(string: "https://four.example/")!,
      URL(string: "https://five.example/")!,
    ]
    runtime.preloadInSpareBrowser(url: urls[0], for: profile, preferredSize: CGSize(width: 1200, height: 800))
    XCTAssertTrue(runtime.isPreloadingSpare(matching: urls[0], for: profile))
    runtime.preloadInSpareBrowser(url: urls[1], for: profile, preferredSize: CGSize(width: 1200, height: 800))
    XCTAssertTrue(runtime.isPreloadingSpare(matching: urls[1], for: profile))
    runtime.preloadInSpareBrowser(url: urls[2], for: profile, preferredSize: CGSize(width: 1200, height: 800))
    XCTAssertTrue(runtime.isPreloadingSpare(matching: urls[2], for: profile))
    let thirdSpare = try! XCTUnwrap(engine.browsers.values.first { $0.speculativePreload })
    let browsersAfterThird = engine.browsers.count
    runtime.preloadInSpareBrowser(url: urls[3], for: profile, preferredSize: CGSize(width: 1200, height: 800))
    XCTAssertFalse(runtime.isPreloadingSpare(matching: urls[3], for: profile), "4th distinct URL exceeds 2-replacement budget")
    XCTAssertTrue(thirdSpare.isClosed, "3rd preloaded spare is closed when budget is exhausted")
    XCTAssertEqual(engine.browsers.count, browsersAfterThird - 1, "mock removes closed 3rd spare and spawns no 4th spare")
    // Unrelated foreground tab creation while the bar is still open must NOT reset the exhausted session budget.
    let unrelated = actions.createTab(in: workspace, url: URL(string: "https://unrelated.example/")!, switchToTab: false)!
    _ = runtime.ensureBrowser(for: unrelated)
    let browsersAfterUnrelated = engine.browsers.count
    runtime.preloadInSpareBrowser(url: urls[4], for: profile, preferredSize: CGSize(width: 1200, height: 800))
    XCTAssertFalse(runtime.isPreloadingSpare(matching: urls[4], for: profile), "5th URL remains blocked while session budget is exhausted")
    XCTAssertEqual(engine.browsers.count, browsersAfterUnrelated, "no spare spawned while budget stays exhausted")
    runtime.disarmSpareBrowserAfterDelay(.seconds(1))
    runtime.preloadInSpareBrowser(url: urls[4], for: profile, preferredSize: CGSize(width: 1200, height: 800))
    XCTAssertTrue(runtime.isPreloadingSpare(matching: urls[4], for: profile), "next session resets the replacement budget")
  }
}
