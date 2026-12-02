import GRDB
import DewCore

/// "Bring over your SigmaOS data?" (`SigmaOSOffer`): once per profile, right after the account is in — setup finished
/// (`OnboardingSystem`'s end), or a returning account's sign-in that skips it — when no other modal is up. Without
/// SigmaOS on this Mac, Dew's server is asked first whether the account has a SigmaOS account.
extension AppState {
  func offerSigmaOSDataIfNeeded() {
    guard let backend, let modals = commandSystem?.env.modals, !requiresSignIn, onboarding == nil, modals.modal == nil, !isAnyModalShowing, !cards.anyShownInWindow else { return }
    guard SigmaOSOffer.shouldOffer(backend, defaults: defaults) else { return }
    // Count this Mac's SigmaOS logins first (off the main actor, no Touch ID), so the offer names saved passwords only
    // when there are some. The rest of the data comes over either way, so the offer still shows at 0 or unknown; only
    // the passwords clause, and the password bring-over itself, wait on the count.
    Task { @MainActor [weak self] in
      guard let self, let backend = self.backend, let modals = self.commandSystem?.env.modals else { return }
      await SigmaOSPasswordImportFlow.refreshPasswordCount(backend)
      // The count was async: re-check that nothing else opened meanwhile and we're still in a state to offer, then mark
      // the one-time offer shown only as it actually appears. Marking it before the await (or presenting without this
      // re-check) could burn the offer — a dropped `commandSystem` or a modal that arrived during the count would leave
      // it marked shown but never seen, or stack it on another dialog. Unmarked, it simply offers again next moment.
      guard !self.requiresSignIn, self.onboarding == nil, modals.modal == nil, !self.isAnyModalShowing,
            !self.cards.anyShownInWindow else { return }
      SigmaOSOffer.markShown(defaults: self.defaults)
      let hasPasswords = (backend.sigmaOSPasswordCount ?? 0) > 0
      modals.present(.sensitiveOperation(SensitiveOperation(
        title: SigmaOSOffer.title, message: SigmaOSOffer.message(backend, hasPasswords: hasPasswords),
        icon: .symbol("square.and.arrow.down.on.square.fill"),
        buttons: [
          ModalButton(title: "Bring it over", style: .mainAction) {
            modals.dismiss()
            Task { await backend.bringOverSigmaOS() }
          },
          ModalButton(title: "Not now", style: .cancelAction) { modals.dismiss() },
        ])))
    }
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
