import DewCore

/// The recovery code page and its nudge.
extension AppState {
  /// `CommandContext`: the page that's open, else a new one beside the current page.
  func openRecoveryCodePage() {
    if let tab = library.allTabs.first(where: \.isRecoveryCodePage) {
      actions.goToTab(tab)
      return
    }
    actions.createTab(in: nil, url: DewPage.recoveryCode.url, switchToTab: true, title: DewPage.recoveryCode.title)
  }

  /// The nudge under the pages (`RecoveryCodeNudge`), never during Set Up (a new account's first Mac makes its key at
  /// its first sync, which can come while Set Up still shows).
  var showsRecoveryNudge: Bool {
    _ = recoveryNudgeChanged
    return onboarding == nil && RecoveryCodeNudge.shows(live: liveSync, defaults: defaults)
  }

  func recoveryNudgeNotNow() {
    RecoveryCodeNudge.notNow(live: liveSync, defaults: defaults)
    recoveryNudgeChanged += 1
  }
}
