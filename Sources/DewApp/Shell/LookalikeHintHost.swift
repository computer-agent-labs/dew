import AppKit
import DewCore

/// Dew's lookalike hint for a page shown here (`LookalikeHint`, without a view): the pane, the mini-window, a Peek and a
/// pop-up make one per page they show and `end()` it when the page stops showing there; its toast goes with it. The
/// hint shows while the page's tip is up and its window is the one in use, as the page's own toast.
@MainActor
final class LookalikeHintHost {
  /// The pane's or mini-window's page; nil for a Peek's or pop-up's.
  let tab: BrowserTab?
  private let hint: LookalikeHint
  private let tip: @MainActor () -> SafetyTip?
  private let shown: @MainActor () -> Bool
  private let sidePage: @MainActor () -> Bool
  private var observation: StateObservation?

  /// A page's, in the main window's pane (`isShown`: the window is key) or a mini-window (`inMiniWindow`, it looks key):
  /// a toast of each's own, so the one the page leaves never takes the other's.
  convenience init(app: AppState, tab: BrowserTab, inMiniWindow: Bool = false, isShown: @escaping @MainActor () -> Bool) {
    self.init(app: app, tab: tab, id: Self.toastID(tab.id, inMiniWindow: inMiniWindow),
              tip: { [weak tab] in tab?.liveState.safetyTip },
              shown: isShown, sidePage: { [weak tab] in !inMiniWindow && tab?.displayInSideView == true },
              answer: { [weak app, weak tab] leave in if let app, let tab { app.runtime.answerSafetyTip(tab, leave: leave) } })
  }

  /// A Peek's or pop-up's (its tip from `TabRuntime.popupCertificateWarning(for:)`), shown by `presenter`: the main
  /// window's (shown while it's key) or a mini-window's (while it looks key).
  convenience init(app: AppState, popup: any BrowserHandle, presenter: ModalPresenter) {
    self.init(app: app, tab: nil, id: "lookalike.popup.\(UInt(bitPattern: ObjectIdentifier(popup).hashValue))",
              tip: { [weak app, weak popup] in popup.flatMap { app?.runtime.popupCertificateWarning(for: $0)?.safetyTip } },
              shown: { [weak app, weak presenter] in
                guard let app, let presenter else { return false }
                return presenter === app.modals ? app.isKeyWindow : app.effects.miniWindows.looksKey(presenter: presenter)
              },
              sidePage: { false },
              answer: { [weak popup] leave in popup?.answerSafetyTip(leave: leave) })
  }

  static func toastID(_ tab: UUID, inMiniWindow: Bool = false) -> String {
    "lookalike.\(inMiniWindow ? "mini." : "")\(tab.uuidString)"
  }

  private init(app: AppState, tab: BrowserTab?, id: String, tip: @escaping @MainActor () -> SafetyTip?,
               shown: @escaping @MainActor () -> Bool, sidePage: @escaping @MainActor () -> Bool,
               answer: @escaping @MainActor (Bool) -> Void) {
    self.tab = tab
    self.tip = tip
    self.shown = shown
    self.sidePage = sidePage
    hint = LookalikeHint(toasts: app.toasts, id: id, answer: answer)
    observation = StateObservation(value: { [weak self] in self?.read() }, changed: { [weak self] _ in self?.sync() })
    // Its first look on the next turn: its host makes it in a layout pass, where no toast is posted.
    RunLoop.main.perform { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.observation != nil else { return }
        self.sync()
      }
    }
  }

  private struct Reads: Equatable {
    var tip: SafetyTip?
    var shown: Bool
    var sidePage: Bool
  }

  private func read() -> Reads { Reads(tip: tip(), shown: shown(), sidePage: sidePage()) }

  /// A Peek's or pop-up card's: made as it goes into a window, ended as it leaves.
  static func follow(_ host: inout LookalikeHintHost?, inWindow: Bool, make: () -> LookalikeHintHost) {
    if inWindow {
      if host == nil { host = make() }
    } else {
      host?.end()
      host = nil
    }
  }

  /// The page no longer shows here: its toast goes (the tip stays the page's).
  func end() {
    observation?.cancel()
    observation = nil
    hint.end()
  }

  private func sync() {
    let r = read()
    hint.update(r.tip, shown: r.shown, sidePage: r.sidePage)
  }
}
