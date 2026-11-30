import AppKit
import DewCore

/// HTML (element / video) fullscreen presentation. The engine keeps its ghost and
/// host windows out of fullscreen and only reports `BrowserState.isFullscreen`; the shell presents it the way WebKit's
/// `WebCoreFullScreenWindow` does: the page moves to a window of its own that enters macOS full screen in its own
/// Space, named after the page (Mission Control, the Window menu). The browser window stays where it was and usable,
/// its pane showing a placeholder. Esc, ⌘W, leaving that window's full screen or closing the browser window call
/// `BrowserHandle.exitFullscreen()`; the page comes back to its pane and the window closes.
/// A WebKit page's fullscreen is WebKit's own: it moves the web view into a window of its own in its own Space (no API
/// keeps it in place) and gives it back. The shell opens no window for it (the runtime marks the page as in a
/// fullscreen window, `BrowserState.isInOwnFullscreenWindow`), the pane keeps the page's view under the "Playing in full
/// screen" card, and ⌘W, ⌃⌘F and the Picture in Picture shortcut in WebKit's window act as in the shell's.
extension AppState {
  /// Displayed main-window pages that asked for HTML fullscreen and have no window for it yet (pop-out pages go full
  /// screen in their mini-window). Not while the page's last window is still on its way out, nor until the page has
  /// confirmed it left fullscreen: its exit is asynchronous, and it still says fullscreen for a moment after ⌘W, the
  /// green button or a closing browser window ended that window.
  var htmlFullscreenRequests: [BrowserTab] {
    [displayedPrimaryTab, displayedSecondaryTab].compactMap { $0 }.filter { tab in
      let live = tab.liveState
      return live.isFullscreen && !live.fullscreenExitPending && live.miniWindowID == nil && !live.inFullscreenWindow
        && !live.pendingDeletion && !htmlFullscreenWindows.contains { $0.tab === tab }
    }
  }

  /// The pages presented in a fullscreen window of this browser window.
  var htmlFullscreenTabs: [BrowserTab] { htmlFullscreenWindows.filter { !$0.state.isEnding }.map(\.tab) }

  /// What `updateHTMLFullscreen` follows: pages to present, and presented pages that left fullscreen (or went away).
  var htmlFullscreenChanges: [UUID] {
    htmlFullscreenRequests.map(\.id) + htmlFullscreenWindows.filter { !$0.state.isEnding && !$0.staysOpen }.map(\.tab.id)
      + displayedEngineFullscreenTabs.map(\.id)
  }

  /// Opens a window for each new request and ends the windows whose page left fullscreen.
  func updateHTMLFullscreen() {
    for controller in htmlFullscreenWindows where !controller.state.isEnding && !controller.staysOpen { controller.end() }
    for tab in htmlFullscreenRequests { presentHTMLFullscreenWindow(for: tab) }
    // The ones out of fullscreen (or gone) go; the shown ones come in.
    engineFullscreenTabIDs = engineFullscreenTabIDs.filter { runtime.anyTab(withID: $0)?.liveState.inEngineFullscreenWindow == true }
      .union(displayedEngineFullscreenTabs.map(\.id))
  }

  private func presentHTMLFullscreenWindow(for tab: BrowserTab) {
    guard let browser = runtime.browser(for: tab) else { return }
    // The window zooms into full screen from where the page was.
    let view = browser.view
    let pageFrame = view.window.map { $0.convertToScreen(view.convert(view.bounds, to: nil)) }
    let frame = pageFrame.flatMap { $0.width > 1 && $0.height > 1 ? $0 : nil } ?? mainWindow?.frame
      ?? NSRect(x: 0, y: 0, width: 960, height: 540)
    let controller = HTMLFullscreenWindowController(tab: tab, app: self, frame: frame) { [weak self] closed in
      guard let self else { return }
      self.htmlFullscreenWindows.removeAll { $0 === closed }
      self.syncEngineVisibility()
    }
    htmlFullscreenWindows.append(controller)
    tab.liveState.inFullscreenWindow = true
    syncEngineVisibility()
    controller.present()
  }

  /// Every page of this window leaves HTML fullscreen (a cloud session swaps the pages).
  func exitHTMLFullscreen() {
    for tab in htmlFullscreenTabs + engineFullscreenTabs where tab.liveState.isFullscreen { runtime.browser(for: tab)?.exitFullscreen() }
  }

