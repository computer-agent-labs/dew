import XCTest
@testable import DewCore

/// The error card retrying by itself (`ErrorAutoRetry`): Chrome's gaps, only pages on screen, never a
/// POST or an error a retry can't fix, at once when the connection comes back, and the card kept while it tries.
@MainActor
final class ErrorAutoRetryTests: XCTestCase {
  private let refused = LoadError(code: -102, description: "ERR_CONNECTION_REFUSED", failedURL: URL(string: "https://down.test/a"))
  private var scheduler: ManualScheduler!
  private var pages: [UUID: ErrorAutoRetry.Page] = [:]
  private var tries: [UUID] = []
  /// What a try does to the page right away (the engine's notifications, which can come before `retry` returns).
  private var onTry: ((UUID) -> Void)?
  private var retry: ErrorAutoRetry!
  private let id = UUID()

  override func setUp() async throws {
    scheduler = ManualScheduler()
    pages = [:]
    tries = []
    onTry = nil
    retry = ErrorAutoRetry(scheduler: scheduler, page: { [unowned self] in self.pages[$0] }, retry: { [unowned self] id in
      self.tries.append(id)
      self.onTry?(id)
      return true
    })
  }

  private func failed(_ error: LoadError? = nil, visible: Bool = true) {
    pages[id] = ErrorAutoRetry.Page(error: error ?? refused, busy: false, visible: visible)
    retry.refresh(id)
  }

  /// The try that just went out loads, then fails again (the error stays the same).
  private func tryFails() {
    pages[id]?.busy = true
    retry.refresh(id)
    pages[id]?.busy = false
    retry.refresh(id)
  }

  private func advance(_ seconds: Double) { scheduler.advance(by: .milliseconds(Int(seconds * 1000))) }

  func testWhatIsRetried() {
    XCTAssertTrue(ErrorAutoRetry.retries(refused))
    // Chrome's rule: any failure but the few it leaves alone. -113: a handshake the server got wrong (a device whose
    // HTTPS isn't up yet); -324: a server that closed without an answer; -300: Chrome retries it too.
    for code in [-106, -21, -7, -118, -102, -101, -105, -113, -324, -300] {
      XCTAssertTrue(ErrorAutoRetry.retries(LoadError(code: code, description: "", failedURL: URL(string: "http://a.test/"))), "\(code)")
    }
    XCTAssertFalse(ErrorAutoRetry.retries(LoadError(code: -102, description: "", failedURL: URL(string: "https://a.test/"), isPost: true)),
                   "never a form sent with POST")
    XCTAssertFalse(ErrorAutoRetry.retries(LoadError(code: -202, description: "ERR_CERT_AUTHORITY_INVALID", failedURL: URL(string: "https://a.test/"))),
                   "a certificate error isn't fixed by a reload")
    XCTAssertFalse(ErrorAutoRetry.retries(LoadError(code: -22, description: "ERR_BLOCKED_BY_ADMINISTRATOR", failedURL: URL(string: "https://a.test/"))),
                   "a page Dew blocks stays blocked")
    XCTAssertFalse(ErrorAutoRetry.retries(LoadError(code: -107, description: "ERR_SSL_PROTOCOL_ERROR", failedURL: URL(string: "https://a.test/"))))
    XCTAssertFalse(ErrorAutoRetry.retries(LoadError(code: -6, description: "ERR_FILE_NOT_FOUND", failedURL: URL(string: "file:///x"))))
    XCTAssertFalse(ErrorAutoRetry.retries(LoadError(code: -102, description: "", failedURL: URL(string: "ftp://a.test/"))), "http(s) only")
    XCTAssertFalse(ErrorAutoRetry.retries(LoadError(code: -102, description: "", failedURL: nil)))
  }

