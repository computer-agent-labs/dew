import Foundation
import Security

/// Where the session token lives: in the Keychain, one item per profile. It is never logged.
public protocol DewTokenStore: Sendable {
  func load() -> String?
  func save(_ token: String) throws
  func delete()
}

/// Generic-password item, service `com.dewbrowser.macos.dew-account`, account = the profile's key (so profiles, and
/// private test clones of a profile, never share a session). Data-protection keychain first; builds without a keychain
/// entitlement fall back to the login keychain (as `KeychainPasswordStore` does).
public final class KeychainDewTokenStore: DewTokenStore, @unchecked Sendable {
  public static let service = "com.dewbrowser.macos.dew-account"
  let account: String
  private let lock = NSLock()
  private var dataProtection = true

  public init(profileKey: String) {
    self.account = profileKey
  }

  func query(dataProtection: Bool) -> [String: Any] {
    var q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: account,
    ]
    if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
    return q
  }

  public func load() -> String? {
    for dp in order() {
      var q = query(dataProtection: dp)
      q[kSecReturnData as String] = true
      q[kSecMatchLimit as String] = kSecMatchLimitOne
      var result: CFTypeRef?
      let status = SecItemCopyMatching(q as CFDictionary, &result)
      if status == errSecSuccess, let data = result as? Data { return String(data: data, encoding: .utf8) }
      if status == errSecMissingEntitlement { lock.withLock { dataProtection = false }; continue }
      if status != errSecItemNotFound { return nil }
    }
    return nil
  }

  public func save(_ token: String) throws {
    delete()
    var lastStatus: OSStatus = errSecSuccess
    for dp in order() {
      var q = query(dataProtection: dp)
      q[kSecValueData as String] = Data(token.utf8)
      q[kSecAttrLabel as String] = "Dew account"
      q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
      lastStatus = SecItemAdd(q as CFDictionary, nil)
      if lastStatus == errSecSuccess { return }
      if lastStatus == errSecMissingEntitlement { lock.withLock { dataProtection = false }; continue }
      break
    }
    throw DewAPIError.invalidInput("Couldn't save the Dew sign-in to the Keychain (\(lastStatus)).")
  }

  public func delete() {
    for dp in [true, false] { SecItemDelete(query(dataProtection: dp) as CFDictionary) }
  }

  private func order() -> [Bool] { lock.withLock { dataProtection } ? [true, false] : [false] }
}

/// A file in the profile directory (mode 0600): automated runs (E2E, UI scenarios) never touch the real Keychain, and a
/// relaunch test still finds its session.
public final class FileDewTokenStore: DewTokenStore, @unchecked Sendable {
  let url: URL
  public init(url: URL) { self.url = url }

  public func load() -> String? {
    guard let data = try? Data(contentsOf: url), let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
    return s
  }

  public func save(_ token: String) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(token.utf8).write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  public func delete() { try? FileManager.default.removeItem(at: url) }
}

/// In memory (unit tests).
public final class MemoryDewTokenStore: DewTokenStore, @unchecked Sendable {
  private let lock = NSLock()
  private var token: String?
  public init(token: String? = nil) { self.token = token }
  public func load() -> String? { lock.withLock { token } }
  public func save(_ token: String) throws { lock.withLock { self.token = token } }
  public func delete() { lock.withLock { token = nil } }
}
