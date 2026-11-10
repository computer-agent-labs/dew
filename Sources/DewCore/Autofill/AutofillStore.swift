import Foundation
import Security

public enum AutofillStoreError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The Keychain refused (status code).
  case keychain(OSStatus)
  /// The open data isn't any account's yet (entries are each account's own, like logins).
  case noAccount
  /// Nothing to save.
  case empty

  public var description: String {
    switch self {
    case .keychain(let status): return (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
    case .noAccount: return "Sign in to save addresses"
    case .empty: return "Fill in at least one field"
    }
  }
}

/// Storage of saved addresses. The app uses `KeychainAutofillStore`; tests, E2E runs and dev copies use
/// `InMemoryAutofillStore` (a real Keychain is never touched, as for passwords).
public protocol AutofillStore: Sendable {
  /// Every saved address, oldest first.
  func addresses() throws -> [SavedAddress]
  /// Adds the address, or replaces the one with its id.
  func saveAddress(_ address: SavedAddress) throws
  func deleteAddress(id: UUID) throws
  /// False while entries are each account's own and no account owns the open data (signed out): no "Save address?".
  var canSave: Bool { get }
}

public extension AutofillStore {
  var canSave: Bool { true }
}

/// Thread-safe in-memory store (tests, E2E, dev copies, snapshots).
public final class InMemoryAutofillStore: AutofillStore, @unchecked Sendable {
  private let lock = NSLock()
  private var storedAddresses: [SavedAddress] = []

  public init(addresses: [SavedAddress] = []) {
    storedAddresses = addresses
  }

  public func addresses() throws -> [SavedAddress] { lock.withLock { storedAddresses } }

  public func saveAddress(_ address: SavedAddress) throws {
    guard !address.isEmpty else { throw AutofillStoreError.empty }
    lock.withLock {
      if let index = storedAddresses.firstIndex(where: { $0.id == address.id }) { storedAddresses[index] = address.trimmed }
      else { storedAddresses.append(address.trimmed) }
    }
  }

  public func deleteAddress(id: UUID) throws {
    lock.withLock { storedAddresses.removeAll { $0.id == id } }
  }
}

/// Addresses in the macOS Keychain as generic passwords, one item per entry, built like `KeychainPasswordStore`'s logins:
/// - Dew's creator code ('DewB', `KeychainPasswordStore.creator`) and a type code per kind of entry ('DwAd' for
///   addresses) on every item, and in every query, so Dew never lists or reads another app's items, or its own logins.
/// - Each Dew account's entries are its own: the item's service is the account's security domain
///   (`dew-account:<id>`, the scheme logins use), and every query asks for it. Not divided by account: service
///   `dew-autofill`, and queries read every Dew entry.
/// - The entry's id is the item's account; its fields, JSON, are the item's data (encrypted), never its attributes.
///   The user's label is the comment, so Keychain Access shows "Dew address (Home)".
/// - On this Mac only: never synchronizable, and `…WhenUnlockedThisDeviceOnly` in the
///   data-protection keychain. Builds without a keychain entitlement use the login keychain, chosen up front and switched
///   to on `errSecMissingEntitlement`, as for logins.
public final class KeychainAutofillStore: AutofillStore, @unchecked Sendable {
  /// 'DwAd': an address entry.
  public static let addressType: UInt32 = 0x4477_4164
  /// Service of entries not divided by account.
  public static let unscopedService = "dew-autofill"

  private let lock = NSLock()
  private var dataProtection: Bool
  private let accessGroup: String?
  private let account: PasswordAccountScope?
  private let keychain: any KeychainItems

  public init(useDataProtectionKeychain: Bool = true, accessGroup: String? = nil, account: PasswordAccountScope? = nil,
              keychain: any KeychainItems = SystemKeychain()) {
    self.dataProtection = useDataProtectionKeychain && keychain.hasDataProtectionKeychain
    self.accessGroup = accessGroup
    self.account = account
    self.keychain = keychain
  }

  public var canSave: Bool { account.map { $0.accountID != nil } ?? true }

  // MARK: Queries (pure; unit-tested)

