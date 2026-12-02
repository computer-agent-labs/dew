import CryptoKit
import Foundation

/// The seal on auto mode's "on" (`DewAgentSettings.autoMode`): a random token kept in the Keychain (or, for automated runs,
/// a file in the data root, as the session token is) while auto mode is on, and gone once it's off. Defaults keep a
/// digest of it beside "on". Another program can write the setting with `defaults write`, not the token, so an "on" it
/// writes reads as off until the person confirms it; and a digest it copied while auto mode was on is worthless once
/// the person turns it off (the token is deleted) or on again (a new token): it can't be replayed.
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
  public func turnOn() -> String? {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
    let token = Data(bytes).base64EncodedString()
    guard (try? store.save(token)) != nil else { return nil }
    return digest(token)
  }

  /// Turning off: the token goes, so no copy of the seal holds again.
  public func turnOff() { store.delete() }

  /// Whether `stored` is the seal of the token in the Keychain now.
  public func holds(_ stored: String?) -> Bool {
    guard let stored, let token = store.load() else { return false }
    let expected = Data(digest(token).utf8)
    let given = Data(stored.utf8)
    // Same length, every byte compared.
    guard expected.count == given.count else { return false }
    return zip(expected, given).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
  }
}