  func testChromesGapsThenItStops() {
    failed()
    let gaps: [Double] = [1, 5, 30, 60, 300, 600, 1800]
    for (n, gap) in gaps.enumerated() {
      advance(gap - 0.01)
      XCTAssertEqual(tries.count, n, "try \(n + 1) not before \(gap) s")
      advance(0.01)
      XCTAssertEqual(tries.count, n + 1, "try \(n + 1) after \(gap) s")
      XCTAssertEqual(retry.tries(for: id), n + 1)
      tryFails()
    }
    advance(24 * 3600)
    XCTAssertEqual(tries.count, 7, "seven tries, then the card waits for Try Again")
    XCTAssertFalse(retry.isScheduled(id))
    XCTAssertEqual(scheduler.pendingCount, 0)
  }

  func testNoTryWhileOneIsOut() {
    failed()
    advance(1)
    XCTAssertEqual(tries.count, 1)
    advance(9)
    XCTAssertEqual(tries.count, 1, "the try hasn't started loading yet: no other")
    pages[id]?.busy = true
    retry.refresh(id)
    advance(120)
    XCTAssertEqual(tries.count, 1, "loading (a server that's slow to say no): no other")
    pages[id]?.busy = false
    retry.refresh(id)
    advance(4.99)
    XCTAssertEqual(tries.count, 1)
    advance(0.01)
    XCTAssertEqual(tries.count, 2, "the next gap from the failure")
  }

  func testATryThatNeverStartsIsGivenUp() {
    failed()
    advance(1)
    XCTAssertEqual(tries.count, 1)
    advance(10)   // never loaded: given up, the next gap runs
    advance(5)
    XCTAssertEqual(tries.count, 2)
  }

  /// The engine coalesces its notifications: a fast failure can come with no loading seen in between, only the error
  /// again and one more failure counted. The next gap then runs from it, not after the 10 s give-up.
  func testATryWhoseLoadingIsNeverSeenEndsWithItsFailure() {
    failed()
    advance(1)
    XCTAssertEqual(tries.count, 1)
    pages[id]?.failures += 1   // failed again, in one coalesced notification
    retry.refresh(id)
    XCTAssertTrue(retry.isScheduled(id), "the next gap runs at once")
    advance(5)
    XCTAssertEqual(tries.count, 2, "5 s after the failure, not 15")
  }

  func testATryThatFailsAtOnceStillSchedulesTheNext() {
    onTry = { [unowned self] _ in self.tryFails() }   // the mock engine's synchronous failure
    failed()
    advance(1)
    advance(5)
    advance(30)
    XCTAssertEqual(tries.count, 3)
  }

  func testOnlyPagesOnScreenWithTheirCard() {
    failed(visible: false)
    advance(3600)
    XCTAssertTrue(tries.isEmpty, "a hidden page isn't retried")
    pages[id]?.visible = true
    retry.refreshAll()
    advance(1)
    XCTAssertEqual(tries.count, 1, "shown: the current gap starts then")
    tryFails()
    advance(2)
    pages[id]?.visible = false
    retry.refreshAll()
    advance(3600)
    XCTAssertEqual(tries.count, 1, "hidden again: paused")
    pages[id]?.visible = true
    retry.refreshAll()
    advance(4.99)
    XCTAssertEqual(tries.count, 1, "the paused gap starts over (Chrome's resume)")
    advance(0.01)
    XCTAssertEqual(tries.count, 2)
  }

  func testNeverAPostNorAnErrorARetryCantFix() {
    failed(LoadError(code: -102, description: "", failedURL: URL(string: "https://a.test/form"), isPost: true))
    advance(3600)
    failed(LoadError(code: -202, description: "", failedURL: URL(string: "https://a.test/")))
    advance(3600)
    XCTAssertTrue(tries.isEmpty)
    XCTAssertFalse(retry.tracks(id))
  }

  func testAnotherErrorStartsTheCountOver() {
    failed()
    advance(1)
    tryFails()
    advance(5)
    tryFails()
    XCTAssertEqual(retry.tries(for: id), 2)
    failed(LoadError(code: -106, description: "ERR_INTERNET_DISCONNECTED", failedURL: refused.failedURL))
    XCTAssertEqual(retry.tries(for: id), 0, "another error: Chrome's count starts over")
    advance(1)
    XCTAssertEqual(tries.count, 3, "1 s again")
  }

