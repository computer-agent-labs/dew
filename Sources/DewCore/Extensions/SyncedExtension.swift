import Foundation

/// A Web Store extension of the account, as live sync carries it (`webext` records, `LiveExtensions.swift`): its
/// name, and its state in each profile. Kept per Mac in `ExtensionSettings.account` for every extension of the account, installed here or not:
/// an installed one's follows its states (`ExtensionsModel.save`), and one not installed here yet keeps the account's
/// until it lands.
public struct SyncedExtension: Codable, Equatable, Sendable {
  /// How builds from before profiles read where it's on (`webext`'s `on`): everywhere, some workspaces, off, or
  /// `profiles` (mixed: on in some profiles, which only profile-aware builds follow).
  public enum On: String, Codable, Sendable { case everywhere, workspaces, off, profiles }

  public var name: String
  /// Its state in each profile, by the profile's id (`UUID.uuidString`): the source of truth. A profile missing has none
  /// from the account (another Mac's, a new one): this Mac's stays.
  public var profiles: [String: ExtensionProfileState]
  /// Builds from before profiles: `on`, `pinned` (while it's on everywhere) and the workspaces it was on in (id → pinned
  /// there). Written from `profiles` for them (`summarized`), and read from their records (and from an `extensions.json`
  /// of theirs) as `profiles` (`ExtensionsModel.profileStates(of:)`).
  public var on: On
  public var pinned: Bool
  public var workspaces: [String: Bool]
  /// This Mac's only, never synced: its install can't succeed here (the store has no extension by this id, or Chrome
  /// refused it), so it isn't tried again until the account's record of it changes.
  public var wontInstall: Bool

  public init(name: String, profiles: [String: ExtensionProfileState] = [:], on: On = .everywhere, pinned: Bool = false,
              workspaces: [String: Bool] = [:], wontInstall: Bool = false) {
    self.name = name
    self.profiles = profiles
    self.on = on
    self.pinned = pinned
    self.workspaces = workspaces
    self.wontInstall = wontInstall
  }

  private enum CodingKeys: String, CodingKey { case name, profiles, on, pinned, workspaces, wontInstall }

  /// Tolerant: a value this build doesn't know (a newer one's `on` or state, after a downgrade) reads as on everywhere
  /// (a state as none) rather than failing the whole of `extensions.json`.
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
    let raw = (try? c.decodeIfPresent([String: String].self, forKey: .profiles)) ?? [:]
    profiles = raw.compactMapValues(ExtensionProfileState.init(rawValue:))
    on = ((try? c.decodeIfPresent(String.self, forKey: .on)) ?? nil).flatMap(On.init(rawValue:)) ?? .everywhere
    pinned = (try? c.decodeIfPresent(Bool.self, forKey: .pinned)) ?? false
    workspaces = (try? c.decodeIfPresent([String: Bool].self, forKey: .workspaces)) ?? [:]
    wontInstall = (try? c.decodeIfPresent(Bool.self, forKey: .wontInstall)) ?? false
  }

  /// Where it's on and pinned, without the name and this Mac's own flag.
  public var placement: SyncedExtension {
    SyncedExtension(name: "", profiles: profiles, on: on, pinned: pinned, workspaces: workspaces)
  }

  /// Its states, with `on` and `pinned` as builds from before profiles read them: everywhere (pinned while it's pinned in
  /// every profile) when it's on in every one of `profileIDs`, off when it's off in all, else `profiles`. No workspaces.
  public static func summarized(name: String, profiles: [String: ExtensionProfileState], profileIDs: [UUID]) -> SyncedExtension {
    let states = profileIDs.map { profiles[$0.uuidString] ?? .on }
    let on: On = states.allSatisfy(\.isOn) ? .everywhere : states.allSatisfy { !$0.isOn } ? .off : .profiles
    return SyncedExtension(name: name, profiles: profiles, on: on, pinned: on == .everywhere && states.allSatisfy { $0 == .pinned })
  }

  /// A placement of a build from before profiles as states: on everywhere → on (pinned while it's pinned) in every profile;
  /// in workspaces → on in each one's profile (pinned there when it's pinned in one of them), off in the others (and in
  /// all, for workspaces this Mac doesn't have); off → off in every profile.
  public static func profileStates(on: On, pinned: Bool, workspaces: [String: Bool], profileIDs: [UUID],
                                   profileOf: (String) -> UUID?) -> [String: ExtensionProfileState] {
    var out: [String: ExtensionProfileState] = [:]
    for profile in profileIDs {
      switch on {
      case .everywhere: out[profile.uuidString] = pinned ? .pinned : .on
      case .off, .profiles, .workspaces: out[profile.uuidString] = .off
      }
    }
    guard on == .workspaces else { return out }
    for (workspace, pinnedThere) in workspaces {
      guard let profile = profileOf(workspace)?.uuidString, out[profile] != nil else { continue }
      if pinnedThere { out[profile] = .pinned } else if out[profile] == .off { out[profile] = .on }
    }
    return out
  }
}
