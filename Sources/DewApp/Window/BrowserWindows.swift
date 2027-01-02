import AppKit
import Observation
import DewCore

/// The browser windows (the same session on more monitors, or side by side). Each window is an
/// `AppState` over the shared `AppServices`, so there is one copy of every workspace and page: what one window changes
/// is changed for all of them, and a closed window leaves nothing to merge.
///
/// - The active window is the one last made key. The library's current workspace and open favorite are its own
///   (`activate`); commands, the command bar, extension popups and model side effects act on it.
/// - A workspace shows in one window at a time: a switch to one another window shows brings that window forward
///   (`BrowserLibrary.windowStateDidChange`); next / previous and the automatic switches skip them
///   (`BrowserLibrary.visibleWorkspacesInThisWindow`). A favorite shows in one window too: opening it in one takes it
///   out of another.
/// - Model and engine side effects (`ActionEffects`, `TabRuntimeHost`) go to the active window, a page's questions to
///   the window that shows the page.
/// - The windows open at quit come back at the next launch, each on its workspace and with its own layout
///   (`restoreSavedWindows`: sidebar and right panel saved per window, `ShellLayoutStore`).
@MainActor
final class BrowserWindows {
  private unowned let services: AppServices

  private struct Entry {
    let app: AppState
    var controller: MainWindowController?
    /// The workspace `openNewWindow(on:frame:)` opened this window for, for its Undo (`closeNewWindow(openedFor:)`): it
    /// goes with the window.
    var tornOffFor: UUID?
  }

  /// In opening order.
  private var entries: [Entry] = []
  /// The window last made key (it stays while it closes, until another one is active).
  private(set) weak var active: AppState?
  /// Set while `activate` gives the library the active window's workspace and favorite (not a switch to follow).
  private var applyingActiveWindow = false
  /// The app is quitting (`prepareForQuit`): windows closing now keep the saved windows and their workspaces as they are.
  private(set) var quitting = false
  /// Windows that became key while the app was quitting and didn't become the active one (`activate`); E2E's quit specs
  /// read it.
  private(set) var keyChangesWhileQuitting = 0
  /// The saved windows wait for sign-in or onboarding to finish (`restoreSavedWindows`); they aren't overwritten meanwhile.
  private var restorePending = false
  /// `restoreSavedWindows` is opening them: the list (and the layouts of the windows not open yet) is saved once they're all
  /// open, not after each.
  private var restoring = false
  /// What every window gets once built (key handling, drags, edge reveal…): set by `AppDelegate`.
  var configureWindow: ((AppState, MainWindowController) -> Void)?
  /// On-demand hook that constructs the first window's `MainWindowController` if cold-launch deferred it behind an
  /// external-link mini-window.
  var ensureFirstWindow: (@MainActor () -> Void)?
  /// The last window, once it closed with a mini-window still open (side effects still go somewhere).
  private var lastClosed: AppState?
  /// The window whose workspace is being left as it closes: its split-screen effects stay in it.
  private var closing: AppState?
  /// `close` is closing the last window (`shouldClose` lets it).
  private var closingLast = false
  /// Side effects before any window's state exists (none in practice: `AppDelegate` adds the first one at once).
  private lazy var detached: AppState = {
    let app = AppState(services: services, workspace: nil)
    app.windowDidClose()
    return app
  }()

  static let savedWindowsKey = "browserWindows"

  init(services: AppServices) {
    self.services = services
    services.library.windowStateDidChange = { [weak self] in self?.libraryWindowStateDidChange() }
    observeLibrary()
  }

  private var library: BrowserLibrary { services.library }

  /// The open windows' states, in opening order.
  var open: [AppState] { entries.map(\.app) }

  /// The window showing `workspace` (in its panes), if one does.
  func window(showing workspace: Workspace) -> AppState? {
    entries.first { $0.app.currentWorkspace === workspace }?.app
  }

  /// A browser window is open, on screen or not (minimized, or hidden with Dew).
  var hasOpenWindow: Bool { entries.contains { !$0.app.isClosed && $0.controller?.window != nil } }

  func controller(of app: AppState) -> MainWindowController? {
    entries.first { $0.app === app }?.controller
  }

  // MARK: Opening

  /// Registers a window's state before its window exists (the first window: services start with it active).
  func add(_ app: AppState) {
    guard !entries.contains(where: { $0.app === app }) else { return }
    entries.append(Entry(app: app, controller: nil))
    lastClosed = nil
    ToolTipGate.watch(app)
    if active == nil || active?.isClosed == true { activate(app) } else { updateOtherWindowsWorkspaces() }
  }

  /// Gives a registered state its window and the app's per-window setup.
  func attach(_ controller: MainWindowController, to app: AppState) {
    guard let index = entries.firstIndex(where: { $0.app === app }) else { return }
    entries[index].controller = controller
    configureWindow?(app, controller)
  }

  /// Builds a window on `workspace` and shows it: in front and key, or behind the active one (`makeKey` false: restored
  /// at launch), or behind every app's windows (`behindEverything`: an agent session's, opened while the person works in
  /// another app). Out of full screen either way. `windowID`: a saved window's (restored at launch), with its layout; nil,
  /// a new window, which starts with the active window's layout, its right panel closed (`WindowLayouts.copyLayout`).
  /// - Parameter beforeShow: what the window shows first, made once it's started and active and before it's ordered
  ///   in (a new window's New Page): the window's views take it in an update flush then, so its first frame has it.
  @discardableResult
  func openWindow(showing workspace: Workspace?, frame: NSRect?, makeKey: Bool = true, behindEverything: Bool = false,
                  windowID: UUID? = nil, beforeShow: ((AppState) -> Void)? = nil) -> AppState {
    let id = windowID ?? UUID()
    if windowID == nil, let source = layoutSource {
      WindowLayouts.copyLayout(from: source.windowID, to: id, in: services.defaults)
    }
    let app = AppState(services: services, workspace: workspace, windowID: id)
    add(app)
    // Its overlay layers (toasts, modals, the command bar, Peek, Catch the Raccoon) made when first wanted, as the
    // launch's first window's are: about 20-25 ms off a new window's first frame. Saved windows restored at launch
    // (`restoreSavedWindows`) open here too and make theirs the same way (`DEW_NEW_WINDOW_OVERLAYS=eager`: all at once,
    // as before).
    let controller = MainWindowController(app: app, frame: frame, deferOverlays: !Self.eagerOverlays)
    attach(controller, to: app)
    app.start()
    if makeKey {
      activate(app)
      // Ordered in, the window draws at once (`makeKeyAndOrderFront`), before this turn's update flush: what it shows
      // first is made and handed to its views here. Made after, it came a turn later (an empty workspace first).
      if let beforeShow {
        beforeShow(app)
        UpdateCycle.shared.flush()
      }
      controller.showAndRestoreFullScreen(false)
    } else {
      // Behind the others, and out of full screen: a full-screen window would take the screen (and the keyboard) from
      // the first window as it opens.
      app.isKeyWindow = false
      if behindEverything {
        controller.window?.orderBack(nil)
      } else if let front = active?.window, front.isVisible, front !== controller.window {
        controller.window?.order(.below, relativeTo: front.windowNumber)
      } else {
        controller.window?.orderFront(nil)
      }
    }
    saveWindows()
    return app
  }

