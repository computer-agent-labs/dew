import XCTest
@testable import DewCore

/// "Still waiting for <host>…" (`SlowPage`): when the wait shows, where, and when it goes.
@MainActor
final class SlowPageTests: XCTestCase {
  private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
  private let github = URL(string: "https://www.github.com/dewbrowser/pulls")!

  /// A page whose navigation has been pending since `start`, nothing committed: the empty page area unless `shown`.
  private func pending(shown: Bool = false) -> TabLiveState {
    let live = TabLiveState()
    live.startedFirstLoad = shown
    live.loadState = .loading(0.1)
    live.navigationPendingSince = start
    return live
  }

  func testCopyAndHost() {
    XCTAssertEqual(SlowPage.waitingTitle(github), "Still waiting for github.com…")
    XCTAssertEqual(SlowPage.stoppedTitle(github), "Stopped loading github.com")
    XCTAssertEqual(SlowPage.host(of: URL(string: "http://127.0.0.1:8123/hang")), "127.0.0.1")
    XCTAssertEqual(SlowPage.host(of: URL(string: "https://gist.github.com/")), "gist.github.com")
    XCTAssertEqual(SlowPage.host(of: nil), "the page")
    XCTAssertFalse(SlowPage.waitingTitle(github).contains("—"), "no em dashes in copy")
  }

  func testTheWaitShowsAfterTwentySecondsWithNothingCommitted() {
    let live = pending()
    XCTAssertEqual(SlowPage.dueDate(pendingSince: start), start.addingTimeInterval(20))
    XCTAssertFalse(live.showSlowPageIfDue(now: start.addingTimeInterval(19.9), pendingURL: github), "not yet")
    XCTAssertEqual(live.slowPagePhase, .none)
    XCTAssertFalse(live.slowPageKeepsAreaEmpty)
    XCTAssertTrue(live.showSlowPageIfDue(now: start.addingTimeInterval(20), pendingURL: github))
    guard case .waiting(let record) = live.slowPagePhase else { return XCTFail("waiting: \(live.slowPagePhase)") }
    XCTAssertEqual(record.url, github)
    XCTAssertTrue(record.inPage, "nothing shown yet: in the empty page area (1B)")
    XCTAssertTrue(live.slowPageKeepsAreaEmpty)
    XCTAssertTrue(live.showSlowPageIfDue(now: start.addingTimeInterval(40), pendingURL: nil), "still showing")
    XCTAssertEqual(live.slowPagePhase.record?.url, github, "recorded once, not again")
  }

  func testOverAPageStillShowingItsAToast() {
    let live = pending(shown: true)
    live.mainContentLoadedAt = start.addingTimeInterval(-60)   // the old page's
    XCTAssertTrue(live.showSlowPageIfDue(now: start.addingTimeInterval(21), pendingURL: github))
    XCTAssertEqual(live.slowPagePhase.record?.inPage, false, "the old page isn't covered (13)")
    XCTAssertFalse(live.slowPageKeepsAreaEmpty)
  }

  func testNothingOverALoadError() {
    let live = pending()
    live.loadState = .loaded(LoadError(code: -102, description: "ERR_CONNECTION_REFUSED", failedURL: github))
    XCTAssertFalse(live.showSlowPageIfDue(now: start.addingTimeInterval(30), pendingURL: github))
    XCTAssertEqual(live.slowPagePhase, .none)
  }

  func testItGoesTheMomentADocumentCommits() {
    let live = pending()
    live.showSlowPageIfDue(now: start.addingTimeInterval(25), pendingURL: github)
    XCTAssertNotEqual(live.slowPagePhase, .none)
    live.documentGeneration += 1   // committed
    live.navigationPendingSince = nil
    XCTAssertEqual(live.slowPagePhase, .none)
    XCTAssertFalse(live.slowPageKeepsAreaEmpty, "the page shows")
    XCTAssertNil(live.currentSlowPage)
  }

  func testANewBrowserStartsClean() {
    let live = pending()
    live.showSlowPageIfDue(now: start.addingTimeInterval(25), pendingURL: github)
    live.slowPageStopped(pendingURL: github)
    live.navigationPendingSince = nil
    live.browserGeneration += 1
    XCTAssertEqual(live.slowPagePhase, .none)
  }

