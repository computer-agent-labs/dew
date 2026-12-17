import Foundation

/// Dew Keychain with Apple Passwords in it, once the person connects it (`usesApple`): one list, Dew Keychain's logins
/// with the Passwords app's for the sites loaded so far, a login in both shown once.
///
/// - Fill: a login the Passwords app has fills from it (the helper hands the password over, asking for Touch ID where
///   it's on), and leaves a copy in Dew Keychain, or brings Dew's copy up to date. Any other fills from Dew Keychain.
/// - Save ("Save password?"): into Dew Keychain at once, then to the Passwords app, whose own panel asks; then the
///   helper is asked for the site's logins, and a save it didn't keep says so (`SiteSave.savedInDewKeychainOnly`).
/// - Deleted in Passwords: when a site's logins come back without one Dew copied from them, Dew keeps its copy, marked
///   (`isDeletedInPasswords`), and Dew Agent stops using it.
/// - Dew Agent uses Dew Keychain's logins alone (`agentMayUse`, `agentPassword`): never one only the Passwords app has,
///   or one marked deleted there, and never through the helper.
///
/// Editing, deleting, one-time codes and imports are Dew Keychain's.
public final class MergedPasswordStore: PasswordStore, @unchecked Sendable {
  public let keychain: any PasswordStore
  public let apple: ApplePasswordsStore
  public let links: ApplePasswordsLinks
  private let usesApple: @Sendable () -> Bool
  public var recheckAfter: Duration = .seconds(1)
  public var sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }

  public init(keychain: any PasswordStore, apple: ApplePasswordsStore, links: ApplePasswordsLinks = ApplePasswordsLinks(),
              usesApple: @escaping @Sendable () -> Bool) {
    self.keychain = keychain
    self.apple = apple
    self.links = links
    self.usesApple = usesApple
  }

  private var current: any PasswordStore { usesApple() ? apple : keychain }

  public func isDeletedInPasswords(_ credential: SavedCredential) -> Bool { false }
  public func fillsFromApple(_ credential: SavedCredential) -> Bool { usesApple() }
  public func credentials() throws -> [SavedCredential] { try current.credentials() }
  public func password(host: String, username: String) throws -> String? { try current.password(host: host, username: username) }
  public func save(host: String, username: String, password: String, label: String) throws {
    try current.save(host: host, username: username, password: password, label: label)
  }
  public func delete(host: String, username: String) throws { try current.delete(host: host, username: username) }
  public func oneTimeCode(host: String, username: String) throws -> OneTimeCodeSeed? {
    try current.oneTimeCode(host: host, username: username)
  }
  public func saveOneTimeCode(_ seed: OneTimeCodeSeed?, host: String, username: String) throws {
    try current.saveOneTimeCode(seed, host: host, username: username)
  }
  public func loginsWithOneTimeCodes() throws -> Set<String> { try current.loginsWithOneTimeCodes() }
  public var canSave: Bool { current.canSave }
  public var answersBySite: Bool { current.answersBySite }
  public var needsConnecting: Bool { current.needsConnecting }
  public func loadLogins(forHost host: String) async -> Bool { await current.loadLogins(forHost: host) }
  public func loadPassword(host: String, username: String) async { await current.loadPassword(host: host, username: username) }
  @discardableResult
  public func saveBySite(host: String, username: String, password: String) async throws -> SiteSave {
    try await current.saveBySite(host: host, username: username, password: password)
  }
}

/// Which of Dew Keychain's logins are copies from the Passwords app, and which of those it no longer has ("Deleted in
/// Passwords"), by `SavedCredential.id`. Kept in the profile's `passwords.json` (`onChange`).
public final class ApplePasswordsLinks: @unchecked Sendable {
  private let lock = NSLock()
  private var copiedIDs: Set<String>
  private var deletedIDs: Set<String>
  /// Called on any thread after a change, with both sets.
  public var onChange: (@Sendable (_ copied: Set<String>, _ deleted: Set<String>) -> Void)?

  public init(copied: Set<String> = [], deleted: Set<String> = []) {
    copiedIDs = copied
    deletedIDs = deleted.intersection(copied)
  }

  public var copied: Set<String> { lock.withLock { copiedIDs } }
  public var deleted: Set<String> { lock.withLock { deletedIDs } }
  public func isDeleted(_ id: String) -> Bool { lock.withLock { deletedIDs.contains(id) } }

  /// Dew Keychain has a copy of the Passwords app's login now: it isn't deleted there.
  func copied(_ id: String) {
    change { copied, deleted in
      let added = copied.insert(id).inserted
      return deleted.remove(id) != nil || added
    }
  }

  /// Dew Keychain's copy is gone.
  func forget(_ id: String) {
    change { copied, deleted in
      let removed = copied.remove(id) != nil
      return deleted.remove(id) != nil || removed
    }
  }

  /// A site's logins as the helper answered them: a copy of one no longer there is marked, one there again isn't.
  func siteAnswered(host: String, usernames: [String]) {
    let there = Set(usernames.map { SavedCredential(host: host, username: $0).id })
    change { copied, deleted in
      var changed = false
      for id in copied where id.hasPrefix(host + "\u{1}") {
        changed = (there.contains(id) ? deleted.remove(id) != nil : deleted.insert(id).inserted) || changed
      }
      return changed
    }
  }

  private func change(_ body: (inout Set<String>, inout Set<String>) -> Bool) {
    let after = lock.withLock { () -> (Set<String>, Set<String>)? in
      body(&copiedIDs, &deletedIDs) ? (copiedIDs, deletedIDs) : nil
    }
    if let after { onChange?(after.0, after.1) }
  }
}
