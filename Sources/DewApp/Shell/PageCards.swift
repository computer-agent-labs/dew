import AppKit
import DewCore
import SwiftUI

/// Each page's own cards: its pop-up, its site's questions (location, camera, devices, files, a passkey), its alerts,
/// its sign-in box, a certificate or another app's link. They are the page's, not the window's (
/// the container option): each card shows over its page wherever the page shows (a pane, either side of
/// split view, a mini-window, HTML full screen), dims only that page, and goes and comes back with it. Nothing moves
/// them when the page changes place: a page that leaves the screen keeps its cards, unseen, and shows them again with it.
///
/// A page's list (`ModalPresenter`) is made with its first card and kept until its browser goes (`browserGone`). Its
/// cards are drawn by a hosting view of their own (`PageCardsRoot`), made when the first card comes up (outside any
/// SwiftUI update: a present comes from the engine or a click) and kept while one is up, so a page shown again puts the
/// same view back. The view showing the page puts it in the page's card layer (`PageCardsLayerView`), the top of the
/// pane, above what the pane draws over the page (the find bar, suggestions, the agent's pointer), as the window's
/// modal layer was above them all; a Peek and the window's own cards (`AppState.modals`) stay in that window layer.
@MainActor
enum PageCards {
  /// The pages' lists, observed: a view that asks whether a page has a card up is updated when its list is made.
  @MainActor @Observable final class Store {
    var presenters: [UUID: ModalPresenter] = [:]
  }
  private static let store = Store()
  private static var presenters: [UUID: ModalPresenter] {
    get { store.presenters }
    set { store.presenters = newValue }
  }
  private static var hosts: [UUID: NSHostingView<PageCardsRoot>] = [:]
  /// The card layers showing each page now (a pane can be drawn twice for a moment: the one in a window takes the cards).
  private static var layers: [UUID: [WeakLayer]] = [:]
  private struct WeakLayer { weak var view: PageCardsLayerView? }

  /// Hosting views made (perf harness: one per page per time it has cards up, not one per show).
  static var hostsMade = 0

  /// `tabID`'s list of cards, made with its first.
  static func presenter(for tabID: UUID) -> ModalPresenter {
    if let presenter = presenters[tabID] { return presenter }
    let presenter = ModalPresenter()
    presenter.onStackChange = { [weak presenter] in
      guard let presenter else { return }
      stackDidChange(tabID, presenter)
    }
    presenters[tabID] = presenter
    return presenter
  }

  /// `tabID`'s list when it has one.
  static func existingPresenter(for tabID: UUID) -> ModalPresenter? { presenters[tabID] }

  /// `tabID` has a card up.
  static func hasCard(_ tabID: UUID?) -> Bool { tabID.flatMap { presenters[$0]?.current } != nil }

  /// Every page's list (`dew`, the tests, a pop-up found by its browser).
  static var allPresenters: [ModalPresenter] { Array(presenters.values) }

  private static func stackDidChange(_ tabID: UUID, _ presenter: ModalPresenter) {
    if presenter.current == nil {
      hosts.removeValue(forKey: tabID)?.removeFromSuperview()
    } else if hosts[tabID] == nil {
      let host = NSHostingView(rootView: PageCardsRoot(tabID: tabID, presenter: presenter, app: nil, style: .pane, inBrowserWindow: true,
                                                       keysBlocked: false))
      host.sizingOptions = []
      host.safeAreaRegions = []
      host.autoresizingMask = [.width, .height]
      hosts[tabID] = host
      hostsMade += 1
    }
    refreshLayers(of: tabID)
    if presenter.current != nil { for entry in layers[tabID] ?? [] { entry.view?.focusCardField() } }
    // The page under a card stops hovering, wherever it is (shown or not: it keeps that until its last card goes).
    guard let app = (NSApp.delegate as? AppDelegate)?.appState else { return }
    // A side page's card wider than its pane grows the right panel for now; its last card gone, it goes back.
    for window in app.allWindows where window.displayedSecondaryTab?.id == tabID { window.fitSideCard() }
    if let tab = app.library.tab(withID: tabID), let browser = app.runtime.browser(for: tab) {
      let shownIn = app.allWindows.first { [$0.displayedPrimaryTab, $0.displayedSecondaryTab].contains { $0 === tab } }
      if let shownIn { shownIn.updateMouseShield() } else { browser.setIgnoresMouseMoves(presenter.current != nil) }
    }
  }

