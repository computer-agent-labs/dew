import AppKit
import DewCore

/// The top bar (TopBar/TopBarView.swift, in AppKit): 48 pt, its 30 pt row centred on the cards' band below the top
/// margin. The left segment (stoplights, sidebar toggle, Lazy Search) heads a docked sidebar on the frame, or sits on the
/// main card's band; then the page's row; the right-hand buttons end 15 pt from the window's right edge.
///
/// Built so far: the left segment and the right-hand buttons with their tooltips, the page's row (back / forward, the
/// title pill), the split screen's side row, the downloads button. Not yet: the left segment's arrival and departure and the
/// focus-mode wipe (`TwinStub`).
@MainActor
final class TwinTopBar: NSView {
  private let app: AppState
  private let lights: TwinTrafficLights
  private let sidebarToggle: TwinTopBarButton
  private let lazySearch: TwinTopBarButton
  private let focusMode: TwinTopBarButton
  private let dewAgent: TwinTopBarButton
  private let splitScreen: TwinTopBarButton
  /// While there are downloads: the Downloads side view's button (`DownloadsGlyph`) and a hairline before split screen.
  private let downloads: TwinTopBarButton
  private let downloadsDivider = CALayer()
  private let mainPill: TwinTitlePill
  /// Split screen: the side page's back / forward and title pill, before the right-hand buttons over the side card.
  private let sidePill: TwinTitlePill
  /// An extension's side panel's title in the side row (group 3's `TwinExtensionSidePanelTitle`), by extension.
  private var extensionTitle: (id: String, view: NSView)?
  private var geometry: ShellGeometry?
  private var observation: TwinObservation?
  /// The buttons' tooltips (TopBarView's `dewToolTip`s).
  private var toolTips: [TwinToolTip] = []
  /// The window's drag surface, double-click zoom and "Always show top bar" menu (`TopBarWindowChrome`), under each
  /// segment; the left one's hover keeps a shown sidebar open.
  private let leftChrome = TopBarChromeNSView()
  private let mainChrome = TopBarChromeNSView()

  /// Space between a card's edge and the controls on its band (TopBarView's).
  static let cardInset: CGFloat = 7
  static let stoplightsInset: CGFloat = 15
  static let cardStoplightsInset: CGFloat = 23

