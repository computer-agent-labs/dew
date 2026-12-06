import AppKit
import DewCore

/// The top bar (TopBar/TopBarView.swift, in AppKit): 46 pt, its 30 pt row on the cards' band 3 pt under the top margin
/// and 5 pt above the page (`rowTop`). The left segment (stoplights, sidebar toggle, Ask Dew and Lazy Search) heads a docked sidebar on the frame, or sits on the
/// main card's band; then the page's row; the right-hand buttons end 15 pt from the window's right edge.
///
/// Built so far: the left segment and the right-hand buttons with their tooltips, the page's row (back / forward, the
/// title pill), the split screen's side row, the downloads button, and how the segments come and go: the page's row and the
/// right-hand buttons wiped from the top, the left segment in the way its change brings or takes it (`TopBarSegment`).
@MainActor
final class TopBar: NSView {
  private let app: AppState
  private let lights: TrafficLights
  private let sidebarToggle: TopBarButton
  private let lazySearch: TopBarButton
  private let focusMode: TopBarButton
  private let dewAgent: TopBarButton
  /// Ask Dew in the sidebar's row (`TopBarDewAgentButton`, its default place): the same button as the top
  /// bar's, drawn by whichever place has it.
  private let sidebarDewAgent: TopBarButton
  private let splitScreen: TopBarButton
  /// While there are downloads: the Downloads side view's button (`DownloadsGlyph`); its hairline is the cluster's.
  private let downloads: TopBarButton
  /// "Your buttons": the right-hand buttons in the person's order with their own among them (`TopBarRightButtons`), the
  /// four built-ins above drawn at home there; and the sidebar's row after the toggle (`TopBarLeftSegment.row`), Ask Dew
  /// and Lazy Search at home there.
  private let rightCluster: ButtonCluster
  private let sidebarRow: ButtonCluster
  /// The left segment's buttons, the toggle and the row (`topbar.sidebarRow`): where drops land in the sidebar's row.
  private let sidebarProbe = AnchorHost()
  private let mainPill: TitlePill
  /// Split screen: the side page's back / forward and title pill, before the right-hand buttons over the side card.
  /// Built lazily on first split screen so single-pane windows don't pay for a second 2,000-line title pill at launch.
  private var sidePill: TitlePill?
  /// An extension's side panel's title in the side row (`ExtensionSidePanelTitle`), by extension, with its
  /// `.transition(.opacity)`.
  private var extensionTitle: (id: String, view: NSView, fade: OpacityTransition)?
  /// Titles taken out of the side row, to fade out in the next layout (on its curve) and then go.
  private var leavingTitles: [(view: NSView, fade: OpacityTransition)] = []
  private var geometry: ShellGeometry?
  private var observation: StateObservation?
  /// Redraws the person's icons on its own buttons when they may draw differently (`CommandIcons.changed`).
  private var iconsWatch: CommandIconsWatch?
  private var tintObservation: StateObservation?
  /// The buttons' tooltips (TopBarView's `dewToolTip`s).
  private var toolTips: [ToolTip] = []
  /// The window's drag surface, double-click zoom and "Always show top bar" menu (`TopBarChromeNSView`), under each
  /// segment; the left one's hover keeps a shown sidebar open. Each is an accessibility group with its identifier
  /// (`topbar.dragStrip.left`, `topbar.dragStrip` under the page's row, `topbar.dragStrip.right` under the right-hand
  /// buttons), so a test or runner outside the app finds the strip it drags.
  private let leftChrome = TopBarChromeNSView()
  private let mainChrome = TopBarChromeNSView()
  private let rightChrome = TopBarChromeNSView()
  /// The window's top margin, above the cards (`topbar.dragStrip.margin`): it drags and zooms the
  /// window wherever the segments don't (a hidden top bar, a Peek, above a floating sidebar's panel), behind them,
  /// never over a card. No right-click menu.
  private let marginChrome = TopBarChromeNSView()
  /// The left segment (its chrome, the stoplights, the sidebar toggle, Lazy Search) and the page's row with the right-hand
  /// buttons, each one layer that comes and goes as a whole (TopBarView's transitions).
  private let leftSegment = TopBarSegment()
  private let mainSegment = TopBarSegment()
  /// The left segment's ways (`TopBarLeftSegmentMotion.Box`): the one it came by, kept while it shows; the one it would
  /// leave by, the last laid-out update's that showed it.
  private var leftArrived: TopBarSegment.Way?
  private var leftLeaving: TopBarSegment.Way = .moveLeading
  /// The floating panel showed in the last layout (TopBarView's `panelWasShown`: a docked sidebar taking over from it hands off).
  private var panelWasShown = false
  /// The left segment's width as last laid out (its controls stay put while it leaves).
  private var laidLeftWidth: CGFloat = 0
  /// With the sidebar on the right (`TopBarLeftSegment`'s mirrored parts): the left segment is the stoplights alone, and
  /// the sidebar's buttons (its row, then the toggle on the outer edge) head a docked right column in a segment of their
  /// own on the frame (`topbar.dragStrip.sidebar`, coming and going with `.transition(.opacity)`), or end the right-hand
  /// cluster (only their room, under a floating panel at opacity 0, taking no clicks).
  private let sidebarSegment = FlippedSegment()
  private let sidebarChrome = TopBarChromeNSView()
  private let sidebarFade = OpacityTransition()
  private enum ButtonsHome { case left, sidebar, inline }
  private var buttonsHome = ButtonsHome.left
  /// The right sidebar's buttons at the cluster's end, under its floating panel: drawn clear, no clicks.
  private var inlineCovered = false

  /// Space between a card's edge and the controls on its band (TopBarView's).
  static let cardInset: CGFloat = 7
  /// Space between the window's edge and the first control on the frame when there are no stoplights before it: the
  /// sidebar toggle in full screen, a right sidebar's toggle from the window's right edge.
  static let edgeInset: CGFloat = 15
  /// The stoplights on the window's frame (over a docked sidebar, the floating panel docking): the close light's centre
  /// `Metrics.stoplightCenterInset` from the window's edge, as macOS's unified toolbar has it (19 pt to its edge on macOS 26, 20 on 15).
  static let stoplightsInset: CGFloat = Metrics.stoplightCenterInset - Metrics.stoplightSize / 2
  /// On the main card's band (the sidebar hidden, the floating panel): as far in as the split-screen glyph's ink is from
  /// the window's right edge.
  static let cardStoplightsInset: CGFloat = 23
  /// `toolTips`' first ones, the left segment's: the sidebar toggle's, Lazy Search's and its Ask Dew's.
  private static let leftTipCount = 3

