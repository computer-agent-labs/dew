import AppKit
import DewCore

/// A page's host outside the main window's cards (PaneCards.swift's `BrowserHostView`, in AppKit): its
/// `BrowserContainerView`, rounded and cut back like a card's, showing the page while this host owns it. A page in its
/// HTML fullscreen window belongs to that window's host, a popped-out page to its mini-window's; the other hosts let it
/// go (never claim it back). A tab without a browser gets one made after the update, never inside it.
@MainActor
final class TwinBrowserHost: NSView {
  enum Role { case miniWindow, fullscreenWindow }

  private let app: AppState
  let tab: BrowserTab
  private let role: Role
  let container = BrowserContainerView()
  private var observation: TwinObservation?
  private var updateGeneration = 0
  var cornerRadius: CGFloat = 0 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  /// Behind a Peek: the page cut back by this on every side.
  var cutBack: CGFloat = 0 { didSet { if cutBack != oldValue { needsLayout = true } } }
  /// Whether it shows the page (not closing, and this host owns it), and the page's browser's generation (a new browser
  /// is shown again): read outside layout (port rule 1).
  private var shown = Shown(showsPage: false, browserGeneration: 0)

  private struct Shown: Equatable {
    var showsPage: Bool
    var browserGeneration: Int
  }

  init(app: AppState, tab: BrowserTab, role: Role) {
    self.app = app
    self.tab = tab
    self.role = role
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(container)
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.readShown()
      self.needsLayout = true
    })
    shown = readShown()
  }

  private func readShown() -> Shown {
    Shown(showsPage: !tab.liveState.pendingDeletion && owns, browserGeneration: tab.liveState.browserGeneration)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var owns: Bool {
    if tab.liveState.inFullscreenWindow { return role == .fullscreenWindow }
    return role != .fullscreenWindow && (tab.liveState.miniWindowID != nil) == (role == .miniWindow)
  }

  override func layout() {
    super.layout()
    container.frame = bounds
    updateBrowser()
  }

  /// `updateBrowser(in:coordinator:)`.
  private func updateBrowser() {
    updateGeneration &+= 1
    let generation = updateGeneration
    let frame = CGRect(origin: .zero, size: bounds.size)
    container.layer?.cornerRadius = cornerRadius
    container.cutBack(by: cutBack, cornerRadius: cornerRadius)
    guard shown.showsPage else {
      container.show(nil, frame: frame)
      return
    }
    let runtime = app.runtime
    if let browser = runtime.browser(for: tab) {
      if browser.view.superview !== container { SwitchCost.count("pane.attach") }
      SwitchCost.measure("pane.show") { container.show(browser.view, frame: frame) }
    } else {
      container.show(nil, frame: frame)
      let tab = self.tab
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.updateGeneration == generation, !tab.liveState.pendingDeletion, self.owns,
                let browser = SwitchCost.measure("browser.create", { runtime.ensureBrowser(for: tab) }) else { return }
          SwitchCost.measure("pane.show") { self.container.show(browser.view, frame: frame) }
        }
      }
    }
  }

  override func removeFromSuperview() {
    updateGeneration &+= 1
    container.hideAll()
    super.removeFromSuperview()
  }
}

/// The HTML fullscreen window's content (Shell/HTMLFullscreen+SwiftUI.swift's `HTMLFullscreenRootView`, in AppKit): black,
/// the page edge to edge (no radius, no margins) until it's on its way out; the window takes the page's title.
///
/// Not built yet: the stuck or crashed page's frost and card (`TwinStub`).
@MainActor
final class TwinHTMLFullscreenRoot: NSView {
  private let app: AppState
  private let tab: BrowserTab
  private let state: HTMLFullscreenWindowState
  private let host: TwinBrowserHost
  /// Stuck or crashed: `PageTroubleOverlay` over the whole window (it fades itself in and out).
  private let trouble: TwinPageTroubleOverlay
  private var observation: TwinObservation?
  private weak var hostWindow: NSWindow?
  /// The page is on its way out (read outside layout: port rule 1).
  private var isEnding = false

