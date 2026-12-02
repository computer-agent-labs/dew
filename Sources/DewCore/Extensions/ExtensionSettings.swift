import Foundation

/// Dew's overlay on Chrome's installed extensions (`activeExtensionIds` / `pinnedExtensionIds` + the default password
/// manager / ad blocker). Chrome's profile stays the source of truth for what is installed; this decides where each
/// extension is active and pinned.
public struct ExtensionSettings: Codable, Equatable, Sendable {
  /// "Active everywhere".
  public var globalActiveIDs: [String] = []
  /// Pinned in every workspace (used for globally active extensions).
  public var globalPinnedIDs: [String] = []
  /// "Active in <workspace>" per workspace id.
  public var workspaceActiveIDs: [String: [String]] = [:]
  /// Pinned in a workspace (used for workspace-scoped extensions).
  public var workspacePinnedIDs: [String: [String]] = [:]
  /// `"dew"` (the built-in one), `"off"` or an extension id.
  public var defaultPasswordManager: String = ExtensionDefaults.builtIn
  /// `"dew"` (the built-in one), `"off"` or an extension id.
  public var defaultAdBlocker: String = ExtensionDefaults.builtIn
  /// Extension ids seen so far: new ids that Dew didn't install itself are made active everywhere once.
  public var knownIDs: [String] = []
  /// A password manager / ad blocker picked as the default and waiting for its install, by `ExtensionDefaultKind`'s raw
  /// value: kept, so a launch tries an install that didn't finish again.
  public var pendingDefaults: [String: String] = [:]
  /// The account's Web Store extensions as this Mac knows them (live sync's `webext` records, `SyncedExtension`): each
  /// one installed here that syncs, and the other Macs' not installed here yet. A record goes with each, so an install
  /// that hasn't landed (or failed) is never taken for an uninstall; an uninstall here (or on another Mac) takes it out.
  public var account: [String: SyncedExtension] = [:]
  /// The account's extensions uninstalled here (by the person: Dew's Uninstall, dew://extensions): the only way a
  /// `webext` record is deleted. One missing from `account` otherwise (a lost or unreadable file) deletes nothing.
  /// Forgotten once the server has the delete, or when it's the account's again.
  public var removedHere: [String] = []
  /// Another Mac's uninstalls not done here yet (Chrome refused, the data closed, Dew quit): tried again at the next
  /// launch, and never taken back into the account meanwhile.
  public var pendingUninstalls: [String] = []
  /// When each pin was made, by `"<workspace id or *>/<extension id>"` (`*`: pinned everywhere): a counter, so the top
  /// bar keeps pins in the order they were made, a new one last. Pins from before it was kept have none and come first, in
  /// their lists' order. This Mac's own: not synced.
  public var pinStamps: [String: Int] = [:]
  /// Extensions the person lets agents debug (`AgentDebugExtensions`): their own menu's Let agents debug. This Mac's own,
  /// not synced (unpacked extensions aren't).
  public var agentDebugIDs: [String] = []
  /// Extensions Dew has asked about making the default password manager after they turned the browser's own password
  /// saving off (`PasswordDefaultAsk`): either answer, or their install's question when they did it as they came in.
  /// Never asked again. This Mac's own, not synced.
  public var passwordDefaultAsked: [String] = []

  public init() {}