  init(app: AppState) {
    self.app = app
    lights = TrafficLights(app: app)
    sidebarToggle = TopBarButton(symbol: "sidebar.left", identifier: "topbar.sidebarToggle")
    lazySearch = TopBarButton(symbol: "magnifyingglass", identifier: "topbar.lazySearch")
    focusMode = TopBarButton(symbol: "circle.circle", identifier: "topbar.focusMode")
    dewAgent = DewAgentButton.make(app: app)
    sidebarDewAgent = DewAgentButton.make(app: app, raised: true)
    splitScreen = TopBarButton(symbol: "sidebar.right", identifier: "topbar.splitScreen")
    downloads = TopBarButton(symbol: "arrow.down.circle", identifier: "topbar.downloads")
    downloads.progressFrameID = "topbar.downloads.progress"
    mainPill = TitlePill(app: app, side: false)
    rightCluster = ButtonCluster(place: .topBar, app: app, home: [.focusMode: focusMode, .dewAgent: dewAgent, .downloads: downloads,
                                                                      .splitScreen: splitScreen])
    sidebarRow = ButtonCluster(place: .sidebar, app: app, home: [.dewAgent: sidebarDewAgent, .lazySearch: lazySearch])
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(marginChrome)
    addSubview(mainSegment)
    addSubview(leftSegment)
    addSubview(sidebarSegment)
    sidebarSegment.isHidden = true
    sidebarSegment.wantsLayer = true
    sidebarSegment.autoresizingMask = [.width, .height]
    sidebarSegment.addSubview(sidebarChrome)
    sidebarSegment.isLive = { [weak self] in self.map { $0.sidebarFade.isShown($0.sidebarSegment) } ?? false }
    sidebarChrome.setAccessibilityIdentifier("topbar.dragStrip.sidebar")
    marginChrome.setAccessibilityIdentifier("topbar.dragStrip.margin")
    for view in [leftChrome, lights, sidebarProbe, sidebarToggle, sidebarRow] as [NSView] { leftSegment.addSubview(view) }
    for view in [mainChrome, rightChrome, mainPill, rightCluster] as [NSView] { mainSegment.addSubview(view) }
    ViewAnchors.tag(sidebarProbe, "topbar.sidebarRow")
    // TopBarRightButtons' `.e2eFrame("topbar.buttons")`: the right-hand cluster, exactly as wide as what it draws.
    ViewAnchors.tag(rightCluster, "topbar.buttons")
    // Tips point at Lazy Search's, Dew Agent's and Focus mode's buttons (TopBarView's `.hintAnchor(.lazySearchButton)`,
    // `.dewAgentButton`, `.focusModeButton`).
    HintAnchors.tag(lazySearch, .lazySearchButton)
    // (The tour asks for a closed sidebar back here: `TourScript.openSidebar`.)
    HintAnchors.tag(sidebarToggle, .sidebarToggle)
    // Ask Dew's: the one in its place, the sidebar's row's only while it's live (`tagDewAgent`).
    tagDewAgent()
    HintAnchors.tag(focusMode, .focusModeButton)
    sidebarRow.barProbe = sidebarProbe
    for cluster in [rightCluster, sidebarRow] {
      cluster.onChange = { [weak self] motion in self?.relayout(motion) }
    }
    rightCluster.tipsShowWhen = { [weak self] in self?.mainSegment.isLive ?? false }
    sidebarRow.tipsShowWhen = { [weak self] in self?.sidebarButtonsLive ?? false }
    // A card narrower than its row cuts the row off (`.frame(minWidth: 0, maxWidth: .infinity).clipped()`) rather than
    // drawing past it, over the stoplights or the right-hand buttons: each pill lays out at least its minimum wide and is
    // cut at its row's edge (`rowClip`, set in layout). Its minimum changing (reload on hover) lays the row out again.
    mainPill.onMinimumWidthChange = { [weak self] in self?.needsLayout = true }
    leftSegment.isHidden = true
    mainSegment.isHidden = true
    for segment in [leftSegment, mainSegment] { segment.autoresizingMask = [.width, .height] }
    downloads.action = { [weak app] in app?.toggleSideView(.downloadManager) }
    leftChrome.setAccessibilityIdentifier("topbar.dragStrip.left")
    mainChrome.setAccessibilityIdentifier("topbar.dragStrip")
    rightChrome.setAccessibilityIdentifier("topbar.dragStrip.right")
    for chrome in [leftChrome, sidebarChrome] {
      chrome.onHover = { [weak app] inside in
        guard let app else { return }
        app.layout.hoveringLeftPanel = inside && app.layout.showLeftPanel
      }
    }
    // Pointer action: sidebar-toggle-menu
    sidebarToggle.contextMenu = { [weak app] in app.map { TopBar.sidebarPositionMenu($0) } }
    for chrome in [leftChrome, mainChrome, rightChrome, sidebarChrome] {
      // The right-click menu's "Customize Buttons" ("Your buttons": the bar's empty space and the sidebar's row too).
      chrome.customizeButtons = { [weak app] in app?.customizeButtons() }
      chrome.setAlwaysShowTopBar = { [weak app] on in
        guard let app else { return }
        // Every window follows (`preferenceDidChange`), not just this one.
        app.setBoolPreference(.enableAutoHideTopbar, !on)
      }
    }
    sidebarToggle.action = { [weak app] in
      guard let app else { return }
      let wasShowing = app.layout.showLeftPanel
      withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
      // Tips learn the sidebar was hidden by hand (TopBarView's `.signal(.sidebarHidden)`), not by focus mode.
      if wasShowing && !app.layout.showLeftPanel && !app.focus.focusMode {
        app.actions.hints.signal(.sidebarHidden)
      }
    }
    lazySearch.action = { [weak app] in app?.openCommandBar?(CommandBarRequest(mode: .search)) }
    focusMode.action = { [weak app] in
      guard let app else { return }
      let toast = withFocusModeToggle { app.focus.toggleFocusMode() }
      if app.focus.focusMode { app.actions.hints.signal(.focusModeEntered) }
      DispatchQueue.main.async { MainActor.assumeIsolated { app.toasts.post(toast) } }
    }
    splitScreen.action = { [weak app] in app?.toggleSplitScreen() }
    shown = readShown()
    tints = readTints()
    laidFullScreen = shown.fullScreen
    iconsWatch = CommandIconsWatch { [weak self] in self?.sidebarToggle.redrawIcon() }
    observation = StateObservation(value: { [weak self] in self?.readShown() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.readShown()
      // The bands' tints as they are now too, so this layout (full screen's glide) has them as one pass did before
      // they had their own observation; that one then finds nothing new.
      self.tints = self.readTints()
      self.tintObservation?.resync()
      self.updateRows()
      // `.animationWrapper(.fastSnap, value: app.isFullScreen)` (the strip's and the left segment's): full screen taking the
      // stoplights away or bringing them back, the buttons after them and the page's row glide (PanelHeader's too).
      guard self.shown.fullScreen != self.laidFullScreen else { self.needsLayout = true; return }
      self.laidFullScreen = self.shown.fullScreen
      self.layoutMotion = AnimationPolicy.app(.fastSnap)
      self.needsLayout = true
      self.layoutSubtreeIfNeeded()
      self.layoutMotion = nil
    })
    // The bands' tints in their own observation: a page's load phase (read for its error) flips loading <-> loaded at
    // every load start and end, iframes' too, and each read the whole strip again; now it re-reads only the tints, and
    // those from `tintMemo` while the page's look is the same.
    tintObservation = StateObservation(value: { [weak self] in self?.readTints() ?? Tints() }, changed: { [weak self] _ in
      guard let self else { return }
      self.tints = self.readTints()
      self.needsLayout = true
    })
    split = readSplit()
    splitObservation = StateObservation(value: { [weak self] in self?.readSplit() ?? false }, changed: { [weak self] _ in
      self?.resplit()
    })
    updateRows()
    toolTips = [
      ToolTip(on: sidebarToggle, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(Self.sidebarToggleTitle(app), shortcut: app.keycaps(.toggleLeftPanel))]
      },
      ToolTip(on: lazySearch, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip("Lazy Search", shortcut: app.keycaps(.lazySearch))]
      },
      ToolTip(on: focusMode, app: app) { [weak app] in
        guard let app else { return [] }
        let on = app.focus.focusMode
        return [DewToolTip("\(on ? "Leave" : "Enter") focus mode",
                           shortcut: on ? app.keycaps(Shortcut(.escape, .command)) : app.keycaps(.focusMode))]
      },
      DewAgentButton.toolTip(on: dewAgent, app: app),
      ToolTip(on: downloads, app: app) { [weak app] in
        guard let app else { return [] }
        let showing = app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
        return [DewToolTip(showing ? "Hide downloads" : "Show downloads")]
      },
      ToolTip(on: splitScreen, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip("\(app.rightPanel.showing ? "Close" : "Open") side page", shortcut: app.keycaps(.toggleRightPanel))]
      },
    ]
    // The left segment's three (the toggle, Lazy Search and its Ask Dew) first.
    toolTips.insert(DewAgentButton.toolTip(on: sidebarDewAgent, app: app), at: Self.leftTipCount - 1)
    // The left segment's under the floating panel or leaving: the panel's header has its own.
    for tip in toolTips.prefix(Self.leftTipCount) { tip.showWhen = { [weak self] in self?.sidebarButtonsLive ?? false } }
    // The page row's: while their row shows (not under its wipe).
    for tip in toolTips.dropFirst(Self.leftTipCount) { tip.showWhen = { [weak self] in self?.mainSegment.isLive ?? false } }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// "Your buttons" changed what a place shows: the bar laid out again at once, its buttons gliding on `motion` (the
  /// layout's `.animationWrapper(.fastSnap, value: buttonLayout)`).
  private func relayout(_ motion: Animation?) {
    let was = layoutMotion
    layoutMotion = motion.flatMap { AnimationPolicy.app($0) }
    needsLayout = true
    layoutSubtreeIfNeeded()
    layoutMotion = was
  }

  override var isFlipped: Bool { true }

  /// In reading order, not the segments' stacking (the page's row is under the left segment): the stoplights, the
  /// sidebar toggle and Lazy Search, the left strip; the title pills, the page's strip; Focus mode, Dew Agent, downloads
  /// and Split View; the right strip. A control's cell counts as its control (the title's text and the fig light's
  /// system button are read through their cells: they sorted last before).
  override func accessibilityChildren() -> [Any]? {
    // The right sidebar's buttons at the cluster's end under its floating panel: only their room (`.accessibilityHidden`),
    // the panel's header has them.
    let children = (super.accessibilityChildren() ?? []).filter { child in
      !(inlineCovered && (AccessibilityFixes.isIn(child, sidebarToggle) || AccessibilityFixes.isIn(child, sidebarRow)))
    }
    return AccessibilityFixes.ordered(children) { child in
      if AccessibilityFixes.isIn(child, leftChrome) { return 1 }
      if AccessibilityFixes.isIn(child, leftSegment) { return 0 }
      if AccessibilityFixes.isIn(child, mainChrome) { return 3 }
      if AccessibilityFixes.isIn(child, rightChrome) { return 5 }
      if AccessibilityFixes.isIn(child, sidebarSegment) { return 6 }
      if child is TitlePill || AccessibilityFixes.view(of: child).flatMap({ TitlePill.pill(of: $0) }) != nil { return 2 }
      return 4
    }
  }

  // The bar keeps its frame while it's hidden (the page shows through it), so it takes no click of its own: its chromes
  // (`TopBarChromeNSView`) take the bar's clicks, drags and double-clicks while their segment shows. (It keeps AppKit's
  // default for the title bar's drag margins: the window's top margin still drags with the bar gone.)
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    if inlineCovered, let hit, hit.isDescendant(of: sidebarToggle) || hit.isDescendant(of: sidebarRow) { return nil }
    return hit === self ? nil : hit
  }

  /// The sidebar's toggle and row show and take the pointer: in the left segment, the right column's segment, or at the
  /// cluster's end (not under a floating panel).
  private var sidebarButtonsLive: Bool {
    switch buttonsHome {
    case .left: return leftSegment.isLive
    case .sidebar: return sidebarFade.isShown(sidebarSegment)
    case .inline: return mainSegment.isLive && !inlineCovered
    }
  }

  /// The toggle, the row and its probe into the view that holds them for the sidebar's side.
  private func moveSidebarButtons(to home: ButtonsHome) {
    guard home != buttonsHome else { return }
    buttonsHome = home
    let holder: NSView = home == .left ? leftSegment : home == .sidebar ? sidebarSegment : mainSegment
    for view in [sidebarProbe, sidebarToggle, sidebarRow] as [NSView] {
      view.removeFromSuperview()
      holder.addSubview(view)
    }
    inlineCovered = false
    // Whole again wherever they go (under a floating panel at the cluster's end they were drawn clear).
    for view in [sidebarToggle, sidebarRow] as [NSView] { LayerMotion.set(view.layer!, "opacity", to: 1, animation: nil) }
  }

  // MARK: The title-bar strip's drag

  // The window's top 32 pt (the title-bar strip) was the window server's to drag, over the bar's buttons too: a click
  // with a normal click's small wobble on Lazy Search ran it and moved the window a few points with the pointer, and a
  // drag of the strip lost its first step to the window server's own drag threshold (`ui/title bar drag`). So the top
  // bar's empty space and the window's top margin drag and zoom the window themselves (`TopBarChromeNSView`'s
  // `performDrag`), on public API: while the pointer is over anything of the bar (a control, the empty strip, the
  // margin), the window isn't movable (`NSWindow.isMovable`), so the window server moves it from none of it and the
  // chromes' `performDrag` does; off the bar it is again. While the sign-in or setup card shows
  // (`MainWindow.movesByBackground`) the strip stays the window server's.
  private var stripTracking: NSTrackingArea?
  /// The window this bar made unmovable, to give back.
  private weak var heldWindow: NSWindow?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let stripTracking { removeTrackingArea(stripTracking) }
    // Pointer action: none — whether a press here may move the window
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    stripTracking = area
  }

  // Pointer action: none — whether a press here may move the window
  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    holdWindow(at: event.locationInWindow)
  }
  // Pointer action: none — whether a press here may move the window
  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    holdWindow(at: event.locationInWindow)
  }
  // Pointer action: none — whether a press here may move the window
  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    releaseWindow()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow !== window { releaseWindow() }
    super.viewWillMove(toWindow: newWindow)
  }

  /// Not movable while `point` (window coordinates) is over something of the bar that takes a press (a control, a
  /// chrome), not the hidden bar's nothing.
  private func holdWindow(at point: NSPoint) {
    guard let window, (window as? MainWindow)?.movesByBackground != true, let superview else {
      releaseWindow()
      return
    }
    // Over the fig light's system zoom button the window stays movable: macOS's window menu leaves out Move & Resize and
    // Fill & Arrange for a window that can't move (only Full Screen showed). The button takes its own press, so the
    // window server drags nothing from it.
    if let hit = hitTest(superview.convert(point, from: nil)), !hit.isInNativeZoomButton {
      if window.isMovable { window.isMovable = false }
      heldWindow = window
    } else {
      releaseWindow()
    }
  }

  private func releaseWindow() {
    guard let held = heldWindow else { return }
    heldWindow = nil
    if !held.isMovable { held.isMovable = true }
  }

  /// Called inside the root's layout: reads only what's stored (the rows' pages were set in the observation, from the
  /// same split screen the geometry has).
  ///
  /// The same geometry with no motion lays nothing out again: every root layout forced the whole bar through a layout
  /// here, compared or not. What the bar shows changing marks it for layout itself (its observations).
  func place(_ geometry: ShellGeometry, motion: Animation?) {
    if motion == nil, geometry == self.geometry { return }
    self.geometry = geometry
    layoutMotion = motion
    LayerMotion.set(self, frame: geometry.topBar, animation: motion)
    needsLayout = true
    // At once, under the change's curve, so the bar's insides move with it on every frame.
    layoutSubtreeIfNeeded()
    layoutMotion = nil
  }

  /// Its layout resolves colours in its appearance (the downloads' tint, the divider, Dew Agent's): a new one lays it out
  /// again, which a root layout's forced pass (`place`) did before.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// The sidebar docking in place from its floating panel (`Sidebar.holdsTopBarSegment`): the left segment (on the right,
  /// the sidebar's buttons at the cluster's end) stays covered, as under the panel, while the panel's header glides to its
  /// place; the docked segment shows once the panel lands (`releaseHeldSegment`), exactly where that header ended.
  var heldUnderPanel = false {
    didSet { if heldUnderPanel != oldValue { needsLayout = true } }
  }

  /// The panel docked in place has landed: the left segment shows now, at once, in the sidebar's commit.
  func releaseHeldSegment() {
    guard heldUnderPanel else { return }
    heldUnderPanel = false
    layoutSubtreeIfNeeded()
  }

  /// The curve the next layout's moves run on (the shell's change), nil otherwise.
  private var layoutMotion: Animation?
  /// Full screen as last laid out: a change moves the bar's insides on fastSnap.
  private var laidFullScreen = false

  /// A right sidebar hidden in split screen, the side page showing: the right-hand buttons and the sidebar's row as one
  /// row with one "…" (`SidebarRowFold`); nil otherwise (each folds on its own, as while customizing). The pill's room:
  /// from the side row's start (the handle's column and the card's inset past the main card) to the toggle at `end`,
  /// less the toggle and the 30 pt after the pill; the buttons take theirs with 10 pt after each group that shows. The
  /// pill's parts: its minimum and the 5 pt its title keeps off them. Worked out in the bar's layout (a change, not
  /// each frame of its motion).
  private func sideRowSplit(_ geometry: ShellGeometry, end: CGFloat)
    -> (shown: [[ButtonLayout.Item]], folded: [ButtonLayout.Item], project: ProjectFold?, compactDewAgent: Bool)? {
    guard geometry.sideCard != nil, !geometry.input.rightPanelOverlay, let sidePill, sidePill.tab != nil,
          !app.buttonEditing.isEditing else { return nil }
    let sections = [rightCluster.state.items, sidebarRow.state.items]
    // Worked out again only when what it's worked out from changes (the bar lays out on many passes of a slide).
    // A few answers kept: a toggle goes back and forth between two layouts, and a held shortcut between them many times.
    let key = SidebarRowFoldKey(end: end, start: geometry.mainCard.maxX - geometry.topBar.minX, rowItems: sections[1],
                                clusterItems: sections[0], pill: ObjectIdentifier(sidePill), pillShown: sidePill.shownVersion,
                                pillLeft: sidePill.laidMins?.left ?? -1, pillRight: sidePill.laidMins?.right ?? -1,
                                pillProject: sidePill.laidProjectWidth)
    let fit: SidebarRowFit
    if let known = sidebarRowFoldAnswers[key] {
      fit = known
    } else {
      let measure = { [rightCluster, sidebarRow] (shown: [[ButtonLayout.Item]], overflow: Bool) -> CGFloat in
        let cluster = shown[0].isEmpty ? 0 : rightCluster.wholeWidth(shown: shown[0], overflow: false)
        let row = shown[1].isEmpty && !overflow ? 0 : sidebarRow.wholeWidth(shown: shown[1], overflow: overflow)
        return (cluster > 0 ? cluster + 10 : 0) + (row > 0 ? row + 10 : 0)
      }
      // A local page's project button in the side pill goes first: to its icon, then into the row's "…".
      let project = sidePill.projectWidths
      let dewAgentWords = sidebarRow.dewAgentWordsExtra
      let widths = SidebarRowFold.steps(rowWidths: SidebarRowFold.widths(sections, measure: measure),
                                        rowWithOverflow: measure(sections, true), project: project, dewAgentWords: dewAgentWords)
      let start = key.start + ShellGeometry.handleColumn + Self.cardInset
      let room = end - Self.buttonSize(sidebarToggle).width - 30 - start
      // The pill's own parts as it lays them out (at least its minimum wide): what its words don't get, less its project
      // button as laid out (which `widths` counts).
      let laid = max(room - (widths.last ?? 0), sidePill.minimumWidth)
      let parts = laid - sidePill.wordsRoom(width: laid) - (sidePill.laidMins == nil ? 0 : sidePill.laidProjectWidth)
      let depends = SidebarRowFold.dependsOnTitle(room: room, parts: parts, reserve: Self.sidePillReserve, widths: widths)
      fit = SidebarRowFit(room: room, parts: parts, widths: widths, dependsOnTitle: depends, project: project != nil,
                          dewAgentWords: (dewAgentWords ?? 0) > 0)
      if sidebarRowFoldAnswers.count >= 8 { sidebarRowFoldAnswers.removeAll(keepingCapacity: true) }
      sidebarRowFoldAnswers[key] = fit
    }
    // The title is read (and measured, once per title) only where its width can change the answer; there a new title
    // lays the bar out again.
    let count = fit.folded(titleWidth: fit.dependsOnTitle ? sidePill.titleWordsWidth : 0)
    lastSidebarRowFit = (fit, count)
    watchTitle(fit.dependsOnTitle, of: sidePill)
    return SidebarRowFold.split(sections, folding: count, project: fit.project, dewAgentWords: fit.dewAgentWords)
  }

  /// A new side title lays the bar out again only while its width can change how many fold, and only when it does at the
  /// room the row last had (`lastSidebarRowFit`); set or taken off only on a change.
  private func watchTitle(_ watching: Bool, of pill: TitlePill) {
    if watching, pill.onTitleWidthChange == nil {
      pill.onTitleWidthChange = { [weak self, weak pill] in
        guard let self, let pill, let last = self.lastSidebarRowFit else { return }
        if last.fit.folded(titleWidth: pill.titleWordsWidth) != last.count { self.needsLayout = true }
      }
    }
    if !watching, pill.onTitleWidthChange != nil { pill.onTitleWidthChange = nil }
  }
  /// The room `sideRowSplit` last worked out from, and how many it folded.
  private var lastSidebarRowFit: (fit: SidebarRowFit, count: Int)?
  /// What the fold is worked out from beside the side page: the pill's room with no buttons, its own parts, the buttons'
  /// width with each count folded, and whether the title's width can change the answer.
  private struct SidebarRowFit {
    var room: CGFloat
    var parts: CGFloat
    var widths: [CGFloat]
    var dependsOnTitle: Bool
    /// The side pill has a project button (`widths` start with its two steps).
    var project: Bool
    /// Ask Dew's words are the first step.
    var dewAgentWords: Bool

    func folded(titleWidth: CGFloat) -> Int {
      let need = SidebarRowFold.pillNeed(parts: parts, titleNeed: SidebarRowFold.need(titleWidth: titleWidth), reserve: TopBar.sidePillReserve)
      return SidebarRowFold.folded(room: room, need: need, widths: widths)
    }
  }

  /// What `sideRowSplit` worked out, by what it worked it out from.
  private var sidebarRowFoldAnswers: [SidebarRowFoldKey: SidebarRowFit] = [:]
  private struct SidebarRowFoldKey: Hashable {
    var end: CGFloat
    var start: CGFloat
    var rowItems: [ButtonLayout.Item]
    var clusterItems: [ButtonLayout.Item]
    var pill: ObjectIdentifier
    var pillShown: Int
    var pillLeft: CGFloat
    var pillRight: CGFloat
    var pillProject: CGFloat
  }

  /// The sidebar's buttons' new ink and look, fading over on `motion` (`TopBarButton.changeMotion`). The curve
  /// stays on them until the move is over: a new look reaches a button after this layout (AppKit tells it its appearance
  /// changed then), and with the curve already gone the toggle and Lazy Search, whose ink is the band's look alone,
  /// switched at once.
  /// A layout without a move leaves a fade under way as it is.
  private func fadesSidebarButtons(_ motion: Animation?, _ change: () -> Void) {
    guard let motion else { return change() }
    sidebarFadeToken &+= 1
    let token = sidebarFadeToken
    for button in [sidebarToggle, lazySearch] { button.changeMotion = motion }
    sidebarRow.changeMotion = motion
    change()
    DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { [weak self] in
      guard let self, self.sidebarFadeToken == token else { return }
      for button in [self.sidebarToggle, self.lazySearch] { button.changeMotion = nil }
      self.sidebarRow.changeMotion = nil
    }
  }
  private var sidebarFadeToken = 0

  private func put(_ view: NSView, _ frame: CGRect) {
    LayerMotion.set(view, frame: frame, animation: layoutMotion)
    // A pill lays its insides out on the same curve.
    if let pill = view as? TitlePill, layoutMotion != nil {
      pill.layoutMotion = layoutMotion
      pill.needsLayout = true
      pill.layoutSubtreeIfNeeded()
      pill.layoutMotion = nil
    }
  }

  /// A page by identity (another one with the same fields is another one; one freed since reads as different).
  private struct PageRef: Equatable {
    weak var tab: BrowserTab?
    let id: ObjectIdentifier?
    init(_ tab: BrowserTab?) {
      self.tab = tab
      id = tab.map(ObjectIdentifier.init)
    }
    static func == (lhs: PageRef, rhs: PageRef) -> Bool {
      guard lhs.id == rhs.id else { return false }
      return lhs.id == nil || (lhs.tab != nil && rhs.tab != nil)
    }
  }

  /// Everything the strip lays out from, read in its observation and compared as a whole: the same value written again
  /// (a page's band re-measured while it runs, a load's progress) lays nothing out. `layout()` reads only this.
  private struct Shown: Equatable {
    var fullScreen = false
    var focusMode = false
    var alwaysShowTopBar = true
    /// A Peek shows: the page's row and the right-hand buttons hide at once and take no clicks.
    var peek = false
    var dewAgentActive = false
    var rewording = false
    /// Ask Dew is in the sidebar's row (its default place), not the top bar's buttons.
    var dewAgentInSidebar = true
    var hasWorkspace = false
    var splitShowsSide = false
    var mainPaneTab = PageRef(nil)
    var focusedTab = PageRef(nil)
    var sideTab = PageRef(nil)
    /// An extension's side panel in the side card (its title in the side row).
    var extensionSidePanelID: String?
    var hasDownloads = false
    var downloadsProgress: Double?
    /// The downloads show beside side pages (the button is a globe).
    var downloadsGlobe = false
    /// The downloads bar's tint (a Magic page's accent can change with the bands' ink the same).
    var accent: NSColor = .accentMain
    /// The page's row's least width beside the right-hand buttons (`TopBarMainSegment`'s `MainRowMinimum`, without its
    /// card inset and spacing): the main pill's (`TitlePill.minimumWidth`).
    var mainPillMinimum: CGFloat = 0
    /// The sidebar's saved width (the row's room on the band, `TopBarLeftSegment.bandRoom`).
    var savedSidebarWidth: CGFloat = 0
    /// The person's icon for the sidebar button (`BarButtons.chosen`).
    var toggleIcon = ChosenGlyph()
  }

  private var shown = Shown()

  /// The bands' ink and colour scheme (`PaneToolbarTint`; a page's load state only as its error), read by
  /// `tintObservation` apart from `Shown`. `layout()` reads only this and `shown`.
  private struct Tints: Equatable {
    var mainInk: ToolbarInk?
    var mainScheme: ColorScheme?
    var sideInk: ToolbarInk?
    var sideScheme: ColorScheme?
  }

  private var tints = Tints()

  /// A band's tint made from a page's look (`PaneToolbarTint(tab:palette:)`'s `toolbarAppearance` branch), and that look.
  private struct TintMemo {
    var appearance: ToolbarAppearance
    var tint: PaneToolbarTint
  }

  private var mainTintMemo: TintMemo?
  private var sideTintMemo: TintMemo?

  /// The bands' tints, read (and so observed by `tintObservation`). Equal to `PaneToolbarTint.main` / `.side`.
  private func readTints() -> Tints {
    let palette = app.palette
    let band = LaunchMeasure.split == "band"
    let main = Self.tint(page: band ? nil : app.displayedPrimaryTab, palette: palette, memo: &mainTintMemo) {
      PaneToolbarTint.main(app, palette: palette)
    }
    let sidePage = !band && PaneToolbarTint.sideShowsPage(app) ? app.displayedSecondaryTab : nil
    let side = Self.tint(page: sidePage, palette: palette, memo: &sideTintMemo) {
      PaneToolbarTint.side(app, palette: palette)
    }
    return Tints(mainInk: main.ink, mainScheme: main.colorScheme, sideInk: side.ink, sideScheme: side.colorScheme)
  }

  /// `build()`, or the tint it last made for the same look: a page's band whose tint comes from its look
  /// (`PaneToolbarTint(tab:palette:)`: not private, not a native page, not in a mini-window, no error, colours in) is made
  /// from that look alone, so the same look makes the same tint, and its `ToolbarInk` (9 samples along a gradient) isn't
  /// worked out again at each load start and end. It reads what `PaneToolbarTint(tab:palette:)` reads to get there, so the
  /// observation is told of the same changes. Every other band (or `page` nil: none, or the frame's) is built each time.
  private static func tint(page: BrowserTab?, palette: Palette, memo: inout TintMemo?, build: () -> PaneToolbarTint) -> PaneToolbarTint {
    guard !palette.incognito, let page, !page.isNativePage else { return build() }
    let live = page.liveState
    guard live.miniWindowID == nil, live.loadError == nil, let appearance = live.toolbarAppearance else { return build() }
    if let memo, memo.appearance == appearance { return memo.tint }
    let tint = build()
    memo = TintMemo(appearance: appearance, tint: tint)
    return tint
  }

  /// What the strip shows, read (and so observed by `observation`).
  private func readShown() -> Shown {
    var s = Shown()
    s.fullScreen = app.isFullScreen
    s.focusMode = app.focus.focusMode
    s.alwaysShowTopBar = !app.preferences.enableAutoHideTopBar
    s.peek = ModalLayerPeek.peekShown(app)
    s.dewAgentActive = app.rightPanel.showing && app.rightPanel.sideViewType == .assistant
    s.rewording = app.mainPaneTab?.liveState.isDewAgentRewording == true
    s.dewAgentInSidebar = app.preferences.buttonLayout.place(of: .dewAgent) == .sidebar
    s.hasWorkspace = app.currentWorkspace != nil
    s.splitShowsSide = app.splitScreenShowsSideTab
    s.mainPaneTab = PageRef(app.mainPaneTab)
    s.focusedTab = PageRef(app.focusedTab)
    s.sideTab = PageRef(s.splitShowsSide ? app.currentWorkspace?.secondaryTab : nil)
    s.extensionSidePanelID = app.rightPanel.extensionSidePanelID
    s.hasDownloads = app.downloads.hasDownloads
    if s.hasDownloads {
      // `DownloadsModel.glyphProgress`, written at most 4 times a second, not each download's bytes: the strip isn't read
      // and laid out again on every engine tick (`DEW_DOWNLOADS_GLYPH_EVERY_TICK=1`: the bytes, live).
      s.downloadsProgress = DownloadsModel.glyphEveryTick ? app.downloads.aggregateProgress : app.downloads.glyphProgress
      s.downloadsGlobe = app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
        && app.currentWorkspace?.secondaryTabs.isEmpty == false
    }
    s.accent = app.palette.accent
    if let tab = s.focusedTab.tab {
      s.mainPillMinimum = TitlePill.rowMinimum(tab: tab, app: app)
    }
    s.savedSidebarWidth = app.layout.savedLeftPanelWidth
    s.toggleIcon = BarButtons.chosen(.sidebarToggle, app: app)
    return s
  }

  /// Split screen: the side card shows, not over the page (ShellGeometry's `sideCard != nil && !rightPanelOverlay`). Opening
  /// or closing it changes which page the main row shows, and brings the side row. Read in its own observation
  /// (`splitObservation`), so the rows' pages change outside the root's layout, and a divider drag's width ticks don't read
  /// the whole strip again; and again as the root's size changes (`rootFrameObserver`), which no observation sees.
  private var split = false
  private var splitObservation: StateObservation?
  /// The root's frame changing (the window resized), observed while the bar is in it.
  private var rootFrameObserver: NSObjectProtocol?

  /// The root's own geometry, from its input at its size (`ShellGeometry.Input.rootShell`, the same function and the same
  /// size the root lays the shell out with): the side card is clamped there to what the window leaves past the docked
  /// sidebar and the handle, so a narrow window has no split screen in either.
  private func readSplit() -> Bool {
    let geometry = ShellGeometry(ShellGeometry.Input.rootShell(app, size: superview?.bounds.size ?? .zero))
    return geometry.sideCard != nil && !geometry.input.rightPanelOverlay
  }

  /// The split as it is now: a change sets the rows' pages (never inside the root's layout: from the observation, the
  /// root's frame change or the bar going into the root).
  private func resplit() {
    let now = readSplit()
    // What the observation compares the next change with (a resize changed it with no fire).
    splitObservation?.resync()
    guard now != split else { return }
    split = now
    updateRows()
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    rootFrameObserver.map(NotificationCenter.default.removeObserver)
    rootFrameObserver = nil
    if let root = superview {
      rootFrameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: root,
                                                                 queue: nil) { [weak self] _ in
        MainActor.assumeIsolated { self?.resplit() }
      }
    }
    resplit()
  }

  /// Builds the side page's title pill on first split screen, outside layout (never during a layout pass).
  private func ensureSidePill() -> TitlePill {
    if let sidePill { return sidePill }
    let pill = TitlePill(app: app, side: true)
    pill.onMinimumWidthChange = { [weak self] in self?.needsLayout = true }
    pill.isHidden = true
    mainSegment.addSubview(pill, positioned: .above, relativeTo: mainPill)
    sidePill = pill
    return pill
  }

  /// The rows' pages and the side row's extension title, from what it shows: set here, in the observations or init, never
  /// in layout (a pill taking a new page starts observing it).
  /// Which Ask Dew Tips point at, as last tagged (`tagDewAgent`).
  private var shownDewAgentInSidebar = true
  private var taggedDewAgentLive: Bool?

  /// Tips point at the Ask Dew in its place: the top bar's buttons', or the sidebar's row's while its segment is live
  /// (under the floating panel, the panel header's copy has the tag; both registered, Tips could point at the covered one).
  private func tagDewAgent() {
    let live = sidebarButtonsLive
    guard shown.dewAgentInSidebar != shownDewAgentInSidebar || live != taggedDewAgentLive else { return }
    shownDewAgentInSidebar = shown.dewAgentInSidebar
    taggedDewAgentLive = live
    HintAnchors.tag(dewAgent, .dewAgentButton, when: !shownDewAgentInSidebar)
    HintAnchors.tag(sidebarDewAgent.hintTarget, .dewAgentButton, when: shownDewAgentInSidebar && live)
  }

  private func updateRows() {
    tagDewAgent()
    let split = self.split
    // `TopBarMainSegment(tab:)`'s `if let tab`: no page (an empty workspace, after a switch or a swipe chain), no row; the
    // pill kept drawing the last page's title and buttons (a swipe-chain run).
    let mainTab = split ? shown.mainPaneTab.tab : shown.focusedTab.tab
    if mainPill.tab !== mainTab { mainPill.tab = mainTab }
    let sideTab = split ? shown.sideTab.tab : nil
    if let sideTab {
      let pill = ensureSidePill()
      if pill.tab !== sideTab { pill.tab = sideTab }
    } else if let pill = sidePill, pill.tab != nil {
      pill.tab = nil
    }
    // The side row: an extension's side panel's title over its side card (`ExtensionSidePanelTitle`).
    // One that goes fades out in the next layout; a new one fades in there (`.transition(.opacity)`).
    if split, sideTab == nil, let id = shown.extensionSidePanelID {
      if extensionTitle?.id != id {
        if let old = extensionTitle { leavingTitles.append((old.view, old.fade)) }
        extensionTitle = ExtensionShellSlots.sidePanelTitle(app: app).map { view in
          view.isHidden = true
          view.clipsToBounds = true
          view.layer?.masksToBounds = true
          mainSegment.addSubview(view)
          return (id, view, OpacityTransition())
        }
      }
    } else if let old = extensionTitle {
      leavingTitles.append((old.view, old.fade))
      extensionTitle = nil
    }
    needsLayout = true
  }

  /// The row's top in the strip (TopBarView's `rowTop`).
  /// `DownloadsGlyph`: arrow.down.circle (a globe while the downloads show beside side pages), a progress bar under it
  /// while downloads run, in the accent the band's ink allows.
  private func lookDownloads(shown: Bool, ink: ToolbarInk?, look: NSAppearance?) {
    let has = shown && self.shown.hasDownloads
    guard has else { return }
    // A count of the downloads glyph's updates (perf harness, UIDownloadsGlyphTests): the glyph placed from what the
    // strip shows.
    DownloadsModel.glyphBodies += 1
    downloads.symbol = self.shown.downloadsGlobe ? "globe" : "arrow.down.circle"
    downloads.ink = ink
    downloads.progress = self.shown.downloadsProgress
    downloads.progressTint = Ink.accent(self.shown.accent, on: ink, appearance: look ?? effectiveAppearance)
  }

  /// A top bar button's laid-out size (here and the floating panel's header): its whole 35 pt
  /// (`Metrics.topBarButtonMaxWidth`) by 28, the most the top bar's stacks give it, not the glyph's own 29-33 pt
  /// (`intrinsicContentSize`, its ideal width). That is its hit area and where its glyph is centred
  /// (`ui/sidebar bottom`'s "Lazy Search not squeezed").
  static func buttonSize(_ button: TopBarButton) -> CGSize {
    CGSize(width: Metrics.topBarButtonMaxWidth, height: button.intrinsicContentSize.height)
  }

  /// Between the sidebar toggle and the sidebar's row over a sidebar (`HStack(spacing: 10)`): one gap after the toggle,
  /// the row's spacer inside the row's own stack, so Ask Dew and Lazy Search fit whole in a `wholeRowWidth` sidebar.
  static let leftRowGap: CGFloat = 10
  /// The narrowest sidebar whose row keeps Ask Dew and Lazy Search whole (about 75 pt after the toggle), and folds what
  /// has no room into a "…". Narrower (down to the narrowest sidebar, 180 pt), what has no room hides, with no "…":
  /// Ask Dew keeps its glyph, Lazy Search hides.
  static let wholeRowWidth: CGFloat = 210

  /// The left segment's buttons after the stoplights (TopBarLeftSegment's `buttons`, here and the floating panel's
  /// header): the sidebar toggle at `x`, then the sidebar's row ("Your buttons", `TopBarLeftSegment.row`): over a sidebar
  /// `width` wide at the segment's end (`HStack(spacing: 10) { toggle; HStack(spacing: 0) { Spacer(minLength: 0); row } }`,
  /// one gap after the toggle, the row offered all the room after it, so it folds only when short of it); on the band (`width` nil) just after the toggle,
  /// folding as it would over the sidebar at its saved width (`bandRoom`). Left out when it has nothing to show (and
  /// isn't being customized). Narrower than `wholeRowWidth`, what has no room hides, with no "…". Returns where the
  /// buttons end (the segment grows past `width` to keep them, `AtLeastWidthLayout`).
  static func placeSidebarRow(toggle: TopBarButton, row: ButtonCluster, probe: NSView, x: CGFloat, rowTop: CGFloat,
                              width: CGFloat?, bandRoom: CGFloat, put: (NSView, CGRect) -> Void) -> CGFloat {
    let rowHeight = Metrics.topBarRowHeight
    let toggleSize = buttonSize(toggle)
    put(toggle, CGRect(x: x, y: rowTop + (rowHeight - toggleSize.height) / 2, width: toggleSize.width, height: toggleSize.height))
    var end = x + toggleSize.width
    let showsRow = !row.state.items.isEmpty || row.state.editing
    let wasOverflow = row.showsOverflow
    row.showsOverflow = (width ?? .infinity) >= wholeRowWidth
    row.isHidden = !showsRow
    if showsRow {
      let rowX: CGFloat, rowWidth: CGFloat
      if let width {
        let room = width - Metrics.appMargin - end - leftRowGap
        rowWidth = row.fit(room: max(0, room))
        rowX = max(end + leftRowGap, width - Metrics.appMargin - rowWidth)
      } else {
        rowWidth = row.fit(room: bandRoom)
        rowX = end + 10
      }
      let nextFrame = CGRect(x: rowX, y: rowTop, width: rowWidth, height: rowHeight)
      let sizeChanged = abs(row.frame.width - nextFrame.width) > 0.5 || abs(row.frame.height - nextFrame.height) > 0.5
      put(row, nextFrame)
      if sizeChanged || row.needsLayout || row.layoutMotion != nil || wasOverflow != row.showsOverflow {
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
      }
      // On the band too it is as wide as its buttons (`AtMostWidthLayout`): the page's row follows them, its back button
      // never alone where the hidden sidebar would end.
      end = rowX + rowWidth
    }
    // The whole row takes drops while customizing (left of the first: before it).
    probe.frame = CGRect(x: x, y: rowTop, width: max(0, end - x), height: rowHeight)
    return end
  }

  /// The sidebar toggle's tooltip (`TopBarLeftSegment.sidebarToggleTitle`): "left panel", or "sidebar" with it on the right.
  static func sidebarToggleTitle(_ app: AppState) -> String {
    let layout = app.layout
    let name = layout.sidebarOnRight ? "sidebar" : "left panel"
    if layout.showLeftPanel { return !app.focus.focusMode && layout.leftPanelFloatingEnabled ? "Lock \(name)" : "Hide \(name)" }
    return "Show \(name)"
  }

  /// The sidebar toggle's right-click menu (`TopBarLeftSegment.toggle`'s `.contextMenu`): Sidebar Position, its choices,
  /// a check on the one shown.
  static func sidebarPositionMenu(_ app: AppState) -> NSMenu {
    let shown = app.layout.sidebarPlacementShown
    return Menus.menu([.menu("Sidebar Position", SidebarPlacement.allCases.map { placement in
      .button(placement.title, checked: placement == shown) { [weak app] in app?.sidebarPlacement = placement }
    })])
  }

  /// The sidebar's buttons mirrored (TopBarLeftSegment's `.sidebarButtons` / `.inlineSidebarButtons` parts, the sidebar on
  /// the window's right): the row, then the toggle ending at `maxX` on the outer edge. Heading a right sidebar's column or
  /// its floating panel the row starts at `minX` (`HStack(spacing: 10) { row; Spacer(minLength: 0); toggle }`); `packed`
  /// (the end of the right-hand cluster) it sits right before the toggle, 10 pt apart, as wide as its buttons. Returns
  /// where the buttons start.
  /// `fold`: packed, what it shows and its "…" lists, decided with the right-hand buttons (`SidebarRowFold`); nil, all
  /// of its buttons out.
  static func placeSidebarRowMirrored(toggle: TopBarButton, row: ButtonCluster, probe: NSView, minX: CGFloat, maxX: CGFloat,
                                      rowTop: CGFloat, packed: Bool, fold: ButtonFold? = nil, put: (NSView, CGRect) -> Void) -> CGFloat {
    let rowHeight = Metrics.topBarRowHeight
    let toggleSize = buttonSize(toggle)
    let toggleX = maxX - toggleSize.width
    put(toggle, CGRect(x: toggleX, y: rowTop + (rowHeight - toggleSize.height) / 2, width: toggleSize.width, height: toggleSize.height))
    var start = toggleX
    let showsRow = !row.state.items.isEmpty || row.state.editing || fold.map { !$0.folded.isEmpty || row.overflowProject != nil } == true
    row.showsOverflow = !packed || fold != nil
    row.isHidden = !showsRow
    if showsRow {
      let rowWidth = packed ? fold.map { row.show($0) } ?? row.fit(room: .infinity) : row.fit(room: max(0, toggleX - leftRowGap - minX))
      let rowX = packed ? toggleX - 10 - rowWidth : minX
      put(row, CGRect(x: rowX, y: rowTop, width: rowWidth, height: rowHeight))
      row.needsLayout = true
      row.layoutSubtreeIfNeeded()
      start = rowX
    }
    probe.frame = CGRect(x: start, y: rowTop, width: max(0, maxX - start), height: rowHeight)
    return start
  }

  /// The sidebar's row's room on the band (`TopBarLeftSegment.bandRoom`): what it would have over the sidebar at its saved
  /// width, after the window's buttons, the toggle and their spacing.
  static func bandRoom(savedWidth: CGFloat, fullScreen: Bool) -> CGFloat {
    let lights = fullScreen ? 0 : CGFloat(3) * Metrics.stoplightSize + 2 * Metrics.stoplightSpacing + 5 + 10
    return max(0, savedWidth - (fullScreen ? edgeInset : stoplightsInset) - lights - Metrics.topBarButtonMaxWidth - 10 - Metrics.appMargin)
  }

  /// The side page's pill's least room in split screen, before the buttons after it fold (`TopBarView.sidePillReserve`).
  nonisolated static let sidePillReserve: CGFloat = 120

  /// The row's top in the strip: 3 pt under the window's margin and 5 pt above the strip's end, the stoplights' centre
  /// 26 pt down as in macOS's unified toolbar (edge to edge, with no margin: 7 pt and 9 pt).
  static func rowTop(_ geometry: ShellGeometry) -> CGFloat {
    geometry.margin + (Metrics.topBarHeight - geometry.margin - Metrics.topBarRowHeight) / 2 - Metrics.topBarRowLift
  }

  /// A control's appearance: its band's colour scheme (nil: the window's), set only when it changes (setting it lays
  /// the view out again).
  private static func look(_ view: NSView, _ appearance: NSAppearance?) {
    if view.appearance?.name != appearance?.name { view.appearance = appearance }
  }

  /// TopBarView's `leftSegmentWay`: with a docked sidebar it slides with it (taking over from the floating panel's header,
  /// it fades in from the card's stoplights' place); without one it's wiped with the page's row, or leaves past the
  /// leading edge.
  private func leftWay(_ geometry: ShellGeometry, docked: Bool) -> TopBarSegment.Way {
    let slide = -(geometry.dockedSidebarColumn.maxX + Sidebar.shadowReach)
    if docked, panelWasShown {
      return .handoff(shift: shown.fullScreen ? 0 : Self.cardStoplightsInset - Self.stoplightsInset, slide: slide)
    }
    if docked { return .slide(slide) }
    return geometry.showsTopBarMainSegment
      ? .wipe(TopBarSegment.wipeRange(fullScreen: shown.fullScreen, edgeToEdge: geometry.input.edgeToEdge)) : .moveLeading
  }

  /// Each segment's liveness as its tooltips last followed it (`tipsFollowSegments`).
  private var tipsLeftLive = false
  private var tipsMainLive = false

  /// A tooltip already up goes when its segment is covered or starts leaving (its gate is only read as one opens; the
  /// page row's buttons stay drawn under the wipe until it ends): `.onChange(of: hidden)`'s dismiss, once per change.
  /// The dismiss reads and writes the tooltips' observable state, so it runs after the layout, not in it.
  private func tipsFollowSegments() {
    let left = sidebarButtonsLive, main = mainSegment.isLive
    let leftWent = tipsLeftLive && !left, mainWent = tipsMainLive && !main
    // Ask Dew's tag follows the left segment (it registers with Tips, so after the layout too).
    if left != tipsLeftLive { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.tagDewAgent() } } }
    tipsLeftLive = left
    tipsMainLive = main
    guard leftWent || mainWent else { return }
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        // Still gone (not back within the turn).
        if leftWent, !self.sidebarButtonsLive { self.toolTips.prefix(Self.leftTipCount).forEach { $0.dismiss() } }
        if mainWent, !self.mainSegment.isLive { self.toolTips.dropFirst(Self.leftTipCount).forEach { $0.dismiss() } }
      }
    }
  }

  override func layout() {
    super.layout()
    guard let geometry else { return }
    let s = shown
    let t = tints
    let rowTop = Self.rowTop(geometry)
    let rowHeight = Metrics.topBarRowHeight
    let mainInk = t.mainInk
    // The band's tint: the controls on a card's band take its colour scheme (nil: the window's), so a light page's band
    // in the Dark theme has dark ink (drawn in the window's appearance it was white on white).
    let mainLook = t.mainScheme?.appearance
    let sidebarVisible = geometry.topBarLeftSegmentWidth != nil

    leftSegment.frame = bounds
    marginChrome.isHidden = geometry.margin <= 0
    marginChrome.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, geometry.margin))
    mainSegment.frame = bounds
    // A segment coming back lays its controls out at their places at once: only the segment itself moves in. While it
    // was gone, its layout was left as it last was.
    let motion = layoutMotion
    defer { layoutMotion = motion }
    let leftArriving = geometry.showsTopBarLeftSegment && !leftSegment.isShown
    let mainArriving = geometry.showsTopBarMainSegment && !mainSegment.isShown

    // Left segment. Under the floating panel, which has its own, it keeps its width (the page's row stays put) and fades
    // out: its controls would show through the panel's glass, and be found twice. Leaving, it keeps its last layout.
    // The sidebar on the right: the stoplights alone (none in full screen); the floating panel doesn't cover them.
    let onRight = geometry.input.sidebarOnRight
    let rightColumnWidth = geometry.topBarSidebarSegmentWidth
    // Docking in place, the sidebar's buttons stay where the floating panel covers them until it lands (`heldUnderPanel`).
    let inline = onRight && (rightColumnWidth == nil || heldUnderPanel)
    let homeBefore = buttonsHome
    // Set (once) by `sideRowSplit` while the side title's width can fold the row; taken off otherwise.
    if !(onRight && inline && geometry.sideCard != nil), sidePill?.onTitleWidthChange != nil { sidePill?.onTitleWidthChange = nil }
    let home: ButtonsHome = !onRight ? .left : inline ? .inline : .sidebar
    // Moved to another band, they take its look as they're moved in (AppKit works out a view's appearance again as it
    // joins its new superview), before the ink below: on the move's curve too, or the toggle and Lazy Search switched
    // colour at once.
    if home != buttonsHome { fadesSidebarButtons(motion) { moveSidebarButtons(to: home) } } else { moveSidebarButtons(to: home) }
    // Back from the band beside the page (a right sidebar shown again): they slide to the column's head, so the segment
    // they land in is there at once. Fading in from clear, it hid them on the way: the toggle and Lazy Search went from
    // the band and came back in the sidebar a frame or two later.
    let buttonsSlideHome = homeBefore == .inline && buttonsHome == .sidebar
    sidebarToggle.symbol = onRight ? "sidebar.right" : "sidebar.left"
    sidebarToggle.chosen = shown.toggleIcon
    let showsLeft = geometry.showsTopBarLeftSegment && !(onRight && s.fullScreen)
    let covered = (geometry.sidebarPanelShown || heldUnderPanel) && !onRight
    layoutMotion = leftArriving ? nil : motion
    var rowEnd: CGFloat = 0
    // Customized only while the segment shows and the floating panel (which has its own row) doesn't cover it: the two
    // would register the same drop area.
    switch buttonsHome {
    case .left: sidebarRow.editable = showsLeft && !covered
    case .sidebar: sidebarRow.editable = true
    case .inline: sidebarRow.editable = geometry.showsTopBarMainSegment && !geometry.sidebarPanelShown && !heldUnderPanel
    }
    if showsLeft, onRight {
      let x = Self.cardStoplightsInset
      lights.isHidden = false
      let size = lights.intrinsicContentSize
      put(lights, CGRect(x: x, y: rowTop + (rowHeight - size.height) / 2, width: size.width, height: size.height))
      Self.look(lights, mainLook)
      rowEnd = x + size.width + 5
    } else if showsLeft {
      sidebarToggle.isHidden = false
      let onFrame = sidebarVisible
      var x = s.fullScreen ? Self.edgeInset : onFrame ? Self.stoplightsInset : Self.cardStoplightsInset
      lights.isHidden = s.fullScreen
      if !s.fullScreen {
        let size = lights.intrinsicContentSize
        put(lights, CGRect(x: x, y: rowTop + (rowHeight - size.height) / 2, width: size.width, height: size.height))
        x = lights.frame.maxX + 5 + 10
      }
      let segmentInk = sidebarVisible ? nil : mainInk
      sidebarToggle.ink = segmentInk
      sidebarRow.ink = segmentInk
      lazySearch.ink = segmentInk
      for view in [lights, sidebarToggle, sidebarRow, lazySearch, sidebarDewAgent] as [NSView] { Self.look(view, sidebarVisible ? nil : mainLook) }
      DewAgentButton.show(sidebarDewAgent, active: s.dewAgentActive, rewording: s.rewording, ink: segmentInk,
                           appearance: (sidebarVisible ? nil : mainLook) ?? effectiveAppearance)
      sidebarRow.layoutMotion = layoutMotion
      rowEnd = Self.placeSidebarRow(toggle: sidebarToggle, row: sidebarRow, probe: sidebarProbe, x: x, rowTop: rowTop,
                                    width: geometry.topBarLeftSegmentWidth,
                                    bandRoom: Self.bandRoom(savedWidth: s.savedSidebarWidth, fullScreen: s.fullScreen), put: put)
    }

    let leftWidth = showsLeft ? max(geometry.topBarLeftSegmentWidth ?? 0, rowEnd + Metrics.appMargin) : 0
    if showsLeft {
      put(leftChrome, CGRect(x: 0, y: 0, width: leftWidth, height: bounds.height))
      laidLeftWidth = leftWidth
    }
    // How it comes and goes: the way of the update that brings it, kept until it goes; it leaves by the last way it showed in.
    let way = leftWay(geometry, docked: sidebarVisible)
    if showsLeft {
      if leftArrived == nil { leftArrived = way }
      leftLeaving = way
    }
    layoutMotion = motion
    leftSegment.show(showsLeft, way: showsLeft ? (leftArrived ?? way) : leftLeaving, width: laidLeftWidth, motion: motion)
    if !showsLeft { leftArrived = nil }
    // Covered by the panel fades on the change's curve only while it shows: one coming in or gone is at once covered or
    // not, so a handoff doesn't fade in twice. A segment leaving keeps the opacity it last showed with; one gone takes
    // it on its next arrival.
    if showsLeft { leftSegment.setCovered(covered, motion: leftArriving ? nil : motion) }
    panelWasShown = covered
    // Under the panel or leaving, it stops asking for the system zoom button (`.nativeZoomButtonActive(!covered)`; a light
    // on its way out lets go at once), its tooltips, and accessibility: the panel's own header has them.
    lights.zoomActive = leftSegment.isLive
    // A cut left by a wipe that outlasted the arrival that turned it back goes once nothing moves it.
    leftSegment.settle()
    mainSegment.settle()
    // A right sidebar docked and shown: its buttons head its column on the frame, the toggle 15 pt in from the window's
    // right edge (`.sidebarButtons(outset: 0)`).
    sidebarSegment.frame = bounds
    if buttonsHome == .sidebar, let width = rightColumnWidth {
      let minX = bounds.width - width
      put(sidebarChrome, CGRect(x: minX, y: 0, width: width, height: bounds.height))
      sidebarToggle.isHidden = false
      // Back from the side card's band (the sidebar shown again): their ink fades over on the shell's curve as they slide.
      fadesSidebarButtons(layoutMotion) {
        for button in [sidebarToggle, lazySearch] { button.ink = nil }
        sidebarRow.ink = nil
        for view in [sidebarToggle, sidebarRow, lazySearch] as [NSView] { Self.look(view, nil) }
      }
      sidebarRow.layoutMotion = layoutMotion
      _ = Self.placeSidebarRowMirrored(toggle: sidebarToggle, row: sidebarRow, probe: sidebarProbe, minX: minX + Metrics.appMargin,
                                       maxX: bounds.width - Self.edgeInset, rowTop: rowTop, packed: false, put: put)
    }
    sidebarFade.show(sidebarSegment, geometry.showsTopBarSidebarSegment && rightColumnWidth != nil && !heldUnderPanel,
                     animation: buttonsSlideHome ? nil : motion)
    // The page's row and the right-hand buttons: wiped from the top as they come and go (`TopBarWipe`). Leaving, they keep
    // their last layout under the wipe.
    let wipe = TopBarSegment.wipeRange(fullScreen: s.fullScreen, edgeToEdge: geometry.input.edgeToEdge)
    mainSegment.show(geometry.showsTopBarMainSegment, way: .wipe(wipe), width: bounds.width, motion: layoutMotion)
    tipsFollowSegments()
    for chrome in [leftChrome, mainChrome, rightChrome] { chrome.alwaysShowTopBar = s.alwaysShowTopBar }
    guard geometry.showsTopBarMainSegment else { return }
    layoutMotion = mainArriving ? nil : motion
    // Right-hand buttons: on the main band, or the side card's while split screen is open; 15 pt from the right edge.
    // Behind a Peek, the page's row and the right-hand buttons hide at once and take no clicks, the band under them
    // neither (no drag, no double-click zoom).
    let showsMain = !s.peek
    mainChrome.isHidden = !showsMain
    rightChrome.isHidden = !showsMain
    let sideInk = t.sideInk
    let sideLook = t.sideScheme?.appearance
    let onSide = geometry.sideCard != nil && !geometry.input.rightPanelOverlay
    let rightInk = onSide ? sideInk : mainInk
    let rightLook = onSide ? sideLook : mainLook
    // On the shell's curve: a button moving to a band of the other scheme fades its glyph over (`changeMotion`).
    for button in [splitScreen, dewAgent, focusMode, downloads] {
      button.changeMotion = layoutMotion
      Self.look(button, rightLook)
    }
    Self.look(rightCluster, rightLook)
    // Focus mode's symbol and ink (the band it's on) move on the shell's curve.
    focusMode.symbol = s.focusMode ? "target" : "circle.circle"
    focusMode.setAccessibilityLabel(s.focusMode ? "Leave focus mode" : "Enter focus mode")
    let rewording = s.rewording
    DewAgentButton.show(dewAgent, active: s.dewAgentActive, rewording: rewording, ink: rightInk, appearance: rightLook ?? effectiveAppearance,
                         pulse: false)
    splitScreen.isEnabled = s.hasWorkspace
    for button in [splitScreen, dewAgent, focusMode, downloads] { button.ink = rightInk }
    rightCluster.ink = rightInk
    lookDownloads(shown: showsMain, ink: rightInk, look: rightLook)
    // "Your buttons" (`TopBarRightButtons`): the person's order, folded into a "…" when the row is short of room. Its room:
    // what the page's row leaves at its least (`TopBarRowLayout`: the pill's least, the card's inset and the 30 pt before
    // the buttons), or in split screen the side card's row less the side page's pill's least and the 30 pt between.
    let splitRow = geometry.sideCard != nil && !geometry.input.rightPanelOverlay
    // Where the cluster ends: 15 pt from the window's right edge; before a docked right column's segment, the card's inset
    // from its edge; with a right sidebar's buttons at its end, 10 pt before them.
    var end = rightColumnWidth.map { bounds.width - $0 - Self.cardInset } ?? bounds.width - 15
    inlineCovered = false
    // Beside the side page with a right sidebar's buttons after them: the right-hand buttons that show, decided with
    // the sidebar's row (`sideRowSplit`).
    var clusterShown: [ButtonLayout.Item]?
    if buttonsHome != .inline {
      sidebarRow.overflowBefore = nil
      sidebarRow.overflowProject = nil
      sidePill?.projectFold = nil
    }
    if buttonsHome == .inline {
      sidebarToggle.isHidden = !showsMain
      inlineCovered = geometry.sidebarPanelShown || heldUnderPanel
      // Onto the band beside the page (the sidebar hidden): their ink fades over on the shell's curve as they slide there,
      // as the right-hand buttons' does; at once, they switched colour on the first frame (a recording).
      fadesSidebarButtons(layoutMotion) {
        for button in [sidebarToggle, lazySearch] { button.ink = rightInk }
        sidebarRow.ink = rightInk
        for view in [sidebarToggle, sidebarRow, lazySearch] as [NSView] { Self.look(view, rightLook) }
      }
      sidebarRow.layoutMotion = layoutMotion
      // Held under a panel docking in place they keep their place and take no room: the page's row gets the docked
      // layout's on the change's curve, not at the landing.
      if showsMain, !heldUnderPanel {
        let split = sideRowSplit(geometry, end: end)
        sidebarRow.overflowBefore = split == nil ? nil : .builtIn(.lazySearch)
        sidePill?.projectFold = split?.project
        sidebarRow.overflowProject = split?.project == .folded ? sidePill?.tab : nil
        sidebarRow.openProject = { [weak self] anchor in self?.sidePill?.openProjectCard(from: anchor) }
        let start = Self.placeSidebarRowMirrored(toggle: sidebarToggle, row: sidebarRow, probe: sidebarProbe, minX: 0, maxX: end,
                                                 rowTop: rowTop, packed: true,
                                                 fold: split.map { ButtonFold(shown: $0.shown[1], folded: $0.folded, compactDewAgent: $0.compactDewAgent) },
                                                 put: put)
        clusterShown = split?.shown[0]
        // 10 pt before the toggle's group; with none of the right-hand buttons showing, the pill's 30 pt before it.
        end = start - (clusterShown?.isEmpty == true ? 0 : 10)
      } else if !showsMain {
        sidebarRow.isHidden = true
      }
      // Under the panel only their room (`.opacity(covered ? 0 : 1)`), on the change's curve.
      for view in [sidebarToggle, sidebarRow] as [NSView] {
        LayerMotion.set(view.layer!, "opacity", to: inlineCovered ? 0 : 1, animation: layoutMotion)
      }
    }
    let room: CGFloat
    if splitRow {
      let sideWidth = max(0, end - (geometry.mainCard.maxX - geometry.topBar.minX))
      room = sideWidth - ShellGeometry.handleColumn - Self.cardInset - 30 - (s.splitShowsSide ? Self.sidePillReserve : 0)
    } else {
      let start = showsLeft ? leftWidth : 0
      let minimum = mainPill.tab == nil ? 0 : (sidebarVisible ? Self.cardInset : 0) + 30 + s.mainPillMinimum
      room = end - start - minimum
    }
    rightCluster.layoutMotion = layoutMotion
    let clusterWidth = clusterShown.map { rightCluster.show(ButtonFold(shown: $0, folded: [])) } ?? rightCluster.fit(room: max(0, room))
    rightCluster.isHidden = !showsMain
    var right = end - clusterWidth
    if showsMain {
      let nextFrame = CGRect(x: right, y: rowTop, width: clusterWidth, height: rowHeight)
      let sizeChanged = abs(rightCluster.frame.width - nextFrame.width) > 0.5 || abs(rightCluster.frame.height - nextFrame.height) > 0.5
      put(rightCluster, nextFrame)
      if sizeChanged || rightCluster.needsLayout || layoutMotion != nil {
        rightCluster.needsLayout = true
        rightCluster.layoutSubtreeIfNeeded()
      }
    } else {
      right = end
    }
    for button in [splitScreen, dewAgent, focusMode, downloads] { button.changeMotion = nil }
    dewAgent.pulsing = rewording
    // The page's row: from the left segment (7 pt off a docked sidebar's column) to 30 pt before the right-hand buttons;
    // in split screen, to the main card's edge.
    let split = geometry.sideCard != nil && !geometry.input.rightPanelOverlay
    // The two chromes split the band where TopBarView's HStack does: the page's row's (`topbar.dragStrip`) up to the
    // right-hand buttons' group, which starts at its first button, or in split screen at the main card's right edge
    // (`sideRowWidth`); the buttons' (`topbar.dragStrip.right`) from there to the window's edge.
    let rightStart = min(bounds.width, max(leftWidth, split ? geometry.mainCard.maxX - geometry.topBar.minX : right))
    put(mainChrome, CGRect(x: leftWidth, y: 0, width: max(0, rightStart - leftWidth), height: bounds.height))
    // To a docked right column's own segment, else the window's edge.
    let chromeEnd = rightColumnWidth.map { bounds.width - $0 } ?? bounds.width
    put(rightChrome, CGRect(x: rightStart, y: 0, width: max(0, chromeEnd - rightStart), height: bounds.height))
    // The side row: from the handle's column (and 7 pt) past the main card's edge to 30 pt before the right-hand buttons;
    // the side page's pill, or an extension's side panel's title, or nothing over another side view. Their pages and
    // the title are set outside layout (`updateRows`).
    let sideTab = split ? sidePill?.tab : nil
    // The side row's group comes and goes on `.transition(.opacity)` under the change's curve (split screen opening or
    // closing); under a Peek at once. Leaving, it fades where it was, with what it last showed.
    for leaving in leavingTitles {
      // Hidden at once or once faded; taken out of the view tree after this layout, not during it.
      leaving.fade.show(leaving.view, false, animation: leaving.view.isHidden ? nil : layoutMotion) { [weak view = leaving.view] in
        DispatchQueue.main.async { MainActor.assumeIsolated { view?.removeFromSuperview() } }
      }
    }
    leavingTitles.removeAll()
    let sideArriving = sidePill.map { showsMain && split && sideTab != nil && !$0.rowFade.isShown($0) } ?? false
    if let sidePill { sidePill.rowFade.show(sidePill, showsMain && split && sideTab != nil, animation: layoutMotion) }
    let titleArriving = extensionTitle.map { showsMain && split && !$0.fade.isShown($0.view) } ?? false
    if let title = extensionTitle { title.fade.show(title.view, showsMain && split, animation: layoutMotion) }
    if showsMain && split {
      let start = geometry.mainCard.maxX - geometry.topBar.minX + ShellGeometry.handleColumn + Self.cardInset
      let frame = CGRect(x: start, y: rowTop, width: max(0, right - 30 - start), height: rowHeight)
      // Coming in, at its place at once (only its fade runs).
      if sideTab == nil, let view = extensionTitle?.view {
        Self.look(view, sideLook)
        if titleArriving { LayerMotion.set(view, frame: frame, animation: nil) } else { put(view, frame) }
      }
      if let sidePill {
        // The side row's group: its frame is its clip; the pill in it lays out at least its minimum wide from the leading
        // edge (cut at the row's height: the group's frame is the row's).
        let pillFrame = CGRect(x: start, y: rowTop, width: max(frame.width, sidePill.minimumWidth), height: rowHeight)
        sidePill.rowClip = CGRect(x: 0, y: 0, width: frame.width, height: rowHeight)
        sidePill.ink = sideInk
        Self.look(sidePill, sideLook)
        if sideArriving {
          LayerMotion.set(sidePill, frame: pillFrame, animation: nil)
          sidePill.needsLayout = true
        } else {
          put(sidePill, pillFrame)
        }
      }
    }
    mainPill.isHidden = !showsMain || mainPill.tab == nil
    if showsMain {
      let start = (showsLeft ? leftWidth : 0) + (sidebarVisible ? Self.cardInset : 0)
      let end = split ? geometry.mainCard.maxX - geometry.topBar.minX - Self.cardInset : right - 30
      mainPill.ink = mainInk
      Self.look(mainPill, mainLook)
      // The row's frame, padding included: from the left segment's end to the right-hand buttons, or in split screen to
      // the main card's edge. A pill that needs more lays out from its leading edge and the row cuts it there. Up and
      // down, past the row by the smaller of its top and bottom padding (kept symmetric: the pill's layer may be
      // flipped); nothing in it draws that far.
      let rowStart = showsLeft ? leftWidth : 0
      let rowEnd = split ? geometry.mainCard.maxX - geometry.topBar.minX : right
      let vertical = max(0, min(rowTop, bounds.height - rowTop - rowHeight))
      mainPill.rowClip = CGRect(x: rowStart - start, y: -vertical, width: max(0, rowEnd - rowStart), height: rowHeight + 2 * vertical)
      put(mainPill, CGRect(x: start, y: rowTop, width: max(end - start, mainPill.minimumWidth), height: rowHeight))
    }
  }
}

