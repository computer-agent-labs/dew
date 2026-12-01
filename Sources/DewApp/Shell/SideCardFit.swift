import AppKit
import DewCore

/// A side page's card wider than its pane: the right panel grows for now to fit the widest card in the page's list, and
/// goes back to the person's width when the last one closes (`RightPanelState.temporaryWidth`, never saved).
/// - A site's question, an alert, a sign-in box, any prompt card: its own width (`ContentModalCard`, 300 pt); the one
///   shown, as laid out: widened to keep its title and its row of buttons on one line, up to 460 pt
///   (`PageCards.shownCardWidth`), so the panel grows up to 492 pt.
/// - The screen share picker: the wide card (590 pt), so the panel grows up to 622 pt for it.
/// - A pop-up: the width it asked for: an extension's window its size (its card takes it), a page's `window.open` its
///   `width=`, up to the standard card's (548 pt). A pop-up that asked for none isn't grown for (it fits the pane,
///   `PageCardsRoot`), nor is a Peek.
/// - The usual margin each side (`PopupCardMetrics.margin`), as wherever the card fits.
/// - No wider than the window's share for the side view (`RightPanelState.maxWidth`, as a divider drag): the main pane
///   keeps the rest, and a card still wider fits the pane as before (`PageCards.paneCardWidth`).
/// - The divider dragged while it's grown: the person's new width stands and is saved; the page's cards don't grow it
///   again until its last one goes.
///
/// An agent's page beside its chat in the Agents hub grows it too, to the window's whole share for side pages
/// (`RightPanelState.maxWidth`, 45%) while it shows there, so websites stay usable for the agent (`agentPageNeed`). The
/// open goes straight to that width.
/// The divider dragged meanwhile: the person's width stands for that page until the panel closes or shows another.
extension AppState {
  /// Grows the right panel for the side page's cards, or gives the person's width back: after a page's cards change
  /// (`PageCards`) and whenever the displayed pages do.
  func fitSideCard() {
    if let declined = sideCardFitDeclined, PageCards.existingPresenter(for: declined)?.current == nil { sideCardFitDeclined = nil }
    // The side page held at its size before the panel moves for its cards (a page that became the side page with one up).
    if let side = displayedSecondaryTab { PageCards.holdPage(side.id, app: self) }
    if let declined = agentPageFitDeclined, !rightPanel.dividerDragging,
       !rightPanel.isShowingOrOpening || currentWorkspace?.secondaryTab?.id != declined {
      agentPageFitDeclined = nil
    }
    let needs = [sideCardNeed(), agentPageNeed()].compactMap { $0 }
    rightPanel.setTemporaryWidth(needs.max())
  }

  /// The split screen opening (`AppEffects.setSplitScreen`): an agent's page in the hub opens it at its widest at once,
  /// not at the person's width and then grown when the page shows (`fitSideCard`, after the open's step).
  func fitAgentPageAtOpen() {
    if let need = agentPageNeed() { rightPanel.setTemporaryWidth(need) }
  }

  /// An agent's page beside its chat in the Agents hub (`BrowserActions.showBesideThread`): the panel at the window's
  /// whole share for side pages (`.infinity`, capped at `maxWidth` as the window resizes), opening or open. nil: not one,
  /// or the person dragged the divider while it showed (`agentPageFitDeclined`).
  private func agentPageNeed() -> CGFloat? {
    guard !isClosed, rightPanel.isShowingOrOpening, !rightPanel.showHover, rightPanel.sideViewType == .sideWebView,
          let hub = currentWorkspace, hub.isAgents, let side = hub.secondaryTab, !side.isNativePage,
          side.liveState.miniWindowID == nil, !side.liveState.inFullscreenWindow, agentPageFitDeclined != side.id
    else { return nil }
    return .infinity
  }

