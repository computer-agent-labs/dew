import CryptoKit
import Foundation

/// The seal on auto mode's "on" (`DewAgentSettings.autoMode`): an HMAC of it under a random key kept in the Keychain (or,
/// for automated runs, a file in the data root, as the session token is). Another program can write the setting with
/// `defaults write`, not the seal, so an unsealed "on" reads as off until the person confirms it.
public struct DewAgentAutoModeSeal: Sendable {
  let store: any DewTokenStore
  static let message = Data("dewAgentAutoMode=on".utf8)

  public init(store: any DewTokenStore) { self.store = store }

  /// The key, made the first time.
  func key() -> SymmetricKey? {
    if let saved = store.load(), let data = Data(base64Encoded: saved), data.count == 32 { return SymmetricKey(data: data) }
    let fresh = SymmetricKey(size: .bits256)
    let encoded = fresh.withUnsafeBytes { Data($0).base64EncodedString() }
    guard (try? store.save(encoded)) != nil else { return nil }
    return fresh
  }

  /// What `defaults` keeps beside "on".
  public func seal() -> String? {
    guard let key = key() else { return nil }
    return Data(HMAC<SHA256>.authenticationCode(for: Self.message, using: key)).base64EncodedString()
  }

  /// Whether `stored` is this profile's seal of "on".
  public func holds(_ stored: String?) -> Bool {
    guard let stored, let code = Data(base64Encoded: stored), let key = key() else { return false }
    return HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: Self.message, using: key)
  }
}
