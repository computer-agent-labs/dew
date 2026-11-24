import Foundation

/// New-tab setup and positioning. Tabs are plain in-memory objects (no repository).
@MainActor
public struct CreateTabUseCase {
  public init() {}

  /// Where a new page that isn't a subpage goes in its list.
  public enum Placement: Sendable {
    /// After the page it was opened from (`belowTab`, else the page shown) and that page's subpages. From a page above
    /// the hairline (`LockedSection`): `sectionTop`, since a new page isn't locked.
    case nextToOpener
    /// The first place of its list, right under the New Page button: in Main the first under the hairline, in the
    /// split screen the first side page.
    case sectionTop
    /// After the workspace's last page (a New Page made for a folder, which then goes to that folder's end).
    case end
  }

  public struct Request {
    public var workspace: Workspace
    public var url: URL
    public var title: String
    public var overriddenTitle: String?
    public var displayInSideView: Bool
    public var parent: BrowserTab?
    public var placement: Placement
    /// "Keep locked pages on top" (with Classic sidebar on, `LockedSection.isEnabled` false).
    public var orderedLockedTabList: Bool
    /// The previously created tab and the tab it was created under (chains sibling tabs under one parent).
    public var lastCreated: BrowserTab?
    public var lastCreatedBy: BrowserTab?

    public init(workspace: Workspace, url: URL, title: String = "", overriddenTitle: String? = nil,
                displayInSideView: Bool = false, parent: BrowserTab? = nil,
                placement: Placement = .nextToOpener, orderedLockedTabList: Bool = false,
                lastCreated: BrowserTab? = nil, lastCreatedBy: BrowserTab? = nil) {
      self.workspace = workspace; self.url = url; self.title = title; self.overriddenTitle = overriddenTitle
      self.displayInSideView = displayInSideView; self.parent = parent
      self.placement = placement; self.orderedLockedTabList = orderedLockedTabList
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
      } else if request.lastCreatedBy == belowTab, let lastCreated = request.lastCreated, lastCreated.parent === rootParent,
                lastCreated.workspace === request.workspace, !lastCreated.liveState.pendingDeletion,
                lastCreated.displayInSideView == request.displayInSideView {
        // After the page it opened last, while that one is still a subpage of the same page (not moved under another
        // page, made a page of its own or closed since): else right after the page it's opened from.
        belowTab = lastCreated
      }

      newTab.parent = rootParent
    }

