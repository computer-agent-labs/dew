import Foundation
import Observation

/// Preferences owned by the command/keyboard/search subsystem. Persisted as one JSON file (in the user data
/// directory, so `--user-data-dir` isolates test runs). Missing keys decode to the defaults.
public struct CommandSettings: Codable, Equatable, Sendable {
  public var shortcutMappingMode: ShortcutMappingMode = .modern
  public var enableSingleKeyShortcuts = true
  public var mergeEnterAndExitFocusMode = true
  public var shortcutPreference: ShortcutModePreference = .preferWebsiteInFocusMode
  /// "When shortcuts clash" was picked by hand (Preferences, `dew settings`). Until it is, switching the shortcut style
  /// moves it to that style's default (`defaultShortcutPreference(for:)`); after that, it stays the person's pick.
  public var shortcutPreferenceSetByHand = false
  public var overrideModifier: OverrideModifier = .function
  /// Old name kept: `true` = quit protection OFF.
  public var blockAccidentalQuitProtection = false
  public var preferredSearchEngine: SearchEngine = .google
  /// "Blur Background behind the Lazy Search" (feature flag, default off).
  public var allowBlurBehindModals = false
  /// Cheat sheet "Expert Mode".
  public var expertMode = false
  /// Remaps keyed by persisted command id. A file or another Mac may still key one by
  /// an id the command had before (`CommandID.aliases`): read under its id now (`currentIDs`).
  public var remappedCommands: [String: [Shortcut]] = [:]
  /// Day (yyyy-MM-dd) the "Shortcuts disabled" toast was last shown (at most once per day).
  public var shortcutsDisabledToastDay: String?
  /// "<Site> is using ⌘K": the day (yyyy-MM-dd) and the site + shortcut pairs it was shown for that day (at most once a
  /// day each), as hashes, so no address is kept.
  public var pageKeptShortcutToastDay: String?
  public var pageKeptShortcutToastKeys: [String] = []
  /// Preferences › Shortcuts "Search from anywhere": its system-wide hot key (⌥⌘N by default) is registered.
  public var searchFromAnyApp = true
  /// Still what this profile started with: nothing was changed by hand here, and nothing came from the account's other
  /// Macs. Live sync sends none of it (a new profile's defaults never replace the keyboard the person set up on another
  /// Mac), and the account's values replace it when they arrive. Any change to what syncs (`accountSettings`) clears it.
  public var untouched = true
  /// Lazy Search's own Site Search keywords: keyword → search address with `[searchTerms]` or `%s` ("yt" then Tab).
  public var siteSearchShortcuts: [String: String] = [:]
  /// Dew's own Site Search keywords (`SiteSearch.builtIn`) turned off in Settings › General › Site Search: each does
  /// nothing in Lazy Search until it's turned on again. A keyword that isn't a built-in one is kept and ignored.
  public var siteSearchOff: Set<String> = []
  /// The commands (New Window, New Workspace) whose keys this Mac saved since ⌥⌘N became Search from anywhere's inside
  /// Dew and ⌘N New Window's in Modern: read as saved. Otherwise a saved New Window ⌥⌘N is Modern's earlier default
  /// and reads as ⌘N, and a saved New Workspace ⌘N is Modern's earlier alias and reads as gone
  /// (`ShortcutStore.rebuild`). Lazy Search's too: one saved before reads with ⌘J, the quick search's key, added. Not in
  /// `accountSettings`: it goes with each command's keys, on its remap record (`saved`, `LiveSyncRecords.remapRecord`),
  /// so keys saved on one Mac read the same on the others.
  public var keysSavedSinceAnywhere: Set<String> = []

  public init() {}

  /// What goes with the account (live sync): everything but this Mac's own, which
  /// `accountSettings` puts back to the defaults: the override key (it depends on the keyboard plugged in), the day of
  /// the "Shortcuts disabled" toast and the day and site + shortcut pairs of "<Site> is using ⌘K" (notices about keys
  /// pressed here). Keyboard layouts aren't kept here; tips seen are `Tips`', synced on their own.
  public var accountSettings: CommandSettings {
    var out = self
    let d = CommandSettings()
    out.overrideModifier = d.overrideModifier
    out.shortcutsDisabledToastDay = d.shortcutsDisabledToastDay
    out.pageKeptShortcutToastDay = d.pageKeptShortcutToastDay
    out.pageKeptShortcutToastKeys = d.pageKeptShortcutToastKeys
    out.untouched = d.untouched
    out.keysSavedSinceAnywhere = d.keysSavedSinceAnywhere
    return out
  }

