import AppKit
import DewCore

/// `CommandContext` hooks for features that use Dew's server (they replace the protocol's "needs the backend"
/// defaults). Account actions are here; cloud sync is in `AppState+Sync.swift`, Dew Agent in
/// `AppState+DewAgentChat.swift` (chat panel, explain, voice), `AppState+DewAgentReport.swift` (summaries) and
/// `AppState+DewAgentRewrite.swift` (rewording and translating pages in place).
extension AppState {
  func reconcileAccountOnboarding() {
    guard let account = backend?.account, account.isSignedIn, account.profile != nil, !account.isNewAccount, let onboarding else { return }
    onboarding.completeForReturningAccount()
    self.onboarding = nil
    refreshDisplayedTabs(immediately: true)
  }

  func performBackendAction(_ action: BackendAction) {
    switch action {
    // The command logs out at once; Preferences › Account asks first.
    case .logOut: logOutOfDew()
    case .resetAccount: resetDewAccount()
    case .checkForUpdates: checkForUpdates()
    case .resetNudges:
      showToast(ToastRequest(title: "Not available yet", subtitle: "This feature isn't in this build yet.", icon: "icloud.slash",
                             sentiment: .negative))
    }
  }

  /// Dew Agent's commands (Ask Dew, Summarize, Translate, …): nothing in a build without it.
  func performAIAction(_ action: AIAction, tabID: UUID?) {
    guard let chat = AppExtras.appChat else {
      // Without Dew Agent, Ask Dew is its panel with only the field (`AskDewPanel`): its key and button open it (the
      // panel takes the field's keyboard) and close it.
      if action == .toggleAssistant { toggleAskDewPanel() }
      return
    }
    chat.perform(action, tabID: tabID, in: self)
  }

  /// Ask Dew's panel in the right panel, open or closed (`AskDewPanel`).
  private func toggleAskDewPanel() {
    if rightPanel.showing, rightPanel.sideViewType == .assistant {
      rightPanel.showing = false
      return
    }
    rightPanel.sideViewType = .assistant
    rightPanel.showing = true
  }

  /// Check for updates: Sparkle's own window ("up to date", or the update with Install), or, when an update is
  /// already downloaded, an offer to restart now.
  func checkForUpdates() {
    guard let updater else {
      showToast(ToastRequest(title: "Updates are off", subtitle: "This build doesn't update itself.", icon: "arrow.down.circle"))
      return
    }
    guard let version = updater.readyVersion else { updater.checkForUpdates(); return }
    modals.present(.confirmation(ConfirmationRequest(
      title: "Update ready", message: "Restart now to get version \(version)? Your pages reopen where they were.",
      icon: "arrow.down.circle.fill",
      buttons: [ConfirmationRequest.Button(title: "Restart now", style: .main) { [weak self] in
                  self?.modals.remove(id: "confirm.Update ready")
                  updater.restartToUpdate()
                },
                ConfirmationRequest.Button(title: "Later", style: .cancel) { [weak self] in
                  self?.modals.remove(id: "confirm.Update ready")
                }])))
  }

  func rewordPage(_ tabID: UUID?, prompt: String) { AppExtras.appChat?.reword(tabID, prompt: prompt, in: self) }

  // MARK: Account

  func logOutOfDew() {
    guard let backend, backend.account.isSignedIn else {
      showToast(ToastRequest(title: "You're not signed in", subtitle: "Sign in from Settings › Account.", icon: "person.crop.circle"))
      return
    }
    backend.account.logOut()
    showToast(ToastRequest(title: "Logged out of Dew", subtitle: "Your workspaces and pages stay on this Mac.", icon: "hand.wave.fill"))
  }

  /// "Reset account" (already confirmed by the command): deletes the cloud session (`POST /users/clear-sync`). The
  /// local session is kept — this build never wipes local data from an account action.
  func resetDewAccount() {
    guard let backend, let token = backend.account.token else {
      backend?.presentSignIn?()
      return
    }
    Task { @MainActor [weak self] in
      do {
        try await backend.api.clearSync(token: token)
        _ = try? await backend.account.refreshUser()
        self?.showToast(ToastRequest(title: "Synced data deleted", subtitle: "Your pages on this Mac are unchanged.",
                                     icon: "icloud.slash", sentiment: .positive))
      } catch {
        self?.showToast(ToastRequest(title: "Couldn't reset your account", subtitle: DewAPIError.from(error).errorDescription,
                                     icon: "exclamationmark.triangle.fill", sentiment: .negative))
      }
    }
  }
}