  /// File › New Window, ⌥⌘N: a window on the first workspace no window shows, else on a new workspace with its name field open (as W makes
  /// one, never a throwaway quick workspace), cascaded from the active window. AppleScript's `make
  /// new window` (`ScriptWindow`) opens it without the command bar or name field (`presentsSearch`), and `private` on a
  /// new private workspace.
  @discardableResult
  func openNewWindow(presentsSearch: Bool = true, private isPrivate: Bool = false) -> AppState? {
    ensureFirstWindow?()
    guard !services.requiresSignIn, services.onboarding == nil else { return nil }
    let free = isPrivate ? nil : library.firstWorkspaceInNoWindow
    let workspace = free ?? (isPrivate ? services.actions.createPrivateWorkspace(goTo: false)
                                       : services.actions.createUntitledWorkspace(goTo: false))
    // A private workspace's New Page is there in the window's first frame (its row, the top bar, the page and its search), made before the
    // window is ordered in.
    let makesNewPage = isPrivate
    let app = openWindow(showing: workspace, frame: cascadedFrame(),
                         beforeShow: makesNewPage ? { app in if app.isActiveWindow { app.newPage(inSide: false) } } : nil)
    if isPrivate { app.privateWindowWorkspaceID = workspace.id }
    guard free == nil, app.isActiveWindow else { return app }
    if !isPrivate {
      if presentsSearch { app.startEditingWorkspace(workspace.id, attribute: .title) }
      return app
    }
    // Its New Page's own search (never a Lazy Search over the New Page). The window's first frame shows it at
    // rest, the New Page's own card (as a New Page restored at launch shows it), and the live bar is made, laid out and
    // takes the keyboard right after that frame's commit: building it held the first frame back. Keys typed meanwhile
    // wait for its field (`KeyboardMonitor.holdsForCommandBar`) and reach it in order.
    if presentsSearch, let env = services.commandSystem?.env {
      app.newPageSearchWaitsForFirstCommit = !Self.searchInFirstFrame
      env.presentLazySearch(createLastTab: true)
      if app.newPageSearchWaitsForFirstCommit { attachNewPageSearchAfterCommit(app, session: env.modals.modalID) }
    }
    return app
  }

  /// `DEW_NEW_WINDOW_OVERLAYS=eager` (read once): a new window makes its overlay layers at once (A/B).
  static let eagerOverlays = ProcessInfo.processInfo.environment["DEW_NEW_WINDOW_OVERLAYS"] == "eager"

  /// `DEW_NEW_WINDOW_SEARCH_FIRST_FRAME=1` (read once): a new window's New Page search is live in its first frame, as
  /// before (A/B).
  static let searchInFirstFrame = ProcessInfo.processInfo.environment["DEW_NEW_WINDOW_SEARCH_FIRST_FRAME"] == "1"

  /// Once the new window's first frame is committed (Core Animation's observer runs at 2,000,000 on these activities;
  /// this one at 2,000,002, after the after-commit work at 2,000,001, the engine's visibility sync):
  /// its New Page's search is made live for `session`, laid out, and its field takes the keyboard, which hands it the
  /// keys held since (`KeyboardMonitor.commandBarFieldTookKeyboard`).
  private func attachNewPageSearchAfterCommit(_ app: AppState, session: UUID) {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_000_002) { [weak app] _, _ in
      MainActor.assumeIsolated {
        guard let app, app.newPageSearchWaitsForFirstCommit else { return }
        app.newPageSearchWaitsForFirstCommit = false
        guard !app.isClosed else { return }
        NewPageSearchHost.layOutOpening(session)
        if let field = CommandBarFieldRegistry.field, field.commandBarSession == session, let window = field.window,
           window === app.window, window.isKeyWindow {
          _ = field.takeKeyboardFocus()
        }
        // This runs as the main thread goes to sleep: wake it, so the live search and its focus commit, and the held
        // keys it was handed are read, now rather than at the next event.
        CFRunLoopWakeUp(CFRunLoopGetMain())
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  /// The window a new one takes its layout from: the active one, else the last one closed (every window closed, a
  /// mini-window's page coming back).
  private var layoutSource: AppState? {
    if let active, !active.isClosed { return active }
    return lastClosed ?? active
  }

  /// The active window's frame moved down and right, like a document window's cascade.
  private func cascadedFrame() -> NSRect? {
    guard let controller = active.flatMap(controller(of:)) else { return nil }
    var frame = controller.windowedFrame
    frame.origin.x += 28
    frame.origin.y -= 28
    return frame
  }

  /// The windows of the last quit aren't back yet (signed out or setting up: they open once that's done).
  var isRestoringWindows: Bool { restorePending }

  /// Marks saved windows as pending restore so early `saveWindows()` calls before `restoreSavedWindows()` runs
  /// (after Window 1 paints its first frame) never overwrite the saved multi-window list.
  func deferSavedWindowsRestore() {
    restorePending = true
  }

  /// Restores the saved background windows right after Window 1's first Core Animation commit (same order 2,000,001
  /// run-loop observer pattern as `AppState.syncEngineVisibilityAfterCommit`), keeping `LaunchAfterShow` untouched.
  func scheduleDeferredSavedWindowsRestore() {
    guard restorePending else { return }
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    guard let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_000_001, { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, !self.quitting, !self.entries.isEmpty, self.restorePending else { return }
        LaunchMarks.mark("windows.restoreStart")
        self.restoreSavedWindows()
        LaunchMarks.mark("windows.restored")
      }
    }) else {
      restoreSavedWindows()
      return
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }
  /// Opens the other windows that were open at the last quit, each on its workspace and where it was (behind the first
  /// one, which shows the library's current workspace: the active window's then). A window whose workspace is gone or
  /// already shown isn't reopened, nor one an earlier build left on agents' chats, which no window shows now.
  func restoreSavedWindows() {
    guard !quitting, !entries.isEmpty else { return }
    guard !services.requiresSignIn, services.onboarding == nil else {
      restorePending = true
      restoreOnceSignedIn()
      return
    }
    restorePending = false
    let saved = Self.savedWindows(in: services.defaults)
    guard saved.count > 1 else { return }
    restoring = true
    for entry in saved {
      // A window left on External links opens where its pages went (`BrowserLibrary.savedWindowWorkspaceID`).
      guard let saved = entry.workspaceID, case let id = library.savedWindowWorkspaceID(saved),
            let workspace = library.visibleWorkspaces.first(where: { $0.id == id }),
            window(showing: workspace) == nil, !entries.contains(where: { $0.app.windowID == entry.id }) else { continue }
      // A launch in the background: behind the other apps' windows, not over the one in front (`orderFront` is the
      // branch with no window of ours showing yet).
      openWindow(showing: workspace, frame: NSRectFromString(entry.frame), makeKey: false,
                 behindEverything: AppActivation.suppressedAtLaunch && !NSApp.isActive, windowID: entry.id)
    }
    restoring = false
    saveWindows()
  }

  /// Signed in, onboarding finished: the saved windows open then.
  private func restoreOnceSignedIn() {
    withObservationTracking {
      _ = services.requiresSignIn
      _ = services.onboarding
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.restorePending else { return }
        self.restoreSavedWindows()
      }
    }
  }

  // MARK: The active window

