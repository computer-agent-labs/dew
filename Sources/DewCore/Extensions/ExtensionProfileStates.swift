import Foundation

/// Where an extension is on, per profile. Installing is app-wide (the shared Chromium profile holds
/// every extension); each Dew profile has it on, off, or on and pinned to its workspaces' title rows.
public enum ExtensionProfileState: String, Codable, Sendable, Equatable {
  case on, off, pinned

  public var isOn: Bool { self != .off }
}

/// Each extension's state per profile (`BrowserLibrary.extensionStates`): what the person chose, as this Mac knows it.
///
/// - An extension with no state for a profile is on there (one installed outside Dew's prompt, or a profile another Mac
///   made before it knew the extension). A profile made on this Mac starts with Personal's states
///   (`BrowserLibrary.addProfile(_:copyingExtensionStates:)`), so a later change in Personal doesn't reach it.
/// - States stay after an uninstall: an extension installed again outside the prompt comes back as it was (the
///   prompt's answer, or the account's record, replaces them).
/// - Ids that aren't installed here (another Mac's) are kept.
///
/// Live sync carries them in each Web Store extension's `webext` record, a field per profile (`LiveExtensions.swift`,
/// `ExtensionsModel.syncedExtensions`), with installs and uninstalls. Unpacked extensions and known ad blockers stay on
/// their Mac (`ExtensionsModel.syncs`): an unpacked one's id comes from its folder's path, and the ad blocker is each
/// Mac's own choice.
public struct ExtensionProfileStates: Codable, Equatable, Sendable {
  /// Extension id → profile id (`UUID.uuidString`) → state.
  public var byExtension: [String: [String: ExtensionProfileState]] = [:]

  public init(_ byExtension: [String: [String: ExtensionProfileState]] = [:]) {
    self.byExtension = byExtension
  }

  private enum CodingKeys: String, CodingKey { case byExtension }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    byExtension = try c.decodeIfPresent([String: [String: ExtensionProfileState]].self, forKey: .byExtension) ?? [:]
  }

  public subscript(id: String, profile: UUID) -> ExtensionProfileState? {
    get { byExtension[id]?[profile.uuidString] }
    set {
      byExtension[id, default: [:]][profile.uuidString] = newValue
      if byExtension[id]?.isEmpty == true { byExtension[id] = nil }
    }
  }

  /// The state shown: the saved one, or on.
  public func state(_ id: String, in profile: UUID) -> ExtensionProfileState { self[id, profile] ?? .on }

  /// A new profile's states: a copy of `source`'s.
  public mutating func copy(from source: UUID, to profile: UUID) {
    for id in byExtension.keys {
      if let state = byExtension[id]?[source.uuidString] { byExtension[id]?[profile.uuidString] = state }
    }
  }

  /// A deleted profile's states go.
  public mutating func removeProfile(_ profile: UUID) {
    for id in Array(byExtension.keys) {
      byExtension[id]?[profile.uuidString] = nil
      if byExtension[id]?.isEmpty == true { byExtension[id] = nil }
    }
  }
}

extension BrowserLibrary: ExtensionProfilesHost {
  public var extensionProfileIDs: [UUID] { profiles.map(\.id) }

  public var extensionDeletedProfileIDs: Set<UUID> { deletedProfileIDs }

  /// Open and archived workspaces; an incognito one is on its profile too (its pages run that profile's extensions).
  public func extensionProfileID(ofWorkspace id: UUID) -> UUID? {
    workspace(withID: id).map { profile(of: $0).id }
  }
}
