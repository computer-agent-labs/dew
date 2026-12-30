import AppKit
import DewCore

/// The app's window root (RootView.swift's, in AppKit and Core Animation; docs/app-ui.md): the frame, the page
/// cards, and the state plumbing RootView's modifiers did (the palette's inputs, the panes' pages, the window's title and
/// appearance). Laid out from `ShellGeometry`, as RootView is.
///
/// Built so far: the frame, the cards' shadow, the page cards with their bands, the split's side
/// views (the cheat sheet) and handle, the top bar, the docked sidebar, and RootView's implicit animations of the shell.
/// What isn't built yet says so (`Stub`).
@MainActor
final class RootView: NSView {
  let app: AppState
  private let frameBackground: FrameBackground
  /// The stand-in desktops (snapshots and tests only) exist only while they show: the setup one holds the Mac's
  /// wallpaper, and made up front it was rasterised in the window's first commit even hidden (a traced launch:
  /// 1.4 s and a 6016 × 6016 half-float image, every launch).
  private var standInDesktop: StandInDesktop?
  /// Under the sign-in and setup card instead (RootView's `SetupStandInDesktop`).
  private var setupDesktop: SetupStandInDesktop?
  private let cardShadow = CardShadow()
  private let mainCard: PageCard
  private let topBar: TopBar
  /// The agent's glow round the page cards it acts on, over the top bar (`AgentEdgeGlows`).
  private let agentEdges: AgentEdges?
  private var agentGlows: NSView? { agentEdges?.glows }
  private var agentLabels: NSView? { agentEdges?.labels }
  /// Extensions controlling the shown pages, on the cards' edges after the agents' labels.
  private let extensionMarkers: ExtensionEdgeMarkers
  private let sidebar: Sidebar
  /// The sidebar as a strip across the top (`SidebarPlacement.top`), in the column's place while it's there: the column's
  /// sidebar is out of the window meanwhile, as today's isn't built (`updateSidebarKind`).
  private var strip: SidebarStrip?
  /// Where the window's ways to other pages are, the strip or the sidebar, when it's in the window: under a Peek alone on
  /// top they take clicks through it (`PeekSwitch`).
  var peekSwitchArea: NSView? { strip ?? (sidebar.superview === shell ? sidebar : nil) }
  /// Split screen: the side page's card, or the side view on its panel glass (SidePaneCard).
  private let sideCard: PageCard
  private let sidePanel: PanelGlass
  private let sideViews: SideViews
  /// The side card's host: ⌘→ slides the side card (and its shadow) in and out beside the main card.
  private let sideHost = SideCardHostView()
  /// The side page's card going on a motion (`hideSideCard`), as the panel's: it fades where it was, and hides once the
  /// fade ends; `sideCardFade` counts the fades.
  private var sideCardLeaving = false {
    didSet { if sideCardLeaving != oldValue { sideCard.leaving = sideCardLeaving } }
  }
  private var sideCardFade = 0
  /// Hover mode: the page area, where a dragged main page opens beside the page shown (`SidePlace` shows the place).
  private let splitDropTarget: SplitDropTarget
  private let sidePlace = SidePlace()
  /// With two pages open: the card a dragged page is let go on shows it, and steps back while the page is over it.
  private let mainStep = CardStepBack()
  private let sideStep = CardStepBack()
  private let mainPaneDropTarget: SplitDropTarget
  private let sidePaneDropTarget: SplitDropTarget
  private let splitHandle: SplitHandle
  /// "Attach pages", under the handle.
  private let pairButton: PairButton
  /// The two pages traded by hand, over the cards and under the top bar's own controls.
  let pageSlide = PageSlide()
  /// The size each card has meanwhile: its own place's, or the other's it slides to.
  private var slideSizes: [PageSlide.Place: PageSlide.Place] = [:]
  /// The two pages sliding, where they're shown, and the one held.
  private var slidPages: (workspace: Workspace, main: BrowserTab, side: BrowserTab, held: BrowserTab)?
  /// The override key's dim over the main and side holes, over the cards, under the top bar (RootView's `OverrideDimView`s).
  private let mainDim: OverrideDimView
  private let sideDim: OverrideDimView
  /// The command modals (⌘T), over the shell, in the active window (made when the command system is there).
  private var modalLayer: ModalLayer?
  /// The window not key: gray 0.37 at 12 % over everything (RootView's last layer).
  private let keyDim = KeyDim()
  /// Every view of the shell, from the frame to the needs-you corner (`ShellViews`): the welcome card hides this one view
  /// and never the views in it, so each keeps the hidden state it set itself, and a view added to it later, or made on
  /// demand, comes back with it.
  private let shell = ShellViews()
  private var keyDimFadeGeneration = 0
  private let toasts: Toasts
  /// The toast stack's own layer (`ToastHostingView`), nil with `AppState.toastsInRoot` (the root holds it then).
  /// It stays in the root, under the not-key dim: an AppKit subview's `needsLayout` lays out only the layer (the toast
  /// test: 0 root layouts for 120 writes; a hosting view made in the root's update laid the root out on every toast
  /// write), and every what's-under-the-pointer check reaches it through the root (they start at the
  /// frame view).
  private let toastLayer: ToastHostingView?
  /// What the root holds for the toasts: their layer, or the stack itself.
  private var toastsView: NSView { toastLayer ?? toasts }
  /// While signed out the window is the sign-in card, in the shell's place (RootView's `showsWelcomeCard`).
  private var signInCard: SignInCard?
  /// Signed in and setting up: the setup card, in the shell's place (RootView's `onboarding.view`).
  private var setupCard: SetupView?
  /// The theme picker, over the shell, under the modals (RootView's `ThemePickerPanel`).
  private let themePicker: ThemePickerPanel
  /// Tips: the shown card's shadow, and its circle and arrow to the control it's about (the card itself is in a panel of
  /// its own over the window, `HintPresenter`). Over the shell, under the modals; takes no clicks (RootView's `HintOverlay`).
  private let hintOverlay: HintOverlayView
  /// The shell's own modals (a Peek, a page's question, a pop-up), under the command modals.
  private let shellModals: ShellModalLayer
  /// The cards at the window's top right (`NeedsYouLayer`): over the page questions' layer, under the
  /// command modals, the not-key dim and the toasts. Made on demand (`installCornerLayer`, from
  /// `MainWindowController.ensureOverlayLayer(.corner)`), held by the window's controller.
  private weak var cornerLayer: NeedsYouLayer?
  /// An extension's popup by its icon (RootView's anchored popup layer): over the pages and the floating
  /// sidebar, under the modals.
  private let extensionPopups: NSView?
  private let sidebarDivider: SidebarDivider
  /// "Customize Buttons" (`ButtonEditing`): the pages' shields, the panel under the top bar and a dragged button.
  private let buttonEditor: ButtonEditorLayer
  /// RootView's `WorkspaceSwitcherHUD`, over the sidebar's place while the sidebar is hidden.
  private let workspaceSwitcher: WorkspaceSwitcherHUD
  private var observations: [StateObservation] = []
  /// A page switch's own commit ahead of its page refresh (`PageSwitchCommit`).
  private var pageSwitchCommit: PageSwitchCommit?
  /// The geometry last laid out, and the animation the next layout runs under (the change's transaction).
  private var geometry: ShellGeometry?
  private var nextMotion: Animation?
  /// With Reduce Motion on, a change that shows, hides or docks the sidebar, opens or closes the right panel, or toggles
  /// Focus moves nothing (`nextMotion` nil) and crossfades on this instead: the sidebar or strip, the right panel's card,
  /// and the top bar's segments that come and go with them (`Motion.sidebarChange`, design rule M7).
  private var nextFade: Animation?
  /// Reduce Motion's hide, the mirror of its show (design rule M7): a change that grows the cards (the docked sidebar or
  /// strip, the right panel, or the top bar, going away) keeps the old layout while what leaves fades out on its own
  /// backdrop, then lays the new one out at once. Laid out at once from the start, the cards covered the window's frame
  /// behind the docked sidebar and its rows faded out over the page (and a closing panel's card over the widened one). The layout it's heading to, until the fade ends; a change to anything
  /// else meanwhile (a show turning it back, a resize) lays out at once and ends it.
  private var heldHide: (to: ShellGeometry, turn: Int)?
  private var heldHideTurns = 0
  /// Tests only: Reduce Motion's hide holds the old layout now (`heldHide`).
  var holdsHideForTesting: Bool { heldHide != nil }
  /// Until when the spring of a divider drag's last crossing of the minimum runs (its settling time at the app's motion
  /// speed). The drag's resizes meanwhile are plain, but leave it running (`LayerMotion.leavesMotionsRunning`): a change
  /// without motion stops the cards' springs at their ends, and the drag's next event would cut the crossing's spring
  /// short. Plain, the cards track the pointer and the pages reflow at once (a moving shrink holds a page at its earlier
  /// size, `PageCard.shrinkHold`); each drag event on a spring of its own stacked hundreds of motions and held the
  /// shrinking page till the drag stopped.
  private var dividerSpringEnd: CFTimeInterval = 0
  /// The next layout's plain changes leave the running frame motions alone (above).
  private var nextLeavesMotionsRunning = false
  /// The Peek's state the cards' shadow was last laid out for (its own `.animation(openSpring, value: peekShown)`).
  private var shadowPeek = false
  /// What the shell lays out from, and what's in its place (`observeState`): a layout pass reads only these and its own
  /// size. A read inside `layout()` made every write of it lay the whole shell out again (counted: ~55-61 root layouts
  /// per 5 s "for TabLiveState.loadState.setter" while a page loads).
  private var state: ShellState
  private var presence: Presence
  /// Our wallpaper glass: the desktop picture under everything, the window opaque over it (first in the root). macOS 26
  /// on: before it the frame is solid, so none is laid.
  private var maxGlassWallpaper: MaxGlassWallpaperView?

