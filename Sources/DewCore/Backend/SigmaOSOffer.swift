import Foundation

/// "Bring over your SigmaOS data?": offered once per profile to someone who used SigmaOS, right after they're in
/// (setup finished, or skipped for a returning account) and nothing else is on screen. "Not now" leaves the same thing
/// in Settings › Account. Never in a dev copy or test run unless it asks for it (`DewBackend.offersSigmaOSData`).
/// - With SigmaOS on this Mac: its workspaces, pages, history, site settings and website logins there (`LegacyImportService`).
@MainActor
public enum SigmaOSOffer {
  /// Set once the offer was shown on this profile (whatever the answer), in the open account's settings.
  public static let shownDefaultsKey = "sigmaOSOffer.shown"
  public static let title = "Bring over your SigmaOS data?"
  static let localMessage = "Your workspaces, pages, history, signed-in sites and saved passwords from SigmaOS on this Mac."
  /// Also Settings › Account's row.
  public static func message(_ backend: DewBackend) -> String {
    localMessage
  }

  /// Something of SigmaOS on this Mac hasn't come over: its data into this profile, or the account's half
  /// (`DewCoreExtras.sigmaOSProfileWanted`). Without SigmaOS here, nothing.
  public static func hasSomethingToBringOver(_ backend: DewBackend) -> Bool {
    guard backend.offersSigmaOSData else { return false }
    if backend.sigmaOSInstalled() {
      if !backend.sigmaOSDataImported() { return true }
    return DewExtras.core?.sigmaOSProfileWanted(backend) == true
    }
    return false
  }

  /// Whether to offer now. The app adds what only it knows: that setup is over and no other modal is up.
  public static func shouldOffer(_ backend: DewBackend, defaults: UserDefaults) -> Bool {
    isOfferable(backend, defaults: defaults) && hasSomethingToBringOver(backend)
  }

  public static func markShown(defaults: UserDefaults) {
    defaults.set(true, forKey: shownDefaultsKey)
  }

  private static func isOfferable(_ backend: DewBackend, defaults: UserDefaults) -> Bool {
    guard backend.offersSigmaOSData else { return false }
    let account = backend.account
    guard account.isSignedIn, account.profile != nil, account.signInStep == .idle else { return false }
    return !defaults.bool(forKey: shownDefaultsKey)
  }
}
