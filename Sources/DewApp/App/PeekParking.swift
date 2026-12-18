import AppKit
import DewCore

/// Peeks waiting with their pages (Settings › Pages & Links "Keep Peek open when switching pages"): a browser window that
/// goes to another page parks the Peek over the page it leaves (`AppState.closePeekIfWindowMovedOn`) instead of closing
/// it, and shows it again, the same browser as it was left, when it's back on that page (`AppState.reconcileParkedPeek`).
/// A parked Peek's list holds it and what was over it (a pop-up its page opened, an extension's window, the questions
/// they asked) in order; it's never drawn. What a parked Peek asks meanwhile comes here (`AppEffects.peekModals`), and
/// waits, named in the needs-you list (`unseenQuestions`). One list per page, app-wide: the page shows in one window
/// at a time.
@MainActor
enum PeekParking {
  @MainActor @Observable final class Store {
    var lists: [UUID: ModalPresenter] = [:]
  }
  private static let store = Store()

  /// Peeks just brought back, by handle, whose card shows at once (no slit opening, no buttons sliding in: `Peek`), read
  /// once by the card made for them.
  private static var restored: Set<ObjectIdentifier> = []

  /// The parked list of `sourceID`'s Peek, when it has one.
  static func list(for sourceID: UUID) -> ModalPresenter? { store.lists[sourceID] }

  /// Every parked list (`ModalCards.allPresenters`: `dew` and the tests see what waits there).
  static var allPresenters: [ModalPresenter] { Array(store.lists.values) }

  /// How many Peeks wait (the perf harness counts them).
  static var count: Int { store.lists.count }

  /// `sourceID`'s Peek waits here (observed: its page's row reads it).
  static func isParked(_ sourceID: UUID) -> Bool { store.lists[sourceID] != nil }

  /// The Peek `peek` and everything over it in `list` that goes with it: the pop-ups and extension windows shown over it
  /// (`TabRuntime.peek(under:)`) and the questions any of them asked (`ModalPresenter.askedOverPeek`, or from their own
  /// origin), in order, off `list`, unanswered. A "Close pop-up?" asked over them goes, as Cancel does: its buttons act
  /// on the list it was asked in.
  static func takeGroup(of peek: any BrowserHandle, from list: ModalPresenter, app: AppState) -> [ModalPresenter.Modal] {
    let all = list.all
    guard let index = all.firstIndex(where: { if case .popup(let h, _) = $0 { return h === peek } else { return false } }),
          case .popup(_, let sourceID) = all[index] else { return [] }
    var handles: [any BrowserHandle] = [peek]
    var ids: Set<String> = [all[index].id]
    for modal in all[(index + 1)...] {
      guard case .popup(let handle, _) = modal, app.runtime.peek(under: handle) === peek else { continue }
      handles.append(handle)
      ids.insert(modal.id)
    }
    let askers = Set(handles.map { ObjectIdentifier($0) })
    for modal in all[(index + 1)...] where !modal.isPopup && !list.isInCorner(modal) && list.asker(of: modal) == sourceID {
      if let asker = ModalPresenter.askedOverPeek[modal.id], askers.contains(asker) {
        ids.insert(modal.id)
      } else if handles.contains(where: { ModalPresenter.isAsked(modal, by: $0) }) {
        ids.insert(modal.id)
      }
    }
    list.remove(id: closePopupQuestionID)
    return list.take(ids: ids)
  }

  /// "Close pop-up?" (`ShellModalLayer.backdropTapped`).
  static let closePopupQuestionID = "confirm.Close pop-up?"

  /// Parks `peek` and what's over it, taken off `list` (the window's), on its page `sourceID`: its browsers hidden
  /// (they stop drawing, as a page left behind does), what it asks from now on waiting here.
  static func park(_ peek: any BrowserHandle, sourceID: UUID, from list: ModalPresenter, app: AppState) {
    let group = takeGroup(of: peek, from: list, app: app)
    guard !group.isEmpty else { return }
    let parked = store.lists[sourceID] ?? makeList(sourceID)
    for modal in group { parked.present(modal, for: sourceID) }
    hideBrowsers(in: parked)
  }

