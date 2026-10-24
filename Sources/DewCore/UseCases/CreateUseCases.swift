import Foundation

/// New-tab setup and positioning. Tabs are plain in-memory objects with no repository;
/// no `isApplet` and no collaboration `duplicator`.
@MainActor
public struct CreateTabUseCase {
  public init() {}

  public struct Request {
    public var workspace: Workspace
    public var url: URL
    public var title: String
    public var overriddenTitle: String?
    public var displayInSideView: Bool
    public var parent: BrowserTab?
    public var createLastTab: Bool
    public var orderedLockedTabList: Bool
    /// The previously created tab and the tab it was created under (chains sibling tabs under one parent).
    public var lastCreated: BrowserTab?
    public var lastCreatedBy: BrowserTab?

    public init(workspace: Workspace, url: URL, title: String = "", overriddenTitle: String? = nil,
                displayInSideView: Bool = false, parent: BrowserTab? = nil,
                createLastTab: Bool = false, orderedLockedTabList: Bool = false,
                lastCreated: BrowserTab? = nil, lastCreatedBy: BrowserTab? = nil) {
      self.workspace = workspace; self.url = url; self.title = title; self.overriddenTitle = overriddenTitle
      self.displayInSideView = displayInSideView; self.parent = parent
      self.createLastTab = createLastTab; self.orderedLockedTabList = orderedLockedTabList
      self.lastCreated = lastCreated; self.lastCreatedBy = lastCreatedBy
    }
  }

  /// Creates and positions the tab in its workspace.
  @discardableResult
  public func execute(_ request: Request) -> BrowserTab {
    let newTab = BrowserTab(url: request.url, title: request.title)
    newTab.overriddenTitle = request.overriddenTitle
    newTab.displayInSideView = request.displayInSideView

    var belowTab: BrowserTab? = request.parent
    if let parent = request.parent {
      newTab.parent = parent
      var rootParent = parent
      while let grandparent = rootParent.parent { rootParent = grandparent }

      if rootParent == belowTab {
        belowTab = nil
      } else if request.lastCreatedBy == belowTab, let lastCreated = request.lastCreated {
        belowTab = lastCreated
      }

      newTab.parent = rootParent
    }

    let index = Self.insertionIndex(for: newTab, in: request.workspace, belowTab: belowTab,
                                    createLastTab: request.createLastTab, orderedLockedTabList: request.orderedLockedTabList)
    request.workspace.insertIntoTabs(newTab, at: index)
    return newTab
  }

  /// Index at which a freshly created `newTab` (parent already set, not yet in the list) is inserted.
  public static func insertionIndex(for newTab: BrowserTab, in workspace: Workspace, belowTab: BrowserTab?,
                                    createLastTab: Bool, orderedLockedTabList: Bool) -> Int {
    var index: Int
    let tabsArray = workspace.tabsArray
    if let parent = newTab.parent {
      if let belowTab,
         let rootTab = belowTab.locked && orderedLockedTabList
          ? tabsArray.last(where: { $0.parent == belowTab.parent && $0.locked })
          : belowTab,
         let rootIndex = tabsArray.firstIndex(of: rootTab) {
        index = rootIndex + 1
      } else if let parentIndex = tabsArray.firstIndex(of: parent) {
        index = parentIndex + parent.childTabs.filter { !$0.liveState.pendingDeletion }.count
      } else {
        index = 0
      }
    } else {
      if let topTab = belowTab ?? workspace.primaryTab {
        var rootTab: BrowserTab? = createLastTab
          ? tabsArray.last
          : topTab.locked && orderedLockedTabList
            ? tabsArray.last { $0.parent == nil && $0.locked }
            : topTab
        while let parent = rootTab?.parent { rootTab = parent }
        if let rootTab, let rootTabIndex = tabsArray.firstIndex(of: rootTab) {
          index = rootTabIndex + rootTab.childTabs.filter { !$0.liveState.pendingDeletion }.count + 1
        } else {
          index = 0
        }
      } else {
        index = 0
      }
    }
    return min(index, tabsArray.count)
  }
}

/// Workspace creation and positioning (after the last regular visible workspace).
@MainActor
public struct CreateWorkspaceUseCase {
  public init() {}