  func testStopTurnsItIntoStoppedUntilTryAgain() {
    let live = pending()
    live.showSlowPageIfDue(now: start.addingTimeInterval(20), pendingURL: github)
    live.slowPageStopped(pendingURL: github)
    XCTAssertEqual(live.slowPagePhase.record?.stopped, true, "stopped at once, before the engine ends the navigation")
    if case .stopped = live.slowPagePhase {} else { XCTFail("stopped: \(live.slowPagePhase)") }
    live.navigationPendingSince = nil   // the engine stopped
    live.loadState = .loaded(nil)
    live.startedFirstLoad = true        // as the runtime does at a load's end
    if case .stopped(let r) = live.slowPagePhase { XCTAssertEqual(r.url, github) } else { XCTFail("stopped: \(live.slowPagePhase)") }
    XCTAssertTrue(live.slowPageKeepsAreaEmpty, "the page area stays empty: there's no page to show")

    live.slowPageRetried()
    let again = start.addingTimeInterval(60)
    live.navigationPendingSince = again
    live.loadState = .loading(0.1)
    XCTAssertEqual(live.slowPagePhase, .none, "loading again: nothing said until it's due")
    XCTAssertTrue(live.slowPageKeepsAreaEmpty, "still empty, not the white blank page")
    XCTAssertTrue(live.showSlowPageIfDue(now: again.addingTimeInterval(20), pendingURL: github))
    XCTAssertEqual(live.slowPagePhase.record?.inPage, true, "in the page again, though the first load's end let the cover go")
    XCTAssertEqual(live.slowPagePhase.record?.since, again)
  }

  func testAStopBeforeTheWaitShowedSaysNothingOverAPage() {
    let live = pending(shown: true)
    live.slowPageStopped(pendingURL: github)
    live.navigationPendingSince = nil
    XCTAssertEqual(live.slowPagePhase, .none)
  }

  func testInTheEmptyAreaAStopOfTheNextTryReadsStopped() {
    let live = pending()
    live.showSlowPageIfDue(now: start.addingTimeInterval(20), pendingURL: github)
    live.slowPageStopped(pendingURL: github)
    live.navigationPendingSince = nil
    live.slowPageRetried()
    let other = URL(string: "https://example.com/")!
    live.navigationPendingSince = start.addingTimeInterval(30)   // another address, stopped after 5 s
    live.slowPageStopped(pendingURL: other)
    live.navigationPendingSince = nil
    if case .stopped(let r) = live.slowPagePhase { XCTAssertEqual(r.url, other) } else { XCTFail("stopped: \(live.slowPagePhase)") }
  }

  /// Stop on one address, then another address stopped before its wait was due: it reads stopped for the new one, and
  /// Try Again would load that.
  func testAStopOfAnotherAddressAfterAStopReplacesIt() {
    let live = pending()
    live.showSlowPageIfDue(now: start.addingTimeInterval(20), pendingURL: github)
    live.slowPageStopped(pendingURL: github)
    live.navigationPendingSince = nil
    let other = URL(string: "https://example.com/b")!
    live.navigationPendingSince = start.addingTimeInterval(30)   // typed another address, no Try Again
    XCTAssertEqual(live.slowPagePhase, .none, "not due yet")
    live.slowPageStopped(pendingURL: other)
    live.navigationPendingSince = nil
    guard case .stopped(let r) = live.slowPagePhase else { return XCTFail("stopped: \(live.slowPagePhase)") }
    XCTAssertEqual(r.url, other, "the new address, not the first")
    XCTAssertEqual(r.since, start.addingTimeInterval(30))
    // The same navigation stopped twice keeps it.
    live.slowPageStopped(pendingURL: nil)
    XCTAssertEqual(live.slowPagePhase.record?.url, other)
  }

