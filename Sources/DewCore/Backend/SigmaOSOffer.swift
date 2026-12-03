import Foundation

/// "Bring over your SigmaOS data?": offered once per profile to someone who used SigmaOS, right after they're in
/// (setup finished, or skipped for a returning account) and nothing else is on screen. "Not now" leaves the same thing
/// in Settings › Account. Never in a dev copy or test run unless it asks for it (`DewBackend.offersSigmaOSData`).
/// With SigmaOS on this Mac it isn't offered after a setup whose import step listed SigmaOS: they had the choice there
/// (`setupListedDefaultsKey`). A returning account whose setup skipped that step (finished on another Mac, or skipped
/// whole) never had it, so it's still offered.
/// - With SigmaOS on this Mac: its workspaces, pages, history, site settings and website logins there (`LegacyImportService`).
@MainActor
public enum SigmaOSOffer {
  /// Set once the offer was shown on this profile (whatever the answer), in the open account's settings.
  public static let shownDefaultsKey = "sigmaOSOffer.shown"
  /// Set when setup's import step listed SigmaOS on this Mac, whatever was picked there, in the open account's settings.
  /// The offer of this Mac's data isn't made then; the cloud session's still is.
  public static let setupListedDefaultsKey = "sigmaOSOffer.setupListed"
  public static let title = "Bring over your SigmaOS data?"

  /// With SigmaOS on this Mac. `hasPasswords`: the keychain helper counted at least one SigmaOS login on this Mac, so
  /// the message names saved passwords; when it's 0 or unknown they're left out (the rest still comes over).
  static func localMessage(hasPasswords: Bool) -> String {
    var items = ["workspaces", "pages", "history", "signed-in sites"]
    if hasPasswords { items.append("saved passwords") }
    return "Your " + list(items) + " from SigmaOS on this Mac."
  }

  /// Also Settings › Account's row. `hasPasswords`: see `localMessage`.
  public static func message(_ backend: DewBackend, hasPasswords: Bool) -> String {
    localMessage(hasPasswords: hasPasswords)
  }

  /// The migration offer dialog ("Bring over your SigmaOS data?"), built in one place for the real offer
  /// (`AppState.offerSigmaOSDataIfNeeded`) and its scenarios (`UIScenarios`), so their title, message, icon and buttons
  /// can't drift. `bringOver`/`notNow` are the two buttons' actions (no-ops in a static scenario).
  public static func offerDialog(_ backend: DewBackend, hasPasswords: Bool,
                                 bringOver: @escaping @MainActor () -> Void,
                                 notNow: @escaping @MainActor () -> Void) -> SensitiveOperation {
    SensitiveOperation(
      title: title, message: message(backend, hasPasswords: hasPasswords),
      icon: .symbol("square.and.arrow.down.on.square.fill"),
      buttons: [ModalButton(title: "Bring it over", style: .mainAction, action: bringOver),
                ModalButton(title: "Not now", style: .cancelAction, action: notNow)])
  }

  /// "a", "a and b", "a, b and c" — a plain English list with "and" before the last.
  private static func list(_ items: [String]) -> String {
    guard let last = items.last else { return "" }
    return items.count == 1 ? last : items.dropLast().joined(separator: ", ") + " and " + last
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
    guard isOfferable(backend, defaults: defaults), hasSomethingToBringOver(backend) else { return false }
    return !(backend.sigmaOSInstalled() && defaults.bool(forKey: setupListedDefaultsKey))
  }

  public static func markShown(defaults: UserDefaults) {
    defaults.set(true, forKey: shownDefaultsKey)
  }

  public static func markListedInSetup(defaults: UserDefaults) {
    defaults.set(true, forKey: setupListedDefaultsKey)
  }

  private static func isOfferable(_ backend: DewBackend, defaults: UserDefaults) -> Bool {
    guard backend.offersSigmaOSData else { return false }
    let account = backend.account
    guard account.isSignedIn, account.profile != nil, account.signInStep == .idle else { return false }
    return !defaults.bool(forKey: shownDefaultsKey)
  }
}