  /// `layer` shows `tabID` now (nil: no page); it was showing `previous`.
  static func layer(_ layer: PageCardsLayerView, shows tabID: UUID?, previous: UUID?) {
    if let previous, previous != tabID {
      layers[previous] = layers[previous]?.filter { $0.view != nil && $0.view !== layer }
      if layers[previous]?.isEmpty == true { layers[previous] = nil }
      refreshLayers(of: previous)
    }
    if let tabID, !(layers[tabID] ?? []).contains(where: { $0.view === layer }) {
      layers[tabID] = (layers[tabID] ?? []).filter { $0.view != nil } + [WeakLayer(view: layer)]
    }
  }

  private static func refreshLayers(of tabID: UUID) {
    for entry in layers[tabID] ?? [] { entry.view?.refresh() }
  }

  /// A page's card is up at `windowPoint` in `window` (its layer covers the page): hover stops there, as clicks do.
  static func covers(windowPoint: NSPoint, in window: NSWindow) -> Bool {
    layers.values.joined().contains { entry in
      guard let view = entry.view, view.window === window, !view.subviews.isEmpty else { return false }
      return view.bounds.contains(view.convert(windowPoint, from: nil))
    }
  }

  /// The hosting view of `tabID`'s cards, while one is up.
  static func host(for tabID: UUID) -> NSHostingView<PageCardsRoot>? { hosts[tabID] }

  /// The page's browser went (freed, snoozed, a new browser for it, or closed): what it was asking goes, answered as a
  /// click beside it does. Its pop-up stays open with it, unseen, and shows again when it does (its list stays for it).
  static func browserGone(_ tabID: UUID) {
    guard let presenter = presenters[tabID] else { return }
    for modal in presenter.stack.reversed() where !modal.isPopup {
      presenter.remove(id: modal.id)
      ModalPresenter.answerDefault(modal)
    }
    if presenter.stack.isEmpty { forget(tabID) }
  }

  /// The page closed (marked done, its workspace deleted, closed on another Mac): its pop-up closes with it, its
  /// questions are answered as a click beside them does, and its list goes. Nothing would show the page again to bring
  /// its pop-up back.
  static func pageClosed(_ tab: BrowserTab, app: AppState) {
    if let popup = app.runtime.popupHandle(for: tab) {
      app.runtime.closePopup(popup)
      app.services.windows?.popupDidClose(popup)
    }
    guard let presenter = presenters[tab.id] else { return }
    for modal in presenter.take() {
      if case .popup(let handle, _) = modal { app.runtime.closePopup(handle) } else { ModalPresenter.answerDefault(modal) }
    }
    forget(tab.id)
  }

  private static func forget(_ tabID: UUID) {
    presenters[tabID]?.onStackChange = nil
    presenters[tabID] = nil
    hosts.removeValue(forKey: tabID)?.removeFromSuperview()
    refreshLayers(of: tabID)
  }

  /// A pop-up closed by itself (window.close(), its page closed it): off its page's list.
  static func popupDidClose(_ popup: any BrowserHandle) {
    for presenter in presenters.values where presenter.holds(popup) { presenter.dismissPopup(popup) }
  }
}