  /// Through the runtime and the mock engine: a server that never answers, the top bar's Stop.
  func testRuntimeStopMarksTheWaitStopped() throws {
    let engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("slow-"))!),
                                 effects: RecordingEffects())
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil)
    let url = URL(string: "https://pending.test/hang")!
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: url, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let live = tab.liveState
    let since = try XCTUnwrap(live.navigationPendingSince, "pending")
    XCTAssertFalse(live.startedFirstLoad, "pending navigation without document commit keeps pre-paint cover for SlowPage")
    XCTAssertEqual(runtime.browser(for: tab)?.state.pendingNavigationURL, url)
    XCTAssertTrue(live.loadState.isLoading)
    XCTAssertTrue(live.showSlowPageIfDue(now: since.addingTimeInterval(20), pendingURL: runtime.browser(for: tab)?.state.pendingNavigationURL))
    runtime.stop(tab)
    XCTAssertNil(live.navigationPendingSince)
    XCTAssertNil(runtime.browser(for: tab)?.state.pendingNavigationURL)
    if case .stopped(let r) = live.slowPagePhase { XCTAssertEqual(r.url, url) } else { XCTFail("stopped: \(live.slowPagePhase)") }
    // Another page that commits: gone, and startedFirstLoad lifts immediately on commit.
    runtime.navigate(tab, to: URL(string: "https://github.com/dewbrowser")!)
    XCTAssertTrue(live.startedFirstLoad, "real main document commit clears pre-paint cover immediately")
    XCTAssertEqual(live.slowPagePhase, .none)
    XCTAssertFalse(live.slowPageKeepsAreaEmpty)
  }

  /// Main document commit clears `startedFirstLoad` immediately even while the page stays at `.loading(0.1)`
  /// (`nocontent.test`), whereas `about:blank` and `chrome-error://` commits leave `startedFirstLoad` false.
  func testStartedFirstLoadLiftsOnRealCommitWhileStillLoading() throws {
    let engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("slow-commit-"))!),
                                 effects: RecordingEffects())
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil)

    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://nocontent.test/stream")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    XCTAssertTrue(tab.liveState.loadState.isLoading, "nocontent.test stays loading at 0.1")
    XCTAssertTrue(tab.liveState.startedFirstLoad, "real document commit lifts startedFirstLoad before progress > 0.1")

    let slowEngine = MockBrowserEngine(loadDuration: .seconds(10))
    let slowLibrary = BrowserLibrary()
    let slowWS = Workspace(title: "W2")
    slowLibrary.addToWorkspaces(slowWS)
    slowLibrary.currentWorkspace = slowWS
    let slowActions = BrowserActions(library: slowLibrary, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("slow-neg-"))!),
                                     effects: RecordingEffects())
    let slowRuntime = TabRuntime(engine: slowEngine, library: slowLibrary, actions: slowActions, preferences: slowActions.preferences, history: nil)

    let blankTab = try XCTUnwrap(slowActions.createTab(in: slowWS, url: URL(string: "ABOUT:BLANK")!, switchToTab: false))
    slowRuntime.ensureBrowser(for: blankTab)
    XCTAssertFalse(blankTab.liveState.startedFirstLoad, "about:blank commit keeps startedFirstLoad false while loading")

    let errorTab = try XCTUnwrap(slowActions.createTab(in: slowWS, url: URL(string: "chrome-error://chromewebdata/")!, switchToTab: false))
    slowRuntime.ensureBrowser(for: errorTab)
    XCTAssertFalse(errorTab.liveState.startedFirstLoad, "chrome-error commit keeps startedFirstLoad false while loading")
  }
}

/// The pill and the top bar's Stop / Reload (`PageLoadDisplay`): done when the main content is in.
@MainActor
final class PageLoadDisplayTests: XCTestCase {
  private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

  private func live(_ load: TabLiveState.LoadState, content: Bool = false, pending: Bool = false) -> TabLiveState {
    let live = TabLiveState()
    live.loadState = load
    live.mainContentLoadedAt = content ? now : nil
    live.navigationPendingSince = pending ? now : nil
    return live
  }

  func testTheLoadsProgressUntilTheMainContentIsIn() {
    let page = live(.loading(0.4))
    XCTAssertEqual(page.displayedLoadProgress, 0.4)
    XCTAssertTrue(page.displaysLoading, "Stop")
  }

  func testFullAndReloadOnceTheMainContentIsIn() {
    let page = live(.loading(0.6), content: true)
    XCTAssertEqual(page.displayedLoadProgress, 1, "the pill is full")
    XCTAssertFalse(page.displaysLoading, "Reload")
    XCTAssertTrue(page.isLoading, "the engine's load state is unchanged: leftovers keep loading")
    XCTAssertEqual(page.loadState, .loading(0.6))
  }

  func testTheOldPagesContentDoesntCountWhileTheNextPageIsOnItsWay() {
    let page = live(.loading(0.1), content: true, pending: true)
    XCTAssertEqual(page.displayedLoadProgress, 0.1)
    XCTAssertTrue(page.displaysLoading)
  }

  func testLoadedErrorAndNotLoadedAreUnchanged() {
    XCTAssertEqual(live(.loaded(nil)).displayedLoadProgress, 1)
    XCTAssertFalse(live(.loaded(nil)).displaysLoading)
    let error = LoadError(code: -102, description: "ERR_CONNECTION_REFUSED", failedURL: nil)
    XCTAssertEqual(live(.loaded(error), pending: true).displayedLoadProgress, 1, "a retry behind the card: the pill stays full")
    XCTAssertFalse(live(.loaded(error), pending: true).displaysLoading, "and Reload stays")
    XCTAssertEqual(live(.notLoaded).displayedLoadProgress, 0)
    XCTAssertFalse(live(.notLoaded).displaysLoading)
  }

  /// Through the mock engine: a page whose HTML is in and one resource never finishes (`stalled.test`).
  func testAStalledResourceLooksLoaded() throws {
    let engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("stalled-"))!),
                                 effects: RecordingEffects())
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil)
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://stalled.test/page")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    XCTAssertTrue(tab.liveState.isLoading, "still loading in the engine")
    XCTAssertNotNil(tab.liveState.mainContentLoadedAt)
    XCTAssertEqual(tab.liveState.displayedLoadProgress, 1)
    XCTAssertFalse(tab.liveState.displaysLoading)
  }
}
