import AppKit
import DewCore

/// The floating sidebar panel's header (TopBar/TopBarView.swift's `TopBarLeftSegment(floating: true)`, in AppKit): the
/// stoplights and the sidebar toggle exactly where the top bar has them on the band under the panel (23 pt from the
/// window's edge, 15 in full screen without the stoplights), 10 pt apart (the stoplights 5 more), and the sidebar's row
/// ("Your buttons": Lazy Search by default) at the panel's end, 8 pt in, folding into its "…" when short of room; on the
/// window's drag surface, whose hover keeps the panel open. Customized here while the panel shows.
@MainActor
final class TwinPanelHeader: NSView {
  private let app: AppState
  private let lights: TwinTrafficLights
  private let sidebarToggle = TwinTopBarButton(symbol: "sidebar.left", identifier: "topbar.sidebarToggle")
  private let lazySearch = TwinTopBarButton(symbol: "magnifyingglass", identifier: "topbar.lazySearch")
  private let chrome = TopBarChromeNSView()
  private let row: TwinButtonCluster
  private let rowProbe = TwinAnchorHost()
  private var toolTips: [TwinToolTip] = []
  private var observation: TwinObservation?
  /// Its row's top inside it, and the panel's left edge in the window.
  private var rowTop: CGFloat = 0
  private var minX: CGFloat = 0
  var layoutMotion: Animation?
  /// Fading out (the panel locked into the docked column): no clicks, no hover, not in the accessibility tree.
  ///
  /// Out, its sidebar toggle and Lazy Search report no E2E frames either: today's floating segment isn't in the window
  /// then, so the ids find the top bar's own buttons over the docked sidebar. This one stays drawn at opacity 0, laid
  /// out for the panel's width when it last showed, and E2E found its Lazy Search instead (`ui/sidebar bottom`: 307 pt at
  /// every sidebar width).
  var isHiddenWhenOut = false {
    didSet {
      lights.zoomActive = !isHiddenWhenOut
      guard isHiddenWhenOut != oldValue else { return }
      row.editable = panelShown && !isHiddenWhenOut
      needsLayout = true
      for (button, id) in [(sidebarToggle, "topbar.sidebarToggle"), (lazySearch, "topbar.lazySearch")] {
        if isHiddenWhenOut { E2EViewFramesTwin.untag(button) } else { E2EViewFramesTwin.tag(button, id) }
      }
      // (Its Lazy Search is one Tips can point at only while it shows, as its E2E frame.)
      HintAnchors.tag(lazySearch, .lazySearchButton, when: !isHiddenWhenOut)
    }
  }

  /// The floating panel is on screen (`SidebarContainer`'s `shown`): its row is customizable only then; hidden, it stays
  /// mounted off screen, and the strip's row is the one in sight.
  var panelShown = false {
    didSet {
      guard panelShown != oldValue else { return }
      row.editable = panelShown && !isHiddenWhenOut
      needsLayout = true
    }
  }

  /// No element of its own, as today's header isn't (its controls sit straight in the window's tree); while it's out,
  /// none of them either, the zoom light's system button included.
  override func isAccessibilityElement() -> Bool { false }
  override func accessibilityChildren() -> [Any]? { isHiddenWhenOut ? [] : super.accessibilityChildren() }

  init(app: AppState) {
    self.app = app
    lights = TwinTrafficLights(app: app)
    row = TwinButtonCluster(place: .sidebar, app: app, home: [.lazySearch: lazySearch])
    row.editable = false
    super.init(frame: .zero)
    wantsLayer = true
    for view in [chrome, lights, rowProbe, sidebarToggle, row] as [NSView] { addSubview(view) }
    row.barProbe = rowProbe
    row.tipsShowWhen = { [weak self] in !(self?.isHiddenWhenOut ?? true) }
    HintAnchors.tag(lazySearch, .lazySearchButton)
    // The row's buttons glide to a new layout (a drop changes it outside `withAnimation`, `ButtonEditing.dragEnded`).
    row.onChange = { [weak self] motion in
      guard let self else { return }
      self.layoutMotion = motion.flatMap { AnimationPolicy.app($0) }
      self.needsLayout = true
      self.layoutSubtreeIfNeeded()
      self.layoutMotion = nil
    }
    chrome.customizeButtons = { [weak app] in app?.customizeButtons() }
    // Today's floating header is the same left segment as the top bar's, its strip `topbar.dragStrip.left`; while
    // the panel is out, `accessibilityChildren` above leaves it out of the tree.
    chrome.setAccessibilityIdentifier("topbar.dragStrip.left")
    chrome.onHover = { [weak app] inside in
      guard let app else { return }
      app.layout.hoveringLeftPanel = inside && app.layout.showLeftPanel
    }
    chrome.setAlwaysShowTopBar = { [weak app] on in
      guard let app else { return }
      app.preferences.enableAutoHideTopBar = !on
      app.layout.autoHideTopBar = !on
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
    ]
    shown = readShown()
    chrome.alwaysShowTopBar = shown.alwaysShowTopBar
    observation = TwinObservation(value: { [weak self] in self?.readShown() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      let wasFullScreen = self.shown.fullScreen
      self.shown = self.readShown()
      self.chrome.alwaysShowTopBar = self.shown.alwaysShowTopBar
      guard self.shown.fullScreen != wasFullScreen else { return }
      // Entering or leaving full screen takes the stoplights away or brings them back: the buttons after them glide.
      self.layoutMotion = AnimationPolicy.app(.fastSnap)
      self.needsLayout = true
      self.layoutSubtreeIfNeeded()
      self.layoutMotion = nil
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Full screen and "Always show top bar", read in the observation and kept (`layout()` reads only these).
  private struct Shown: Equatable {
    var fullScreen = false
    var alwaysShowTopBar = true
  }

  private var shown = Shown()

  private func readShown() -> Shown {
    Shown(fullScreen: app.isFullScreen, alwaysShowTopBar: !app.preferences.enableAutoHideTopBar)
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { isHiddenWhenOut ? nil : super.hitTest(point) }

  /// The header over a panel at `minX` in the window, its row `rowTop` down.
  func place(rowTop: CGFloat, minX: CGFloat) {
    self.rowTop = rowTop
    self.minX = minX
    needsLayout = true
  }

  private func put(_ view: NSView, _ frame: CGRect) {
    TwinLayerMotion.set(view, frame: frame, animation: layoutMotion)
  }

  override func layout() {
    super.layout()
    let rowHeight = Metrics.topBarRowHeight
    let fullScreen = shown.fullScreen
    var x = (fullScreen ? TwinTopBar.stoplightsInset : TwinTopBar.cardStoplightsInset) - minX
    lights.isHidden = fullScreen
    if !fullScreen {
      let size = lights.intrinsicContentSize
      put(lights, CGRect(x: x, y: rowTop + (rowHeight - size.height) / 2, width: size.width, height: size.height))
      x += size.width + 5 + 10
    }
    row.layoutMotion = layoutMotion
    _ = TwinTopBar.placeSidebarRow(toggle: sidebarToggle, row: row, probe: rowProbe, x: x, rowTop: rowTop, width: bounds.width,
                                   bandRoom: 0, put: put)
    // Out, its row isn't found (its buttons' ids are the top bar's own over the docked sidebar).
    if isHiddenWhenOut { row.isHidden = true }
    chrome.frame = bounds
  }
}