/// The card layer of a page's place (a pane, a mini-window's page, HTML full screen): the top of it, taking clicks and
/// hover only while the page shown has a card up, then over the whole page.
struct PageCardsLayer: NSViewRepresentable {
  let tabID: UUID?
  /// The page's place's corners: the dim stays inside them.
  var cornerRadius: CGFloat = 0
  var style: PageCardsRoot.Style = .pane
  /// Something of the place's own is over the page's card (a mini-window's Peek or "Open subpage?", a command modal
  /// shown there): the card doesn't take Return or Esc.
  var keysBlocked = false
  @Environment(AppState.self) private var app

  func makeNSView(context: Context) -> PageCardsLayerView { PageCardsLayerView() }

  func updateNSView(_ view: PageCardsLayerView, context: Context) {
    view.layer?.cornerRadius = cornerRadius
    view.show(tabID, app: app, style: style, keysBlocked: keysBlocked)
  }

  static func dismantleNSView(_ view: PageCardsLayerView, coordinator: ()) { view.show(nil, app: nil, style: .pane, keysBlocked: false) }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PageCardsLayerView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// Holds the shown page's cards (`PageCards.host(for:)`), the size of the page's place; empty, it isn't hit.
final class PageCardsLayerView: NSView {
  private(set) var tabID: UUID?
  private weak var app: AppState?
  private var style: PageCardsRoot.Style = .pane
  private var keysBlocked = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = WindowCorners.layerCurve
    // Pointer action: none — a click anywhere on a page's card (its buttons too) focuses its pane, so its keys are its own
    let click = NSClickGestureRecognizer(target: self, action: #selector(clicked))
    click.delaysPrimaryMouseButtonEvents = false
    addGestureRecognizer(click)
  }

  @objc private func clicked() {
    guard let app, let tabID, let workspace = app.currentWorkspace, app.displayedSecondaryTab != nil else { return }
    let pane: FocusedPane? = app.displayedSecondaryTab?.id == tabID ? .secondary : app.displayedPrimaryTab?.id == tabID ? .primary : nil
    if let pane, workspace.liveState.focusedOn != pane { workspace.liveState.focusedOn = pane }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Before a Tab reaches a field of a page's card (a mini-window's, full screen's), its card's fields are linked, as
  /// the main window links them (`MainWindow.linkLayerFields`).
  static func linkFieldsBeforeTab(_ event: NSEvent, in window: NSWindow) {
    guard event.type == .keyDown, event.keyCode == 48, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
          let field = editor.delegate as? NSView, let layer = containing(field) else { return }
    MainWindow.linkFields(in: layer)
  }

  /// The page card layer `view` is in, if any (Tab between a card's fields: `MainWindow.linkLayerFields`).
  static func containing(_ view: NSView) -> PageCardsLayerView? {
    var current: NSView? = view
    while let v = current {
      if let layer = v as? PageCardsLayerView { return layer }
      current = v.superview
    }
    return nil
  }

  /// Clicks and hover go through while no card shows.
  override func hitTest(_ point: NSPoint) -> NSView? { subviews.isEmpty ? nil : super.hitTest(point) }

  func show(_ tabID: UUID?, app: AppState?, style: PageCardsRoot.Style, keysBlocked: Bool) {
    if tabID != self.tabID {
      PageCards.layer(self, shows: tabID, previous: self.tabID)
      self.tabID = tabID
    }
    if let app { self.app = app }
    self.style = style
    self.keysBlocked = keysBlocked
    refresh()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    refresh()
  }

  /// Puts the page's cards here, or takes them away (no page, no card up). Only a layer in a window takes them: a copy of
  /// the pane drawn outside one leaves them where they are seen.
  func refresh() {
    guard let tabID, let app, let host = PageCards.host(for: tabID) else {
      subviews.forEach { $0.removeFromSuperview() }
      return
    }
    guard window != nil else {
      if host.superview === self { host.removeFromSuperview() }
      return
    }
    for sub in subviews where sub !== host { sub.removeFromSuperview() }
    // In the window first, then the card: a card's field takes the keyboard as it appears (`onAppear`), which needs a
    // window to do it in.
    let attaching = host.superview !== self
    if attaching {
      host.removeFromSuperview()
      host.frame = bounds
      addSubview(host)
    }
    let inBrowserWindow = window is MainWindow
    let root = host.rootView
    if root.app !== app || root.style != style || root.inBrowserWindow != inBrowserWindow || root.keysBlocked != keysBlocked {
      host.rootView = PageCardsRoot(tabID: tabID, presenter: root.presenter, app: app, style: style, inBrowserWindow: inBrowserWindow,
                                    keysBlocked: keysBlocked)
    }
    if attaching { focusCardField() }
  }

  /// The card's first field (a sign-in's username, a prompt's text) takes the keyboard once the card is drawn, as the
  /// window's modal layer's did by itself: SwiftUI's own focus request from a hosting view inside the root's doesn't
  /// reliably reach the window (the page kept the keys and the typing). Only for the card that takes the keys, and not
  /// when the keyboard is in the card already.
  func focusCardField(tries: Int = 4) {
    // SwiftUI builds the card's fields on its next layout: looked for again a few times until they're there.
    DispatchQueue.main.asyncAfter(deadline: .now() + (tries == 4 ? 0 : 0.08)) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let window = self.window, let host = self.subviews.first, let app = self.app, let tabID = self.tabID,
              PageCardsRoot.takesKeys(app, tabID: tabID, inBrowserWindow: window is MainWindow, keysBlocked: self.keysBlocked) else { return }
        if let responder = window.firstResponder as? NSView, responder.isDescendant(of: host) { return }
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, (editor.delegate as? NSView)?.isDescendant(of: host) == true { return }
        var fields: [NSTextField] = []
        func collect(_ v: NSView) {
          if let f = v as? NSTextField, f.isEditable, f.isEnabled, !f.isHidden { fields.append(f) }
          v.subviews.forEach(collect)
        }
        collect(host)
        let first = fields.min { a, b in
          let fa = a.convert(a.bounds, to: nil), fb = b.convert(b.bounds, to: nil)
          return abs(fa.maxY - fb.maxY) > 1 ? fa.maxY > fb.maxY : fa.minX < fb.minX
        }
        if let first { window.makeFirstResponder(first) } else if tries > 1 { self.focusCardField(tries: tries - 1) }
      }
    }
  }
}

