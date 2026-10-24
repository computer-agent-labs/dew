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
///
/// A profile's `sites` always open in it (2026-10-24; Firefox's "Always open in this container"): a link to one
/// from another app, or a page opened for one from the command bar, goes to a workspace on the profile
/// (`BrowserActions.workspaceForSiteRule`). A site is in one profile at most.
public struct BrowserProfile: Identifiable, Hashable, Sendable, Codable {
  /// Personal, the shared profile (a workspace's `profileID` is nil when it's on it).
  public static let personalID = UUID(uuidString: "0F1E5A57-7E25-4D9A-9C1B-5E15E5A1D00D")!
  public static let personalName = "Personal"

  public var id: UUID
  public var name: String
  public var color: ProfileColor
  public var createdAt: Date
  /// Sites that always open in this profile (`site(from:)`: "github.com" is github.com and its subdomains), in the order
  /// they were added.
  public var sites: [String]
  /// Its place in the list (`BrowserLibrary.profiles`; Personal's is the lowest).
  public var sortKey: Double = 0

  public init(id: UUID = UUID(), name: String, color: ProfileColor, createdAt: Date = Date(), sites: [String] = []) {
    self.id = id
    self.name = name
    self.color = color
    self.createdAt = createdAt
    self.sites = sites
  }

  private enum CodingKeys: String, CodingKey { case id, name, color, createdAt, sites, sortKey }

  /// Profiles saved before they had sites have none.
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    color = try c.decode(ProfileColor.self, forKey: .color)
    createdAt = try c.decode(Date.self, forKey: .createdAt)
    sites = try c.decodeIfPresent([String].self, forKey: .sites) ?? []
    sortKey = try c.decodeIfPresent(Double.self, forKey: .sortKey) ?? 0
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

  /// A typed site as a profile keeps it: its host, lowercased, without "www." or "*.", "https://github.com/org" →
  /// "github.com". Nil for something that isn't a host with a dot (or "localhost").
  public static func site(from input: String) -> String? {
    var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("*.") { text.removeFirst(2) }
    guard var host = SiteMatching.normalizedHost(text) else { return nil }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    guard host == "localhost" || (host.contains(".") && !host.hasPrefix(".") && !host.contains("..")) else { return nil }
    return host
  }

  /// The site of `sites` a host is (or is a subdomain of): the most specific one.
  public func site(matching host: String?) -> String? {
    guard let host = host.flatMap(SiteMatching.normalizedHost) else { return nil }
    return sites.filter { host == $0 || host.hasSuffix("." + $0) }.max { $0.count < $1.count }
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
