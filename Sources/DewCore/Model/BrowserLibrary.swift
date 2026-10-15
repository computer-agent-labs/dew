import Foundation
import Observation

/// The root of the object graph: ordered workspaces, archived
/// workspaces, the current workspace and site preferences. Local-first: there is exactly one library
/// per profile directory.
@MainActor
@Observable
public final class BrowserLibrary {
  /// Ordered; invariant: regular workspaces come before special ones.
  public private(set) var workspaces: [Workspace] = []
  public private(set) var archivedWorkspaces: [Workspace] = []
  public var currentWorkspace: Workspace? {
    didSet {
      guard oldValue !== currentWorkspace else { return }
      workspaceSwitchCount &+= 1
      changeLog.touchCurrentWorkspace()
    }
  }
  /// Counts the changes of `currentWorkspace` (UI state that lasts until the next workspace switch).
  public private(set) var workspaceSwitchCount = 0
  public private(set) var pagePreferences: [PagePreference] = []
  public var defaultPagePreference: PagePreference = .makeBaseDefault() {
    didSet {
      guard oldValue !== defaultPagePreference else { return }
      if oldValue.library === self { oldValue.library = nil }
      defaultPagePreference.library = self
      changeLog.touch(defaultPagePreference)
    }
  }
  public var globalPinnedExtensionIds: [String] = [] {
    didSet { if oldValue != globalPinnedExtensionIds { changeLog.touchSetting(SettingKey.globalPinnedExtensionIds) } }
  }

  /// Applets (request, 2026-09-30): up to `maxApplets` pages pinned above a workspace's pages, one set per
  /// `AppletScope` (the shared profile's, and each Separate Profiles workspace's own). Ordered; each applet belongs to no
  /// workspace (`BrowserTab.appletLibrary`).
  public private(set) var appletSets: [AppletScope: [BrowserTab]] = [:]
  public nonisolated static let maxApplets = 6
  /// The applet shown in the main pane instead of the current workspace's main page (not persisted; a workspace
  /// switch or going to a page ends it).
  public var activeApplet: BrowserTab?

  /// Shelves (`ShelfItem`): every bookmark and folder, by id. Changed through
  /// `BrowserLibrary+Shelves.swift`.
  public internal(set) var shelfItems: [String: ShelfItem] = [:]
  /// `shelfItems` by folder, in order (`BrowserLibrary+Shelves.swift`): built when first asked for, then kept up to date
  /// item by item (`storeShelfItem`).
  @ObservationIgnored var shelfIndexCache: [String: [ShelfItem]]?

  @ObservationIgnored public let changeLog: ModelChangeLog

  public init(changeLog: ModelChangeLog = ModelChangeLog()) {
    self.changeLog = changeLog
    defaultPagePreference.library = self
  }

  // MARK: Workspace list access

  public var workspacesArray: [Workspace] { workspaces }
  public var archivedWorkspacesArray: [Workspace] { archivedWorkspaces }
  public var pagePreferencesArray: [PagePreference] { pagePreferences }

  public func insertIntoWorkspaces(_ workspace: Workspace, at index: Int) {
    let wasAttached = contains(workspace)
    if let existing = workspaces.firstIndex(of: workspace) { workspaces.remove(at: existing) }
    archivedWorkspaces.removeAll { $0 === workspace }
    let i = min(max(0, index), workspaces.count)
    workspaces.insert(workspace, at: i)
    if !wasAttached { attach(workspace) }
    let lower = i > 0 ? workspaces[i - 1].sortKey : nil
    let upper = i + 1 < workspaces.count ? workspaces[i + 1].sortKey : nil
    if let key = SortKey.between(lower, upper) {
      workspace.sortKey = key
    } else {
      for (ws, key) in zip(workspaces, SortKey.spaced(count: workspaces.count)) { ws.sortKey = key; changeLog.touch(ws) }
    }
    changeLog.touch(workspace)
  }

  public func addToWorkspaces(_ workspace: Workspace) { insertIntoWorkspaces(workspace, at: workspaces.count) }

  public func removeFromWorkspaces(_ workspace: Workspace) {
    guard let i = workspaces.firstIndex(of: workspace) else { return }
    workspaces.remove(at: i)
    changeLog.touch(workspace)
    if !archivedWorkspaces.contains(workspace) { detach(workspace) }
  }

  public func addToArchivedWorkspaces(_ workspace: Workspace) {
    guard !archivedWorkspaces.contains(workspace) else { return }
    let wasAttached = contains(workspace)
    archivedWorkspaces.append(workspace)
    if !wasAttached { attach(workspace) }
    changeLog.touch(workspace)
  }

  public func removeFromArchivedWorkspaces(_ workspace: Workspace) {
    guard let i = archivedWorkspaces.firstIndex(of: workspace) else { return }
    archivedWorkspaces.remove(at: i)
    changeLog.touch(workspace)
    if !workspaces.contains(workspace) { detach(workspace) }
  }

