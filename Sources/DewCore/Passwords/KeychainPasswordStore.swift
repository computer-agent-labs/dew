import Foundation
import Security

/// Website logins in the macOS Keychain as internet passwords: server = host, account = username,
/// protocol https, authentication type HTML form, label "host (label or username)", description "Web form password",
/// the user label in the comment, and a creator code marking Dew items — queries are always scoped to that
/// marker, so Dew never lists or reads other apps' passwords.
///
/// Items go to the data-protection keychain in the app's own access group (iCloud-synchronizable: Dew passes
/// `synchronizable` true). Builds without a keychain entitlement (ad-hoc signed development
/// builds) get `errSecMissingEntitlement`; the store then falls back to the login keychain for the session.
/// SigmaOS's items live in SigmaOS's own access group and can't be read: users bring them over with the Passwords
/// app's CSV export (`PasswordCSV`).
public final class KeychainPasswordStore: PasswordStore, @unchecked Sendable {
  /// 'DewB'.
  public static let creator: UInt32 = 0x4465_7742
  public static let itemDescription = "Web form password"

  public struct Configuration: Sendable {
    public var useDataProtectionKeychain: Bool
    /// Explicit access group (`$(AppIdentifierPrefix)…`); nil = the app's default group.
    public var accessGroup: String?
    /// Whether new items sync through iCloud Keychain (data-protection keychain only).
    public var synchronizable: @Sendable () -> Bool

    public init(useDataProtectionKeychain: Bool = true, accessGroup: String? = nil, synchronizable: @escaping @Sendable () -> Bool = { false }) {
      self.useDataProtectionKeychain = useDataProtectionKeychain
      self.accessGroup = accessGroup
      self.synchronizable = synchronizable
    }
  }

  private let lock = NSLock()
  private var configuration: Configuration
  private var dataProtection: Bool

  public init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
    self.dataProtection = configuration.useDataProtectionKeychain
  }

  // MARK: Queries (pure; unit-tested)

  /// Base query for Dew internet passwords, optionally for one host / account.
  public static func baseQuery(host: String? = nil, username: String? = nil, dataProtection: Bool, accessGroup: String?) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassInternetPassword,
      kSecAttrProtocol as String: kSecAttrProtocolHTTPS,
      kSecAttrAuthenticationType as String: kSecAttrAuthenticationTypeHTMLForm,
      kSecAttrCreator as String: NSNumber(value: creator),
    ]
    if let host { query[kSecAttrServer as String] = host }
    if let username { query[kSecAttrAccount as String] = username }
    if dataProtection {
      query[kSecUseDataProtectionKeychain as String] = true
      if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
    }
    return query
  }

  /// Attributes of a new item (on top of `baseQuery(host:username:)`).
  public static func newItemAttributes(host: String, username: String, password: String, label: String, synchronizable: Bool) -> [String: Any] {
    var attributes: [String: Any] = [
      kSecValueData as String: Data(password.utf8),
      kSecAttrLabel as String: "\(host) (\(label.isEmpty ? username : label))",
      kSecAttrDescription as String: itemDescription,
      kSecAttrComment as String: label,
    ]
    if synchronizable { attributes[kSecAttrSynchronizable as String] = true }
    return attributes
  }

  // MARK: PasswordStore

  public func credentials() throws -> [SavedCredential] {
    try run { (dataProtection, group) -> Outcome<[SavedCredential]> in
      var query = Self.baseQuery(dataProtection: dataProtection, accessGroup: group)
      query[kSecMatchLimit as String] = kSecMatchLimitAll
      query[kSecReturnAttributes as String] = true
      if dataProtection { query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny }
      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound { return .success([]) }
      guard status == errSecSuccess else { return .failure(status) }
      let items = (result as? [[String: Any]]) ?? []
      return .success(items.compactMap { item in
        guard let host = item[kSecAttrServer as String] as? String, let username = item[kSecAttrAccount as String] as? String else { return nil }
        return SavedCredential(host: host, username: username, label: item[kSecAttrComment as String] as? String ?? "")
      })
    }
  }

  public func password(host: String, username: String) throws -> String? {
    try run { (dataProtection, group) -> Outcome<String?> in
      var query = Self.baseQuery(host: host, username: username, dataProtection: dataProtection, accessGroup: group)
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      query[kSecReturnData as String] = true
      if dataProtection { query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny }
      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound { return .success(nil) }
      guard status == errSecSuccess else { return .failure(status) }
      return .success((result as? Data).flatMap { String(data: $0, encoding: .utf8) })
    }
  }

  public func save(host: String, username: String, password: String, label: String) throws {
    let sync = configuration.synchronizable()
    try run { (dataProtection, group) -> Outcome<Void> in
      var match = Self.baseQuery(host: host, username: username, dataProtection: dataProtection, accessGroup: group)
      if dataProtection { match[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny }
      // Replace rather than update: the synchronizable flag can't be changed in place.
      let deleted = SecItemDelete(match as CFDictionary)
      guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return .failure(deleted) }
      var add = Self.baseQuery(host: host, username: username, dataProtection: dataProtection, accessGroup: group)
      add.merge(Self.newItemAttributes(host: host, username: username, password: password, label: label, synchronizable: sync && dataProtection)) { _, new in new }
      let status = SecItemAdd(add as CFDictionary, nil)
      return status == errSecSuccess ? .success(()) : .failure(status)
    }
  }

  public func delete(host: String, username: String) throws {
    try run { (dataProtection, group) -> Outcome<Void> in
      var query = Self.baseQuery(host: host, username: username, dataProtection: dataProtection, accessGroup: group)
      if dataProtection { query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny }
      let status = SecItemDelete(query as CFDictionary)
      return status == errSecSuccess || status == errSecItemNotFound ? .success(()) : .failure(status)
    }
  }

  // MARK: Fallback

  private enum Outcome<T> { case success(T), failure(OSStatus) }

  /// Runs against the data-protection keychain, switching to the login keychain once when the build lacks the
  /// entitlement.
  private func run<T>(_ body: (_ dataProtection: Bool, _ accessGroup: String?) -> Outcome<T>) throws -> T {
    let (dataProtection, group) = lock.withLock { (self.dataProtection, configuration.accessGroup) }
    switch body(dataProtection, group) {
    case .success(let value):
      return value
    case .failure(let status) where status == errSecMissingEntitlement && dataProtection:
      lock.withLock { self.dataProtection = false }
      switch body(false, nil) {
      case .success(let value): return value
      case .failure(let status): throw PasswordStoreError.keychain(status)
      }
    case .failure(let status):
      throw PasswordStoreError.keychain(status)
    }
  }
}