  /// `tabID` is this window's side page and its cards grow the right panel (or keep it grown): its page keeps its size
  /// meanwhile (`PageCards`), as `setTemporaryWidth` will grow it (wider than the person's width).
  func sideCardGrows(for tabID: UUID) -> Bool {
    guard displayedSecondaryTab?.id == tabID, let need = sideCardNeed() else { return false }
    // An agent's page in the hub has the panel at its widest already: its cards can't grow it more.
    let width = agentPageNeed() != nil ? rightPanel.maxWidth : rightPanel.savedWidth
    return need > min(width, rightPanel.maxWidth)
  }

  /// The person dragged the divider while the panel was grown for the side page's cards.
  func sideCardFitDropped() {
    sideCardFitDeclined = displayedSecondaryTab?.id
    if currentWorkspace?.isAgents == true { agentPageFitDeclined = currentWorkspace?.secondaryTab?.id }
    // Its page lays out at the person's width again, no longer held for the grow.
    if let side = displayedSecondaryTab { PageCards.holdPage(side.id, app: self) }
  }

  /// The panel width the side page's widest card needs (nil: none to grow for).
  private func sideCardNeed() -> CGFloat? {
    guard !isClosed, rightPanel.showing, splitScreenShowsSideTab, let side = displayedSecondaryTab,
          side.liveState.miniWindowID == nil, !side.liveState.inFullscreenWindow, sideCardFitDeclined != side.id,
          let list = PageCards.existingPresenter(for: side.id),
          let widest = list.all.compactMap({ naturalCardWidth($0, shown: $0.id == list.current?.id, page: side.id) }).max()
    else { return nil }
    return widest + 2 * PopupCardMetrics.margin + sidePageInset(side)
  }

  /// How much narrower the side page is than the panel (the window's margin, the card's edge): read off the page's
  /// layout while the panel is at the person's width, kept for while it's grown (`sidePageInsetSeen`). The layout's, not
  /// the page's own: a card that came up as the pane's spring ended read a point off (199 of a 200 pt panel), and the
  /// panel grew a point short of its card.
  private func sidePageInset(_ side: BrowserTab) -> CGFloat {
    if rightPanel.temporaryWidth == nil, rightPanel.width == rightPanel.contentWidth,
       let page = runtime.browser(for: side)?.view, page.window != nil,
       let container = page.superview as? BrowserContainerView {
      let inset = rightPanel.width - container.layoutPageSize.width
      if inset >= 0, inset <= 4 * ShellGeometry.margin { sidePageInsetSeen = inset }
    }
    return sidePageInsetSeen ?? (isFullScreen && focus.focusMode ? 0 : ShellGeometry.margin) + 2
  }

  /// The width `modal` takes where it fits: a prompt card's own (the shown one's as laid out, widened), a pop-up's
  /// asked-for width (nil: none asked, or a Peek).
  private func naturalCardWidth(_ modal: ModalPresenter.Modal, shown: Bool, page: UUID) -> CGFloat? {
    if case .popup(let handle, _) = modal {
      guard !runtime.isPeek(handle) else { return nil }
      // An extension's window takes the size it asked for (`PresentedModalView.popupCardSize`); a page's pop-up the
      // standard card, which the width it asked for fits within.
      if let size = runtime.popupContentSize(of: handle) { return max(size.width, PopupCardMetrics.minimum.width) }
      return runtime.popupRequestedWidth(of: handle).map { min($0, Metrics.popupModalSize.width) }
    }
    // The screen share picker: the wide card, its list beside the chosen page's picture (the side pane grows to fit
    // the whole picker; only where the window can't give it does the picker drop its picture column).
    if case .mediaCapture(let request, _, _) = modal, let picker = (request as? WatchedMediaCaptureRequest)?.picker,
       !picker.isThisPageOnly {
      return Metrics.modalWidthWide
    }
    return (shown ? PageCards.shownCardWidth(tabID: page, app: self) : nil) ?? Metrics.modalWidthSkinny
  }
}