  /// `remaps` keyed by each command's id now (`CommandID.aliases`); a remap saved under the id now wins over one under an
  /// id the command had before.
  public static func currentIDs(_ remaps: [String: [Shortcut]]) -> [String: [Shortcut]] {
    var out = remaps.filter { CommandID($0.key).rawValue == $0.key }
    for (id, shortcuts) in remaps where out[CommandID(id).rawValue] == nil { out[CommandID(id).rawValue] = shortcuts }
    return out
  }

  /// The same settings for the account (this Mac's own aside).
  public func sameForAccount(as other: CommandSettings) -> Bool { accountSettings == other.accountSettings }

  /// Whether typing in a page's field is shown: the accent ring on the page's card and the top bar's "Currently typing"
  /// icon. There it tells single keys type rather than run shortcuts. Not in Classic with single-key shortcuts off:
  /// its shortcuts are then ⌘ ones, as in other browsers, plus ⌥ combos. The focus tracking itself
  /// still routes keys in every mode.
  public var showsTypingIndicator: Bool { shortcutMappingMode == .modern || enableSingleKeyShortcuts }

  /// The "When shortcuts clash" choice that goes with a shortcut style: Modern's single keys come
  /// before the page outside Focus mode; Classic routes keys as Chrome does ("Always the website").
  public static func defaultShortcutPreference(for mode: ShortcutMappingMode) -> ShortcutModePreference {
    mode == .modern ? .preferWebsiteInFocusMode : .preferWebsite
  }

  /// The style switched to `mode` with what goes with it (`CommandEnvironment.setMappingMode`): Modern forces single-key
  /// shortcuts on; switching to Classic turns them off; switching moves "When shortcuts clash" to the style's default
  /// unless it was picked by hand.
  public mutating func switchMappingMode(to mode: ShortcutMappingMode) {
    let switched = shortcutMappingMode != mode
    shortcutMappingMode = mode
    if mode == .modern {
      enableSingleKeyShortcuts = true
    } else if switched {
      enableSingleKeyShortcuts = false
    }
    if switched, !shortcutPreferenceSetByHand {
      shortcutPreference = Self.defaultShortcutPreference(for: mode)
    }
  }

  enum CodingKeys: String, CodingKey {
    case shortcutMappingMode, enableSingleKeyShortcuts, mergeEnterAndExitFocusMode, shortcutPreference, shortcutPreferenceSetByHand
    case overrideModifier
    case blockAccidentalQuitProtection, preferredSearchEngine, allowBlurBehindModals, expertMode
    case remappedCommands, shortcutsDisabledToastDay, searchFromAnyApp, untouched, siteSearchShortcuts, siteSearchOff
    case pageKeptShortcutToastDay, pageKeptShortcutToastKeys, keysSavedSinceAnywhere
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = CommandSettings()
    shortcutMappingMode = (try? c.decodeIfPresent(ShortcutMappingMode.self, forKey: .shortcutMappingMode)) ?? d.shortcutMappingMode
    enableSingleKeyShortcuts = (try? c.decodeIfPresent(Bool.self, forKey: .enableSingleKeyShortcuts)) ?? d.enableSingleKeyShortcuts
    mergeEnterAndExitFocusMode = (try? c.decodeIfPresent(Bool.self, forKey: .mergeEnterAndExitFocusMode)) ?? d.mergeEnterAndExitFocusMode
    shortcutPreference = (try? c.decodeIfPresent(ShortcutModePreference.self, forKey: .shortcutPreference)) ?? d.shortcutPreference
    // Saved before the flag existed: the clash choice is only ever saved once something changed, so one other than
    // the old default ("Dew (not in Focus)") was picked by hand.
    shortcutPreferenceSetByHand = (try? c.decodeIfPresent(Bool.self, forKey: .shortcutPreferenceSetByHand))
      ?? (shortcutPreference != d.shortcutPreference)
    overrideModifier = (try? c.decodeIfPresent(OverrideModifier.self, forKey: .overrideModifier)) ?? d.overrideModifier
    blockAccidentalQuitProtection = (try? c.decodeIfPresent(Bool.self, forKey: .blockAccidentalQuitProtection)) ?? d.blockAccidentalQuitProtection
    preferredSearchEngine = (try? c.decodeIfPresent(SearchEngine.self, forKey: .preferredSearchEngine)) ?? d.preferredSearchEngine
    allowBlurBehindModals = (try? c.decodeIfPresent(Bool.self, forKey: .allowBlurBehindModals)) ?? d.allowBlurBehindModals
    expertMode = (try? c.decodeIfPresent(Bool.self, forKey: .expertMode)) ?? d.expertMode
    remappedCommands = Self.currentIDs((try? c.decodeIfPresent([String: [Shortcut]].self, forKey: .remappedCommands)) ?? d.remappedCommands)
    shortcutsDisabledToastDay = try? c.decodeIfPresent(String.self, forKey: .shortcutsDisabledToastDay)
    pageKeptShortcutToastDay = try? c.decodeIfPresent(String.self, forKey: .pageKeptShortcutToastDay)
    pageKeptShortcutToastKeys = (try? c.decodeIfPresent([String].self, forKey: .pageKeptShortcutToastKeys)) ?? []
    searchFromAnyApp = (try? c.decodeIfPresent(Bool.self, forKey: .searchFromAnyApp)) ?? d.searchFromAnyApp
    // Saved before the mark existed: the file is written once anything changes (the "Shortcuts disabled" toast's day
    // included), so it's untouched while what syncs is still a new profile's.
    untouched = (try? c.decodeIfPresent(Bool.self, forKey: .untouched)) ?? sameForAccount(as: d)
    siteSearchShortcuts = (try? c.decodeIfPresent([String: String].self, forKey: .siteSearchShortcuts)) ?? d.siteSearchShortcuts
    siteSearchOff = (try? c.decodeIfPresent(Set<String>.self, forKey: .siteSearchOff)) ?? d.siteSearchOff
    keysSavedSinceAnywhere = (try? c.decodeIfPresent(Set<String>.self, forKey: .keysSavedSinceAnywhere)) ?? []
  }
}