/// Whether the modal layer shows a Peek.
@MainActor
enum ModalLayerPeek {
  /// A Peek on top, or under an extension's window over it (`ModalCards.windowPeek`): the shell lays out for it either way.
  static func peekShown(_ app: AppState) -> Bool { app.cards.windowPeek != nil }
}

/// One of the top bar's segments as a whole (TopBarView's left segment, or its page row with the right-hand buttons): it
/// fills the bar, lets the pointer through where it has no control, and comes and goes as one layer, in the way its change
/// brings or takes it (`TopBarLeftSegmentMotion`, `TopBarWipe`), on the change's own curve; at once with animations off.
@MainActor
final class TopBarSegment: NSView {
  /// TopBarLeftSegmentMotion.Way.
  enum Way: Equatable {
    /// With a docked sidebar's slide, this far.
    case slide(CGFloat)
    /// Clipped from the top, shown down to the range's start when gone and its end when there (`TopBarWipe`).
    case wipe(ClosedRange<CGFloat>)
    /// Out past the leading edge, by its width.
    case moveLeading
    /// Taking over from the floating panel's header: fades in from `shift`; leaves with the docked sidebar's slide.
    case handoff(shift: CGFloat, slide: CGFloat)
  }

  /// `TopBarWipe.range`: gone, where the band's edge rests without the bar (the card's margin and its 1 pt outline; 0 in
  /// full screen); there, the whole bar (and the outline, but edge to edge).
  static func wipeRange(fullScreen: Bool, edgeToEdge: Bool) -> ClosedRange<CGFloat> {
    (fullScreen ? 0 : ShellGeometry.margin + 1)...(Metrics.topBarHeight + (edgeToEdge ? 0 : 1))
  }

