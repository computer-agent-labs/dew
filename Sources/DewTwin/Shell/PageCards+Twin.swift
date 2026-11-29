import AppKit
import DewCore

// The AppKit app's side of the page cards (PageCards+SwiftUI.swift in today's app): the view that draws a page's cards
// (`TwinPageCardsRoot`, today's `PageCardsRoot`). A page's place puts it in its card layer (the shared
// `PageCardsLayerView`) as today's `PageCardsLayer` does: a pane (`TwinPageCard`), a mini-window's page
// (`TwinMiniWindowRoot`) and HTML full screen (`TwinHTMLFullscreenRoot`).

extension PageCards {
  /// The view that draws `tabID`'s cards (`TwinPageCardsRoot`), made with its first card.
  static func makeHost(tabID: UUID, presenter: ModalPresenter) -> NSView {
    TwinPageCardsRoot(tabID: tabID, presenter: presenter)
  }

  /// `host` (from `makeHost`) as the layer showing it now has it: its place's style. Its keys are the card's own
  /// monitors', which ask the layer (`PageCardsLayerView.takesKeys`) as each key comes.
  static func update(_ host: NSView, app: AppState, style: PageCardStyle, inBrowserWindow: Bool, keysBlocked: Bool) {
    (host as? TwinPageCardsRoot)?.update(app: app, style: style)
  }

  /// The width `tabID`'s top card takes where nothing narrows it: a prompt card's own, widened to keep its title and its
  /// row of buttons on one line (`TwinPromptCard.naturalWidth`, up to 460 pt). nil: no prompt card up (a pop-up).
  static func shownCardWidth(tabID: UUID, app: AppState) -> CGFloat? {
    (host(for: tabID) as? TwinPageCardsRoot)?.shownCardWidth(app: app)
  }

  /// The point (in the window) is on `tabID`'s top card, not its dim (`PageCardsLayerView`'s answer guard). nil: no card.
  static func cardContains(tabID: UUID, windowPoint: NSPoint) -> Bool? {
    (host(for: tabID) as? TwinPageCardsRoot)?.cardContains(windowPoint: windowPoint)
  }
}

/// What a page's card layer draws (`PageCardsRoot`): the page dimmed (only the page: grey at 30 % in luminosity in a pane,
/// black at 10 % in a mini-window) and its top card centred over it, sized to the page's place. A click on the dim does
/// what one beside the window's modal does (`TwinShellModalLayer.backdropTapped`). In a pane no card is wider than the
/// pane allows (`PageCards.paneCardWidth`): a pop-up's (`TwinPopupStack.inPane`) and a site's question's or an alert's
/// (`TwinPromptCard.fit(room:)`); a mini-window's no wider than its page less 20 pt each side.
@MainActor
final class TwinPageCardsRoot: NSView {
  let tabID: UUID
  let presenter: ModalPresenter
  private weak var app: AppState?
  private var style: PageCardStyle = .pane
  private let backdrop = TwinShellModalLayer.Backdrop()
  private var card: NSView?
  private var cardKey: String?
  /// The top card as the observation last read it (`layout()` reads this copy).
  private var shown: ModalPresenter.Modal?
  private var observation: TwinObservation?

  init(tabID: UUID, presenter: ModalPresenter) {
    self.tabID = tabID
    self.presenter = presenter
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(backdrop)
    backdrop.tap = { [weak self] in
      guard let self, let app = self.app, let modal = self.presenter.current else { return }
      TwinShellModalLayer.backdropTapped(modal, in: self.presenter, app: app)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Nothing of its own takes a click: the dim and the card do.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  func update(app: AppState, style: PageCardStyle) {
    let restyled = style != self.style
    self.app = app
    self.style = style
    guard observation == nil else {
      if restyled { takeShown() }
      return
    }
    // Value-compared: the top card by its view key (which request, which pop-up and its page).
    observation = TwinObservation(value: { [weak self] () -> TwinReads in
      var r = TwinReads()
      guard let self else { return r }
      let modal = self.presenter.current
      r.add(modal.map { TwinPrompts.viewKey(for: $0) })
      if case .popup(_, let sourceID)? = modal { r.add(sourceID) }
      return r
    }, changed: { [weak self] _ in self?.takeShown() })
    takeShown()
  }

  /// The top card's width where nothing narrows it (`PageCards.shownCardWidth`): made now if it isn't yet (its page's
  /// list just changed, and the side panel grows for it before the card's observation runs).
  func shownCardWidth(app: AppState) -> CGFloat? {
    if self.app == nil { self.app = app }
    if shown?.id != presenter.current?.id || card == nil { takeShown() }
    return card.flatMap(TwinPromptCard.first(in:))?.naturalWidth
  }

  /// The point (in the window) is on the card shown, not the dim. nil: no card, or not yet made or placed for the top of
  /// the list.
  func cardContains(windowPoint: NSPoint) -> Bool? {
    guard shown?.id == presenter.current?.id else { return nil }
    if needsLayout { layoutSubtreeIfNeeded() }
    guard let card, !card.isHidden, !card.frame.isEmpty else { return nil }
    return card.frame.contains(convert(windowPoint, from: nil))
  }

  /// The card for the top of the page's list, made as it changes (a new one per view key; the pop-ups' stack kept while
  /// pop-ups are on top), not in `layout()`, which only places it.
  private func takeShown() {
    guard let app else { return }
    let modal = presenter.current
    shown = modal
    let key = modal.map { $0.isPopup ? "popups" : TwinPrompts.viewKey(for: $0) }
    if key != cardKey {
      cardKey = key
      card?.removeFromSuperview()
      card = nil
      if let modal {
        let view = modal.isPopup ? TwinPopupStack(app: app, presenter: presenter) : TwinPrompts.view(for: modal, presenter: presenter, app: app)
        addSubview(view)
        card = view
      }
    }
    if let popups = card as? TwinPopupStack {
      popups.inPane = style == .pane
      popups.inMiniWindow = style == .miniWindow
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    backdrop.frame = bounds
    switch style {
    case .pane:
      backdrop.layer?.backgroundColor = nil
      backdrop.showTone(effectiveAppearance, hole: .zero)
    case .miniWindow:
      backdrop.showTone(nil, hole: .zero)
      backdrop.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.1).cgColor
    }
    guard let card else { return }
    if let popups = card as? TwinPopupStack, case .popup(let handle, let sourceID)? = shown {
      popups.frame = bounds
      popups.show(front: handle, sourceTabID: sourceID)
      return
    }
    // No wider than the pane allows, or than the mini-window's page less 20 pt each side (`modalCardRoom`).
    TwinPromptCard.fitAll(in: card, room: style == .pane ? PageCards.paneCardWidth(in: bounds.width) : bounds.width - 40)
    let size = card.fittingSize
    card.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                        width: size.width, height: size.height)
  }
}