  /// `app`'s window became key: it is the active window. The library takes its workspace and favorite (no switch: nothing
  /// is left behind in the window before), the command system acts on it, and what hung from the previous one closes.
  func activate(_ app: AppState) {
    guard active !== app, !app.isClosed, entries.contains(where: { $0.app === app }) else { return }
    // Quitting, the windows leave the screen one by one (`AppDelegate.leaveScreenForQuit`) and AppKit makes the next one
    // key: it doesn't become the active one, or its workspace would be the current one the session saves last (the next
    // launch's first window), its pages refreshed and the extensions told just before the engine goes.
    if quitting {
      keyChangesWhileQuitting += 1
      return
    }
    let previous = active
    if let previous, !previous.isClosed { leaveActiveWindow(previous) }
    previous?.isActiveWindow = false
    active = app
    app.isActiveWindow = true
    applyingActiveWindow = true
    updateOtherWindowsWorkspaces()
    if library.activeFavorite !== app.activeFavorite { library.activeFavorite = app.activeFavorite }
    if library.currentWorkspace !== app.currentWorkspace { library.currentWorkspace = app.currentWorkspace }
    applyingActiveWindow = false
    // Every window's workspace counts as current for notifications.
    app.updateNotificationMuting()
    services.commandSystem?.retarget(to: app)
    if let env = services.commandSystem?.env, app.focus.overrideMode != env.keyboard.overrideMode {
      app.focus.overrideMode = env.keyboard.overrideMode
    }
    app.didBecomeActiveWindow()
    // The first window's state, before its window and the services start: it shows its pages once started
    // (`AppState.start`), not before the engine preferences, page scripts and hooks are in place.
    guard controller(of: app) != nil else { return }
    if let previous, previous.currentWorkspace !== app.currentWorkspace { services.extensions?.workspaceDidChange() }
    if let previous, !previous.isClosed { previous.refreshDisplayedTabs(immediately: true) }
    app.refreshDisplayedTabs(immediately: true)
    // Its page in front may be another than the last window's with the same workspace: the side panel follows it.
    services.extensions?.sidePanels.activePageDidChange()
    controller(of: app)?.windowBecameActive()
    saveWindows()
  }

  /// What belongs to the active window ends as another one becomes active: the command bar and its modals (not one
  /// shown in a mini-window), an extension popup and the held-⌘ badges.
  private func leaveActiveWindow(_ app: AppState) {
    if let env = services.commandSystem?.env, env.modals.modal != nil, !env.modals.showingInMiniWindow { env.modals.dismiss() }
    services.extensions?.closePopup()
    app.commandHold.endHolds()
    app.workspaceRow.resetAll()
    // A held override key is the next window's now: this one's sidebar peek ends.
    app.focus.overrideMode = false
  }

  /// Makes `app` the active window and brings its window forward.
  /// - Parameter followToDesktop: left on another desktop (not minimized, not in full screen: macOS goes to those), the
  ///   person is taken to it (`DesktopFollow`): with Dew already active, ordering it front makes it key there unseen.
  ///   Without it, the window's own bring-forward still does when it can tell the person asked (`DesktopFollow.follows`):
  ///   pass it where it can't, as when Dew isn't active yet.
  func bringForward(_ app: AppState, followToDesktop: Bool = false) {
    ensureFirstWindow?()
    NotificationCenter.default.post(name: ExitKeyKeeper.windowChosen, object: nil)  // a mini-window leaving full screen lets it be
    activate(app)
    guard let window = controller(of: app)?.window else { return }
    let elsewhere = followToDesktop && window.isVisible && !window.isMiniaturized && !window.isOnActiveSpace
      && !window.styleMask.contains(.fullScreen) && !TestLaunch.keepsOwnDesktop
    if window.isMiniaturized { window.deminiaturize(nil) }
    if elsewhere { return DesktopFollow.go(to: window, engine: app.engine) }
    window.makeKeyAndOrderFront(nil)
  }

  /// The active window, brought forward; a new one on the current workspace when every browser window is closed (a
  /// mini-window's page coming back). `followToDesktop`: as `bringForward`'s.
  func showActiveWindow(followToDesktop: Bool = false) {
    ensureFirstWindow?()
    if let active, !active.isClosed {
      bringForward(active, followToDesktop: followToDesktop)
    } else if !services.requiresSignIn {
      openWindow(showing: library.currentWorkspace, frame: nil)
    }
  }

  /// A click on Dew's Dock icon (`applicationShouldHandleReopen`). With a browser window, a mini-window or a page's
  /// full screen on screen, nothing more: macOS brings Dew forward with the window that was in front, as in any Mac app
  /// (a mini-window stays in front, not the main window). With none (all closed or minimized), the
  /// active window comes back, or a new one opens. Hidden (⌘H), Dew shows its windows first: they count as on screen.
  /// With none on the desktop showing and a browser window the one in front, the person is taken to the active window's
  /// (`DesktopFollow`): macOS would go there itself, but not with the page's own window attached to it. A mini-window or a
  /// page's full screen in front is left to macOS, as above, and so is all of it with Desktop & Dock's "switch to a Space
  /// with open windows" off: Dew comes in front and the person stays on their desktop, as with other apps.
  func reopen() {
    if NSApp.isHidden { NSApp.unhideWithoutActivation() }
    guard !Self.hasWindowOnScreen else {
      if !Self.hasWindowOnActiveSpace, Self.frontWindowOnScreen is MainWindow, DesktopFollow.macOSSwitches {
        showActiveWindow(followToDesktop: true)
      }
      return
    }
    showActiveWindow()
  }

  /// The front-most of the windows `hasWindowOnScreen` counts, on any desktop (the window server's order).
  static var frontWindowOnScreen: NSWindow? {
    (NSWindow.windowNumbers(options: [.allSpaces]) ?? []).lazy.compactMap { NSApp.window(withWindowNumber: $0.intValue) }.first {
      ($0 is MainWindow || $0 is MiniWindow || $0 is HTMLFullscreenWindow) && $0.isVisible && !$0.isMiniaturized
    }
  }

  /// One of the windows `hasWindowOnScreen` counts is on the desktop showing.
  static var hasWindowOnActiveSpace: Bool {
    NSApp.windows.contains {
      ($0 is MainWindow || $0 is MiniWindow || $0 is HTMLFullscreenWindow) && $0.isVisible && !$0.isMiniaturized && $0.isOnActiveSpace
    }
  }

  /// A browser window, mini-window or page full screen is shown and not minimized (in any Space). Panels (the quick
  /// search bar, Picture in Picture, tooltips) and sign-in windows don't count: with only those, a Dock click shows the
  /// active window as before.
  static var hasWindowOnScreen: Bool {
    NSApp.windows.contains { ($0 is MainWindow || $0 is MiniWindow || $0 is HTMLFullscreenWindow) && $0.isVisible && !$0.isMiniaturized }
  }

  /// The library's current workspace or favorite changed (a switch, a page opened, a favorite left…): the active window
  /// shows it — or, when another window shows that workspace, that window comes forward with it and the active one keeps
  /// its own.
  private func libraryWindowStateDidChange() {
    guard !applyingActiveWindow, let active, !active.isClosed else { return }
    if let workspace = library.currentWorkspace, workspace !== active.currentWorkspace,
       let owner = entries.first(where: { $0.app !== active && !$0.app.isClosed && $0.app.currentWorkspace === workspace })?.app {
      bringForward(owner)
      return
    }
    if active.shownWorkspace !== library.currentWorkspace { active.shownWorkspace = library.currentWorkspace }
    guard active.activeFavorite !== library.activeFavorite else { return }
    active.activeFavorite = library.activeFavorite
    guard let favorite = library.activeFavorite else { return }
    // Its page can be in one window only: another window showing it goes back to its workspace's page.
    for entry in entries where entry.app !== active && entry.app.activeFavorite === favorite {
      entry.app.activeFavorite = nil
      entry.app.refreshDisplayedTabs(immediately: true)
    }
  }