/// What a page's card layer draws: the page dimmed (only the page) and its top card, as the window's modal layer drew
/// them over the window, sized to the page's place. Its keys (Return, Esc) are the focused page's alone: in split view
/// the other page's card waits for a click on it.
struct PageCardsRoot: View {
  enum Style { case pane, miniWindow }

  let tabID: UUID
  let presenter: ModalPresenter
  let app: AppState?
  let style: Style
  /// Shown in a browser window's pane (else a mini-window's or full screen's page, the only one there).
  let inBrowserWindow: Bool
  /// Something of the place's own is over the card (`PageCardsLayer.keysBlocked`).
  let keysBlocked: Bool

  var body: some View {
    if let app {
      GeometryReader { proxy in
        if let modal = presenter.current {
          ZStack {
            backdrop
              .contentShape(Rectangle())
              // Pointer action: backdrop-click
              .onTapGesture { ModalLayer.backdropTapped(modal, in: presenter, app: app) }
            PresentedModalView(modal: modal, presenter: presenter, popupSize: popupSize(in: proxy.size),
                               popupLimit: popupLimit(in: proxy.size))
          }
          .frame(width: proxy.size.width, height: proxy.size.height)
          .environment(\.modalCardRoom, style == .pane ? Self.paneCardWidth(in: proxy.size.width) : proxy.size.width - 40)
          .transition(.opacity)
        }
      }
      .environment(\.modalTakesKeys, Self.takesKeys(app, tabID: tabID, inBrowserWindow: inBrowserWindow, keysBlocked: keysBlocked))
      .environment(\.colorScheme, app.palette.resolvedColorScheme)
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .ignoresSafeArea()
    }
  }