  /// What moves: the segment's controls (the segment itself only fades, under the floating panel).
  let content = Passthrough()
  /// The wipe's clip: everything above `below` points from the top, reaching well past the other edges.
  private let cut = StillLayer()
  /// The last wipe's whole bar (where a cut opens to when the segment comes back another way).
  private var wipeWhole: CGFloat = Metrics.topBarHeight + 1
  private(set) var isShown = false
  /// Shown and not under the floating panel: its controls take the pointer, their tooltips and accessibility.
  var isLive: Bool { isShown && !covered }
  /// Each change of `isShown`: a departure ends (hides) only if nothing came after it.
  private var generation = 0
  private var covered = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    content.wantsLayer = true
    content.autoresizingMask = [.width, .height]
    super.addSubview(content)
    cut.backgroundColor = NSColor.black.cgColor
    cut.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  /// Controls go into the moving content.
  override func addSubview(_ view: NSView) { content.addSubview(view) }

  override func layout() {
    super.layout()
    content.frame = bounds
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    // Leaving (wiped, moved or faded away) or under the floating panel: nothing in it takes the pointer, wherever its
    // controls still are in AppKit's frames.
    guard !isHidden, !covered, isShown else { return nil }
    let hit = super.hitTest(point)
    return hit === self || hit === content ? nil : hit
  }

