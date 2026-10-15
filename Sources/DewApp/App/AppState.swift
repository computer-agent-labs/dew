import AppKit
import Observation
import DewCore
import SwiftUI

/// The app's dependency container and top-level UI state (no singletons: built once by `AppDelegate` with
/// the engine it is given and passed down through the SwiftUI environment).
@MainActor
@Observable
final class AppState {
  // Services
  @ObservationIgnored let engine: any BrowserEngine
  @ObservationIgnored let database: AppDatabase
  @ObservationIgnored let session: SessionStore
  @ObservationIgnored let history: HistoryStore
  @ObservationIgnored let scheduler: ClockScheduler
  @ObservationIgnored let defaults: UserDefaults
  let library: BrowserLibrary
  let preferences: Preferences
  /// Third-party cookies, default site permissions and "Never" notifications, given to the engine.
  let enginePreferences: EnginePreferences
  /// Which pages drop the notifications they create ("Notifications — From webpages").
  @ObservationIgnored let notificationMuting = WebNotificationMuting()
  let actions: BrowserActions
  @ObservationIgnored let runtime: TabRuntime
  let palette: Palette
  let layout: LayoutState
  let focus: AppFocusState
  let rightPanel: RightPanelState
  let toasts: ToastCenter
  let undoStack: UndoStack
  let modals: ModalPresenter
  let downloads: DownloadsModel
  let sidebar: SidebarUIState
  @ObservationIgnored private(set) var effects: AppEffects!
  @ObservationIgnored private(set) var dragController: DragController!
  @ObservationIgnored private(set) var edgeReveal: EdgeRevealController!
  @ObservationIgnored private(set) var commandHold: CommandHoldMonitor!
  @ObservationIgnored let keyHandlerBox = KeyHandlerBox()
  /// In-memory history for the command bar (loaded at `start()`, updated per visit).
  @ObservationIgnored let historyIndex = HistoryIndex()
  /// Command registry, keyboard pipeline, Lazy Search and command modals (installed by `AppDelegate`).
  @ObservationIgnored var commandSystem: CommandSystem?
  /// Extensions UX (command-bar track's `ExtensionsSystem`); the shell hosts its views.
  @ObservationIgnored var extensions: ExtensionsSystem?
  /// Built-in password manager (command-bar track's `PasswordsSystem`): suggestions over pages, title-bar key button.
  @ObservationIgnored var passwords: PasswordsSystem?
  /// Dew's backend: account, cloud sync, Dew Agent (installed by `AppDelegate.installBackend`).
  @ObservationIgnored var backend: DewBackend?
  /// Automatic updates (published builds only; installed by `AppDelegate.startUpdates`).
  @ObservationIgnored var updater: AppUpdater?
  /// The downloaded update waiting for a restart ("0.0.4"): the Update ready card under the pages (`UpdateReadyCard`).
  var readyUpdateVersion: String?
  /// First-launch onboarding shown over the browser UI (nil once finished / skipped).
  var onboarding: OnboardingSystem?
  /// The account gate: signed out → SignInView, signed in → onboarding/browser.
  /// Automation explicitly opts out; account E2E turns this on for the welcome-window tests.
  var enforcesAccountGate = !AppDelegate.isAutomatedRun
  var requiresSignIn: Bool { enforcesAccountGate && backend?.account.isSignedIn != true }
  @ObservationIgnored private var lastActiveTabID: UUID?
  /// Web area focus requested by `setKeyboardFocus` that the engine hasn't delivered yet (see `focusedArea`).
  @ObservationIgnored var pendingKeyboardFocus: (area: FocusArea, until: Date)?
  @ObservationIgnored private var lastWorkspaceID: UUID?
  @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?

  // Window state
  var isFullScreen = false
  /// Page presented in HTML fullscreen over the whole window (see `HTMLFullscreen.swift`).
  var htmlFullscreenTab: BrowserTab?
  /// The window entered macOS full screen for the HTML fullscreen (and leaves it afterwards).
  @ObservationIgnored var htmlFullscreenOwnsWindowFullScreen = false
  var isKeyWindow = true
  /// Snapshots and tests: a fixed picture under the Liquid Glass frame instead of the real desktop (`StandInDesktopView`).
  var showsStandInDesktop = false
  /// Snapshots and tests: the main window's frame solid on macOS 26 too, as in full screen (and on macOS 15, where focus
  /// mode and the mini-windows use the old material instead of glass, which this doesn't imitate).
  var forcesSolidFrame = false
  var windowWidth: CGFloat = 1200

