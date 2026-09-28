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
      changeLog.touchLibrary()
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

  /// Quick, made when it's missing (first launch, an import, another Mac's record) and put back as Dew has it when it isn't
  /// (its name, icon, profile and place are Dew's, the same on every Mac). Recorded.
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

  /// The open workspaces in sort-key order (ties: id), Dew's own last in their fixed order: Quick, then Shared with me
  /// (`Workspace.specialRank`). Recorded.
  func syncWorkspaceOrder() {
    let sorted = workspaces.sorted {
      ($0.specialRank, $0.isSpecial ? 0 : $0.sortKey, $0.id.uuidString) < ($1.specialRank, $1.isSpecial ? 0 : $1.sortKey, $1.id.uuidString)
    }
    guard sorted != workspaces else { return }
    workspaces = sorted
    for ws in sorted { changeLog.touch(ws) }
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

  public func workspace(withID id: UUID) -> Workspace? {
    workspaces.first { $0.id == id } ?? archivedWorkspaces.first { $0.id == id }
  }

  public func tab(withID id: UUID) -> BrowserTab? {
    for ws in workspaces { if let t = ws.tabs.first(where: { $0.id == id }) { return t } }
    return nil
  }

  /// The preference that applies to `url`'s host (www-insensitive), or nil (→ default).
  public func pagePreference(for url: URL?) -> PagePreference? {
    guard let host = PagePreference.normalizedHost(url?.host()) else { return nil }
    return pagePreferences.first { PagePreference.normalizedHost($0.host) == host }
  }
}
