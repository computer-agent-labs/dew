import AppKit
import DewCore

/// What the shell asks about the cards up in a browser window (`ModalPresenter`: a page's pop-up, a site's question, an
/// alert, Dew's own questions, Peek), by what it wants to know rather than where the cards are kept. Every reader goes
/// through here: the presenters (one per browser window, `AppState.modals`; one per mini-window,
/// `MiniWindowController.modals`) are read directly only by the code that presents into them and draws them.
@MainActor
struct ModalCards {
  let app: AppState

  /// The centred card on top of this browser window's own list: what its modal layer draws over the window (a corner
  /// card is never "the" modal).
  var windowTop: ModalPresenter.Modal? { app.modals.current }

  /// Some centred card is up in this browser window, whoever asked: hover, tooltips, the zoom button, the page's keyboard
  /// focus and Dew's own offers stand down. Corner cards take no keyboard and count for nothing here.
  var anyShownInWindow: Bool { app.modals.current != nil }

  /// A question is showing in this browser window, centred or at the top right, a needs-you card it shows included (a
  /// held ask, a chat's): What's New waits, and an extension's popup doesn't open by itself over it.
  var questionInWindow: Bool {
    let needsYou = app.services.needsYou
    return !app.modals.all.isEmpty || !needsYou.cards(for: needsYou.host(of: app)).isEmpty
  }

  /// The key mini-window shows a question: one of its cards, or a needs-you card of its own.
  var questionInFocusedMiniWindow: Bool {
    guard let tabID = app.miniWindowTabID else { return false }
    if !app.services.needsYou.cards(for: .miniWindow(tabID)).isEmpty { return true }
    return app.effects.miniWindows.modals(for: tabID)?.all.isEmpty == false
  }

  /// The list the keys and menu commands act on (Esc, Return, a pop-up's commands, Print): the key mini-window's,
  /// else this window's.
  var focusedPresenter: ModalPresenter { presenter(focusedMiniWindow: app.miniWindowTabID) }

  /// The list in focus when `tabID`'s mini-window is the one in focus (nil: this window).
  func presenter(focusedMiniWindow tabID: UUID?) -> ModalPresenter {
    tabID.flatMap { app.effects.miniWindows.modals(for: $0) } ?? app.modals
  }

  /// The card on top of `focusedPresenter`.
  var focusedTop: ModalPresenter.Modal? { focusedPresenter.current }

  /// The pop-up on top of `focusedPresenter` (a Peek is one), with the page it was opened from.
  var focusedPopup: (handle: any BrowserHandle, sourceTabID: UUID)? {
    guard case .popup(let handle, let sourceTabID)? = focusedTop else { return nil }
    return (handle, sourceTabID)
  }

  /// This window's list, then its mini-windows' (a popped-out page's cards show there).
  var presentersWithMiniWindows: [ModalPresenter] {
    [app.modals] + app.effects.miniWindowTabs.compactMap { app.effects.miniWindows.modals(for: $0.id) }
  }

  /// The lists a view in `window` can be under: this window's, and the mini-window's when `window` is one.
  func presenters(for window: NSWindow?) -> [ModalPresenter] {
    [app.modals] + (window.flatMap { app.effects.miniWindows.tabID(for: $0) }.flatMap { app.effects.miniWindows.modals(for: $0) }.map { [$0] } ?? [])
  }

  /// Every browser window's list, then each mini-window's: everything `dew` and the tests can see.
  static func allPresenters(_ app: AppState, windows: [AppState]? = nil) -> [ModalPresenter] {
    (windows ?? app.allWindows).map(\.modals) + app.effects.miniWindowTabs.compactMap { app.effects.miniWindows.modals(for: $0.id) }
  }

  /// Every card held for this browser window, centred and at the top right, oldest first (what `dew` and the tests look
  /// through).
  var shownInWindow: [ModalPresenter.Modal] { app.modals.all }

  /// This window's own list (Dew's questions, Peek; where a page's card goes while its page shows here).
  var windowPresenter: ModalPresenter { app.modals }

  /// Every card of this window's list, centred and at the top right, newest first, taken down as a click beside it does
  /// (a pop-up stays open, unseen: its page shows it again; `closingPopups`: it closes), as the account gate and the UI
  /// scenarios need.
  func dismissAllInWindow(closingPopups: Bool = false) {
    while let modal = app.modals.all.last {
      if closingPopups, case .popup(let handle, _) = modal {
        app.runtime.closePopup(handle)
        app.modals.dismissPopup(browserID: handle.id)
      } else {
        app.modals.dismissNewest()
      }
    }
  }
}

extension AppState {
  /// This window's cards, by what is asked of them (`ModalCards`).
  var cards: ModalCards { ModalCards(app: self) }
}
