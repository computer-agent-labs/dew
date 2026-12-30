import Foundation

/// A password kept beside the saved logins, so none is lost between a pick and a login: one Dew suggested, from the pick
/// until the login it belongs to is saved, or the one a suggested password replaced. Offered in the site's login lists,
/// and gone after `lifetime`. No secret in it.
public struct KeptPassword: Codable, Equatable, Sendable, Identifiable {
  public enum Kind: String, Codable, Sendable { case suggested, previous }

  public var id: UUID
  public var host: String
  /// "" when the page hadn't said.
  public var username: String
  public var date: Date
  public var kind: Kind

  public static let lifetime: TimeInterval = 30 * 24 * 3600

  public init(id: UUID = UUID(), host: String, username: String, date: Date, kind: Kind) {
    self.id = id
    self.host = host
    self.username = username
    self.date = date
    self.kind = kind
  }

  /// The login it would be: how the fill's checks and its Touch ID card name it.
  public var credential: SavedCredential { SavedCredential(host: host, username: username) }
}

/// Where kept passwords are: this Mac's Keychain (`KeychainPasswordStore`), never synced.
public protocol KeptPasswordStore: Sendable {
  /// Returns only once the password can be read back: Dew fills it into a page right after.
  func keep(_ password: String, as kept: KeptPassword) throws
  func keptPasswords() throws -> [KeptPassword]
  func password(ofKept id: UUID) throws -> String?
  func forgetKept(_ id: UUID) throws
}

extension InMemoryPasswordStore: KeptPasswordStore {
  public func keep(_ password: String, as kept: KeptPassword) throws { keptItems.withLock { $0[kept.id] = (kept, password) } }
  public func keptPasswords() throws -> [KeptPassword] { keptItems.withLock { $0.values.map(\.kept) } }
  public func password(ofKept id: UUID) throws -> String? { keptItems.withLock { $0[id]?.password } }
  public func forgetKept(_ id: UUID) throws { keptItems.withLock { $0[id] = nil } }
}