  func testACommitEndsIt() {
    failed()
    advance(1)
    pages[id] = ErrorAutoRetry.Page(error: nil, busy: true, visible: true)   // committed
    retry.refresh(id)
    XCTAssertFalse(retry.tracks(id))
    advance(3600)
    XCTAssertEqual(tries.count, 1)
  }

  func testAnotherNavigationPausesIt() {
    failed()
    pages[id]?.busy = true   // the user typed another address
    retry.refresh(id)
    advance(3600)
    XCTAssertTrue(tries.isEmpty)
  }

  func testOfflinePausesAndTheConnectionComingBackTriesAtOnce() {
    let hidden = UUID()
    failed()
    pages[hidden] = ErrorAutoRetry.Page(error: refused, busy: false, visible: false)
    retry.refresh(hidden)
    retry.setOnline(false)
    advance(3600)
    XCTAssertTrue(tries.isEmpty, "offline: no timed tries")
    retry.setOnline(true)
    XCTAssertEqual(tries, [id], "at once for the page on screen; not a hidden one")
    XCTAssertEqual(retry.tries(for: id), 0, "not counted against the seven")
    tryFails()
    advance(1)
    XCTAssertEqual(tries.filter { $0 == id }.count, 2, "then the gaps go on")
    retry.setOnline(true)
    XCTAssertEqual(tries.count, 2, "online again without going offline: nothing")
  }

  /// A local page's server answers again (`ErrorPageView`'s port check): the try goes now, through the same retries, so the
  /// card's own retry and the check never reload at once.
  func testTheServerComingBackTriesAtOnceButNotOverATry() {
    failed()
    advance(1)
    XCTAssertEqual(tries.count, 1, "the first gap's try")
    XCTAssertFalse(retry.retryNow(id), "a try is out: no second one")
    tryFails()
    XCTAssertTrue(retry.isScheduled(id), "the next gap waits")
    XCTAssertTrue(retry.retryNow(id))
    XCTAssertEqual(tries.count, 2, "at once, not after the gap")
    XCTAssertFalse(retry.isScheduled(id), "the gap's timer is gone")
    let hidden = UUID()
    pages[hidden] = ErrorAutoRetry.Page(error: refused, busy: false, visible: false)
    retry.refresh(hidden)
    XCTAssertFalse(retry.retryNow(hidden), "not for a page off screen")
  }

  func testGoneIsForgotten() {
    failed()
    pages[id] = nil
    retry.refresh(id)
    XCTAssertFalse(retry.tracks(id))
    XCTAssertEqual(scheduler.pendingCount, 0)
  }
}