  override func accessibilityChildren() -> [Any]? { isLive ? super.accessibilityChildren() : [] }

  /// Shown, with a cut that no longer moves (an arrival's end left it to a wipe still running): the cut goes.
  func settle() {
    guard isShown, let layer = content.layer, layer.mask != nil, (cut.animationKeys() ?? []).isEmpty else { return }
    layer.mask = nil
  }

  /// Under the floating panel: faded out on the change's curve, and nothing in it takes the pointer.
  func setCovered(_ covered: Bool, motion: Animation?) {
    self.covered = covered
    guard let layer else { return }
    LayerMotion.set(layer, "opacity", to: covered ? 0 : 1, animation: motion)
  }

  /// Shows or hides it in `way` (`width`: its laid-out width, for `.moveLeading`), on `motion`.
  func show(_ shown: Bool, way: Way, width: CGFloat, motion: Animation?) {
    guard shown != isShown else { return }
    isShown = shown
    generation += 1
    let current = generation
    let motion = motion.flatMap { AnimationPolicy.app($0) }
    if shown {
      // Turned back while leaving: from where it shows now (the additive motions sum), not from the away state at once.
      let leaving = !isHidden
      isHidden = false
      guard let motion else { return rest() }
      if !leaving { apply(way, progress: 0, arriving: true, width: width, animation: nil) }
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak self] in
        MainActor.assumeIsolated {
          // The cut goes once nothing moves it (a departure's wipe still running under a shorter arrival keeps it).
          guard let self, self.generation == current, self.isShown, (self.cut.animationKeys() ?? []).isEmpty else { return }
          self.content.layer?.mask = nil
        }
      }
      apply(way, progress: 1, arriving: true, width: width, animation: motion)
      CATransaction.commit()
    } else {
      guard let motion else {
        isHidden = true
        return rest()
      }
      // Hidden when its motions end; if nothing moves (already away), at once.
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.generation == current, !self.isShown else { return }
          self.isHidden = true
          self.rest()
        }
      }
      apply(way, progress: 0, arriving: false, width: width, animation: motion)
      CATransaction.commit()
    }
  }

  /// `TopBarLeftSegmentMotion.apply`: one chain for every way, `progress` 0 (away) → 1 (in place).
  private func apply(_ way: Way, progress: CGFloat, arriving: Bool, width: CGFloat, animation: Animation?) {
    guard let layer = content.layer else { return }
    let away = 1 - progress
    var shift: CGFloat = 0, widths: CGFloat = 0, alpha: CGFloat = 1, below: CGFloat?, whole: CGFloat = 0
    switch way {
    case .slide(let distance):
      shift = away * distance
    case .wipe(let range):
      below = range.lowerBound + progress * (range.upperBound - range.lowerBound)
      whole = range.upperBound
      wipeWhole = range.upperBound
    case .moveLeading:
      widths = away
    case .handoff(let from, let slide):
      if arriving {
        alpha = progress
        shift = away * from
      } else {
        shift = away * slide
      }
    }
    LayerMotion.set(layer, "sublayerTransform.translation.x", to: shift - widths * width, animation: animation)
    LayerMotion.set(layer, "opacity", to: alpha, animation: animation)
    if below == nil, layer.mask != nil {
      // Another way after a wipe (left by the wipe, back with a docked sidebar's slide): the cut opens to the whole bar on
      // the same curve (at once without one), so what was wiped away doesn't pop back on the first frame.
      if animation == nil {
        LayerMotion.stop(cut, "bounds.size")
        LayerMotion.stop(cut, "position")
        layer.mask = nil
      } else {
        LayerMotion.set(cut, frame: cutRect(below: wipeWhole, in: layer), animation: animation)
      }
    }
    if let below {
      if layer.mask == nil {
        // From where it shows now: the whole bar, the wipe's end (TopBarWipe's identity), so a departure cuts from its first frame.
        cut.frame = cutRect(below: whole, in: layer)
        layer.mask = cut
      }
      LayerMotion.set(cut, frame: cutRect(below: max(0, below), in: layer), animation: animation)
    }
  }

  /// Everything above `below` points from the top, in the content layer's own coordinates.
  private func cutRect(below: CGFloat, in layer: CALayer) -> CGRect {
    let reach: CGFloat = 4000
    let height = reach + below
    let y = layer.contentsAreFlipped() ? -reach : bounds.height - below
    return CGRect(x: -reach, y: y, width: bounds.width + 2 * reach, height: height)
  }

  /// In place, whole, unclipped.
  private func rest() {
    guard let layer = content.layer else { return }
    // Any motion still running ends here (setting a value already at its end leaves a motion of it going).
    LayerMotion.stop(layer, "sublayerTransform.translation.x")
    LayerMotion.stop(layer, "opacity")
    LayerMotion.stop(cut, "bounds.size")
    LayerMotion.stop(cut, "position")
    LayerMotion.set(layer, "sublayerTransform.translation.x", to: 0, animation: nil)
    LayerMotion.set(layer, "opacity", to: 1, animation: nil)
    layer.mask = nil
  }

  /// The segment's moving content: the pointer passes through where there's no control.
  final class Passthrough: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  }
}

