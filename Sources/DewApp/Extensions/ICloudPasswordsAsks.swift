import DewCore
import OSLog

/// The iCloud Passwords extension and Dew Keychain's own Apple Passwords connect, as needs-you cards, each asked once on
/// this Mac and kept answered in `ExtensionSettings.passwordAppCardDismissed`:
/// - Connect (`NeedsYou`'s `.passwordConnect`, `ICloudPasswords.connectAsk`): Dew Keychain fills without Apple Passwords
///   while the extension is in (Connect removes it once connected), or after another Mac's uninstall took it off this
///   one. Keep extension, Not now or ✕ answers it.
/// - Remove (`.passwordRemove`): with Apple Passwords connected, the extension would offer the same logins a second
///   time: Keep or Remove, ✕ as Keep.
extension ExtensionsSystem {
  enum ICloudPasswordsRemoveText {
    static let title = "Remove iCloud Passwords?"
    static let line = "Dew Keychain fills from Apple Passwords, so the extension isn't needed."
    static let keep = "Keep"
    static let remove = "Remove"
  }

  enum ICloudPasswordsConnectText {
    static let title = "Connect Apple Passwords?"
    static func line(_ ask: ICloudPasswords.ConnectAsk) -> String {
      switch ask {
      case .replaceExtension: "Dew Keychain fills from Apple Passwords. Connecting removes the iCloud Passwords extension."
      case .removedElsewhere: "Another Mac removed the iCloud Passwords extension. Connect to fill from Apple Passwords in Dew Keychain."
      }
    }
    /// The quiet answer: the extension stays, or (gone already) nothing changes. Either is for good.
    static func quiet(_ ask: ICloudPasswords.ConnectAsk) -> String { ask == .replaceExtension ? "Keep extension" : "Not now" }
    static let connect = "Connect"
    static let connected = "Apple Passwords connected"
    static let removed = "Removed the iCloud Passwords extension."
  }

  static let iCloudPasswordsRemoveKey = ICloudPasswords.removeKey
  /// Whether the iCloud Passwords extension is in (E2E sets another: its store install needs a Chrome Web Store page).
  static var iCloudPasswordsInstalled: (ExtensionsSystem) -> Bool = { $0.model.info(iCloudPasswordsID) != nil }
  /// Removes it after the connect card's Connect (E2E sets another, with its stand-in for the installed extension).
  static var iCloudPasswordsUninstall: (ExtensionsSystem) async throws -> Void = { try await $0.model.uninstall(iCloudPasswordsID) }

  /// Both cards, worked out with the password app card: when the default, the installed list or the settings change,
  /// and when Apple Passwords is connected or disconnected. Remove never before it's connected: the extension is still
  /// how the person saves to the Passwords app then. Neither while the connect card's own connect and removal run.
  /// Dew Keychain counts as filling while it's the default shown, not while another pick waits for its install.
  func iCloudPasswordsMayAsk() {
    let current = controller.isInstalledListCurrent && !iCloudPasswordsReplacing
    let passwords = commands.passwords
    let connected = passwords?.usesApplePasswords == true
    let installed = current && Self.iCloudPasswordsInstalled(self)
    let answered = Set(model.settings.passwordAppCardDismissed)
    let remove = current && connected && installed && !answered.contains(Self.iCloudPasswordsRemoveKey)
    if iCloudPasswordsRemoveAsking != remove { iCloudPasswordsRemoveAsking = remove }
    let connect = current && passwords != nil ? ICloudPasswords.connectAsk(
      offered: PasswordsSystem.applePasswordsOffered(), dewKeychainFills: shownDefault(.passwordManager) == ExtensionDefaults.builtIn,
      connected: connected, installed: installed,
      removedByAnotherMac: model.settings.removedByAnotherMac.contains(Self.iCloudPasswordsID), answered: answered) : nil
    if iCloudPasswordsConnectAsking != connect { iCloudPasswordsConnectAsking = connect }
  }

  /// The Remove card's answer: either is remembered; Remove uninstalls the extension.
  func answerICloudPasswordsRemove(remove: Bool) {
    guard iCloudPasswordsRemoveAsking else { return }
    model.notePasswordAppCardDismissed(Self.iCloudPasswordsRemoveKey)
    iCloudPasswordsRemoveAsking = false
    if remove { uninstall(Self.iCloudPasswordsID) }
  }

  /// The connect card's answer, still the card `ask` (as drawn). The quiet one is remembered. Connect: the card goes
  /// while the code dialog shows; Cancel there brings it back. Connected, it's remembered, and with the extension in
  /// Dew removes it (the card said so) and one toast says both; should Chrome refuse, the Remove card asks instead.
  func answerICloudPasswordsConnect(_ ask: ICloudPasswords.ConnectAsk, connect: Bool) {
    guard iCloudPasswordsConnectAsking == ask, let passwords = commands.passwords else { return }
    guard connect else {
      model.notePasswordAppCardDismissed(ICloudPasswords.key(ask))
      iCloudPasswordsMayAsk()
      return
    }
    iCloudPasswordsReplacing = true
    iCloudPasswordsMayAsk()
    passwords.connectApplePasswords(then: { [weak self] in self?.connectedFromCard(ask) }, canceled: { [weak self] in
      self?.iCloudPasswordsReplacing = false
      self?.iCloudPasswordsMayAsk()
    })
  }

  private func connectedFromCard(_ ask: ICloudPasswords.ConnectAsk) {
    model.notePasswordAppCardDismissed(ICloudPasswords.key(ask))
    // Gone already (another Mac's removal came while the code showed): nothing to remove here, nor to say removed.
    guard ask == .replaceExtension, Self.iCloudPasswordsInstalled(self) else {
      iCloudPasswordsReplacing = false
      iCloudPasswordsMayAsk()
      context.showToast(ToastRequest(title: ICloudPasswordsConnectText.connected, icon: "key.fill", sentiment: .positive))
      return
    }
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await Self.iCloudPasswordsUninstall(self)
        removeIconFiles(Self.iCloudPasswordsID)
        model.notePasswordAppCardDismissed(Self.iCloudPasswordsRemoveKey)
        context.showToast(ToastRequest(title: ICloudPasswordsConnectText.connected,
                                       subtitle: ICloudPasswordsConnectText.removed, icon: "key.fill",
                                       sentiment: .positive))
      } catch {
        Logger(subsystem: "com.dewbrowser.macos", category: "extensions").error("iCloud Passwords: couldn't remove it after connecting: \(String(describing: error), privacy: .public)")
      }
      iCloudPasswordsReplacing = false
      iCloudPasswordsMayAsk()
    }
  }
}