  init(app: AppState, initialSize: CGSize = CGSize(width: 1440, height: 900)) {
    self.app = app
    frameBackground = FrameBackground(app: app)
    mainCard = PageCard(app: app, pane: .main)
    topBar = TopBar(app: app)
    buttonEditor = ButtonEditorLayer(app: app)
    agentEdges = AgentEdges(app: app)
    extensionMarkers = ExtensionEdgeMarkers(app: app)
    sidebar = Sidebar(app: app)
    sideCard = PageCard(app: app, pane: .side)
    sidePanel = PanelGlass(app: app)
    sideViews = SideViews(app: app)
    splitDropTarget = SplitDropTarget(app: app)
    mainPaneDropTarget = SplitDropTarget(app: app, slot: .mainCard)
    sidePaneDropTarget = SplitDropTarget(app: app, slot: .sideCard)
    splitHandle = SplitHandle(app: app)
    pairButton = PairButton(app: app, handle: splitHandle)
    mainDim = OverrideDimView(app: app, area: .main)
    sideDim = OverrideDimView(app: app, area: .side)
    sidebarDivider = SidebarDivider(app: app)
    workspaceSwitcher = WorkspaceSwitcherHUD(app: app)
    let toastStack = Toasts(app: app)
    toasts = toastStack
    toastLayer = AppState.toastsInRoot ? nil : ToastHostingView(stack: toastStack)
    // Peek, the pages' questions and pop-ups in their own layer (`ModalLayerHostingView`); with
    // `AppState.peekInRoot` the layer is drawn with the shell.
    shellModals = AppState.peekInRoot ? ShellModalLayer(app: app) : ModalLayerHostingView(app: app)
    extensionPopups = ExtensionShellSlots.anchoredPopupLayer(app: app)
    themePicker = ThemePickerPanel(app: app)
    hintOverlay = HintOverlayView(app: app)
    state = ShellState(app)
    presence = Presence(app)
    let startSize = initialSize.width > 0 && initialSize.height > 0 ? initialSize : CGSize(width: 1440, height: 900)
    super.init(frame: NSRect(origin: .zero, size: startSize))
    // Nothing under a modal hovers.
    ModalHoverGate.install()
    RootView.announceOnce()
    ViewCountsWrites.watch(app)
    wantsLayer = true
    followMaxGlassBackdrop()
    // The shell's views go in `shell`; the root holds only what lies under it (the desktop picture, the stand-in
    // desktops) and over it (the sign-in and setup cards, the command modals, the not-key dim, the toasts).
    // Anything that must show over the welcome or setup card goes on the root, beside these, not in the shell.
    shell.frame = bounds
    addSubview(shell)
    shell.addSubview(frameBackground)
    shell.addSubview(sidePlace)
    shell.addSubview(cardShadow)
    shell.addSubview(mainStep.place)
    shell.addSubview(mainCard)
    // The side card's host (`SideCardHostView`): the page card, the panel glass and its side view, over its shadow.
    sideHost.app = app
    sideHost.host([sideCard, sidePanel, sideViews])
    sideHost.onFinish = { [weak self] shown in self?.sideSlid(shown: shown) }
    shell.addSubview(sideStep.place)
    shell.addSubview(sideHost)
    shell.addSubview(splitDropTarget)
    shell.addSubview(mainPaneDropTarget)
    shell.addSubview(sidePaneDropTarget)
    shell.addSubview(mainDim)
    shell.addSubview(sideDim)
    pageSlide.onResize = { [weak self] card, size, motion in self?.resizeSlidCard(card, to: size, motion: motion) }
    pageSlide.onFit = { [weak self] card in (card == .main ? self?.mainCard : self?.sideCard)?.fitHeldPage() }
    pageSlide.onRest = { [weak self] traded in self?.endPageSlide(traded: traded) }
    // No card steps back while the two settle: one the page came over meanwhile (from the sidebar and back) does now.
    pageSlide.onEnd = { [weak self] in
      guard let self else { return }
      self.stepBack(CardStepBack.card(self.app))
    }
    shell.addSubview(topBar)
    // Over the top bar: a slid page's row goes with its card.
    shell.addSubview(pageSlide)
    if let agentGlows { shell.addSubview(agentGlows) }
    if let agentLabels { shell.addSubview(agentLabels) }
    shell.addSubview(extensionMarkers)
    shell.addSubview(splitHandle)
    shell.addSubview(pairButton)
    shell.addSubview(sidebar)
    // A panel docked in place hands its header over to the top bar's left segment as it lands.
    topBar.addressSidebar = sidebar
    sidebar.onDockedInPlace = { [weak topBar] in topBar?.releaseHeldSegment() }
    // Ask Dew's header is the side card's row, under the bar.
    topBar.panelControl = { [weak sideViews] point in sideViews?.hasBandControl(at: point) ?? false }
    topBar.onSideBandEdge = { [weak sideViews] edge in sideViews?.bandButtonsStart = edge }
    shell.addSubview(sidebarDivider)
    shell.addSubview(buttonEditor)
    shell.addSubview(workspaceSwitcher)
    if let extensionPopups { shell.addSubview(extensionPopups) }
    shell.addSubview(hintOverlay)
    shell.addSubview(themePicker)
    // Mission Control is open: the whole window lightly blurred under the overlay's card (`MissionControlBlur`): over
    // the shell, under the layers beside it (Peek and the pages' questions, the command modals, the toasts, the not-key
    // dim).
    let missionControlBlur = MissionControlBlur { [weak app] in app?.missionControlBlur ?? false }
    missionControlBlur.frame = shell.bounds
    shell.addSubview(missionControlBlur)
    shell.addSubview(shellModals)
    app.shellModalLayer = shellModals
    // The toast layer above the not-key dim (its layer sits beside the root, over everything in it); in the
    // `DEW_TOASTS_IN_ROOT` arm the toasts stay under the dim.
    if toastLayer != nil {
      addSubview(keyDim)
      addSubview(toastsView)
    } else {
      addSubview(toastsView)
      addSubview(keyDim)
    }
    // `DEW_TOASTS_IN_ROOT=1` (and the ladder): a toast's change lays out the whole root.
    if toastLayer == nil { toasts.asksForLayout = { [weak self] in self?.needsLayout = true } }
    // `DEW_PEEK_IN_ROOT=1` (and the ladder): a change in Peek, a page's question or a pop-up lays out the whole root.
    if AppState.peekInRoot { shellModals.asksForLayout = { [weak self] in self?.needsLayout = true } }
    observeState()
    pageSwitchCommit = PageSwitchCommit(app: app, host: self)
    // Engine-driven tab activations (CDP Target.activateTarget, chrome.tabs.update, popups) flush pending AppKit
    // observations and layout synchronously so BrowserContainerView attaches the target tab in the same turn.
    app.flushShellUpdates = { [weak self] in
      guard let self, !self.layingOut, !Self.catchingUp, self.window != nil else { return }
      UpdateCycle.shared.flush()
      self.layoutSubtreeIfNeeded()
    }
    // What's in the shell's place, made here and on each change, never in a layout pass (a view made there starts its
    // observations inside it, and their reads join the root's).
    updateStandInDesktops()
    updatePresence()
    prepareSideView()
    updateSidebarKind()
  }

  /// With the sidebar at the top, the strip (`SidebarStrip`) made and put in
  /// the column's place (the column's sidebar out of the window), or gone and the column back. Outside layout.
  private func updateSidebarKind() {
    if state.input.stripAtTop || state.input.stripAtBottom {
      guard strip == nil else { return }
      let view = SidebarStrip(app: app)
      sidebar.removeFromSuperview()
      shell.addSubview(view, positioned: .below, relativeTo: sidebarDivider)
      strip = view
    } else if let view = strip {
      view.removeFromSuperview()
      strip = nil
      shell.addSubview(sidebar, positioned: .below, relativeTo: sidebarDivider)
    }
  }

  /// The corner layer, made once, right above the page questions' layer (`MainWindowController.makeCornerLayer`).
  func installCornerLayer() -> NSView {
    if let cornerLayer { return cornerLayer }
    let layer = NeedsYouLayer(app: app)
    shell.addSubview(layer, positioned: .above, relativeTo: shellModals)
    layer.place(size: bounds.size)
    cornerLayer = layer
    return layer
  }

  /// The split's side view, made for its type while the panel shows one (`SideViews.prepare`), outside layout.
  private func prepareSideView() {
    if state.input.rightPanelWidth > 0, !state.sideShowsPage, !state.showHover { sideViews.prepare() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  // The window's accessibility: the root is one AXGroup holding the shell's elements, flat: its children are
  // the elements of its subviews, as AppKit gathers them (hidden views left out). Roles only: nothing laid out.
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .group }

  private static var announced = false
  private static func announceOnce() {
    guard !announced else { return }
    announced = true
    LaunchArm.announce()
    ViewCounts.startIfAsked()
    InputLog.startIfAsked()
  }

  /// What RootView's palette `.onChange(of:)`s compare.
  /// What DisplayedTabsTriggers' side-pane `onChange`s watch.
  private struct SidePaneWatch: Equatable {
    var sideTab: BrowserTab.ID?
    var showing: Bool
    var sideViewType: SideViewType

    @MainActor init(_ app: AppState) {
      sideTab = app.sidePaneTab?.id
      showing = app.rightPanel.showing
      sideViewType = app.rightPanel.sideViewType
    }
  }

  /// What decides whether the floating sidebar covers the pages (`AppState.updateMouseShield`).
  private struct SidebarShieldKey: Equatable {
    var shown: Bool
    var floating: Bool
  }

  private struct PaletteWatch: Equatable {
    var pageColors: PageColors?
    var includesFavicon: Bool
    /// The theme the window shows: the app's, or the current workspace's own colors (`AppState.effectiveTheme`).
    var theme: WorkspaceTheme.Effective
    var glass: Bool
    var incognito: Bool

    @MainActor init(_ app: AppState) {
      pageColors = app.displayedPageColors
      includesFavicon = app.paletteIncludesFaviconColor
      theme = app.effectiveTheme
      glass = app.frameIsGlass
      incognito = app.showsIncognito
    }
  }

  /// Under everything, made when one shows and gone when it doesn't (`standInDesktop`); laid out in `layoutShell`.
  private func updateStandInDesktops() {
    if state.showsStandInDesktop && !presence.showsWelcomeCard {
      if standInDesktop == nil {
        let view = StandInDesktop()
        view.reachesTitleBar = true
        view.frame = bounds
        // Over the wallpaper glass's picture (the picture first, the stand-in in the shell).
        addSubview(view, positioned: maxGlassWallpaper == nil ? .below : .above, relativeTo: maxGlassWallpaper)
        standInDesktop = view
      }
    } else if let view = standInDesktop {
      view.removeFromSuperview()
      standInDesktop = nil
    }
    if state.showsStandInDesktop && presence.showsWelcomeCard {
      if setupDesktop == nil {
        let view = SetupStandInDesktop()
        view.frame = bounds
        // Over the wallpaper glass's picture (the picture first, the stand-in in the shell).
        addSubview(view, positioned: maxGlassWallpaper == nil ? .below : .above, relativeTo: maxGlassWallpaper)
        setupDesktop = view
      }
    } else if let view = setupDesktop {
      view.removeFromSuperview()
      setupDesktop = nil
    }
  }

  // MARK: Layout

  /// Fades `view` in on `motion`, from clear to full; at once without one.
  private static func fadeIn(_ view: NSView, motion: Animation?) {
    guard let layer = view.layer else { return }
    guard let motion else {
      LayerMotion.set(layer, "opacity", to: 1, animation: nil)
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = 0
    CATransaction.commit()
    LayerMotion.set(layer, "opacity", to: 1, animation: motion)
  }

  /// The shell laid out with the right panel open at its open width (RootView's `openGeometry`): where the side card
  /// rests while the panel is closed; nil when it can't open.
  static func openGeometry(_ state: ShellState, size: CGSize) -> ShellGeometry? {
    guard state.openWidth > 0 else { return nil }
    var input = state.input(size: size)
    input.rightPanelWidth = state.openWidth
    input.rightPanelOverlay = false
    let open = ShellGeometry(input)
    return open.sideCard == nil ? nil : open
  }

  /// A slide ended (`SideCardHostView.onFinish`, outside layout). Landed: what's drawn round the card (agents' glows
  /// and labels, the override dim, the button-editing shield) shows in the root's next pass. Gone past the edge: what
  /// slid out hides there, as a fade's end hid it: the page card (it showed its page meanwhile), the panel glass and
  /// its side view (the cheat sheet leaves it; the kept one parks, past the edge with its host). The chat's
  /// field keeps the keyboard until now, when its card is gone.
  private func sideSlid(shown: Bool) {
    if !shown {
      if sideCardLeaving {
        sideCard.isHidden = true
        sideCard.layer.map { LayerMotion.set($0, "opacity", to: 1, animation: nil) }
        // Last: the card then shows what it read during the slide (stored: `PageCard.settle`), hidden.
        sideCardLeaving = false
      }
      sidePanel.isHidden = true
      if state.keepsSideClosed, sideViews.holdsKeptSheet {
        sideViews.parkAfterCommit()
      } else {
        sideViews.isHidden = true
        sideViews.release()
      }
    }
    needsLayout = true
  }

  /// The side page's card going (the split closing, or a side view or the drop target in its place): the card fades out
  /// on the change's curve, where it was, showing the page it had (`PageCard.leaving`: no clicks, no VoiceOver
  /// meanwhile); then it hides. Without a motion, hidden at once.
  private func hideSideCard(motion: Animation?) {
    guard !sideCard.isHidden, !sideCardLeaving else { return }
    guard let motion else {
      sideCard.isHidden = true
      return
    }
    sideCardLeaving = true
    sideCardFade &+= 1
    let fade = sideCardFade
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.sideCardLeaving, self.sideCardFade == fade else { return }
        self.sideCard.isHidden = true
        self.sideCard.layer.map { LayerMotion.set($0, "opacity", to: 1, animation: nil) }
        // Last: the card then shows what it read during the fade (stored: `PageCard.settle`), hidden.
        self.sideCardLeaving = false
      }
    }
    sideCard.layer.map { LayerMotion.set($0, "opacity", to: 0, animation: motion) }
    CATransaction.commit()
  }

  /// With `DEW_LAUNCH_MARKS=1`, the first layout of the window says what it spent on each part (launch runs: the
  /// app's ~1.3 s before its first window).
  private var timedFirstLayout = false