    let index = Self.insertionIndex(for: newTab, in: request.workspace, belowTab: belowTab, placement: request.placement,
                                    orderedLockedTabList: request.orderedLockedTabList)
    request.workspace.insertIntoTabs(newTab, at: index)
    return newTab
  }

  /// Index at which a freshly created `newTab` (parent already set, not yet in the list) is inserted.
  public static func insertionIndex(for newTab: BrowserTab, in workspace: Workspace, belowTab: BrowserTab?,
                                    placement: Placement = .nextToOpener, orderedLockedTabList: Bool = false) -> Int {
    guard LockedSection.isEnabled else {
      return classicSidebarIndex(for: newTab, in: workspace, belowTab: belowTab, createLastTab: placement != .nextToOpener,
                            orderedLockedTabList: orderedLockedTabList)
    }
    var index: Int
    let tabsArray = workspace.tabsArray
    if let parent = newTab.parent {
      if let belowTab, let rootIndex = tabsArray.firstIndex(of: belowTab) {
        index = rootIndex + 1
      } else if tabsArray.contains(parent), let end = tabsArray.firstIndex(of: workspace.runEnd(of: parent, excluding: newTab)) {
        // After its run's last page (by identity: a count from the parent's index assumed nothing else sat in it).
        index = end + 1
      } else {
        index = 0
      }
    } else {
      let opener = belowTab ?? workspace.primaryTab
      var placement = placement
      // A page opened from one above the hairline (Open as Page, Duplicate, the page shown): under the button.
      if placement == .nextToOpener, !newTab.displayInSideView, let opener, LockedSection.contains(opener) { placement = .sectionTop }
      switch placement {
      case .sectionTop:
        index = sectionTopIndex(inSide: newTab.displayInSideView, in: workspace)
      case .nextToOpener, .end:
        var rootTab: BrowserTab? = placement == .end ? tabsArray.last : opener
        while let parent = rootTab?.parent { rootTab = parent }
        if let rootTab, tabsArray.contains(rootTab), let end = tabsArray.firstIndex(of: workspace.runEnd(of: rootTab)) {
          index = end + 1
        } else {
          index = 0
        }
      }
    }
    return min(index, tabsArray.count)
  }

  /// The top of Main or Side, where a new page goes with the Locked section on: first under the hairline in Main;
  /// right under the New Side Page button in Side, before the first side page under the split screen's line, else
  /// after its last page. Leaving out `excluded` (a page being put back, `Workspace.put`).
  static func sectionTopIndex(inSide: Bool, in workspace: Workspace,
                              excluding excluded: (BrowserTab) -> Bool = { _ in false }) -> Int {
    let tabsArray = workspace.tabsArray
    guard inSide else { return LockedSection.boundaryIndex(in: workspace, excluding: excluded) }
    let side = tabsArray.indices.filter { tabsArray[$0].displayInSideView && !excluded(tabsArray[$0]) }
    return side.first { !LockedSection.contains(tabsArray[$0]) } ?? side.last.map { $0 + 1 } ?? tabsArray.count
  }

  /// Where a new page goes with Classic sidebar on, as before the Locked section: a New Page (`createLastTab`) after the
  /// workspace's last page, any other after the page it was opened from, or after the last locked page when it's
  /// locked and "Keep locked pages on top" is on.
  static func classicSidebarIndex(for newTab: BrowserTab, in workspace: Workspace, belowTab: BrowserTab?, createLastTab: Bool,
                             orderedLockedTabList: Bool) -> Int {
    var index: Int
    let tabsArray = workspace.tabsArray
    if let parent = newTab.parent {
      if let belowTab,
         let rootTab = belowTab.locked && orderedLockedTabList
          ? tabsArray.last(where: { $0.parent == belowTab.parent && $0.locked })
          : belowTab,
         let rootIndex = tabsArray.firstIndex(of: rootTab) {
        index = rootIndex + 1
      } else if tabsArray.contains(parent), let end = tabsArray.firstIndex(of: workspace.runEnd(of: parent, excluding: newTab)) {
        // After its run's last page (by identity: a count from the parent's index assumed nothing else sat in it).
        index = end + 1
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
        if let rootTab, tabsArray.contains(rootTab), let end = tabsArray.firstIndex(of: workspace.runEnd(of: rootTab)) {
          index = end + 1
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
  /// ⌥⌘↑ / ⌥⌘↓ step past the tiles the active window draws (`SidebarWorkspaces`): another window's "+" placeholder isn't
  /// one of them, or the key would swap with a tile the window doesn't show and seem to do nothing.
  static func regularTiles(in library: BrowserLibrary) -> [Workspace] {
    SidebarWorkspaces.shown(in: library, window: library.currentWorkspace).filter { !$0.isSpecial }
  }

  public static func targetIndexMovingUp(_ workspace: Workspace, in library: BrowserLibrary) -> Int? {
    let list = regularTiles(in: library)
    guard let oldIndexInList = list.firstIndex(of: workspace) else { return nil }
    guard let other = list[..<oldIndexInList].last else { return nil }
    return library.workspacesArray.firstIndex(of: other)
  }

  public static func targetIndexMovingDown(_ workspace: Workspace, in library: BrowserLibrary) -> Int? {
    let list = regularTiles(in: library)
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
  /// The rows that opened pages in `workspace` open them nowhere in particular now; returns those rows, for an Undo to
  /// point back (`reattach`).
  @discardableResult
  public static func detachPagePreferences(for workspace: Workspace, in library: BrowserLibrary) -> [PagePreference] {
    var detached: [PagePreference] = []
    for pref in library.pagePreferencesArray + [library.defaultPagePreference] {
      if case .workspace(let workspaceId) = pref.openInWorkspace, UUID(uuidString: workspaceId) == workspace.id {
        pref.openInWorkspace = nil
        detached.append(pref)
      }
    }
    return detached
  }

  /// Undo of a delete or archive: the rows `detachPagePreferences` let go of open pages in `workspace` again, unless
  /// they were pointed somewhere else meanwhile.
  public static func reattach(_ prefs: [PagePreference], to workspace: Workspace) {
    for pref in prefs where pref.openInWorkspace == nil { pref.openInWorkspace = .workspace(workspaceId: workspace.id.uuidString) }
  }

  public static func fallbackCurrentWorkspace(in library: BrowserLibrary) -> Workspace? {
    library.specialWorkspaces.first { $0.isSharedWithMe }
  }

  public static func archive(_ workspace: Workspace, in library: BrowserLibrary, timestamp: Date = Date()) {
    library.removeFromWorkspaces(workspace)
    library.addToArchivedWorkspaces(workspace)
    workspace.archivedTimestamp = timestamp
    library.onWorkspaceLeft?(workspace.id)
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
    library.onWorkspaceLeft?(workspace.id)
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

/// Where a link from another app opens (Air Traffic): the workspace of the rule it follows (`BrowserLibrary.linkRule(for:)`),
/// else the default row's "Preferred workspace" (Preferences › External links; Shared with me when it's gone), and whether
/// it previews in the mini-window first (`BrowserLibrary.linkPreviewMode`).
@MainActor
public enum OpenInWorkspaceUseCase {
  public struct Plan {
    /// Skip the mini-window: open in the main window, in `targetWorkspace`.
    public let closePopOut: Bool
    public let targetWorkspace: Workspace?
    /// The rule the link follows (nil: none, it goes to the preferred workspace).
    public var rule: LinkRule? = nil
    /// The link has a rule: only such a link moves when it redirects, or when the mini-window goes to another site.
    public var hasSiteRule: Bool { rule != nil }
  }

  public static func externalLinkPlan(for url: URL?, in library: BrowserLibrary?) -> Plan {
    let mode = library?.linkPreviewMode ?? .always
    if let match = library?.linkRule(for: url) {
      return Plan(closePopOut: !mode.previews(hasRule: true), targetWorkspace: match.workspace, rule: match.rule)
    }
    let defaultRow = library?.defaultPagePreference ?? PagePreference.makeBaseDefault()
    var target = library?.workspacesArray.first { $0.isSharedWithMe }
    if case .workspace(let id) = defaultRow.openInWorkspace, let uuid = UUID(uuidString: id),
       let existing = library?.workspacesArray.first(where: { $0.id == uuid }) {
      target = existing
    }
    return Plan(closePopOut: !mode.previews(hasRule: false), targetWorkspace: target)
  }
}
