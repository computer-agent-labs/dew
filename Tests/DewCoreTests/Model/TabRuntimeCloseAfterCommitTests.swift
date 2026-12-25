import XCTest
@testable import DewCore

/// A closed page's browser closes after the window's commit (`TabRuntime.unload(_:afterCommit:)`): the page is forgotten
/// at once, its browser hidden and muted at once, and closed only when the closes run; a page reopened before then gets a
/// browser of its own, which the late close never touches. Off (the default, `DEW_CLOSE_UNLOAD_NOW=1` in the app): closed
/// in the unload, as before.
@MainActor
final class TabRuntimeCloseAfterCommitTests: XCTestCase {
  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("rtc-"))!),
                             effects: RecordingEffects())
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences,
                         history: HistoryStore(database: try AppDatabase.inMemory()))
    runtime.linkClickModifiers = { [] }
    runtime.closesBrowsersAfterCommit = true
  }

  private func openShownTab(_ url: String = "https://video.test/") -> (BrowserTab, MockBrowserHandle) {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    let handle = runtime.ensureBrowser(for: tab) as! MockBrowserHandle
    runtime.setVisibleTabs([tab])
    return (tab, handle)
  }

  private func close(_ tab: BrowserTab) {
    tab.liveState.pendingDeletion = true
    runtime.unload(tab, afterCommit: true)
  }

  func testAClosedPagesBrowserIsHiddenAndMutedAtOnceAndClosedOnlyWhenTheClosesRun() {
    let (tab, handle) = openShownTab()
    handle.simulateMediaSession(PageMediaSession(isPlaying: true))
    XCTAssertTrue(handle.isVisible)
    XCTAssertTrue(tab.liveState.isAudible)
    close(tab)
    // Forgotten at once, as before.
    XCTAssertNil(runtime.browser(for: tab))
    XCTAssertFalse(runtime.visibleTabIDs.contains(tab.id))
    XCTAssertFalse(tab.liveState.hasBrowser)
    XCTAssertFalse(tab.liveState.isAudible)
    XCTAssertNil(tab.liveState.mediaSession)
    XCTAssertTrue(runtime.mediaSessionPages.tabIDs.isEmpty)
    XCTAssertNil(handle.view.superview)
    // Neither seen nor heard in the gap, and not closed yet.
    XCTAssertFalse(handle.isVisible)
    XCTAssertTrue(handle.state.isMuted)
    XCTAssertFalse(handle.isClosed)
    XCTAssertEqual(runtime.closesWaitingForCommit, 1)
    // What the browser still says in the gap reaches no page.
    handle.simulateMediaSession(PageMediaSession(isPlaying: true))
    XCTAssertNil(tab.liveState.mediaSession)
    XCTAssertFalse(tab.liveState.isAudible)
    XCTAssertTrue(runtime.mediaSessionPages.tabIDs.isEmpty)
    runtime.runClosesAfterCommit()
    XCTAssertTrue(handle.isClosed)
    XCTAssertEqual(runtime.closesWaitingForCommit, 0)
    XCTAssertEqual(runtime.closesRunAfterCommit, 1)
    XCTAssertNil(engine.browsers[handle.id], "no browser left behind")
  }

  func testAPageReopenedBeforeTheClosesRunKeepsItsNewBrowser() {
    let (tab, old) = openShownTab()
    close(tab)
    // Undo: back in its list, shown again before the commit.
    tab.liveState.pendingDeletion = false
    let reopened = runtime.ensureBrowser(for: tab) as! MockBrowserHandle
    runtime.setVisibleTabs([tab])
    XCTAssertFalse(reopened === old, "a browser of its own, at its URL")
    XCTAssertEqual(reopened.loadedURLs.last?.host(), "video.test")
    runtime.runClosesAfterCommit()
    XCTAssertTrue(old.isClosed)
    XCTAssertFalse(reopened.isClosed, "the late close is the old browser's only")
    XCTAssertTrue(runtime.browser(for: tab) === reopened)
    XCTAssertTrue(tab.liveState.hasBrowser)
    XCTAssertTrue(runtime.visibleTabIDs.contains(tab.id))
    XCTAssertTrue(reopened.isVisible)
    XCTAssertFalse(reopened.state.isMuted)
  }

  func testCloseAfterCloseInTheSameTurnLeavesNoBrowserBehind() {
    let pages = (0..<5).map { openShownTab("https://p\($0).test/") }
    for (tab, _) in pages { close(tab) }
    XCTAssertEqual(runtime.closesWaitingForCommit, 5)
    XCTAssertTrue(pages.allSatisfy { !$0.1.isClosed })
    runtime.runClosesAfterCommit()
    XCTAssertTrue(pages.allSatisfy { $0.1.isClosed })
    XCTAssertTrue(engine.browsers.isEmpty)
    XCTAssertEqual(runtime.loadedTabCount, 0)
  }

  func testTheClosesRunAfterTheRunLoopsPassAndWaitWhileHeld() {
    var held = 1
    runtime.holdsClosesAfterCommit = {
      defer { held -= 1 }
      return held > 0
    }
    let (tab, handle) = openShownTab()
    close(tab)
    XCTAssertFalse(handle.isClosed, "not inside the close")
    let deadline = Date().addingTimeInterval(2)
    while !handle.isClosed, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    XCTAssertTrue(handle.isClosed, "closed by the observer once the hold let go")
    XCTAssertLessThanOrEqual(held, 0, "the hold was asked")
    XCTAssertEqual(runtime.closesWaitingForCommit, 0)
  }

  func testOffTheBrowserClosesInTheUnload() {
    runtime.closesBrowsersAfterCommit = false
    let (tab, handle) = openShownTab()
    close(tab)
    XCTAssertTrue(handle.isClosed)
    XCTAssertEqual(runtime.closesWaitingForCommit, 0)
  }

  func testAnUnloadThatIsNoCloseStillClosesAtOnce() {
    let (tab, handle) = openShownTab()
    runtime.unload(tab)
    XCTAssertTrue(handle.isClosed, "suspension, a profile move: as before")
  }
}