  init(app: AppState, tab: BrowserTab, state: HTMLFullscreenWindowState, window: NSWindow) {
    self.app = app
    self.tab = tab
    self.state = state
    hostWindow = window
    host = TwinBrowserHost(app: app, tab: tab, role: .fullscreenWindow)
    trouble = TwinPageTroubleOverlay(app: app, tab: tab)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.cgColor
    addSubview(host)
    setAccessibilityIdentifier("htmlFullscreen")
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.state.isEnding
      _ = self.tab.titleForWindow
      _ = self.tab.liveState.trouble
      // `.preferredColorScheme(palette.resolvedColorScheme)`: a theme change while it's up is followed.
      _ = self.app.palette.resolvedColorScheme
    }, changed: { [weak self] _ in self?.update() })
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func update() {
    hostWindow?.title = tab.titleForWindow
    appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    isEnding = state.isEnding
    needsLayout = true
  }

  override func layout() {
    super.layout()
    // Stored state only (`isEnding`).
    host.isHidden = isEnding
    if isEnding {
      if host.superview != nil { host.removeFromSuperview() }
    } else {
      if host.superview == nil { addSubview(host) }
      host.frame = bounds
    }
    // `if !state.isEnding { … PageTroubleOverlay }`.
    if isEnding {
      trouble.removeFromSuperview()
    } else {
      if trouble.superview == nil { addSubview(trouble, positioned: .above, relativeTo: host) }
      trouble.frame = bounds
    }
  }
}

/// The Quick Search panel's content (Window/QuickSearch+SwiftUI.swift's `QuickSearchPanelView`, in AppKit): the command bar
/// alone at the panel's top right (12 pt from the screen's corner, room for its glass shadow left of it and below), at
/// its own height (cut at the bottom on a short screen); the panel takes the bar's size, and closes once the bar goes.
@MainActor
final class TwinQuickSearchPanelView: NSView {
  private let system: CommandSystem
  private let app: AppState
  private let maxHeight: CGFloat
  private let resized: @MainActor (CGSize) -> Void
  private let closed: @MainActor () -> Void
  private let barShadow = TwinCardShadow(style: .glassPanel)
  private var bar: TwinLazySearch?
  private var barModalID: UUID?
  private var observation: TwinObservation?
  private var wasShown = false
  private var reported: CGSize?
  /// The bar's modal, read outside layout (port rule 1).
  private var shownModal: Modal?

  init(system: CommandSystem, app: AppState, maxHeight: CGFloat, resized: @escaping @MainActor (CGSize) -> Void,
       closed: @escaping @MainActor () -> Void) {
    self.system = system
    self.app = app
    self.maxHeight = maxHeight
    self.resized = resized
    self.closed = closed
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(barShadow)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.system.env.modals.modal
      _ = self.system.env.modals.modalID
      _ = self.app.palette.resolvedColorScheme
    }, changed: { [weak self] _ in self?.update() })
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func update() {
    // The panel follows the palette while the bar stays open.
    appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    let modals = system.env.modals
    shownModal = modals.modal
    if let modal = modals.modal, modal.isQuickSearch, case .lazySearch(let request) = modal {
      wasShown = true
      if barModalID != modals.modalID {
        bar?.removeFromSuperview()
        let view = TwinLazySearch(system: system, app: app, model: system.lazySearchModel(modalID: modals.modalID, request: request),
                                  sessionID: modals.modalID)
        addSubview(view)
        bar = view
        barModalID = modals.modalID
      }
    } else {
      bar?.removeFromSuperview()
      bar = nil
      barModalID = nil
      if wasShown {
        wasShown = false
        let closed = self.closed
        Task { @MainActor in closed() }
      }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    barShadow.frame = bounds
    guard let bar, let modal = shownModal else {
      barShadow.isHidden = true
      return
    }
    let dimensions = ModalLayout.dimensions(for: modal)
    let width = dimensions.width.map { min($0, QuickSearchPanel.barWidth) } ?? QuickSearchPanel.barWidth
    if bar.frame.width != width { bar.frame.size.width = width; bar.layoutSubtreeIfNeeded() }
    let height = min(dimensions.height ?? bar.fittingHeight, maxHeight)
    let inset = QuickSearchPanel.cornerInset
    bar.frame = CGRect(x: bounds.width - inset - width, y: inset, width: width, height: height)
    barShadow.isHidden = false
    barShadow.show([TwinCardShadow.Card(rect: bar.frame.insetBy(dx: 1, dy: 1), cornerRadius: 13, coverRadius: 13)], animation: nil)
    let size = CGSize(width: width, height: height)
    if reported != size {
      reported = size
      resized(size)
    }
  }
}