  /// Debounced (0.1 s) pages shown in the main / side panes (absorbs rapid j/k switching).
  private(set) var displayedPrimaryTab: BrowserTab?
  private(set) var displayedSecondaryTab: BrowserTab?
  @ObservationIgnored private var displayDebounce: Task<Void, Never>?
  @ObservationIgnored private var focusTask: Task<Void, Never>?
  /// Page the last `focusDisplayedPage` pass was for: a pass for the same page (not a switch) leaves the keyboard focus
  /// in an extension popup.
  @ObservationIgnored private var focusPassTabID: UUID?

  /// Hook for the command bar (command-bar track): open "Lazy Search", optionally editing a tab's URL.
  @ObservationIgnored var openCommandBar: (@MainActor (_ request: CommandBarRequest) -> Void)?

  init(engine: any BrowserEngine, userDataDirectory: URL, defaults: UserDefaults = .standard) throws {
    self.engine = engine
    self.defaults = defaults
    let dbURL = userDataDirectory.appendingPathComponent("Dew.sqlite")
    database = try AppDatabase.open(at: dbURL)
    let library = try SessionStore.loadLibrary(from: database)
    self.library = library
    session = SessionStore(database: database, library: library)
    history = HistoryStore(database: database)
    scheduler = ClockScheduler()
    preferences = Preferences(defaults: defaults)
    AnimationPolicy.app = AnimationPolicy(enabled: preferences.enableAnimations)
    enginePreferences = EnginePreferences(engine: engine, preferences: preferences) { [library] in library.defaultPagePreference }
    actions = BrowserActions(library: library, preferences: preferences)
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: preferences, history: history)
    palette = Palette(setting: preferences.colorScheme, systemIsDark: NSApp.effectiveAppearance.isDark)
    layout = LayoutState(defaults: defaults, autoHideTopBar: preferences.enableAutoHideTopBar)
    focus = AppFocusState(layout: layout, scheduler: scheduler)
    rightPanel = RightPanelState(defaults: defaults, scheduler: scheduler)
    toasts = ToastCenter(scheduler: scheduler)
    undoStack = UndoStack()
    modals = ModalPresenter()
    downloads = DownloadsModel()
    sidebar = SidebarUIState()

