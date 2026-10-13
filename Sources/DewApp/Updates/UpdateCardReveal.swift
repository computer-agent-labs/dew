import AppKit
import DewCore

/// Check for updates answers in the Update ready card (`ReadyUpdateFlow`), brought into sight: the
/// card answers where it can be seen, and when it can't, a main window comes forward and a floating sidebar comes out:
///
/// - the main window not in front: it comes forward;
/// - Dew not the active app (a download someone waited for finishing while they're in another app): nothing comes
///   forward; the card is right when they look.
///
/// "You're up to date", "Couldn't check" and Check for updates' "Couldn't download" go after `UpdateCardState.answerTime`.
/// Held weakly by the app's state's owner: the app's state going lets it go.
@MainActor
final class UpdateCardReveal {
  private weak var app: AppState?
  private var answerTask: Task<Void, Never>?
  /// Dew is the app in front (E2E's background runs stand in for it).
  var appIsActive: () -> Bool = { NSApp.isActive }

  init(app: AppState) {
    self.app = app
  }

  /// Someone asked: bring the card into sight.
  func reveal() {
    guard app != nil, appIsActive(), !(NSApp.keyWindow is MainWindow) else { return }
    NSApp.windows.first { $0 is MainWindow }?.makeKeyAndOrderFront(nil)
  }

  /// The card's state changed (`AppUpdater.onCardState`).
  func cardChanged(to state: UpdateCardState) {
    answerTask?.cancel()
    answerTask = nil
    guard state.goesByItself else { return }
    answerTask = Task { [weak self] in
      try? await Task.sleep(for: UpdateCardState.answerTime)
      guard !Task.isCancelled, let self else { return }
      self.answerTask = nil
      self.app?.updater?.answerSeen()
    }
  }

  /// Lets go of the timer.
  func stop() {
    answerTask?.cancel()
    answerTask = nil
  }
}
