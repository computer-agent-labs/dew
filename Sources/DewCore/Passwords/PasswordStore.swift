import Foundation
import Security

/// A saved website login (a Keychain internet password: server = host, account = username).
public struct SavedCredential: Hashable, Sendable, Identifiable {
  public var host: String
  public var username: String
  /// Optional user label, shown as "host (label)".
  public var label: String
  /// Last saved from a plain-http page or sign-in card. Only a server's sign-in card reads it: on plain http (not
  /// loopback) it fills with marked logins only (`PasswordsController.httpAuthCredentials`). Unmarked means https.
  public var overPlainHTTP: Bool

  public init(host: String, username: String, label: String = "", overPlainHTTP: Bool = false) {
    self.host = host
    self.username = username
    self.label = label
    self.overPlainHTTP = overPlainHTTP
  }

  public var id: String { "\(host)\u{1}\(username)" }

  /// Host without "www.".
  public var prettyHost: String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

  /// "github.com (work)".
  public var prettyHostWithLabel: String { label.isEmpty ? prettyHost : "\(prettyHost) (\(label))" }
}

public enum PasswordStoreError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The Keychain refused (status code) — e.g. the user denied access.
  case keychain(OSStatus)
  case invalidHost
  case missingUsername
  case missingPassword
  /// The open data isn't any account's yet (logins are each account's own).
  case noAccount

  public var description: String {
    switch self {
    case .keychain(let status):
      return (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
    case .invalidHost: return "Invalid website"
    case .missingUsername: return "Username required"
    case .missingPassword: return "Password required"
    case .noAccount: return "Sign in to save passwords"
    }
  }
}

/// Storage of website logins. The app uses `KeychainPasswordStore`; tests and snapshots use `InMemoryPasswordStore`.
public protocol PasswordStore: Sendable {
  /// All saved logins (no secrets).
  func credentials() throws -> [SavedCredential]
  func password(host: String, username: String) throws -> String?
  /// Adds or replaces the login for (host, username).
  func save(host: String, username: String, password: String, label: String) throws
  /// The same, marking it saved over plain http (`SavedCredential.overPlainHTTP`) or not: the latest save decides.
  func save(host: String, username: String, password: String, label: String, overPlainHTTP: Bool) throws
  /// Deletes the login, and its one-time code with it.
  func delete(host: String, username: String) throws
  /// The login's authenticator seed (`OneTimeCodeSeed`), read only when Dew fills or shows a code; nil when it has none.
  func oneTimeCode(host: String, username: String) throws -> OneTimeCodeSeed?
  /// Keeps `seed` beside the login (nil takes it away). Saving or replacing the login's password leaves it as it is.
  func saveOneTimeCode(_ seed: OneTimeCodeSeed?, host: String, username: String) throws
  /// The logins that have a one-time code, by `SavedCredential.id` (no seed is read).
  func loginsWithOneTimeCodes() throws -> Set<String>
  /// Whether a save can land now. False while logins are each account's own and no account owns the open data (signed
  /// out): Dew doesn't ask "Save password?" for a save that would fail.
  var canSave: Bool { get }
  /// True for a store that can't list every login and answers by site instead (Apple Passwords): the controller loads
  /// a site's logins (`loadLogins`) as its login field shows, and readies a password (`loadPassword`) before filling it.
  var answersBySite: Bool { get }
  /// True for a store that answers by site but isn't connected yet (Apple Passwords pairs once each launch): its logins
  /// come once the person connects it.
  var needsConnecting: Bool { get }
  /// Loads `host`'s logins into `credentials()`; true when they changed.
  func loadLogins(forHost host: String) async -> Bool
  /// Readies the login's password for the next `password(host:username:)`.
  func loadPassword(host: String, username: String) async
  /// Saves a login from a save prompt, for a store that answers by site: a new one, or a new password for a saved one.
  @discardableResult
  func saveBySite(host: String, username: String, password: String) async throws -> SiteSave
  /// Dew Agent may sign in with this login: false for one Dew doesn't keep itself (`MergedPasswordStore`).
  func agentMayUse(_ credential: SavedCredential) -> Bool
  /// The password Dew Agent signs in with: Dew's own copy, never one another store would ask the person for.
  func agentPassword(host: String, username: String) throws -> String?
  /// The login's own source asks the person before it hands its password over (Apple's helper, where Touch ID is on):
  /// Dew asks nothing of its own for its fill.
  func sourceAsksToFill(_ credential: SavedCredential) -> Bool
}

/// How a save from a save prompt went (`PasswordStore.saveBySite`).
public enum SiteSave: Equatable, Sendable {
  case saved
  /// Kept in Dew Keychain, but the Passwords app didn't keep it (it didn't answer, its panel's Not Now, or a site it
  /// won't keep logins for).
  case savedInDewKeychainOnly
}

