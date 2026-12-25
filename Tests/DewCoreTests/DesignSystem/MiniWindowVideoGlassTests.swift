import AppKit
import XCTest
@testable import DewCore

/// A mini-window showing a playing video or lying over a video playing in another of Dew's windows lies on the desktop
/// picture (`MiniWindowVideoGlass`): when it does (own video, overlap, full screen, the A/B switch and the lab's), the
/// hold that keeps it there through a seek, the runtime telling of a shown video only as it starts, stops, shows or
/// hides, and no live backdrop left on the picture, restored when the picture goes. No real waits: the hold's clock is
/// the test's.
@MainActor
final class MiniWindowVideoGlassTests: XCTestCase {
  // MARK: When a mini-window lies on the picture

  func testOwnVideoOrAnotherWindowsVideoBehindAndOverlappingPutsItOnThePicture() {
    let mini = MiniWindowVideoGlass.Surface(frame: CGRect(x: 100, y: 100, width: 600, height: 600), screen: 1, number: 7, order: 1)
    func video(_ frame: CGRect, screen: UInt32? = 1, number: Int = 3, order: Int = 2) -> MiniWindowVideoGlass.Surface {
      .init(frame: frame, screen: screen, number: number, order: order)
    }
    let whole = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let rows: [(String, [MiniWindowVideoGlass.Surface], Bool, Bool, Bool)] = [
      ("over the video window", [video(whole)], false, false, true),
      ("a corner over it", [video(CGRect(x: 650, y: 650, width: 800, height: 600))], false, false, true),
      ("beside it", [video(CGRect(x: 800, y: 0, width: 600, height: 600))], false, false, false),
      ("edge to edge only", [video(CGRect(x: 700, y: 100, width: 600, height: 600))], false, false, false),
      ("on another display", [video(whole, screen: 2)], false, false, false),
      ("its own video", [video(CGRect(x: 100, y: 100, width: 600, height: 600), number: 7, order: 1)], false, false, true),
      ("its own video in full screen", [video(CGRect(x: 100, y: 100, width: 600, height: 600), number: 7, order: 1)], true, false, false),
      ("its own video with a question or toast showing its own glass", [video(CGRect(x: 100, y: 100, width: 600, height: 600), number: 7, order: 1)], false, true, false),
      ("the video window in front of it", [video(whole, order: 0)], false, false, false),
      ("in full screen", [video(whole)], true, false, false),
      ("a question or a toast showing its own glass in it", [video(whole)], false, true, false),
      ("no video playing", [], false, false, false),
      ("one of two behind and overlapping", [video(CGRect(x: 2000, y: 0, width: 100, height: 100)),
                                             video(CGRect(x: 0, y: 0, width: 200, height: 200), number: 4)], false, false, true),
    ]
    for (name, videos, fullScreen, holdsLive, expected) in rows {
      XCTAssertEqual(MiniWindowVideoGlass.wantsPicture(mini: mini, fullScreen: fullScreen, holdsLive: holdsLive, videos: videos),
                     expected, name)
    }
    let cover = MiniWindowVideoGlass.Surface(frame: CGRect(x: 50, y: 50, width: 700, height: 700), screen: 1, number: 5, order: 2)
    let partial = MiniWindowVideoGlass.Surface(frame: CGRect(x: 100, y: 100, width: 300, height: 600), screen: 1, number: 5, order: 2)
    let deepVideo = video(whole, order: 3)
    XCTAssertFalse(MiniWindowVideoGlass.wantsPicture(mini: mini, fullScreen: false, videos: [deepVideo], opaques: [cover]),
                   "an intervening opaque window covering the whole overlap keeps it live")
    XCTAssertTrue(MiniWindowVideoGlass.wantsPicture(mini: mini, fullScreen: false, videos: [deepVideo], opaques: [partial]),
                  "a partial intervening opaque window still leaves video under the mini-window")
    XCTAssertTrue(MiniWindowVideoGlass.wantsPicture(mini: mini, fullScreen: false, videos: [deepVideo],
                                                    opaques: [.init(frame: cover.frame, screen: 1, number: 5, order: 4)]),
                  "an opaque window behind the video doesn't cover it")
  }