  /// How many quick workspaces from before Quick was one inbox this launch's load kept as ordinary workspaces
  /// (`SessionStore.settleLegacyQuickWorkspaces`): the app says so once. Saved as ordinary, they
  /// aren't counted again.
  public var promotedLegacyQuickWorkspaces = 0

  /// Quick, made when it's missing (first launch, an import, another Mac's record) and put back as Dew has it when it isn't
  /// (its name, icon and place are Dew's, the same on every Mac). Recorded.
  @discardableResult
  public func ensureQuick() -> Workspace {
    let ws = workspaces.first(where: \.isQuick) ?? archivedWorkspaces.first(where: \.isQuick) ?? Workspace(id: Workspace.quickWorkspaceId)
    if ws.title != Workspace.quickTitle { ws.title = Workspace.quickTitle }
    if ws.icon != Workspace.quickIcon { ws.icon = Workspace.quickIcon }
    if ws.iconURL != nil { ws.iconURL = nil }
    if ws.isPrivate { ws.isPrivate = false }
    if ws.closesWhenEmpty { ws.closesWhenEmpty = false }
    if ws.archivedTimestamp != nil { ws.archivedTimestamp = nil }
    removeFromArchivedWorkspaces(ws)
    if !workspaces.contains(ws) { addToWorkspaces(ws) }
    syncWorkspaceOrder()
    return ws
  }

  /// Sends these workspaces' records again as this Mac has them, with the next changes (live sync, after another Mac's
  /// were applied: `LiveSyncApplySummary.republish`).
  public func republish(_ ids: Set<UUID>) {
    for id in ids { if let ws = workspace(withID: id) { changeLog.touch(ws) } }
  }

  /// Live sync: the open workspaces in sort-key order (ties: id), Dew's own last in their fixed order: Quick, then Shared
  /// with me (`Workspace.specialRank`). Recorded.
  func syncWorkspaceOrder() {
    let sorted = workspaces.sorted {
      ($0.specialRank, $0.isSpecial ? 0 : $0.sortKey, $0.id.uuidString) < ($1.specialRank, $1.isSpecial ? 0 : $1.sortKey, $1.id.uuidString)
    }
    guard sorted != workspaces else { return }
    workspaces = sorted
    for ws in sorted { changeLog.touch(ws) }
  }

  /// Another Mac's place for an applet in its set (live sync).
  func setAppletOrder(_ tab: BrowserTab, sortKey: Double) {
    guard let scope = tab.appletScope, var set = appletSets[scope], tab.sortKey != sortKey else { return }
    tab.sortKey = sortKey
    set.sort { ($0.sortKey, $0.id.uuidString) < ($1.sortKey, $1.id.uuidString) }
    appletSets[scope] = set
    changeLog.touchApplet(tab)
  }

  // MARK: Applets

  public func applets(in scope: AppletScope) -> [BrowserTab] { appletSets[scope] ?? [] }

  /// The applets `workspace` shows (the shared set's for a private one).
  public func applets(for workspace: Workspace?) -> [BrowserTab] {
    workspace.map { applets(in: $0.appletScope) } ?? []
  }

  /// Every applet of every set.
  public var allApplets: [BrowserTab] { appletSets.values.flatMap { $0 } }

  /// Inserts `tab` (out of any workspace) into `scope`'s set at `index` (clamped). No-op when full or already an applet.
  public func insertApplet(_ tab: BrowserTab, in scope: AppletScope, at index: Int? = nil) {
    var set = applets(in: scope)
    guard set.count < Self.maxApplets, !tab.isApplet, tab.workspace == nil else { return }
    let i = min(max(0, index ?? set.count), set.count)
    set.insert(tab, at: i)
    appletSets[scope] = set
    tab.appletScope = scope
    tab.appletLibrary = self
    placeApplet(at: i, in: scope)
    changeLog.touchApplet(tab)
  }

  /// Moves an applet to `index` (clamped) of its own set; the others shift along.
  public func moveApplet(_ tab: BrowserTab, to index: Int) {
    guard let scope = tab.appletScope, var set = appletSets[scope], let from = set.firstIndex(of: tab) else { return }
    let to = min(max(0, index), set.count - 1)
    guard to != from else { return }
    set.remove(at: from)
    set.insert(tab, at: to)
    appletSets[scope] = set
    placeApplet(at: to, in: scope)
    changeLog.touchApplet(tab)
  }

  public func removeApplet(_ tab: BrowserTab) {
    guard let scope = tab.appletScope, var set = appletSets[scope], let i = set.firstIndex(of: tab) else { return }
    changeLog.touchApplet(tab)
    set.remove(at: i)
    appletSets[scope] = set.isEmpty ? nil : set
    tab.appletLibrary = nil
    tab.appletScope = nil
    if activeApplet === tab { activeApplet = nil }
  }

