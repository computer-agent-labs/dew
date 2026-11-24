import Foundation

/// A Web Store extension of the account, as live sync carries it (`webext` records, `LiveExtensions.swift`): its name,
/// and where it's on and pinned. Kept per Mac in
/// `ExtensionSettings.account` for every extension of the account, installed here or not: an installed one's state
/// follows its lists (`ExtensionsModel.save`), and one not installed here yet keeps the account's until it lands.
public struct SyncedExtension: Codable, Equatable, Sendable {
  /// Main's scope (`ExtensionScope`): on everywhere, on in some workspaces, or off.
  public enum On: String, Codable, Sendable { case everywhere, workspaces, off }

  public var name: String
  public var on: On
  /// Pinned while it's on everywhere (`ExtensionSettings.globalPinnedIDs`).
  public var pinned: Bool
  /// While it's on in some workspaces: each workspace's id (`UUID.uuidString`) → pinned there.
  public var workspaces: [String: Bool]
  /// This Mac's only, never synced: the store had no extension by this id, so it isn't tried again until the account's
  /// record of it changes.
  public var notOnStore: Bool

  public init(name: String, on: On = .everywhere, pinned: Bool = false, workspaces: [String: Bool] = [:], notOnStore: Bool = false) {
    self.name = name
    self.on = on
    self.pinned = pinned
    self.workspaces = workspaces
    self.notOnStore = notOnStore
  }

  private enum CodingKeys: String, CodingKey { case name, on, pinned, workspaces, notOnStore }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    on = try c.decodeIfPresent(On.self, forKey: .on) ?? .everywhere
    pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    workspaces = try c.decodeIfPresent([String: Bool].self, forKey: .workspaces) ?? [:]
    notOnStore = try c.decodeIfPresent(Bool.self, forKey: .notOnStore) ?? false
  }

  /// Where it's on and pinned, without the name and this Mac's own flag.
  public var placement: SyncedExtension {
    SyncedExtension(name: "", on: on, pinned: pinned, workspaces: workspaces)
  }
}