  /// The library learns which workspaces the other windows show.
  private func updateOtherWindowsWorkspaces() {
    let others = entries.filter { $0.app !== active && !$0.app.isClosed }.compactMap(\.app.currentWorkspace)
    guard others.map(ObjectIdentifier.init) != library.otherWindowsWorkspaces.map(ObjectIdentifier.init) else { return }
    library.otherWindowsWorkspaces = others
  }

  // MARK: Workspaces going away

  /// Re-checks the windows whenever workspaces or favorites come and go (`validateWindows`).
  private func observeLibrary() {
    withObservationTracking {
      _ = library.workspaces
      _ = library.archivedWorkspaces
      _ = library.favoriteSets
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.validateWindows()
        self?.observeLibrary()
      }
    }
  }

  /// A window whose workspace was archived or deleted (from another window, by cloud sync…) shows the first workspace
  /// no window shows, else it closes (no throwaway workspace is
  /// made for it); in another window than the active one (whose favorite the actions keep), a favorite that left its set
  /// closes.
  func validateWindows() {
    for entry in entries where !entry.app.isClosed {
      let app = entry.app
      var changed = false
      if app !== active, let favorite = app.activeFavorite, !favorite.isFavorite || favorite.favoriteScope != app.currentWorkspace?.favoriteScope {
        app.activeFavorite = nil
        changed = true
      }
      if let workspace = app.currentWorkspace, !library.workspaces.contains(workspace) {
        guard let replacement = library.firstWorkspaceInNoWindow else {
          // Its last window stays (with a workspace of its own, made as W makes one): only another one closes.
          if entries.filter({ !$0.app.isClosed }).count > 1 {
            close(app)
          } else {
            // (Dew's doing, not the person's: nothing for Tips to count.)
            let made = services.actions.hints.automated { services.actions.createUntitledWorkspace(goTo: app === active, editTitle: false) }
            if app !== active { app.shownWorkspace = made; app.activeFavorite = nil; updateOtherWindowsWorkspaces() }
            app.refreshDisplayedTabs(immediately: true)
          }
          continue
        }
        if app === active {
          services.actions.goToWorkspace(replacement, userInitiated: false)
        } else {
          app.shownWorkspace = replacement
          app.activeFavorite = nil
          updateOtherWindowsWorkspaces()
        }
        changed = true
      }
      if changed { app.refreshDisplayedTabs(immediately: true) }
    }
    updateOtherWindowsWorkspaces()
  }

  // MARK: Closing

  /// `app`'s window is closing: its questions are answered no, mini-windows it opened move to another window, the next
  /// window in front becomes active, and its workspace is left as a switch away leaves one (fresh New Pages go, an
  /// emptied quick workspace is deleted). The workspace keeps everything done in it; its pages are freed after a few
  /// seconds unless a window shows it again (`TabRuntime.releasePagesOfClosedWindow`).
  func windowWillClose(_ app: AppState) {
    guard !quitting, let index = entries.firstIndex(where: { $0.app === app }) else { return }
    let wasActive = active === app
    let workspace = app.currentWorkspace
    // The last window: what the next launch reopens (this one, the app is quitting).
    if entries.count == 1 { saveWindows() }
    if wasActive { leaveActiveWindow(app) }
    // A running job's page's held kind goes back to the needs-you list unanswered: not the person's no.
    // Its page's own card too, shown over a page of this window: the page stays, and its browser going later
    // would answer it Dew's no (`PageCards.browserGone`).
    services.needsYou.windowClosing(app.modals)
    services.needsYou.holdQuestions(ofPages: Set([app.displayedPrimaryTab, app.displayedSecondaryTab].compactMap { $0?.id }))
    for modal in app.modals.take() {
      if case .popup(let handle, _) = modal { services.runtime.closePopup(handle) } else { ModalPresenter.answerDefault(modal) }
    }
    app.closeHTMLFullscreenWindows()
    app.windowDidClose()
    services.hints?.windowClosed(app)
    // The controller (and its window) go once AppKit is done closing it.
    let controller = entries[index].controller
    Task { @MainActor in _ = controller }
    entries.remove(at: index)
    guard let next = frontmostWindow() else {
      lastClosed = app
      syncVisibility()
      return
    }
    services.miniWindows.rehome(from: app, to: next)
    if wasActive {
      activate(next)
    } else {
      updateOtherWindowsWorkspaces()
      next.updateNotificationMuting()
    }
    syncVisibility()
    if let workspace, library.workspaces.contains(workspace), window(showing: workspace) == nil {
      // A side New Page going closes this window's split screen, not the next one's.
      closing = app
      services.actions.windowDidLeave(workspace)
      closing = nil
      if library.workspaces.contains(workspace) {
        // Its pages' Peeks waiting with them close (no Undo), as the one it drew did: they'd keep the pages loaded for
        // good (a page with a pop-up stays loaded, `SuspensionPolicy`).
        for tab in workspace.tabs { PeekParking.drop(tab.id, app: app) }
        services.runtime.releasePagesOfClosedWindow(showing: workspace)
      }
    }
    saveWindows()
  }

  /// Whether `app`'s window may close as asked from outside Dew's own close (the system's close button, shown in full
  /// screen; a script's `close window`): the last browser window goes the way its close light does (`close`), its
  /// mini-windows and every other window with it, so the app quits. Closed on its own, it left the mini-windows open and
  /// Dew running with no browser window.
  func shouldClose(_ app: AppState) -> Bool {
    guard !quitting, !closingLast, entries.contains(where: { $0.app === app }) else { return true }
    guard entries.filter({ !$0.app.isClosed }).count == 1 else {
      // Another browser window stays: Undo opens this one's workspace again where it was. Before
      // `windowWillClose`, so an emptied incognito workspace it deletes comes back first. Dew's own closes (`close()`:
      // quitting, the last window's others, an account switch, an agent session's end) don't ask here, and register none.
      if let workspace = app.currentWorkspace {
        services.actions.registerWindowClosed(on: workspace, frame: controller(of: app)?.window?.frame)
      }
      return true
    }
    // After this close request has returned: `close` asks the window to close again.
    Task { @MainActor [weak self, weak app] in
      guard let self, let app, !app.isClosed else { return }
      self.close(app)
    }
    return false
  }

  /// The open window nearest the front.
  private func frontmostWindow() -> AppState? {
    for window in NSApp.orderedWindows {
      if let app = entries.first(where: { $0.controller?.window === window })?.app, !app.isClosed { return app }
    }
    return entries.last { !$0.app.isClosed }?.app
  }

  /// Close Window (⇧⌘W) and the close light: this window, or — the last one — every window, so the app quits.
  func close(_ app: AppState) {
    guard let window = controller(of: app)?.window else { return }
    if entries.filter({ !$0.app.isClosed }).count > 1 {
      window.performClose(nil)
      return
    }
    closingLast = true
    defer { closingLast = false }
    for tab in services.miniWindows.tabs { services.miniWindows.close(tabID: tab.id) }
    for other in NSApp.windows where other !== window && other.isVisible && !(other is NSPanel) {
      other.close()
    }
    window.performClose(nil)
  }

  // MARK: What the engine shows

  /// The page in front of the person: the one shown in the key window's focused pane (or the key mini-window's), while
  /// Dew is the active app and that window is on screen. Nil otherwise (Hindsight counts reading time by it).
  func frontPage() -> BrowserTab? {
    guard NSApp.isActive, !NSApp.isHidden, let key = NSApp.keyWindow, key.isVisible, !key.isMiniaturized,
          key.occlusionState.contains(.visible), key.attachedSheet == nil else { return nil }
    if let tab = services.miniWindows.tabs.first(where: { services.miniWindows.window(for: $0.id) === key }) { return tab }
    guard let app = entries.first(where: { $0.controller?.window === key && !$0.app.isClosed })?.app else { return nil }
    return app.focusedTab
  }

  /// The window showing `tab` (a mini-window, else the browser window whose pane shows it) is on screen: not
  /// minimized, visible (not on another desktop, not covered), and the app not hidden (`TabRuntime.isOnScreen`).
  func isOnScreen(_ tab: BrowserTab) -> Bool {
    guard !NSApp.isHidden else { return false }
    let window = services.miniWindows.window(for: tab.id)
      ?? entries.first { entry in !entry.app.isClosed && entry.app.windowVisibleTabs.contains { $0 === tab } }?.controller?.window
    guard let window else { return false }
    return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
  }

  /// Every window's pages and the mini-windows' are on screen (rendering); the rest are hidden (throttled).
  /// `hidingOthers: false` (a workspace switch's turn): only shows them; the pages left behind stay shown until a full
  /// sync after the window's commit (`TabRuntime.setVisibleTabs(_:hidingOthers:)`).
  func syncVisibility(hidingOthers: Bool = true) {
    let runtime = services.runtime
    guard !services.requiresSignIn, services.onboarding == nil else {
      runtime.setVisibleTabs([])
      return
    }
    var visible: [BrowserTab] = []
    for entry in entries { visible += entry.app.windowVisibleTabs }
    visible += services.miniWindows.tabs
    // A settling swipe's pages under the panes' (`AppState.warmSwipeLanding`) stay shown until it ends.
    for entry in entries where !entry.app.isClosed {
      visible += entry.app.swipeWarmTabs.filter { tab in !visible.contains { $0 === tab } }
    }
    let stopping = services.actions.stoppingPages
    if !stopping.isEmpty { visible.removeAll { stopping.contains($0.id) } }
    for tab in visible {
      if runtime.browser(for: tab) == nil {
        SwitchCost.measure("browser.create") { _ = runtime.ensureBrowser(for: tab) }
      } else if tab.liveState.isDiscarded {
        runtime.ensureBrowser(for: tab)
      }
    }
    SwitchCost.measure("engine.setVisible") { runtime.setVisibleTabs(visible, hidingOthers: hidingOthers) }
  }

  /// `ids`, pages a pane of a window stopped showing in this turn, are hidden now if no window or mini-window shows them
  /// (`TabRuntime.hideNow`): their views leave the window in this turn.
  func hideLeavingPanes(_ ids: Set<UUID>) {
    guard !ids.isEmpty, !services.requiresSignIn, services.onboarding == nil else { return }
    SwitchCost.measure("engine.hideLeaving") {
      var shown = Set(services.miniWindows.tabs.map(\.id))
      for entry in entries { shown.formUnion(entry.app.windowVisibleTabs.map(\.id)) }
      services.runtime.hideNow(ids.subtracting(shown))
    }
  }

  // MARK: Saved windows

  struct SavedWindow: Codable, Equatable {
    /// `AppState.windowID`: its layout is saved under it (`ShellLayoutStore`). Nil in a list saved before windows had
    /// ids (`prepareSavedWindows` gives them one).
    var id: UUID?
    /// `NSStringFromRect` of the window's frame out of full screen.
    var frame: String
    var workspaceID: UUID?
  }

  /// Another account's data opens in this process: the window states go (each holds the services, which hold this).
  func forgetAll() {
    entries = []
    active = nil
    lastClosed = nil
    closing = nil
    configureWindow = nil
  }

  /// Quitting: the windows open now are what the next launch reopens.
  func prepareForQuit() {
    // The engine closing the pages waiting for the tour as it shuts down isn't them going: they're kept as they are.
    services.extensionPagesAfterTour?.stopSaving()
    for entry in entries where !entry.app.isClosed {
      entry.app.endNamingHandoff(reopen: false)
      entry.controller?.flushPendingFrameSave()
    }
    saveWindows()
    quitting = true
  }

  /// The windows open now, the active one first (the next launch's first window: it shows the library's current
  /// workspace). The layouts of windows neither saved nor open go.
  func saveWindows() {
    guard !quitting, !restorePending, !restoring else { return }
    let ordered = entries.filter { $0.app === active } + entries.filter { $0.app !== active }
    let saved = ordered.compactMap { entry -> SavedWindow? in
      guard !entry.app.isClosed, let controller = entry.controller, controller.window != nil else { return nil }
      return SavedWindow(id: entry.app.windowID, frame: NSStringFromRect(controller.windowedFrame),
                         workspaceID: entry.app.currentWorkspace?.id)
    }
    guard !saved.isEmpty, let data = try? JSONEncoder().encode(saved) else { return }
    services.defaults.set(data, forKey: Self.savedWindowsKey)
    let kept = Set(saved.compactMap(\.id) + entries.map(\.app.windowID) + [lastClosed?.windowID].compactMap { $0 })
    WindowLayouts.prune(keeping: kept, in: services.defaults)
  }

  static func savedWindows(in defaults: UserDefaults) -> [SavedWindow] {
    guard let data = defaults.data(forKey: savedWindowsKey) else { return [] }
    return (try? JSONDecoder().decode([SavedWindow].self, from: data)) ?? []
  }

  /// At launch, before the first window's state is made: every saved window has an id (a list saved before windows had
  /// ids gets them, each with the one layout they all shared: `WindowLayouts.prepare`), and the first one's (the window
  /// active at quit) is returned for the first window. With no list yet, one holding just the first window's id is saved,
  /// with an empty frame and no workspace (the first window opens at `frameKey`'s frame on the library's current
  /// workspace anyway; the restore and the early frame read skip it), so a launch that ends without saving its windows
  /// keeps that window's layout.
  static func prepareSavedWindows(in defaults: UserDefaults) -> UUID {
    let saved = savedWindows(in: defaults)
    let ids = WindowLayouts.prepare(savedIDs: saved.map(\.id), in: defaults) { ids in
      var list = saved.isEmpty ? [SavedWindow(id: nil, frame: "", workspaceID: nil)] : saved
      for index in list.indices { list[index].id = ids[index] }
      if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: savedWindowsKey) }
    }
    return ids[0]
  }

  // MARK: Side effects

  /// The active window's; after the last window closed (a mini-window still open), the last one's.
  private var activeEffects: AppEffects {
    (active ?? entries.last?.app ?? lastClosed ?? detached).effects
  }

  /// The window that shows `tab` (its workspace, or the favorite open in it), else the active one.
  private func effects(for tab: BrowserTab?) -> AppEffects {
    guard let tab else { return activeEffects }
    if let shown = entries.first(where: { $0.app.activeFavorite === tab })?.app ?? tab.workspace.flatMap(window(showing:)) {
      return shown.effects
    }
    return activeEffects
  }

  private func effects(showing workspace: Workspace) -> AppEffects {
    window(showing: workspace)?.effects ?? activeEffects
  }

  /// The window whose toasts follow `item` (the one active when it started), else the active one.
  private func effects(showingDownload item: any DownloadItem) -> AppEffects { effects(showingDownloadID: item.id) }

  /// By the download's id: the window showing one of its toasts (in progress, flagged, complete), else the active one.
  func effects(showingDownloadID id: Int) -> AppEffects {
    let ids = ["download.\(id)", "download.\(id).danger", "download.\(id).done"]
    return entries.first { entry in entry.app.toasts.toasts.contains { ids.contains($0.id) } }?.app.effects ?? activeEffects
  }
}

