import Foundation

/// A profile (request, 2026-10-23): a named set of cookies and sign-ins that workspaces are assigned to, like
/// Arc's profiles or Firefox's containers. Workspaces on the same profile share its cookies, site data, applets and the
/// sign-ins of its extensions; workspaces on another profile don't see them. History, saved passwords (Dew Keychain)
/// and the installed extensions are the same in every profile (`ProfilesPreferencesView` says so).
///
/// Personal is built in (`personalID`): the shared Chromium profile every workspace used before profiles, which can be
/// renamed and recoloured but not deleted. Every other profile is a separate persistent Chromium profile keyed by its
/// id (`.isolated(id:)`). A workspace that had Separate Profiles got a profile with the workspace's own id, so its
/// Chromium profile, logins and applets stayed the same (`BrowserLibrary.adoptProfiles`).
public struct BrowserProfile: Identifiable, Hashable, Sendable, Codable {
  /// Personal, the shared profile (a workspace's `profileID` is nil when it's on it).
  public static let personalID = UUID(uuidString: "0F1E5A57-7E25-4D9A-9C1B-5E15E5A1D00D")!
  public static let personalName = "Personal"

  public var id: UUID
  public var name: String
  public var color: ProfileColor
  public var createdAt: Date

  public init(id: UUID = UUID(), name: String, color: ProfileColor, createdAt: Date = Date()) {
    self.id = id
    self.name = name
    self.color = color
    self.createdAt = createdAt
  }

  public static func personal(createdAt: Date = Date(timeIntervalSince1970: 0)) -> BrowserProfile {
    BrowserProfile(id: personalID, name: personalName, color: .blue, createdAt: createdAt)
  }

  public var isPersonal: Bool { id == Self.personalID }

  /// The Chromium profile its workspaces' pages and its applets load in.
  public var engineProfile: ProfileKind { Self.engineProfile(for: isPersonal ? nil : id) }

  /// The Chromium profile of a workspace's `profileID` (nil: Personal, the shared one).
  public static func engineProfile(for profileID: UUID?) -> ProfileKind {
    guard let profileID, profileID != personalID else { return .shared }
    return .isolated(id: profileID.uuidString)
  }

  /// "Work" → "W": the badge's letter.
  public var initial: String {
    name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
  }

  /// A name no profile in `names` has: `base`, else "base 2", "base 3"…
  public static func uniqueName(_ base: String, avoiding names: [String]) -> String {
    let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = trimmed.isEmpty ? "Profile" : trimmed
    let taken = Set(names.map { $0.lowercased() })
    guard taken.contains(base.lowercased()) else { return base }
    var n = 2
    while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
    return "\(base) \(n)"
  }
}

/// A profile's colour.
public enum ProfileColor: String, CaseIterable, Codable, Sendable {
  case red, orange, yellow, green, teal, blue, purple, pink

  /// The colour a new profile gets: the first one no profile has yet, else the next in order.
  public static func next(after used: [ProfileColor]) -> ProfileColor {
    if let free = allCases.first(where: { !used.contains($0) }) { return free }
    return allCases[used.count % allCases.count]
  }
}