public extension PasswordStore {
  var canSave: Bool { true }
  var answersBySite: Bool { false }
  var needsConnecting: Bool { false }
  func loadLogins(forHost host: String) async -> Bool { false }
  func loadPassword(host: String, username: String) async {}
  @discardableResult
  func saveBySite(host: String, username: String, password: String) async throws -> SiteSave {
    try upsert(host: host, username: username, password: password)
    return .saved
  }
  func agentMayUse(_ credential: SavedCredential) -> Bool { true }
  func agentPassword(host: String, username: String) throws -> String? { try password(host: host, username: username) }
  func sourceAsksToFill(_ credential: SavedCredential) -> Bool { false }

  /// Stores without one-time codes (the iOS app's own wrappers) keep none.
  func oneTimeCode(host: String, username: String) throws -> OneTimeCodeSeed? { nil }
  func saveOneTimeCode(_ seed: OneTimeCodeSeed?, host: String, username: String) throws {}
  func loginsWithOneTimeCodes() throws -> Set<String> { [] }

  /// Stores that keep no plain-http mark (the iOS app's own) save without it: the login counts as https.
  func save(host: String, username: String, password: String, label: String, overPlainHTTP: Bool) throws {
    try save(host: host, username: username, password: password, label: label)
  }

  /// Saves a login, with validation: host normalized, username / password required.
  func upsert(host rawHost: String, username: String, password: String, label: String = "", overPlainHTTP: Bool = false) throws {
    guard let host = SiteMatching.normalizedHost(rawHost) else { throw PasswordStoreError.invalidHost }
    guard !username.isEmpty else { throw PasswordStoreError.missingUsername }
    guard !password.isEmpty else { throw PasswordStoreError.missingPassword }
    try save(host: host, username: username, password: password, label: label, overPlainHTTP: overPlainHTTP)
  }

  /// Edits a login, moving it when the host or username changed. The new item
  /// is saved before the old one goes, so a save the Keychain refuses loses nothing. Its one-time code moves with it, and
  /// so does its plain-http mark while the host stays.
  func replace(_ original: SavedCredential?, host: String, username: String, password: String, label: String) throws {
    guard let normalized = SiteMatching.normalizedHost(host) else { throw PasswordStoreError.invalidHost }
    guard !username.isEmpty else { throw PasswordStoreError.missingUsername }
    guard !password.isEmpty else { throw PasswordStoreError.missingPassword }
    try save(host: normalized, username: username, password: password, label: label,
             overPlainHTTP: original.map { $0.host == normalized && $0.overPlainHTTP } ?? false)
    if let original, original.host != normalized || original.username != username {
      if let seed = try oneTimeCode(host: original.host, username: original.username) {
        try saveOneTimeCode(seed, host: normalized, username: username)
      }
      try delete(host: original.host, username: original.username)
    }
  }
}

/// Thread-safe in-memory store (tests, snapshots, previews).
public final class InMemoryPasswordStore: PasswordStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: (credential: SavedCredential, password: String)] = [:]
  private var codes: [String: OneTimeCodeSeed] = [:]

  public init(_ seed: [(SavedCredential, String)] = []) {
    for (credential, password) in seed { items[credential.id] = (credential, password) }
  }

  public func credentials() throws -> [SavedCredential] {
    lock.withLock { items.values.map(\.credential) }.sorted { ($0.host, $0.username) < ($1.host, $1.username) }
  }

  public func password(host: String, username: String) throws -> String? {
    lock.withLock { items[SavedCredential(host: host, username: username).id]?.password }
  }

  public func save(host: String, username: String, password: String, label: String) throws {
    try save(host: host, username: username, password: password, label: label, overPlainHTTP: false)
  }

  public func save(host: String, username: String, password: String, label: String, overPlainHTTP: Bool) throws {
    let credential = SavedCredential(host: host, username: username, label: label, overPlainHTTP: overPlainHTTP)
    lock.withLock { items[credential.id] = (credential, password) }
  }

  public func delete(host: String, username: String) throws {
    let id = SavedCredential(host: host, username: username).id
    lock.withLock {
      items.removeValue(forKey: id)
      codes.removeValue(forKey: id)
    }
  }

  public func oneTimeCode(host: String, username: String) throws -> OneTimeCodeSeed? {
    lock.withLock { codes[SavedCredential(host: host, username: username).id] }
  }

  public func saveOneTimeCode(_ seed: OneTimeCodeSeed?, host: String, username: String) throws {
    let id = SavedCredential(host: host, username: username).id
    lock.withLock { codes[id] = seed }
  }

  public func loginsWithOneTimeCodes() throws -> Set<String> {
    lock.withLock { Set(codes.keys) }
  }
}