    rightPanel.windowWidthProvider = { [weak self] in self?.windowWidth }
    effects = AppEffects(app: self)
    dragController = DragController(app: self)
    edgeReveal = EdgeRevealController(app: self)
    commandHold = CommandHoldMonitor(app: self)
    actions.effects = effects
    runtime.host = effects
    runtime.onVisitRecorded = { [weak self] result, tabID in self?.historyIndex.noteVisit(result, tabID: tabID) }
    // Page icons outlive the session: the next launch shows them before the pages load (`FaviconLoader`).
    FaviconLoader.shared.useDiskCache(at: userDataDirectory.appendingPathComponent("Favicons", isDirectory: true))
    runtime.onFavicon = { [weak runtime = self.runtime] tab, url, image in
      guard runtime?.isPrivate(tab) == false else { return }   // its row uses `liveState.faviconImage`; nothing kept
      FaviconLoader.shared.store(image, for: url)
    }
    engine.setUserScripts(PageScripts.all)
    // Observe the app, not a Magic-tinted window: its appearance must not feed back into the system input.
    appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
      Task { @MainActor [weak self] in
        self?.palette.updateSystemAppearance(NSApp.effectiveAppearance)
      }
    }
  }

  /// First launch: seed a workspace; then restore the active pages and start autosave.
  func start() {
    // Before the first pages load: the engine keeps the values and gives them to every profile once it's ready.
    enginePreferences.applyAll()
    let ws = actions.ensureWorkspaceExists()
    actions.ensureSharedWithMe()
    if ws.tabs.isEmpty && library.workspaces.count == 1 && session.readAppState(AppStateKey.didSeedDefaultWorkspace) == nil {
      session.writeAppState(AppStateKey.didSeedDefaultWorkspace, "1")
    }
    session.startAutosave()
    refreshDisplayedTabs(immediately: true)
    startSuspensionTimer()
    Task { @MainActor [weak self] in
      guard let self else { return }
      await self.historyIndex.load(from: self.history)
      self.commandSystem?.prewarmLazySearch()
    }
  }

  func shutdown() {
    // (Live sync's state goes with it.)
    session.flushSynchronously()
  }

  var currentWorkspace: Workspace? { library.currentWorkspace }

  /// Page shown in the focused pane (top bar title, shortcuts).
  var focusedTab: BrowserTab? {
    guard let ws = currentWorkspace else { return nil }
    if ws.liveState.focusedOn == .secondary, rightPanel.showing, !rightPanel.showHover, let s = ws.secondaryTab { return s }
    return mainPaneTab
  }

  /// The page of the main pane: the open applet, else the current workspace's main page.
  var mainPaneTab: BrowserTab? {
    if let applet = library.activeApplet, applet.appletScope != nil, applet.appletScope == currentWorkspace?.appletScope { return applet }
    return currentWorkspace?.primaryTab
  }

  /// The split screen shows the workspace's side page. Not in drag "hover mode" (the panel opened as a drop target
  /// while a main page is dragged): the side content is kept at opacity 0 there, so the side page is neither
  /// displayed nor made visible to the engine for the length of a drag.
  var splitScreenShowsSideTab: Bool {
    rightPanel.showing && !rightPanel.showHover && rightPanel.sideViewType == .sideWebView && currentWorkspace?.secondaryTab != nil
  }

  // MARK: Displayed tabs (debounced) + engine visibility

  func refreshDisplayedTabs(immediately: Bool = false) {
    noteActiveTabChange()
    displayDebounce?.cancel()
    let apply: @MainActor () -> Void = { [weak self] in
      guard let self else { return }
      let ws = self.currentWorkspace
      // Observation notifies on every write: re-writing the same tabs re-rendered the panes on every refresh
      // (e.g. twice per sidebar drag, when the split-screen drop target opens and closes).
      let primary = self.mainPaneTab, secondary = self.splitScreenShowsSideTab ? ws?.secondaryTab : nil
      if self.displayedPrimaryTab !== primary { self.displayedPrimaryTab = primary }
      if self.displayedSecondaryTab !== secondary { self.displayedSecondaryTab = secondary }
      self.syncEngineVisibility()
    }
    if immediately {
      apply()
      return
    }
    displayDebounce = Task { @MainActor in
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      apply()
    }
  }

  /// Tab-change notifications follow the model at once (not the 100 ms display debounce): a key pressed right after
  /// switching (e.g. "i" → Insert mode) must not be undone by a late "active tab changed".
  func noteActiveTabChange() {
    guard focusedTab?.id != lastActiveTabID else { return }
    lastActiveTabID = focusedTab?.id
    commandSystem?.env.activeTabDidChange()
    extensions?.activeTabDidChange()
  }

  func syncEngineVisibility() {
    guard !requiresSignIn, onboarding == nil else {
      runtime.setVisibleTabs([])
      focusTask?.cancel()
      return
    }
    var visible: [BrowserTab] = []
    if let fullscreen = htmlFullscreenTab {
      visible.append(fullscreen)
    } else {
      if let p = displayedPrimaryTab, p.liveState.miniWindowID == nil { visible.append(p) }
      if let s = displayedSecondaryTab, s.liveState.miniWindowID == nil { visible.append(s) }
    }
    visible += effects.miniWindowTabs
    for tab in visible { runtime.ensureBrowser(for: tab) }
    runtime.setVisibleTabs(visible)
    if let focused = focusedTab, runtime.browser(for: focused) != nil { runtime.activate(focused) }
    if currentWorkspace?.id != lastWorkspaceID {
      let first = lastWorkspaceID == nil
      lastWorkspaceID = currentWorkspace?.id
      if !first { extensions?.workspaceDidChange() }
    }
    updatePalette()
    updateMouseShield()
    focusDisplayedPage()
  }

  /// A command modal closed: give the page its keyboard focus back.
  func refocusDisplayedPage() { focusDisplayedPage() }

  /// Any modal (UI-track prompt/popup or command-bar modal) is up in the main window.
  var isAnyModalShowing: Bool {
    if modals.current != nil { return true }
    guard let commandModals = commandSystem?.env.modals else { return false }
    return commandModals.modal != nil && !commandModals.showingInMiniWindow
  }

  /// After a switch the page becomes first responder (50 ms, cancellable) unless the user is typing in our chrome
  /// (rename field, command bar) or a modal is up (old InternalWebView behaviour). A refresh that isn't a page switch
  /// also leaves the focus in an extension popup.
  ///
  /// The docked extension popup: opening it shows the right panel, which refreshes the displayed tabs (100 ms debounce)
  /// and ended here ~150 ms after the popup had taken the keyboard focus — the page took it back, and typing into the
  /// popup's field (a password manager's search) ran Dew single-key shortcuts on the page instead. Switching pages
  /// with the popup still docked focuses the new page, as before.
  private func focusDisplayedPage() {
    focusTask?.cancel()
    focusTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
      guard let self, !self.requiresSignIn, self.onboarding == nil, !self.isAnyModalShowing, let tab = self.focusedTab, !tab.isNewPage,
            let window = NSApp.mainWindow, window.isKeyWindow else { return }
      if window.firstResponder is NSTextView { return }
      let switched = self.focusPassTabID != tab.id
      self.focusPassTabID = tab.id
      if !switched, let responder = window.firstResponder, self.extensions?.popupBrowser(containing: responder) != nil { return }
      self.runtime.browser(for: tab)?.focusContent()
    }
  }

  /// The displayed page's inputs to the Magic palette (nil on a New Page). RootView re-applies the palette whenever this
  /// changes: the page-top colour is sampled after the page shows, so it usually arrives after the tab switch.
  var displayedPageColors: PageColors? {
    // The focused pane's page (old: `focusedOn == .secondary ? secondaryTab : primaryTab`).
    let focusedSide = currentWorkspace?.liveState.focusedOn == .secondary ? displayedSecondaryTab : nil
    guard let tab = focusedSide ?? displayedPrimaryTab ?? focusedTab, !tab.isNewPage else { return nil }
    let live = tab.liveState
    return PageColors(sampledTop: live.pageTopColor, themeColor: live.themeColor, background: live.pageBackgroundColor,
                      faviconAccent: live.faviconAccentColor, accentOverride: live.accentOverride)
  }

  func updatePalette() {
    enginePreferences.applyColorScheme()
    palette.setting = preferences.colorScheme
    palette.includeFaviconColor = paletteIncludesFaviconColor
    // Only on a change: every sidebar row reads it, and this runs at every page switch.
    if palette.glassFrame != frameIsGlass { palette.glassFrame = frameIsGlass }
    if palette.incognito != showsIncognito { palette.incognito = showsIncognito }
    palette.apply(page: displayedPageColors)
  }

  /// The window is in an incognito workspace: its chrome takes the Ink glass look (`Palette.incognito`) until another
  /// workspace is current.
  var showsIncognito: Bool { currentWorkspace?.isPrivate == true }

  /// The window's frame is Liquid Glass wherever the OS has it (macOS 26+; 2026-10-01: no setting). Not in full
  /// screen, where the glass would only show the black behind a full-screen window.
  var frameIsGlass: Bool {
    LiquidGlass.isAvailable && !isFullScreen && !forcesSolidFrame
  }

  /// In Magic + focus mode with the sidebar and top bar hidden, a monochrome
  /// accent (typically the favicon's) still tints the chrome — the focus-mode frame glass.
  var paletteIncludesFaviconColor: Bool {
    preferences.colorScheme == .magic && focus.focusMode && !layout.showLeftPanel && !layout.currentShowTopBar
      && !focus.focusModeLeftPanelAnimating
  }

  /// Side effects of a bool preference changed through `setBoolPreference` (Preferences rows, commands, alerts).
  func preferenceDidChange(_ key: AppPreference) {
    switch key {
    case .enableAutoHideTopbar:
      layout.autoHideTopBar = preferences.enableAutoHideTopBar
    case .allowThirdPartyCookies:
      enginePreferences.applyThirdPartyCookies()
    case .orderedLockedTabList:
      // "Organize my locked pages": every workspace is re-ordered, locked pages first.
      if preferences.orderedLockedTabList { actions.orderLockedTabsFirst() }
    case .enableAnimations:
      AnimationPolicy.app = AnimationPolicy(enabled: preferences.enableAnimations)
    case .showLinksOnHover, .enableAutomaticPageSuspension, .reduceHints,
         .showUrlInTitleBar, .prefer60FPS, .enableNudges, .onlyColorLoadedTabIcons, .glassBackground:
      break
    }
  }

  // MARK: Web notifications ("Current workspace only" / "Never")

  /// Tells the open pages whether to drop the notifications they create (only the ones whose state changes).
  func updateNotificationMuting() {
    let current = library.currentWorkspace
    let pages = library.workspacesArray.flatMap { workspace in
      workspace.tabs.filter { $0.liveState.hasBrowser }.map {
        WebNotificationMuting.Page(tabID: $0.id, inCurrentWorkspace: workspace === current)
      }
    } + library.allApplets.filter { $0.liveState.hasBrowser }.map {
      // The shared applets belong to every workspace on the shared profile (never muted as "another workspace's"); a
      // workspace's own applets belong to it.
      WebNotificationMuting.Page(tabID: $0.id, inCurrentWorkspace: $0.appletScope == .shared || $0.appletScope == current?.appletScope)
    }
    for update in notificationMuting.updates(for: pages, setting: preferences.notificationSetting) {
      guard let tab = library.tab(withID: update.tabID), let browser = runtime.browser(for: tab) else { continue }
      Task { @MainActor in _ = try? await browser.evaluateJavaScript(WebNotificationFilter.muteScript(update.muted)) }
    }
  }

  /// A page's notification was dropped: with "Current workspace only" its workspace gets the badge.
  func notificationBlocked(tabID: UUID) {
    guard preferences.notificationSetting == .currentWorkspace, let workspace = library.tab(withID: tabID)?.workspace,
          workspace !== library.currentWorkspace else { return }
    workspace.showBadge = true
  }

  private func startSuspensionTimer() {
    Task { @MainActor [weak self] in
      while true {
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
        self?.runtime.runSuspensionPass()
      }
    }
  }

  // MARK: Undo (⌘Z / z)

  func undo() {
    if let title = undoStack.undo() {
      toasts.dismiss(id: "undo.\(title)")
    }
  }

  // MARK: Convenience used by views

  func open(_ url: URL, in tab: BrowserTab) { runtime.navigate(tab, to: url) }
}

