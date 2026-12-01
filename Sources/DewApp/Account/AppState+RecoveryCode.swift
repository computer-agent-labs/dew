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

  /// The nudge under the pages (`RecoveryCodeNudge`).
  var showsRecoveryNudge: Bool {
    _ = recoveryNudgeChanged
    return RecoveryCodeNudge.shows(live: liveSync, defaults: defaults)
  }

  func recoveryNudgeNotNow() {
    RecoveryCodeNudge.notNow(live: liveSync, defaults: defaults)
    recoveryNudgeChanged += 1
  }
}