  /// The order comes from one window-server snapshot: a browser window raised over the mini-window without becoming key
  /// (`orderFront` alone) puts its video in front, so the mini-window is live; the mini-window raised again, behind.
  func testTheOrderIsOneSnapshotsAndARaiseWithoutAKeyChangeCounts() {
    XCTAssertEqual(MiniWindowVideoGlass.frontToBack([7, 3, 9, 3]), [7: 0, 3: 1, 9: 2], "front first; a repeat keeps its place")
    let frame = CGRect(x: 0, y: 0, width: 600, height: 600), whole = CGRect(x: 0, y: 0, width: 1440, height: 900)
    func wants(_ snapshot: [Int]) -> Bool {
      let order = MiniWindowVideoGlass.frontToBack(snapshot)
      let mini = MiniWindowVideoGlass.Surface(frame: frame, screen: 1, number: 7, order: order[7] ?? .max)
      let video = MiniWindowVideoGlass.Surface(frame: whole, screen: 1, number: 3, order: order[3] ?? -1)
      return MiniWindowVideoGlass.wantsPicture(mini: mini, fullScreen: false, videos: [video])
    }
    XCTAssertTrue(wants([7, 3]), "the mini-window in front of the video window")
    XCTAssertFalse(wants([3, 7]), "the browser window raised over it, no key change")
    XCTAssertFalse(wants([3]), "the mini-window not in the snapshot: never on the picture by another order")
    XCTAssertFalse(wants([7]), "the video window not in the snapshot: never behind")
  }

  /// A mini-window turned opaque over a smaller video window covers it: macOS then calls the video window occluded. Read,
  /// that would turn the mini-window live, uncover the video, turn it opaque again, and so on. The video still counts.
  func testAVideoWindowTheOpaqueMiniWindowCoversStillCountsSoNothingFlickers() {
    let clock = Clock()
    let hold = MiniWindowVideoGlass.Hold(after: clock.after)
    var told: [Bool] = []
    hold.onChange = { told.append($0) }
    let mini = MiniWindowVideoGlass.Surface(frame: CGRect(x: 0, y: 0, width: 800, height: 800), screen: 1, number: 7, order: 0)
    let video = MiniWindowVideoGlass.Surface(frame: CGRect(x: 100, y: 100, width: 400, height: 300), screen: 1, number: 3, order: 1)
    for _ in 0..<6 {
      // Covered once the mini-window is opaque.
      let shown = MiniWindowVideoGlass.Shown(visible: true, miniaturized: false, onActiveSpace: true, occlusionVisible: !hold.isOn)
      let sources = MiniWindowVideoGlass.isVideoSource(shown, keepsOwnDesktop: false) ? [video] : []
      hold.update(wanted: MiniWindowVideoGlass.wantsPicture(mini: mini, fullScreen: false, videos: sources))
      clock.advance(by: MiniWindowVideoGlass.exitDelay)
    }
    XCTAssertEqual(told, [true], "on the picture once, and it stays")
    // The rest of what makes a video window count, and a mini-window looked at.
    let up = MiniWindowVideoGlass.Shown(visible: true, miniaturized: false, onActiveSpace: true, occlusionVisible: true)
    var docked = up; docked.miniaturized = true
    var elsewhere = up; elsewhere.onActiveSpace = false
    var covered = up; covered.occlusionVisible = false
    XCTAssertFalse(MiniWindowVideoGlass.isVideoSource(docked, keepsOwnDesktop: false), "in the Dock")
    XCTAssertFalse(MiniWindowVideoGlass.isVideoSource(elsewhere, keepsOwnDesktop: false), "on another Space")
    XCTAssertTrue(MiniWindowVideoGlass.isVideoSource(elsewhere, keepsOwnDesktop: true), "a background run's own desktop")
    XCTAssertFalse(MiniWindowVideoGlass.isSeen(covered, keepsOwnDesktop: false), "a mini-window wholly covered isn't looked at")
    XCTAssertTrue(MiniWindowVideoGlass.isSeen(up, keepsOwnDesktop: false))
  }

  func testTheSwitchAndEveryOtherGlassKeepItLive() {
    func enabled(_ env: [String: String] = [:], own: Bool = true, backdrop: MaxGlass.Backdrop = .wallpaper, flat: Bool = false,
                 tests: Set<String> = []) -> Bool {
      MiniWindowVideoGlass.isEnabled(environment: env, ownGlass: own, backdrop: backdrop, drawsFlat: flat, tests: tests)
    }
    XCTAssertTrue(enabled(), "the product: our glass on the desktop picture")
    XCTAssertFalse(enabled(["DEW_NO_MINI_VIDEO_WALLPAPER_GLASS": "1"]), "the A/B switch keeps live glass")
    XCTAssertTrue(enabled(["DEW_NO_MINI_VIDEO_WALLPAPER_GLASS": "0"]))
    XCTAssertFalse(enabled(own: false), "the lab's other glass")
    XCTAssertFalse(enabled(backdrop: .live), "live backdrop chosen")
    XCTAssertFalse(enabled(backdrop: .plain), "the plain frame: no picture to lie on")
    XCTAssertFalse(enabled(flat: true), "Reduce Transparency: our flat color, nothing live")
    XCTAssertFalse(enabled(tests: ["liveframe"]), "the lab's live frame glass")
    XCTAssertTrue(enabled(tests: ["seethrough"]), "the picture in a see-through window is still clear glass")
  }

