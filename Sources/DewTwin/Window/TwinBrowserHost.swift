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

  init(app: AppState, tab: BrowserTab, role: Role) {
    self.app = app
    self.tab = tab
    self.role = role
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(container)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.tab.liveState.pendingDeletion
      _ = self.tab.liveState.miniWindowID
      _ = self.tab.liveState.inFullscreenWindow
      _ = self.tab.liveState.browserGeneration
    }, changed: { [weak self] _ in self?.needsLayout = true })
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
    guard !tab.liveState.pendingDeletion, owns else {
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
  private var observation: TwinObservation?
  private weak var hostWindow: NSWindow?

  init(app: AppState, tab: BrowserTab, state: HTMLFullscreenWindowState, window: NSWindow) {
    self.app = app
    self.tab = tab
    self.state = state
    hostWindow = window
    host = TwinBrowserHost(app: app, tab: tab, role: .fullscreenWindow)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.cgColor
    addSubview(host)
    setAccessibilityIdentifier("htmlFullscreen")
    appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.state.isEnding
      _ = self.tab.titleForWindow
      _ = self.tab.liveState.trouble
    }, changed: { [weak self] _ in self?.update() })
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func update() {
    hostWindow?.title = tab.titleForWindow
    if tab.liveState.trouble != nil { TwinStub.notBuilt("stuck or crashed page's card") }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    host.isHidden = state.isEnding
    if state.isEnding {
      if host.superview != nil { host.removeFromSuperview() }
    } else {
      if host.superview == nil { addSubview(host) }
      host.frame = bounds
    }
  }
}