  /// The browser window is closing (its views stop updating): the pages leave fullscreen and their windows close at
  /// once, without animating out of full screen (AppKit can ignore that toggle while the browser window closes). A
  /// page in the engine's own window leaves it the engine's way.
  func closeHTMLFullscreenWindows() {
    for controller in htmlFullscreenWindows { controller.end(animated: false) }
    for tab in engineFullscreenTabs { runtime.browser(for: tab)?.exitFullscreen() }
  }

  /// This window's pages that the engine's own fullscreen window shows (WebKit's: `BrowserState
  /// .isInOwnFullscreenWindow`), whether its panes still show them or went to other pages meanwhile. The shell presents
  /// nothing for them: the engine moves the page and gives it back.
  var engineFullscreenTabs: [BrowserTab] {
    let kept = engineFullscreenTabIDs.compactMap { runtime.anyTab(withID: $0) }.filter { $0.liveState.inEngineFullscreenWindow }
    return kept + displayedEngineFullscreenTabs.filter { tab in !kept.contains { $0 === tab } }
  }

  /// The ones its panes show now (the window takes them as its own: `engineFullscreenTabIDs`).
  private var displayedEngineFullscreenTabs: [BrowserTab] {
    [displayedPrimaryTab, displayedSecondaryTab].compactMap { $0 }.filter { $0.liveState.inEngineFullscreenWindow }
  }

  /// The page's video into Picture in Picture, or back (the shortcut, the command, the top bar's and the player card's
  /// buttons). From a page's full screen (its own window, in a Space of its own; or its mini-window's), the page leaves
  /// full screen first and the video goes once that window is out of it: asked at once, the floating window came up in
  /// the Space being left, and went with it. The page's own exit-and-wait (`togglePictureInPicture` in the engine)
  /// only covers the page's side.
  func togglePictureInPicture(of tab: BrowserTab) {
    guard let browser = runtime.browser(for: tab) else { return }
    // Pressed again while the first press still waits on full screen: that one's undone, nothing toggles.
    if pictureInPictureAfterFullscreen?.tabID == tab.id {
      cancelPictureInPictureAfterFullscreen(for: tab)
      return
    }
    let live = tab.liveState
    if !live.isInPictureInPicture, tab.workspace?.isPrivate != true { Analytics.capture(.pictureInPictureUsed) }
    guard !live.isInPictureInPicture, live.isFullscreen || live.inFullscreenWindow else {
      browser.togglePictureInPicture()
      return
    }
    pictureInPictureAfterFullscreen?.task.cancel()
    browser.exitFullscreen()
    // For this page's document of the moment only: another document (a reload, a page away and back), its browser
    // replaced, the card's ✕ or PiP pressed again meanwhile: nothing opens.
    let document = live.documentGeneration, browserID = browser.id, request = UUID()
    let task = Task { @MainActor [weak self, weak tab] in
      // However it ends, this request no longer waits (a newer one keeps its place): the next press starts afresh.
      defer { if self?.pictureInPictureAfterFullscreen?.request == request { self?.pictureInPictureAfterFullscreen = nil } }
      let deadline = ContinuousClock.now + Self.fullscreenExitWait
      while ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled, let tab, self?.isClosed == false else { return }
        if !tab.liveState.isFullscreen && !Self.pageIsInFullScreenWindow(tab) { break }
      }
      // The Space change ends a moment after the window says it left.
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled, let tab, let self, !self.isClosed, !tab.liveState.isInPictureInPicture,
            tab.liveState.documentGeneration == document,
            let browser = self.runtime.browser(for: tab), browser.id == browserID else { return }
      browser.togglePictureInPicture()
    }
    pictureInPictureAfterFullscreen = (tab.id, request, task)
  }

  /// Picture in Picture asked from `tab`'s full screen, still waiting, isn't wanted any more (the player card's ✕).
  func cancelPictureInPictureAfterFullscreen(for tab: BrowserTab) {
    guard let pending = pictureInPictureAfterFullscreen, pending.tabID == tab.id else { return }
    pending.task.cancel()
    pictureInPictureAfterFullscreen = nil
  }

  /// How long Picture in Picture waits for a page to leave full screen before it's asked anyway.
  static let fullscreenExitWait: Duration = .seconds(4)

  /// A window still in macOS full screen shows the page: its full-screen video window, or its mini-window.
  static func pageIsInFullScreenWindow(_ tab: BrowserTab) -> Bool {
    // The engine's own (WebKit's), until it has given the page back.
    if tab.liveState.inEngineFullscreenWindow { return true }
    return NSApp.windows.contains { window in
      guard window.isVisible else { return false }
      if let fullscreen = window as? HTMLFullscreenWindow { return fullscreen.tabID == tab.id }
      return window is MiniWindow && tab.liveState.miniWindowID != nil && window.styleMask.contains(.fullScreen)
        && (window.windowController as? MiniWindowController)?.tab === tab
    }
  }

  /// Fullscreen window of `window`'s page, if it is one (the keyboard snapshot treats it as a separate window).
  func htmlFullscreenTab(in window: NSWindow) -> BrowserTab? {
    htmlFullscreenWindows.first { $0.window === window && !$0.state.isEnding }?.tab
  }

  /// Esc exits HTML fullscreen (from the engine's key path; the command pipeline passes Esc through to the page).
  func handleHTMLFullscreenKey(_ event: NSEvent, from tab: BrowserTab?) -> Bool {
    guard event.type == .keyDown, event.keyCode == 53,
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
          let tab, tab.liveState.isFullscreen else { return false }
    runtime.browser(for: tab)?.exitFullscreen()
    return true
  }
}