  /// The root's layout pass is running (`catchUpForCommandBar` doesn't start another inside it).
  private var layingOut = false
  /// A catch-up is running (it lays the root out, which could reach the modal layer's `layoutSubtreeIfNeeded` again).
  private static var catchingUp = false

  /// ⌘T's bar (`ModalLayer.opensNewPage`; its layer calls this from `layoutSubtreeIfNeeded`, from
  /// `KeyboardMonitor.layOutCommandBar`, inside the key's handler) brings the whole window up to date before the bar is
  /// laid out: the blank New Page ⌘T reuses (`AppState.freshNewPageBehind`, below), the app's pending updates (the page
  /// card takes the page, the New Page writes the palette, the top bar and sidebar take their state), the sidebar's row
  /// pass (the new page's row), the root's layout (the New Page joins its card, the band, top bar and frame are
  /// placed), then the updates that layout left and what they marked, so all of it goes out in one commit. Laid out
  /// only the bar, a commit before AppKit's own layout pass (the run loop's exit after the event) showed the bar alone
  /// over the old page and the rest ~100-160 ms later (two screen updates).
  ///
  /// ⌘T shows its New Page either way the app shows a page: `AppState.newPage` shows a new one at once (the card waits
  /// for it, `awaitsPage`), while reusing a blank New Page the list kept goes through `goToTab`, whose panes show it on
  /// the next turn (`refreshDisplayedTabs(nextTurn:)`): there the shown pages are still the old ones in the handler and
  /// only the panes' targets have moved to that New Page. That one is shown now, the same way `newPage` does
  /// (`immediately`, the pages left behind hide their engine views after this commit), and the next turn's refresh
  /// finds nothing left to do. No event-loop turn is run for it.
  ///
  /// Only ⌘T's bar, and only when its New Page isn't on screen yet. Any other bar lays out only itself: a page switch
  /// still waiting (j's 100 ms debounce, a side page) isn't shown early by it.
  /// - Returns: whether it did (false: nothing to show, no window, or a root layout already running).
  @discardableResult
  func catchUpForCommandBar() -> Bool {
    guard !layingOut, !Self.catchingUp, window != nil else { return false }
    let panesBehind = app.freshNewPageBehind
    guard panesBehind || mainCard.awaitsPage || sideCard.awaitsPage else { return false }
    Self.catchingUp = true
    defer { Self.catchingUp = false }
    // Timed, step by step, for the commit lines and the E2E first-commit record only (`CommandBarCommits.records`).
    // Every step is work the pass's end used to do after the bar's first commit (the updates, the row pass, the
    // root's layout): moved ahead of the commit, not added. The steps say which of it costs what.
    let timed = CommandBarCommits.records
    let t0 = timed ? CACurrentMediaTime() : 0
    var mark = t0
    var parts: [String] = []
    func lap(_ name: String) {
      guard timed else { return }
      let now = CACurrentMediaTime()
      parts.append("\(name) \(String(format: "%.1f", (now - mark) * 1000))")
      mark = now
    }
    if panesBehind { app.settlePanes(); lap("settle") }
    mainCard.prepareNewPagePaletteAhead()
    sideCard.prepareNewPagePaletteAhead()
    let cycle = UpdateCycle.shared
    cycle.flush()
    lap("updates")
    sidebar.flushPendingRows()
    lap("rows")
    layoutSubtreeIfNeeded()
    lap("layout")
    cycle.flush()
    // What that flush marked (a reader of a value the layout wrote again): laid out now too; nothing when it's clean.
    layoutSubtreeIfNeeded()
    lap("again")
    if timed { CommandBarCommits.caughtUp(ms: (CACurrentMediaTime() - t0) * 1000, parts: parts.joined(separator: ", ")) }
    return true
  }

  /// For the command bar's first commit (`CommandBarCommits`): whether the main card shows the main pane's page as
  /// the app has it (shown, and no switch to another still to show), New Page's backdrop or the incognito New Page with
  /// it, and whether the window is incognito (which of the two a New Page is); whether the root and its sidebar still
  /// have a pass to run. Outside layout.
  var commandBarCommitState: (pageLive: Bool, newPage: Bool, incognitoNewPage: Bool, incognito: Bool, rootNeedsLayout: Bool,
                              rowsPending: Bool) {
    (!mainCard.awaitsPage && !app.mainPaneBehind, mainCard.showsNewPageBackdrop, mainCard.showsIncognitoNewPage,
     app.palette.incognito, needsLayout, sidebar.hasPendingRows)
  }

  override func layout() {
    layingOut = true
    defer { layingOut = false }
    // RootHostingView.layout's (only with DEW_LAUNCH_MARKS=1; the first call prints; later layouts skip both root
    // marks on one Bool, no lock).
    let launchFirst = LaunchMarks.isOn && !LaunchMarks.rootDone
    if launchFirst { LaunchMarks.mark("root.firstLayoutStart") }
    let t0 = CACurrentMediaTime()
    if !timedFirstLayout, LaunchMarks.printing {
      timedFirstLayout = true
      timesSteps = true
      layoutShell()
      timesSteps = false
      LaunchMarks.took("dew.root.layoutShell", ms: (CACurrentMediaTime() - t0) * 1000)
      let parts: [(String, NSView?)] = [("frameBackground", frameBackground), ("mainCard", mainCard), ("sideCard", sideCard),
                                         ("sidePanel", sidePanel), ("sideViews", sideViews), ("topBar", topBar), ("sidebar", sidebar),
                                         ("sidebarDivider", sidebarDivider), ("workspaceSwitcher", workspaceSwitcher),
                                         ("extensionPopups", extensionPopups), ("themePicker", themePicker), ("shellModals", shellModals),
                                         ("toasts", toastsView), ("agentGlows", agentGlows), ("agentLabels", agentLabels),
                                         ("extensionMarkers", extensionMarkers),
                                         ("splitHandle", splitHandle), ("splitDropTarget", splitDropTarget)]
      for (name, view) in parts {
        guard let view else { continue }
        let s = CACurrentMediaTime()
        view.layoutSubtreeIfNeeded()
        LaunchMarks.took("dew.root.\(name)", ms: (CACurrentMediaTime() - s) * 1000)
      }
      LaunchTally.report()
    } else {
      layoutShell()
    }
    let ms = (CACurrentMediaTime() - t0) * 1000
    SidebarCellCounters.rootLayouts += 1
    SidebarCellCounters.rootLayoutMs += ms
    SwitchCost.add("layout.root", ms: ms)
    #if DEW_MAX_GLASS_LAB   // the lab's close trace (GLASS=max); the product build (GLASS=own) has none
    MaxGlassCloseTrace.layout(ms: ms)
    #endif
    if launchFirst { LaunchMarks.rootLaidOut() }
    // RootHostingView.layout's: each pass up to the window's first frame, with its size (UILaunchFrameTests).
    (window as? MainWindow)?.noteRootLayoutToFirstFrame(size: bounds.size, ms: ms)
  }

  /// The desktop picture under everything (`MaxGlassWallpaperView`, which makes the window opaque over it, or
  /// see-through with live glass when the desktop can't be drawn); the window's glass views hear when that changes
  /// (`MaxGlassWindows.backingDidChange`); and the plain backdrop (⌃⌥⌘G, `--dew-glass-backdrop=plain`) is Dew's own
  /// solid frame (`AppState.forcesSolidFrame`).
  private func followMaxGlassBackdrop() {
    guard MaxGlass.mode == .own else { return }
    // A selector observer: the notification center drops it when the view goes.
    NotificationCenter.default.addObserver(self, selector: #selector(maxGlassBackdropChanged), name: MaxGlassBackdrop.didChange,
                                           object: nil)
    maxGlassBackdropChanged()
  }

