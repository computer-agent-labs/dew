import DewCore

/// With Apple Passwords connected, the iCloud Passwords extension would offer the same logins a second time: a needs-you
/// card asks once, on this Mac, whether to remove it (`NeedsYou`'s `.passwordRemove`). Keep or ✕ ends
/// the card as Remove does (`ExtensionSettings.passwordAppCardDismissed`, under `iCloudPasswordsRemoveKey`).
extension ExtensionsSystem {
  enum ICloudPasswordsRemoveText {
    static let title = "Remove iCloud Passwords?"
    static let line = "Dew fills from Apple Passwords now, so the extension isn't needed."
    static let keep = "Keep"
    static let remove = "Remove"
  }

  static let iCloudPasswordsRemoveKey = "\(iCloudPasswordsID).remove"
  /// Whether the iCloud Passwords extension is in (E2E sets another: its store install needs a Chrome Web Store page).
  static var iCloudPasswordsInstalled: (ExtensionsSystem) -> Bool = { $0.model.info(iCloudPasswordsID) != nil }

  /// Worked out with the password app card: when the default, the installed list or the settings change, and when Apple
  /// Passwords is connected or disconnected. Never before it's connected: the extension is still how the person saves to
  /// the Passwords app then.
  func iCloudPasswordsRemoveMayAsk() {
    let ask = controller.isInstalledListCurrent && commands.passwords?.usesApplePasswords == true
      && Self.iCloudPasswordsInstalled(self)
      && !model.settings.passwordAppCardDismissed.contains(Self.iCloudPasswordsRemoveKey)
    if iCloudPasswordsRemoveAsking != ask { iCloudPasswordsRemoveAsking = ask }
  }

  /// The card's answer: either is remembered; Remove uninstalls the extension.
  func answerICloudPasswordsRemove(remove: Bool) {
    guard iCloudPasswordsRemoveAsking else { return }
    model.notePasswordAppCardDismissed(Self.iCloudPasswordsRemoveKey)
    iCloudPasswordsRemoveAsking = false
    if remove { uninstall(Self.iCloudPasswordsID) }
  }
}