  public struct Request {
    public var library: BrowserLibrary
    public var title: String
    public var tabs: [BrowserTab]
    public var icon: String
    public var iconURL: URL?
    /// A profile of its own (keyed by the workspace's id) instead of the default one.
    public var ownProfile: Bool
    /// Its profile; nil: the default one (`BrowserLibrary.defaultProfileID`). `BrowserProfile.personalID` for Personal.
    public var profileID: UUID?
    public var isPrivate: Bool
    /// Incognito only: it closes once its last page goes (`Workspace.closesWhenEmpty`).
    public var closesWhenEmpty: Bool
    public init(library: BrowserLibrary, title: String, tabs: [BrowserTab] = [], icon: String, iconURL: URL? = nil,
                ownProfile: Bool = false, profileID: UUID? = nil, isPrivate: Bool = false, closesWhenEmpty: Bool = false) {
      self.library = library; self.title = title; self.tabs = tabs; self.icon = icon; self.iconURL = iconURL
      self.ownProfile = ownProfile; self.profileID = profileID; self.isPrivate = isPrivate; self.closesWhenEmpty = closesWhenEmpty
    }
  }

  /// A new workspace is on the profile asked for, else on the profile of the pages it's made with (moved there, dropped on
  /// "+": they keep their sign-ins), else on the default one (an incognito one too: its profile once Incognito is off).
  @discardableResult
  public func execute(_ request: Request) -> Workspace {
    let ws = Workspace(title: request.title, icon: request.icon)
    ws.iconURL = request.iconURL
    let source = request.tabs.first?.workspace.flatMap { $0.isPrivate ? nil : $0 }
    ws.profileID = request.profileID ?? source.map { $0.profileID ?? BrowserProfile.personalID } ?? request.library.defaultProfile.id
    if !request.isPrivate && request.ownProfile && ws.profileID == nil { ws.profileID = ws.id }
    ws.isPrivate = request.isPrivate
    ws.closesWhenEmpty = request.isPrivate && request.closesWhenEmpty
    request.library.insertIntoWorkspaces(ws, at: Self.insertionIndex(in: request.library))
    if !request.tabs.isEmpty { ws.insertIntoTabs(request.tabs, at: 0) }
    return ws
  }

  public static func insertionIndex(in library: BrowserLibrary) -> Int {
    library.regularVisibleWorkspaces.last.flatMap { library.workspacesArray.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
  }
}

/// Workspace reorder index math.
@MainActor
public enum MoveWorkspaceUseCase {
  public static func targetIndexMovingUp(_ workspace: Workspace, in library: BrowserLibrary) -> Int? {
    let list = library.regularVisibleWorkspaces
    guard let oldIndexInList = list.firstIndex(of: workspace) else { return nil }
    guard let other = list[..<oldIndexInList].last else { return nil }
    return library.workspacesArray.firstIndex(of: other)
  }

  public static func targetIndexMovingDown(_ workspace: Workspace, in library: BrowserLibrary) -> Int? {
    let list = library.regularVisibleWorkspaces
    guard let oldIndexInList = list.firstIndex(of: workspace) else { return nil }
    guard let other = list[(oldIndexInList + 1)...].first else { return nil }
    return library.workspacesArray.firstIndex(of: other)
  }

  public static func adjustedIndex(moving workspace: Workspace, relativeTo other: Workspace, isAbove: Bool,
                                   in library: BrowserLibrary) -> (oldIndex: Int, newIndex: Int)? {
    guard workspace != other else { return nil }
    let list = library.workspacesArray
    guard let oldIndex = list.firstIndex(of: workspace), var newIndex = list.firstIndex(of: other) else { return nil }
    if isAbove {
      if newIndex > oldIndex { newIndex -= 1 }
    } else {
      if newIndex < oldIndex { newIndex += 1 }
    }
    return (oldIndex, newIndex)
  }
}

/// Archive / unarchive / delete graph mutations and undo index math.
@MainActor
public enum WorkspaceArchivalUseCase {
  public static func detachPagePreferences(for workspace: Workspace, in library: BrowserLibrary) {
    for pref in library.pagePreferencesArray + [library.defaultPagePreference] {
      if case .workspace(let workspaceId) = pref.openInWorkspace, UUID(uuidString: workspaceId) == workspace.id {
        pref.openInWorkspace = nil
      }
    }
  }

  public static func fallbackCurrentWorkspace(in library: BrowserLibrary) -> Workspace? {
    library.specialWorkspaces.first { $0.isSharedWithMe }
  }

  public static func archive(_ workspace: Workspace, in library: BrowserLibrary, timestamp: Date = Date()) {
    library.removeFromWorkspaces(workspace)
    library.addToArchivedWorkspaces(workspace)
    workspace.archivedTimestamp = timestamp
  }

