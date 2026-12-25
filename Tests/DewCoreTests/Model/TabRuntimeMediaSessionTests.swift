import XCTest
@testable import DewCore

/// A page's media session in the runtime: mirrored into its live state with its times, the ✕ on its card, its controls,
/// and the paused page that stays loaded.
@MainActor
final class TabRuntimeMediaSessionTests: XCTestCase {
  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var now = Date(timeIntervalSinceReferenceDate: 2_000_000)

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("rtm-"))!),
                             effects: RecordingEffects())
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences,
                         history: HistoryStore(database: try AppDatabase.inMemory()))
    runtime.linkClickModifiers = { [] }
    runtime.mediaNow = { [unowned self] in self.now }
  }

  private func openTab(_ url: String = "https://music.test/") -> BrowserTab {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    return tab
  }

  private func mock(_ tab: BrowserTab) -> MockBrowserHandle { runtime.browser(for: tab) as! MockBrowserHandle }

  func testASessionIsMirroredWithWhenItStartedAndPaused() {
    let tab = openTab()
    let live = tab.liveState
    XCTAssertNil(live.mediaSession)
    XCTAssertTrue(runtime.mediaSessionPages.tabIDs.isEmpty)

    let started = now
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "Song", artist: "Band", canGoNext: true))
    XCTAssertEqual(live.mediaSession, PageMediaSession(isPlaying: true, title: "Song", artist: "Band", canGoNext: true))
    XCTAssertEqual(live.mediaStartedAt, started)
    XCTAssertNil(live.mediaPausedAt)
    XCTAssertEqual(runtime.mediaSessionPages.tabIDs, [tab.id])

    // A new title while it plays: the same start.
    now += 60
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "Next song", artist: "Band", canGoNext: true))
    XCTAssertEqual(live.mediaStartedAt, started)

    let pausedAt = now
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: false, title: "Next song", artist: "Band", canGoNext: true))
    XCTAssertEqual(live.mediaPausedAt, pausedAt)
    XCTAssertEqual(live.mediaStartedAt, started)

    now += 10
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "Next song", artist: "Band", canGoNext: true))
    XCTAssertEqual(live.mediaStartedAt, now, "played again: the latest to start")
    XCTAssertNil(live.mediaPausedAt)

    mock(tab).simulateMediaSession(nil)
    XCTAssertNil(live.mediaSession)
    XCTAssertNil(live.mediaStartedAt)
    XCTAssertTrue(runtime.mediaSessionPages.tabIDs.isEmpty)
  }

  func testTheCardsButtonsReachThePage() {
    let tab = openTab()
    runtime.mediaControl(.pause, of: tab)
    XCTAssertEqual(mock(tab).mediaControls, [], "no session: nothing to ask")
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true))
    runtime.mediaControl(.pause, of: tab)
    runtime.mediaControl(.next, of: tab)
    XCTAssertEqual(mock(tab).mediaControls, [.pause, .next])
    XCTAssertEqual(tab.liveState.mediaSession?.isPlaying, false)
  }

  func testAHiddenCardComesBackOnlyWhenThePageIsPlayedAgainAfterAPause() {
    let tab = openTab()
    let live = tab.liveState
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "One"))
    live.mediaDismissed = true

    // The next track, with or without a gap, isn't a person's play.
    now += 180
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "Two"))
    mock(tab).simulateMediaSession(nil)
    now += 1
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "Three"))
    XCTAssertTrue(live.mediaDismissed)

    // Nor a blip of a pause (a seek, a stall the page reports as one).
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: false, title: "Three"))
    now += 1
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "Three"))
    XCTAssertTrue(live.mediaDismissed)

    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: false, title: "Three"))
    now += TabRuntime.mediaDismissalPause
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "Three"))
    XCTAssertFalse(live.mediaDismissed, "paused, then played again")
  }

  /// ✕ pauses the page; a player that empties itself once paused (its session gone), then is played by a person after
  /// a while, brings the card back: the time of its pause outlives the empty spell.
  func testAHiddenCardComesBackWhenAPlayerThatEmptiedItselfIsPlayedAgain() {
    let tab = openTab()
    let live = tab.liveState
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "One"))
    runtime.dismissMedia(of: tab)
    XCTAssertTrue(live.mediaDismissed)
    XCTAssertEqual(mock(tab).mediaControls, [.pause], "✕ pauses the page")
    XCTAssertEqual(live.mediaPausedAt, now, "dated as ✕ pauses it")
    now += 1
    // Emptied as it paused: the page reports no paused session in between.
    mock(tab).simulateMediaSession(nil)
    XCTAssertNotNil(live.mediaPausedAt, "still known when it was paused for its ✕")
    now += TabRuntime.mediaDismissalPause
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "One"))
    XCTAssertFalse(live.mediaDismissed, "played again after a pause: the card may show")
  }

  /// ✕ on a session that isn't playing (YouTube's gap between an ad and the video, shown paused): the page is still asked
  /// to pause, and the pause is dated now, so the next item playing at once doesn't bring the card back.
  func testHidingAPausedCardStillAsksThePageToPauseAndDatesIt() {
    let tab = openTab()
    let live = tab.liveState
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: false, title: "Ad"))
    now += 5
    runtime.dismissMedia(of: tab)
    XCTAssertEqual(mock(tab).mediaControls, [.pause])
    XCTAssertEqual(live.mediaPausedAt, now)
    now += 1
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true, title: "Video"))
    XCTAssertTrue(live.mediaDismissed, "what followed at once isn't a person's play")
  }

  func testAnotherDocumentForgetsTheHiddenCard() {
    let tab = openTab()
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true))
    tab.liveState.mediaDismissed = true
    mock(tab).load(URL(string: "https://music.test/other")!)
    XCTAssertNil(tab.liveState.mediaSession)
    XCTAssertFalse(tab.liveState.mediaDismissed)
  }

  func testAClosedOrFreedPagesSessionIsGone() {
    let tab = openTab()
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: false))
    XCTAssertEqual(runtime.mediaSessionPages.tabIDs, [tab.id])
    runtime.unload(tab)
    XCTAssertNil(tab.liveState.mediaSession)
    XCTAssertNil(tab.liveState.mediaPausedAt)
    XCTAssertTrue(runtime.mediaSessionPages.tabIDs.isEmpty)
  }

  /// A page in Picture in Picture whose browser closes by itself (its process, the page's own close): nothing stays listed
  /// as floating, which would stop automatic Picture in Picture until a relaunch.
  func testAClosedPageLeavesNoPictureInPictureListed() {
    let tab = openTab()
    mock(tab).simulatePictureInPicture(true)
    XCTAssertEqual(runtime.pictureInPictureTabIDs, [tab.id])
    mock(tab).close(force: true)
    XCTAssertTrue(runtime.pictureInPictureTabIDs.isEmpty)
    XCTAssertFalse(tab.liveState.isInPictureInPicture)

    let freed = openTab("https://video.test/")
    mock(freed).simulatePictureInPicture(true)
    runtime.unload(freed)
    XCTAssertTrue(runtime.pictureInPictureTabIDs.isEmpty, "unloaded too")
  }

  func testAPausedPageStaysLoadedForAWhile() {
    let now = Date()
    let old = now.addingTimeInterval(-13 * 3600)
    let justPaused = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: old, isVisible: false,
                                                pausedMediaSince: now.addingTimeInterval(-60))
    let longPaused = SuspensionPolicy.Candidate(id: UUID(), lastAccessed: old, isVisible: false,
                                                pausedMediaSince: now.addingTimeInterval(-SuspensionPolicy.pausedMediaKeep))
    let suspended = Set(SuspensionPolicy.tabsToSuspend([justPaused, longPaused], now: now))
    XCTAssertFalse(suspended.contains(justPaused.id), "pressing pause doesn't free the page")
    XCTAssertTrue(suspended.contains(longPaused.id))
    // Only automatic suspension waits for it: a closed window's page and memory pressure don't.
    XCTAssertNil(SuspensionPolicy.closedWindowKeepReason(justPaused))
    XCTAssertNil(SuspensionPolicy.pressureKeepReason(justPaused, level: .warning))
  }

  func testThePausedPagesCandidateSaysSinceWhen() throws {
    let tab = openTab()
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: true))
    XCTAssertNil(runtime.suspensionCandidates.first { $0.id == tab.id }?.pausedMediaSince)
    now += 5
    mock(tab).simulateMediaSession(PageMediaSession(isPlaying: false))
    XCTAssertEqual(try XCTUnwrap(runtime.suspensionCandidates.first { $0.id == tab.id }).pausedMediaSince, now)
    // Its card closed with ✕: the page isn't kept for it.
    tab.liveState.mediaDismissed = true
    XCTAssertNil(try XCTUnwrap(runtime.suspensionCandidates.first { $0.id == tab.id }).pausedMediaSince)
  }
}
