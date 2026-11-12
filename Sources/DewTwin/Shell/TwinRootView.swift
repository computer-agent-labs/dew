import AppKit
import DewCore

/// The twin's window root (RootView.swift's, in AppKit and Core Animation): the frame, the page
/// cards, and the state plumbing RootView's modifiers did (the palette's inputs, the panes' pages, the window's title and
/// appearance). Laid out from `ShellGeometry`, as RootView is.
///
/// Built so far: the frame, the cards' shadow, the main page card with its band, the top bar's left
/// segment and right-hand buttons. The rest of the shell is a later milestone;
/// what isn't built yet says so (`TwinStub`).
@MainActor
final class TwinRootView: NSView {
  let app: AppState
  private let frameBackground: TwinFrameBackground
  private let cardShadow = TwinCardShadow()
  private let mainCard: TwinPageCard
  private let topBar: TwinTopBar
  private let sidebar: TwinSidebar
  /// Split screen: the side page's card, or the side view on its panel glass (SidePaneCard).
  private let sideCard: TwinPageCard
  private let sidePanel: TwinPanelGlass
  private let sideViews: TwinSideViews
  private var observations: [TwinObservation] = []
  /// The geometry last laid out, and the animation the next layout runs under (the change's transaction).
  private var geometry: ShellGeometry?
  private var nextMotion: Animation?

  init(app: AppState) {
    self.app = app
    frameBackground = TwinFrameBackground(app: app)
    mainCard = TwinPageCard(app: app, pane: .main)
    topBar = TwinTopBar(app: app)
    sidebar = TwinSidebar(app: app)
    sideCard = TwinPageCard(app: app, pane: .side)
    sidePanel = TwinPanelGlass(app: app)
    sideViews = TwinSideViews(app: app)
    super.init(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
    TwinRootView.announceOnce()
    wantsLayer = true
    addSubview(frameBackground)
    addSubview(cardShadow)
    addSubview(mainCard)
    addSubview(sideCard)
    addSubview(sidePanel)
    addSubview(sideViews)
    addSubview(topBar)
    addSubview(sidebar)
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
  }

  // MARK: Layout

  override func layout() {
    super.layout()
    let geo = ShellGeometry(input(size: bounds.size))
    let motion = nextMotion
    nextMotion = nil
    geometry = geo
    frameBackground.frame = bounds
    frameBackground.update(windowCornerRadius: app.layout.windowCornerRadius)
    cardShadow.frame = bounds
    // SidePaneCard: the side page's card, or a side view on the panel glass; hover mode (a page dragged over) not built.
    let sideShowsPage = PaneToolbarTint.sideShowsPage(app)
    var shadows = [Self.shadowCard(card: geo.mainCard, cornerRadius: geo.cornerRadius)]
    if let card = geo.sideCard, let content = geo.sideContent, !app.rightPanel.showHover {
      sideCard.isHidden = !sideShowsPage
      sidePanel.isHidden = sideShowsPage
      sideViews.isHidden = sideShowsPage
      if sideShowsPage {
        sideCard.place(card: card, content: content, cornerRadius: geo.cornerRadius, band: geo.toolbarBand, motion: motion)
        shadows.append(Self.shadowCard(card: card, cornerRadius: geo.cornerRadius))
      } else {
        sidePanel.cornerRadius = geo.cornerRadius
        TwinLayerMotion.set(sidePanel, frame: card, animation: motion)
        shadows.append(TwinCardShadow.Card(rect: card, cornerRadius: geo.cornerRadius, coverRadius: geo.cornerRadius))
        sideViews.place(card: card, band: geo.toolbarBand, cornerRadius: geo.cornerRadius, motion: motion)
      }
    } else {
      if app.rightPanel.showHover { TwinStub.notBuilt("split screen drop target") }
      sideCard.isHidden = true
      sidePanel.isHidden = true
      sideViews.isHidden = true
    }
    if geo.sideCard != nil { TwinStub.notBuilt("split handle") }
    cardShadow.show(shadows, animation: motion)
    mainCard.place(card: geo.mainCard, content: geo.mainContent, cornerRadius: geo.cornerRadius, band: geo.toolbarBand,
                   motion: motion)
    topBar.place(geo, motion: motion)
    sidebar.place(geo, motion: motion)
    if ShellPerfCounters.enabled { ShellPerfCounters.touch() }
    (window as? MainWindow)?.noteShellLayout()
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

  // MARK: State (RootView's modifiers)

  private func observeState() {
    let app = self.app
    // What the geometry reads: a change lays the shell out again, under the change's animation.
    observations.append(TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = ShellGeometry(self.input(size: self.bounds.size))
      _ = app.layout.windowCornerRadius
      _ = PaneToolbarTint.sideShowsPage(app)
      _ = app.rightPanel.showHover
    }, changed: { [weak self] motion in
      self?.nextMotion = motion
      self?.needsLayout = true
    }))
    // PaletteInputs.
    observations.append(TwinObservation(read: {
      _ = app.displayedPageColors
      _ = app.paletteIncludesFaviconColor
      _ = app.preferences.colorScheme
      _ = app.preferences.customTheme
      _ = app.frameIsGlass
      _ = app.showsIncognito
    }, changed: { _ in app.updatePalette() }))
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
    if app.showsWelcomeCard { TwinStub.notBuilt("sign-in and setup card") }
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