  init(app: AppState) {
    self.app = app
    lights = TwinTrafficLights(app: app)
    sidebarToggle = TwinTopBarButton(symbol: "sidebar.left", identifier: "topbar.sidebarToggle")
    lazySearch = TwinTopBarButton(symbol: "magnifyingglass", identifier: "topbar.lazySearch")
    focusMode = TwinTopBarButton(symbol: "circle.circle", identifier: "topbar.focusMode")
    dewAgent = TwinTopBarButton(symbol: DewSymbol.dewAgent.rawValue, identifier: "topbar.dewAgent")
    splitScreen = TwinTopBarButton(symbol: "sidebar.right", identifier: "topbar.splitScreen")
    downloads = TwinTopBarButton(symbol: "arrow.down.circle", identifier: "topbar.downloads")
    mainPill = TwinTitlePill(app: app, side: false)
    sidePill = TwinTitlePill(app: app, side: true)
    super.init(frame: .zero)
    wantsLayer = true
    for view in [leftChrome, mainChrome, lights, sidebarToggle, lazySearch, mainPill, sidePill, focusMode, dewAgent, downloads, splitScreen] as [NSView] {
      addSubview(view)
    }
    downloadsDivider.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(downloadsDivider)
    downloads.action = { [weak app] in app?.toggleSideView(.downloadManager) }
    leftChrome.onHover = { [weak app] inside in
      guard let app else { return }
      app.layout.hoveringLeftPanel = inside && app.layout.showLeftPanel
    }
    for chrome in [leftChrome, mainChrome] {
      chrome.setAlwaysShowTopBar = { [weak app] on in
        guard let app else { return }
        app.preferences.enableAutoHideTopBar = !on
        app.layout.autoHideTopBar = !on
      }
    }
    sidebarToggle.action = { [weak app] in
      guard let app else { return }
      withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
    }
    lazySearch.action = { [weak app] in app?.openCommandBar?(CommandBarRequest(mode: .search)) }
    focusMode.action = { [weak app] in
      guard let app else { return }
      let toast = withFocusModeToggle { app.focus.toggleFocusMode() }
      DispatchQueue.main.async { MainActor.assumeIsolated { app.toasts.post(toast) } }
    }
    dewAgent.action = { [weak app] in app?.commandSystem?.env.run(.toggleAssistant) }
    splitScreen.action = { [weak app] in app?.toggleSplitScreen() }
    laidFullScreen = app.isFullScreen
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] _ in
      guard let self else { return }
      // `.animationWrapper(.fastSnap, value: app.isFullScreen)` (the strip's and the left segment's): full screen taking the
      // stoplights away or bringing them back, the buttons after them and the page's row glide (TwinPanelHeader's too).
      guard self.app.isFullScreen != self.laidFullScreen else { self.needsLayout = true; return }
      self.laidFullScreen = self.app.isFullScreen
      self.layoutMotion = AnimationPolicy.app(.fastSnap)
      self.needsLayout = true
      self.layoutSubtreeIfNeeded()
      self.layoutMotion = nil
    })
    toolTips = [
      TwinToolTip(on: sidebarToggle, app: app) { [weak app] in
        guard let app else { return [] }
        let layout = app.layout
        let title = layout.showLeftPanel
          ? (!app.focus.focusMode && layout.leftPanelFloatingEnabled ? "Lock left panel" : "Hide left panel") : "Show left panel"
        return [DewToolTip(title, shortcut: app.keycaps(.toggleLeftPanel))]
      },
      TwinToolTip(on: lazySearch, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip("Lazy Search", shortcut: app.keycaps(.lazySearch))]
      },
      TwinToolTip(on: focusMode, app: app) { [weak app] in
        guard let app else { return [] }
        let on = app.focus.focusMode
        return [DewToolTip("\(on ? "Leave" : "Enter") focus mode",
                           shortcut: on ? app.keycaps(Shortcut(.escape, .command)) : app.keycaps(.focusMode))]
      },
      TwinToolTip(on: dewAgent, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip("Ask Dew", shortcut: app.keycaps(.toggleAssistant)), DewToolTip("Reword page/selection")]
      },
      TwinToolTip(on: downloads, app: app) { [weak app] in
        guard let app else { return [] }
        let showing = app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
        return [DewToolTip(showing ? "Hide downloads" : "Show downloads")]
      },
      TwinToolTip(on: splitScreen, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip("\(app.rightPanel.showing ? "Close" : "Open") split screen", shortcut: app.keycaps(.toggleRightPanel))]
      },
    ]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func place(_ geometry: ShellGeometry, motion: Animation?) {
    self.geometry = geometry
    layoutMotion = motion
    TwinLayerMotion.set(self, frame: geometry.topBar, animation: motion)
    needsLayout = true
    // At once, under the change's curve: SwiftUI moves the bar's insides with it on every frame.
    layoutSubtreeIfNeeded()
    layoutMotion = nil
  }

  /// The curve the next layout's moves run on (the shell's change), nil otherwise.
  private var layoutMotion: Animation?
  /// Full screen as last laid out: a change moves the bar's insides on fastSnap.
  private var laidFullScreen = false

  private func put(_ view: NSView, _ frame: CGRect) {
    TwinLayerMotion.set(view, frame: frame, animation: layoutMotion)
    // A pill lays its insides out on the same curve.
    if let pill = view as? TwinTitlePill, layoutMotion != nil {
      pill.layoutMotion = layoutMotion
      pill.needsLayout = true
      pill.layoutSubtreeIfNeeded()
      pill.layoutMotion = nil
    }
  }

  private func readState() {
    _ = app.isFullScreen
    _ = app.focus.focusMode
    _ = app.rightPanel.showing
    _ = app.rightPanel.sideViewType
    _ = app.currentWorkspace == nil
    _ = app.mainPaneTab?.liveState.isDewAgentRewording
    _ = app.backend?.ai.isOn(.chat)
    _ = PaneToolbarTint.main(app, palette: app.palette).ink
    _ = app.preferences.enableAutoHideTopBar
    _ = app.focusedTab
    _ = app.mainPaneTab
    _ = app.splitScreenShowsSideTab
    _ = app.downloads.hasDownloads
    _ = app.downloads.aggregateProgress
    _ = app.currentWorkspace?.secondaryTabs.isEmpty
    _ = app.currentWorkspace?.secondaryTab?.id
    _ = PaneToolbarTint.side(app, palette: app.palette).ink
  }

  /// The row's top in the strip (TopBarView's `rowTop`).
  /// `DownloadsGlyph`: arrow.down.circle (a globe while the downloads show beside side pages), a progress bar under it
  /// while downloads run, in the accent the band's ink allows.
  private func placeDownloads(_ right: inout CGFloat, shown: Bool, ink: ToolbarInk?, rowTop: CGFloat) {
    let has = shown && app.downloads.hasDownloads
    downloads.isHidden = !has
    downloadsDivider.isHidden = !has
    guard has else { return }
    let rowHeight = Metrics.topBarRowHeight
    let showing = app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
    downloads.symbol = showing && app.currentWorkspace?.secondaryTabs.isEmpty == false ? "globe" : "arrow.down.circle"
    downloads.ink = ink
    downloads.progress = app.downloads.aggregateProgress
    downloads.progressTint = TwinInk.accent(app.palette.accent, on: ink, appearance: effectiveAppearance)
    right -= 1
    downloadsDivider.frame = CGRect(x: right, y: rowTop + 5, width: 1, height: rowHeight - 10)
    downloadsDivider.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor(in: effectiveAppearance)
    let size = downloads.intrinsicContentSize
    right -= size.width
    put(downloads, CGRect(x: right, y: rowTop + (rowHeight - size.height) / 2, width: size.width, height: size.height))
  }

  static func rowTop(_ geometry: ShellGeometry) -> CGFloat {
    geometry.margin + (Metrics.topBarHeight - geometry.margin - Metrics.topBarRowHeight) / 2
  }

  override func layout() {
    super.layout()
    guard let geometry else { return }
    let rowTop = Self.rowTop(geometry)
    let rowHeight = Metrics.topBarRowHeight
    let mainInk = PaneToolbarTint.main(app, palette: app.palette).ink
    let sidebarVisible = geometry.topBarLeftSegmentWidth != nil

    // Left segment.
    let showsLeft = geometry.showsTopBarLeftSegment && !geometry.sidebarPanelShown
    for view in [lights, sidebarToggle, lazySearch] as [NSView] { view.isHidden = !showsLeft }
    if showsLeft {
      let onFrame = sidebarVisible
      var x = onFrame || app.isFullScreen ? Self.stoplightsInset : Self.cardStoplightsInset
      lights.isHidden = app.isFullScreen
      if !app.isFullScreen {
        let size = lights.intrinsicContentSize
        put(lights, CGRect(x: x, y: rowTop + (rowHeight - size.height) / 2, width: size.width, height: size.height))
        x = lights.frame.maxX + 5 + 10
      }
      let segmentInk = sidebarVisible ? nil : mainInk
      sidebarToggle.ink = segmentInk
      lazySearch.ink = segmentInk
      let toggleSize = sidebarToggle.intrinsicContentSize
      put(sidebarToggle, CGRect(x: x, y: rowTop + (rowHeight - toggleSize.height) / 2, width: toggleSize.width, height: toggleSize.height))
      let searchSize = lazySearch.intrinsicContentSize
      let searchX: CGFloat
      if let width = geometry.topBarLeftSegmentWidth {
        // At the segment's end, over a sidebar; hidden when it no longer fits (a sidebar dragged narrower).
        searchX = max(sidebarToggle.frame.maxX + 10, width - Metrics.appMargin - searchSize.width)
        lazySearch.isHidden = width < Metrics.sidebarMinWidth && searchX + searchSize.width + Metrics.appMargin > width
      } else {
        searchX = sidebarToggle.frame.maxX + 10
      }
      put(lazySearch, CGRect(x: searchX, y: rowTop + (rowHeight - searchSize.height) / 2, width: searchSize.width, height: searchSize.height))
    }

    let leftWidth = showsLeft ? max(geometry.topBarLeftSegmentWidth ?? 0, lazySearch.isHidden ? sidebarToggle.frame.maxX + Metrics.appMargin
                                                                                          : lazySearch.frame.maxX + Metrics.appMargin) : 0
    leftChrome.isHidden = !showsLeft
    mainChrome.isHidden = !geometry.showsTopBarMainSegment
    put(leftChrome, CGRect(x: 0, y: 0, width: leftWidth, height: bounds.height))
    put(mainChrome, CGRect(x: leftWidth, y: 0, width: max(0, bounds.width - leftWidth), height: bounds.height))
    for chrome in [leftChrome, mainChrome] { chrome.alwaysShowTopBar = !app.preferences.enableAutoHideTopBar }

    // Right-hand buttons: on the main band, or the side card's while split screen is open; 15 pt from the right edge.
    let showsMain = geometry.showsTopBarMainSegment && !ModalLayerTwin.peekShown(app)
    let sideInk = PaneToolbarTint.side(app, palette: app.palette).ink
    let rightInk = geometry.sideCard != nil && !geometry.input.rightPanelOverlay ? sideInk : mainInk
    // LayerSymbol: its symbol (focus mode) and ink (the band it's on) move on the shell's curve.
    focusMode.changeMotion = layoutMotion
    focusMode.symbol = app.focus.focusMode ? "target" : "circle.circle"
    let dewAgentActive = app.rightPanel.showing && app.rightPanel.sideViewType == .assistant
    let rewording = app.mainPaneTab?.liveState.isDewAgentRewording == true
    let showsDewAgent = dewAgentActive || rewording || app.backend?.ai.isOn(.chat) != false
    // Dew's sparkle (`DewImage.symbol(.dewAgent)`); filled in Dew Agent's colour while the chat shows or a reword runs (the
    // reword's pulse isn't built).
    dewAgent.changeMotion = layoutMotion
    dewAgent.symbol = (dewAgentActive || rewording ? DewSymbol.dewAgentFilled : DewSymbol.dewAgent).rawValue
    dewAgent.tint = dewAgentActive || rewording ? TwinInk.accent(BrandColor.fig.nsColor, on: rightInk, appearance: effectiveAppearance) : nil
    splitScreen.isEnabled = app.currentWorkspace != nil
    var right = bounds.width - 15
    for (button, shown) in [(splitScreen, true), (dewAgent, showsDewAgent), (focusMode, true)] {
      button.ink = rightInk
      button.isHidden = !showsMain || !shown
      guard showsMain, shown else { continue }
      let size = button.intrinsicContentSize
      right -= size.width
      put(button, CGRect(x: right, y: rowTop + (rowHeight - size.height) / 2, width: size.width, height: size.height))
      // Downloads and its hairline (`Divider`, 5 pt off the row's top and bottom, at 50 %) share split screen's group.
      if button === splitScreen { placeDownloads(&right, shown: showsMain, ink: rightInk, rowTop: rowTop) }
      // The two groups (focus + Dew Agent, then split screen) are 8 pt apart (SwiftUI's HStack spacing).
      if button === splitScreen { right -= 8 }
    }
    focusMode.changeMotion = nil
    if showsDewAgent { TwinStub.notBuilt("Dew Agent top bar glyph") }
    // The page's row: from the left segment (7 pt off a docked sidebar's column) to 30 pt before the right-hand buttons.
    // Split screen: the main page's (its side row is not built yet).
    let split = geometry.sideCard != nil && !geometry.input.rightPanelOverlay
    // The side row: from the handle's column (and 7 pt) past the main card's edge to 30 pt before the right-hand buttons;
    // the side page's pill, or an extension's side panel's title (not built yet), or nothing over another side view.
    let sideTab = app.splitScreenShowsSideTab ? app.currentWorkspace?.secondaryTab : nil
    sidePill.isHidden = !(showsMain && split && sideTab != nil)
    if showsMain && split {
      let start = geometry.mainCard.maxX - geometry.topBar.minX + ShellGeometry.handleColumn + Self.cardInset
      if sideTab == nil, let id = app.rightPanel.extensionSidePanelID {
        if extensionTitle?.id != id {
          extensionTitle?.view.removeFromSuperview()
          extensionTitle = Group3Shell.sidePanelTitle(app: app).map { view in addSubview(view); return (id, view) }
        }
        if let view = extensionTitle?.view { put(view, CGRect(x: start, y: rowTop, width: max(0, right - 30 - start), height: rowHeight)) }
      } else if let old = extensionTitle {
        old.view.removeFromSuperview()
        extensionTitle = nil
      }
      sidePill.tab = sideTab
      sidePill.ink = sideInk
      put(sidePill, CGRect(x: start, y: rowTop, width: max(0, right - 30 - start), height: rowHeight))
    }
    if !(showsMain && split), let old = extensionTitle {
      old.view.removeFromSuperview()
      extensionTitle = nil
    }
    mainPill.isHidden = !showsMain
    if showsMain {
      let start = (showsLeft ? leftWidth : 0) + (sidebarVisible ? Self.cardInset : 0)
      let end = split ? geometry.mainCard.maxX - geometry.topBar.minX - Self.cardInset : right - 30
      mainPill.tab = split ? app.mainPaneTab : app.focusedTab
      mainPill.ink = mainInk
      put(mainPill, CGRect(x: start, y: rowTop, width: max(0, end - start), height: rowHeight))
    }
  }
}

/// ModalLayer's Peek check without SwiftUI (ShellChrome.swift's `ModalLayer.peekShown`).
@MainActor
enum ModalLayerTwin {
  static func peekShown(_ app: AppState) -> Bool {
    guard case .popup(let handle, _)? = app.modals.current else { return false }
    return app.runtime.isPeek(handle)
  }
}