  @ViewBuilder
  private var backdrop: some View {
    switch style {
    case .pane: Color(white: 0.6).opacity(0.3).blendMode(.luminosity)
    case .miniWindow: Color.black.opacity(0.1)
    }
  }

  /// The margin kept beside a card in a pane too narrow for a pop-up card's smallest size
  /// (`PresentedModalView.popupMinimum`): the narrowest side pane. The card fits the pane (a pop-up's action bar over its
  /// right edge).
  static let paneCardMargin: CGFloat = 8

  /// The widest a card can be in a pane `width` wide: the usual margin each side (`PresentedModalView.popupMargin`)
  /// wherever a pop-up card's smallest size fits; in a narrower pane, the pane's width less `paneCardMargin` each side,
  /// however narrow. A card is never wider than its pane: a pop-up's (`popupLimit`), and a site's question's or an
  /// alert's (`ContentModalCard`, 300 to 460 wide, through `modalCardRoom`). A mini-window's cards are no wider than its page
  /// less 20 pt each side, as over the mini-window.
  static func paneCardWidth(in width: CGFloat) -> CGFloat {
    max(0, max(min(PresentedModalView.popupMinimum.width, width - 2 * paneCardMargin), width - 2 * PresentedModalView.popupMargin))
  }

  /// The most a pop-up's card can take: in a pane, `paneCardWidth`; in a mini-window, as over the window
  /// (`PresentedModalView.popupLimit`).
  private func popupLimit(in size: CGSize) -> CGSize {
    let limit = PresentedModalView.popupLimit(in: size)
    guard style == .pane else { return limit }
    return CGSize(width: Self.paneCardWidth(in: size.width), height: limit.height)
  }

  /// The standard pop-up card, made smaller to fit a small page (a side pane, a mini-window).
  private func popupSize(in size: CGSize) -> CGSize {
    let limit = popupLimit(in: size)
    return CGSize(width: min(Metrics.popupModalSize.width, limit.width), height: min(Metrics.popupModalSize.height, limit.height))
  }

  /// The card the person sees on top takes the keys: not while one of the window's own cards (an agent's question, a
  /// confirmation, Peek) or a command modal is over it, and in split view only the focused pane's (a mini-window's or full
  /// screen's page is the only one there). Return must never answer a site's question the person can't see or isn't in.
  static func takesKeys(_ app: AppState, tabID: UUID, inBrowserWindow: Bool, keysBlocked: Bool) -> Bool {
    guard !keysBlocked else { return false }
    guard inBrowserWindow else { return true }
    guard app.modals.current == nil, !app.isCommandModalShowing else { return false }
    // In split view only the focused pane's: the key monitor sees every key in the window, and a Return typed into the
    // other page must never answer this page's question. A click on the card focuses its pane (`PageCardsLayerView`).
    return app.displayedSecondaryTab == nil || app.focusedTab?.id == tabID
  }
}

extension EnvironmentValues {
  /// A card's Return and Esc are taken (`modalKeyHandling`): false for a page's card that isn't the focused page's.
  @Entry var modalTakesKeys = true
}

extension AppState {
  /// A click into a page's card (its pop-up's page, a field of its question) makes that page's pane the focused one, as a
  /// click on the page does: its card then takes the keys (`PageCardsRoot`), and the pop-up's commands (⌘W, ⌘L, the
  /// action bar's) act on it, not on the other pane's page.
  func focusPane(ofCardResponder responder: NSResponder?) {
    guard let view = responder as? NSView, let layer = PageCardsLayerView.containing(view), let tabID = layer.tabID,
          let workspace = currentWorkspace else { return }
    let pane: FocusedPane? = displayedSecondaryTab?.id == tabID ? .secondary : displayedPrimaryTab?.id == tabID ? .primary : nil
    guard let pane, workspace.liveState.focusedOn != pane else { return }
    workspace.liveState.focusedOn = pane
  }
}