/// Through `TabRuntime` and the mock engine (`MockBrowserEngine.unreachableHosts`): the card stays through the tries and
/// goes when the server is back.
@MainActor
final class ErrorAutoRetryRuntimeTests: XCTestCase {
  private var engine: MockBrowserEngine!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var ws: Workspace!
  private var scheduler: ManualScheduler!

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("retry-"))!),
                             effects: RecordingEffects())
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil)
    scheduler = ManualScheduler()
    runtime.errorRetry.scheduler = scheduler
  }

  private func failingTab(visible: Bool = true) throws -> BrowserTab {
    engine.unreachableHosts = ["down.test"]
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://down.test/page")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    if visible { runtime.setVisibleTabs([tab]) }
    return tab
  }

  func testTheCardStaysThroughTheTriesAndGoesWhenTheServerIsBack() async throws {
    var commits = 0
    runtime.onDocumentLoadStarted = { _, _ in commits += 1 }
    let tab = try failingTab()
    let mock = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    XCTAssertEqual(tab.liveState.loadState.error?.code, -102, "the card")
    scheduler.advance(by: .seconds(1))
    scheduler.advance(by: .seconds(5))
    XCTAssertEqual(mock.retryCount, 2)
    XCTAssertEqual(mock.reloadCount, 0, "never a plain reload (it would clear the card)")
    XCTAssertEqual(tab.liveState.loadState.error?.code, -102, "the card is still there, the pill full, Reload shown")
    XCTAssertFalse(tab.liveState.displaysLoading)
    XCTAssertEqual(commits, 0)

    engine.unreachableHosts = []
    scheduler.advance(by: .seconds(30))
    XCTAssertEqual(mock.retryCount, 3)
    XCTAssertEqual(commits, 1, "the page committed")
    XCTAssertNotNil(tab.liveState.loadState.error, "the card stays until the page drew under it")
    await pageDrewUnderCard(tab)
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil), "the card went")
    XCTAssertFalse(runtime.errorRetry.tracks(tab.id))
    XCTAssertEqual(scheduler.pendingCount, 0)
  }

  /// A page in a minimized window, on another desktop, or while the app is hidden is in `visibleTabIDs` but not on
  /// screen: no retry, also when the connection comes back, until it shows.
  func testAPageOffScreenWaitsUntilItsWindowShows() throws {
    var onScreen = false
    runtime.isOnScreen = { _ in onScreen }
    let tab = try failingTab()
    let mock = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    scheduler.advance(by: .seconds(600))
    XCTAssertEqual(mock.retryCount, 0, "minimized: no timed retry")
    runtime.errorRetry.setOnline(false)
    runtime.errorRetry.setOnline(true)
    XCTAssertEqual(mock.retryCount, 0, "nor one when the connection comes back")
    onScreen = true
    runtime.errorRetry.refreshAll()   // the window came back (the app re-checks on these notifications)
    scheduler.advance(by: .seconds(1))
    XCTAssertEqual(mock.retryCount, 1)
  }

  /// A page in a mini-window shows Dew's card there and retries as a pane's does, on both engines: the card takes its
  /// view out of the window, so Chromium's own error page under it doesn't retry as well.
  func testAMiniWindowsPageRetriesAsAPanesDoes() throws {
    let tab = try failingTab()
    tab.liveState.miniWindowID = UUID()
    let mock = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    XCTAssertEqual(mock.pageEngine, .chromium)
    scheduler.advance(by: .seconds(1))
    XCTAssertEqual(mock.retryCount, 1, "Chrome's 1 s try")
    scheduler.advance(by: .seconds(4.9))
    XCTAssertEqual(mock.retryCount, 1)
    scheduler.advance(by: .seconds(0.1))
    XCTAssertEqual(mock.retryCount, 2, "then its 5 s gap")
    XCTAssertEqual(tab.liveState.loadState.error?.code, -102, "the card stays through the tries")
  }

  func testAHiddenPageWaitsUntilShown() throws {
    let tab = try failingTab(visible: false)
    let mock = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    scheduler.advance(by: .seconds(600))
    XCTAssertEqual(mock.retryCount, 0)
    runtime.setVisibleTabs([tab])
    scheduler.advance(by: .seconds(1))
    XCTAssertEqual(mock.retryCount, 1)
  }

  func testTheConnectionComingBackTriesAtOnce() async throws {
    let tab = try failingTab()
    let mock = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    runtime.errorRetry.setOnline(false)
    scheduler.advance(by: .seconds(600))
    XCTAssertEqual(mock.retryCount, 0)
    engine.unreachableHosts = []
    runtime.errorRetry.setOnline(true)
    XCTAssertEqual(mock.retryCount, 1)
    await pageDrewUnderCard(tab)
    XCTAssertEqual(tab.liveState.loadState, .loaded(nil))
  }

  /// The pane puts the page's view under its held card (`TabRuntime.errorHoldShown`) and the page answers that it drew.
  private func pageDrewUnderCard(_ tab: BrowserTab) async {
    runtime.errorHoldShown(tab)
    for _ in 0..<20 { await Task.yield() }
  }

  func testClosingThePageForgetsIt() throws {
    let tab = try failingTab()
    XCTAssertTrue(runtime.errorRetry.tracks(tab.id))
    runtime.unload(tab)
    XCTAssertFalse(runtime.errorRetry.tracks(tab.id))
    XCTAssertEqual(scheduler.pendingCount, 0)
  }
}
