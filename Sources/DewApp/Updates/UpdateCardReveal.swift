import AppKit
import DewCore

/// Check for updates answers in the Update ready card (`ReadyUpdateFlow`), brought into sight: the
/// card answers where it can be seen, and when it can't, a main window comes forward and a floating sidebar comes out:
///
/// - a mini-window in front, the main window minimized, or none open: the active main window comes forward (or opens);
/// - for `UpdateCardState.answerTime` after the card's latest answer (and all through Checking…, however long), the card
///   takes the sidebar's card place over a crash note, a nudge or a tip
///   (`AppServices.updateCardAnswering`), so the answer is what shows;
/// - a page in fullscreen, or Dew not the active app (a download someone waited for finishing while they're in another
///   app): nothing comes forward; the card is right when they look.
///
/// "You're up to date", "Couldn't check" and Check for updates' "Couldn't download" go after the same time, unless the
/// pointer is over the card. One per account's services (`AppDelegate.attachUpdater`): held weakly, an account switch
/// lets them go.
@MainActor
final class UpdateCardReveal {
  private weak var services: AppServices?
  private var holdTask: Task<Void, Never>?
  /// A reveal is under way: each new answer starts the time again.
  private var revealing = false
  private var answerTask: Task<Void, Never>?
  private var shown = UpdateCardState.ready
  /// Dew is the app in front (E2E's background runs stand in for it).
  var appIsActive: () -> Bool = { NSApp.isActive }

  init(services: AppServices) {
    self.services = services
  }

  /// Someone asked: bring the card into sight.
  func reveal() {
    guard let services, appIsActive(), !(NSApp.keyWindow is HTMLFullscreenWindow) else { return }
    if !(NSApp.keyWindow is MainWindow) { services.windows.showActiveWindow() }
    revealing = true
    services.updateCardAnswering = true
    services.updateCardReveals += 1
    // After `showActiveWindow`: a window it opened is the active one once it's set up.
    DispatchQueue.main.async { [weak self] in self?.holdCard() }
  }

  /// The card's state changed (`AppUpdater.onCardState`).
  func cardChanged(to state: UpdateCardState) {
    let was = shown
    shown = state
    // A new answer while revealing: the full time again (not when an answer just had its time).
    if revealing && !was.goesByItself { holdCard() }
    answerTask?.cancel()
    answerTask = nil
    guard state.goesByItself else { return }
    answerTask = Task { [weak self] in
      try? await Task.sleep(for: UpdateCardState.answerTime)
      // The pointer over the card keeps the answer: looked at again each second.
      while !Task.isCancelled, self?.services?.updateCardHovered == true {
        try? await Task.sleep(for: .seconds(1))
      }
      guard !Task.isCancelled, let self else { return }
      self.answerTask = nil
      self.services?.updater?.answerSeen()
    }
  }

  /// Another account's services take over: lets go of the timers.
  func stop() {
    holdTask?.cancel()
    answerTask?.cancel()
    finish()
  }

  private func holdCard() {
    guard revealing else { return }
    // No window to show it in (signed out): nothing to wait for.
    guard let app = services?.windows.active, !app.isClosed else { finish(); return }
    holdTask?.cancel()
    holdTask = Task { [weak self] in
      try? await Task.sleep(for: UpdateCardState.answerTime)
      // Still Checking… (a slow feed or check): held until the answer, whose change starts the time again.
      guard !Task.isCancelled, let self, self.shown != .checking else { return }
      self.finish()
    }
  }

  private func finish() {
    revealing = false
    services?.updateCardAnswering = false
  }
}