  /// The picture's view goes in once the root is in its window, on the next turn of the main loop, under everything
  /// (the stand-in desktops go over it). Made in `init`, it reached its window inside AppKit's `setContentView`, and
  /// its first refresh made the window opaque with the system's window color right there: AppKit then painted that
  /// color over the whole shell (measured 2026-11-15: every desktop-picture capture a plain white or dark-gray
  /// window; `clearbg` and `seethrough` drew).
  private var maxGlassWallpaperPending = false
  private func installMaxGlassWallpaperSoon() {
    // Not while the first-launch intro plays (`app.signInIntro`): the card lies on the intro's glass, not the desktop,
    // and its own glass takes the ripple's light live; the picture comes back as the intro ends.
    guard MaxGlass.mode == .own, maxGlassWallpaper == nil, !maxGlassWallpaperPending, window != nil,
          app.signInIntro == nil
    else { return }
    maxGlassWallpaperPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.maxGlassWallpaperPending = false
      guard self.maxGlassWallpaper == nil, self.window != nil, self.app.signInIntro == nil else { return }
      let wallpaper = MaxGlassWallpaperView(frame: self.bounds)
      wallpaper.onBacked = { [weak self] _ in
        guard let window = self?.window else { return }
        NotificationCenter.default.post(name: MaxGlassWindows.backingDidChange, object: window)
      }
      self.addSubview(wallpaper, positioned: .below, relativeTo: nil)
      self.maxGlassWallpaper = wallpaper
      self.followMaxGlassTheme(wallpaper)
    }
  }

  /// What the picture's view takes from the palette: the theme's frame fill, the stand-in under a
  /// picture being drawn (opaque, the solid frame, never AppKit's gray), and whether the theme follows the Mac's look
  /// (the other look's picture is glazed ahead in it). Watched on its own, so a Magic frame color change touches only
  /// the picture's view.
  private struct MaxGlassTheme: Equatable {
    var fill: MaxGlassWallpaper.FrameFill
    var followsMac: Bool
    @MainActor init(_ palette: Palette) {
      fill = MaxGlassWallpaper.FrameFill(background: palette.background, gradient: palette.frameGradient)
      followsMac = palette.preferredColorScheme == nil
    }
  }

  private func followMaxGlassTheme(_ wallpaper: MaxGlassWallpaperView) {
    let app = self.app
    let apply: @MainActor () -> Void = { [weak wallpaper] in
      guard let wallpaper else { return }
      let theme = MaxGlassTheme(app.palette)
      wallpaper.frameFill = theme.fill
      wallpaper.followsMac = theme.followsMac
    }
    apply()
    observations.append(StateObservation(value: { MaxGlassTheme(app.palette) }, changed: { _ in apply() }))
  }

  @objc private func maxGlassBackdropChanged() {
    app.forcesSolidFrame = MaxGlassBackdrop.shared.backdrop == .plain
  }

  /// While the first layout is timed (`DEW_LAUNCH_MARKS=1`): each step of `layoutShell` says what it took.
  private var timesSteps = false
  private func step(_ name: String, _ body: () -> Void) {
    guard timesSteps else { return body() }
    let s = CACurrentMediaTime()
    body()
    LaunchMarks.took("dew.shell.\(name)", ms: (CACurrentMediaTime() - s) * 1000)
  }

  private func layoutShell() {
    step("super") { super.layout() }
    // Only stored state from here (`state`, `presence`). A layout forced earlier in the turn than the
    // state's own update (another view's update laying the window out) lays out what was shown; the update then moves
    // the shell under its change's animation (the old `fireNow` here took the pending change in this pass, and its
    // reads joined the root's layout).
    let state = self.state, presence = self.presence
    var geoMade: ShellGeometry!
    step("geometry") { geoMade = ShellGeometry(state.input(size: bounds.size)) }
    let geo: ShellGeometry = geoMade
    let motion = nextMotion
    nextMotion = nil
    let fade = nextFade
    nextFade = nil
    // A divider drag's plain resize while its crossing's spring runs: that spring goes on under it (`dividerSpringEnd`).
    // Restored after, not cleared: another window's root laid out inside this pass leaves this one's as it was.
    let leftMotionsRunning = LayerMotion.leavesMotionsRunning
    LayerMotion.leavesMotionsRunning = nextLeavesMotionsRunning
    nextLeavesMotionsRunning = false
    defer { LayerMotion.leavesMotionsRunning = leftMotionsRunning }
    if pendingFocusHold {
      pendingFocusHold = false
      if let motion = motion ?? fade { submitFocusHold(Self.focusMotionHold(motion)) }
    }
    if let held = heldHide {
      // Still fading out toward this layout: the old one stays, whatever else lays the root out meanwhile.
      if held.to == geo { return }
      heldHide = nil
    }
    // Only at the same size: a resize that also hides the sidebar (into small-window mode) lays out at once, or the old
    // layout would stand clipped in the new window.
    if let fade, let previous = geometry, previous.input.windowSize == geo.input.windowSize, Self.cardsGrow(from: previous, to: geo) {
      return holdHide(to: geo, fade: fade)
    }
    let previousMainCard = geometry?.mainCard
    shell.frame = bounds
    geometry = geo
    standInDesktop?.frame = bounds
    setupDesktop?.frame = bounds
    maxGlassWallpaper?.frame = bounds
    frameBackground.frame = bounds
    // RootView's `focusGlass`: Magic + focus mode, not incognito, the sidebar and the top bar hidden.
    let focusGlass = state.focusMode && state.colorScheme == .magic && !state.incognito
      && !geo.input.sidebarVisible && !geo.input.topBarVisible
    let windowCornerRadius = state.input.windowCornerRadius
    step("frameBackground") { frameBackground.update(windowCornerRadius: windowCornerRadius, focusGlass: focusGlass, motion: motion) }
    cardShadow.frame = bounds
    // SidePaneCard: the side page's card, or a side view on the panel glass, in the side card's host (below).
    let sideShowsPage = state.sideShowsPage
    // RootView's `shadowCards`: behind a Peek the cards' shadow shrinks onto the cut-back cards.
    let peek = state.peek
    // Each card's typing halo is cut out over the other card only when they sit side by side (RootView's `sideBySide`):
    // a side card over the main one (hover mode) would cut away nearly all of a halo.
    let sideBySide = geo.sideCard.map { !$0.intersects(geo.mainCard) } ?? false
    let mainShadow = Self.shadowCard(card: peek ? ShellGeometry.peekShrunk(geo.mainCard) : geo.mainCard, cornerRadius: geo.cornerRadius)
    // The side card (a page, a side view, the kept cheat sheet) in a host of its own over the window (`SideCardHostView`):
    // ⌘→ slides it in from past the window's right edge and out again beside the main card. It rests where the shell
    // lays it out with the panel open: this layout while it's open, else at the panel's open width (RootView's
    // `openGeometry`).
    let shown = state.input.rightPanelWidth > 0 && !state.showHover && geo.sideCard != nil
    let open = shown ? geo : Self.openGeometry(state, size: bounds.size)
    // Coming from past the edge (or back while sliding out): it's at its place at once and comes in by the slide, no fade.
    let bySlide = sideHost.phase == .hidden || sideHost.phase == .leaving
    // Cut off at a docked right sidebar's edge (`ShellGeometry.cardsMaxX`): it slides out of sight under the sidebar,
    // not across it (SideCardHost's `clipView`).
    // The cut moves on the change's curve, with the sidebar's own slide: set at once, a sidebar opening on the right cut
    // the card at its final edge before the sidebar came in, the window's backdrop showing between them, and closing
    // let the card slide over the leaving sidebar.
    let slideWidth = min(geo.cardsMaxX, bounds.width)
    LayerMotion.set(sideHost, frame: CGRect(x: 0, y: 0, width: slideWidth, height: bounds.height), animation: motion)
    sideHost.layer?.masksToBounds = true
    sideHost.place(open?.sideCard, windowWidth: slideWidth)
    var sideShadow: CardShadow.Card?
    if shown, let card = geo.sideCard, let content = geo.sideContent {
      // The side card or a side view in the other's place (page to side view, or back): one fades in, the other out, on
      // the change's curve.
      let cardComes = sideShowsPage && (sideCard.isHidden || sideCardLeaving)
      let panelComes = !sideShowsPage && sidePanel.isHidden
      if sideShowsPage {
        if sideCardLeaving {
          sideCard.layer.map { LayerMotion.stop($0, "opacity") }
          // The card shows what its observations read during the fade, from stored values (`PageCard.settle`: no app
          // reads in this layout pass).
          sideCardLeaving = false
        }
        sideCard.isHidden = false
      } else if sideCardLeaving, bySlide {
        // Back with a side view while the page's card slid out: the page's card goes at once (the host shows the new one).
        sideCard.isHidden = true
        sideCardLeaving = false
      } else {
        // A side view in the page's place: the card fades out under the panel fading in (SidePaneCard's if/else).
        hideSideCard(motion: bySlide ? nil : motion)
      }
      sidePanel.isHidden = sideShowsPage
      sideViews.isHidden = sideShowsPage
      // A side page in the panel's place: the cheat sheet leaves it, right after this commit (stored state only here).
      if sideShowsPage { sideViews.releaseAfterCommit() }
      if sideShowsPage {
        let laid = slid(.side, card, content, geo)
        sideCard.place(card: laid.card, content: laid.content, cornerRadius: geo.cornerRadius, band: geo.toolbarBand, peek: peek,
                       motion: cardComes || bySlide ? nil : motion, neighbor: sideBySide ? geo.mainCard : nil)
        if cardComes { Self.fadeIn(sideCard, motion: bySlide ? nil : motion) }
        sideShadow = Self.shadowCard(card: peek ? ShellGeometry.peekShrunk(card) : card, cornerRadius: geo.cornerRadius)
      } else {
        sidePanel.cornerRadius = geo.cornerRadius
        LayerMotion.set(sidePanel, frame: card, animation: panelComes || bySlide ? nil : motion)
        sideShadow = CardShadow.Card(rect: card, cornerRadius: geo.cornerRadius, coverRadius: geo.cornerRadius)
        let rowMiddle = geo.topBar.minY + TopBar.rowTop(geo) + Metrics.topBarRowHeight / 2 - card.minY
        sideViews.place(card: card, band: geo.toolbarBand, rowMiddle: geo.input.rightPanelOverlay ? nil : rowMiddle, cornerRadius: geo.cornerRadius, motion: panelComes || bySlide ? nil : motion)
        if panelComes {
          Self.fadeIn(sidePanel, motion: bySlide ? nil : motion)
          Self.fadeIn(sideViews, motion: bySlide ? nil : motion)
        }
      }
    } else if sideHost.phase == .leaving || (sideHost.onScreen && motion != nil && AnimationPolicy.app.enabled && open?.sideCard != nil) {
      // Sliding out (`sideHost.update` below): it keeps what it shows where it rests until it has gone past the edge
      // (`sideSlidOut`); the page card holds its page meanwhile (`PageCard.leaving`: no clicks, no VoiceOver).
      if !sideCard.isHidden { sideCardLeaving = true }
    } else {
      hideSideCard(motion: nil)
      // Past the edge, the page's card keeps to where it rests open (the window resized meanwhile): the next ⌘→
      // attaches its page a step before the slide's pass (its content width step, then the width), and there it's in
      // place already, shown in place before it moves (`AppState.showSidePageAtOpenStep`), not where it rested before
      // the resize for a run-loop turn (120 pt off the gutter, UIRightPanelClipTests' resized opening).
      if sideCard.isHidden, let open, let card = open.sideCard, let content = open.sideContent, sideCard.cardInRoot != card {
        sideCard.place(card: card, content: content, cornerRadius: open.cornerRadius, band: open.toolbarBand, peek: false,
                       motion: nil, neighbor: nil)
      }
      if state.keepsSideClosed, sideViews.holdsKeptSheet {
        // Closed (or hover mode, a page dragged with it closed) on the kept cheat sheet: it stays in the window,
        // past the edge with its host, gone at once (opacity 0 in the close's first frame), the glass hidden at once
        // under it; shown again at the next opening (`SideViews.prepare`).
        sidePanel.isHidden = true
        sideViews.parkAfterCommit()
      } else {
        sidePanel.isHidden = true
        sideViews.isHidden = true
        // Hidden at once: the cheat sheet leaves the panel right after this commit (stored state only here).
        sideViews.releaseAfterCommit()
      }
    }
    // In and out by the slide: the main card's right edge moves by this much in this change, the card with it.
    sideHost.update(shown: shown, motion: motion, mainMove: geo.mainCard.maxX - (previousMainCard ?? geo.mainCard).maxX, fade: fade)
    // Behind a Peek, the side card's blur is its host's, so it slides with it (the modal layer's
    // `peekBlurred` keeps the main card, and hover mode's drop target); not while it's past the edge (hidden, parked).
    sideHost.showPeekBlur(peek && sideHost.phase != .hidden ? open?.sideCard : nil, cornerRadius: geo.cornerRadius)
    // Hover mode: a page let go over the page area opens beside it. The area stays the same as the main card slides over.
    step("splitDropTarget") {
      splitDropTarget.show(state.showHover ? geo.sideCard.map { geo.mainCard.union($0) } : nil)
      sidePlace.show(state.showHover && !state.input.rightPanelOverlay ? geo.sideCard : nil, cornerRadius: geo.cornerRadius, taken: shown)
    }
    // A page dragged with the split screen open: the card it's let go on shows it.
    step("paneDropTargets") {
      mainPaneDropTarget.place(shown ? geo.mainCard : nil)
      sidePaneDropTarget.place(shown ? geo.sideCard : nil)
    }
    // A closed split shares the right sidebar's drag edge. Once open it has its own gutter.
    splitHandle.isHidden = geo.input.sidebarOnRight && !shown
    if !splitHandle.isHidden {
      step("splitHandle") { splitHandle.place(handle: geo.handle, gutterWidth: ShellGeometry.handleColumn, motion: motion) }
    }
    step("pairButton") {
      // (Not `pageSlide.active`: the pass that ends a slide runs while it still is, and none follows.)
      let atRest = shown && state.sideShowsPage && sideHost.landed && !peek && !state.showHover && slideSizes.isEmpty
      pairButton.place(under: atRest && geo.sideCard != nil ? CGPoint(x: geo.handle.midX, y: geo.handle.midY) : nil, motion: motion)
    }
    // RootView's `.animation(openSpring, value: peekShown)` is on the shadow alone: the rest of the shell keeps its curve.
    let shadowMotion = peek != shadowPeek
      ? AnimationPolicy.app(.spring(response: PeekSpring.response, dampingFraction: PeekSpring.dampingFraction)) : motion
    shadowPeek = peek
    // The main card's shadow, cut out by the side card where it rests while it's open (RootView's `ShellCardShadows`); the
    // side card's own is in its host, under it (`SideCardHostView.showShadow`).
    step("cardShadow") { cardShadow.show([mainShadow], cutouts: sideShadow.map { [$0] } ?? [], animation: shadowMotion) }
    if shown || sideHost.landed { sideHost.showShadow(sideShadow, main: mainShadow, animation: shadowMotion) }
    step("mainCard") {
      let laid = slid(.main, geo.mainCard, geo.mainContent, geo)
      mainCard.place(card: laid.card, content: laid.content, cornerRadius: geo.cornerRadius, band: geo.toolbarBand,
                     peek: peek, motion: motion, neighbor: sideBySide ? geo.sideCard : nil, geometryInput: geo.input)
    }
    // RootView's override dims: only in the active window with the command system, over each hole, clipped to the cards'
    // radius, on the shell's motion.
    let dims = presence.isActiveWindow && presence.commandSystem != nil
    mainDim.active = dims
    mainDim.place(geo.mainHole, cornerRadius: geo.cornerRadius, motion: motion)
    // The side card's: only once it has landed (it slides in its host).
    let sideLanded = sideHost.landed
    sideDim.active = dims && geo.sideHole != nil && sideLanded
    if let hole = geo.sideHole { sideDim.place(hole, cornerRadius: geo.cornerRadius, motion: motion) }
    // A floating panel docking in place keeps the top bar's left segment under it until it lands (`Sidebar`).
    topBar.heldUnderPanel = sidebar.holdsTopBarSegment(geo, motion: motion)
    step("topBar") { topBar.place(geo, motion: motion, fade: fade) }
    if let agentEdges {
      agentEdges.glows.frame = bounds
      step("agentGlows") {
        agentEdges.placeGlows(main: geo.mainCard, side: sideShowsPage && sideLanded ? geo.sideCard : nil,
                              cornerRadius: geo.cornerRadius, motion: motion)
      }
      agentEdges.labels.frame = bounds
      step("agentLabels") {
        agentEdges.placeLabels(main: geo.mainCard, side: sideLanded ? geo.sideCard : nil, band: geo.toolbarBand, motion: motion)
      }
    }
    extensionMarkers.frame = bounds
    step("extensionMarkers") {
      extensionMarkers.place(main: geo.mainCard, side: sideLanded ? geo.sideCard : nil, band: geo.toolbarBand, motion: motion)
    }
    step("sidebar") {
      if let strip { strip.place(geo, motion: motion, fade: fade) } else { sidebar.place(geo, motion: motion, fade: fade) }
    }
    // SidebarResizeDivider: on the docked, shown sidebar's edge, below the top bar, or on the shown floating panel's inner
    // edge, but not while a drag or a popover alone holds a hidden one out (a strip has none).
    let floatingEdge = state.sidebarShown ? geo.floatingSidebarResizeEdge : nil
    let resizeEdge = geo.sidebarResizeEdge ?? floatingEdge
    sidebarDivider.isHidden = resizeEdge == nil || strip != nil
    if !sidebarDivider.isHidden, let edge = resizeEdge {
      sidebarDivider.place(edge: edge, gap: geo.sidebarResizeEdge == nil ? nil : geo.sidebarResizeGap,
                           onRight: geo.input.sidebarOnRight, floating: geo.sidebarResizeEdge == nil)
    }
    // "Customize Buttons": the pages' shields and the panel, centered on the main card under the top bar.
    buttonEditor.frame = bounds
    buttonEditor.place(geo, sideLanded: sideLanded)
    // The HUD lays itself out in its own layout(): no nested layout inside Root's.
    // Its show and hide by the sidebar is a fade on the shell's curve: with Reduce Motion, on the crossfade's.
    step("workspaceSwitcher") { workspaceSwitcher.place(frame: bounds, sidebarVisible: geo.input.sidebarVisible, motion: motion ?? fade) }
    step("welcomeCard") { placeWelcomeCard() }
    // Tips' layer: hidden while the sign-in or setup card is up.
    step("hintOverlay") { hintOverlay.place(frame: bounds, page: geo.mainCard, shown: !presence.showsWelcomeCard) }
    themePicker.suppressed = presence.showsWelcomeCard
    themePicker.frame = bounds
    // ModalLayer: not while signed out or while welcome/setup card covers the shell.
    if let layer = extensionPopups as? ExtensionAnchoredPopupLayer {
      layer.suppressed = presence.requiresSignIn || presence.showsWelcomeCard
      layer.frame = bounds
      layer.topBarBottom = geo.topBar.maxY
    }
    shellModals.isHidden = presence.requiresSignIn
    if !presence.requiresSignIn { step("shellModals") { shellModals.place(geo, motion: motion) } }
    // The corner's cards place themselves from the shell's geometry (their own observation): only the size here.
    step("cornerLayer") { cornerLayer?.place(size: bounds.size) }
    step("modalLayer") { modalLayer?.place(size: bounds.size, topBarHeight: geo.topBar.maxY) }
    // ToastStackView, over the modal layer, under the not-key dim: in its own layer, which lays its changes out itself
    // (`ToastLayer`, kept in the root: see `toastLayer`); with `AppState.toastsInRoot` here, with the shell.
    step("toasts") {
      if let toastLayer {
        toastLayer.place(size: bounds.size)
      } else {
        toasts.place(size: bounds.size)
        toasts.layOutPending()
      }
    }
    keyDim.frame = bounds
    if ShellPerfCounters.enabled { ShellPerfCounters.touch() }
    step("noteShellLayout") { (window as? MainWindow)?.noteShellLayout() }
  }

  // MARK: The two pages traded by hand (`PageSlide`)

  /// Picks `tab`, a page the split shows, up by its address: pressed at `press`, the pointer now at `pointer` (window
  /// coordinates). False when its two pages can't trade places here (then nothing has changed).
  func beginPageSlide(_ tab: BrowserTab, press: NSPoint, pointer: NSPoint) -> Bool {
    startPageSlide(tab) { place, main, side, look in
      pageSlide.begin(place, main: main, side: side, look: look, press: shell.convert(press, from: nil), pointer: shell.convert(pointer, from: nil))
    }
  }

  /// `tab`, a page the split shows, let go by its row on the other one's card: the two slide across and trade places, as
  /// when one is carried there by its address. False when they can't here (then nothing has changed).
  func tradePages(_ tab: BrowserTab) -> Bool {
    startPageSlide(tab) { place, main, side, look in
      stepBack(nil, animated: false)
      return pageSlide.trade(place, main: main, side: side, look: look)
    }
  }

  private func startPageSlide(_ tab: BrowserTab, _ start: (PageSlide.Place, PageSlide.Card, PageSlide.Card, PageSlide.Look) -> Bool) -> Bool {
    guard !pageSlide.active, let workspace = app.currentWorkspace, app.actions.canSwapPanes(in: workspace),
          let main = workspace.primaryTab, let side = workspace.secondaryTab, tab === main || tab === side,
          app.displayedPrimaryTab === main, app.displayedSecondaryTab === side,
          state.sideShowsPage, sideHost.landed, !state.peek, !state.showHover, heldHide == nil, !needsLayout,
          let geo = geometry, let sideRect = geo.sideCard, let rows = topBar.slideRows(in: shell) else { return false }
    func card(_ rect: CGRect, _ view: PageCard, _ row: (view: NSView, rect: CGRect), _ page: BrowserTab) -> PageSlide.Card {
      PageSlide.Card(rect: rect, view: view, row: row.view, rowRect: row.rect,
                     ground: page.liveState.pageBackgroundColor.map { NSColor.theme($0).cgColor(in: effectiveAppearance) })
    }
    pageSlide.frame = shell.bounds
    let look = PageSlide.Look(staying: topBar.slideStays, cornerRadius: geo.cornerRadius, empty: app.palette.levels.background2Glass)
    guard start(tab === main ? .main : .side, card(geo.mainCard, mainCard, rows.main, main),
                card(sideRect, sideCard, rows.side, side), look) else { return false }
    slideSizes = [.main: .main, .side: .side]
    slidPages = (workspace, main, side, tab)
    mainCard.holdsPage = true
    sideCard.holdsPage = true
    // The copies carry shadows of their own, and the divider waits for the drop.
    for view in [cardShadow, sideHost.shadowView, splitHandle] as [NSView] { view.alphaValue = 0 }
    pairButton.place(under: nil, motion: nil)
    return true
  }

  /// The card a dragged page is over steps back (nil: none).
  private func stepBack(_ card: PageSlide.Place?, animated: Bool = true) {
    guard let geo = geometry else { return }
    for (at, step, rect) in [(PageSlide.Place.main, mainStep, geo.mainCard), (.side, sideStep, geo.sideCard ?? .zero)] {
      let back = card == at && !rect.isEmpty && !pageSlide.active
      if back { step.place.paint(app.palette.levels.background2Glass) }
      let views: [NSView] = (at == .main ? [cardShadow, mainCard] : [sideHost]) + topBar.paneRow(at)
      step.set(back, card: rect, views: views, in: shell, cornerRadius: geo.cornerRadius, animated: animated)
    }
  }

  /// The slide's pointer (window coordinates). False once it has gone to the sidebar or the strip: the cards go back, and
  /// the page is the sidebar's to drag from there.
  func movePageSlide(to pointer: NSPoint) -> Bool {
    // Called off (Esc) or over: the press has nothing in hand any more.
    guard pageSlide.active, !pageSlide.settling else { return true }
    let point = shell.convert(pointer, from: nil)
    if let geo = geometry, let side = geo.sideCard, shell.bounds.contains(point), sidebarTakes(point, geo, cards: geo.mainCard.union(side)) {
      pageSlide.cancel()
      return false
    }
    pageSlide.move(to: point)
    return true
  }

  /// Whether a page held at `point` (the shell's) is the sidebar's or the strip's: past the cards with it docked, over it
  /// floating, or at the edge a hidden one comes in from (a page dragged brings it in).
  private func sidebarTakes(_ point: CGPoint, _ geo: ShellGeometry, cards: CGRect) -> Bool {
    let input = geo.input, reach = Self.slideReach
    if !input.sidebarVisible {
      // The title is at the window's top itself, so only its very edge there.
      if input.stripAtTop { return point.y <= 2 }
      if input.stripAtBottom { return point.y >= shell.bounds.height - reach }
      return input.sidebarOnRight ? point.x >= shell.bounds.width - reach : point.x <= reach
    }
    if !input.sidebarDocked { return (geo.strip ?? geo.sidebarPanel)?.contains(point) == true }
    let near = cards.insetBy(dx: -reach, dy: -reach)
    if geo.strip != nil { return !(near.minY...near.maxY).contains(point.y) || geo.rail?.contains(point) == true }
    return !(near.minX...near.maxX).contains(point.x)
  }

  /// Let go at `pointer`: outside the window nothing changes places.
  func dropPageSlide(at pointer: NSPoint) {
    if shell.bounds.contains(shell.convert(pointer, from: nil)) { pageSlide.drop() } else { pageSlide.cancel() }
  }

  /// How far past the cards the pointer goes before the page is the sidebar's to drag.
  private static let slideReach: CGFloat = 24

  /// `card` and `content` of the pane at `place`, at the size its card has while it's slid.
  private func slid(_ place: PageSlide.Place, _ card: CGRect, _ content: CGRect,
                    _ geo: ShellGeometry) -> (card: CGRect, content: CGRect) {
    guard let size = slideSizes[place], size != place, let side = geo.sideCard else { return (card, content) }
    let wider = (size == .main ? geo.mainCard : side).width - card.width
    return (CGRect(x: card.minX, y: card.minY, width: card.width + wider, height: card.height),
            CGRect(x: content.minX, y: content.minY, width: max(0, content.width + wider), height: content.height))
  }

  private func resizeSlidCard(_ place: PageSlide.Place, to size: PageSlide.Place, motion: Animation?) {
    slideSizes[place] = size
    guard let geo = geometry, let side = geo.sideCard, let sideContent = geo.sideContent else { return }
    let laid = place == .main ? slid(.main, geo.mainCard, geo.mainContent, geo) : slid(.side, side, sideContent, geo)
    (place == .main ? mainCard : sideCard).place(card: laid.card, content: laid.content, cornerRadius: geo.cornerRadius,
                                                 band: geo.toolbarBand, peek: false, motion: motion)
    topBar.slideRow(place, to: size, motion: motion)
  }

  /// The copies are at rest: the pages trade panes for real, laid out in this pass, so the copies go in the commit that
  /// shows them.
  private func endPageSlide(traded: Bool) {
    let slid = slidPages
    slidPages = nil
    slideSizes = [:]
    topBar.endSlide()
    mainCard.holdsPage = false
    sideCard.holdsPage = false
    // The two that slid, in their own workspace: another page or workspace shown while they settled trades nothing.
    if traded, let slid, slid.workspace === app.currentWorkspace, slid.workspace.primaryTab === slid.main, slid.workspace.secondaryTab === slid.side {
      app.actions.swapPanes(in: slid.workspace, focus: slid.held)
      app.refreshDisplayedTabs(immediately: true)
    }
    for view in [cardShadow, sideHost.shadowView, splitHandle] as [NSView] { view.alphaValue = 1 }
    needsLayout = true
    app.flushShellUpdates?()
  }

  /// The main card takes more room in `new` than in `old`: what gave it up leaves (Reduce Motion's held hide).
  static func cardsGrow(from old: ShellGeometry, to new: ShellGeometry) -> Bool {
    new.mainCard.width > old.mainCard.width + 0.5 || new.mainCard.height > old.mainCard.height + 0.5
  }

  /// Reduce Motion's hide (`heldHide`): the sidebar or strip, the right panel's card and the top bar's segments that `geo`
  /// takes away fade out where they show, nothing else changes, and once they're clear the root lays `geo` out at once. A safety turn ends it
  /// if the fade's end never comes (a layer gone mid-fade), so nothing waits on it for long.
  private func holdHide(to geo: ShellGeometry, fade: Animation) {
    heldHideTurns &+= 1
    let turn = heldHideTurns
    heldHide = (geo, turn)
    let release: @MainActor () -> Void = { [weak self] in
      guard let self, self.heldHide?.turn == turn else { return }
      self.heldHide = nil
      self.needsLayout = true
    }
    CATransaction.begin()
    CATransaction.setCompletionBlock { MainActor.assumeIsolated { release() } }
    topBar.fadeOutLeaving(geo, fade: fade)
    if let strip { strip.place(geo, motion: nil, fade: fade) } else { sidebar.place(geo, motion: nil, fade: fade) }
    // The right panel closing: its card fades out where it rests, its page kept meanwhile, as its slide out keeps it.
    if sideHost.onScreen, !(state.input.rightPanelWidth > 0 && !state.showHover && geo.sideCard != nil) {
      if !sideCard.isHidden { sideCardLeaving = true }
      sideHost.update(shown: false, motion: nil, mainMove: 0, fade: fade)
    }
    CATransaction.commit()
    // Developer mode's slowest motion plays the fade in 1.5 s.
    DispatchQueue.main.asyncAfter(deadline: .now() + max(2, fade.duration * 4)) { MainActor.assumeIsolated { release() } }
  }

  /// RootView's command modal layer: not while signed out, only in the active window (laid out below the top bar's
  /// bottom in `layoutShell`). Made on a change, never in a layout pass.
  private func updateModalLayer() {
    let wanted = !presence.requiresSignIn && presence.isActiveWindow ? app.commandSystem : nil
    if let system = wanted {
      if modalLayer == nil {
        let layer = ModalLayer(app: app, system: system)
        // Under the not-key dim: the dim lies over the command modals, after the backdrop's blend layers (seen in the
        // reference layer tree with a popover open over the import sheet). Under the toasts in the toast layer arm,
        // since the dim is; over them in `DEW_TOASTS_IN_ROOT`, where the toasts are in the root, under the modals. Put
        // under the toasts alone, the backdrop's color-burn and luminosity layers blended over the dim: an inactive
        // window with a sheet up came out 2 levels darker on the page and 4-8 on the sidebar.
        addSubview(layer, positioned: .below, relativeTo: keyDim)
        modalLayer = layer
      }
    } else if let layer = modalLayer {
      layer.removeFromSuperview()
      modalLayer = nil
    }
  }

  /// The shell's views (`shell`): the root's size, flipped as the root is, so their frames are the root's coordinates. It
  /// stands in for the root to them: a click on none of them goes on to the root, a layout one asks of it is the root's,
  /// and it is no accessibility element (the root stays one flat group of the shell's elements).
  final class ShellViews: NSView {
    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      autoresizingMask = [.width, .height]
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }

    /// The shell's views ask the root for a layout (`superview?.needsLayout = true`): it lays them out.
    override var needsLayout: Bool {
      get { super.needsLayout }
      set {
        super.needsLayout = newValue
        if newValue { superview?.needsLayout = true }
      }
    }

    /// Whether the root has a layout pass to run (a view in here reading `superview?.needsLayout` reads this one's).
    var rootNeedsLayout: Bool { superview?.needsLayout ?? needsLayout }
  }

  /// The not-key dim: gray 0.37 at 12 %, not hit.
  final class KeyDim: NSView {
    /// Its key changes and the ones that ran an opacity animation, every window's (UIRootAnimationScopeTests.swift's
    /// "the dim still fades").
    struct Counts { var changes = 0, fades = 0 }
    static var counts = Counts()

    /// After a key change set its opacity: counted, and as a fade if an opacity animation is on its layer now.
    func noteChange() {
      Self.counts.changes &+= 1
      if layer?.animationKeys()?.contains(where: { $0.hasPrefix("dew.opacity") }) == true { Self.counts.fades &+= 1 }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      // color: the not-key dim's gray, a veil over the whole window
      layer?.backgroundColor = NSColor(white: 0.37, alpha: 0.12).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// A card as it casts the levitation shadow (`PaneCard.shadowCard`): its outline 1 pt inside `card`, covered up to
  /// the page's corner, which is concentric with the outline and so a touch sharper.
  static func shadowCard(card: CGRect, cornerRadius: CGFloat) -> CardShadow.Card {
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    return CardShadow.Card(rect: card.insetWithin(dx: inset, dy: inset), cornerRadius: cornerRadius,
                               coverRadius: max(0, cornerRadius - inset))
  }

  /// What the shell lays out from (RootView's `input(size:)` and what its body reads), read outside layout and compared as
  /// a whole: a write of the same value (a page running) lays the shell out no more.
  struct ShellState: Equatable {
    /// RootView's `input(size:)` with no window size and no notch: the layout pass puts in its own size and screen.
    var input: ShellGeometry.Input
    /// The top bar's shift on a screen with a notch (`input` has the one without).
    var topBarShiftWithNotch: CGFloat
    /// The side card shows a page (else a side view: home, downloads, extensions…).
    var sideShowsPage: Bool
    /// Another side view in the same place (Home to Downloads): the same geometry, other content to place.
    var sideViewType: SideViewType
    var showHover: Bool
    /// A closed cheat sheet stays in the window (`SidePaneCard.keepsClosed`): the close parks it at once.
    var keepsSideClosed: Bool
    /// The panel's width when it opens (`RightPanelState.openWidth`): where the side card rests while it's closed.
    var openWidth: CGFloat
    /// The width is a divider drag crossing the minimum (`RightPanelState.dividerCrossed`).
    var dividerCrossed: Bool
    var focusMode: Bool
    var colorScheme: ColorSchemeSetting
    var incognito: Bool
    var peek: Bool
    var showsStandInDesktop: Bool
    /// The sidebar is shown, not only held out by a drag or a popover (`LayoutState.showLeftPanel`): the floating panel
    /// takes its resize divider then.
    var sidebarShown: Bool

    @MainActor init(_ app: AppState) {
      input = .shell(of: app, windowSize: .zero, hasNotch: false)
      topBarShiftWithNotch = app.layout.shiftTopBarAmount(hasNotch: true)
      sideShowsPage = PaneToolbarTint.sideShowsPage(app)
      sideViewType = app.rightPanel.sideViewType
      showHover = app.rightPanel.showHover
      keepsSideClosed = SidePaneCard.keepsClosed(app)
      openWidth = app.rightPanel.openWidth
      dividerCrossed = app.rightPanel.dividerCrossed
      focusMode = app.focus.focusMode
      colorScheme = app.effectiveTheme.setting
      incognito = app.palette.incognito
      peek = ModalLayerPeek.peekShown(app)
      showsStandInDesktop = app.showsStandInDesktop
      sidebarShown = app.layout.showLeftPanel
    }

    /// RootView's `input(size:)` for a window of `size` on the main screen (not observed: a layout pass may ask).
    @MainActor func input(size: CGSize) -> ShellGeometry.Input {
      var input = self.input
      input.windowSize = size
      if NSScreen.main?.safeAreaInsets.top ?? 0 > 0 { input.topBarShift = topBarShiftWithNotch }
      return input
    }
  }

  /// What's in the shell's place or over it (RootView's account gate and its command modals), read the same way.
  struct Presence: Equatable {
    var requiresSignIn: Bool
    var showsWelcomeCard: Bool
    var isActiveWindow: Bool
    var commandSystem: ObjectIdentifier?
    var onboarding: ObjectIdentifier?

    @MainActor init(_ app: AppState) {
      // No server (`app.backend` nil): no account, so no sign-in card.
      requiresSignIn = app.backend != nil && app.requiresSignIn
      showsWelcomeCard = requiresSignIn || app.onboarding != nil
      isActiveWindow = app.isActiveWindow
      commandSystem = app.commandSystem.map { ObjectIdentifier($0) }
      onboarding = app.onboarding.map { ObjectIdentifier($0) }
    }
  }

  /// What RootView's `animationWrapper(_:value:)`s watch, for the shell's geometry.
  struct ImplicitKeys: Equatable {
    var sidebarVisible: Bool
    var sidebarDocked: Bool
    var rightPanelWidth: CGFloat
    /// The width is a divider drag crossing the minimum (`RightPanelState.dividerCrossed`).
    var dividerCrossed: Bool
    var peek: Bool

    init(_ state: ShellState) {
      sidebarVisible = state.input.sidebarVisible
      sidebarDocked = state.input.sidebarDocked
      rightPanelWidth = state.input.rightPanelOverlay ? 0 : state.input.rightPanelWidth
      dividerCrossed = state.dividerCrossed
      peek = state.peek
    }
  }

  /// A focus-mode toggle's hold: at least 0.6 s (`MainWindow.focusMotionHold`), and until `focusMotionTail`
  /// (0.1 s) after the motion's last frame. A root that lays out on every frame of its spring keeps the shell moving
  /// 0.1 s more at each layout (`MainWindow.noteShellLayout`), so its hold ends 0.1 s after the spring's last frame
  /// (~640 ms + 0.1 on a test Mac). This root lays out once per change and Core Animation draws the frames (a
  /// `CASpringAnimation` for its settling time, `Animation.caAnimation`), so no layout marks the last frame: the
  /// spring's end does, and the same tail follows it (without it the hold stops at the last frame, ~0.1 s early).
  /// Counted from the commit that starts the motion (`focusHoldTurn`), not from the change.
  /// `DEW_FOCUS_SETTLE_OLD=1`: the old 1.4 s guess, exactly, from the change.
  static func focusMotionHold(_ motion: Animation?) -> TimeInterval {
    guard !MainWindow.focusSettlesOld, let motion else { return MainWindow.focusMotionHold }
    return max(MainWindow.focusMotionHold, motion.duration + MainWindow.focusMotionTail)
  }

  /// RootView's transaction for the shell: a changed value's implicit animation takes over the change's own (`fastSnap`
  /// for the sidebar shown or docked and the split's width; the inner one wins when several change), unless the change
  /// disables animations; a focus-mode toggle keeps its own curve over them all (`withFocusModeToggle`: slowSmooth, or the
  /// sidebar toggle's fastSnap). A divider drag crossing the minimum
  /// (`ImplicitKeys.dividerCrossed`) takes the interactive spring, though the drag disables animations.
  static func implicitMotion(_ motion: Animation?, flags: AnimationTransaction.Flags, old: ImplicitKeys, new: ImplicitKeys) -> Animation? {
    if flags.contains(.focusModeToggle) { return motion }
    // Under the minimum the panel springs shut, back over it springs open to the pointer, on the design system's
    // interactive spring (keyed on the drag's mark: the change itself is a plain write, rule 12). The resizes that follow
    // are plain and leave it running (`dividerSpringEnd`).
    if old.rightPanelWidth != new.rightPanelWidth, new.dividerCrossed { return AnimationPolicy.app(.interactiveSpring()) }
    if flags.contains(.disablesAnimations) { return motion }
    // The Peek's spring is the shadow's own (`layoutShell`) and the cards' (`PageCard.place`), not the shell's.
    if old.sidebarVisible != new.sidebarVisible || old.sidebarDocked != new.sidebarDocked || old.rightPanelWidth != new.rightPanelWidth {
      return AnimationPolicy.app(.fastSnap)
    }
    return motion
  }

  /// The change shows, hides or docks the sidebar, opens or closes the right panel, or turns Focus on or off: what Reduce
  /// Motion turns into a crossfade (`Motion.sidebarChange`).
  static func movesPanels(old: ShellState, new: ShellState) -> Bool {
    old.input.sidebarVisible != new.input.sidebarVisible || old.input.sidebarDocked != new.input.sidebarDocked
      || old.focusMode != new.focusMode || ImplicitKeys(old).rightPanelWidth != ImplicitKeys(new).rightPanelWidth
  }

  /// RootView's `ShellMotionKey`: what a shell motion changes (sidebar shown / docked, the split's width, the top bar
  /// shown, focus mode).
  struct MotionKey: Equatable {
    var sidebarVisible: Bool
    var sidebarDocked: Bool
    var rightWidth: CGFloat
    var topBarVisible: Bool
    var focus: Bool

    init(_ state: ShellState) {
      sidebarVisible = state.input.sidebarVisible
      sidebarDocked = state.input.sidebarDocked
      rightWidth = state.input.rightPanelOverlay ? 0 : state.input.rightPanelWidth
      topBarVisible = state.input.topBarVisible
      focus = state.focusMode
    }
  }

  // MARK: State (RootView's modifiers)

  /// The shell state's observation (`observeState`); its `flags` give the change's transaction.
  private var stateObservation: StateObservation?

  /// A focus toggle's hold waits for the layout that submits its motion (`layoutShell`, with `nextMotion`): the change
  /// holds from its own time, but the spring starts only when that layout's transaction commits, which a busy turn or a
  /// hidden window (its layout waits until it's shown) can put well after.
  private var pendingFocusHold = false
  /// The hold the layout submitted (the longest, with toggles overlapping), waiting for the commit that starts it.
  private var submittedFocusHold: TimeInterval?
  /// Submitted after this turn's commit (a layout run after `focusHoldCommit` saw it): the next commit starts it, so
  /// the wake's `afterWaiting` is too early for it.
  private var submittedFocusHoldWaits = false
  /// `focusHoldCommit` last ran after a commit (`beforeWaiting` / `exit`) and the run loop hasn't slept since.
  private var focusHoldCommitSeen = false
  /// Runs after the main run loop's Core Animation commit, from the toggle until its hold is armed
  /// (`watchFocusHoldCommit`).
  private var focusHoldCommit: CFRunLoopObserver?

  /// Watches the main run loop for the commit that starts a pending focus motion: an observer at order 2,000,001 on
  /// `beforeWaiting` and `exit`, after Core Animation's commit at 2,000,000 (as `AppState.syncEngineVisibilityAfterCommit`
  /// relies on), and on `afterWaiting`, which only follows a `beforeWaiting` pass, so its commit. Set at the toggle,
  /// before the layout, so a hidden window's layout when it's shown is caught in its own turn, right after its commit;
  /// one made during the turn misses that turn's pass (CFRunLoop takes a pass's observers as it starts), so the layout
  /// wakes the run loop and the hold is armed as it wakes, before any timer, the hold's own end included.
  private func watchFocusHoldCommit() {
    guard focusHoldCommit == nil else { return }
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      | CFRunLoopActivity.afterWaiting.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_001) { [weak self] observer, activity in
      MainActor.assumeIsolated {
        guard let self else {
          CFRunLoopObserverInvalidate(observer)
          return
        }
        self.focusHoldTurn(activity)
      }
    }
    guard let observer else { return }
    focusHoldCommit = observer
    focusHoldCommitSeen = false
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  /// The layout submits the focus motion: its hold is armed after the commit that starts it (`focusHoldTurn`).
  private func submitFocusHold(_ seconds: TimeInterval) {
    submittedFocusHold = max(submittedFocusHold ?? 0, seconds)
    if focusHoldCommitSeen { submittedFocusHoldWaits = true }
    watchFocusHoldCommit()
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  /// After a commit: the submitted hold runs `seconds` from now, so to at least the commit (the springs' begin time) plus
  /// their settling time, the motion's last frame. A later deadline wins (`holdCursorRects` only extends), so overlapping
  /// toggles keep the latest one's end; a hold already over (a hidden window shown later) starts again, with the pages'
  /// engine windows. Not in the layout: the hold's callbacks reach the engine. A window closed, or no longer this root's,
  /// starts nothing (`MainWindow.close` ended its holds).
  private func focusHoldTurn(_ activity: CFRunLoopActivity) {
    guard let window = window as? MainWindow, window.contentView === self, !app.isClosed else { return endFocusHoldWatch() }
    let afterWait = activity == .afterWaiting
    focusHoldCommitSeen = !afterWait
    guard let seconds = submittedFocusHold else {
      if !pendingFocusHold { endFocusHoldWatch() }
      return
    }
    if afterWait, submittedFocusHoldWaits { return }
    submittedFocusHold = nil
    submittedFocusHoldWaits = false
    window.holdCursorRects(for: seconds, tail: MainWindow.focusMotionTail)
    if !pendingFocusHold { endFocusHoldWatch() }
  }

  private func endFocusHoldWatch() {
    pendingFocusHold = false
    submittedFocusHold = nil
    submittedFocusHoldWaits = false
    focusHoldCommitSeen = false
    guard let observer = focusHoldCommit else { return }
    focusHoldCommit = nil
    CFRunLoopObserverInvalidate(observer)
  }

  private func observeState() {
    let app = self.app
    // What the geometry reads: a change lays the shell out again, under the change's animation, or RootView's implicit
    // ones (`implicitMotion`).
    // Stored on self, not in a local the closure captures: a local kept the observation (and this window's AppState)
    // alive after the window closed.
    stateObservation = StateObservation(value: { ShellState(app) }, onChange: { [weak self] new, motion in
      guard let self else { return }
      let old = self.state
      self.state = new
      let now = CACurrentMediaTime()
      let widthMoved = ImplicitKeys(old).rightPanelWidth != ImplicitKeys(new).rightPanelWidth
      self.nextMotion = Self.implicitMotion(motion, flags: self.stateObservation?.flags ?? [], old: ImplicitKeys(old), new: ImplicitKeys(new))
      // Reduce Motion: the sidebar's and the right panel's moves (shown, hidden, docked, opened, closed, Focus) become a
      // crossfade, the cards at their places at once (design rule M7). Read on every change, so switching it in System Settings counts from the next one.
      self.nextFade = nil
      // Not a divider drag between the cards: it follows the pointer (and springs on crossing the panel's minimum).
      if Self.movesPanels(old: old, new: new), !(widthMoved && app.rightPanel.dividerDragging) {
        (self.nextMotion, self.nextFade) = Motion.sidebarChange(self.nextMotion, reduceMotion: Motion.reduceMotion)
      }
      // A page dragged over the page area: the page there keeps its size while its card slides over and back, and takes
      // the narrower one once, at the drop. The page let go fades in over the empty place, which is where it opens.
      if old.showHover != new.showHover {
        self.mainCard.holdsPage = new.showHover
        if new.showHover {
          self.sidePlace.paint(app.palette.levels.background2Glass)
        } else if !old.input.rightPanelOverlay, !widthMoved, new.input.rightPanelWidth > 0, self.nextMotion == nil {
          self.nextFade = AnimationPolicy.app(.easeOut(duration: 0.24))
        }
      }
      if widthMoved, new.dividerCrossed { self.dividerSpringEnd = now + (self.nextMotion?.duration ?? 0) }
      // Set by every change that moves something (a width, or anything with a motion), so a later one in the same turn
      // (a ⌘→ after a drag event) never inherits it; one that moves nothing leaves it as the change before set it.
      if widthMoved || self.nextMotion != nil || self.nextFade != nil {
        self.nextLeavesMotionsRunning = widthMoved && self.nextMotion == nil && app.rightPanel.dividerDragging && now < self.dividerSpringEnd
      }
      // RootView's `onChange(of: ShellMotionKey)`: the shell is about to move, so the window holds its cursor rects and
      // the pages' engine windows until it has settled (`MainWindow.holdCursorRects`); not for the divider dragged.
      let shellMotion = MotionKey(old), moved = MotionKey(new)
      if moved != shellMotion, AnimationPolicy.app.enabled {
        var widthOnly = moved
        widthOnly.rightWidth = shellMotion.rightWidth
        if !(app.rightPanel.dividerDragging && widthOnly == shellMotion) {
          if shellMotion.focus != moved.focus {
            // A focus toggle holds until its motion's own end, then while the shell lays out, with a short tail
            // (`MainWindow.focusMotionHold`/`focusMotionTail`), not the old 1.4 s guess (`DEW_FOCUS_SETTLE_OLD=1` brings it
            // back exactly).
            // The app: the hold starts now and is armed again right after the commit that starts the spring
            // (`pendingFocusHold`, `watchFocusHoldCommit`); the old switch keeps the old guess from now alone.
            (self.window as? MainWindow)?.holdCursorRects(for: Self.focusMotionHold(self.nextMotion ?? self.nextFade), tail: MainWindow.focusMotionTail)
            if !MainWindow.focusSettlesOld, self.window is MainWindow {
              self.pendingFocusHold = true
              self.watchFocusHoldCommit()
            }
          } else {
            // The top bar alone (its top-edge reveal, auto-hide): the window stays movable from the strip as it comes.
            var barOnly = moved
            barOnly.topBarVisible = shellMotion.topBarVisible
            (self.window as? MainWindow)?.holdCursorRects(for: 0.6, holdsMoves: barOnly != shellMotion)
          }
        }
      }
      if old.showsStandInDesktop != new.showsStandInDesktop { self.updateStandInDesktops() }
      if old.input.stripAtTop != new.input.stripAtTop || old.input.stripAtBottom != new.input.stripAtBottom { self.updateSidebarKind() }
      self.prepareSideView()
      self.needsLayout = true
    })
    // The not-key dim, faded in and out on the 0.2 s curve (`KeyWindowDim` + `keyWindowFade`); the custom
    // stoplights (`TrafficLights`) and the toast layer (`Toasts`) fade on the same curve themselves. Nothing
    // else in the root re-runs on a key change: the shell's state doesn't read it, so no root layout either.
    // `AppState.rootAnimationsWhole` (`DEW_ROOT_ANIMATIONS_WHOLE=1`, or `DEW_TOASTS_IN_ROOT=1` and the switches below
    // it): the old whole-root way, where a key change re-rendered the root: the root reads its state again and lays
    // the shell out once more, as RootView's body did. Off while the first-launch intro plays (`showsInactiveDim`,
    // since a macOS prompt taking the keyboard mid-intro would dim the card's glass and mark); in at its end.
    keyDim.layer?.opacity = app.showsInactiveDim ? 1 : 0
    keyDim.isHidden = !app.showsInactiveDim
    observations.append(StateObservation(value: { app.showsInactiveDim }, changed: { [weak self] _ in
      guard let self else { return }
      let dim = app.showsInactiveDim
      self.keyDimFadeGeneration &+= 1
      let generation = self.keyDimFadeGeneration
      if dim { self.keyDim.isHidden = false }
      let fade = AnimationPolicy.app(.easeInOut(duration: 0.2))
      LayerMotion.set(self.keyDim.layer!, "opacity", to: dim ? 1 : 0, animation: fade)
      self.keyDim.noteChange()
      if !dim {
        let wait = fade?.duration ?? 0
        if wait <= 0 {
          self.keyDim.isHidden = true
        } else {
          DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
              guard let self, self.keyDimFadeGeneration == generation, !self.app.showsInactiveDim else { return }
              self.keyDim.isHidden = true
            }
          }
        }
      }
      if AppState.rootAnimationsWhole {
        RootView.noteBody()
        self.state = ShellState(app)
        self.nextMotion = AnimationPolicy.app(.easeInOut(duration: 0.2))
        self.needsLayout = true
      }
    }))
    // Signed in or out, setting up, the active window, the command system: what's in the shell's place and over it.
    observations.append(StateObservation(value: { CardStepBack.card(app) }, changed: { [weak self] _ in
      self?.stepBack(CardStepBack.card(app))
    }))
    observations.append(StateObservation(value: { Presence(app) }, changed: { [weak self] _ in
      guard let self else { return }
      self.presence = Presence(app)
      self.updateStandInDesktops()
      self.updatePresence()
      self.needsLayout = true
    }))
    // PaletteInputs: RootView's `.onChange(of:)`s, which act on a changed value only. An observation fires on every write
    // (a page re-measuring the same colors while it runs: Speedometer), and each palette update then laid the shell and
    // its rows out again and committed them (a trace: 22 % more commits, each 3× as heavy). Value-compared: a
    // write of the same inputs (a load end clearing a clear accent, a favicon or focus written again) does nothing.
    observations.append(StateObservation(value: { PaletteWatch(app) }, changed: { _ in app.updatePalette() }))
    // The floating sidebar's panel covers the pages while it's out (`updateMouseShield`), however it came or went: the
    // edge, ⌘S, the toolbar's button, the resize handle's double-click, an extension or a rename revealing it (RootView's
    // `SidebarShieldKey` onChange). A path that changed it without asking left the pages ignoring the pointer.
    observations.append(StateObservation(value: { SidebarShieldKey(shown: app.layout.showLeftPanel, floating: app.layout.leftPanelFloatingEnabled) },
                                        changed: { _ in app.updateMouseShield() }))
    // DisplayedTabsTriggers.
    observations.append(StateObservation(read: {
      _ = app.currentWorkspace?.primaryTab?.id
      _ = app.activeFavorite?.id
    }, changed: { _ in
      // A page sent across (to the side, or the main pane's own back) changes both panes now: it isn't going away, and
      // the pane it left showing it meanwhile would keep it from the other (`paneShowsPageSentAcross`).
      if app.displayedPrimaryTab !== app.mainPaneTab { app.refreshDisplayedTabs(immediately: app.paneShowsPageSentAcross) }
    }))
    // The side page or side view opening or changing: shown on the next turn; a close keeps the debounce
    // (`refreshSidePane`; DEW_SIDE_PAGE_DEBOUNCE=1 = the 100 ms path, inside it). One call for changes in one
    // turn: a second within 0.1 s finds the first's next-turn refresh pending.
    observations.append(StateObservation(value: { SidePaneWatch(app) }, changed: { _ in app.refreshSidePane() }))
    var workspaceID = app.currentWorkspace?.id
    observations.append(StateObservation(read: { _ = app.currentWorkspace?.id }, changed: { _ in
      guard app.currentWorkspace?.id != workspaceID else { return }
      workspaceID = app.currentWorkspace?.id
      guard app.lastEffectsWorkspaceSwitchCount != app.library.workspaceSwitchCount else { return }
      app.refreshDisplayedTabs(immediately: true)
    }))
    // The window's title, HTML full screen, the mouse shield.
    app.updateWindowTitle()
    observations.append(StateObservation(read: { _ = app.currentWorkspace?.displayTitle }, changed: { _ in app.updateWindowTitle() }))
    observations.append(StateObservation(read: { _ = app.htmlFullscreenChanges }, changed: { _ in app.updateHTMLFullscreen() }))
    observations.append(StateObservation(read: { _ = app.cards.windowTop?.id }, changed: { _ in app.updateMouseShield() }))
    // Signed in or out (RootView's `onChange(of: isSignedIn)`).
    observations.append(StateObservation(read: { _ = app.backend?.account.isSignedIn }, changed: { _ in
      guard app.enforcesAccountGate else { return }
      if app.isActiveWindow { app.commandSystem?.env.modals.dismiss() }
      // The window's own cards (centered and corner), and what its shown pages ask (their pop-ups stay with
      // them: `PageCards`).
      app.cards.dismissAllInWindow()
      if app.requiresSignIn {
        for tab in app.effects.miniWindowTabs { app.effects.miniWindows.close(tabID: tab.id) }
      }
      app.refreshDisplayedTabs(immediately: true)
    }))
    // The window's appearance (RootView's `preferredColorScheme`).
    observations.append(StateObservation(read: { [weak self] in _ = self?.colorScheme }, changed: { [weak self] _ in
      self?.applyAppearance()
    }))
  }

  /// What's in the shell's place and over it, made and gone on a change (never in a layout pass): the sign-in card (then
  /// the setup card) and the command modal layer.
  private func updatePresence() {
    // The welcome cards are made at their own Text size (Default while signed out): the gate's watch
    // (`AppServices.followTextSize`) can run after this, in the same turn.
    DewType.apply(app.services.shownTextSize)
    if presence.requiresSignIn {
      if signInCard == nil {
        let card = SignInCard(app: app)
        card.frame = bounds
        addSubview(card, positioned: .below, relativeTo: toastsView)
        signInCard = card
      }
    } else if let card = signInCard {
      card.removeFromSuperview()
      signInCard = nil
    }
    if presence.showsWelcomeCard, !presence.requiresSignIn, let onboarding = app.onboarding {
      if setupCard?.system !== onboarding {
        setupCard?.removeFromSuperview()
        let card = onboarding.setupView(app: app, cornerRadius: state.input.windowCornerRadius)
        card.frame = bounds
        // Under the command modals (they show over the setup).
        let above: NSView = modalLayer ?? toastsView
        addSubview(card, positioned: .below, relativeTo: above)
        setupCard = card
      }
    } else if let card = setupCard {
      card.removeFromSuperview()
      setupCard = nil
    }
    // With the card, in the same turn: not in a layout pass, which Reduce Motion's held hide can put off until its fade
    // ends, the shell showing around a new card or out of sight after the card went meanwhile.
    shell.isHidden = presence.showsWelcomeCard
    updateModalLayer()
  }

  /// The sign-in card (then the setup card) over the stand-in desktop, the shell out of sight under it (`updatePresence`);
  /// the shell back once signed in and set up. Only `shell` hides: the views in it keep the hidden state each set itself
  /// (a closed side panel, an unopened menu, an idle drop target stay hidden; the corner, made on demand, comes back), and
  /// what lies outside it stays as it is: the desktop picture and the stand-in desktops under the cards, the command
  /// modals over the setup, the not-key dim and the toasts.
  private func placeWelcomeCard() {
    signInCard?.frame = bounds
    setupCard?.cornerRadius = state.input.windowCornerRadius
    setupCard?.frame = bounds
  }

  private var colorScheme: ColorScheme {
    let palette = app.palette
    guard app.showsWelcomeCard else { return palette.resolvedColorScheme }
    switch palette.setting {
    case .light: return .light
    case .dark: return .dark
    case .system, .magic: return palette.systemIsDark ? .dark : .light
    case .custom: return palette.customTheme.appearance.isDark(systemIsDark: palette.systemIsDark) ? .dark : .light
    }
  }

  /// The window's views given its new light or dark ahead of the window itself (`applyAppearance`), to give back once it
  /// has it.
  private var appearanceMarks: [NSView] = []
  private var pendingWindowAppearance: ScheduledWork?

  /// The window's light or dark. Its views take a new one at once, in this turn's commit with what changed with it (a
  /// swipe's page and its colors), and the window itself right after that commit: AppKit's work for the window's own
  /// appearance (about 12 ms on an M1, however many of its views already show it) held back the frame that shows the
  /// page. The views take it through the frame view's children (the content and the title bar) that have none of their
  /// own, and give it back once the window has it. Read the views' look with `NSWindow.shownAppearance`.
  private func applyAppearance() {
    guard let window else { return }
    let next = colorScheme.appearance
    pendingWindowAppearance?.cancel()
    pendingWindowAppearance = nil
    guard window.isVisible, window.appearance?.name != next?.name, let frame = window.contentView?.superview else {
      window.appearance = next
      giveBackAppearanceMarks()
      return
    }
    let shown = next ?? NSApp.effectiveAppearance
    for view in appearanceMarks { view.appearance = shown }
    for view in frame.subviews where view.appearance == nil {
      view.appearance = shown
      appearanceMarks.append(view)
    }
    pendingWindowAppearance = ScheduledWork.afterCommit { [weak self] in
      guard let self else { return }
      self.pendingWindowAppearance = nil
      self.window?.appearance = next
      self.giveBackAppearanceMarks()
    }
  }

  private func giveBackAppearanceMarks() {
    for view in appearanceMarks { view.appearance = nil }
    appearanceMarks.removeAll()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    applyAppearance()
    clearContentMinimumSize()
    installMaxGlassWallpaperSoon()
    followIntroForWallpaper()
    scheduleNewPagePrewarm()
  }

  private var searchFrostPrewarmed: (art: String, size: CGSize)?

  /// The New Page's own search shows the picture's frost from its first frame, inside its glass. The main card's frost
  /// is worked out off the main thread once the window settles, and again for a new picture or size, so ⌘T finds it
  /// kept. Its blur on a miss is off the main thread too (`NewPage.searchGlass`).
  func prewarmSearchFrost() {
    guard let window, !app.isClosed else { return }
    let look = NewPageLook.look(app.palette)
    guard let art = look.art else { return }
    let rect = convert(mainCard.bounds, from: mainCard)
    let titleBar = bounds.height - window.contentLayoutRect.maxY
    let reach = max(0, min(rect.minY, titleBar)).rounded()
    let box = CGSize(width: mainCard.bounds.width, height: mainCard.bounds.height + reach)
    guard box.width > 0, box.height > 0, searchFrostPrewarmed.map({ $0.art != art || $0.size != box }) ?? true else { return }
    searchFrostPrewarmed = (art, box)
    let space = window.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    NewPage.prewarmSearchFrost(look: look, box: box, scale: window.backingScaleFactor, space: space)
  }

  /// The New Page's search frost is worked out once the window has settled (`prewarmSearchFrost`).
  private func scheduleNewPagePrewarm() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in MainActor.assumeIsolated { self?.prewarmSearchFrost() } }
  }

  /// The root sets the window's `contentMinSize` to 0 × 0 once it's in the window; `MainWindow`
  /// floors any content minimum at `Metrics.windowMinSize` (600 × 380), so the window stops there. `DEW_WINDOW_MIN=1`
  /// skips the write (the controller's own minimum, the same floor).
  static let keepsWindowMinimum = ProcessInfo.processInfo.environment["DEW_WINDOW_MIN"] == "1"

  private func clearContentMinimumSize() {
    guard let window, !Self.keepsWindowMinimum else { return }
    window.contentMinSize = .zero
  }

  /// The desktop picture left out while the first-launch intro plays and back as it ends (RootView's
  /// `app.signInIntro == nil` on `MaxGlassWallpaperBackground` and `maxGlassWallpaperWindow`): the
  /// window stays see-through (the intro makes it so) and the glass is live; the glass views arrange again.
  private var introWallpaperObservation: StateObservation?
  private func followIntroForWallpaper() {
    guard introWallpaperObservation == nil, window != nil else { return }
    let app = self.app
    introWallpaperObservation = StateObservation(value: { app.signInIntro != nil }, changed: { [weak self] _ in
      guard let self else { return }
      if app.signInIntro != nil {
        guard let wallpaper = self.maxGlassWallpaper else { return }
        wallpaper.removeFromSuperview()
        self.maxGlassWallpaper = nil
        if let window = self.window { NotificationCenter.default.post(name: MaxGlassWindows.backingDidChange, object: window) }
      } else {
        self.installMaxGlassWallpaperSoon()
      }
    })
  }
}