  /// The applet at `index` of `scope`'s set gets a place between its neighbours (all of them new places when there's no
  /// room left between them).
  private func placeApplet(at index: Int, in scope: AppletScope) {
    let set = applets(in: scope)
    let lower = index > 0 ? set[index - 1].sortKey : nil
    let upper = index + 1 < set.count ? set[index + 1].sortKey : nil
    if let key = SortKey.between(lower, upper) {
      set[index].sortKey = key
    } else {
      for (tab, key) in zip(set, SortKey.spaced(count: set.count)) {
        tab.sortKey = key
        changeLog.touchApplet(tab)
      }
    }
  }

  /// Restores the applets without recording changes (session restore).
  public func restoreApplets(_ sets: [AppletScope: [BrowserTab]]) {
    for tab in allApplets { tab.appletLibrary = nil; tab.appletScope = nil }
    appletSets = [:]
    for (scope, tabs) in sets where !tabs.isEmpty {
      let kept = Array(tabs.prefix(Self.maxApplets))
      appletSets[scope] = kept
      for tab in kept { tab.appletScope = scope; tab.appletLibrary = self }
    }
    if let active = activeApplet, !active.isApplet { activeApplet = nil }
  }

  public func addPagePreference(_ preference: PagePreference) {
    pagePreferences.append(preference)
    preference.library = self
    changeLog.touch(preference)
  }

  public func removePagePreference(_ preference: PagePreference) {
    guard pagePreferences.contains(where: { $0 === preference }) else { return }
    pagePreferences.removeAll { $0 === preference }
    if preference.library === self { preference.library = nil }
    changeLog.removeSite(key: SiteRecord.key(for: preference.host))
  }

  /// Rebuilds the graph without recording changes (session restore / import).
  public func restore(workspaces: [Workspace], archived: [Workspace], current: Workspace?, pagePreferences: [PagePreference]) {
    self.workspaces = workspaces
    self.archivedWorkspaces = archived
    for ws in workspaces + archived { ws.library = self }
    for p in self.pagePreferences where p.library === self { p.library = nil }
    self.pagePreferences = pagePreferences
    for p in pagePreferences { p.library = self }
    changeLog.withoutRecording { self.currentWorkspace = current }
  }

  private func attach(_ workspace: Workspace) {
    workspace.library = self
    for tab in workspace.tabs { changeLog.touch(tab) }
  }

  private func detach(_ workspace: Workspace) {
    // Keep `library` so undo can re-insert; the change log decides deletion from list membership.
    changeLog.touch(workspace)
  }

  public func contains(_ workspace: Workspace) -> Bool {
    workspaces.contains(workspace) || archivedWorkspaces.contains(workspace)
  }

  // MARK: Derived lists

  /// The sidebar's workspaces: every open one (none hides).
  public var visibleWorkspaces: [Workspace] { workspaces }
  public var regularVisibleWorkspaces: [Workspace] { workspaces.filter { !$0.isSpecial } }
  public var specialWorkspaces: [Workspace] { workspaces.filter { $0.isSpecial } }

  /// All tabs in workspace-then-tab order.
  public var allTabs: [BrowserTab] { workspaces.flatMap(\.tabs) }
  /// The pages of open and archived workspaces (an archived incognito workspace's are private too).
  public var allTabsIncludingArchived: [BrowserTab] { allTabs + archivedWorkspaces.flatMap(\.tabs) }

  public func workspace(withID id: UUID) -> Workspace? {
    workspaces.first { $0.id == id } ?? archivedWorkspaces.first { $0.id == id }
  }

  /// A page of a workspace, or an applet.
  public func tab(withID id: UUID) -> BrowserTab? {
    for ws in workspaces { if let t = ws.tabs.first(where: { $0.id == id }) { return t } }
    for set in appletSets.values { if let t = set.first(where: { $0.id == id }) { return t } }
    return nil
  }

  /// The preference that applies to `url`'s host (www-insensitive), or nil (→ default).
  public func pagePreference(for url: URL?) -> PagePreference? {
    guard let host = PagePreference.normalizedHost(url?.host()) else { return nil }
    return pagePreferences.first { PagePreference.normalizedHost($0.host) == host }
  }

  /// Site settings changed on private pages (`PrivateSitePreferenceStore`): kept until quit, never saved or synced
  /// (they aren't in `pagePreferences`), and read by private pages only, before the saved ones.
  @ObservationIgnored public private(set) var privatePagePreferences: [PagePreference] = []

  public func addPrivatePagePreference(_ preference: PagePreference) { privatePagePreferences.append(preference) }
  public func removePrivatePagePreference(_ preference: PagePreference) { privatePagePreferences.removeAll { $0 === preference } }

  /// `pagePreference(for:)` for a page, private or not: a private page's own settings first.
  public func pagePreference(for url: URL?, isPrivate: Bool) -> PagePreference? {
    if isPrivate, let host = PagePreference.normalizedHost(url?.host()),
       let own = privatePagePreferences.first(where: { PagePreference.normalizedHost($0.host) == host }) {
      return own
    }
    return pagePreference(for: url)
  }
}
