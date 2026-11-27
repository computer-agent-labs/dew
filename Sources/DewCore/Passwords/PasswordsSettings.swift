import Foundation

/// The password manager's own settings file (`passwords.json` in the account's data): whether passwords were imported,
/// and the logins the person keeps from Dew Agent (Settings › Passwords, "Let Dew Agent use this login").
public struct PasswordsSettings: Codable, Equatable, Sendable {
  /// Until true, suggestions offer "From Safari, Chrome…".
  public var importedPasswords = false
  /// Logins Dew Agent may never use, by `SavedCredential.id`: not listed to it, never filled for it. Every other login is
  /// "Ask": Dew Agent may sign in with it once the person allows it in the chat.
  public var dewAgentNever: Set<String> = []

  public init(importedPasswords: Bool = false, dewAgentNever: Set<String> = []) {
    self.importedPasswords = importedPasswords
    self.dewAgentNever = dewAgentNever
  }

  /// A file from before a key existed reads with that key's default (a missing key isn't a broken file).
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    importedPasswords = try container.decodeIfPresent(Bool.self, forKey: .importedPasswords) ?? false
    dewAgentNever = try container.decodeIfPresent(Set<String>.self, forKey: .dewAgentNever) ?? []
  }

  public func dewAgentMayUse(_ credential: SavedCredential) -> Bool { !dewAgentNever.contains(credential.id) }

  public mutating func setDewAgentMayUse(_ credential: SavedCredential, _ allowed: Bool) {
    if allowed { dewAgentNever.remove(credential.id) } else { dewAgentNever.insert(credential.id) }
  }

  /// A login edited to another website or username keeps its answer; a deleted one (`new` nil) takes it with it.
  public mutating func loginChanged(from original: SavedCredential, to new: SavedCredential?) {
    guard original.id != new?.id, dewAgentNever.remove(original.id) != nil, let new else { return }
    dewAgentNever.insert(new.id)
  }

  public static func load(_ url: URL) -> PasswordsSettings {
    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PasswordsSettings.self, from: $0) } ?? PasswordsSettings()
  }

  public func save(to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try? encoder.encode(self).write(to: url, options: .atomic)
  }
}
