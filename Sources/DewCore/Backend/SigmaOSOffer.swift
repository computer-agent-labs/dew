import Foundation

/// "Bring over your SigmaOS data?": offered once per profile to someone who used SigmaOS, right after they're in
/// (setup finished, or skipped for a returning account) and nothing else is on screen. "Not now" leaves the same thing
/// in Settings › Account. Never in a dev copy or test run unless it asks for it (`DewBackend.offersSigmaOSData`).
/// With SigmaOS on this Mac it isn't offered after a setup whose import step listed SigmaOS: they had the choice there
/// (`setupListedDefaultsKey`). A returning account whose setup skipped that step (finished on another Mac, or skipped
/// whole) never had it, so it's still offered.
/// Only for SigmaOS on this Mac: its workspaces, pages, history, site settings and website logins there
/// (`SigmaOSImportService`, the cookie import), and in Dew's own build the account's half
/// (`DewCoreExtras.bringOverSigmaOSProfile`).
@MainActor
public enum SigmaOSOffer {
  /// Set once the offer was shown on this profile (whatever the answer), in the open account's settings.
  public static let shownDefaultsKey = "sigmaOSOffer.shown"
  /// Set when setup's import step listed SigmaOS on this Mac, whatever was picked there, in the open account's settings.
  /// The offer of this Mac's data isn't made then.
  public static let setupListedDefaultsKey = "sigmaOSOffer.setupListed"
  public static let title = "Bring over your SigmaOS data?"

  /// The offer's and Settings › Account's message. `hasPasswords`: the keychain helper counted at least one SigmaOS
  /// login on this Mac, so the message names saved passwords; when it's 0 or unknown they're left out (the rest still
  /// comes over).
  public static func message(hasPasswords: Bool) -> String {
    var items = ["workspaces", "pages", "history", "signed-in sites"]
    if hasPasswords { items.append("saved passwords") }
    return "Your " + list(items) + " from SigmaOS on this Mac."
  }

  /// The migration offer dialog ("Bring over your SigmaOS data?"), built in one place for the real offer
  /// (`AppState.offerSigmaOSDataIfNeeded`) and its scenarios (`UIScenarios`), so their title, message, icon and buttons
  /// can't drift. `bringOver`/`notNow` are the two buttons' actions (no-ops in a static scenario).
  public static func offerDialog(_ backend: DewBackend, hasPasswords: Bool,
                                 bringOver: @escaping @MainActor () -> Void,
                                 notNow: @escaping @MainActor () -> Void) -> SensitiveOperation {
    SensitiveOperation(
      title: title, message: message(hasPasswords: hasPasswords),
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
    guard backend.offersSigmaOSData, backend.sigmaOSInstalled() else { return false }
    if !backend.sigmaOSDataImported() { return true }
    return DewExtras.core?.sigmaOSProfileWanted(backend) == true
  }

  /// Whether to offer now. The app adds what only it knows: that setup is over and no other modal is up.
  public static func shouldOffer(_ backend: DewBackend, defaults: UserDefaults) -> Bool {
    guard isOfferable(backend, defaults: defaults), hasSomethingToBringOver(backend) else { return false }
    return !defaults.bool(forKey: setupListedDefaultsKey)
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

/// A SigmaOS account setup's import step can list as its own source (`ImportBrowser.sigmaOSAccount`). Only Dew's own
/// build finds one.
public struct SigmaOSAccountListing: Equatable, Sendable {
  /// When the account was last used (nil: not known).
  public var lastUsed: Date?
  /// Its website logins and site settings can come over too.
  public var bringsLogins: Bool

  public init(lastUsed: Date?, bringsLogins: Bool) {
    self.lastUsed = lastUsed
    self.bringsLogins = bringsLogins
  }
}

/// Which SigmaOS rows setup's "Bring it all over" lists: this Mac's SigmaOS (`ImportBrowser.sigmaOS`), the SigmaOS
/// account (`ImportBrowser.sigmaOSAccount`), or both, newer first. Most SigmaOS users last used it
/// on this Mac and see one row. A Mac where SigmaOS was barely used also gets the account: its store is missing (the
/// local row goes), or the account was used more than a day after the store last changed. A store whose date can't be
/// read, or an account without a last use, lists both, this Mac's first.
public enum SigmaOSSources {
  public struct Listing: Equatable, Sendable {
    public var local: Bool
    public var account: Bool
    /// The account's row comes before this Mac's.
    public var accountFirst: Bool
  }

  /// How much newer the account's last use must be than this Mac's store.
  public static let newerBy: TimeInterval = 24 * 60 * 60

  /// `localListed`: this Mac's SigmaOS is on the list (`ImportSystem.listsSigmaOS`). `localStore`: its store is there.
  /// `localChanged`: the store's (or its write-ahead log's) file date, nil when it couldn't be read.
  public static func listing(account: SigmaOSAccountListing?, localListed: Bool, localStore: Bool, localChanged: Date?) -> Listing {
    guard let account else { return Listing(local: localListed, account: false, accountFirst: false) }
    guard localListed, localStore else { return Listing(local: false, account: true, accountFirst: true) }
    guard let changed = localChanged, let used = account.lastUsed else { return Listing(local: true, account: true, accountFirst: false) }
    let newer = used.timeIntervalSince(changed) > newerBy
    return Listing(local: true, account: newer, accountFirst: newer)
  }
}