struct CommandBarRequest: Sendable, Equatable {
  enum Mode: Sendable, Equatable { case newPage(inSide: Bool), editURL(tabID: UUID), search }
  var mode: Mode
}

/// Sidebar-only UI state (hover, rename, drags) that isn't part of the model.
@MainActor
@Observable
final class SidebarUIState {
  /// The sidebar's frame (window top-left coordinates), registered by the sidebar view; past the window's left edge
  /// while the sidebar is hidden, nil while it isn't shown at all (HTML fullscreen).
  @ObservationIgnored var frameInWindow: CGRect?
  var renamingTabID: UUID?
  var hoveringCleanUp = false
  var tabDrag: TabDragSession?
  var workspaceDrag: WorkspaceDragSession?
  /// An applet tile being dragged to another place (2026-10-01).
  var appletDrag: AppletDragSession?
  /// Holding ⌘ for 0.8 s shows workspace number badges.
  var showWorkspaceNumbers = false
  /// Workspace switched while the sidebar is hidden → the switcher HUD flashes.
  var flashWorkspaceSwitcher = false
  @ObservationIgnored var flashTask: Task<Void, Never>?
  /// Live width while the resize divider is dragged (nil otherwise).
  var liveResizeWidth: CGFloat?
  var isDragging: Bool { tabDrag != nil || workspaceDrag != nil || appletDrag != nil }
  /// Frames (window top-left coordinates) of non-list drop targets, registered by their views.
  @ObservationIgnored var dropFrames = SidebarDropFrames()
  /// The page row under the pointer (`TabListController.reconcileHover` writes it; rows read their page's live state).
  @ObservationIgnored let hover = SidebarHoverTracker()
}

