import AppKit
import DewCore

/// The floating sidebar panel's header (TopBar/TopBarView.swift's `TopBarLeftSegment(floating: true)`, in AppKit): the
/// stoplights and the sidebar toggle exactly where the top bar has them on the band under the panel (23 pt from the
/// window's edge, 15 in full screen without the stoplights), 10 pt apart (the stoplights 5 more), and Lazy Search at the
/// panel's end, 15 pt in, while it fits; on the window's drag surface, whose hover keeps the panel open.
@MainActor
final class TwinPanelHeader: NSView {
  private let app: AppState
  private let lights: TwinTrafficLights
  private let sidebarToggle = TwinTopBarButton(symbol: "sidebar.left", identifier: "topbar.sidebarToggle")
  private let lazySearch = TwinTopBarButton(symbol: "magnifyingglass", identifier: "topbar.lazySearch")
  private let chrome = TopBarChromeNSView()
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
      for (button, id) in [(sidebarToggle, "topbar.sidebarToggle"), (lazySearch, "topbar.lazySearch")] {
        if isHiddenWhenOut { E2EViewFramesTwin.untag(button) } else { E2EViewFramesTwin.tag(button, id) }
      }
    }
  }

  /// No element of its own, as today's header isn't (its controls sit straight in the window's tree); while it's out,
  /// none of them either, the zoom light's system button included.
  override func isAccessibilityElement() -> Bool { false }
  override func accessibilityChildren() -> [Any]? { isHiddenWhenOut ? [] : super.accessibilityChildren() }

  init(app: AppState) {
    self.app = app
    lights = TwinTrafficLights(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    for view in [chrome, lights, sidebarToggle, lazySearch] as [NSView] { addSubview(view) }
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
      withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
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
    // Both 35 pt, as the top bar's (`TwinTopBar.buttonSize`): today's `TopBarButtonStyle` frame takes its whole width.
    var toggleSize = TwinTopBar.buttonSize(sidebarToggle)
    var searchSize = TwinTopBar.buttonSize(lazySearch)
    // At the panel's end; left out when it no longer fits a panel narrower than a sidebar's least width (measured on the
    // ideal widths, as ViewThatFits); when it fits, both give back width so the row ends at the panel's end (TwinTopBar).
    let idealSearch = min(searchSize.width, lazySearch.intrinsicContentSize.width)
    let toggleEnd = x + min(toggleSize.width, sidebarToggle.intrinsicContentSize.width)
    lazySearch.isHidden = bounds.width < Metrics.sidebarMinWidth
      && max(toggleEnd + 10, bounds.width - Metrics.appMargin - idealSearch) + idealSearch + Metrics.appMargin > bounds.width
    if !lazySearch.isHidden {
      let fitted = TwinTopBar.fittedWidths(toggle: sidebarToggle, search: lazySearch, room: bounds.width - Metrics.appMargin - 10 - x)
      toggleSize.width = fitted.toggle
      searchSize.width = fitted.search
    }
    put(sidebarToggle, CGRect(x: x, y: rowTop + (rowHeight - toggleSize.height) / 2, width: toggleSize.width, height: toggleSize.height))
    let searchX = max(sidebarToggle.frame.maxX + 10, bounds.width - Metrics.appMargin - searchSize.width)
    put(lazySearch, CGRect(x: searchX, y: rowTop + (rowHeight - searchSize.height) / 2, width: searchSize.width, height: searchSize.height))
    chrome.frame = bounds
  }
}
