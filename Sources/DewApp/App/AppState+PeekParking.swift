import AppKit
import DewCore

/// A browser window's side of Peeks waiting with their pages (`PeekParking`): it parks the Peek over the page it leaves,
/// and shows a waiting one again when its focused pane shows that page.
extension AppState {
  /// The page of the pane the keyboard is in, as this window shows it now: the side page's in a split focused on it,
  /// else the main pane's.
  var focusedDisplayedPage: BrowserTab? {
    if currentWorkspace?.liveState.focusedOn == .secondary, splitScreenShowsSideTab, let side = displayedSecondaryTab { return side }
    return displayedPrimaryTab
  }

  /// The Peek this window draws, and what's over it, waits with its page (`PeekParking.park`). Another window may be the
  /// one to show that page next (a favorite opened there): it looks again.
  func parkWindowPeek(_ peek: (handle: any BrowserHandle, sourceID: UUID)) {
    PeekParking.park(peek.handle, sourceID: peek.sourceID, from: modals, app: self)
    updateMouseShield()
    for window in allWindows where window !== self { window.reconcileParkedPeek() }
  }

  /// The keyboard is going to the other pane of a split (`setKeyboardFocus`, which then shows the Peek waiting with the
  /// page it goes to, `reconcileParkedPeek`): the Peek over the page it leaves waits with it (one Peek draws per window,
  /// over the focused page).
  func peekFollowsFocus(to tab: BrowserTab) {
    guard preferences.keepPeekOpen, let peek = cards.windowPeek, peek.sourceID != tab.id,
          displayedPrimaryTab?.id == peek.sourceID || displayedSecondaryTab?.id == peek.sourceID else { return }
    parkWindowPeek(peek)
  }

  /// A Peek waiting with the page this window's focused pane shows comes back over it, the same browser as it was left,
  /// shown at once (`PeekParking.takeRestored`), with what was over it on top, once no other card of the window's is up.
  /// Its page's own focus waits for it (the keyboard goes to the Peek, or to a question over it). Pages with a waiting
  /// Peek popped out to a mini-window hand it there. Whatever the setting says now: a Peek parked before it was turned off
  /// still comes back (and closes the next time the window leaves its page).
  func reconcileParkedPeek() {
    guard PeekParking.count > 0, !isClosed, presentationHold == nil else { return }
    handParkedPeeksToMiniWindows()
    guard let page = focusedDisplayedPage, PeekParking.isParked(page.id), modals.current == nil,
          page.liveState.miniWindowID == nil else { return }
    let group = PeekParking.unpark(page.id)
    guard case .popup(let peek, _)? = group.first, runtime.isPeek(peek) else {
      for modal in group { if case .popup(let handle, _) = modal { runtime.closePopup(handle) } else { ModalPresenter.answerDefault(modal) } }
      return
    }
    for modal in group { modals.present(modal, for: page.id) }
    updateMouseShield()
    // Next turn, once its card holds its page: the keyboard goes to what's on top, the Peek or a pop-up over it (a
    // question over them takes it itself, `PeekQuestionKeyboard`).
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window, !self.holdsKeyboardOffPage, case .popup(let top, _)? = self.modals.current,
            top.view.window === window else { return }
      self.runtime.focusPage(top, in: window)
    }
  }

  /// Waiting Peeks whose pages now show in a mini-window (⌥⌘N's bar, a pop-out) show there, over the page, as one opened
  /// there would.
  private func handParkedPeeksToMiniWindows() {
    for tab in effects.miniWindowTabs where PeekParking.isParked(tab.id) {
      guard let list = effects.miniWindows.modals(for: tab.id) else { continue }
      for modal in PeekParking.unpark(tab.id) { list.present(modal, for: tab.id) }
    }
  }
}
