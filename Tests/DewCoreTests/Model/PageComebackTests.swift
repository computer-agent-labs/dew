import XCTest
@testable import DewCore

/// A page freed to save memory comes back with its last picture (`PageComebacks`, `PagePictures`): the
/// pictures' budget and order, never a private page's, gone when the page closes; when they're taken; the comeback's
/// picture, its hand-over, and the cases that show none.
@MainActor
final class PageComebackTests: XCTestCase {
  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var comebacks: PageComebacks!
  private var clock: TimeInterval = 10_000
  /// The fade's end and a probe's second ask.
  private var scheduler: ManualScheduler!

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("cb-"))!),
                             effects: RecordingEffects())
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences,
                         history: HistoryStore(database: try AppDatabase.inMemory()))
    comebacks = runtime.comebacks
    comebacks.usesTimer = false
    comebacks.needsWindow = false
    scheduler = ManualScheduler()
    comebacks.scheduler = scheduler
    comebacks.now = { [unowned self] in self.clock }
    PageComebacks.noteInput(.key, at: clock - 100)
  }

  private func openTab(_ url: String, in workspace: Workspace? = nil) -> BrowserTab {
    let tab = actions.createTab(in: workspace ?? ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    return tab
  }

  private func mock(_ tab: BrowserTab) -> MockBrowserHandle { runtime.browser(for: tab) as! MockBrowserHandle }

  /// The hand-over's fade runs to its end.
  private func fadeOut() { scheduler.advance(by: .seconds(comebacks.timing.fade + 0.05)) }

  private func settle() async {
    for _ in 0..<5 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(20))
  }

  /// Shows `tab` alone and lets it settle until its picture is taken.
  private func showAndCapture(_ tab: BrowserTab) async {
    runtime.setVisibleTabs([tab])
    comebacks.check()
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
  }

  private func picture(_ bytes: Int, url: String = "https://a.test/", atTop: Bool = true) -> ComebackPicture {
    ComebackPicture(jpeg: Data(repeating: 1, count: bytes), pixelSize: CGSize(width: 1600, height: 1200),
                pointSize: CGSize(width: 800, height: 600), url: URL(string: url)!, atTop: atTop)
  }

  // MARK: The pictures' budget

  func testPicturesStayWithinTheirBudgetTheLeastRecentlyShownGoingFirst() {
    let pictures = PagePictures(budget: 1_000)
    let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
    pictures.store(picture(400), for: a, isPrivate: false)
    pictures.store(picture(400), for: b, isPrivate: false)
    XCTAssertEqual(pictures.totalBytes, 800)
    pictures.touch(a)  // a shown again: b is now the least recently shown
    pictures.store(picture(400), for: c, isPrivate: false)
    XCTAssertNil(pictures.picture(for: b), "over the budget: the least recently shown goes")
    XCTAssertNotNil(pictures.picture(for: a))
    XCTAssertEqual(pictures.ids, [a, c])
    XCTAssertEqual(pictures.totalBytes, 800)
    // A newer picture of the same page replaces its older one.
    pictures.store(picture(300), for: a, isPrivate: false)
    XCTAssertEqual(pictures.totalBytes, 700)
    XCTAssertEqual(pictures.ids, [c, a])
    // One larger than the whole budget isn't kept (and nothing goes for it).
    pictures.store(picture(1_001), for: d, isPrivate: false)
    XCTAssertNil(pictures.picture(for: d))
    XCTAssertEqual(pictures.count, 2)
    // A smaller budget trims at once.
    pictures.budget = 400
    XCTAssertEqual(pictures.ids, [a])
    pictures.remove(a)
    XCTAssertEqual(pictures.totalBytes, 0)
  }

  func testAPrivatePagesPictureIsNeverKept() {
    let pictures = PagePictures()
    let id = UUID()
    pictures.store(picture(100), for: id, isPrivate: false)
    pictures.store(picture(100), for: id, isPrivate: true)
    XCTAssertNil(pictures.picture(for: id), "a private page's isn't kept, and its earlier one goes")
    XCTAssertEqual(pictures.totalBytes, 0)
  }

  // MARK: When pictures are taken

  func testAShownPageGetsOnePictureOnceItSettlesThenOnlyAfterAMeaningfulChange() async {
    let page = openTab("https://a.test/")
    runtime.setVisibleTabs([page])
    comebacks.check()
    XCTAssertEqual(mock(page).pictureCaptures, 0, "just shown: not settled yet")
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 1, "a shown page with no picture gets one once settled")
    let kept = comebacks.pictures.picture(for: page.id)
    XCTAssertEqual(kept?.url, page.url)
    XCTAssertEqual(kept?.atTop, true)
    XCTAssertEqual(kept?.pointSize, mock(page).view.bounds.size)

    // Sitting still (an animation, a ticker): nothing changed, no picture, however long.
    for _ in 0..<5 {
      clock += 30
      comebacks.check()
      await settle()
    }
    XCTAssertEqual(mock(page).pictureCaptures, 1, "a page sitting still: one picture per settle")
    // Typing and clicking hold captures back but aren't a change.
    PageComebacks.noteInput(.key, at: clock)
    PageComebacks.noteInput(.pointer, at: clock)
    clock += 5
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 1, "keys and clicks alone change nothing")
    // Hidden and shown again with nothing changed: no new picture.
    runtime.setVisibleTabs([])
    runtime.setVisibleTabs([page])
    clock += 5
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 1, "shown again unchanged: its picture stands")
    // Subframe load cycles on the already-loaded document: no new picture.
    mock(page).simulateLoading(true)
    clock += comebacks.timing.minInterval + 1
    comebacks.check()
    await settle()
    mock(page).simulateLoading(false)
    clock += comebacks.timing.minInterval + 1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 1, "subframe load cycles after main load don't trigger recaptures")

    // A scroll over it: once the person has been quiet a second, another.
    comebacks.scrolledOver(page.id)
    PageComebacks.noteInput(.scroll, at: clock)
    comebacks.check()
    XCTAssertEqual(mock(page).pictureCaptures, 1, "still scrolling")
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 2, "the scroll ended")
    // Another change within the minimum interval waits for it.
    mock(page).simulateScroll(fromTop: true)
    comebacks.scrolledOver(page.id)
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 2, "the last picture is under \(comebacks.timing.minInterval) s old")
    clock += comebacks.timing.minInterval
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 3)
    XCTAssertEqual(comebacks.pictures.picture(for: page.id)?.atTop, false, "taken scrolled from the top")
    // A navigation that finished: another.
    mock(page).load(URL(string: "https://a.test/two")!)
    clock += comebacks.timing.minInterval + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 4)
    XCTAssertEqual(comebacks.pictures.picture(for: page.id)?.url.absoluteString, "https://a.test/two")
    XCTAssertEqual(comebacks.stats.captures, 4)
  }

  func testNoPictureWhileThePersonDragsNorWhileThePagePlaysIsFullscreenOrCaptures() async {
    // Dragging: held until the button is up.
    let page = openTab("https://a.test/")
    var down = true
    comebacks.mouseIsDown = { down }
    runtime.setVisibleTabs([page])
    clock += 5
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 0, "a drag under way")
    down = false
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 1)

    // Playing video or audio: never, however it changes.
    for url in ["https://media.test/video", "https://media.test/audio"] {
      let playing = openTab(url)
      XCTAssertTrue(playing.liveState.hasVideo || playing.liveState.isAudible)
      runtime.setVisibleTabs([playing])
      for _ in 0..<3 {
        comebacks.scrolledOver(playing.id)
        clock += 10
        comebacks.check()
        await settle()
      }
      XCTAssertEqual(mock(playing).pictureCaptures, 0, "\(url): playing, no capture")
    }
    XCTAssertGreaterThan(comebacks.stats.heldBack, 0)

    // HTML fullscreen, then the camera: held back; once over, the next change gets one.
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    mock(other).simulateHTMLFullscreen(true)
    clock += 10
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(other).pictureCaptures, 0, "HTML fullscreen")
    mock(other).simulateHTMLFullscreen(false)
    mock(other).simulateCapture(camera: true)
    clock += 10
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(other).pictureCaptures, 0, "using the camera")
    mock(other).simulateCapture(camera: false)
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(other).pictureCaptures, 1, "over: its first picture")

    // Protected video (EME), paused: a capture would blank it on screen for a frame (Crunchyroll's player, 2026-11-02).
    let drm = openTab("https://c.test/")
    runtime.setVisibleTabs([drm])
    mock(drm).simulateProtectedVideo(true)
    XCTAssertFalse(drm.liveState.hasVideo, "paused: not playing")
    for _ in 0..<3 {
      comebacks.scrolledOver(drm.id)
      clock += 10
      comebacks.check()
      await settle()
    }
    XCTAssertEqual(mock(drm).pictureCaptures, 0, "protected video, paused")
    mock(drm).simulateProtectedVideo(false)
    comebacks.scrolledOver(drm.id)
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(drm).pictureCaptures, 1, "gone: its picture")
  }

  func testNoPictureWhileAPageLoadsBeforeItsMainContentNorForAHiddenPage() async {
    let loading = openTab("https://nocontent.test/")
    runtime.setVisibleTabs([loading])
    clock += 10
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(loading).pictureCaptures, 0, "loading, its main content not in yet")
    let hidden = openTab("https://b.test/")
    runtime.setVisibleTabs([])
    clock += 10
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(hidden).pictureCaptures, 0)
  }

  func testAPrivatePageNeverHasItsPictureTaken() async {
    let priv = actions.createWorkspace(title: "P", icon: "p", isPrivate: true)
    let page = openTab("https://secret.test/", in: priv)
    XCTAssertTrue(runtime.isPrivate(page))
    await showAndCapture(page)
    clock += 30
    comebacks.scrolledOver(page.id)
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 0)
    XCTAssertNil(comebacks.pictures.picture(for: page.id))
  }

  /// A pinned page shown keeps a picture too: its tile's preview card shows it.
  func testAPinnedPageGetsAPicture() async {
    let pinned = actions.addFavorite(url: URL(string: "https://pinned.test/")!, open: true)!
    runtime.ensureBrowser(for: pinned)
    XCTAssertTrue(pinned.isFavorite)
    await showAndCapture(pinned)
    XCTAssertEqual(mock(pinned).pictureCaptures, 1)
    XCTAssertTrue(comebacks.pictures.picture(for: pinned.id)?.isOf(pinned.url) == true)
  }

  func testAPagesPictureGoesWhenThePageCloses() async {
    let page = openTab("https://a.test/")
    let other = openTab("https://b.test/")
    await showAndCapture(page)
    XCTAssertNotNil(comebacks.pictures.picture(for: page.id))
    runtime.setVisibleTabs([other])
    // Marked as done: the app's effects close its browser (`AppEffects.unload`).
    actions.removeTab(page)
    XCTAssertTrue(page.liveState.pendingDeletion)
    runtime.unload(page)
    XCTAssertNil(comebacks.pictures.picture(for: page.id), "closed: its picture goes")
    XCTAssertNil(page.liveState.comeback)
  }

  // MARK: The comeback

  func testAPageFreedInPlaceComesBackWithItsPictureUntilItsLivePageHasPainted() async {
    engine.canDiscardPages = true
    let page = openTab("https://a.test/")
    await showAndCapture(page)
    let taken = comebacks.pictures.picture(for: page.id)
    XCTAssertNotNil(taken)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    XCTAssertTrue(runtime.discard(page))
    let comeback = try? XCTUnwrap(page.liveState.comeback)
    XCTAssertEqual(comeback?.phase, .waiting, "ready before it's shown: its first frame has the picture")
    XCTAssertEqual(comeback?.pointSize, taken?.pointSize)
    XCTAssertEqual(comeback?.jpeg, taken?.jpeg, "its bytes read from the pictures")
    XCTAssertEqual(comeback?.inPlace, true)

    let captures = mock(page).pictureCaptures
    engine.holdsLoads = true
    runtime.setVisibleTabs([page])
    XCTAssertEqual(comeback?.phase, .coming, "shown: the live page loads behind the picture")
    await settle()
    XCTAssertEqual(comeback?.phase, .coming, "still loading")
    // Its main content comes in: two frames drawn, then the hand-over; no capture for it.
    mock(page).simulateMainContent()
    await settle()
    XCTAssertNotNil(page.liveState.mainContentLoadedAt)
    XCTAssertEqual(comeback?.phase, .live)
    XCTAssertEqual(mock(page).pictureCaptures, captures, "the hand-over takes no picture")
    XCTAssertTrue(mock(page).evaluatedScripts.contains(PageComebacks.twoFrames), "it waited for two frames")
    XCTAssertNotNil(page.liveState.comeback, "fading out")
    fadeOut()
    XCTAssertNil(page.liveState.comeback, "faded out, then gone")
    XCTAssertEqual(comebacks.stats.comebacks, 1)
    XCTAssertEqual(comebacks.stats.handovers, 1)
  }

  func testAPageClosedToSaveMemoryComesBackWithItsPictureOnlyIfItWasTakenAtItsTop() async {
    engine.canDiscardPages = false
    let top = openTab("https://a.test/")
    await showAndCapture(top)
    let scrolled = openTab("https://b.test/")
    mock(scrolled).simulateScroll(fromTop: true)
    await showAndCapture(scrolled)
    XCTAssertEqual(comebacks.pictures.picture(for: scrolled.id)?.atTop, false)
    let other = openTab("https://c.test/")
    runtime.setVisibleTabs([other])
    for tab in [top, scrolled] { tab.lastAccessed = Date(timeIntervalSince1970: 1) }
    // Past "Unload after" since they were left (the wait counts from leaving a page).
    runtime.runSuspensionPass(now: Date().addingTimeInterval(SuspensionPolicy.maxIdle + 60))
    XCTAssertFalse(top.liveState.hasBrowser, "closed: it reopens at its address only")
    XCTAssertEqual(top.liveState.comeback?.inPlace, false)
    XCTAssertNil(scrolled.liveState.comeback, "it reopens at its top: a picture taken scrolled down would jump")
  }

  func testNoComebackPictureOfAnotherAddress() async {
    engine.canDiscardPages = true
    let page = openTab("https://a.test/one")
    await showAndCapture(page)
    mock(page).load(URL(string: "https://a.test/two")!)
    runtime.setVisibleTabs([openTab("https://b.test/")])
    XCTAssertTrue(runtime.discard(page))
    XCTAssertNil(page.liveState.comeback, "its picture is of the page before")
  }

  func testHiddenAgainBeforeItPaintsTheComebackIsDropped() async {
    engine.canDiscardPages = true
    let page = openTab("https://a.test/")
    await showAndCapture(page)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    XCTAssertTrue(runtime.discard(page))
    mock(page).pictureResult = { _ in .failed }
    engine.holdsLoads = true
    runtime.setVisibleTabs([page])
    XCTAssertEqual(page.liveState.comeback?.phase, .coming)
    runtime.setVisibleTabs([other])
    XCTAssertNil(page.liveState.comeback)
  }

  func testTheComebackEndsByItselfAfterItsLimitOnALoadErrorOrWhenThePageIsTouched() async {
    engine.canDiscardPages = true
    // Never paints.
    let stuck = openTab("https://nocontent.test/")
    mock(stuck).pictureResult = { _ in .picture(PagePictureCapture(jpeg: Data(repeating: 2, count: 100), pixelSize: CGSize(width: 2, height: 2))) }
    // Its picture is taken while loaded elsewhere: set it straight.
    comebacks.pictures.store(picture(100, url: "https://nocontent.test/"), for: stuck.id, isPrivate: false)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    comebacks.freed(stuck, inPlace: true)
    runtime.setVisibleTabs([stuck])
    XCTAssertEqual(stuck.liveState.comeback?.phase, .coming)
    clock += comebacks.timing.handoverLimit - 1
    comebacks.check()
    XCTAssertEqual(stuck.liveState.comeback?.phase, .coming)
    clock += 1.1
    comebacks.check()
    XCTAssertEqual(stuck.liveState.comeback?.phase, .live, "10 s: the live page takes over whatever it shows")

    // Touched: at once.
    let touched = openTab("https://nocontent.test/?2")
    comebacks.pictures.store(picture(100, url: "https://nocontent.test/?2"), for: touched.id, isPrivate: false)
    runtime.setVisibleTabs([other])
    comebacks.freed(touched, inPlace: true)
    runtime.setVisibleTabs([touched])
    comebacks.pageTouched(touched)
    XCTAssertEqual(touched.liveState.comeback?.phase, .live)

    // A load error: at once (the error card shows).
    let failing = openTab("https://nocontent.test/?3")
    comebacks.pictures.store(picture(100, url: "https://nocontent.test/?3"), for: failing.id, isPrivate: false)
    runtime.setVisibleTabs([other])
    comebacks.freed(failing, inPlace: true)
    runtime.setVisibleTabs([failing])
    failing.liveState.loadState = .loaded(LoadError(code: -105, description: "ERR_NAME_NOT_RESOLVED", failedURL: failing.url))
    comebacks.stateChanged(failing)
    XCTAssertEqual(failing.liveState.comeback?.phase, .live)
  }

  func testOnlyTheMainContentOfADocumentCommittedSinceTheFreeHandsOver() async {
    // The freed page's own main-content time can linger until the next document commits: not the live page's.
    let page = openTab("https://a.test/")
    XCTAssertNotNil(page.liveState.mainContentLoadedAt)
    comebacks.pictures.store(picture(100), for: page.id, isPrivate: false)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    comebacks.freed(page, inPlace: true)
    runtime.setVisibleTabs([page])
    comebacks.stateChanged(page)
    await settle()
    XCTAssertEqual(page.liveState.comeback?.phase, .coming, "the main content in is the freed document's")
    XCTAssertEqual(mock(page).pictureCaptures, 0)
    // A new document commits, then its main content comes in: hand-over.
    mock(page).reload(ignoringCache: false)
    await settle()
    XCTAssertEqual(page.liveState.comeback?.phase, .live)
  }

  // MARK: Memory, profiles and the hand-over

  /// The bytes have one owner; a comeback waiting with a picture the budget lets go goes with it.
  func testAWaitingComebackHoldsNoBytesAndGoesWhenItsPictureIsLetGo() async {
    comebacks.pictures.budget = 1_000
    let a = openTab("https://a.test/"), b = openTab("https://b.test/"), c = openTab("https://c.test/")
    let other = openTab("https://d.test/")
    runtime.setVisibleTabs([other])
    for tab in [a, b] {
      comebacks.pictures.store(picture(400, url: tab.url!.absoluteString), for: tab.id, isPrivate: false)
      comebacks.freed(tab, inPlace: true)
      XCTAssertEqual(tab.liveState.comeback?.phase, .waiting)
    }
    XCTAssertEqual(comebacks.pictures.totalBytes, 800)
    // A third picture: over the budget, a's goes, and so does a's comeback.
    comebacks.pictures.store(picture(400, url: c.url!.absoluteString), for: c.id, isPrivate: false)
    XCTAssertLessThanOrEqual(comebacks.pictures.totalBytes, 1_000)
    XCTAssertNil(comebacks.pictures.picture(for: a.id))
    XCTAssertNil(a.liveState.comeback, "its picture went: so did its comeback")
    XCTAssertNotNil(b.liveState.comeback)
    XCTAssertEqual(b.liveState.comeback?.jpeg?.count, 400, "read from the pictures, not a copy")
    // A comeback already showing its decoded picture keeps it until the hand-over.
    runtime.setVisibleTabs([b])
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    b.liveState.comeback?.image = context?.makeImage()
    XCTAssertNotNil(b.liveState.comeback?.image)
    comebacks.pictures.remove(b.id)
    XCTAssertNotNil(b.liveState.comeback)
  }

  /// A workspace's profile or Incognito changing drops its pages' pictures and waiting comebacks, loaded or not; and a
  /// picture taken in another cookie jar never shows.
  func testAProfileChangeDropsItsPagesPicturesLoadedOrNot() async {
    let loaded = openTab("https://a.test/")
    let unloaded = openTab("https://b.test/")
    let other = openTab("https://c.test/")
    runtime.setVisibleTabs([other])
    for tab in [loaded, unloaded] { comebacks.pictures.store(picture(100, url: tab.url!.absoluteString), for: tab.id, isPrivate: false) }
    runtime.unload(unloaded)
    comebacks.freed(unloaded, inPlace: false)
    XCTAssertNotNil(unloaded.liveState.comeback, "closed to save memory: its picture waits")
    actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
    runtime.workspaceProfileDidChange(ws)
    XCTAssertNil(comebacks.pictures.picture(for: loaded.id))
    XCTAssertNil(comebacks.pictures.picture(for: unloaded.id), "a page with no browser too")
    XCTAssertNil(unloaded.liveState.comeback)

    // Taken in another jar than the page's now: dropped, never shown.
    let ws2 = Workspace(title: "W2")
    library.addToWorkspaces(ws2)
    let page = openTab("https://e.test/", in: ws2)
    runtime.setVisibleTabs([])
    comebacks.pictures.store(picture(100, url: "https://e.test/").with(profile: .isolated(id: "elsewhere")), for: page.id, isPrivate: false)
    comebacks.freed(page, inPlace: true)
    XCTAssertNil(page.liveState.comeback)
    XCTAssertNil(comebacks.pictures.picture(for: page.id))
  }

  /// Freed by closing its browser, moved to another profile's workspace, then reopened: the old profile's
  /// picture never shows; it goes.
  func testAPageMovedToAnotherProfilesWorkspaceAfterItsFreeNeverShowsTheOldPicture() async {
    engine.canDiscardPages = false
    let page = openTab("https://a.test/")
    await showAndCapture(page)
    XCTAssertEqual(comebacks.pictures.picture(for: page.id)?.profile, .shared)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    XCTAssertTrue(runtime.freeHiddenPage(page))
    XCTAssertFalse(page.liveState.hasBrowser, "closed: it reopens at its address")
    let comeback = try? XCTUnwrap(page.liveState.comeback)
    XCTAssertEqual(comeback?.phase, .waiting)
    // Another profile's workspace.
    let work = Workspace(title: "Work")
    work.profileID = UUID()
    library.addToWorkspaces(work)
    actions.moveTab(page, to: work)
    XCTAssertEqual(page.workspace, work)
    XCTAssertEqual(runtime.expectedProfile(for: page), .isolated(id: work.profileID!.uuidString))
    XCTAssertFalse(comebacks.fits(comeback!, page), "the overlay draws nothing for it")
    // Reopened there.
    runtime.setVisibleTabs([page])
    runtime.ensureBrowser(for: page)
    XCTAssertNil(page.liveState.comeback, "never shown over the new profile's page")
    XCTAssertNil(comebacks.pictures.picture(for: page.id), "and gone")
  }

  /// A same-address reload during the two-frame wait: the replaced document's frames don't hand over; the
  /// new document's main content and frames do.
  func testAReloadDuringTheTwoFrameWaitWaitsForTheNewDocument() async {
    let page = openTab("https://a.test/")
    comebacks.pictures.store(picture(100), for: page.id, isPrivate: false)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    comebacks.freed(page, inPlace: true)
    runtime.setVisibleTabs([page])
    // The two-frame waits answer when the test says.
    var waits: [CheckedContinuation<String?, Never>] = []
    mock(page).comebackDrawReply = { await withCheckedContinuation { waits.append($0) } }
    engine.holdsLoads = true
    mock(page).reload(ignoringCache: false)
    mock(page).simulateMainContent()
    await settle()
    XCTAssertNotNil(page.liveState.mainContentLoadedAt)
    XCTAssertEqual(page.liveState.comeback?.phase, .coming, "waiting for two frames")
    XCTAssertEqual(waits.count, 1)
    let before = comebacks.stats.handovers
    mock(page).reload(ignoringCache: false)  // the same address again: a new document
    waits.removeFirst().resume(returning: "1")  // the replaced document's two frames
    await settle()
    XCTAssertNil(page.liveState.mainContentLoadedAt, "the new document's main content isn't in yet")
    XCTAssertEqual(page.liveState.comeback?.phase, .coming, "the replaced document's answer doesn't hand over")
    XCTAssertEqual(comebacks.stats.handovers, before)
    mock(page).simulateMainContent()
    await settle()
    XCTAssertEqual(waits.count, 1, "the new document's own wait")
    waits.removeFirst().resume(returning: "1")
    await settle()
    XCTAssertEqual(comebacks.stats.handovers, before + 1, "the new document's main content and frames do")
    fadeOut()
    engine.holdsLoads = false

    // No answer at all (the wait failed) on the same document: no hand-over; it asks again.
    let quiet = openTab("https://c.test/")
    comebacks.pictures.store(picture(100, url: "https://c.test/"), for: quiet.id, isPrivate: false)
    runtime.setVisibleTabs([other])
    comebacks.freed(quiet, inPlace: true)
    mock(quiet).scriptResult = { $0 == PageComebacks.twoFrames ? "null" : nil }  // its context went: no answer
    runtime.setVisibleTabs([quiet])
    mock(quiet).reload(ignoringCache: false)
    await settle()
    XCTAssertEqual(quiet.liveState.comeback?.phase, .coming, "no answer, no hand-over")
    XCTAssertEqual(scheduler.pendingCount, 1, "it asks again shortly")
    let handovers = comebacks.stats.handovers
    mock(quiet).scriptResult = nil
    scheduler.advance(by: .milliseconds(250))
    await settle()
    XCTAssertEqual(comebacks.stats.handovers, handovers + 1, "asked again, answered: handed over")
  }

  /// A navigation away from the pictured address ends the comeback at once.
  func testANavigationAwayEndsTheComeback() async {
    let page = openTab("https://nocontent.test/")
    comebacks.pictures.store(picture(100, url: "https://nocontent.test/"), for: page.id, isPrivate: false)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    comebacks.freed(page, inPlace: true)
    runtime.setVisibleTabs([page])
    XCTAssertEqual(page.liveState.comeback?.phase, .coming)
    mock(page).load(URL(string: "https://elsewhere.test/")!)
    XCTAssertNil(page.liveState.comeback, "the picture isn't of this page any more")
  }

  /// The hand-over takes no picture, whatever the person does; a drag holds pictures back, never the hand-over.
  func testTheHandOverTakesNoPictureWhileThePersonDrags() async {
    let page = openTab("https://a.test/")
    comebacks.pictures.store(picture(100), for: page.id, isPrivate: false)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    comebacks.freed(page, inPlace: true)
    comebacks.mouseIsDown = { true }
    PageComebacks.noteInput(.pointer, at: clock)
    let captures = mock(page).pictureCaptures
    runtime.setVisibleTabs([page])
    mock(page).reload(ignoringCache: false)
    await settle()
    XCTAssertEqual(page.liveState.comeback?.phase, .live, "handed over while the button is held")
    clock += 30
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, captures, "no picture while dragging, nor for the hand-over")
  }

  /// Switched off, every comeback ends now and no capture goes out.
  func testSwitchedOffEveryComebackEndsAndNoCaptureGoes() async {
    let waiting = openTab("https://a.test/"), showing = openTab("https://nocontent.test/")
    for tab in [waiting, showing] { comebacks.pictures.store(picture(100, url: tab.url!.absoluteString), for: tab.id, isPrivate: false) }
    runtime.setVisibleTabs([openTab("https://b.test/")])
    comebacks.freed(waiting, inPlace: true)
    comebacks.freed(showing, inPlace: true)
    runtime.setVisibleTabs([showing])
    XCTAssertEqual(showing.liveState.comeback?.phase, .coming)
    comebacks.isEnabled = false
    XCTAssertNil(waiting.liveState.comeback)
    XCTAssertNil(showing.liveState.comeback, "a page that never finishes doesn't keep its picture")
    clock += 30
    comebacks.check()
    comebacks.scrolledOver(showing.id)
    clock += 30
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(showing).pictureCaptures, 0)
  }

  /// A scroll the page itself reports as ended (the scrollbar, the keyboard) is a change, as the wheel is.
  func testAScrollThePageReportsEndedIsAChange() async {
    let page = openTab("https://a.test/")
    await showAndCapture(page)
    XCTAssertEqual(mock(page).pictureCaptures, 1)
    clock += 30
    mock(page).simulateScrollEnd()
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 2)
    // The same count again (another state report): nothing new.
    clock += 30
    comebacks.scrollSettled(page, count: mock(page).state.scrollSettles)
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 2)
  }

  // MARK: Covered windows and late pictures

  /// A page whose window can't draw it (covered, minimized, another Space) gets no capture attempt; a failed one isn't
  /// tried again on a timer, only after a real change.
  func testACoveredWindowGetsNoCaptureAndAFailureWaitsForAChange() async {
    comebacks.needsWindow = true
    var drawable = false
    comebacks.canDraw = { _ in drawable }
    let page = openTab("https://a.test/")
    runtime.setVisibleTabs([page])
    for _ in 0..<5 {
      clock += 10
      comebacks.check()
      await settle()
    }
    XCTAssertEqual(mock(page).pictureCaptures, 0, "covered: no attempt")
    // It can draw again, but the capture fails (no frame in time).
    drawable = true
    mock(page).pictureResult = { _ in .failed }
    comebacks.scrolledOver(page.id)
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 1)
    for _ in 0..<5 {
      clock += 10
      comebacks.check()
      await settle()
    }
    XCTAssertEqual(mock(page).pictureCaptures, 1, "a failure isn't retried on a timer")
    // A real change: tried again.
    mock(page).pictureResult = nil
    comebacks.scrolledOver(page.id)
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 2)
    XCTAssertNotNil(comebacks.pictures.picture(for: page.id))
  }

  /// Hidden within the settle second after a scroll, the kept picture is stale: a page freed in place shows none
  /// (it would show the old position, then jump).
  func testAPageHiddenBeforeItsPictureCaughtUpComesBackInPlaceWithoutIt() async {
    engine.canDiscardPages = true
    let page = openTab("https://a.test/")
    await showAndCapture(page)
    XCTAssertFalse(comebacks.pictures.picture(for: page.id)?.isStale ?? true)
    comebacks.scrolledOver(page.id)  // a scroll, and a switch at once
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    XCTAssertEqual(comebacks.pictures.picture(for: page.id)?.isStale, true)
    XCTAssertTrue(runtime.discard(page))
    XCTAssertNil(page.liveState.comeback, "in place, a stale picture isn't shown")

    // Hidden with nothing changed since its picture: it shows.
    let calm = openTab("https://c.test/")
    await showAndCapture(calm)
    runtime.setVisibleTabs([other])
    XCTAssertEqual(comebacks.pictures.picture(for: calm.id)?.isStale, false)
    XCTAssertTrue(runtime.discard(calm))
    XCTAssertNotNil(calm.liveState.comeback)
  }

  /// A comeback that ends (the hand-over, the limit) on a shown page looks again: a load that settled while the
  /// picture showed gets its fresh picture.
  func testAComebackEndingOnAShownPageLooksAgainForAFreshPicture() async {
    let page = openTab("https://nocontent.test/")
    comebacks.pictures.store(picture(100, url: "https://nocontent.test/"), for: page.id, isPrivate: false)
    let other = openTab("https://b.test/")
    runtime.setVisibleTabs([other])
    comebacks.freed(page, inPlace: true)
    runtime.setVisibleTabs([page])
    XCTAssertEqual(page.liveState.comeback?.phase, .coming)
    // Its load settles while the picture shows (no capture during a comeback).
    mock(page).load(URL(string: "https://nocontent.test/")!)
    mock(page).simulateNavigationCancelled()
    clock += comebacks.timing.handoverLimit + 0.1
    comebacks.check()
    XCTAssertEqual(page.liveState.comeback?.phase, .live, "the limit")
    XCTAssertFalse(comebacks.isArmed, "nothing left to check while it fades")
    fadeOut()
    XCTAssertNil(page.liveState.comeback)
    XCTAssertTrue(comebacks.isArmed, "its end arms a look at the page")
    let captures = mock(page).pictureCaptures
    page.liveState.mainContentLoadedAt = Date().addingTimeInterval(-60)
    clock += comebacks.timing.longLoad + comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, captures + 1, "looked at again once it ended")
  }

  // MARK: Retries and the page's own card

  /// Refused because Chromium still holds the page's previous request: not a failure; the look stays due and a later
  /// attempt captures it.
  func testABusyRefusalIsNotAFailureAndALaterAttemptCapturesTheLook() async {
    let page = openTab("https://a.test/")
    await showAndCapture(page)
    XCTAssertEqual(mock(page).pictureCaptures, 1)
    mock(page).pictureResult = { _ in .busy }
    comebacks.scrolledOver(page.id)
    clock += comebacks.timing.minInterval + comebacks.timing.settle
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 2, "asked, refused as busy")
    XCTAssertEqual(comebacks.stats.busy, 1)
    XCTAssertTrue(comebacks.isArmed, "asked again later")
    XCTAssertEqual(comebacks.stats.failed, 0, "not a failure")
    // Chromium let go: the same look (nothing changed since) is captured now.
    mock(page).pictureResult = nil
    clock += comebacks.timing.minInterval
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 3)
    XCTAssertEqual(comebacks.pictures.picture(for: page.id)?.atTop, true)
    XCTAssertEqual(comebacks.stats.captures, 2, "the first and this one kept")
  }

  /// A window able to draw again clears a failure (covered mid-capture): its look is tried again.
  func testAWindowAbleToDrawAgainRetriesALookThatFailed() async {
    comebacks.needsWindow = true
    var drawable = true
    comebacks.canDraw = { _ in drawable }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
    let page = openTab("https://a.test/")
    window.contentView?.addSubview(mock(page).view)
    runtime.setVisibleTabs([page])
    mock(page).pictureResult = { _ in .failed }  // covered mid-capture
    clock += comebacks.timing.settle + 0.1
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 1)
    clock += 10
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 1, "failed: not retried while nothing changed")
    // The window can draw again.
    mock(page).pictureResult = nil
    drawable = true
    NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
    clock += comebacks.timing.settle + comebacks.timing.minInterval
    comebacks.check()
    await settle()
    XCTAssertEqual(mock(page).pictureCaptures, 2, "tried again")
    XCTAssertNotNil(comebacks.pictures.picture(for: page.id))
    _ = drawable
  }

  /// A page coming back that crashes, or gets stuck, hands over at once through the real events (the card
  /// wins), and its picture stays gone once the card goes (Wait, or the page answering).
  func testACardOfThePagesOwnEndsTheComebackForGood() async {
    let other = openTab("https://b.test/")
    // Crashed, through the engine's crash.
    let crashing = openTab("https://nocontent.test/")
    comebacks.pictures.store(picture(100, url: "https://nocontent.test/"), for: crashing.id, isPrivate: false)
    runtime.setVisibleTabs([other])
    comebacks.freed(crashing, inPlace: true)
    runtime.setVisibleTabs([crashing])
    XCTAssertEqual(crashing.liveState.comeback?.phase, .coming)
    mock(crashing).simulateCrash()
    XCTAssertEqual(crashing.liveState.trouble, .crashed(again: false), "the crash card")
    XCTAssertNotEqual(crashing.liveState.comeback?.phase, .coming, "the crash card shows, not the picture")

    // Stuck, through the engine's watch; then Wait clears the card: the picture doesn't come back.
    let stuck = openTab("https://nocontent.test/?stuck")
    comebacks.pictures.store(picture(100, url: "https://nocontent.test/?stuck"), for: stuck.id, isPrivate: false)
    runtime.setVisibleTabs([other])
    comebacks.freed(stuck, inPlace: true)
    runtime.setVisibleTabs([stuck])
    XCTAssertEqual(stuck.liveState.comeback?.phase, .coming)
    _ = mock(stuck).simulateUnresponsive()
    XCTAssertEqual(stuck.liveState.trouble, .notResponding, "the stuck card")
    XCTAssertNotEqual(stuck.liveState.comeback?.phase, .coming, "handed over to the card")
    runtime.waitForUnresponsivePage(stuck)
    XCTAssertNil(stuck.liveState.trouble, "Wait: the card goes")
    XCTAssertNotEqual(stuck.liveState.comeback?.phase, .coming, "and the picture doesn't come back")
    fadeOut()
    XCTAssertNil(stuck.liveState.comeback)

    // Stuck, then the page answers again: the same.
    let answering = openTab("https://nocontent.test/?answering")
    comebacks.pictures.store(picture(100, url: "https://nocontent.test/?answering"), for: answering.id, isPrivate: false)
    runtime.setVisibleTabs([other])
    comebacks.freed(answering, inPlace: true)
    runtime.setVisibleTabs([answering])
    _ = mock(answering).simulateUnresponsive()
    mock(answering).simulateResponsive()
    XCTAssertNil(answering.liveState.trouble)
    XCTAssertNotEqual(answering.liveState.comeback?.phase, .coming)
  }

  func testOffNoPicturesAndNoComebacks() async {
    engine.canDiscardPages = true
    comebacks.isEnabled = false
    let page = openTab("https://a.test/")
    await showAndCapture(page)
    XCTAssertEqual(mock(page).pictureCaptures, 0)
    comebacks.pictures.store(picture(100), for: page.id, isPrivate: false)
    runtime.setVisibleTabs([openTab("https://b.test/")])
    XCTAssertTrue(runtime.discard(page))
    XCTAssertNil(page.liveState.comeback)
  }

  func testPicturesSpillOlderEntriesToDiskBeyondRamBudgetAndReadBackCleanly() async {
    let pictures = PagePictures(budget: 4000, ramBudget: 1500)
    let a = UUID(), b = UUID(), c = UUID()
    let dataA = Data(repeating: 0xAA, count: 1000)
    let dataB = Data(repeating: 0xBB, count: 1000)
    let dataC = Data(repeating: 0xCC, count: 1000)
    pictures.store(ComebackPicture(jpeg: dataA, pixelSize: CGSize(width: 10, height: 10),
                                   pointSize: CGSize(width: 5, height: 5), url: URL(string: "https://a.test/")!, atTop: true),
                   for: a, isPrivate: false)
    pictures.store(ComebackPicture(jpeg: dataB, pixelSize: CGSize(width: 10, height: 10),
                                   pointSize: CGSize(width: 5, height: 5), url: URL(string: "https://b.test/")!, atTop: true),
                   for: b, isPrivate: false)
    pictures.store(ComebackPicture(jpeg: dataC, pixelSize: CGSize(width: 10, height: 10),
                                   pointSize: CGSize(width: 5, height: 5), url: URL(string: "https://c.test/")!, atTop: true),
                   for: c, isPrivate: false)
    await pictures.waitForPendingSpillsForTesting()
    XCTAssertNotNil(pictures.spilledFileForTesting(for: a))
    XCTAssertTrue(pictures.hasPicture(for: a))
    XCTAssertEqual(pictures.totalBytes, 3000)
    XCTAssertEqual(pictures.count, 3)
    XCTAssertEqual(pictures.picture(for: a)?.jpeg, dataA)
    XCTAssertEqual(pictures.picture(for: b)?.jpeg, dataB)
    XCTAssertEqual(pictures.picture(for: c)?.jpeg, dataC)
    pictures.markStale(a)
    XCTAssertEqual(pictures.picture(for: a)?.isStale, true)
    // Simulate OS purging the spilled temp file: reading reclaims totalBytes and notifies removal.
    if let spilledA = pictures.spilledFileForTesting(for: a) {
      try? FileManager.default.removeItem(at: spilledA)
    }
    XCTAssertNil(pictures.picture(for: a))
    XCTAssertFalse(pictures.hasPicture(for: a))
    XCTAssertEqual(pictures.totalBytes, 2000)
    pictures.cleanUpSpillFolder()
  }

  /// Freeing a tab whose picture spilled to disk captures metadata without reading the spilled JPEG from disk;
  /// the JPEG is only read when the comeback actually displays, and a purged spill file ends the comeback cleanly.
  func testFreedCapturesSpilledPictureMetadataWithoutReadingDiskAndReadsLazily() async {
    let other = openTab("https://other.test/")
    let page = openTab("https://spilled.test/")
    let b = openTab("https://b.test/")
    let c = openTab("https://c.test/")
    let expectedJPEG = Data(repeating: 0xAB, count: 1 << 20)
    let bg = RGBA(r: 0.1, g: 0.2, b: 0.3, a: 1)
    let size = CGSize(width: 900, height: 700)
    comebacks.pictures.store(ComebackPicture(jpeg: expectedJPEG, pixelSize: CGSize(width: 1800, height: 1400),
                                             pointSize: size, url: URL(string: "https://spilled.test/")!,
                                             atTop: true, background: bg, profile: .shared),
                             for: page.id, isPrivate: false)
    comebacks.pictures.store(picture(1 << 20, url: "https://b.test/"), for: b.id, isPrivate: false)
    comebacks.pictures.store(picture(1 << 20, url: "https://c.test/"), for: c.id, isPrivate: false)
    await comebacks.pictures.waitForPendingSpillsForTesting()
    defer { comebacks.pictures.cleanUpSpillFolder() }

    XCTAssertNotNil(comebacks.pictures.spilledFileForTesting(for: page.id), "oldest 1 MiB entry spilled past 2 MiB RAM cap")
    XCTAssertEqual(comebacks.pictures.spillReadsForTesting, 0)

    runtime.setVisibleTabs([other])
    comebacks.freed(page, inPlace: true)

    XCTAssertEqual(comebacks.pictures.spillReadsForTesting, 0, "freed must not synchronously read spilled JPEGs from disk")
    let comeback = page.liveState.comeback
    XCTAssertNotNil(comeback)
    XCTAssertEqual(comeback?.pointSize, size)
    XCTAssertEqual(comeback?.url.absoluteString, "https://spilled.test/")
    XCTAssertEqual(comeback?.background, bg)
    XCTAssertEqual(comeback?.profile, .shared)
    XCTAssertEqual(comeback?.inPlace, true)

    // Reading JPEG lazily when showing the comeback reads the spilled file once and returns exact bytes.
    XCTAssertEqual(comeback?.jpeg, expectedJPEG)
    XCTAssertEqual(comebacks.pictures.spillReadsForTesting, 1)

    // If the OS purged the spilled file before display, reading jpeg returns nil and ends the waiting comeback cleanly.
    if let spilled = comebacks.pictures.spilledFileForTesting(for: page.id) {
      try? FileManager.default.removeItem(at: spilled)
    }
    XCTAssertNil(comeback?.jpeg)
    XCTAssertNil(page.liveState.comeback, "purged spilled file clears the comeback via onRemove")
  }
}

private extension ComebackPicture {
  func with(profile: ProfileKind) -> ComebackPicture {
    var p = self
    p.profile = profile
    return p
  }
}