/// The floating sidebar shows over it: no tooltip of its buttons through the panel (RootView's `dewToolTipUnderPanel`).
extension TopBar: ToolTipUnderPanel {}

/// `.transition(.opacity)` for a view shown and hidden in a layout: coming in, it fades from clear where it's laid out;
/// going, it fades out where it is, taking no clicks (its asks `leaving`), and is then hidden. At once without an
/// animation (or with animations off).
@MainActor
final class OpacityTransition {
  /// Fading out: the view takes no clicks and is out of the accessibility tree.
  private(set) var leaving = false
  /// Each show / hide: a departure hides the view only if nothing came after it.
  private var generation = 0

  /// Shown, or on its way in (not gone, not leaving).
  func isShown(_ view: NSView) -> Bool { !view.isHidden && !leaving }

  /// Shows or hides `view` under `animation`; `gone` runs once it's hidden.
  func show(_ view: NSView, _ on: Bool, animation: Animation?, gone: (() -> Void)? = nil) {
    guard on != isShown(view) else { return }
    generation += 1
    guard let layer = view.layer else {
      leaving = false
      view.isHidden = !on
      if !on { gone?() }
      return
    }
    if on {
      let wasHidden = view.isHidden
      leaving = false
      view.isHidden = false
      // From clear when it comes in; from where it shows when it's turned back while leaving (the motions add).
      if wasHidden, animation != nil { LayerMotion.set(layer, "opacity", to: 0, animation: nil) }
      LayerMotion.set(layer, "opacity", to: 1, animation: animation)
      return
    }
    guard animation != nil, view.window != nil else {
      leaving = false
      view.isHidden = true
      LayerMotion.set(layer, "opacity", to: 1, animation: nil)
      gone?()
      return
    }
    leaving = true
    let current = generation
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self, weak view] in
      MainActor.assumeIsolated {
        guard let self, let view, self.generation == current, self.leaving else { return }
        self.leaving = false
        view.isHidden = true
        // Whole again for its next arrival (which fades it from clear itself).
        if let layer = view.layer { LayerMotion.set(layer, "opacity", to: 1, animation: nil) }
        gone?()
      }
    }
    LayerMotion.set(layer, "opacity", to: 0, animation: animation)
    CATransaction.commit()
  }
}