  /// Base query for Dew's entries of one type, optionally of one service (account) and one entry.
  public static func baseQuery(type: UInt32, service: String?, entryID: UUID? = nil, dataProtection: Bool, accessGroup: String?) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrCreator as String: NSNumber(value: KeychainPasswordStore.creator),
      kSecAttrType as String: NSNumber(value: type),
    ]
    if let service { query[kSecAttrService as String] = service }
    if let entryID { query[kSecAttrAccount as String] = entryID.uuidString }
    if dataProtection {
      query[kSecUseDataProtectionKeychain as String] = true
      if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
    }
    return query
  }

  /// Attributes of a new or replaced item (on top of `baseQuery`).
  public static func itemAttributes(data: Data, kindName: String, label: String, dataProtection: Bool) -> [String: Any] {
    var attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrLabel as String: label.isEmpty ? "Dew \(kindName)" : "Dew \(kindName) (\(label))",
      kSecAttrDescription as String: "Dew AutoFill \(kindName)",
      kSecAttrComment as String: label,
    ]
    if dataProtection { attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
    return attributes
  }

  // MARK: AutofillStore

  public func addresses() throws -> [SavedAddress] {
    try entries(type: Self.addressType).compactMap { try? JSONDecoder().decode(SavedAddress.self, from: $0.data) }
  }

  public func saveAddress(_ address: SavedAddress) throws {
    let address = address.trimmed
    guard !address.isEmpty else { throw AutofillStoreError.empty }
    try write(type: Self.addressType, id: address.id, data: try JSONEncoder().encode(address), kindName: "address", label: address.label)
  }

  public func deleteAddress(id: UUID) throws {
    try remove(type: Self.addressType, id: id)
  }

  // MARK: Items

  private enum Scope { case everyone, nobody, account(String) }

  private func scope() -> Scope {
    guard let account else { return .everyone }
    guard let id = account.accountID else { return .nobody }
    return .account(KeychainPasswordStore.securityDomain(account: id))
  }

  /// Every entry of a type (its id and data), in the order they were added.
  func entries(type: UInt32) throws -> [(id: UUID, data: Data)] {
    let scope = scope()
    let service: String?
    switch scope {
    case .nobody: return []
    case .everyone: service = nil
    case .account(let domain): service = domain
    }
    return try run { dataProtection, group -> Outcome<[(id: UUID, data: Data)]> in
      var list = Self.baseQuery(type: type, service: service, dataProtection: dataProtection, accessGroup: group)
      list[kSecMatchLimit as String] = kSecMatchLimitAll
      list[kSecReturnAttributes as String] = true
      let (status, result) = keychain.copyMatching(list)
      if status == errSecItemNotFound { return .success([]) }
      guard status == errSecSuccess else { return .failure(status) }
      let items = ((result as? [[String: Any]]) ?? []).compactMap { item -> (UUID, String, Date)? in
        guard let raw = item[kSecAttrAccount as String] as? String, let id = UUID(uuidString: raw),
              let itemService = item[kSecAttrService as String] as? String else { return nil }
        return (id, itemService, item[kSecAttrCreationDate as String] as? Date ?? .distantPast)
      }.sorted { $0.2 < $1.2 }
      var found: [(id: UUID, data: Data)] = []
      // The data one item at a time: the login keychain doesn't return data for a match-all query.
      for (id, itemService, _) in items {
        var one = Self.baseQuery(type: type, service: itemService, entryID: id, dataProtection: dataProtection, accessGroup: group)
        one[kSecMatchLimit as String] = kSecMatchLimitOne
        one[kSecReturnData as String] = true
        let (status, result) = keychain.copyMatching(one)
        if status == errSecItemNotFound { continue }
        guard status == errSecSuccess else { return .failure(status) }
        if let data = result as? Data { found.append((id, data)) }
      }
      return .success(found)
    }
  }

  func write(type: UInt32, id: UUID, data: Data, kindName: String, label: String) throws {
    let service: String
    switch scope() {
    case .nobody: throw AutofillStoreError.noAccount
    case .everyone: service = Self.unscopedService
    case .account(let domain): service = domain
    }
    try run { dataProtection, group -> Outcome<Void> in
      let match = Self.baseQuery(type: type, service: service, entryID: id, dataProtection: dataProtection, accessGroup: group)
      var changes = Self.itemAttributes(data: data, kindName: kindName, label: label, dataProtection: dataProtection)
      changes.removeValue(forKey: kSecAttrAccessible as String)
      let updated = keychain.update(match, changes)
      if updated == errSecSuccess { return .success(()) }
      guard updated == errSecItemNotFound else { return .failure(updated) }
      var add = match
      add.merge(Self.itemAttributes(data: data, kindName: kindName, label: label, dataProtection: dataProtection)) { _, new in new }
      let added = keychain.add(add)
      return added == errSecSuccess ? .success(()) : .failure(added)
    }
  }

  func remove(type: UInt32, id: UUID) throws {
    let service: String?
    switch scope() {
    case .nobody: return
    case .everyone: service = nil
    case .account(let domain): service = domain
    }
    try run { dataProtection, group -> Outcome<Void> in
      let status = keychain.delete(Self.baseQuery(type: type, service: service, entryID: id, dataProtection: dataProtection, accessGroup: group))
      return status == errSecSuccess || status == errSecItemNotFound ? .success(()) : .failure(status)
    }
  }

  private enum Outcome<T> { case success(T), failure(OSStatus) }

  /// As `KeychainPasswordStore.run`: the data-protection keychain until a call shows the build lacks the entitlement,
  /// then the login keychain for the session.
  private func run<T>(_ body: (_ dataProtection: Bool, _ accessGroup: String?) -> Outcome<T>) throws -> T {
    let dataProtection = lock.withLock { self.dataProtection }
    switch body(dataProtection, accessGroup) {
    case .success(let value):
      return value
    case .failure(let status) where status == errSecMissingEntitlement && dataProtection:
      lock.withLock { self.dataProtection = false }
      switch body(false, nil) {
      case .success(let value): return value
      case .failure(let status): throw AutofillStoreError.keychain(status)
      }
    case .failure(let status):
      throw AutofillStoreError.keychain(status)
    }
  }
}