  // MARK: The hold

  /// Delays run only when the test moves the clock.
  private final class Clock {
    var now: TimeInterval = 0
    var due: [(at: TimeInterval, id: Int, work: @MainActor () -> Void)] = []
    var cancelled = 0
    private var next = 0
    @MainActor func after(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
      next += 1
      let id = next
      due.append((now + delay, id, work))
      return { [weak self] in
        guard let self, let i = self.due.firstIndex(where: { $0.id == id }) else { return }
        self.due.remove(at: i)
        self.cancelled += 1
      }
    }
    @MainActor func advance(by seconds: TimeInterval) {
      now += seconds
      while let i = due.firstIndex(where: { $0.at <= now }) { due.remove(at: i).work() }
    }
  }

  func testItComesOnAtOnceAndLeavesOnlyAfterTheVideoStaysStopped() {
    let clock = Clock()
    let hold = MiniWindowVideoGlass.Hold(after: clock.after)
    var told: [Bool] = []
    hold.onChange = { told.append($0) }

    hold.update(wanted: true)
    XCTAssertTrue(hold.isOn, "a video starts under it: on the picture at once")
    hold.update(wanted: true)
    XCTAssertEqual(told, [true], "told once")

    // A seek: the video reports a stop for a moment, then plays again within the delay. No flip either way.
    hold.update(wanted: false)
    XCTAssertTrue(hold.isOn)
    XCTAssertTrue(hold.isLeaving)
    clock.advance(by: MiniWindowVideoGlass.exitDelay / 2)
    hold.update(wanted: false)   // another window event meanwhile: the same wait, not a new one
    XCTAssertEqual(clock.due.count, 1)
    hold.update(wanted: true)
    XCTAssertFalse(hold.isLeaving)
    XCTAssertEqual(clock.cancelled, 1, "its wait canceled")
    clock.advance(by: MiniWindowVideoGlass.exitDelay)
    XCTAssertTrue(hold.isOn)
    XCTAssertEqual(told, [true])

    // A pause (or the window moved off it): live glass once the delay is over, not before.
    hold.update(wanted: false)
    clock.advance(by: MiniWindowVideoGlass.exitDelay - 0.01)
    XCTAssertTrue(hold.isOn)
    clock.advance(by: 0.02)
    XCTAssertFalse(hold.isOn)
    XCTAssertEqual(told, [true, false])

    // Full screen, the switch off, the window gone: at once.
    hold.update(wanted: true)
    hold.update(wanted: false)
    hold.update(wanted: false, immediately: true)
    XCTAssertFalse(hold.isOn)
    XCTAssertTrue(clock.due.isEmpty, "no wait left behind")
    XCTAssertEqual(told, [true, false, true, false])

    // Off already: nothing to wait for.
    hold.update(wanted: false)
    XCTAssertFalse(hold.isLeaving)
  }

  // MARK: The runtime tells of shown videos