  private static func makeList(_ sourceID: UUID) -> ModalPresenter {
    let list = ModalPresenter()
    // A question come or gone here: the needs-you list names it (`unseenQuestions`).
    list.onStackChange = { needsYouChanged() }
    store.lists[sourceID] = list
    return list
  }

  /// The parked browsers stop drawing (a pop-up that comes over a parked Peek later too: `AppEffects.presentPopup`).
  static func hideBrowsers(in list: ModalPresenter) {
    for case .popup(let handle, _) in list.all { handle.setVisible(false) }
  }

  /// `sourceID`'s parked list, taken whole, its entry gone: to show over its page again (`AppState.reconcileParkedPeek`)
  /// or in its mini-window. The Peek's card shows at once (`takeRestored`).
  static func unpark(_ sourceID: UUID) -> [ModalPresenter.Modal] {
    guard let list = store.lists.removeValue(forKey: sourceID) else { return [] }
    let taken = list.take()
    for case .popup(let handle, _) in taken.prefix(1) { restored.insert(ObjectIdentifier(handle)) }
    needsYouChanged()
    return taken
  }

  /// `handle`'s Peek card is one brought back (`unpark`): it shows at once. Read once.
  static func takeRestored(_ handle: any BrowserHandle) -> Bool {
    guard restored.remove(ObjectIdentifier(handle)) != nil else { return false }
    restoredAt = ProcessInfo.processInfo.systemUptime
    return true
  }

  /// When a Peek's card last came back (`takeRestored`).
  private static var restoredAt: TimeInterval = -.infinity

  /// The blur behind a Peek made now is a brought-back Peek's (its card made a moment ago, in the layout this one is
  /// in or the next): it's in place at once, as the card is, not shrinking onto the page from a gutter.
  static var blurShowsAtOnce: Bool { ProcessInfo.processInfo.systemUptime - restoredAt < 0.3 }

  /// `sourceID`'s parked Peek ends quietly (no toast, no Undo): its page closed, was freed by hand, or its window closed.
  /// Its pop-ups close, its questions are answered as a click beside them is.
  static func drop(_ sourceID: UUID, app: AppState) {
    guard let list = store.lists.removeValue(forKey: sourceID) else { return }
    let taken = list.take()
    needsYouChanged()
    for modal in taken.reversed() {
      if case .popup(let handle, _) = modal {
        app.runtime.closePopup(handle)
      } else {
        ModalPresenter.answerDefault(modal)
      }
    }
  }

  /// A parked Peek or a pop-up over one closed (its page closed it, its browser went): its card goes; with no Peek left
  /// in the list, what was over it goes too, answered as a click beside it, and the entry with it.
  static func popupDidClose(_ popup: any BrowserHandle, app: AppState) {
    for (sourceID, list) in store.lists where list.holds(popup) {
      list.dismissPopup(popup)
      let peekLeft = list.all.contains { if case .popup(let h, _) = $0 { return app.runtime.isPeek(h) } else { return false } }
      guard !peekLeft else { continue }
      drop(sourceID, app: app)
    }
  }

  /// Questions waiting in parked lists, as the needs-you list names them: the page, and what its Peek asks. A site that
  /// only asks to send notifications just waits.
  static func unseenQuestions() -> [(tabID: UUID, modal: ModalPresenter.Modal)] {
    store.lists.flatMap { sourceID, list in
      list.all.filter { !$0.isPopup && !$0.onlyAsksToNotify && !list.isInCorner($0) }.map { (sourceID, $0) }
    }
  }

  private static func needsYouChanged() {
    (NSApp.delegate as? AppDelegate)?.appState?.services.needsYou.refresh()
  }
}
