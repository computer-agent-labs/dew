import Foundation
import Observation
import os

/// Where an extension installed through Dew's prompt (or an import) is on. `profiles`: on in these, off in the others; `everywhere`: on in every profile; `off`: off in every profile.
public enum ExtensionInstallTarget: Equatable, Hashable, Sendable {
  case profiles(Set<UUID>)
  case everywhere
  case off
}

/// What the extensions model reads and changes the per-profile states through: the library (`BrowserLibrary`), which
/// saves and syncs them.
@MainActor
public protocol ExtensionProfilesHost: AnyObject {
  var extensionStates: ExtensionProfileStates { get set }
  /// Every profile's id, Personal's first.
  var extensionProfileIDs: [UUID] { get }
  /// The profile a workspace is on; nil for a workspace this Mac doesn't have.
  func extensionProfileID(ofWorkspace id: UUID) -> UUID?
  /// Profiles deleted (here or on another Mac): the account's states of one go.
  var extensionDeletedProfileIDs: Set<UUID> { get }
}

/// A host with Personal only, kept in memory (tests, previews).
@MainActor
@Observable
public final class InMemoryExtensionProfilesHost: ExtensionProfilesHost {
  public var extensionStates = ExtensionProfileStates()
  public var extensionProfileIDs: [UUID] = [BrowserProfile.personalID]
  public var workspaceProfiles: [UUID: UUID] = [:]
  public var extensionDeletedProfileIDs: Set<UUID> = []
  public init() {}
  public func extensionProfileID(ofWorkspace id: UUID) -> UUID? { workspaceProfiles[id] }
}

/// Title-row cluster layout (its compact rule).
public struct ExtensionTitleRowLayout: Equatable, Sendable {
  /// ⋮ overflow menu instead of the gear.
  public var showsMenu: Bool
  /// Pinned icons shown inline (the first `inlineCount` of the pinned list, drawn right-to-left).
  public var inlineCount: Int
  /// Pinned extensions only reachable from the ⋮ menu.
  public var overflowCount: Int

  public static let gearWidth: Double = 32

  public static func make(rowWidth: Double, pinnedCount: Int) -> ExtensionTitleRowLayout {
    let isSmall = rowWidth < 220 - Double(3 - min(pinnedCount, 3)) * gearWidth
    let showsMenu = (isSmall && pinnedCount >= 1) || pinnedCount > 3
    let inline = isSmall ? 0 : min(pinnedCount, 3)
    return ExtensionTitleRowLayout(showsMenu: showsMenu, inlineCount: inline, overflowCount: pinnedCount - inline)
  }
}

/// The workspace's extensions at the trailing edge of the main page's controls (`ExtensionPillCluster`):
/// `[ghost] [pinned (newest leftmost, oldest nearest puzzle)] [puzzle]`. Every pin the row has room for is an icon
/// (`maxInline`, the row's call); the rest fold into the puzzle's list. The persistent puzzle sits at the trailing end
/// whenever extensions are installed and is no pin's place; unpinned and folded popups anchor to the puzzle so opening
/// them never shifts the bar.
public struct ExtensionPillLayout: Equatable, Sendable {
  /// Shown as icons, right to left from the trailing puzzle: the first pinned sits nearest the puzzle so pinning or
  /// folding newest-first at the outer left edge never shifts surviving pins.
  public var inline: [String]
  /// Pinned ids folded past `inline` into the puzzle's popover (in pin order).
  public var hidden: [String]
  /// Whether the trailing puzzle piece shows (true whenever any extension is installed).
  public var showPuzzle: Bool
  /// Legacy open-unpinned slot (nil while the persistent puzzle anchors unpinned popups).
  public var temporary: String?
  /// A just-installed extension's grayed icon, which the "New extension!" popover points at: leftmost, so it moves nothing.
  public var ghost: String?

  /// Slots the cluster makes room for: inline pinned icons, the trailing puzzle (when shown), temporary (if any), and ghost.
  public var places: Int { inline.count + (showPuzzle ? 1 : 0) + (temporary == nil ? 0 : 1) + (ghost == nil ? 0 : 1) }

  public init(pinned: [String], open: String?, newlyInstalled: String?, maxInline: Int = .max, hasInstalled: Bool? = nil) {
    let show = hasInstalled ?? (!pinned.isEmpty || open != nil || newlyInstalled != nil)
    showPuzzle = show
    let limit = max(0, maxInline)
    inline = Array(pinned.prefix(limit))
    hidden = Array(pinned.dropFirst(limit))
    temporary = show ? nil : open.flatMap { pinned.contains($0) ? nil : $0 }
    ghost = newlyInstalled.flatMap { pinned.contains($0) || $0 == open ? nil : $0 }
  }
}

/// Activation / pin model over the engine's installed extensions: each extension on, off or pinned per profile
/// (`ExtensionProfileStates`, kept by the host). Every workspace on a profile shows the same extensions and pins.
@MainActor
@Observable
public final class ExtensionsModel {
  @ObservationIgnored public let controller: any ExtensionsController
  @ObservationIgnored private let persistence: any ExtensionSettingsPersistence
  /// Where the per-profile states live (the library; it holds nothing of the model's, so no cycle); a Personal-only host
  /// of its own when none is given.
  @ObservationIgnored public let host: any ExtensionProfilesHost
  /// An extension uninstalled (here, or from another Mac), or gone from Chrome's list otherwise: the app forgets what it
  /// kept for it (its camera and microphone row).
  @ObservationIgnored public var onUninstalled: (String) -> Void = { _ in }
  public private(set) var installed: [ExtensionInfo] = [] { didSet { revision &+= 1 } }
  /// Goes up with every change to `installed` or `settings` (an install, an update, Chrome turning one off, a scope or
  /// pin change, a synced change): what was worked out from them before is current while it's unchanged.
  @ObservationIgnored public private(set) var revision = 0
  /// `controller.isInstalledListCurrent` as of the last `reloadInstalled()`, observable: until the engine's first listing
  /// after launch (and after a failed one) `installed` is empty, not "nothing installed", so views say nothing about it.
  public private(set) var isInstalledListCurrent = false
  /// The extensions as the engine listed them in an earlier run (`ExtensionsBarMemory`), until its first listing in this
  /// one; empty after it, and with nothing kept.
  public private(set) var remembered: [ExtensionInfo] = []
  @ObservationIgnored private let barMemory: (any ExtensionsBarMemoryStore)?
  @ObservationIgnored private var keptMemory: ExtensionsBarMemory?
  /// The icons `keptMemory` was saved with, as the engine gave them; nil until this launch saved it.
  @ObservationIgnored private var keptIcons: [String: Data]?
  /// What the top bar draws: the engine's list, or until its first listing, the one it gave last time (`remembered`), so
  /// the puzzle and the pins are where they'll stay from the first frame. Only drawn: nothing acts on a remembered one
  /// until the engine lists it (`ExtensionsSystem.togglePopup`).
  public var shown: [ExtensionInfo] { isInstalledListCurrent || remembered.isEmpty ? installed : remembered }
  public func shownInfo(_ id: String) -> ExtensionInfo? { shown.first { $0.id == id } }

  /// Names as Dew shows them (the catalog name for known extensions).
  static func withDisplayNames(_ infos: [ExtensionInfo]) -> [ExtensionInfo] {
    infos.map { info in
      var info = info
      info.name = ExtensionDefaults.displayName(id: info.id, installedName: info.name)
      return info
    }
  }

  /// Which extensions' cached toolbar action state (`setIcon`, badge, title) must be invalidated when the engine
  /// reports an installed-list change.
  public enum ActionStateResetScope: Equatable, Sendable {
    case none
    case specific(Set<String>)
    case all
  }