  func testAShownVideoIsToldOnlyAsItStartsStopsShowsOrHides() throws {
    let engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("mvg-"))!),
                                 effects: RecordingEffects())
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences,
                             history: HistoryStore(database: try AppDatabase.inMemory()))
    func open(_ url: String) -> BrowserTab {
      let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
      runtime.ensureBrowser(for: tab)
      return tab
    }
    let video = open("https://video.test/"), other = open("https://other.test/")
    let mock = { (tab: BrowserTab) in runtime.browser(for: tab) as! MockBrowserHandle }
    final class Count: @unchecked Sendable { var value = 0 }
    let count = Count()
    let token = NotificationCenter.default.addObserver(forName: TabRuntime.shownVideoDidChange, object: runtime, queue: nil) { _ in
      count.value += 1   // posted on the main thread, synchronously
    }
    defer { NotificationCenter.default.removeObserver(token) }
    var told: Int { count.value }

    runtime.setVisibleTabs([video])
    XCTAssertEqual(told, 0, "nothing plays")
    mock(video).simulatePlayingVideo(true)
    XCTAssertTrue(video.liveState.isPlayingVideo)
    XCTAssertEqual(told, 1, "starts while shown")
    XCTAssertTrue(runtime.shownPlayingVideoViews.first === mock(video).view)
    mock(video).simulatePlayingVideo(true)
    mock(video).simulateProtectedVideo(false)   // another media report, same playing
    XCTAssertEqual(told, 1, "the same state again tells nothing")

    runtime.setVisibleTabs([other])   // a tab switch
    XCTAssertEqual(told, 2, "hidden while playing")
    XCTAssertTrue(runtime.shownPlayingVideoViews.isEmpty)
    mock(video).simulatePlayingVideo(false)
    mock(video).simulatePlayingVideo(true)
    XCTAssertEqual(told, 2, "a hidden page's video is nothing to a mini-window")
    runtime.setVisibleTabs([other, video])   // split: both shown
    XCTAssertEqual(told, 3)
    mock(video).simulatePlayingVideo(false)   // paused
    XCTAssertEqual(told, 4)
    XCTAssertFalse(video.liveState.isPlayingVideo)
    XCTAssertTrue(runtime.shownPlayingVideoViews.isEmpty)

    // Closed while playing and shown: told as it goes.
    mock(video).simulatePlayingVideo(true)
    XCTAssertEqual(told, 5)
    runtime.unload(video)
    XCTAssertFalse(video.liveState.isPlayingVideo)
    XCTAssertEqual(told, 6)
    XCTAssertTrue(runtime.shownPlayingVideoViews.isEmpty)
  }

  // MARK: No live backdrop on the picture

  func testOnlyBackdropsThatAreOnAndShownAreLive() throws {
    try XCTSkipUnless(MaxGlassRecipe.isSupported, "this macOS has no backdrop layer")
    let root = CALayer(), group = CALayer()
    let on = MaxGlassRecipe.makeBackdrop(), off = MaxGlassRecipe.makeBackdrop(), underHidden = MaxGlassRecipe.makeBackdrop()
    on.setValue(true, forKey: "enabled")
    off.setValue(false, forKey: "enabled")
    underHidden.setValue(true, forKey: "enabled")
    group.isHidden = true
    group.addSublayer(underHidden)
    for layer in [on, off, group, CALayer()] { root.addSublayer(layer) }
    XCTAssertEqual(MiniWindowVideoGlass.liveBackdrops(in: root), 1)
    group.isHidden = false
    group.opacity = 0
    XCTAssertEqual(MiniWindowVideoGlass.liveBackdrops(in: root), 1, "under a faded-out layer: not live")
    on.isHidden = true
    XCTAssertEqual(MiniWindowVideoGlass.liveBackdrops(in: root), 0)
  }

  /// The picture under a titled window makes it opaque with AppKit's titlebar backdrop off (no backdrop live); taken
  /// out, the window is see-through again with the titlebar's backdrop back, as a mini-window's live glass needs.
  func testThePictureLeavingRestoresTheSeeThroughWindow() throws {
    try XCTSkipUnless(MaxGlassRecipe.isSupported, "this macOS has no backdrop layer")
    let saved = MaxGlassBackdrop.shared.backdrop
    // The plain frame: backed without reading the Mac's desktop (the same opaque window as on the picture).
    MaxGlassBackdrop.shared.backdrop = .plain
    defer { MaxGlassBackdrop.shared.backdrop = saved }
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titlebarAppearsTransparent = true
    window.isOpaque = false
    window.backgroundColor = .clear
    defer { window.close() }
    try XCTSkipIf(window.screen == nil, "no display")
    let content = NSView(frame: window.contentLayoutRect)
    content.wantsLayer = true
    window.contentView = content
    window.orderFrontRegardless()
    window.displayIfNeeded()
    // AppKit's unfiltered titlebar backdrop; where this run's AppKit draws none (a window of a test host), one like it
    // in the titlebar view, so turning it off and back on is really exercised.
    func titlebarView(_ view: NSView) -> NSView? {
      NSStringFromClass(type(of: view)) == "NSTitlebarView" ? view : view.subviews.lazy.compactMap(titlebarView).first
    }
    let titlebar = try XCTUnwrap(window.contentView?.superview.flatMap(titlebarView), "the titlebar view")
    if MiniWindowVideoGlass.liveBackdrops(in: window) == 0 {
      titlebar.wantsLayer = true
      titlebar.layer?.addSublayer(MaxGlassRecipe.makeBackdrop())
    }
    let titlebarBackdrops = { MiniWindowVideoGlass.liveBackdrops(in: window) }
    let liveBefore = titlebarBackdrops()
    XCTAssertGreaterThan(liveBefore, 0, "AppKit's titlebar backdrop, live in the see-through window")

    // Another owner (a windowed mini-window's controller) wants AppKit's titlebar backdrop off too.
    let controller = MaxGlassTitlebarBackdrop()
    let picture = MaxGlassWallpaperView(frame: content.bounds)
    picture.restoresSeeThroughOnLeave = true
    picture.waitsForFirstPicture = false
    XCTAssertEqual(picture.firstShowBudget, 0, "never waits on the main thread for a picture being glazed")
    content.addSubview(picture)
    XCTAssertTrue(window.isOpaque, "opaque on the picture")
    XCTAssertTrue(MaxGlassWallpaperView.liesOpaque(window))
    XCTAssertEqual(titlebarBackdrops(), 0, "no backdrop live on the picture")

    // A direct MaxGlassView (e.g. a corner card) added while the window is opaque starts with windowServerAware=false
    // and flips back to true when backingDidChange arrives after the picture leaves.
    let card = MaxGlassView(frame: NSRect(x: 10, y: 10, width: 100, height: 50))
    func firstBackdrop(_ layer: CALayer) -> CALayer? {
      if layer.responds(to: NSSelectorFromString("setWindowServerAware:")) { return layer }
      return (layer.sublayers ?? []).lazy.compactMap(firstBackdrop).first
    }
    let cardAware = { card.layer.flatMap(firstBackdrop)?.value(forKey: "windowServerAware") as? Bool }
    content.addSubview(card)
    XCTAssertEqual(cardAware(), false, "direct MaxGlassView added while opaque samples only inside the window")

    controller.update(in: window, suppress: true)
    picture.removeFromSuperview()
    NotificationCenter.default.post(name: MaxGlassWallpaper.backingDidChange, object: window)
    XCTAssertFalse(window.isOpaque, "see-through again")
    XCTAssertEqual(cardAware(), true, "direct MaxGlassView updates windowServerAware when the window turns see-through")
    card.removeFromSuperview()
    XCTAssertEqual(window.backgroundColor, .clear)
    XCTAssertNil(MaxGlassWallpaperView.shown[window.windowNumber], "the window no longer says it lies on a picture")
    XCTAssertEqual(titlebarBackdrops(), 0, "still off: the other owner wants it off")
    XCTAssertTrue(MaxGlassTitlebarBackdrop.isSuppressed(in: window))
    controller.update(in: window, suppress: false)
    XCTAssertEqual(titlebarBackdrops(), liveBefore, "AppKit's titlebar backdrop back as it was once no owner wants it off")
    XCTAssertFalse(MaxGlassTitlebarBackdrop.isSuppressed(in: window))

    // The other order: the mini-window's owner lets go first while the picture still lies under the window.
    content.addSubview(picture)
    XCTAssertTrue(window.isOpaque, "on the picture again")
    controller.update(in: window, suppress: true)
    XCTAssertEqual(titlebarBackdrops(), 0)
    controller.update(in: window, suppress: false)
    XCTAssertEqual(titlebarBackdrops(), 0, "still off: the picture wants it off")
    XCTAssertTrue(MaxGlassTitlebarBackdrop.isSuppressed(in: window))
    picture.removeFromSuperview()
    XCTAssertFalse(window.isOpaque, "see-through again")
    XCTAssertEqual(titlebarBackdrops(), liveBefore, "back once both owners let go")
    XCTAssertFalse(MaxGlassTitlebarBackdrop.isSuppressed(in: window))
  }

  /// AppKit's background material in the window frame (behind contentView) is hidden while the window lies opaque and
  /// restored if it turns see-through, moves above contentView, or suppression ends.
  func testOpaqueWindowHidesAndRestoresFrameMaterial() throws {
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titlebarAppearsTransparent = true
    window.isOpaque = false
    window.backgroundColor = .clear
    defer { window.close() }
    let content = NSView(frame: window.contentLayoutRect)
    content.wantsLayer = true
    window.contentView = content
    let frameView = try XCTUnwrap(content.superview, "the window frame view")
    let frameMaterial = NSVisualEffectView(frame: frameView.bounds)
    frameView.addSubview(frameMaterial, positioned: .below, relativeTo: content)
    let controller = MaxGlassTitlebarBackdrop()

    controller.update(in: window, suppress: true)
    XCTAssertFalse(frameMaterial.isHidden, "see-through window keeps its background frame material")

    window.isOpaque = true
    controller.update(in: window, suppress: true)
    XCTAssertTrue(frameMaterial.isHidden, "opaque window hides the covered background frame material")

    // Reconcile if a previously hidden material is later moved above contentView.
    frameView.addSubview(frameMaterial, positioned: .above, relativeTo: content)
    controller.update(in: window, suppress: true)
    XCTAssertFalse(frameMaterial.isHidden, "material moved above contentView is restored")

    // Back below contentView: hidden again, then restored via reapply on a direct opacity flip.
    frameView.addSubview(frameMaterial, positioned: .below, relativeTo: content)
    controller.update(in: window, suppress: true)
    XCTAssertTrue(frameMaterial.isHidden)
    window.isOpaque = false
    MaxGlassTitlebarBackdrop.reapply(in: window)
    XCTAssertFalse(frameMaterial.isHidden, "turning see-through restores the frame material even while suppressed")

    // Two owners on one window: stays hidden while either owner still suppresses.
    let second = MaxGlassTitlebarBackdrop()
    window.isOpaque = true
    controller.update(in: window, suppress: true)
    second.update(in: window, suppress: true)
    XCTAssertTrue(frameMaterial.isHidden)
    controller.update(in: window, suppress: false)
    XCTAssertTrue(frameMaterial.isHidden, "stays hidden while a second owner still suppresses")
    second.update(in: window, suppress: false)
    XCTAssertFalse(frameMaterial.isHidden, "clearing the last owner restores the frame material")
  }

  /// A mini-window counts our other glass in it (a question's, a toast's) and stays live while any shows.
  func testOurGlassInAWindowIsCountedWhileShownOutsideTheFrame() throws {
    try XCTSkipUnless(MaxGlassRecipe.isSupported, "this macOS has no backdrop layer")
    // Live glass, whatever the Mac's Reduce Transparency (on, our glass draws flat with its backdrop off: CI's runners).
    MaxGlass.showDisplayOptionsForTests(increaseContrast: false, reduceTransparency: false)
    defer { MaxGlass.showMacDisplayOptionsForTests() }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered,
                          defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let content = NSView(frame: window.contentLayoutRect), frame = NSView(frame: content.bounds)
    window.contentView = content
    content.addSubview(frame)
    final class Count: @unchecked Sendable { var value = 0 }
    let count = Count()
    let token = NotificationCenter.default.addObserver(forName: MaxGlassPresence.didChange, object: window, queue: nil) { _ in
      count.value += 1   // posted on the main thread, synchronously
    }
    defer { NotificationCenter.default.removeObserver(token) }
    var told: Int { count.value }
    let frameGlass = MaxGlassView(frame: frame.bounds)
    frame.addSubview(frameGlass)
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 0, "the frame's own glass isn't counted")
    let card = MaxGlassView(frame: NSRect(x: 10, y: 10, width: 100, height: 50))
    content.addSubview(card)
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 1, "a question's glass")
    let material = MaxGlassMaterialView(material: .popover)
    content.addSubview(material)
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 2, "a material too")
    let toldBefore = told
    card.isHidden = true
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 1, "hidden: not shown")
    XCTAssertGreaterThan(told, toldBefore, "told as it hides")
    material.removeFromSuperview()
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 0)

    // Faded out, never hidden (the toasts' stack, by its layer's opacity, or a view's alpha): nothing of it shows.
    let stack = NSView(frame: content.bounds)
    stack.wantsLayer = true
    content.addSubview(stack)
    let toast = MaxGlassView(frame: NSRect(x: 10, y: 10, width: 100, height: 40))
    stack.addSubview(toast)
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 1, "a toast showing")
    stack.layer?.opacity = 0
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 0, "its stack faded out: not live")
    XCTAssertEqual(MiniWindowVideoGlass.liveBackdrops(in: try XCTUnwrap(stack.layer)), 0, "nor counted live (the census's count)")
    stack.layer?.opacity = 1
    toast.alphaValue = 0
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 0, "its own alpha at none")
    toast.alphaValue = 1
    XCTAssertEqual(MaxGlassPresence.shown(in: window, outside: frame), 1)
  }
}