extension ShellGeometry.Input {
  /// The main window's shell input at `size` (RootView's `input(size:)`, the root's `RootView.input(size:)`, line for
  /// line): what both the root's geometry and the top bar's split screen are made from, so the two never disagree.
  @MainActor
  static func rootShell(_ app: AppState, size: CGSize) -> ShellGeometry.Input {
    ShellGeometry.Input(
      layout: app.layout,
      windowSize: size,
      sidebarWidth: app.sidebar.liveResizeWidth,
      rightPanelWidth: app.rightPanel.showing ? app.rightPanel.width : 0,
      rightPanelOverlay: app.rightPanel.showHover,
      edgeToEdge: app.isFullScreen && app.focus.focusMode,
      hasNotch: NSScreen.main?.safeAreaInsets.top ?? 0 > 0)
  }
}

/// Ask Dew (TopBarView.swift's `TopBarDewAgentButton`), in the sidebar's row by default ("Ask Dew" on a raised key,
/// `make(raised:)`) or in the top bar's buttons: Dew's sparkle, filled in Dew Agent's colour while the chat shows or the page is being reworded (then it pulses); its tooltips;
/// "Ask Dew" to VoiceOver. It stays with Ask Dew off in Settings › AI: pressed, it opens Settings there
/// (`AppState.dewAgentChatAction`).
@MainActor
enum DewAgentButton {
  /// `raised`: in the sidebar's row, "Ask Dew" on its raised key (`TopBarDewAgentButton(raised: true)`).
  static func make(app: AppState, raised: Bool = false) -> TopBarButton {
    let button = TopBarButton(symbol: DewSymbol.dewAgent.rawValue, identifier: "topbar.dewAgent")
    if raised { button.makeKey(title: "Ask Dew", app: app) }
    button.setAccessibilityLabel("Ask Dew")
    button.action = { [weak app] in app?.commandSystem?.env.run(.toggleAssistant) }
    return button
  }