  public static func unarchive(_ workspace: Workspace, in library: BrowserLibrary) {
    workspace.archivedTimestamp = nil
    library.removeFromArchivedWorkspaces(workspace)
    library.insertIntoWorkspaces(workspace, at: library.regularVisibleWorkspaces.count)
  }

  public static func remove(_ workspace: Workspace, from library: BrowserLibrary) {
    if workspace.archivedTimestamp != nil {
      library.removeFromArchivedWorkspaces(workspace)
    } else {
      library.removeFromWorkspaces(workspace)
    }
  }

  public static func restoreIndex(forOriginalIndex originalIndex: Int, in library: BrowserLibrary) -> Int {
    min(originalIndex, library.regularVisibleWorkspaces.count)
  }

  public static func restoreArchived(_ workspace: Workspace, in library: BrowserLibrary, originalIndex: Int) {
    workspace.archivedTimestamp = nil
    library.removeFromArchivedWorkspaces(workspace)
    library.insertIntoWorkspaces(workspace, at: restoreIndex(forOriginalIndex: originalIndex, in: library))
  }
}

/// "Open links from this host in workspace X" decision.
@MainActor
public enum OpenInWorkspaceUseCase {
  public struct Plan {
    public let closePopOut: Bool
    public let targetWorkspace: Workspace?
    /// The profile whose sites have the link when it has no workspace to open it in yet: the caller makes one
    /// (`BrowserActions.createWorkspace(onProfile:)`).
    public var profileWithoutWorkspace: BrowserProfile? = nil
    /// The site has a rule of its own (its row names a workspace, or a profile's sites have it), not just the default
    /// row's: only such a site moves a redirected link.
    public var hasSiteRule = false
  }

  public static func plan(for url: URL?, in library: BrowserLibrary?) -> Plan {
    var target: Workspace? = library?.workspacesArray.first { $0.isSharedWithMe }
    let host = PagePreference.normalizedHost(url?.host()) ?? ""
    let found = library?.pagePreferencesArray.first { PagePreference.normalizedHost($0.host) == host }
      ?? library?.defaultPagePreference ?? PagePreference.makeBaseDefault()

    var closePopOut = false
    if let openIn = found.openInWorkspace {
      if (found.popOutSetting ?? library?.defaultPagePreference.popOutSetting ?? .on) == .off { closePopOut = true }
      switch openIn {
      case .sharedWithMe: break
      case .workspace(let workspaceId):
        if let existing = library?.workspacesArray.first(where: { $0.id.uuidString == workspaceId }) { target = existing }
      }
    }
    return Plan(closePopOut: closePopOut, targetWorkspace: target)
  }
}

extension OpenInWorkspaceUseCase {
  public static func plan(for tab: BrowserTab, in library: BrowserLibrary?) -> Plan { plan(for: tab.url, in: library) }

  /// A link opened from another app: the site's row, else the default row
  /// (Preferences › External links) decides — each setting falling back to the default row on its own: mini-window
  /// unless "Preview links in mini-window" / "Open in mini-window" is off, in the chosen workspace (Shared with me when
  /// it no longer exists). A site a profile always opens in (`BrowserProfile.sites`) goes to a workspace on that profile
  /// instead, unless the site's own row picks a workspace. `plan(for:in:)` keeps the redirect rule, which only looks at
  /// a row naming a workspace.
  public static func externalLinkPlan(for url: URL?, in library: BrowserLibrary?) -> Plan {
    let host = PagePreference.normalizedHost(url?.host()) ?? ""
    let defaultRow = library?.defaultPagePreference ?? PagePreference.makeBaseDefault()
    let siteRow = library?.pagePreferencesArray.first { PagePreference.normalizedHost($0.host) == host }
    let row = siteRow ?? defaultRow
    let popOut = row.popOutSetting ?? defaultRow.popOutSetting ?? .on
    if siteRow?.openInWorkspace == nil, let library, let scheme = url?.scheme?.lowercased(), scheme == "http" || scheme == "https",
       let profile = library.profile(forHost: url?.host()) {
      let target = library.workspaceToOpen(on: profile)
      return Plan(closePopOut: popOut == .off, targetWorkspace: target, profileWithoutWorkspace: target == nil ? profile : nil,
                  hasSiteRule: true)
    }
    var target = library?.workspacesArray.first { $0.isSharedWithMe }
    if case .workspace(let id) = row.openInWorkspace ?? defaultRow.openInWorkspace,
       let existing = library?.workspacesArray.first(where: { $0.id.uuidString == id }) {
      target = existing
    }
    return Plan(closePopOut: popOut == .off, targetWorkspace: target, hasSiteRule: siteRow?.openInWorkspace != nil)
  }
}
