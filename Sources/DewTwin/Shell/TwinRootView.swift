import AppKit
import DewCore

/// The twin's window root (RootView.swift's, in AppKit and Core Animation): the frame, the page
/// cards, and the state plumbing RootView's modifiers did (the palette's inputs, the panes' pages, the window's title and
/// appearance). Laid out from `ShellGeometry`, as RootView is.
///
/// Built so far: the frame, the cards' shadow, the page cards with their bands, the split's side
/// views (the cheat sheet) and handle, the top bar, the docked sidebar, and RootView's implicit animations of the shell.
/// What isn't built yet says so (`TwinStub`).
@MainActor
final class TwinRootView: NSView {
  let app: AppState
  private let frameBackground: TwinFrameBackground
  /// The stand-in desktops (snapshots and tests only) exist only while they show: the setup one holds the Mac's
  /// wallpaper, and made up front it was rasterised in the window's first commit even hidden (a traced launch:
  /// 1.4 s and a 6016 × 6016 half-float image, every launch).
  private var standInDesktop: TwinStandInDesktop?
  /// Under the sign-in and setup card instead (RootView's `SetupStandInDesktop`).
  private var setupDesktop: TwinSetupStandInDesktop?
  /// Incognito's fig line round the window, on the frame under the cards (RootView's `IncognitoWindowOutline`).
  private let incognitoOutline = TwinIncognitoWindowOutline()
  private let cardShadow = TwinCardShadow()
  private let mainCard: TwinPageCard
  private let topBar: TwinTopBar
  /// The agent's glow round the page cards it acts on, over the top bar (`AgentEdgeGlows`).
  private let agentGlows: TwinAgentEdgeGlows
  private let agentLabels: TwinAgentEdgeLabels
  private let sidebar: TwinSidebar
  /// Split screen: the side page's card, or the side view on its panel glass (SidePaneCard).
  private let sideCard: TwinPageCard
  private let sidePanel: TwinPanelGlass
  private let sideViews: TwinSideViews
  /// Hover mode: where a dragged main page opens the split screen.
  private let splitDropTarget: TwinSplitDropTarget
  private let splitHandle: TwinSplitHandle
  /// The override key's dim over the main and side holes, over the cards, under the top bar (RootView's `OverrideDimView`s).
  private let mainDim: TwinOverrideDim
  private let sideDim: TwinOverrideDim
  /// The command modals (⌘T), over the shell, in the active window (made when the command system is there).
  private var modalLayer: TwinModalLayer?
  /// The window not key: grey 0.37 at 12 % over everything (RootView's last layer).
  private let keyDim = KeyDim()
  private let toasts: TwinToasts
  /// While signed out the window is the sign-in card, in the shell's place (RootView's `showsWelcomeCard`).
  private var signInCard: TwinSignInCard?
  /// Signed in and setting up: the setup card, in the shell's place (RootView's `onboarding.view`).
  private var setupCard: TwinSetupView?
  /// The theme picker, over the shell, under the modals (RootView's `ThemePickerPanel`).
  private let themePicker: TwinThemePickerPanel
  /// The shell's own modals (a Peek, a page's question, a pop-up), under the command modals.
  private let shellModals: TwinShellModalLayer
  /// An extension's popup by its icon (group 3's layer; RootView's anchored popup layer): over the pages and the floating
  /// sidebar, under the modals.
  private let extensionPopups: NSView?
  private let sidebarDivider: TwinSidebarDivider
  /// RootView's `WorkspaceSwitcherHUD`, over the sidebar's place while the sidebar is hidden.
  private let workspaceSwitcher: TwinWorkspaceSwitcherHUD
  private var observations: [TwinObservation] = []
  /// The geometry last laid out, and the animation the next layout runs under (the change's transaction).
  private var geometry: ShellGeometry?
  private var nextMotion: Animation?
  /// The Peek's state the cards' shadow was last laid out for (its own `.animation(openSpring, value: peekShown)`).
  private var shadowPeek = false
  /// What the shell's geometry reads (`observeState`): a layout pass takes its pending change first (`fireNow`).
  private var geometryWatch: TwinObservation?

