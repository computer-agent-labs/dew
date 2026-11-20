import Foundation

/// Records which model objects changed since the last flush. Every persisted-field setter on `BrowserTab`,
/// `Workspace`, `PageFolder`, `PageDivider`, `PagePreference` and `BrowserLibrary` reports here, item by item; the
/// persistence coordinator drains it once per coalescing window and writes only those rows (write-behind). Whether an
/// item is written or deleted is decided then, from where it is in the graph.
@MainActor
public final class ModelChangeLog {
  public private(set) var dirtyTabs: [ObjectIdentifier: BrowserTab] = [:]
  public private(set) var dirtyWorkspaces: [ObjectIdentifier: Workspace] = [:]
  public private(set) var dirtyFolders: [ObjectIdentifier: PageFolder] = [:]
  public private(set) var dirtyDividers: [ObjectIdentifier: PageDivider] = [:]
  /// Pages that are, or were, applets.
  public private(set) var dirtyApplets: [ObjectIdentifier: BrowserTab] = [:]
  public private(set) var dirtyProfiles: Set<UUID> = []
  public private(set) var dirtySites: [ObjectIdentifier: PagePreference] = [:]
  /// The keys of site rows taken out (`SiteRecord.key(for:)`).
  public private(set) var removedSites: Set<String> = []
  public private(set) var dirtyLinkRules: Set<UUID> = []
  public private(set) var dirtyTweaks: Set<UUID> = []
  /// Shelves' rows (`ShelfItem.id`).
  public private(set) var dirtyBookmarks: Set<String> = []
  /// `SettingKey`s.
  public private(set) var dirtySettings: Set<String> = []
  public private(set) var currentWorkspaceDirty = false
  /// Everything the library holds besides the workspaces is written again, and what it no longer holds deleted (a
  /// whole library swapped in: an import, a cloud session).
  public private(set) var libraryDirty = false
  private var suspended = 0

  /// Called on the first change after a drain (schedule a flush).
  public var onFirstChange: (@MainActor () -> Void)?

  public init() {}

  public var isEmpty: Bool {
    dirtyTabs.isEmpty && dirtyWorkspaces.isEmpty && dirtyFolders.isEmpty && dirtyDividers.isEmpty && dirtyApplets.isEmpty
      && dirtyProfiles.isEmpty && dirtySites.isEmpty && removedSites.isEmpty && dirtyLinkRules.isEmpty && dirtyTweaks.isEmpty && dirtyBookmarks.isEmpty && dirtySettings.isEmpty
      && !currentWorkspaceDirty && !libraryDirty
  }

  private func record(_ change: () -> Void) {
    guard suspended == 0 else { return }
    let wasEmpty = isEmpty
    change()
    if wasEmpty && !isEmpty { onFirstChange?() }
  }

  public func touch(_ tab: BrowserTab) { record { dirtyTabs[ObjectIdentifier(tab)] = tab } }
  public func touch(_ workspace: Workspace) { record { dirtyWorkspaces[ObjectIdentifier(workspace)] = workspace } }
  public func touch(_ folder: PageFolder) { record { dirtyFolders[ObjectIdentifier(folder)] = folder } }
  public func touch(_ divider: PageDivider) { record { dirtyDividers[ObjectIdentifier(divider)] = divider } }
  public func touchApplet(_ tab: BrowserTab) { record { dirtyApplets[ObjectIdentifier(tab)] = tab } }
  public func touchProfile(_ id: UUID) { record { dirtyProfiles.insert(id) } }
  public func touch(_ site: PagePreference) { record { dirtySites[ObjectIdentifier(site)] = site } }
  public func removeSite(key: String) { record { removedSites.insert(key) } }
  public func touchLinkRule(_ id: UUID) { record { dirtyLinkRules.insert(id) } }
  public func touchTweak(_ id: UUID) { record { dirtyTweaks.insert(id) } }
  public func touchBookmark(_ id: String) { record { dirtyBookmarks.insert(id) } }
  public func touchSetting(_ key: String) { record { dirtySettings.insert(key) } }
  public func touchCurrentWorkspace() { record { currentWorkspaceDirty = true } }
  public func touchLibrary() { record { libraryDirty = true } }

