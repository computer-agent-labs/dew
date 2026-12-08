import Foundation

/// "Bring over your SigmaOS data": setup's import step is where it's offered, and Settings › Account keeps a row for it
/// for anyone who wants it later. Never asked again after setup. Not in a dev copy or test run unless it asks for it
/// (`DewBackend.offersSigmaOSData`).
/// Only for SigmaOS on this Mac: its workspaces, pages, history, site settings and website logins there
/// (`SigmaOSImportService`, the cookie import), and in Dew's own build the account's half
/// (`DewCoreExtras.bringOverSigmaOSProfile`).
@MainActor
public enum SigmaOSOffer {
  /// Settings › Account's message. `hasPasswords`: the keychain helper counted at least one SigmaOS login on this Mac,
  /// so the message names saved passwords; when it's 0 or unknown they're left out (the rest still comes over).
  public static func message(hasPasswords: Bool) -> String {
    var items = ["workspaces", "pages", "history", "signed-in sites"]
    if hasPasswords { items.append("saved passwords") }
    return "Your " + list(items) + " from SigmaOS on this Mac."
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