  init(app: AppState) {
    self.app = app
    frameBackground = TwinFrameBackground(app: app)
    mainCard = TwinPageCard(app: app, pane: .main)
    topBar = TwinTopBar(app: app)
    agentGlows = TwinAgentEdgeGlows(app: app)
    agentLabels = TwinAgentEdgeLabels(app: app)
    sidebar = TwinSidebar(app: app)
    sideCard = TwinPageCard(app: app, pane: .side)
    sidePanel = TwinPanelGlass(app: app)
    sideViews = TwinSideViews(app: app)
    splitDropTarget = TwinSplitDropTarget(app: app)
    splitHandle = TwinSplitHandle(app: app)
    mainDim = TwinOverrideDim(app: app, area: .main)
    sideDim = TwinOverrideDim(app: app, area: .side)
    sidebarDivider = TwinSidebarDivider(app: app)
    workspaceSwitcher = TwinWorkspaceSwitcherHUD(app: app)
    toasts = TwinToasts(app: app)
    shellModals = TwinShellModalLayer(app: app)
    extensionPopups = Group3Shell.anchoredPopupLayer(app: app)
    themePicker = TwinThemePickerPanel(app: app)
    super.init(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
    TwinRootView.announceOnce()
    wantsLayer = true
    addSubview(frameBackground)
    addSubview(incognitoOutline)
    addSubview(cardShadow)
    addSubview(mainCard)
    addSubview(sideCard)
    addSubview(sidePanel)
    addSubview(sideViews)
    addSubview(splitDropTarget)
    addSubview(mainDim)
    addSubview(sideDim)
    addSubview(topBar)
    addSubview(agentGlows)
    addSubview(agentLabels)
    addSubview(splitHandle)
    addSubview(sidebar)
    addSubview(sidebarDivider)
    addSubview(workspaceSwitcher)
    if let extensionPopups { addSubview(extensionPopups) }
    addSubview(themePicker)
    addSubview(shellModals)
    addSubview(toasts)
    addSubview(keyDim)
    observeState()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private static var announced = false
  private static func announceOnce() {
    guard !announced else { return }
    announced = true
    TwinBuild.announce()
    TwinCounts.startIfAsked()
  }

  /// What RootView's palette `.onChange(of:)`s compare.
  private struct PaletteWatch: Equatable {
    var pageColors: PageColors?
    var includesFavicon: Bool
    var colorScheme: ColorSchemeSetting
    var customTheme: CustomTheme
    var glass: Bool
    var incognito: Bool

    @MainActor init(_ app: AppState) {
      pageColors = app.displayedPageColors
      includesFavicon = app.paletteIncludesFaviconColor
      colorScheme = app.preferences.colorScheme
      customTheme = app.preferences.customTheme
      glass = app.frameIsGlass
      incognito = app.showsIncognito
    }
  }

  /// Under everything, made when one shows and gone when it doesn't (`standInDesktop`).
  private func placeStandInDesktops() {
    if app.showsStandInDesktop && !app.showsWelcomeCard {
      let view = standInDesktop ?? {
        let view = TwinStandInDesktop()
        addSubview(view, positioned: .below, relativeTo: nil)
        standInDesktop = view
        return view
      }()
      view.frame = bounds
    } else if let view = standInDesktop {
      view.removeFromSuperview()
      standInDesktop = nil
    }
    if app.showsStandInDesktop && app.showsWelcomeCard {
      let view = setupDesktop ?? {
        let view = TwinSetupStandInDesktop()
        addSubview(view, positioned: .below, relativeTo: nil)
        setupDesktop = view
        return view
      }()
      view.frame = bounds
    } else if let view = setupDesktop {
      view.removeFromSuperview()
      setupDesktop = nil
    }
  }

  // MARK: Layout

  /// Counted as today's root host counts its passes (`RootHostingView`), so the shell-perf trials read both the same.
  /// SwiftUI's default insertion (`.opacity`) on `motion`: from clear to full; at once without one.
  private static func fadeIn(_ view: NSView, motion: Animation?) {
    guard let layer = view.layer else { return }
    guard let motion else {
      TwinLayerMotion.set(layer, "opacity", to: 1, animation: nil)
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = 0
    CATransaction.commit()
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
  }

  /// With `DEW_LAUNCH_MARKS=1`, the first layout of the window says what it spent on each part (launch runs: the
  /// twin's ~1.3 s before its first window).
  private var timedFirstLayout = false

  override func layout() {
    let t0 = CACurrentMediaTime()
    if !timedFirstLayout, LaunchMarks.printing {
      timedFirstLayout = true
      timesSteps = true
      layoutShell()
      timesSteps = false
      LaunchMarks.took("twin.root.layoutShell", ms: (CACurrentMediaTime() - t0) * 1000)
      let parts: [(String, NSView?)] = [("frameBackground", frameBackground), ("mainCard", mainCard), ("sideCard", sideCard),
                                         ("sidePanel", sidePanel), ("sideViews", sideViews), ("topBar", topBar), ("sidebar", sidebar),
                                         ("sidebarDivider", sidebarDivider), ("workspaceSwitcher", workspaceSwitcher),
                                         ("extensionPopups", extensionPopups), ("themePicker", themePicker), ("shellModals", shellModals),
                                         ("toasts", toasts), ("agentGlows", agentGlows), ("agentLabels", agentLabels),
                                         ("splitHandle", splitHandle), ("splitDropTarget", splitDropTarget)]
      for (name, view) in parts {
        guard let view else { continue }
        let s = CACurrentMediaTime()
        view.layoutSubtreeIfNeeded()
        LaunchMarks.took("twin.root.\(name)", ms: (CACurrentMediaTime() - s) * 1000)
      }
      TwinLaunchTally.report()
    } else {
      layoutShell()
    }
    SidebarCellCounters.rootLayouts += 1
    SidebarCellCounters.rootLayoutMs += (CACurrentMediaTime() - t0) * 1000
    SwitchCost.add("layout.root", ms: (CACurrentMediaTime() - t0) * 1000)
    LaunchMarks.rootLaidOut()
  }

  /// While the first layout is timed (`DEW_LAUNCH_MARKS=1`): each step of `layoutShell` says what it took.
  private var timesSteps = false
  private func step(_ name: String, _ body: () -> Void) {
    guard timesSteps else { return body() }
    let s = CACurrentMediaTime()
    body()
    LaunchMarks.took("twin.shell.\(name)", ms: (CACurrentMediaTime() - s) * 1000)
  }

  private func layoutShell() {
    step("super") { super.layout() }
    // A layout pass forced earlier in the turn than the geometry's own update (another view's update laying the window
    // out) took the frames to their end with no animation, and the update then found nothing to move: the shell's
    // slides snapped. The pending change and its animation are taken here first.
    step("fireNow") { geometryWatch?.fireNow() }
    var geoMade: ShellGeometry!
    step("geometry") { geoMade = ShellGeometry(input(size: bounds.size)) }
    let geo: ShellGeometry = geoMade
    let motion = nextMotion
    nextMotion = nil
    geometry = geo
    step("standIn") { placeStandInDesktops() }
    frameBackground.frame = bounds
    // RootView's `focusGlass`: Magic + focus mode, not incognito, the sidebar and the top bar hidden.
    let focusGlass = app.focus.focusMode && app.preferences.colorScheme == .magic && !app.palette.incognito
      && !geo.input.sidebarVisible && !geo.input.topBarVisible
    step("frameBackground") { frameBackground.update(windowCornerRadius: app.layout.windowCornerRadius, focusGlass: focusGlass, motion: motion) }
    incognitoOutline.frame = bounds
    incognitoOutline.cornerRadius = app.layout.windowCornerRadius
    incognitoOutline.isHidden = !app.palette.incognito
    cardShadow.frame = bounds
    // SidePaneCard: the side page's card, or a side view on the panel glass; hover mode (a page dragged over) not built.
    let sideShowsPage = PaneToolbarTint.sideShowsPage(app)
    // RootView's `shadowCards`: behind a Peek the cards' shadow shrinks onto the cut-back cards.
    let peek = ModalLayerTwin.peekShown(app)
    var shadows = [Self.shadowCard(card: peek ? ShellGeometry.peekShrunk(geo.mainCard) : geo.mainCard, cornerRadius: geo.cornerRadius)]
    if let card = geo.sideCard, let content = geo.sideContent, !app.rightPanel.showHover {
      // `if let sideCard { SidePaneCard(…) }`: coming in, SwiftUI's default insertion: at its place, fading in on the
      // change's curve (it was shown at once: the first frame of a side panel or split opening already showed half the
      // move, the 120 Hz check).
      let cardComes = sideShowsPage && sideCard.isHidden
      let panelComes = !sideShowsPage && sidePanel.isHidden
      sideCard.isHidden = !sideShowsPage
      sidePanel.isHidden = sideShowsPage
      sideViews.isHidden = sideShowsPage
      if sideShowsPage {
        sideCard.place(card: card, content: content, cornerRadius: geo.cornerRadius, band: geo.toolbarBand, motion: cardComes ? nil : motion)
        if cardComes { Self.fadeIn(sideCard, motion: motion) }
        shadows.append(Self.shadowCard(card: peek ? ShellGeometry.peekShrunk(card) : card, cornerRadius: geo.cornerRadius))
      } else {
        sidePanel.cornerRadius = geo.cornerRadius
        TwinLayerMotion.set(sidePanel, frame: card, animation: panelComes ? nil : motion)
        shadows.append(TwinCardShadow.Card(rect: card, cornerRadius: geo.cornerRadius, coverRadius: geo.cornerRadius))
        sideViews.place(card: card, band: geo.toolbarBand, cornerRadius: geo.cornerRadius, motion: panelComes ? nil : motion)
        if panelComes {
          Self.fadeIn(sidePanel, motion: motion)
          Self.fadeIn(sideViews, motion: motion)
        }
      }
    } else {
      sideCard.isHidden = true
      sidePanel.isHidden = true
      sideViews.isHidden = true
    }
    // SidePaneCard's hover mode: the drop target over the side card's place, fading in and out.
    step("splitDropTarget") { splitDropTarget.show(app.rightPanel.showHover ? geo.sideCard : nil, cornerRadius: geo.cornerRadius) }
    // SplitHandleView: always laid out (off the window's edge while the panel is shut), between the cards and the bars.
    step("splitHandle") { splitHandle.place(handle: geo.handle, gutterWidth: ShellGeometry.handleColumn, motion: motion) }
    // RootView's `.animation(openSpring, value: peekShown)` is on the shadow alone: the rest of the shell keeps its curve.
    let shadowMotion = peek != shadowPeek
      ? AnimationPolicy.app(.spring(response: PeekSpring.response, dampingFraction: PeekSpring.dampingFraction)) : motion
    shadowPeek = peek
    step("cardShadow") { cardShadow.show(shadows, animation: shadowMotion) }
    step("mainCard") {
      mainCard.place(card: geo.mainCard, content: geo.mainContent, cornerRadius: geo.cornerRadius, band: geo.toolbarBand,
                     motion: motion)
    }
    // RootView's override dims: only in the active window with the command system, over each hole, clipped to the cards'
    // radius, on the shell's motion.
    let dims = app.isActiveWindow && app.commandSystem != nil
    mainDim.active = dims
    mainDim.place(geo.mainHole, cornerRadius: geo.cornerRadius, motion: motion)
    sideDim.active = dims && geo.sideHole != nil
    if let hole = geo.sideHole { sideDim.place(hole, cornerRadius: geo.cornerRadius, motion: motion) }
    step("topBar") { topBar.place(geo, motion: motion) }
    agentGlows.frame = bounds
    step("agentGlows") { agentGlows.place(main: geo.mainCard, side: sideShowsPage ? geo.sideCard : nil, cornerRadius: geo.cornerRadius) }
    agentLabels.frame = bounds
    step("agentLabels") { agentLabels.place(main: geo.mainCard, side: geo.sideCard, band: geo.toolbarBand) }
    step("sidebar") { sidebar.place(geo, motion: motion) }
    // SidebarResizeDivider: on the docked, shown sidebar's edge, below the top bar.
    sidebarDivider.isHidden = !(geo.input.sidebarDocked && geo.input.sidebarVisible)
    if !sidebarDivider.isHidden {
      sidebarDivider.place(x: geo.sidebar.maxX, top: geo.topBar.maxY, height: bounds.height - geo.topBar.maxY)
    }
    workspaceSwitcher.frame = bounds
    workspaceSwitcher.shellMotion = motion
    workspaceSwitcher.sidebarVisible = geo.input.sidebarVisible
    step("workspaceSwitcher") { workspaceSwitcher.layoutSubtreeIfNeeded() }
    workspaceSwitcher.shellMotion = nil
    step("welcomeCard") { placeWelcomeCard() }
    themePicker.isHidden = app.showsWelcomeCard
    themePicker.frame = bounds
    // ModalLayer: not while signed out.
    if let layer = extensionPopups as? TwinExtensionAnchoredPopupLayer {
      layer.isHidden = app.requiresSignIn
      layer.frame = bounds
      layer.topBarBottom = geo.topBar.maxY
    }
    shellModals.isHidden = app.requiresSignIn
    if !app.requiresSignIn { step("shellModals") { shellModals.place(geo) } }
    step("modalLayer") { placeModalLayer(geo) }
    // ToastStackView, over the modal layer, under the not-key dim.
    step("toasts") { toasts.place(size: bounds.size) }
    keyDim.frame = bounds
    if ShellPerfCounters.enabled { ShellPerfCounters.touch() }
    step("noteShellLayout") { (window as? MainWindow)?.noteShellLayout() }
  }

  /// RootView's command modal layer: not while signed out, only in the active window, below the top bar's bottom.
  private func placeModalLayer(_ geo: ShellGeometry) {
    let wanted = !app.requiresSignIn && app.isActiveWindow ? app.commandSystem : nil
    if let system = wanted {
      let layer = modalLayer ?? {
        let layer = TwinModalLayer(app: app, system: system)
        addSubview(layer, positioned: .below, relativeTo: toasts)
        modalLayer = layer
        return layer
      }()
      layer.place(size: bounds.size, topBarHeight: geo.topBar.maxY)
    } else if let layer = modalLayer {
      layer.removeFromSuperview()
      modalLayer = nil
    }
  }

  /// The not-key dim: grey 0.37 at 12 %, not hit.
  final class KeyDim: NSView {
    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.backgroundColor = NSColor(white: 0.37, alpha: 0.12).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// A card as it casts the levitation shadow (`PaneCard.shadowCard`): its outline 1 pt inside `card`, covered up to
  /// the page's corner, which is concentric with the outline and so a touch sharper.
  static func shadowCard(card: CGRect, cornerRadius: CGFloat) -> TwinCardShadow.Card {
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    return TwinCardShadow.Card(rect: card.insetBy(dx: inset, dy: inset), cornerRadius: cornerRadius,
                               coverRadius: max(0, cornerRadius - inset))
  }

  /// RootView's `input(size:)`.
  private func input(size: CGSize) -> ShellGeometry.Input {
    ShellGeometry.Input(
      layout: app.layout,
      windowSize: size,
      sidebarWidth: app.sidebar.liveResizeWidth,
      rightPanelWidth: app.rightPanel.showing ? app.rightPanel.width : 0,
      rightPanelOverlay: app.rightPanel.showHover,
      edgeToEdge: app.isFullScreen && app.focus.focusMode,
      hasNotch: NSScreen.main?.safeAreaInsets.top ?? 0 > 0)
  }

  /// What RootView's `animationWrapper(_:value:)`s watch, for the shell's geometry.
  struct ImplicitKeys: Equatable {
    var sidebarVisible: Bool
    var sidebarDocked: Bool
    var rightPanelWidth: CGFloat
    var peek: Bool

    @MainActor init(_ input: ShellGeometry.Input, _ app: AppState) {
      sidebarVisible = input.sidebarVisible
      sidebarDocked = input.sidebarDocked
      rightPanelWidth = app.rightPanel.showHover ? 0 : input.rightPanelWidth
      peek = ModalLayerTwin.peekShown(app)
    }
  }

  /// RootView's transaction for the shell: a changed value's implicit animation takes over the change's own (`fastSnap`
  /// for the sidebar shown or docked and the split's width; the inner one wins when several change), unless the change
  /// disables animations; a focus-mode toggle keeps its slowSmooth over them all.
  static func implicitMotion(_ motion: Animation?, flags: TwinMotion.Flags, old: ImplicitKeys, new: ImplicitKeys) -> Animation? {
    if flags.contains(.focusModeToggle) { return AnimationPolicy.app(.slowSmooth) }
    if flags.contains(.disablesAnimations) { return motion }
    // The Peek's spring is the shadow's own (`layoutShell`) and the cards' (`TwinPageCard.place`), not the shell's.
    if old.sidebarVisible != new.sidebarVisible || old.sidebarDocked != new.sidebarDocked || old.rightPanelWidth != new.rightPanelWidth {
      return AnimationPolicy.app(.fastSnap)
    }
    return motion
  }

  /// RootView's `ShellMotionKey`: what a shell motion changes (sidebar shown / docked, the split's width, the top bar
  /// shown, focus mode).
  struct MotionKey: Equatable {
    var sidebarVisible: Bool
    var sidebarDocked: Bool
    var rightWidth: CGFloat
    var topBarVisible: Bool
    var focus: Bool

    @MainActor init(_ input: ShellGeometry.Input, _ app: AppState) {
      sidebarVisible = input.sidebarVisible
      sidebarDocked = input.sidebarDocked
      rightWidth = app.rightPanel.showHover ? 0 : input.rightPanelWidth
      topBarVisible = input.topBarVisible
      focus = app.focus.focusMode
    }
  }

  // MARK: State (RootView's modifiers)

  private func observeState() {
    let app = self.app
    // What the geometry reads: a change lays the shell out again, under the change's animation, or RootView's implicit
    // ones (`implicitMotion`).
    var implicit = ImplicitKeys(self.input(size: bounds.size), app)
    var shellMotion = MotionKey(self.input(size: bounds.size), app)
    var geometryObservation: TwinObservation?
    // The shell's geometry and what lays it out, compared as a whole: a write of the same value (a page running) lays the
    // shell out no more.
    geometryObservation = TwinObservation(value: { [weak self] in
      var r = TwinReads()
      guard let self else { return r }
      r.add(ShellGeometry(self.input(size: self.bounds.size)))
      r.add(app.layout.windowCornerRadius)
      r.add(PaneToolbarTint.sideShowsPage(app))
      // Another side view in the same place (Home to Downloads): the same geometry, other content to place.
      r.add(app.rightPanel.sideViewType)
      r.add(app.rightPanel.showHover)
      r.add(app.focus.focusMode)
      r.add(app.preferences.colorScheme)
      r.add(app.palette.incognito)
      r.add(ModalLayerTwin.peekShown(app))
      r.add(app.showsStandInDesktop)
      return r
    }, changed: { [weak self] motion in
      guard let self else { return }
      let keys = ImplicitKeys(self.input(size: self.bounds.size), app)
      self.nextMotion = Self.implicitMotion(motion, flags: geometryObservation?.flags ?? [], old: implicit, new: keys)
      implicit = keys
      // RootView's `onChange(of: ShellMotionKey)`: the shell is about to move, so the window holds its cursor rects and
      // the pages' engine windows until it has settled (`MainWindow.holdCursorRects`); not for the divider dragged.
      let moved = MotionKey(self.input(size: self.bounds.size), app)
      if moved != shellMotion, AnimationPolicy.app.enabled {
        var widthOnly = moved
        widthOnly.rightWidth = shellMotion.rightWidth
        if !(app.rightPanel.dividerDragging && widthOnly == shellMotion) {
          (self.window as? MainWindow)?.holdCursorRects(for: shellMotion.focus != moved.focus ? 1.4 : 0.6)
        }
      }
      shellMotion = moved
      self.needsLayout = true
    })
    observations.append(geometryObservation!)
    geometryWatch = geometryObservation
    // The not-key dim, faded in and out (RootView's `animationWrapper(.easeInOut(duration: 0.2), value: isKeyWindow)`);
    // the command modal layer's presence.
    keyDim.layer?.opacity = app.isKeyWindow ? 0 : 1
    observations.append(TwinObservation(read: { _ = app.isKeyWindow }, changed: { [weak self] _ in
      guard let self else { return }
      TwinLayerMotion.set(self.keyDim.layer!, "opacity", to: app.isKeyWindow ? 0 : 1,
                          animation: AnimationPolicy.app(.easeInOut(duration: 0.2)))
    }))
    observations.append(TwinObservation(read: {
      _ = app.requiresSignIn
      _ = app.isActiveWindow
      _ = app.commandSystem
    }, changed: { [weak self] _ in self?.needsLayout = true }))
    // PaletteInputs: RootView's `.onChange(of:)`s, which act on a changed value only. An observation fires on every write
    // (a page re-measuring the same colours while it runs: Speedometer), and each palette update then laid the shell and
    // its rows out again and committed them (a trace: 22 % more commits, each 3× as heavy).
    var paletteInputs = PaletteWatch(app)
    observations.append(TwinObservation(read: {
      _ = app.displayedPageColors
      _ = app.paletteIncludesFaviconColor
      _ = app.preferences.colorScheme
      _ = app.preferences.customTheme
      _ = app.frameIsGlass
      _ = app.showsIncognito
    }, changed: { _ in
      let now = PaletteWatch(app)
      guard now != paletteInputs else { return }
      paletteInputs = now
      app.updatePalette()
    }))
    // DisplayedTabsTriggers.
    observations.append(TwinObservation(read: {
      _ = app.currentWorkspace?.primaryTab?.id
      _ = app.activeApplet?.id
    }, changed: { _ in
      if app.displayedPrimaryTab !== app.mainPaneTab { app.refreshDisplayedTabs() }
    }))
    observations.append(TwinObservation(read: {
      _ = app.currentWorkspace?.secondaryTab?.id
      _ = app.rightPanel.showing
      _ = app.rightPanel.sideViewType
    }, changed: { _ in app.refreshDisplayedTabs() }))
    var workspaceID = app.currentWorkspace?.id
    observations.append(TwinObservation(read: { _ = app.currentWorkspace?.id }, changed: { _ in
      guard app.currentWorkspace?.id != workspaceID else { return }
      workspaceID = app.currentWorkspace?.id
      app.refreshDisplayedTabs(immediately: true)
    }))
    // The window's title, HTML full screen, the mouse shield.
    app.updateWindowTitle()
    observations.append(TwinObservation(read: { _ = app.currentWorkspace?.displayTitle }, changed: { _ in app.updateWindowTitle() }))
    observations.append(TwinObservation(read: { _ = app.htmlFullscreenChanges }, changed: { _ in app.updateHTMLFullscreen() }))
    observations.append(TwinObservation(read: { _ = app.modals.current?.id }, changed: { _ in app.updateMouseShield() }))
    // Signed in or out (RootView's `onChange(of: isSignedIn)`).
    observations.append(TwinObservation(read: { _ = app.backend?.account.isSignedIn }, changed: { _ in
      guard app.enforcesAccountGate else { return }
      if app.isActiveWindow { app.commandSystem?.env.modals.dismiss() }
      while app.modals.current != nil { app.modals.dismiss() }
      if app.requiresSignIn {
        for tab in app.effects.miniWindowTabs { app.effects.miniWindows.close(tabID: tab.id) }
      }
      app.refreshDisplayedTabs(immediately: true)
    }))
    // The window's appearance (RootView's `preferredColorScheme`).
    observations.append(TwinObservation(read: { [weak self] in _ = self?.colorScheme }, changed: { [weak self] _ in
      self?.applyAppearance()
    }))
    observations.append(TwinObservation(read: { _ = app.showsWelcomeCard; _ = app.requiresSignIn; _ = app.onboarding }, changed: { [weak self] _ in
      self?.needsLayout = true
    }))
  }

  /// The sign-in card (then the setup card) over the stand-in desktop, the shell out of sight under it; the shell back once
  /// signed in and set up.
  private func placeWelcomeCard() {
    let shows = app.showsWelcomeCard
    if app.requiresSignIn {
      if signInCard == nil {
        let card = TwinSignInCard(app: app)
        addSubview(card, positioned: .below, relativeTo: toasts)
        signInCard = card
      }
      signInCard?.frame = bounds
    } else if let card = signInCard {
      card.removeFromSuperview()
      signInCard = nil
    }
    if shows, !app.requiresSignIn, let onboarding = app.onboarding {
      if setupCard?.system !== onboarding {
        setupCard?.removeFromSuperview()
        let card = onboarding.twinView(app: app, cornerRadius: app.layout.windowCornerRadius)
        // Under the command modals (they show over the setup).
        let above: NSView = modalLayer ?? toasts
        addSubview(card, positioned: .below, relativeTo: above)
        setupCard = card
      }
      setupCard?.cornerRadius = app.layout.windowCornerRadius
      setupCard?.frame = bounds
    } else if let card = setupCard {
      card.removeFromSuperview()
      setupCard = nil
    }
    // The command modals stay over the setup (RootView shows them whenever signed in).
    for view in subviews where view !== signInCard && view !== setupCard && view !== toasts && view !== keyDim && view !== standInDesktop
      && view !== setupDesktop && view !== modalLayer {
      view.isHidden = view.isHidden || shows
      if !shows, view === frameBackground || view === cardShadow || view === mainCard || view === topBar || view === sidebar
        || view === splitHandle || view === agentGlows || view === agentLabels || view === mainDim || view === sideDim {
        view.isHidden = false
      }
      if !shows, view === incognitoOutline { view.isHidden = !app.palette.incognito }
    }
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

  private func applyAppearance() {
    window?.appearance = colorScheme.appearance
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    applyAppearance()
  }
}