extension BrowserWindows: ActionEffects {
  func present(toast: ActionToast) { activeEffects.present(toast: toast) }

  func registerUndo(title: String, menuName: String?, stack: Bool, scope: UndoScope, undo: @escaping @MainActor () -> Void,
                    cleanup: (@MainActor () -> Void)?) {
    activeEffects.registerUndo(title: title, menuName: menuName, stack: stack, scope: scope, undo: undo, cleanup: cleanup)
  }
  var undoChangeCount: Int? { activeEffects.undoChangeCount }
  func removeLastUndo() { activeEffects.removeLastUndo() }
  func forgetUndo(where matches: (UndoScope) -> Bool) { activeEffects.forgetUndo(where: matches) }

  func present(confirmation: ConfirmationRequest) { activeEffects.present(confirmation: confirmation) }
  func askBeforeLeaving(_ pages: [BrowserTab], _ action: LeaveAction, go: @escaping @MainActor () -> Void) {
    activeEffects.askBeforeLeaving(pages, action, go: go)
  }
  func dismissModal() { activeEffects.dismissModal() }
  /// The window that shows the page lets go of it (`AppEffects.unload`): a page menu's Free (unload) in a window that
  /// isn't the active one (its right-click doesn't make it key) acts there too. The window still displaying it comes
  /// first: a favorite its window has just closed (`closeFavoriteInOtherWindow`) is no window's favorite any more.
  func unload(_ tab: BrowserTab) {
    let displaying = entries.first { !$0.app.isClosed && $0.app.displayedPrimaryTab === tab }?.app
    (displaying?.effects ?? effects(for: tab)).unload(tab)
  }
  func closePopups(ofUnloaded tab: BrowserTab) { activeEffects.closePopups(ofUnloaded: tab) }
  func closePeekQuietly(of tab: BrowserTab, comesBack: Bool) { activeEffects.closePeekQuietly(of: tab, comesBack: comesBack) }
  func lastTitle(for url: URL) -> String? { activeEffects.lastTitle(for: url) }
  func showSidebarAfterUnload(in workspace: Workspace) {
    effects(showing: workspace).showSidebarAfterUnload(in: workspace)
  }
  /// The window other than the active one with `tab` open closes it; the action leaves its workspace on no page
  /// (`BrowserActions.unloadByHand`), and the unload that follows refreshes its panes.
  func closeFavoriteInOtherWindow(_ tab: BrowserTab) -> Workspace? {
    guard let app = entries.first(where: { $0.app !== active && !$0.app.isClosed && $0.app.activeFavorite === tab })?.app,
          let workspace = app.currentWorkspace else { return nil }
    app.activeFavorite = nil
    return workspace
  }
  func isFavoriteOpenInOtherWindow(_ tab: BrowserTab) -> Bool {
    entries.contains { $0.app !== active && !$0.app.isClosed && $0.app.activeFavorite === tab }
  }
  /// Undo of that close: the window other than the active one showing `workspace`, with no favorite open, opens `tab`
  /// again; its panes show it (and make its page) at once.
  func reopenFavoriteInOtherWindow(_ tab: BrowserTab, showing workspace: Workspace) -> Bool {
    guard let app = entries.first(where: {
      $0.app !== active && !$0.app.isClosed && $0.app.currentWorkspace === workspace && $0.app.activeFavorite == nil
    })?.app else { return false }
    app.activeFavorite = tab
    app.refreshDisplayedTabs(immediately: true)
    return true
  }
  /// Whether a window shows favorite `tab` open in a private workspace (Task Manager keeps it from agents, as Dew Agent
  /// is off on it there; `TabRuntime.dewAgentIsOff` sees only the active window's).
  func showsFavoriteInPrivateWorkspace(_ tab: BrowserTab) -> Bool {
    entries.contains { !$0.app.isClosed && $0.app.activeFavorite === tab && $0.app.currentWorkspace?.isPrivate == true }
  }
  func workspaceProfileDidChange(_ workspace: Workspace) {
    // Another window showing it closes a favorite of its old profile's set.
    validateWindows()
    effects(showing: workspace).workspaceProfileDidChange(workspace)
  }
  /// Pages whose own profile changed (`BrowserLibrary.onPageProfilesChange`): moved by the window showing their
  /// workspace (`AppEffects.pageProfilesDidChange`).
  func pageProfilesDidChange(_ tabs: [BrowserTab]) {
    var byWorkspace: [ObjectIdentifier: (Workspace, [BrowserTab])] = [:]
    for tab in tabs {
      guard let ws = tab.workspace else { continue }
      byWorkspace[ObjectIdentifier(ws), default: (ws, [])].1.append(tab)
    }
    for (ws, pages) in byWorkspace.values { effects(showing: ws).pageProfilesDidChange(pages) }
  }
  func deleteProfileData(_ profile: ProfileKind) { activeEffects.deleteProfileData(profile) }
  func offerLinkRuleMove(to workspace: Workspace) { activeEffects.offerLinkRuleMove(to: workspace) }
  func setSplitScreen(open: Bool) { (closing?.effects ?? activeEffects).setSplitScreen(open: open) }
  func showSideHome() { (closing?.effects ?? activeEffects).showSideHome() }
  var rightPanelShown: RightPanelShown? { (closing?.effects ?? activeEffects).rightPanelShown }
  var isRightPanelHoverPreview: Bool { (closing?.effects ?? activeEffects).isRightPanelHoverPreview }
  var isRightPanelModal: Bool { (closing?.effects ?? activeEffects).isRightPanelModal }
  func restoreRightPanel(_ shown: RightPanelShown) { (closing?.effects ?? activeEffects).restoreRightPanel(shown) }
  func updateExtensionSidePanelReturn(wantsSideOpen: Bool) { (closing?.effects ?? activeEffects).updateExtensionSidePanelReturn(wantsSideOpen: wantsSideOpen) }
  func didActivate(_ tab: BrowserTab) { effects(for: tab).didActivate(tab) }
  func willSwitchWorkspace(from: Workspace?, to: Workspace) { activeEffects.willSwitchWorkspace(from: from, to: to) }
  func didSwitchWorkspace(from: Workspace?, to: Workspace) { activeEffects.didSwitchWorkspace(from: from, to: to) }
  func showAllChats() { activeEffects.showAllChats() }
  func showChat(_ id: UUID) { activeEffects.showChat(id) }
  func openMiniWindows(for tabs: [BrowserTab], at point: CGPoint?) { activeEffects.openMiniWindows(for: tabs, at: point) }
  func openCommandBarForNewPage(inSide: Bool) { activeEffects.openCommandBarForNewPage(inSide: inSide) }
  /// The runtime is the app's, shared by every window: any window's effects reach it. Without this the protocol's
  /// default answers (nothing reopened), and a page moved out of an Agents thread's folder keeps that thread's
  /// sign-ins.
  func reopenInWorkspaceProfile(_ tabs: [BrowserTab]) -> Bool { activeEffects.reopenInWorkspaceProfile(tabs) }
  /// Undo of a browser window's close (`BrowserActions.registerWindowClosed`).
  func showWindow(on workspace: Workspace, frame: CGRect?) {
    if let shown = window(showing: workspace) { bringForward(shown) } else { openWindow(showing: workspace, frame: frame) }
  }