  static func toolTip(on button: TopBarButton, app: AppState) -> ToolTip {
    ToolTip(on: button, app: app) { [weak app, weak button] in
      guard let app else { return [] }
      // On its key the words already say "Ask Dew": the tooltip invites a question instead (`TopBarDewAgentButton`).
      if button?.keyTitle != nil { return [DewToolTip("Questions? Just ask Dew", shortcut: app.keycaps(.toggleAssistant))] }
      // Its click opens the chat and nothing else, so it names only that (no "Reword page/selection" line).
      return [DewToolTip("Ask Dew", shortcut: app.keycaps(.toggleAssistant))]
    }
  }

  /// Its look on its band (`ink`, in `appearance`): lit while the chat shows or a reword runs; `pulse` false leaves the
  /// pulse to the caller (the top bar sets it after its layout).
  static func show(_ button: TopBarButton, active: Bool, rewording: Bool, ink: ToolbarInk?, appearance: NSAppearance, pulse: Bool = true) {
    let lit = active || rewording
    button.symbol = (lit ? DewSymbol.dewAgentFilled : DewSymbol.dewAgent).rawValue
    button.tint = lit ? Ink.accent(BrandColor.fig.nsColor, on: ink, appearance: appearance) : nil
    button.ink = ink
    if pulse { button.pulsing = rewording }
  }
}

/// The right sidebar's buttons' segment in the top bar: framed to the whole bar, it takes no click of its own (only its
/// chrome and buttons do, as `TopBarSegment`), and none, nor accessibility, while it fades out (`isLive`).
final class FlippedSegment: NSView {
  override var isFlipped: Bool { true }
  /// Shown and not on its way out.
  var isLive: () -> Bool = { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard isLive() else { return nil }
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  override func accessibilityChildren() -> [Any]? { isLive() ? super.accessibilityChildren() : [] }
}