/// Where `CommandSettings` are loaded from / saved to.
public protocol CommandSettingsPersistence: AnyObject, Sendable {
  func load() -> CommandSettings?
  func save(_ settings: CommandSettings)
}

/// JSON file persistence (atomic writes).
public final class JSONFileSettingsPersistence: CommandSettingsPersistence, @unchecked Sendable {
  public let url: URL
  private let lock = NSLock()
  public init(url: URL) { self.url = url }

  public func load() -> CommandSettings? {
    lock.lock(); defer { lock.unlock() }
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(CommandSettings.self, from: data)
  }

  public func save(_ settings: CommandSettings) {
    lock.lock(); defer { lock.unlock() }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(settings) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url, options: .atomic)
  }
}

/// In-memory persistence (tests, previews).
public final class InMemorySettingsPersistence: CommandSettingsPersistence, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: CommandSettings?
  public private(set) var saveCount = 0
  public init(_ settings: CommandSettings? = nil) { stored = settings }
  public func load() -> CommandSettings? { lock.lock(); defer { lock.unlock() }; return stored }
  public func save(_ settings: CommandSettings) { lock.lock(); defer { lock.unlock() }; stored = settings; saveCount += 1 }
}

/// Observable owner of `CommandSettings`; every mutation is persisted. A change to what syncs clears `untouched`.
@MainActor
@Observable
public final class CommandSettingsStore {
  public var settings: CommandSettings {
    get { stored }
    set {
      guard newValue != stored else { return }
      let searchChanged = newValue.searchFromAnyApp != stored.searchFromAnyApp
      var next = newValue
      if next.untouched, !next.sameForAccount(as: stored) { next.untouched = false }
      stored = next
      persistence.save(next)
      if searchChanged { onSearchFromAnyAppChange?() }
    }
  }
  private var stored: CommandSettings
  @ObservationIgnored public var onSearchFromAnyAppChange: (() -> Void)?

  /// Puts settings back exactly as they were, `untouched` included (a test's cleanup): the setter would take it for a
  /// change.
  public func restore(_ settings: CommandSettings) {
    guard settings != stored else { return }
    let searchChanged = settings.searchFromAnyApp != stored.searchFromAnyApp
    stored = settings
    persistence.save(settings)
    if searchChanged { onSearchFromAnyAppChange?() }
  }
  @ObservationIgnored public let persistence: any CommandSettingsPersistence

  /// "Search from anywhere" is this copy's own (`startSearchFromAnyApp`): live sync neither sends it nor takes the
  /// account's (`LiveSyncRecords.commandRecords`, `LiveSyncApplier.applyCommands`).
  @ObservationIgnored public private(set) var searchFromAnyAppIsLocal = false

  /// A dev copy's start (`QuickSearchHotKey.isEnabled`; the switch starts off in a dev copy, for the person to turn on
  /// in Settings): "Search from anywhere" set to `on`, not counted as the person's
  /// change (`untouched` kept), and kept out of sync from now on: the account's value would turn it back on in the copy,
  /// and the copy's off would reach the account's other Macs.
  public func startSearchFromAnyApp(on: Bool) {
    searchFromAnyAppIsLocal = true
    var next = stored
    next.searchFromAnyApp = on
    restore(next)
  }

  public init(persistence: any CommandSettingsPersistence) {
    self.persistence = persistence
    self.stored = persistence.load() ?? CommandSettings()
  }
}