  /// Pages torn off into a window of their own (`BrowserActions.openInNewWindow`): a new window on their new workspace,
  /// at `frame` or cascaded. A page of theirs in a mini-window comes back into it, live.
  func openNewWindow(on workspace: Workspace, frame: CGRect?) {
    let app = openWindow(showing: workspace, frame: frame ?? cascadedFrame())
    if let index = entries.firstIndex(where: { $0.app === app }) { entries[index].tornOffFor = workspace.id }
    for tab in workspace.tabs where services.miniWindows.isOpen(tab) { app.effects.returnFromMiniWindow(tab) }
  }

  /// Undo of `openNewWindow(on:frame:)`: the window it opened for `workspace`, found by itself rather than by what it
  /// shows (the Undo's pages going back to a workspace no window showed switch it there), goes as Dew's own close does
  /// (no question, no Undo step), unless it's the last one. That window closed since (by hand, its own Undo bringing the
  /// workspace back in another): the one showing the workspace.
  func closeNewWindow(openedFor workspace: Workspace) {
    let opened = entries.first { $0.tornOffFor == workspace.id && !$0.app.isClosed }?.app
    guard let app = opened ?? window(showing: workspace), !app.isClosed,
          entries.filter({ !$0.app.isClosed }).count > 1 else { return }
    controller(of: app)?.window?.close()
  }