  enum CodingKeys: String, CodingKey {
    case globalActiveIDs, globalPinnedIDs, workspaceActiveIDs, workspacePinnedIDs, defaultPasswordManager, defaultAdBlocker
    case knownIDs, pendingDefaults, account, removedHere, pendingUninstalls, pinStamps, agentDebugIDs
    case passwordDefaultAsked
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    globalActiveIDs = try c.decodeIfPresent([String].self, forKey: .globalActiveIDs) ?? []
    globalPinnedIDs = try c.decodeIfPresent([String].self, forKey: .globalPinnedIDs) ?? []
    workspaceActiveIDs = try c.decodeIfPresent([String: [String]].self, forKey: .workspaceActiveIDs) ?? [:]
    workspacePinnedIDs = try c.decodeIfPresent([String: [String]].self, forKey: .workspacePinnedIDs) ?? [:]
    defaultPasswordManager = ExtensionDefaults.normalizedBuiltIn(try c.decodeIfPresent(String.self, forKey: .defaultPasswordManager) ?? ExtensionDefaults.builtIn)
    defaultAdBlocker = ExtensionDefaults.normalizedBuiltIn(try c.decodeIfPresent(String.self, forKey: .defaultAdBlocker) ?? ExtensionDefaults.builtIn)
    knownIDs = try c.decodeIfPresent([String].self, forKey: .knownIDs) ?? []
    pendingDefaults = try c.decodeIfPresent([String: String].self, forKey: .pendingDefaults) ?? [:]
    account = (try? c.decodeIfPresent([String: SyncedExtension].self, forKey: .account)) ?? [:]
    removedHere = (try? c.decodeIfPresent([String].self, forKey: .removedHere)) ?? []
    pendingUninstalls = (try? c.decodeIfPresent([String].self, forKey: .pendingUninstalls)) ?? []
    pinStamps = (try? c.decodeIfPresent([String: Int].self, forKey: .pinStamps)) ?? [:]
    agentDebugIDs = (try? c.decodeIfPresent([String].self, forKey: .agentDebugIDs)) ?? []
    passwordDefaultAsked = (try? c.decodeIfPresent([String].self, forKey: .passwordDefaultAsked)) ?? []
  }
}

public protocol ExtensionSettingsPersistence: Sendable {
  func load() -> ExtensionSettings?
  func save(_ settings: ExtensionSettings)
}

/// `<user-data-dir>/extensions.json`.
public struct JSONFileExtensionSettingsPersistence: ExtensionSettingsPersistence {
  public let url: URL
  public init(url: URL) { self.url = url }
  public func load() -> ExtensionSettings? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(ExtensionSettings.self, from: data)
  }
  public func save(_ settings: ExtensionSettings) {
    guard let data = try? JSONEncoder().encode(settings) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url, options: .atomic)
  }
}

public final class InMemoryExtensionSettingsPersistence: ExtensionSettingsPersistence, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: ExtensionSettings?
  public init(_ settings: ExtensionSettings? = nil) { stored = settings }
  public func load() -> ExtensionSettings? { lock.lock(); defer { lock.unlock() }; return stored }
  public func save(_ settings: ExtensionSettings) { lock.lock(); stored = settings; lock.unlock() }
}

/// Which default a password manager / ad blocker pick is for.
public enum ExtensionDefaultKind: String, Sendable, Hashable, CaseIterable { case passwordManager, adBlocker }

/// Built-in defaults and well-known extensions.
public enum ExtensionDefaults {
  /// An ad blocker switch (setup's Browse in peace): what to set, and what to keep for the next time it goes on. Off
  /// keeps the blocker it replaces; on brings that one back (an extension stays the extension), Dew's own the first time.
  public static func adBlocker(on: Bool, current: String, before: String?) -> (set: String, keep: String?) {
    if on { return (before ?? builtIn, before) }
    return (off, current == off ? before : current)
  }

  /// An import's list has uBlock Origin Lite turned on in the browser it comes from.
  public static func bringsAdBlockerOn(_ extensions: [ImportedExtension]) -> Bool {
    extensions.contains { $0.id == recommendedAdBlockerID && $0.isEnabled }
  }

  /// Browse in peace starts with the ad blocker on when the setup's import brought uBlock Origin Lite turned on and it's
  /// the blocker (Dew's own while that copy downloads, then the copy): the person has it already. Otherwise it starts
  /// off, so they can turn it on and watch the ad go.
  public static func setupAdBlockerStartsOn(importBroughtIt: Bool, current: String) -> Bool {
    importBroughtIt && (current == builtIn || current == recommendedAdBlockerID)
  }