/// What the fullscreen window's view follows.
@MainActor
@Observable
final class HTMLFullscreenWindowState {
  /// The page left fullscreen: the window is on its way out and no longer holds the page.
  var isEnding = false
}

/// The window a page's HTML fullscreen is presented in: black, the page edge to edge,
/// in macOS full screen in a Space of its own. Closed once it is back out of full screen.
@MainActor
final class HTMLFullscreenWindowController: NSWindowController, NSWindowDelegate {
  let tab: BrowserTab
  let state = HTMLFullscreenWindowState()
  /// Held until the window closes (`onClose` lets the browser window's state drop it).
  private let app: AppState
  private let onClose: (HTMLFullscreenWindowController) -> Void
  private enum Phase { case windowed, entering, fullScreen, exiting }
  private var phase = Phase.windowed
  /// Closing hands the keys back to the browser window (not when that window is the one closing).
  private var returnsKeyToBrowserWindow = true
  /// How long the window waits for a full-screen transition before it closes anyway.
  private static let transitionDeadline: Duration = .seconds(3)

  init(tab: BrowserTab, app: AppState, frame: NSRect, onClose: @escaping (HTMLFullscreenWindowController) -> Void) {
    self.tab = tab
    self.app = app
    self.onClose = onClose
    let window = HTMLFullscreenWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                      backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.backgroundColor = .black
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.collectionBehavior = [.fullScreenPrimary]
    window.tabID = tab.id
    window.title = tab.titleForWindow
    // Unwrap first: `…?.handleWindowKeyEvent(event) ?? event` would turn a consumed key (nil) back into the event.
    window.keyEventFallback = { [weak services = app.services] event in
      guard let monitor = services?.commandSystem?.monitor else { return event }
      return monitor.handleWindowKeyEvent(event)
    }
    super.init(window: window)
    window.delegate = self
    window.contentView = Self.makeRootView(tab: tab, state: state, app: app, window: window)
    window.setFrame(frame, display: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// The page still belongs here: it is fullscreen, has its browser, and wasn't closed or popped out.
  var staysOpen: Bool {
    let live = tab.liveState
    return live.isFullscreen && live.hasBrowser && !live.pendingDeletion && live.miniWindowID == nil
  }

  func present() {
    // Asked while macOS is still changing Space towards the browser window (it was brought forward from another
    // video's full-screen Space): the window would go full screen in the Space being left and macOS takes it straight
    // back out, which ends the page's fullscreen. It goes once that Space change is done (at most a second).
    if let main = app.mainWindow, main.isVisible, !main.isOnActiveSpace || NSApp.keyWindow is HTMLFullscreenWindow {
      spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.spaceChangeDone() }
      }
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: Self.spaceChangeWait)
        self?.spaceChangeDone()
      }
      return
    }
    enterFullScreen()
  }

  /// Set while `present` waits for a Space change.
  private var spaceChangeObserver: NSObjectProtocol?
  private static let spaceChangeWait: Duration = .seconds(1)

  private func spaceChangeDone() {
    guard let observer = spaceChangeObserver else { return }
    NSWorkspace.shared.notificationCenter.removeObserver(observer)
    spaceChangeObserver = nil
    if !state.isEnding { enterFullScreen() }
  }

  private func enterFullScreen() {
    guard let window else { return }
    window.makeKeyAndOrderFront(nil)
    window.toggleFullScreen(nil)
    if let browser = app.runtime.browser(for: tab) { app.runtime.focusPage(browser, in: window) }
    // AppKit can ignore the toggle without a word (a Space change under way), or start it and never finish: a window
    // not in full screen by the deadline ends rather than staying a plain window over the browser.
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.transitionDeadline)
      guard let self, !self.state.isEnding, self.phase == .windowed || self.phase == .entering else { return }
      let stalled = self.phase == .entering
      self.end()
      if stalled { self.close() }
    }
  }

  /// The page goes back to its pane (leaving HTML fullscreen if it hasn't yet); the window leaves full screen (once
  /// entering it is done) and closes. `animated: false` closes it straight away.
  func end(animated: Bool = true) {
    if !animated { returnsKeyToBrowserWindow = false }
    guard !state.isEnding else {
      // Already on its way out (⌘W, Esc) when its browser window closes: no waiting for the animation any more.
      if !animated, window?.isVisible == true { close() }
      return
    }
    state.isEnding = true
    if tab.liveState.inFullscreenWindow { tab.liveState.inFullscreenWindow = false }
    if tab.liveState.isFullscreen {
      tab.liveState.fullscreenExitPending = true
      app.runtime.browser(for: tab)?.exitFullscreen()
    }
    app.syncEngineVisibility()
    switch phase {
    case .windowed: close()
    case _ where !animated: close()
    // Ended from the browser window (its placeholder, the page's tab closed) with the video in a Space you aren't
    // looking at: leaving full screen there would take you to that Space for the animation and back.
    case .fullScreen where window?.isOnActiveSpace == false: close()
    case .fullScreen:
      window?.toggleFullScreen(nil)
      closeAfterDeadline()
    case .entering, .exiting: closeAfterDeadline()  // windowDidEnterFullScreen / windowDidExitFullScreen go on from there.
    }
  }

  /// AppKit ignores a full-screen toggle it can't start (another window's transition or a Space change under way), and
  /// a transition can stall without its last notification: a window still there after the deadline closes without the
  /// animation.
  private func closeAfterDeadline() {
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.transitionDeadline)
      guard let self, self.window?.isVisible == true else { return }
      self.close()
    }
  }

  /// The browser window takes the keys back when this one was in front.
  override func close() {
    if returnsKeyToBrowserWindow, window?.isKeyWindow == true, !app.isClosed, let main = app.mainWindow, main.isVisible {
      main.makeKeyAndOrderFront(nil)
    }
    super.close()
  }

  // MARK: NSWindowDelegate

  /// ⌘W and the close button (shown in full screen) take the page out of fullscreen; the window closes after.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    end()
    return false
  }

  func windowWillEnterFullScreen(_ notification: Notification) { phase = .entering }

  func windowDidEnterFullScreen(_ notification: Notification) {
    phase = .fullScreen
    if state.isEnding { window?.toggleFullScreen(nil) } else if let browser = app.runtime.browser(for: tab) {
      app.runtime.focusPage(browser, in: window)
    }
  }

  /// macOS wouldn't take the window to full screen: the page leaves HTML fullscreen and goes back to its pane rather
  /// than staying in a plain window.
  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    phase = .windowed
    if state.isEnding { close() } else { end() }
  }

  /// Leaving full screen (green button, ⌃⌘F, Esc in Mission Control) also takes the page out of HTML fullscreen.
  func windowWillExitFullScreen(_ notification: Notification) {
    phase = .exiting
    if !state.isEnding, tab.liveState.isFullscreen { app.runtime.browser(for: tab)?.exitFullscreen() }
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    phase = .windowed
    if state.isEnding { close() } else { end() }
  }

  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    phase = .fullScreen
    if state.isEnding { close() } else { end(animated: false) }
  }

  func windowWillClose(_ notification: Notification) {
    if let observer = spaceChangeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      spaceChangeObserver = nil
    }
    if !state.isEnding {
      state.isEnding = true
      if tab.liveState.inFullscreenWindow { tab.liveState.inFullscreenWindow = false }
    }
    onClose(self)
  }
}

final class HTMLFullscreenWindow: NSWindow {
  /// The page it presents.
  var tabID: UUID?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  /// See `MainWindow.keyEventFallback`: ⌘W and the PiP shortcut (`KeyboardFocusSnapshot.Window.other`).
  var keyEventFallback: (@MainActor (NSEvent) -> NSEvent?)?

  // Pointer action: none — keys only
  override func sendEvent(_ event: NSEvent) {
    switch PageCardsLayerView.filter(event, in: self) {
    case .drop: return
    case .resend(let first): return sendEvent(first)
    case .pass: break
    }
    PageCardsLayerView.linkFieldsBeforeTab(event, in: self)
    guard event.type == .keyDown || event.type == .keyUp, let fallback = keyEventFallback else { return super.sendEvent(event) }
    if let event = fallback(event) { super.sendEvent(event) }
  }
}

