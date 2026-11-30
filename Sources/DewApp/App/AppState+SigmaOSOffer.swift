import GRDB
import DewCore

/// "Bring over your SigmaOS data?" (`SigmaOSOffer`): once per profile, right after the account is in — setup finished
/// (`OnboardingSystem`'s end), or a returning account's sign-in that skips it — when no other modal is up. Without
/// SigmaOS on this Mac, Dew's server is asked first whether the account has a SigmaOS account.
extension AppState {
  func offerSigmaOSDataIfNeeded() {
    guard let backend, let modals = commandSystem?.env.modals, !requiresSignIn, onboarding == nil, modals.modal == nil, !isAnyModalShowing, !cards.anyShownInWindow else { return }
    guard SigmaOSOffer.shouldOffer(backend, defaults: defaults) else { return }
    SigmaOSOffer.markShown(defaults: defaults)
    modals.present(.sensitiveOperation(SensitiveOperation(
      title: SigmaOSOffer.title, message: SigmaOSOffer.message(backend), icon: .symbol("square.and.arrow.down.on.square.fill"),
      buttons: [
        ModalButton(title: "Bring it over", style: .mainAction) {
          modals.dismiss()
          Task { await backend.bringOverSigmaOS() }
        },
        ModalButton(title: "Not now", style: .cancelAction) { modals.dismiss() },
      ])))
  }

  func showSigmaOSProgress(_ shown: Bool) {
    if shown {
      activeApp.toasts.post(Toast(id: "sigmaos.cloud", title: "Bringing over your SigmaOS data…", text: "", icon: "square.and.arrow.down",
                                  iconColorRole: .accent, sticky: true))
    } else {
      activeApp.toasts.dismiss(id: "sigmaos.cloud")
    }
  }

  /// This profile has SigmaOS's local data: an earlier import recorded its store.
  var hasImportedSigmaOSData: Bool {
    (try? database.writer.read { db in try AppStateRecord.fetchOne(db, key: AppStateKey.legacyImportMarker) }) != nil
  }

  /// That import read SigmaOS's login stores too (`LegacyImportFlow.importCookies`).
  var hasImportedSigmaOSLogins: Bool {
    (try? database.writer.read { db in try AppStateRecord.fetchOne(db, key: AppStateKey.legacyLoginsMarker) }) != nil
  }
}