extension AppState {
  /// The main pane's page the next refresh shows (`refreshDisplayedTabs`' apply) isn't the one shown yet, and nothing
  /// holds the panes (a swipe chain, a closed window). (`RootView.catchUpForCommandBar`).
  var mainPaneBehind: Bool {
    guard !isClosed, presentationHold == nil else { return false }
    return displayedPrimaryTab !== mainPaneTab
  }

  /// A pane's page as the next refresh shows it (`refreshDisplayedTabs`' apply) is a blank New Page not shown yet (⌘T
  /// reusing the one the list kept: `goToTab` shows it next turn), and nothing holds the panes. Only for ⌘T's bar
  /// (`RootView.catchUpForCommandBar`): a target that isn't a blank New Page (j's debounced switch) waits for its own
  /// refresh. Only when that refresh is due next turn (`nextTurnRefreshPending`): a reuse asked within 0.1 s of the
  /// last switch is debounced on purpose (`refreshDisplayedTabs` turns its next turn into the 100 ms wait), so the page
  /// j went to stays under the bar until then.
  var freshNewPageBehind: Bool {
    guard !isClosed, presentationHold == nil, nextTurnRefreshPending else { return false }
    let main = mainPaneTab, side = splitScreenShowsSideTab ? sidePaneTab : nil
    return (displayedPrimaryTab !== main && main?.isFreshNewPage == true)
      || (displayedSecondaryTab !== side && side?.isFreshNewPage == true)
  }

  /// Shows the panes' pages now, as `newPage` shows ⌘T's new one (`immediately`; the pages left behind hide their engine
  /// views after the window's commit), so ⌘T's bar puts its reused New Page in its first commit. A next-turn refresh
  /// already asked for then does nothing (`nextTurnRefreshPending` is cleared). Called only when
  /// `freshNewPageBehind`.
  func settlePanes() {
    refreshDisplayedTabs(immediately: true, engineAfterCommit: true)
  }
}