/// O(k) registry of the few non-row drop targets (workspace tiles, "+", split-screen target).
struct SidebarDropFrames {
  /// Tile frames as laid out (a scrolled-out tile keeps a frame inside the window).
  var workspaces: [UUID: CGRect] = [:]
  /// Tiles in the scrolling column (the others are pinned below it).
  var scrollingWorkspaceIDs: Set<UUID> = []
  /// Visible part of the scrolling workspace column.
  var workspaceListViewport: CGRect?
  var newWorkspaceButton: CGRect?
  var splitScreen: CGRect?
  /// The applets section (current workspace's column).
  var applets: CGRect?

  /// The part of a tile that is on screen (nil when scrolled out of the column).
  func visibleWorkspaceFrame(_ id: UUID) -> CGRect? {
    guard let frame = workspaces[id] else { return nil }
    guard scrollingWorkspaceIDs.contains(id), let viewport = workspaceListViewport else { return frame }
    let visible = frame.intersection(viewport)
    return visible.isNull || visible.isEmpty ? nil : visible
  }

  /// The part of the "+" button that is on screen: it scrolls with the tiles, and scrolled out of the column it keeps a
  /// frame under the pinned special tiles (a page dropped on one of those created a new workspace instead).
  var visibleNewWorkspaceButton: CGRect? {
    guard let frame = newWorkspaceButton else { return nil }
    guard let viewport = workspaceListViewport else { return frame }
    let visible = frame.intersection(viewport)
    return visible.isNull || visible.isEmpty ? nil : visible
  }

  /// Tiles under `point`, only where they are visible.
  func workspace(at point: CGPoint) -> (id: UUID, frame: CGRect)? {
    for id in workspaces.keys {
      if let f = visibleWorkspaceFrame(id), f.contains(point), let full = workspaces[id] { return (id, full) }
    }
    return nil
  }
}

/// Scripts injected into every page (typing detection feeds `isEditableFocused` through the engine).
enum PageScripts {
  static let all: [UserScript] = [WebNotificationFilter.userScript]
}

extension NSAppearance {
  var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}
