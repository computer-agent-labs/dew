import XCTest
@testable import DewCore

/// A page's HTML fullscreen as the shell sees it: `isFullscreen` follows the engine, and `fullscreenExitPending` (set
/// when the shell lets the page's fullscreen window go) holds until the engine reports the page out of fullscreen, so
/// the page gets no new window in between.
@MainActor
final class HTMLFullscreenStateTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!

  override func setUp() async throws {
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let prefs = Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("fs-"))!)
    actions = BrowserActions(library: library, preferences: prefs)
    runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions, preferences: prefs, history: nil)
  }

  private func open() throws -> (BrowserTab, MockBrowserHandle) {
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://example.com/video")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    return (tab, try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle))
  }

  func testExitPendingHoldsUntilTheEngineReportsThePageOutOfFullscreen() throws {
    let (tab, page) = try open()
    page.simulateHTMLFullscreen(true)
    XCTAssertTrue(tab.liveState.isFullscreen)
    tab.liveState.fullscreenExitPending = true
    page.simulateHTMLFullscreen(true)
    XCTAssertTrue(tab.liveState.fullscreenExitPending, "still fullscreen: still pending")
    page.exitFullscreen()
    XCTAssertFalse(tab.liveState.isFullscreen)
    XCTAssertFalse(tab.liveState.fullscreenExitPending, "the page confirmed it left: it may go full screen again")
  }

  func testUnloadingThePageClearsItsFullscreen() throws {
    let (tab, page) = try open()
    page.simulateHTMLFullscreen(true)
    tab.liveState.fullscreenExitPending = true
    runtime.unload(tab)
    XCTAssertFalse(tab.liveState.isFullscreen)
    XCTAssertFalse(tab.liveState.fullscreenExitPending)
  }

  /// WebKit's fullscreen: its own window shows the page, so the page is in a fullscreen window (the shell opens none of
  /// its own, and the page counts as shown) from the start of the way in until that window has given the page back.
  func testTheEnginesOwnFullscreenWindowIsTheFullscreenWindowUntilItGaveThePageBack() throws {
    let (tab, page) = try open()
    page.simulateOwnFullscreenWindow(fullscreen: true, window: true)
    XCTAssertTrue(tab.liveState.isFullscreen)
    XCTAssertTrue(tab.liveState.inFullscreenWindow && tab.liveState.inEngineFullscreenWindow, "in the engine's window from the way in")
    XCTAssertEqual(runtime.suspensionCandidates.first { $0.id == tab.id }?.inFullscreenWindow, true, "shown there: never freed")
    page.simulateOwnFullscreenWindow(fullscreen: false, window: true)
    XCTAssertFalse(tab.liveState.isFullscreen)
    XCTAssertTrue(tab.liveState.inFullscreenWindow, "still in it while it takes the page back")
    page.simulateOwnFullscreenWindow(fullscreen: false, window: false)
    XCTAssertFalse(tab.liveState.inFullscreenWindow || tab.liveState.inEngineFullscreenWindow, "back in its pane")
  }

  /// The shell's own window (Chromium's fullscreen) is the shell's to clear: the engine's reports leave it alone.
  func testAPageInTheShellsFullscreenWindowKeepsItThroughTheEnginesReports() throws {
    let (tab, page) = try open()
    page.simulateHTMLFullscreen(true)
    tab.liveState.inFullscreenWindow = true
    page.simulateHTMLFullscreen(true)
    XCTAssertTrue(tab.liveState.inFullscreenWindow)
    XCTAssertFalse(tab.liveState.inEngineFullscreenWindow)
  }

  func testUnloadingAPageInTheEnginesWindowTakesItOutOfThatWindow() throws {
    let (tab, page) = try open()
    page.simulateOwnFullscreenWindow(fullscreen: true, window: true)
    runtime.unload(tab)
    XCTAssertFalse(tab.liveState.inFullscreenWindow || tab.liveState.inEngineFullscreenWindow)
  }
}