  /// Where a window torn off at `point` (screen) goes: the size of the window the page came from, placed as a
  /// mini-window let go there is (`WindowPlacement.droppedFrame`).
  func tearOffFrame(at point: CGPoint, from source: AppState) -> NSRect? {
    guard let size = controller(of: source).map(\.windowedFrame.size), size.width > 0,
          let screen = MiniWindowRegistry.screen(at: point) else { return nil }
    return WindowPlacement.droppedFrame(size: size, at: point, in: screen.visibleFrame)
  }

  /// The browser window other than `source` that's in front at `point` (screen), passing over the drag's own `panel`.
  /// Nil over `source`, another app's window, a mini-window, or the desktop.
  func otherBrowserWindow(at point: CGPoint, from source: AppState, passing panel: NSWindow?) -> AppState? {
    guard entries.contains(where: { $0.app !== source && !$0.app.isClosed }) else { return nil }
    var below = 0
    for _ in 0..<3 {
      let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: below)
      guard number > 0 else { return nil }
      if let panel, number == panel.windowNumber { below = number; continue }
      guard let app = entries.first(where: { $0.controller?.window?.windowNumber == number })?.app else { return nil }
      return app === source || app.isClosed ? nil : app
    }
    return nil
  }
}

extension BrowserWindows: TabRuntimeHost {
  func presentPopup(_ popup: any BrowserHandle, for source: BrowserTab) { effects(for: source).presentPopup(popup, for: source) }

  /// An extension's popup window takes the person's attention, as in Chrome, where the toolbar popup closes once another
  /// window has the focus: left open, it covered the card it opened (Checker Plus's compose window).
  func extensionWindowDidOpen() { services.extensions?.extensionWindowDidOpen() }

  /// Chromium takes a page for the current one again by itself, and tells the extension nothing: a password manager kept
  /// the empty list it made for its own window. Not while another of these windows is over the page in use: that one is
  /// in use, and stays current.
  func extensionWindowDidClose() {
    guard !quitting, let page = pageInFocusedMiniWindow() ?? pageInFocusedWindow(),
          !services.runtime.hasExtensionWindow(over: page) else { return }
    active?.activateFocusedPage()
  }

  func peekWentFullScreen(_ popup: any BrowserHandle) {
    guard let source = services.runtime.popupSource(of: popup) else { return }
    effects(for: source).peekWentFullScreen(popup, from: source)
  }

  /// The window showing `tab` (its open favorite, or its workspace) brings back the Peek waiting with it
  /// (`AppState.reconcileParkedPeek`), and the page is the one extensions act on, as the pane's shortcut makes it.
  func paneTookKeyboard(_ tab: BrowserTab) {
    var app = entries.first { $0.app.activeFavorite === tab }?.app ?? tab.workspace.flatMap(window(showing:))
    // An agent's page shown by a row pointing at it: no window shows its own workspace, so the one the page is in.
    if app == nil, tab.workspace?.isAgents == true, let window = services.runtime.browser(for: tab)?.view.window {
      app = entries.first { $0.controller?.window === window }?.app
    }
    app?.reconcileParkedPeek()
    app?.activateFocusedPage()
  }

  func popupDidClose(_ popup: any BrowserHandle) {
    if entries.isEmpty { activeEffects.popupDidClose(popup) }
    for entry in entries { entry.app.effects.popupDidClose(popup) }
  }

  func presentPictureInPictureWindow(_ browser: any BrowserHandle, for source: BrowserTab?) {
    activeEffects.presentPictureInPictureWindow(browser, for: source)
  }

  func confirmSubpage(from source: BrowserTab, decide: @escaping @MainActor (Bool) -> Void) -> Bool {
    effects(for: source).confirmSubpage(from: source, decide: decide)
  }

  /// The key mini-window's pop-up on top (whichever window it came from), else the active window's.
  func popupInFront() -> (any BrowserHandle)? {
    let keyMini = entries.first { $0.app.miniWindowTabID != nil }?.app.effects
    return (keyMini ?? activeEffects).popupInFront()
  }

  /// An extension's popup window shown for `source` now: off every window's lists, onto the one showing `source`.
  func movePopup(_ popup: any BrowserHandle, to source: BrowserTab) {
    let target = effects(for: source)
    guard !target.popupIsOnTop(popup, for: source) else { return }
    let questions = entries.isEmpty ? activeEffects.withdrawPopup(popup) : entries.flatMap { $0.app.effects.withdrawPopup(popup) }
    target.movePopup(popup, to: source, carrying: questions)
  }

  func refreshWindow(showing tab: BrowserTab) {
    DesktopFollow.trace("page \(tab.id) asked to be shown: in its window, left where it is")
    for entry in entries where entry.app !== active && !entry.app.isClosed && entry.app.currentWorkspace === tab.workspace {
      entry.app.refreshDisplayedTabs(immediately: true)
    }
  }

  func bringMiniWindowForward(of tab: BrowserTab) {
    if entries.isEmpty { activeEffects.bringMiniWindowForward(of: tab) }
    for entry in entries { entry.app.effects.bringMiniWindowForward(of: tab) }
  }

  /// An extension's New Page in front (`TabRuntimeHost.extensionShowedNewPage`): its search opens, on the next turn, in the
  /// active window's focused pane, with nothing else up and no tour card in the way.
  func extensionShowedNewPage(_ tab: BrowserTab) {
    DispatchQueue.main.async { [weak self, weak tab] in
      guard let app = self?.active, let tab, tab.isNewPage, app.focusedTab === tab, app.effects.focusedMiniWindowTabID == nil,
            let env = app.commandSystem?.env else { return }
      env.dropEmbeddedNewPageSearchIfNotItsPages()
      if env.newPageSearchComesBackByItself() { env.openEmbeddedNewPageSearch(inSide: tab.displayInSideView) }
    }
  }