  public func withoutRecording(_ body: () -> Void) {
    suspended += 1
    defer { suspended -= 1 }
    body()
  }

  public struct Drained {
    public var tabs: [BrowserTab] = []
    public var workspaces: [Workspace] = []
    public var folders: [PageFolder] = []
    public var dividers: [PageDivider] = []
    public var applets: [BrowserTab] = []
    public var profiles: Set<UUID> = []
    public var sites: [PagePreference] = []
    public var removedSites: Set<String> = []
    public var linkRules: Set<UUID> = []
    public var tweaks: Set<UUID> = []
    public var bookmarks: Set<String> = []
    public var settings: Set<String> = []
    public var currentWorkspace = false
    public var library = false
  }

  /// What a drain took out is changed again: its save didn't go through (`SessionStore`), so the next one writes these
  /// items as they are then. Items changed since stay as they are (the same objects); recorded even inside
  /// `withoutRecording`, which only keeps new changes out.
  public func markChangedAgain(_ d: Drained) {
    let wasEmpty = isEmpty
    for tab in d.tabs { dirtyTabs[ObjectIdentifier(tab)] = tab }
    for workspace in d.workspaces { dirtyWorkspaces[ObjectIdentifier(workspace)] = workspace }
    for folder in d.folders { dirtyFolders[ObjectIdentifier(folder)] = folder }
    for divider in d.dividers { dirtyDividers[ObjectIdentifier(divider)] = divider }
    for tab in d.applets { dirtyApplets[ObjectIdentifier(tab)] = tab }
    dirtyProfiles.formUnion(d.profiles)
    for site in d.sites { dirtySites[ObjectIdentifier(site)] = site }
    removedSites.formUnion(d.removedSites)
    dirtyLinkRules.formUnion(d.linkRules)
    dirtyTweaks.formUnion(d.tweaks)
    dirtyBookmarks.formUnion(d.bookmarks)
    dirtySettings.formUnion(d.settings)
    currentWorkspaceDirty = currentWorkspaceDirty || d.currentWorkspace
    libraryDirty = libraryDirty || d.library
    if wasEmpty && !isEmpty { onFirstChange?() }
  }

  public func drain() -> Drained {
    let d = Drained(tabs: Array(dirtyTabs.values), workspaces: Array(dirtyWorkspaces.values), folders: Array(dirtyFolders.values),
                    dividers: Array(dirtyDividers.values), applets: Array(dirtyApplets.values), profiles: dirtyProfiles,
                    sites: Array(dirtySites.values), removedSites: removedSites, linkRules: dirtyLinkRules, tweaks: dirtyTweaks, bookmarks: dirtyBookmarks, settings: dirtySettings,
                    currentWorkspace: currentWorkspaceDirty, library: libraryDirty)
    dirtyTabs.removeAll(keepingCapacity: true)
    dirtyWorkspaces.removeAll(keepingCapacity: true)
    dirtyFolders.removeAll(keepingCapacity: true)
    dirtyDividers.removeAll(keepingCapacity: true)
    dirtyApplets.removeAll(keepingCapacity: true)
    dirtyProfiles.removeAll(keepingCapacity: true)
    dirtySites.removeAll(keepingCapacity: true)
    removedSites.removeAll(keepingCapacity: true)
    dirtyLinkRules.removeAll(keepingCapacity: true)
    dirtyTweaks.removeAll(keepingCapacity: true)
    dirtyBookmarks.removeAll(keepingCapacity: true)
    dirtySettings.removeAll(keepingCapacity: true)
    currentWorkspaceDirty = false
    libraryDirty = false
    return d
  }
}
