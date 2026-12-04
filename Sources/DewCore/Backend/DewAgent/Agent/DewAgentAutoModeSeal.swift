import CryptoKit
import Foundation

/// The seal on auto mode's "on" (`DewAgentSettings.autoMode`): a random token kept in the Keychain (or, for automated runs,
/// a file in the data root, as the session token is) while auto mode is on, and gone once it's off. Defaults keep a
/// digest of it beside "on". Another program can write the setting with `defaults write`, not the token, so an "on" it
/// writes reads as off until the person confirms it; and a digest it copied while auto mode was on is worthless once
/// the person turns it off (the token is deleted) or on again (a new token): it can't be replayed.
///
/// It seals a file's contents the same way (`seal(_:)`, `holds(_:for:)`): outside agents' saved answers
/// (`AgentGrantStore`), with a token of their own.
public struct DewAgentAutoModeSeal: Sendable {
  let store: any DewTokenStore
  /// What the seal is on: auto mode's, or Dew Agent coordinating the person's agents (`DewAgentHubSettings.coordinate`),
  /// each with its own token, so one's digest never stands for the other's. Kept from before Dew Agent's
  /// rename (`LegacyNames.autoModeSeal`): a seal made then holds only with it.
  let purpose: String

  public init(store: any DewTokenStore, purpose: String = LegacyNames.autoModeSeal.purpose) { self.store = store; self.purpose = purpose }

  func digest(_ token: String) -> String {
    Data(SHA256.hash(data: Data("\(purpose)=on:\(token)".utf8))).base64EncodedString()
  }

  /// Turning on: a new token in the Keychain; what `defaults` keeps beside "on". Nil when the Keychain won't take it
  /// (then "on" reads as off next launch).
  public func turnOn() -> String? { newToken().map(digest) }

  /// A new random token, kept in the store in place of the last one; nil when the store won't take it.
  private func newToken() -> String? {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
    let token = Data(bytes).base64EncodedString()
    guard (try? store.save(token)) != nil else { return nil }
    return token
  }

  func code(_ content: Data, _ token: String) -> String {
    let mac = HMAC<SHA256>.authenticationCode(for: Data("\(purpose):".utf8) + content, using: SymmetricKey(data: Data(token.utf8)))
    return Data(mac).base64EncodedString()
  }

  /// The seal of a file's `content`, under a new token: a copy of an older file with its seal doesn't hold once Dew
  /// writes the file again. Nil when the Keychain won't take the token.
  public func seal(_ content: Data) -> String? { newToken().map { code(content, $0) } }

  /// Whether `stored` is the seal of `content` under the token in the Keychain now.
  public func holds(_ stored: String?, for content: Data) -> Bool {
    guard let stored, let token = store.load() else { return false }
    return Self.same(code(content, token), stored)
  }

  /// Whether a token is kept: with none, nothing was ever sealed (or the store can't be read).
  public var hasToken: Bool { store.load() != nil }

  /// Turning off: the token goes, so no copy of the seal holds again.
  public func turnOff() { store.delete() }

  /// Whether `stored` is the seal of the token in the Keychain now.
  public func holds(_ stored: String?) -> Bool {
    guard let stored, let token = store.load() else { return false }
    return Self.same(digest(token), stored)
  }

  /// Same length, every byte compared.
  static func same(_ expected: String, _ given: String) -> Bool {
    let expected = Data(expected.utf8)
    let given = Data(given.utf8)
    guard expected.count == given.count else { return false }
    return zip(expected, given).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
  }
}