  /// Decides which extensions' action state may have been reset by Chrome without an `OnExtensionActionUpdated` event.
  /// When specific extensions were added, removed, toggled, or updated, only those (plus any unpacked extensions, which
  /// can reload in place alongside another change) are reset so unrelated global extensions keep their cached state.
  /// When the engine reports a change with zero `ExtensionInfo` differences (e.g. a packed extension reloaded in place
  /// via `allowExtensionInIncognito:` or `chrome.runtime.reload()`), every extension's action state resets.
  public nonisolated static func actionStateReset(previous: [ExtensionInfo], incoming: [ExtensionInfo],
                                                  isListed: Bool) -> ActionStateResetScope {
    func normalize(_ infos: [ExtensionInfo]) -> [String: ExtensionInfo] {
      Dictionary(infos.map { info in
        var copy = info
        copy.name = ExtensionDefaults.displayName(id: info.id, installedName: info.name)
        return (copy.id, copy)
      }, uniquingKeysWith: { _, last in last })
    }
    let previousByID = normalize(previous)
    let incomingByID = normalize(incoming)
    var diffIDs: Set<String> = []
    for (id, info) in incomingByID where previousByID[id] != info {
      diffIDs.insert(id)
    }
    for id in previousByID.keys where incomingByID[id] == nil {
      diffIDs.insert(id)
    }
    if diffIDs.isEmpty {
      return isListed && !incomingByID.isEmpty ? .all : .none
    }
    for (id, info) in incomingByID where info.isUnpacked {
      diffIDs.insert(id)
    }
    return .specific(diffIDs)
  }
  public private(set) var settings: ExtensionSettings { didSet { revision &+= 1 } }
  /// Extension just installed through Dew: drives the "New extension!" pin popover.
  public var newlyInstalledID: String?
  /// Where an install approved in the Dew prompt (or an import) lands, applied when the extension shows up in
  /// `installed`.
  @ObservationIgnored private var pendingTargets: [String: ExtensionInstallTarget] = [:]
  /// A password manager / ad blocker picked as the default and waiting for its install (`pickDefault`). Kept in the
  /// settings: an install that didn't finish is tried again at the next launch (`DefaultExtensionInstalls`).
  public private(set) var pendingDefaults: [ExtensionDefaultKind: String] {
    get {
      var picks: [ExtensionDefaultKind: String] = [:]
      for (key, id) in settings.pendingDefaults { if let kind = ExtensionDefaultKind(rawValue: key) { picks[kind] = id } }
      return picks
    }
    set { settings.pendingDefaults = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) }) }
  }
  /// Installs Dew runs by itself for a pick (`beginSilentInstall`), by extension id: the kind and the pick they're for
  /// (`ExtensionDefaults.builtIn` for Dew's own ad blocker, else the id).
  @ObservationIgnored private var silentInstalls: [String: (kind: ExtensionDefaultKind, pick: String)] = [:]
  /// Silent installs whose pick moved on before they landed: they land off, and Dew uninstalls them (it put them there,
  /// unasked, and they weren't there before).
  @ObservationIgnored private var withdrawnInstalls: Set<String> = []
  /// The uninstall of withdrawn installs that landed (tests wait on it).
  public private(set) var withdrawnUninstall: Task<Void, Never>?
  /// Withdrawn installs that landed, while Dew uninstalls them: still listed, but on their way out. Picked again
  /// meanwhile, one waits for its install like any pick not installed (`pickDefault`), and the app installs it again
  /// once it's gone (`withdrawnRemoval`), so the pick never falls back to Dew's own when the uninstall ends.
  @ObservationIgnored private var withdrawnRemovals: [String: Task<Void, Never>] = [:]
  /// Tests: awaited before a withdrawn install's uninstall starts, to pick while it's on its way out.
  @ObservationIgnored public var beforeWithdrawnUninstall: (@MainActor () async -> Void)?
  /// None's uninstall of uBlock Origin Lite while it runs (`pickDefault`).
  public private(set) var adBlockerRemoval: Task<Void, Never>?
  /// An import is installing uBlock Origin Lite turned on (`importBrings`) and it isn't in yet: Dew's own ad blocker waits
  /// for that copy, which comes with the person's settings, rather than installing one beside it.
  @ObservationIgnored public private(set) var adBlockerComesWithImport = false
  /// `importBrings` turned the ad blocker from None to Dew's own for that copy: None again if it doesn't come.
  @ObservationIgnored private var adBlockerOnForImport = false
  /// Whether this run checked the saved defaults against Chrome's list (`reloadInstalled`).
  @ObservationIgnored private var checkedSavedDefaults = false
  /// Expected installs that don't become `newlyInstalledID` (an import's: no "New extension!" popover for each).
  @ObservationIgnored private var quietInstalls: Set<String> = []
  /// Called after every settings change (states, pins, defaults): Chrome's enable state and the other profiles' copies
  /// follow.
  @ObservationIgnored public var onSettingsChange: (@MainActor () -> Void)?
  /// Live sync brought extensions this Mac doesn't have (`syncedInstallsWanted`): the app installs them, quietly
  /// (`ExtensionsSystem.installSyncedExtensions`).
  @ObservationIgnored public var onSyncedInstallsWanted: (@MainActor () -> Void)?
  /// Live sync brought another default password manager / ad blocker: the app picks it as Settings would (installing
  /// one that isn't here, `ExtensionsSystem.takeSyncedDefault`). Unset (tests), `pickDefault` alone.
  @ObservationIgnored public var onSyncedDefault: (@MainActor (String, ExtensionDefaultKind) -> Void)?
  /// Extensions another Mac uninstalled, on their way out here: not taken back into the account meanwhile.
  @ObservationIgnored private var syncedRemovals: Set<String> = []
  /// The uninstalls another Mac's brought, one after another (tests wait on it).
  @ObservationIgnored public private(set) var syncedUninstall: Task<Void, Never>?
  /// Pause between uninstall refresh polls while waiting for Chrome's list to drop the extension (overridden in tests).
  @ObservationIgnored var uninstallPollDelay: Duration = .milliseconds(300)
  /// Another Mac's uninstalls tried this run (one refused waits for the next launch).
  @ObservationIgnored private var triedUninstalls: Set<String> = []
  /// Another Mac's uninstalls under way in Chrome. Not cleared by the account taking the extension back meanwhile
  /// (`takeSynced`): its going then isn't this Mac's uninstall, so no removal goes up, and it installs again.
  @ObservationIgnored private var uninstallsRunning: Set<String> = []
  /// `extensions.json` wasn't there (or couldn't be read) at launch: live sync takes the account's defaults again
  /// (`LiveSyncService`), rather than sending the starting ones over them. Cleared once it has.
  @ObservationIgnored public private(set) var startedWithoutSettings = false
  /// The engine's profile was lost and the defaults wait for their extensions again (`keepDefaultsOfLostProfile`): the
  /// app installs them.
  @ObservationIgnored public var onDefaultsWaiting: (@MainActor () -> Void)?

  public init(controller: any ExtensionsController, persistence: any ExtensionSettingsPersistence,
              barMemory: (any ExtensionsBarMemoryStore)? = nil, host: (any ExtensionProfilesHost)? = nil) {
    self.controller = controller
    self.persistence = persistence
    self.barMemory = barMemory
    if let remembered = barMemory?.load() {
      self.remembered = remembered
      keptMemory = ExtensionsBarMemory(installed: remembered)
    }
    let loaded = persistence.load()
    self.settings = loaded ?? ExtensionSettings()
    self.host = host ?? InMemoryExtensionProfilesHost()
    startedWithoutSettings = loaded == nil
    if loaded == nil { settings.profilesMigrated = true }
    restoreLostStates()
    migrateToProfiles()
    reloadInstalled()
  }

  /// Live sync took the account's defaults in after a launch without `extensions.json`.
  public func tookAccountDefaults() { startedWithoutSettings = false }

  private func save() {
    refreshAccount()
    persist()
    onSettingsChange?()
    noteAgentDebugOpened()
  }

  /// The extensions agents could debug went down (turned off, chosen as the password manager, no longer unpacked,
  /// gone): the app ends what an agent may still hold of them (every `dew cdp` connection). One place for every way.
  @ObservationIgnored public var onAgentDebugNarrowed: (@MainActor () -> Void)?
  @ObservationIgnored private var lastAgentDebugOpened: Set<String> = []

  private func noteAgentDebugOpened() {
    let now = agentDebugOpened
    defer { lastAgentDebugOpened = now }
    if !lastAgentDebugOpened.subtracting(now).isEmpty { onAgentDebugNarrowed?() }
  }

  /// The per-profile states; a change also keeps the pins' order (`pinStamps`): a profile an extension is newly pinned
  /// in puts it last there, one it left forgets it, and where it stays pinned it keeps its place (a replayed record
  /// moves nothing).
  private var states: ExtensionProfileStates {
    get { host.extensionStates }
    set {
      let before = host.extensionStates
      host.extensionStates = newValue
      restampPins(from: before, to: newValue)
    }
  }

  /// Every profile's id, Personal's first.
  public var profileIDs: [UUID] { host.extensionProfileIDs }

  /// Re-reads `controller.installed` (call from `controller.onChange`).
  public func reloadInstalled() {
    let updated = Self.withDisplayNames(controller.installed)
    if updated != installed { installed = updated }
    if isInstalledListCurrent != controller.isInstalledListCurrent {
      isInstalledListCurrent = controller.isInstalledListCurrent
    }
    if isInstalledListCurrent { keepForNextLaunch() }
    var changed = false
    var withdrawn: [String] = []
    for info in installed where !settings.knownIDs.contains(info.id) {
      settings.knownIDs.append(info.id)
      changed = true
      if info.id == ExtensionDefaults.recommendedAdBlockerID {
        adBlockerComesWithImport = false
        adBlockerOnForImport = false
      }
      // An import's uBlock Origin Lite landing while the ad blocker is None (switched off in Setup while the import
      // downloaded, say): None holds, as for a copy that was there first (`removeDewAdBlocker`). The person's own Add
      // (announced) stays. (None from before an import that brings it turned on isn't None by now: `importBrings`.)
      let importedAfterNone = info.id == ExtensionDefaults.recommendedAdBlockerID && settings.defaultAdBlocker == ExtensionDefaults.off
        && pendingTargets[info.id] != nil && quietInstalls.contains(info.id)
      if withdrawnInstalls.remove(info.id) != nil || importedAfterNone {
        // Its pick moved on while it installed: it lands off, and goes.
        silentInstalls[info.id] = nil
        pendingTargets[info.id] = nil
        quietInstalls.remove(info.id)
        apply(.off, to: info.id)
        withdrawn.append(info.id)
        continue
      }
      silentInstalls[info.id] = nil
      if let target = pendingTargets.removeValue(forKey: info.id) {
        apply(target, to: info.id)
        if quietInstalls.remove(info.id) == nil { newlyInstalledID = info.id }
        if awaitedSigmaOSPlaces.ids.contains(info.id) { placeArrivedSigmaOS(info.id) }
      } else if let synced = settings.account[info.id], !info.isUnpacked {
        // The account's (another Mac's install, or this Mac's own back after its engine profile went): on and pinned in
        // each profile as the account has it.
        place(info.id, as: synced)
      } else if !info.isEnabled, !info.needsPermissionApproval, states.byExtension[info.id] == nil {
        // Installed outside Dew and off in Chrome (first launch over a profile that had it off): off everywhere. One
        // that's on, or that Dew had states for, is on as its states say (on where it has none).
        apply(.off, to: info.id)
      }
      // Picked as the default before it was installed (this run or an earlier one): it takes over now.
      for (kind, id) in pendingDefaults where id == info.id {
        setDefault(id, kind: kind)
        pendingDefaults[kind] = nil
      }
    }
    if !withdrawn.isEmpty {
      let removal = Task { [weak self] in
        await self?.beforeWithdrawnUninstall?()
        for id in withdrawn {
          try? await self?.uninstall(id)
          self?.withdrawnRemovals[id] = nil
        }
      }
      withdrawnUninstall = removal
      for id in withdrawn { withdrawnRemovals[id] = removal }
    }
    // Uninstalled extensions are forgotten, judged on Chrome's list only: before the engine's first listing (the model
    // starts at launch with an empty list) and after a failed one, every known id was dropped. Their states stay
    // (installed again outside the prompt, they're back as they were).
    guard controller.isInstalledListCurrent else {
      if changed { save() }
      noteAgentDebugOpened()
      return
    }
    let ids = Set(installed.map(\.id))
    let before = settings
    // A default removed outside Dew (dew://extensions) hands back to Dew's own, as `uninstall` does; a pick not
    // installed yet (never known) waits for its install.
    let gone = Set(settings.knownIDs.filter { !ids.contains($0) })
    let lostProfile = noteAccountChanges(gone: gone)
    if lostProfile { keepDefaultsOfLostProfile(gone: gone) }
    // Gone from Chrome's list between two good listings (removed outside Dew, or by itself): its row goes, as with
    // Dew's Uninstall. Not when the whole profile was lost: those install again.
    if !lostProfile { for id in gone.sorted() { onUninstalled(id) } }
    // Once a run: a saved default that's neither installed nor waiting for its install hands back to Dew's own. Earlier
    // builds saved a pick before its install, so a declined or abandoned one stayed the default: no password manager at
    // all. An installed but disabled one stays.
    if !checkedSavedDefaults {
      checkedSavedDefaults = true
      func neverInstalled(_ id: String, _ kind: ExtensionDefaultKind) -> Bool {
        id != ExtensionDefaults.builtIn && id != ExtensionDefaults.off && !ids.contains(id) && pendingDefaults[kind] != id
      }
      if neverInstalled(settings.defaultPasswordManager, .passwordManager) {
        settings.defaultPasswordManager = ExtensionDefaults.builtIn
      }
      if neverInstalled(settings.defaultAdBlocker, .adBlocker) { settings.defaultAdBlocker = ExtensionDefaults.builtIn }
    }
    if gone.contains(settings.defaultPasswordManager) { settings.defaultPasswordManager = ExtensionDefaults.builtIn }
    if gone.contains(settings.defaultAdBlocker) {
      // Dew's own (uBlock Origin Lite) removed: ads show, as after Dew's Uninstall (Dew's own would install it again).
      settings.defaultAdBlocker = settings.defaultAdBlocker == ExtensionDefaults.recommendedAdBlockerID ? ExtensionDefaults.off : ExtensionDefaults.builtIn
    }
    // An uninstalled extension is forgotten too: installed again, it's a new install (the prompt's choice applies).
    settings.knownIDs.removeAll { !ids.contains($0) }
    // Installed here again: no longer gone by another Mac's uninstall.
    settings.removedByAnotherMac.removeAll { ids.contains($0) }
    // Let agents debug goes off for one that went, or stopped being one the person may open (no longer unpacked).
    let debuggable = AgentDebugExtensions.eligible(installed: installed, chosenPasswordManager: settings.defaultPasswordManager)
    settings.agentDebugIDs.removeAll { !debuggable.contains($0) }
    if changed || before != settings { save() }
    noteAgentDebugOpened()
    if lostProfile {
      onDefaultsWaiting?()
      onSyncedInstallsWanted?()
    }
  }

  public func info(_ id: String) -> ExtensionInfo? { installed.first { $0.id == id } }

  /// The engine has listed them: that list is the bar's from now on, also through a later listing that fails, and is kept
  /// for the next launch whenever what the bar draws of it changed.
  private func keepForNextLaunch() {
    if !remembered.isEmpty { remembered = [] }
    guard let barMemory else { return }
    let memory = ExtensionsBarMemory(installed: installed)
    let icons = Dictionary(installed.compactMap { info in info.iconPNG.map { (info.id, $0) } }) { first, _ in first }
    guard memory != keptMemory || icons != keptIcons else { return }
    keptMemory = memory
    keptIcons = icons
    barMemory.save(memory, icons: icons)
  }

  // MARK: Let agents debug (`AgentDebugExtensions`)

  /// The extensions agents may debug now (`ExtensionFrames`' `opened`): turned on, installed, and still eligible.
  public var agentDebugOpened: Set<String> {
    AgentDebugExtensions.opened(settings.agentDebugIDs, installed: installed, chosenPasswordManager: settings.defaultPasswordManager)
  }

  /// The ones the person could turn on, on or not (a refusal at one says where).
  public var agentDebugEligible: Set<String> {
    AgentDebugExtensions.eligible(installed: installed, chosenPasswordManager: settings.defaultPasswordManager)
  }

  public func canLetAgentsDebug(_ id: String) -> Bool { agentDebugEligible.contains(id) }

  public func letsAgentsDebug(_ id: String) -> Bool { agentDebugOpened.contains(id) }

  /// The person's menu item (the caller refuses an agent's click first). Only an eligible extension goes on.
  public func setLetsAgentsDebug(_ id: String, _ on: Bool) {
    if on {
      guard canLetAgentsDebug(id), !settings.agentDebugIDs.contains(id) else { return }
      settings.agentDebugIDs.append(id)
    } else {
      guard settings.agentDebugIDs.contains(id) else { return }
      settings.agentDebugIDs.removeAll { $0 == id }
    }
    save()
  }

  // MARK: Migration

  /// Once, from the per-workspace settings of earlier builds: on everywhere → on (and pinned) in
  /// every profile; on in a workspace → on in that workspace's profile, pinned there if it was pinned in it; off
  /// everywhere → off in every profile. Nobody loses an extension: one on in a single Personal workspace is on in all
  /// of Personal. A state already there (another Mac's, synced first) stays when it's on and this one is off.
  /// The account's extensions (`ExtensionSettings.account`, the `webext` records an earlier build took in) get their
  /// states the same way, and the pins' order (`pinStamps`) moves from workspaces to profiles.
  /// The flag is in extensions.json, saved at once with a copy of the states (`restoreLostStates` puts it back where the
  /// library has none); the library saves its own a moment later.
  /// The account's rows applied again after it win over these (`v42-extension-profiles`).
  /// Public for the E2E that runs it on the real engine.
  public func migrateToProfiles() {
    let hasOldLists = !settings.globalActiveIDs.isEmpty || settings.workspaceActiveIDs.values.contains { !$0.isEmpty }
    guard !settings.profilesMigrated || (hasOldLists && host.extensionStates.byExtension.isEmpty) else { return }
    let profiles = host.extensionProfileIDs
    var ids: [String] = []
    for id in settings.knownIDs + settings.globalActiveIDs + settings.workspaceActiveIDs.values.flatMap({ $0 }) where !ids.contains(id) {
      ids.append(id)
    }
    var states = host.extensionStates
    for id in ids {
      var on: Set<UUID> = [], pinned: Set<UUID> = []
      if settings.globalActiveIDs.contains(id) {
        on = Set(profiles)
        if settings.globalPinnedIDs.contains(id) { pinned = Set(profiles) }
      }
      for (key, list) in settings.workspaceActiveIDs where list.contains(id) {
        guard let workspace = UUID(uuidString: key), let profile = host.extensionProfileID(ofWorkspace: workspace) else { continue }
        on.insert(profile)
        if settings.workspacePinnedIDs[key]?.contains(id) == true { pinned.insert(profile) }
      }
      for profile in profiles {
        let mine: ExtensionProfileState = pinned.contains(profile) ? .pinned : on.contains(profile) ? .on : .off
        if let theirs = states[id, profile], Self.rank(theirs) >= Self.rank(mine) { continue }
        states[id, profile] = mine
      }
    }
    // The account's, from their workspaces (one installed here gets its states' again with the next save).
    for (id, synced) in settings.account where synced.profiles.isEmpty {
      settings.account[id]?.profiles = profileStates(of: synced)
    }
    // Each pin's order moves to its profile: everywhere's (`*`) to each profile, a workspace's to its profile; the
    // earliest wins where two land on one.
    var stamps: [String: Int] = [:]
    for (key, stamp) in settings.pinStamps {
      guard let slash = key.firstIndex(of: "/") else { continue }
      let scope = String(key[..<slash]), id = String(key[key.index(after: slash)...])
      let targets: [UUID]
      if scope == "*" { targets = profiles } else if let workspace = UUID(uuidString: scope), let profile = host.extensionProfileID(ofWorkspace: workspace) {
        targets = [profile]
      } else if let profile = UUID(uuidString: scope), profiles.contains(profile) {
        targets = [profile]
      } else { continue }
      for profile in targets where states[id, profile] == .pinned {
        let k = Self.pinStampKey(id, profile)
        stamps[k] = min(stamps[k] ?? .max, stamp)
      }
    }
    settings.pinStamps = stamps
    // Without restamping: the stamps above are the order already.
    host.extensionStates = states
    settings.profilesMigrated = true
    persist()
  }

  /// Writes `extensions.json`, with the copies a build from before profiles leaves alone (`ExtensionSettings.statesCopy`).
  private func persist() {
    settings.statesCopy = host.extensionStates
    settings.accountStates = settings.account.compactMapValues { $0.profiles.isEmpty ? nil : $0.profiles }
    persistence.save(settings)
  }

  /// The library has no states while `extensions.json` has its copy (a build from before profiles saved the whole
  /// library, writing back only the settings it knows): the copy comes back, rather than the earlier builds' lists being
  /// moved again over every change made since. A deleted profile's stay gone.
  private func restoreLostStates() {
    guard settings.profilesMigrated, host.extensionStates.byExtension.isEmpty, !settings.statesCopy.byExtension.isEmpty else { return }
    var kept = settings.statesCopy
    for profile in host.extensionDeletedProfileIDs { kept.removeProfile(profile) }
    host.extensionStates = kept
  }

  private static func rank(_ state: ExtensionProfileState) -> Int {
    switch state {
    case .off: 0
    case .on: 1
    case .pinned: 2
    }
  }

  /// An earlier build's placement (a `webext` record without profiles, or an `extensions.json` of one) as this Mac's
  /// profiles' states; another Mac's profiles it carries already stay.
  public func profileStates(of synced: SyncedExtension) -> [String: ExtensionProfileState] {
    let mapped = SyncedExtension.profileStates(on: synced.on, pinned: synced.pinned, workspaces: synced.workspaces,
                                               profileIDs: profileIDs) { id in
      UUID(uuidString: id).flatMap { self.host.extensionProfileID(ofWorkspace: $0) }
    }
    return synced.profiles.merging(mapped) { _, new in new }
  }

  // MARK: The account's extensions (live sync)

  /// Whether an installed extension goes with the account (`webext` records): one from the Web Store, not unpacked, and
  /// not a known ad blocker (the ad blocker choice decides those, `extdefaults`). Chrome's own "from the store" location
  /// isn't in the engine's list: an install that isn't unpacked came from the store (the engine installs no other CRX).
  public nonisolated static func syncs(_ info: ExtensionInfo) -> Bool { !info.isUnpacked && syncs(id: info.id) }

  public nonisolated static func syncs(id: String) -> Bool { ExtensionDefaults.isWebStoreID(id) && !ExtensionDefaults.isAdBlocker(id) }

  /// The account's extensions as live sync's records carry them: every one of `settings.account`, but one this Mac has
  /// unpacked under the same id (its folder's path gave it a store-shaped id: never sent, never taken). `on` and
  /// `pinned` are what their profiles' states give (`SyncedExtension.summarized`).
  public var syncedExtensions: [String: SyncedExtension] {
    let profiles = profileIDs
    // A deleted profile's state never goes up, whether or not the extension is installed here (`placement(of:)` leaves
    // it out for an installed one): its field went null on the Mac that deleted it, and stays so.
    let deleted = Set(host.extensionDeletedProfileIDs.map(\.uuidString))
    return settings.account.filter { id, _ in Self.syncs(id: id) && info(id)?.isUnpacked != true }.mapValues { synced in
      var out = SyncedExtension.summarized(name: synced.name, profiles: synced.profiles.filter { !deleted.contains($0.key) },
                                           profileIDs: profiles)
      out.wontInstall = synced.wontInstall
      return out
    }
  }

  /// The account's extensions this Mac hasn't got: what the app installs (`onSyncedInstallsWanted`). Not one whose install
  /// can't succeed here (until its record changes), nor a default's pick waiting for its own install.
  public var syncedInstallsWanted: [String] {
    guard isInstalledListCurrent else { return [] }
    let waiting = Set(pendingDefaults.values)
    return syncedExtensions.filter { id, synced in info(id) == nil && !synced.wontInstall && !waiting.contains(id) }.keys.sorted()
  }

  /// Its install can't succeed here (not on the store, Chrome refused it): not tried again until its record changes.
  public func markWontInstall(_ id: String) {
    guard settings.account[id]?.wontInstall == false else { return }
    settings.account[id]?.wontInstall = true
    save()
  }

  /// Another Mac's record of an extension, whole (its fields merged over this Mac's by live sync): it's the account's, on
  /// and pinned in each profile as it says when it's installed here, else kept until it lands (`onSyncedInstallsWanted`
  /// installs it). A profile it says nothing of keeps this Mac's state. One unpacked here isn't taken.
  public func takeSynced(_ id: String, _ synced: SyncedExtension) {
    guard Self.syncs(id: id), info(id)?.isUnpacked != true else { return }
    syncedRemovals.remove(id)
    forgetRemoval(id)
    // The account has it again (installed again on another Mac): an uninstall of it still waiting here is dropped, or
    // the next launch would uninstall it (its data with it) and install it again.
    settings.pendingUninstalls.removeAll { $0 == id }
    var synced = synced
    synced.wontInstall = false
    settings.account[id] = synced
    if info(id) != nil { place(id, as: synced) }
    save()
    if info(id) == nil { onSyncedInstallsWanted?() }
  }

  /// Another Mac uninstalled it: it leaves the account here, and Chrome. `union` (this Mac joining the account): one
  /// installed here stays, and goes up again (a new Mac's extensions join the account's, over an uninstall elsewhere):
  /// returns true then. An uninstall that doesn't go through here (Chrome refused, the data closed, Dew quit) is kept
  /// (`pendingUninstalls`) and tried again at the next launch; the extension isn't taken back into the account meanwhile.
  @discardableResult
  public func takeSyncedRemoval(_ id: String, union: Bool) -> Bool {
    guard Self.syncs(id: id), info(id)?.isUnpacked != true else { return false }
    if union, info(id) != nil { return true }
    let had = settings.account.removeValue(forKey: id) != nil
    forgetRemoval(id)
    guard info(id) != nil else {
      if had { save() }
      return false
    }
    if !settings.pendingUninstalls.contains(id) { settings.pendingUninstalls.append(id) }
    save()
    uninstallForAnotherMac(id)
    return false
  }

  /// Another Mac's uninstall, here: after the ones before it. Done, it's forgotten; refused, it waits for the next launch.
  private func uninstallForAnotherMac(_ id: String) {
    guard !syncedRemovals.contains(id) else { return }
    syncedRemovals.insert(id)
    triedUninstalls.insert(id)
    let earlier = syncedUninstall
    syncedUninstall = Task { [weak self] in
      await earlier?.value
      guard let self else { return }
      // The account took it back meanwhile (`takeSynced`): it stays.
      guard settings.pendingUninstalls.contains(id) else {
        syncedRemovals.remove(id)
        return
      }
      uninstallsRunning.insert(id)
      do {
        try await uninstall(id)
      } catch {
        Self.log.error("extensions: couldn't uninstall \(id, privacy: .public) as another Mac did: \(String(describing: error), privacy: .public)")
      }
      uninstallsRunning.remove(id)
      syncedRemovals.remove(id)
      if info(id) == nil, settings.pendingUninstalls.contains(id) {
        settings.pendingUninstalls.removeAll { $0 == id }
        if !settings.removedByAnotherMac.contains(id) { settings.removedByAnotherMac.append(id) }
        save()
      }
      // The account took it back while Chrome uninstalled it: it installs again.
      if info(id) == nil, settings.account[id] != nil { onSyncedInstallsWanted?() }
    }
  }

  /// The removals the server has (its row deleted, or it never had one): forgotten.
  public func forgetRemovals(_ ids: Set<String>) {
    guard !ids.isDisjoint(with: settings.removedHere) else { return }
    settings.removedHere.removeAll { ids.contains($0) }
    save()
  }

  private func forgetRemoval(_ id: String) {
    settings.removedHere.removeAll { $0 == id }
  }

  /// The default password manager / ad blocker as live sync carries it (`extdefaults`): the pick, the one waiting for
  /// its install included (so a Mac installing the account's pick never sends its old one back over it). Dew's own ad
  /// blocker is "dew" whether uBlock Origin Lite is in yet or not. Nil: this Mac's own (an unpacked extension), not sent.
  public func syncedDefault(_ kind: ExtensionDefaultKind) -> String? {
    let pick: String
    switch kind {
    case .passwordManager: pick = pendingDefaults[kind] ?? settings.defaultPasswordManager
    case .adBlocker: pick = pendingDefaults[kind] ?? settings.defaultAdBlocker
    }
    if kind == .adBlocker, pick == ExtensionDefaults.recommendedAdBlockerID { return ExtensionDefaults.builtIn }
    if info(pick)?.isUnpacked == true { return nil }
    return pick
  }

  /// Another Mac's default: picked here as Settings picks it (`onSyncedDefault`). A value that isn't "dew", "off" or a
  /// Web Store id isn't taken.
  public func takeSyncedDefault(_ value: String, kind: ExtensionDefaultKind) {
    guard value != syncedDefault(kind) else { return }
    guard value == ExtensionDefaults.builtIn || value == ExtensionDefaults.off || ExtensionDefaults.isWebStoreID(value) else { return }
    if let onSyncedDefault { onSyncedDefault(value, kind) } else { pickDefault(value, kind: kind) }
  }

  /// On and pinned in each of this Mac's profiles as the account has it; a profile it has nothing of keeps its state.
  private func place(_ id: String, as synced: SyncedExtension) {
    var states = self.states
    for profile in profileIDs {
      if let state = synced.profiles[profile.uuidString] { states[id, profile] = state }
    }
    self.states = states
  }

  /// An installed extension's states as the account's record has them: this Mac's profiles' own, and the ones it has of
  /// profiles this Mac doesn't have (yet).
  private func placement(of id: String) -> SyncedExtension {
    let name = info(id)?.name ?? settings.account[id]?.name ?? ""
    let deleted = Set(host.extensionDeletedProfileIDs.map(\.uuidString))
    var profiles = (settings.account[id]?.profiles ?? [:]).filter { !deleted.contains($0.key) }
    for profile in profileIDs { profiles[profile.uuidString] = states.state(id, in: profile) }
    return SyncedExtension(name: name, profiles: profiles)
  }

  /// States changed outside the model (a profile made or deleted): the account's records follow.
  public func statesDidChange() {
    let before = settings
    refreshAccount()
    if settings != before || settings.statesCopy != host.extensionStates { persist() }
  }

  /// The account's installed extensions keep their states up to date (what live sync sends), once Chrome's list is in.
  /// A profile another Mac made comes with no states here: it takes the account's for it first.
  private func refreshAccount() {
    guard isInstalledListCurrent else { return }
    var adopted = states
    for (id, synced) in settings.account where info(id) != nil {
      for profile in profileIDs where adopted[id, profile] == nil {
        // The account's state, where it isn't the one the profile has with none (the default, on): a fresh install
        // stores nothing.
        if let state = synced.profiles[profile.uuidString], state != adopted.state(id, in: profile) { adopted[id, profile] = state }
      }
    }
    if adopted != states { states = adopted }
    // A deleted profile's states go from every entry, one this Mac hasn't installed too.
    let deleted = Set(host.extensionDeletedProfileIDs.map(\.uuidString))
    for (id, synced) in settings.account where synced.profiles.keys.contains(where: deleted.contains) {
      settings.account[id]?.profiles = synced.profiles.filter { !deleted.contains($0.key) }
    }
    for id in settings.account.keys where info(id).map({ Self.syncs($0) }) == true {
      var place = placement(of: id)
      place.wontInstall = settings.account[id]?.wontInstall ?? false
      if settings.account[id] != place { settings.account[id] = place }
    }
  }

  /// Chrome's list is in: a new install that syncs joins the account (this Mac's own, or one installed before this
  /// build: live sync sends it), and one that's gone leaves it (uninstalled here: dew://extensions's Remove, or Dew's
  /// Uninstall), noted for live sync's delete (`removedHere`). Unless every extension Dew knew went at once: that's the
  /// engine's profile lost (wiped, reset), not the person's uninstalls, so they stay the account's and install again.
  /// Another Mac's uninstall waiting here isn't taken back in; one refused earlier is tried again, once a launch.
  /// Returns whether the profile was lost.
  private func noteAccountChanges(gone: Set<String>) -> Bool {
    let waiting = Set(settings.pendingUninstalls)
    for info in installed where Self.syncs(info) && settings.account[info.id] == nil && !syncedRemovals.contains(info.id)
      && !waiting.contains(info.id) {
      settings.account[info.id] = placement(of: info.id)
      forgetRemoval(info.id)
    }
    let ids = Set(installed.map(\.id))
    settings.pendingUninstalls.removeAll { !ids.contains($0) && !syncedRemovals.contains($0) }
    for id in settings.pendingUninstalls where !triedUninstalls.contains(id) { uninstallForAnotherMac(id) }
    let lostProfile = gone.count >= 2 && gone.count == settings.knownIDs.count
    if lostProfile {
      Self.log.error("extensions: all \(gone.count, privacy: .public) known extensions went at once: kept as the account's")
      return true
    }
    // Gone by another Mac's uninstall (the account took it back meanwhile, or not): not this Mac's; one the account has
    // again stays its, and installs again.
    for id in gone where !uninstallsRunning.contains(id) && settings.account.removeValue(forKey: id) != nil && !waiting.contains(id) {
      if !settings.removedHere.contains(id) { settings.removedHere.append(id) }
    }
    return false
  }

  /// The engine's profile was lost: the defaults stay the account's. One whose extension went waits for its install again
  /// (Dew Keychain fills meanwhile, as for a pick), and Dew's own ad blocker (uBlock Origin Lite) is Dew's own again, so
  /// it installs again; neither is sent to the other Macs as a change.
  private func keepDefaultsOfLostProfile(gone: Set<String>) {
    let manager = settings.defaultPasswordManager
    if gone.contains(manager), pendingDefaults[.passwordManager] == nil {
      pendingDefaults[.passwordManager] = manager
      settings.defaultPasswordManager = ExtensionDefaults.builtIn
    }
    let blocker = settings.defaultAdBlocker
    if gone.contains(blocker) {
      if blocker == ExtensionDefaults.recommendedAdBlockerID {
        settings.defaultAdBlocker = ExtensionDefaults.builtIn
      } else if pendingDefaults[.adBlocker] == nil {
        pendingDefaults[.adBlocker] = blocker
        settings.defaultAdBlocker = ExtensionDefaults.builtIn
      }
    }
  }

  // MARK: Queries (per profile)

  /// An extension's state in a profile. The default password manager / ad blocker is on in every profile (one off
  /// somewhere lost its content scripts in pages kept open there).
  public func state(_ id: String, inProfile profile: UUID) -> ExtensionProfileState {
    let state = states.state(id, in: profile)
    return state == .off && isDefault(id) ? .on : state
  }

  public func isOn(_ id: String, inProfile profile: UUID) -> Bool { state(id, inProfile: profile).isOn }

  public func isPinned(_ id: String, inProfile profile: UUID) -> Bool { state(id, inProfile: profile) == .pinned }

  /// On in a profile, sorted by (pinned, name): unpinned first, each alphabetical.
  public func activeExtensions(inProfile profile: UUID) -> [ExtensionInfo] { active(installed, inProfile: profile) }
  /// `activeExtensions` of what the top bar draws (`shown`).
  public func shownActiveExtensions(inProfile profile: UUID) -> [ExtensionInfo] { active(shown, inProfile: profile) }

  private func active(_ list: [ExtensionInfo], inProfile profile: UUID) -> [ExtensionInfo] {
    list.filter { isOn($0.id, inProfile: profile) }.sorted { a, b in
      let pa = isPinned(a.id, inProfile: profile) ? 1 : 0, pb = isPinned(b.id, inProfile: profile) ? 1 : 0
      return pa != pb ? pa < pb : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }
  }

  /// Off in a profile, alphabetical.
  public func offExtensions(inProfile profile: UUID) -> [ExtensionInfo] {
    installed.filter { !isOn($0.id, inProfile: profile) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  /// Ids a profile other than Personal should have on in its own Chromium profile (`BrowserProfile`).
  public func isolatedProfileExtensionIDs(forProfile profile: UUID) -> Set<String> {
    Set(installed.map(\.id).filter { isOn($0, inProfile: profile) })
  }

  /// Pinned extensions of a profile, in the order they were pinned there (`ExtensionSettings.pinStamps`), so one pinned
  /// later goes after the others and never moves them in the top bar. Pins from before the order was kept come first,
  /// by name.
  public func pinnedExtensions(inProfile profile: UUID) -> [ExtensionInfo] { pinned(installed, inProfile: profile) }
  /// `pinnedExtensions` of what the top bar draws (`shown`).
  public func shownPinnedExtensions(inProfile profile: UUID) -> [ExtensionInfo] { pinned(shown, inProfile: profile) }

  private func pinned(_ list: [ExtensionInfo], inProfile profile: UUID) -> [ExtensionInfo] {
    func rank(_ id: String) -> (Int, Int) {
      settings.pinStamps[Self.pinStampKey(id, profile)].map { (1, $0) } ?? (0, 0)
    }
    return active(list, inProfile: profile).filter { isPinned($0.id, inProfile: profile) }
      .enumerated().sorted { a, b in
        let ra = rank(a.element.id), rb = rank(b.element.id)
        return ra != rb ? ra < rb : a.offset < b.offset
      }
      .map(\.element)
  }

  // MARK: Queries (per workspace: its profile's)

  /// The profile whose extensions show for a workspace: the app's answer first (a page with a profile of its own runs
  /// that profile's extensions, `ExtensionsSystem.profile(forPage:)`), else the profile the workspace is on (Personal for
  /// none, or one this Mac doesn't have). Earlier builds' placements and synced records map through the workspace's own
  /// profile (`host.extensionProfileID(ofWorkspace:)`), never through a page's.
  public func profile(of workspace: UUID?) -> UUID {
    shownProfile?(workspace) ?? workspace.flatMap { host.extensionProfileID(ofWorkspace: $0) } ?? BrowserProfile.personalID
  }

  /// The profile a workspace is on, never a page's (Personal for one this Mac doesn't have): where an import's or an
  /// earlier build's places land.
  private func ownProfile(of workspace: UUID) -> UUID { host.extensionProfileID(ofWorkspace: workspace) ?? BrowserProfile.personalID }

  /// The profile a workspace's page in front runs in, when the app knows it (nil: the workspace's own).
  @ObservationIgnored public var shownProfile: ((UUID?) -> UUID?)?

  public func isActive(_ id: String, in workspace: UUID?) -> Bool { isOn(id, inProfile: profile(of: workspace)) }

  public func isPinned(_ id: String, in workspace: UUID?) -> Bool { isPinned(id, inProfile: profile(of: workspace)) }

  /// `chrome.action.openPopup()` needs no click, so it may show a popup only where nothing of the person's is in the
  /// way, as Chrome shows it only in the window in front with no popup showing: Dew in front, the extension on in the
  /// workspace's profile, the asking page the one in front, and no popup (shown or opening), modal or page question up.
  public func allowsRequestedPopup(_ id: String, in workspace: UUID?, appActive: Bool, pageInFront: Bool,
                                   popupShowing: Bool, popupOpening: Bool, somethingAsked: Bool) -> Bool {
    appActive && pageInFront && isActive(id, in: workspace) && !popupShowing && !popupOpening && !somethingAsked
  }

  public func activeExtensions(in workspace: UUID?) -> [ExtensionInfo] { activeExtensions(inProfile: profile(of: workspace)) }
  public func shownActiveExtensions(in workspace: UUID?) -> [ExtensionInfo] { shownActiveExtensions(inProfile: profile(of: workspace)) }

  /// Pinned extensions of a workspace's profile, in the order they were pinned (`pinnedExtensions(inProfile:)`).
  public func pinnedExtensions(in workspace: UUID?) -> [ExtensionInfo] { pinnedExtensions(inProfile: profile(of: workspace)) }
  public func shownPinnedExtensions(in workspace: UUID?) -> [ExtensionInfo] { shownPinnedExtensions(inProfile: profile(of: workspace)) }

  /// Installed extensions off in the workspace's profile.
  public func disabled(in workspace: UUID?) -> [ExtensionInfo] { offExtensions(inProfile: profile(of: workspace)) }

  public func isDefault(_ id: String) -> Bool {
    settings.defaultPasswordManager == id || settings.defaultAdBlocker == id
  }

  // MARK: Pins' order

  /// Where a pin's stamp is kept (`ExtensionSettings.pinStamps`).
  nonisolated static func pinStampKey(_ id: String, _ profile: UUID) -> String { "\(profile.uuidString)/\(id)" }

  /// The stamps follow a change of states: a new pin goes last in its profile, an unpin forgets it, the rest stay.
  private func restampPins(from before: ExtensionProfileStates, to after: ExtensionProfileStates) {
    var next = (settings.pinStamps.values.max() ?? 0) + 1
    for id in Set(before.byExtension.keys).union(after.byExtension.keys) where before.byExtension[id] != after.byExtension[id] {
      for profile in Set((before.byExtension[id] ?? [:]).keys).union((after.byExtension[id] ?? [:]).keys) {
        let was = before.byExtension[id]?[profile] == .pinned, now = after.byExtension[id]?[profile] == .pinned
        guard was != now, let uuid = UUID(uuidString: profile) else { continue }
        let key = Self.pinStampKey(id, uuid)
        if now {
          settings.pinStamps[key] = next
          next += 1
        } else {
          settings.pinStamps[key] = nil
        }
      }
    }
  }

  // MARK: Mutations

  /// Turns an extension on or off in profiles. Turning it off unpins it; turning on one that's on keeps its pin.
  public func setOn(_ id: String, _ on: Bool, inProfiles profiles: [UUID]) {
    var states = self.states
    for profile in profiles {
      let current = states.state(id, in: profile)
      if on, current.isOn { states[id, profile] = current; continue }
      states[id, profile] = on ? .on : .off
    }
    self.states = states
    save()
  }

  /// Pins (turning it on) or unpins an extension in a profile.
  public func setPinned(_ id: String, inProfile profile: UUID, pinned: Bool) {
    var states = self.states
    if pinned {
      states[id, profile] = .pinned
    } else if states.state(id, in: profile) == .pinned {
      states[id, profile] = .on
    }
    self.states = states
    save()
  }

  /// The workspace's profile's pin.
  public func setPinned(_ id: String, in workspace: UUID?, pinned: Bool) {
    setPinned(id, inProfile: profile(of: workspace), pinned: pinned)
  }

  /// Pinned in every profile (a default password manager / ad blocker chosen: pinned to the top bar).
  public func pinEverywhere(_ id: String) {
    var states = self.states
    for profile in profileIDs { states[id, profile] = .pinned }
    self.states = states
    save()
  }

  private func apply(_ target: ExtensionInstallTarget, to id: String) {
    var states = self.states
    for profile in profileIDs {
      switch target {
      case .everywhere: states[id, profile] = .on
      case .off: states[id, profile] = .off
      case .profiles(let on): states[id, profile] = on.contains(profile) ? .on : .off
      }
    }
    self.states = states
    save()
  }

  /// Chrome refused an uninstall, or still lists the extension after it.
  public struct UninstallError: Error, CustomStringConvertible {
    public var description: String
  }

  /// Uninstalls from Chrome (so from every profile); throws when Chrome refused or still lists it (nothing in Dew
  /// changes then). Once gone Dew forgets it was installed (installed again later, it's a new install: its prompt's
  /// choice and, chosen as the default, its pin), and a default password manager / ad blocker goes back to Dew's own.
  /// It leaves the account too, so the other Macs uninstall it (`noteAccountChanges`); its states stay here.
  public func uninstall(_ id: String) async throws {
    // Chrome's list decides, not the call's answer: an error can come with the extension gone (the confirmation dialog
    // answered late), and Chrome may list it a moment longer.
    var failure: (any Error)?
    do { try await controller.uninstall(id) } catch { failure = error }
    for _ in 0..<10 where controller.installed.contains(where: { $0.id == id }) {
      if uninstallPollDelay > .zero { try? await Task.sleep(for: uninstallPollDelay) }
      await controller.refresh()
    }
    reloadInstalled()
    guard !controller.installed.contains(where: { $0.id == id }) else {
      throw UninstallError(description: failure.map { "\($0)" } ?? "still installed")
    }
    settings.knownIDs.removeAll { $0 == id }
    onUninstalled(id)
    Analytics.capture(.extensionRemoved)
    if settings.defaultPasswordManager == id { settings.defaultPasswordManager = ExtensionDefaults.builtIn }
    // Dew's own blocker (uBlock Origin Lite) removed: ads show (Dew's own again would install it again); another
    // blocker: Dew's own takes over.
    if settings.defaultAdBlocker == id {
      settings.defaultAdBlocker = id == ExtensionDefaults.recommendedAdBlockerID ? ExtensionDefaults.off : ExtensionDefaults.builtIn
    }
    pendingTargets[id] = nil
    quietInstalls.remove(id)
    awaitedSigmaOSPlaces = awaitedSigmaOSPlaces.filtered([id], keep: false)
    if newlyInstalledID == id { newlyInstalledID = nil }
    save()
  }

  /// Where an install approved in the Dew prompt (or an import) lands once it completes. `announce`: it becomes `newlyInstalledID` (the
  /// "New extension!" popover, a default's setup); an import's extensions come in quietly.
  /// An install the person asked for (the install prompt, an import) is theirs: a silent install of the same extension
  /// whose pick moved on no longer decides where it lands, and it isn't uninstalled.
  public func expectInstall(_ id: String, target: ExtensionInstallTarget, announce: Bool = true) {
    silentInstalls[id] = nil
    withdrawnInstalls.remove(id)
    setExpected(id, target: target, announce: announce)
  }

  /// An import starts installing `extensions` (`fresh`: not one resumed after a quit). One bringing uBlock Origin Lite
  /// turned on keeps the ad blocker on: at None it's Dew's own again (not when it waits for another blocker's install), so
  /// that copy becomes the blocker when it lands rather than going (`reloadInstalled`); None picked while it downloads
  /// still withdraws it. A resumed run leaves the setting as it is: None may have been picked since. Another blocker stays.
  public func importBrings(_ extensions: [ImportedExtension], fresh: Bool) {
    // Already in (it landed just before a quit that kept its record): nothing to wait for.
    guard ExtensionDefaults.bringsAdBlockerOn(extensions), info(ExtensionDefaults.recommendedAdBlockerID) == nil else { return }
    adBlockerComesWithImport = true
    guard fresh, settings.defaultAdBlocker == ExtensionDefaults.off, pendingDefaults[.adBlocker] == nil else { return }
    pickDefault(ExtensionDefaults.builtIn, kind: .adBlocker)
    adBlockerOnForImport = true
  }

  /// The import's uBlock Origin Lite didn't come in (declined, failed, or its store page opened instead). Turned on from
  /// None only for that copy: None again (Dew's own isn't installed in its place). A pick since then stays.
  public func importedAdBlockerDidNotLand() {
    adBlockerComesWithImport = false
    guard adBlockerOnForImport else { return }
    adBlockerOnForImport = false
    if settings.defaultAdBlocker == ExtensionDefaults.builtIn, pendingDefaults[.adBlocker] == nil {
      setDefaultAdBlocker(ExtensionDefaults.off)
    }
  }

  /// A SigmaOS import's extension places (`SigmaOSImportService.Summary.extensions`), added to this Mac's: each SigmaOS
  /// workspace's places land in the profile of the workspace it became (extensions are per profile), and nothing here
  /// is turned off, unpinned or moved.
  /// - Extensions installed here; before Chrome's first listing, any (that listing drops the ones not installed).
  ///   `awaiting`: the ones the import is installing (`ImportExtensionInstaller`): theirs wait, this run, until each
  ///   comes in (`placeArrivedSigmaOS`), or doesn't (`cancelExpectedInstall`). Any other not installed here goes nowhere.
  /// - On: on in the profile of each workspace SigmaOS had it on in (everywhere: in every one of them). One off here in
  ///   a profile no such workspace is on stays so there. A profile the import made (a workspace with cookies of its own)
  ///   has SigmaOS's set only: the other installed extensions are off there.
  /// - Pinned: each pin SigmaOS showed (pinned everywhere, or in that workspace, and on there) is made in that
  ///   workspace's profile, after the pins already there (`restampPins`). With no workspace placed, a pin SigmaOS showed
  ///   everywhere is made in Personal where it's on. One pinned there already stays where it is.
  /// Returns whether anything changed now.
  @discardableResult
  public func takeSigmaOSPlaces(_ places: SigmaOSExtensionPlaces, awaiting: Set<String> = []) -> Bool {
    let waiting = Set(awaiting.filter { info($0) == nil })
    if !waiting.isEmpty { awaitedSigmaOSPlaces = awaitedSigmaOSPlaces.merging(places.filtered(waiting)) }
    guard mergeSigmaOSPlaces(places.filtered(waiting, keep: false)) else { return false }
    save()
    return true
  }

  /// A SigmaOS import's places waiting for their extensions' installs (`takeSigmaOSPlaces`): this run's only.
  @ObservationIgnored private var awaitedSigmaOSPlaces = SigmaOSExtensionPlaces()
  /// How many awaited extensions came in and were placed (the app follows with Chrome's enable state).
  @ObservationIgnored public private(set) var sigmaOSArrivals = 0

  /// An awaited extension came in (`reloadInstalled`, after its landing target): it lands where SigmaOS had it. On
  /// everywhere there, it stays on everywhere; on in workspaces the import placed, it's on only in their profiles, not in
  /// every profile as an import's other extensions land (unless it's the default password manager or ad blocker, on
  /// everywhere). On only in a workspace the import doesn't place (Workspaces unticked, SigmaOS's Shared with me), it
  /// stays as it landed, as the other browsers' do: on everywhere.
  private func placeArrivedSigmaOS(_ id: String) {
    let places = awaitedSigmaOSPlaces.filtered([id])
    awaitedSigmaOSPlaces = awaitedSigmaOSPlaces.filtered([id], keep: false)
    let homes = Set(places.workspaces.filter { $0.active.contains(id) }.map { ownProfile(of: $0.id) })
    if !places.globalActive.contains(id), !homes.isEmpty, !isDefault(id), !pendingDefaults.values.contains(id) {
      var next = states
      for other in profileIDs where !homes.contains(other) { next[id, other] = .off }
      if next != states { states = next }
    }
    mergeSigmaOSPlaces(places)
    sigmaOSArrivals += 1
  }

  /// `takeSigmaOSPlaces`' merge, unsaved; whether anything changed. Pins are made one at a time, in SigmaOS's order,
  /// each after the pins already there (`restampPins`).
  @discardableResult
  private func mergeSigmaOSPlaces(_ places: SigmaOSExtensionPlaces) -> Bool {
    let listed = isInstalledListCurrent
    func here(_ id: String) -> Bool { !listed || info(id) != nil }
    var next = states
    for place in places.workspaces {
      let home = ownProfile(of: place.id)
      // A profile the import just made for a workspace with cookies of its own has no states (each would read as on):
      // it gets SigmaOS's set, the others off. Personal, and a profile with states, never turn one off.
      if home != BrowserProfile.personalID, !next.byExtension.values.contains(where: { $0[home.uuidString] != nil }) {
        let wanted = Set(places.globalActive + place.active)
        for id in installed.map(\.id) where !wanted.contains(id) && !isDefault(id) { next[id, home] = .off }
      }
      for id in places.globalActive + place.active where here(id) && !next.state(id, in: home).isOn { next[id, home] = .on }
    }
    var changed = next != states
    if changed { states = next }
    func pin(_ id: String, in home: UUID) {
      guard here(id), states.state(id, in: home) != .pinned else { return }
      var pinned = states
      pinned[id, home] = .pinned
      states = pinned
      changed = true
    }
    // Pinned where SigmaOS showed it pinned: on there, and pinned everywhere or in that workspace.
    for place in places.workspaces {
      for id in places.globalPinned + place.pinned where places.globalActive.contains(id) || place.active.contains(id) {
        pin(id, in: ownProfile(of: place.id))
      }
    }
    if places.workspaces.isEmpty {
      for id in places.globalPinned where places.globalActive.contains(id) && states.state(id, in: BrowserProfile.personalID) == .on {
        pin(id, in: BrowserProfile.personalID)
      }
    }
    return changed
  }

  private func setExpected(_ id: String, target: ExtensionInstallTarget, announce: Bool) {
    pendingTargets[id] = target
    if announce { quietInstalls.remove(id) } else { quietInstalls.insert(id) }
  }

  /// Dew installs `id` by itself for the `kind` pick `pick`: on everywhere when it lands, with no "New extension!"
  /// popover, unless the pick moves on first (`pickDefault`).
  public func beginSilentInstall(_ id: String, kind: ExtensionDefaultKind, forPick pick: String) {
    withdrawnInstalls.remove(id)
    setExpected(id, target: .everywhere, announce: false)
    silentInstalls[id] = (kind, pick)
  }

  /// A silent install whose pick moved on (it would land off and go).
  public func isWithdrawn(_ id: String) -> Bool { withdrawnInstalls.contains(id) }

  /// The uninstall of `id`'s withdrawn copy while it runs (it landed after its pick moved on): an install for a pick of
  /// it again waits for it.
  public func withdrawnRemoval(_ id: String) -> Task<Void, Never>? { withdrawnRemovals[id] }

  /// A silent install that reported it didn't come in. Declined ("Don't allow"): forgotten. Failed: kept, since the
  /// engine can still finish it (`DefaultExtensionInstaller`'s late landing), and then it still follows the pick.
  public func silentInstallDidNotLand(_ id: String, declined: Bool) {
    guard declined else { return }
    silentInstalls[id] = nil
    if withdrawnInstalls.remove(id) != nil { cancelExpectedInstall(id) }
  }

  /// Where `id` lands once installed, while its install is expected (`expectInstall`).
  public func expectedTarget(_ id: String) -> ExtensionInstallTarget? { pendingTargets[id] }

  /// An expected install that won't happen (declined, or it failed): a later install of it is an ordinary one.
  public func cancelExpectedInstall(_ id: String) {
    pendingTargets[id] = nil
    quietInstalls.remove(id)
    // A SigmaOS import's places for it go too: installed later, it's an ordinary install.
    awaitedSigmaOSPlaces = awaitedSigmaOSPlaces.filtered([id], keep: false)
    guard pendingDefaults.values.contains(id) else { return }
    for (kind, pending) in pendingDefaults where pending == id { pendingDefaults[kind] = nil }
    save()
  }

  /// A password manager / ad blocker picked as the default (Setup, Settings, the choosers). One that's installed (or
  /// Dew's own, or none) is the default at once; one that isn't waits for its install (`pendingDefaults`) and the
  /// default stays what it was until then, so a declined or abandoned install leaves Dew Keychain filling and saving
  /// (before, the pick switched at once: no password manager at all until it was installed). Returns whether it's the
  /// default now.
  @discardableResult
  public func pickDefault(_ id: String, kind: ExtensionDefaultKind) -> Bool {
    if kind == .adBlocker { adBlockerOnForImport = false }
    if let waiting = pendingDefaults.removeValue(forKey: kind), waiting != id { cancelExpectedInstall(waiting) }
    // A silent install for another pick of this kind is withdrawn (it lands off and goes); one for this pick, picked
    // again before it landed, lands on everywhere again.
    for (installID, install) in silentInstalls where install.kind == kind {
      let forThisPick = install.pick == id || installID == id
      if forThisPick { withdrawnInstalls.remove(installID) } else { withdrawnInstalls.insert(installID) }
      pendingTargets[installID] = forThisPick ? .everywhere : .off
      quietInstalls.insert(installID)
    }
    // Installed, unless it's a withdrawn copy on its way out: that one waits for its install again.
    guard id == ExtensionDefaults.builtIn || id == ExtensionDefaults.off || info(id) != nil && withdrawnRemovals[id] == nil else {
      pendingDefaults[kind] = id
      expectInstall(id, target: .everywhere)
      save()
      return false
    }
    setDefault(id, kind: kind)
    if kind == .adBlocker, id == ExtensionDefaults.off { removeDewAdBlocker() }
    return true
  }

  /// None (show ads): uBlock Origin Lite goes, whoever installed it (Dew, an import, the store); picked again, Dew installs
  /// it again. Off first, so ads show at once, and stay shown if Chrome refuses the uninstall (None again tries again).
  /// One still on its way in lands off and goes (withdrawn above).
  private func removeDewAdBlocker() {
    let id = ExtensionDefaults.recommendedAdBlockerID
    guard adBlockerRemoval == nil, info(id) != nil else { return }
    apply(.off, to: id)
    adBlockerRemoval = Task { [weak self] in
      guard let self else { return }
      do {
        try await uninstall(id)
      } catch {
        Self.log.error("extensions: None couldn't uninstall uBlock Origin Lite: \(String(describing: error), privacy: .public)")
      }
      adBlockerRemoval = nil
    }
  }

  private func setDefault(_ id: String, kind: ExtensionDefaultKind) {
    switch kind {
    case .passwordManager: setDefaultPasswordManager(id)
    case .adBlocker: setDefaultAdBlocker(id)
    }
  }

  public func dismissNewExtension() { newlyInstalledID = nil }

  /// Dew asked about making these the default password manager (`ExtensionSettings.passwordDefaultAsked`).
  public func notePasswordDefaultAsked(_ ids: some Sequence<String>) {
    let new = ids.filter { !settings.passwordDefaultAsked.contains($0) }
    guard !new.isEmpty else { return }
    settings.passwordDefaultAsked += new
    save()
  }

  /// Tests: Dew hasn't asked about `id` (`notePasswordDefaultAsked`).
  public func forgetPasswordDefaultAsked(_ id: String) {
    guard settings.passwordDefaultAsked.contains(id) else { return }
    settings.passwordDefaultAsked.removeAll { $0 == id }
    save()
  }

  /// The person ended a connect card here (`PasswordAppCard.key`, `ExtensionSettings.passwordAppCardDismissed`).
  public func notePasswordAppCardDismissed(_ key: String) {
    guard !settings.passwordAppCardDismissed.contains(key) else { return }
    settings.passwordAppCardDismissed.append(key)
    save()
  }

  /// The clashes between an extension's key and one of Dew's to tell the person about now, remembered as told
  /// (`ExtensionShortcutClashes.toAnnounce`). `loadedProfiles`: the profiles whose keys were read.
  public func takeKeyClashesToAnnounce(_ clashes: [ExtensionShortcutClash], loadedProfiles: Set<String>) -> [ExtensionShortcutClash] {
    let result = ExtensionShortcutClashes.toAnnounce(clashes, announced: settings.announcedKeyClashes, loadedProfiles: loadedProfiles,
                                                     installed: isInstalledListCurrent ? Set(installed.map(\.id)) : nil)
    if result.announced != settings.announcedKeyClashes {
      settings.announcedKeyClashes = result.announced
      save()
    }
    return result.announce
  }

  /// Whether the extension is on in any profile: its keys work somewhere.
  public func isActiveSomewhere(_ id: String) -> Bool { profileIDs.contains { isOn(id, inProfile: $0) } }

  /// Tests: extension `id`'s connect cards may show again (`notePasswordAppCardDismissed`).
  public func forgetPasswordAppCardDismissed(_ id: String) {
    guard settings.passwordAppCardDismissed.contains(where: { $0.hasPrefix("\(id).") }) else { return }
    settings.passwordAppCardDismissed.removeAll { $0.hasPrefix("\(id).") }
    save()
  }

  /// Tests: `id` gone by another Mac's uninstall, or not (`ExtensionSettings.removedByAnotherMac`).
  public func setRemovedByAnotherMac(_ id: String, _ removed: Bool) {
    guard settings.removedByAnotherMac.contains(id) != removed else { return }
    if removed { settings.removedByAnotherMac.append(id) } else { settings.removedByAnotherMac.removeAll { $0 == id } }
    save()
  }

  /// Sets the value as it is; picks go through `pickDefault`.
  public func setDefaultPasswordManager(_ value: String) {
    settings.defaultPasswordManager = value
    save()
  }

  public func setDefaultAdBlocker(_ value: String) {
    settings.defaultAdBlocker = value
    save()
  }

  /// Replaces the defaults and every profile's states at once (E2E state restore, settings import). Call
  /// `syncChromeEnabledState()` afterwards.
  public func replaceSettings(_ newValue: ExtensionSettings, states newStates: ExtensionProfileStates? = nil) {
    settings = newValue
    if let newStates { states = newStates }
    save()
  }

  /// The per-profile states as they are (E2E state snapshot).
  public var profileStates: ExtensionProfileStates { states }

  // MARK: Chrome enable state

  /// Ids Chrome should have enabled in the shared profile: Personal's. Workspace switches don't change it (they did
  /// when extensions were per workspace, and an extension of one workspace lost its content scripts in pages kept open
  /// across a round trip).
  public func chromeEnabledIDs() -> Set<String> {
    Set(installed.map(\.id).filter { isOn($0, inProfile: BrowserProfile.personalID) })
  }

  /// What the last sync got Chrome to have on (nil: none did yet). Recorded only with Chrome's list known and every
  /// change it asked for made: one before the engine's first listing (launch) or with a refused call leaves it, so the
  /// next list change syncs again.
  @ObservationIgnored public private(set) var lastChromeSyncWanted: Set<String>?

  /// Whether Chrome should be synced after its installed list changed: what Dew wants on differs from what the last
  /// sync asked for (the engine's first listing, an install, an uninstall). Not when only Chrome's own state moved: an
  /// extension Chrome turns back off by itself (a damaged copy) would set the two off again and again, as every
  /// `setEnabled` reports a change.
  public var chromeSyncNeededAfterListChange: Bool {
    controller.isInstalledListCurrent && chromeEnabledIDs() != lastChromeSyncWanted
  }

  /// The running sync's number (0: none; -1: handed to the next, which hasn't started yet); the next ones wait for
  /// it, in order.
  @ObservationIgnored private var chromeSyncHolder = 0
  @ObservationIgnored private var chromeSyncCount = 0
  @ObservationIgnored private var chromeSyncWaiters: [CheckedContinuation<Void, Never>] = []
  @ObservationIgnored private var chromeSyncWatchdog: Task<Void, Never>?
  /// How long the next sync waits for one that hasn't finished (a Chrome call that never returns: the management
  /// page's evaluate has no timeout) before it runs anyway.
  @ObservationIgnored var chromeSyncTimeout: Duration = .seconds(10)

  /// Enables/disables extensions in Chrome's shared profile to match Personal (call after changes and installs).
  /// One at a time: two running at once each worked from the list as it was before the other's changes, so the older one
  /// could finish last and leave Chrome matching the states before.
  /// An extension Chrome turned off for new permissions stays off until the user accepts them
  /// (`acceptNewPermissions`): only Chrome's own dialog could turn it on otherwise.
  public func syncChromeEnabledState() async {
    if chromeSyncHolder != 0 { await withCheckedContinuation { chromeSyncWaiters.append($0) } }
    chromeSyncCount += 1
    let sync = chromeSyncCount
    chromeSyncHolder = sync
    chromeSyncWatchdog = Task { [weak self, timeout = chromeSyncTimeout] in
      try? await Task.sleep(for: timeout)
      guard !Task.isCancelled, let self, chromeSyncHolder == sync else { return }
      Self.log.error("extensions: a Chrome enable sync is still running after \(timeout, privacy: .public); the next runs")
      releaseChromeSync(sync)
    }
    defer { releaseChromeSync(sync) }
    let wanted = chromeEnabledIDs()
    let listed = controller.isInstalledListCurrent
    var refused = false
    // An extension Chrome turned off for new permissions is never turned on here (only acceptNewPermissions does).
    let changes = installed.compactMap { info -> (id: String, enabled: Bool)? in
      let shouldEnable = wanted.contains(info.id)
      guard info.isEnabled != shouldEnable, !(info.needsPermissionApproval && !info.isEnabled) else { return nil }
      return (info.id, shouldEnable)
    }
    var changedAny = false
    for (index, change) in changes.enumerated() {
      // Passed over by the watchdog: the rest of this plan is an older one, and the next sync has the list now.
      // (The call in flight when it fired can still land late; stopping it would need canceling Chrome's calls.)
      guard chromeSyncHolder == sync else { return }
      let isLast = index == changes.count - 1
      do {
        try await controller.setEnabled(change.id, enabled: change.enabled, refresh: isLast)
        changedAny = true
      } catch {
        refused = true
        // If the last call failed after earlier deferred calls succeeded, still refresh once so Chrome's state lands.
        if isLast, changedAny, chromeSyncHolder == sync {
          await controller.refresh()
        }
      }
    }
    if chromeSyncHolder == sync {
      let updated = Self.withDisplayNames(controller.installed)
      if updated != installed { installed = updated }
    }
    if listed, !refused { lastChromeSyncWanted = wanted }
  }

  /// Ends `sync`'s turn (once: finishing after its watchdog let the next one run does nothing).
  private func releaseChromeSync(_ sync: Int) {
    guard chromeSyncHolder == sync else { return }
    chromeSyncWatchdog?.cancel()
    chromeSyncWatchdog = nil
    if chromeSyncWaiters.isEmpty {
      chromeSyncHolder = 0
    } else {
      chromeSyncHolder = -1  // handed straight to the next one
      chromeSyncWaiters.removeFirst().resume()
    }
  }

  private static let log = Logger(subsystem: "com.dewbrowser.macos", category: "extensions")

  /// Installed extensions Chrome turned off until the user accepts their new permissions.
  public var needingPermissionApproval: [ExtensionInfo] { installed.filter(\.needsPermissionApproval) }

  /// The user accepted an extension's new permissions: Chrome grants them and turns it on, then Personal's state applies
  /// (off again when it's off in Personal). `activate`: it was in the Off section of `profile` (a click there turns an
  /// extension on in the profile). `version`: the one whose permissions the user saw (refused when it's
  /// another by now).
  public func acceptNewPermissions(_ id: String, version: String? = nil, inProfile profile: UUID, activate: Bool) async throws {
    try await controller.acceptNewPermissions(id, version: version)
    reloadInstalled()
    if activate, !isOn(id, inProfile: profile) { setOn(id, true, inProfiles: [profile]) }
    await syncChromeEnabledState()
  }
}
