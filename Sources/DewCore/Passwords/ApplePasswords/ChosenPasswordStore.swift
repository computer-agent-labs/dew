import Foundation

/// The store Dew fills and saves from: Dew Keychain, or Apple Passwords while it's the person's choice. The choice is
/// read on each call, so switching needs no new controller.
public final class ChosenPasswordStore: PasswordStore, @unchecked Sendable {
  public let keychain: any PasswordStore
  public let apple: ApplePasswordsStore
  private let usesApple: @Sendable () -> Bool

  public init(keychain: any PasswordStore, apple: ApplePasswordsStore, usesApple: @escaping @Sendable () -> Bool) {
    self.keychain = keychain
    self.apple = apple
    self.usesApple = usesApple
  }

  private var current: any PasswordStore { usesApple() ? apple : keychain }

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
  public func saveBySite(host: String, username: String, password: String) async throws {
    try await current.saveBySite(host: host, username: username, password: password)
  }
}