  public static let builtIn = "dew"

  /// Shaped like a Chrome Web Store id: 32 letters a to p. (An unpacked extension's id is shaped like one too: it comes
  /// from its folder's path, `ExtensionInfo.isUnpacked` tells them apart.)
  public static func isWebStoreID(_ id: String) -> Bool {
    id.utf8.count == 32 && id.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "p") }
  }
  /// What earlier builds stored for the built-in one.
  static let legacyBuiltIn = LegacyNames.builtInExtensionChoice
  public static let off = "off"
  /// uBlock Origin Lite (MV3) — the recommended ad-blocker extension (uBlock Origin is MV2, unsupported in Chromium 154).
  public static let recommendedAdBlockerID = "ddkjiahejlhfcafbddmgiahcphecmpfh"

  public struct KnownExtension: Sendable, Hashable {
    public let id: String
    public let name: String
    /// Asset image name (`Password Managers/…`), if any.
    public let assetName: String?
    /// Vendor site (favicon when the extension isn't installed yet).
    public let site: String
  }

  public static let passwordManagers: [KnownExtension] = [
    KnownExtension(id: "aeblfdkhhhdcdjpifhhbdiojplfjncoa", name: "1Password", assetName: "one-password", site: "1password.com"),
    KnownExtension(id: "fdjamakpfbbddfjaooikfcpapjohcfmg", name: "Dashlane", assetName: "dashlane", site: "dashlane.com"),
    KnownExtension(id: "hdokiejnpimakedhajhdlcegeplioahd", name: "LastPass", assetName: "last-pass", site: "lastpass.com"),
    KnownExtension(id: "bfogiafebfohielmmehodmfbbebbbpei", name: "Keeper", assetName: "keeper", site: "keepersecurity.com"),
    KnownExtension(id: "nngceckbapebfimnlniiiahkandclblb", name: "Bitwarden", assetName: "bitwarden", site: "bitwarden.com"),
    KnownExtension(id: "ghmbeldphafepmbegfdlkpapadhbakde", name: "Proton Pass", assetName: "proton-pass", site: "proton.me"),
  ]

  /// Dew's own catalogue name for extensions it knows ("Dashlane", not the store name "Dashlane — Password Manager"),
  /// the extension's own name otherwise. These are the extensions the app lists itself (password managers, ad
  /// blockers) and two more whose tiles keep their short names.
  public static let catalogueNames: [String: String] = {
    var names: [String: String] = [
      "kbfnbcaeplbcioakkpcpgfkobkghlhen": "Grammarly",
      "eimadpbcbfnmbkopoojfekhnkhdbieeh": "Dark Reader",
    ]
    for known in passwordManagers + adBlockers { names[known.id] = known.name }
    return names
  }()

  public static func displayName(id: String, installedName: String) -> String {
    catalogueNames[id] ?? installedName
  }

  public static let adBlockers: [KnownExtension] = [
    KnownExtension(id: recommendedAdBlockerID, name: "uBlock Origin Lite", assetName: "ublock-origin", site: "ublockorigin.com"),
  ]

  /// Legacy raw values (`"onePassword"`…) → extension ids.
  public static func normalizedPasswordManager(_ raw: String) -> String {
    switch raw {
    case "onePassword": return passwordManagers[0].id
    case "dashlane": return passwordManagers[1].id
    case "lastPass": return passwordManagers[2].id
    case "keeper": return passwordManagers[3].id
    case "bitwarden": return passwordManagers[4].id
    default: return raw
    }
  }

  /// The built-in choice as earlier builds stored it, read as the current one.
  public static func normalizedBuiltIn(_ raw: String) -> String { raw == legacyBuiltIn ? builtIn : raw }

  public static func isPasswordManager(_ id: String) -> Bool { passwordManagers.contains { $0.id == id } }
  public static func isAdBlocker(_ id: String) -> Bool { adBlockers.contains { $0.id == id } }
}