  /// Back to tab on a floating video, or another request to bring its page forward while it floats
  /// (`TabRuntimeHost.bringPageForward`): the window showing `tab` (already switched to it)
  /// comes forward with Dew, as a click in it would bring it: out of the Dock if it was minimized. A page in a mini-window
  /// brings that forward. Not while Dew keeps itself from activating (dev instances, background runs, `dew` commands). On
  /// another desktop, the person is taken there (`DesktopFollow`).
  func bringPageForward(_ tab: BrowserTab) {
    guard !AppActivation.suppressed else { return }
    let minis = services.miniWindows
    if minis.isOpen(tab) {
      // Once (`bringMiniWindowForward(of:)` asks it of every window's effects, each call ending the one before).
      minis.bringForward(tabID: tab.id)
      if let window = minis.window(for: tab.id) { services.autoPictureInPicture?.cameBackByBackToTab(in: window) }
      return
    }
    let shown = entries.first(where: { $0.app.activeFavorite === tab })?.app ?? tab.workspace.flatMap(window(showing:))
    guard let owner = shown ?? active, let window = owner.window else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    // On another desktop: the person is taken there (`DesktopFollow`); the click on the float has made Dew active, so
    // ordering it front alone left it key there, unseen.
    if window.isVisible, !window.isOnActiveSpace, !window.styleMask.contains(.fullScreen), !TestLaunch.keepsOwnDesktop {
      // Not again when its own bring-forward already went there (`DesktopFollow.follows`, as the switch to the page can).
      if !DesktopFollow.isGoing(to: window) { DesktopFollow.go(to: window, engine: owner.engine) }
    } else {
      window.makeKeyAndOrderFront(nil)
      // In front, not `isActive`, and past the app in front. After a notification's click Dew isn't active (macOS leaves
      // the click to the site); back to tab on a float that is a non-activating panel finds Dew "active" with another app
      // still in front, and its click doesn't make Dew active. A plain `activate()` waits for the app in front to yield,
      // which it never does, and macOS 26 refused it for the float (as `MiniWindows.requestActivation` found for links).
      if !MiniWindowRegistry.inFront { AppActivation.activate(ignoringOtherApps: true) }
    }
    services.autoPictureInPicture?.cameBackByBackToTab(in: window)
  }

  /// The key mini-window's popup (whichever window it came from), else the active window's.
  func pageWithPopupShown() -> BrowserTab? {
    let keyMini = entries.first { $0.app.miniWindowTabID != nil }?.app.effects
    return (keyMini ?? activeEffects).pageWithPopupShown()
  }

  func pageInFocusedMiniWindow() -> BrowserTab? { activeEffects.pageInFocusedMiniWindow() }
  func pageInFocusedWindow() -> BrowserTab? { activeEffects.pageInFocusedWindow() }

  func present(jsDialog: any JSDialogRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) -> Bool {
    effects(for: tab).present(jsDialog: jsDialog, for: tab, asking: browser)
  }
  /// The person acted in the active window: its question shows there (or over the one page that asked).
  func ask(leaving question: LeaveQuestion) { activeEffects.ask(leaving: question) }
  func leavesWithoutAsking(_ tab: BrowserTab) -> Bool { activeEffects.leavesWithoutAsking(tab) }
  var isEnding: Bool { activeEffects.isEnding }
  func present(permission: any PermissionRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
    effects(for: tab).present(permission: permission, for: tab, asking: browser)
  }
  func present(mediaCapture: any MediaCaptureRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
    effects(for: tab).present(mediaCapture: mediaCapture, for: tab, asking: browser)
  }
  func present(httpAuth: any HTTPAuthRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
    effects(for: tab).present(httpAuth: httpAuth, for: tab, asking: browser)
  }
  func present(clientCertificate: ClientCertificateQuestion, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
    effects(for: tab).present(clientCertificate: clientCertificate, for: tab, asking: browser)
  }
  func present(fileChooser: any FileChooserRequest, for tab: BrowserTab?) { effects(for: tab).present(fileChooser: fileChooser, for: tab) }
  func present(deviceChooser: any DeviceChooserRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
    effects(for: tab).present(deviceChooser: deviceChooser, for: tab, asking: browser)
  }
  func present(fileAccess: any FileAccessQuestion, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
    effects(for: tab).present(fileAccess: fileAccess, for: tab, asking: browser)
  }
  func present(passkey: any PasskeyRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
    effects(for: tab).present(passkey: passkey, for: tab, asking: browser)
  }
  func present(externalProtocol: any ExternalProtocolRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) {
    effects(for: tab).present(externalProtocol: externalProtocol, for: tab, asking: browser)
  }

  func handleKeyEvent(_ event: NSEvent, from tab: BrowserTab?, isPreDispatch: Bool) -> Bool {
    effects(for: tab).handleKeyEvent(event, from: tab, isPreDispatch: isPreDispatch)
  }

  func chooseDownloadFolder(for suggestedFilename: String, completion: @escaping @MainActor (URL?) -> Void) {
    activeEffects.chooseDownloadFolder(for: suggestedFilename, completion: completion)
  }

  func downloadStarted(_ item: any DownloadItem) { activeEffects.downloadStarted(item) }
  func downloadUpdated(_ item: any DownloadItem) { effects(showingDownload: item).downloadUpdated(item) }
  func confirmChoosingCertificate(interrupting interruption: ClientCertificateInterruption, isAnother: Bool, for tab: BrowserTab?,
                                  asking browser: any BrowserHandle, goOn: @escaping @MainActor @Sendable () -> Void) {
    effects(for: tab).confirmChoosingCertificate(interrupting: interruption, isAnother: isAnother, for: tab, asking: browser, goOn: goOn)
  }
  func downloadsStoppedByCertificate(_ count: Int, for tab: BrowserTab?) { effects(for: tab).downloadsStoppedByCertificate(count, for: tab) }
  func linkHovered(_ url: URL?, in tab: BrowserTab?) { effects(for: tab).linkHovered(url, in: tab) }
  func externalLinkDidRedirect(_ tab: BrowserTab) { activeEffects.externalLinkDidRedirect(tab) }
  func miniWindowPageDidNavigate(_ tab: BrowserTab, clicked: URL) { activeEffects.miniWindowPageDidNavigate(tab, clicked: clicked) }
  /// From whichever window's questions (or its mini-window's) they're in now.
  func pageQuestionsEnded(of tab: BrowserTab) {
    if entries.isEmpty { activeEffects.pageQuestionsEnded(of: tab) }
    for entry in entries { entry.app.effects.pageQuestionsEnded(of: tab) }
  }
  func flushDisplayedTabsImmediately() {
    guard let app = active else { return }
    app.refreshDisplayedTabs(immediately: true)
    app.flushShellUpdates?()
    app.window?.contentView?.layoutSubtreeIfNeeded()
  }
  /// The window `goToTab` took `source` to (it may not be the active one yet) shows its pages at once; the Peek comes back
  /// there once `source` shows (`AppState.reopenPeek`).
  func reopenPeek(over source: BrowserTab, _ reopen: @escaping @MainActor () -> Void) {
    guard let app = entries.first(where: { $0.app.activeFavorite === source })?.app ?? source.workspace.flatMap(window(showing:)) ?? active
    else { return }
    app.refreshDisplayedTabs(immediately: true)
    app.flushShellUpdates?()
    app.window?.contentView?.layoutSubtreeIfNeeded()
    app.reopenPeek(over: source, reopen)
  }
}
