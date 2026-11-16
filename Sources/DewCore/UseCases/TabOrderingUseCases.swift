import Foundation

/// "Locked tabs first" ordering within a parent group.
@MainActor
public enum LockedTabOrdering {
  /// Where `tab` must move so locked tabs stay ahead of unlocked ones in its parent group, or nil. The group is the
  /// page's siblings in its own section (main, side): the target is always one of them or their
  /// subpages (measuring from the whole list sent a subpage unlocked below locked siblings after the workspace's last
  /// page, where it showed as that page's subpage).
  public static func reorderTarget(for tab: BrowserTab, orderedLockedTabList: Bool) -> (tab: BrowserTab, isAbove: Bool)? {
    guard orderedLockedTabList else { return nil }
    guard let workspace = tab.workspace else { return nil }

    let tabsArray = workspace.tabsArray
    let section = workspace.tabList(for: tab)
    let tabListToOrder = section.filter { $0.parent == tab.parent && !$0.liveState.pendingDeletion }
    guard let currentIndex = tabListToOrder.firstIndex(of: tab) else { return nil }
    let firstUnlockedTabIndex = tabListToOrder.firstIndex { !$0.locked && $0 != tab } ?? tabListToOrder.count

    if tab.locked {
      guard currentIndex > firstUnlockedTabIndex else { return nil }
      return (tabListToOrder[firstUnlockedTabIndex], true)
    }
    guard currentIndex < firstUnlockedTabIndex - 1 else { return nil }
    // Below the last locked sibling and the subpages right after it.
    let lastLockedTab = tabListToOrder[firstUnlockedTabIndex - 1]
    guard let lastLockedIndex = tabsArray.firstIndex(of: lastLockedTab) else { return nil }
    let subpages = tabsArray[(lastLockedIndex + 1)...].prefix { $0.parent == lastLockedTab }
    return (subpages.last ?? lastLockedTab, false)
  }

  /// "Organize my locked pages": the workspace's list
  /// with every sibling group ordered locked first (each page followed by its subpages, recursively; order kept
  /// otherwise). Pages whose parent isn't in the list keep their place at the end (never dropped
  /// from the workspace).
  public static func lockedFirstOrder(_ tabs: [BrowserTab]) -> [BrowserTab] {
    func sorted(_ group: [BrowserTab], parent: BrowserTab?) -> [BrowserTab] {
      var locked: [BrowserTab] = []
      var unlocked: [BrowserTab] = []
      for tab in group where tab.parent === parent {
        let children = tabs.filter { $0.parent === tab }
        let subtree = [tab] + (children.isEmpty ? [] : sorted(children, parent: tab))
        if tab.locked { locked += subtree } else { unlocked += subtree }
      }
      return locked + unlocked
    }
    let result = sorted(tabs, parent: nil)
    let placed = Set(result.map(ObjectIdentifier.init))
    return result + tabs.filter { !placed.contains(ObjectIdentifier($0)) }
  }
}

/// Focus decision after closing a tab.
@MainActor
public enum TabRemovalSelection {
  /// Whether `tab` is the last in its relevant list (siblings for a subtab; primary/secondary list
  /// otherwise, accounting for a collapsed trailing subtree). Last ⇒ focus the previous tab; else the next.
  public static func removedTabIsLast(_ tab: BrowserTab, in workspace: Workspace) -> Bool {
    let primary = !tab.displayInSideView
    if let parent = tab.parent {
      let childTabs = workspace.tabsArray.filter { $0.parent == parent }
      return childTabs.last == tab
    } else {
      let tabsArray = primary ? workspace.primaryTabs : workspace.secondaryTabs
      var isLast = tabsArray.last == tab
      let children = tab.childTabs.filter { !$0.liveState.pendingDeletion }
      if tab.collapseChildren && !children.isEmpty {
        isLast = tabsArray.dropLast(children.count).last == tab
      }
      return isLast
    }
  }
}

/// Ordered subtree capture and undo reinsertion math for "Mark as done".
@MainActor
public enum TabRemovalUseCase {
  /// The tab's children in workspace order (children not in the workspace are skipped).
  public static func orderedChildren(of tab: BrowserTab, in workspace: Workspace) -> [BrowserTab] {
    tab.childTabs.compactMap { child -> (Int, BrowserTab)? in
      guard let index = workspace.tabsArray.firstIndex(of: child) else { return nil }
      return (index, child)
    }.sorted { $0.0 < $1.0 }.map { $0.1 }
  }

  /// Where an undone removal re-inserts the tab, computed at undo time.
  public static func undoRestoreIndex(for tab: BrowserTab, in workspace: Workspace, removedIndex: Int, parentDeltaIndex: Int?) -> Int {
    var newIndex: Int
    if let parent = tab.parent, let parentDeltaIndex, let parentIndex = workspace.tabsArray.firstIndex(of: parent) {
      let survivors = parent.childTabs.filter { !$0.liveState.pendingDeletion }.count
      newIndex = parentIndex + min(survivors + 1, parentDeltaIndex)
    } else {
      newIndex = removedIndex
    }
    return min(max(0, newIndex), workspace.tabsArray.count)
  }

  /// Re-inserts the captured subtree (reversed, so order survives insertion at one index) and the tab. `removed` are the
  /// children that went with the page (`BrowserActions.removingTab`: the unlocked ones of its pane): they are pages
  /// again. The others were only detached (the other pane's, locked ones): they're re-attached while they are still
  /// loose pages of this workspace; one marked as done, moved to another workspace or made another page's subpage since
  /// stays where it is (an undo out of order, Reopen closed page, would take that later move back). Which is
  /// which was read off the child ("in Side or locked: detached"), so a Side page's Side subpages came back still
  /// pending deletion, in the list but with no browser to load.
  public static func restoreSubtree(_ children: [BrowserTab], removed: [BrowserTab], and tab: BrowserTab, in workspace: Workspace,
                                    at newIndex: Int) {
    for child in children.reversed() {
      guard removed.contains(where: { $0 === child }) else {
        guard !child.liveState.pendingDeletion, child.workspace === workspace, child.parent == nil else { continue }
        workspace.removeFromTabs(child)
        workspace.insertIntoTabs(child, at: newIndex)
        child.parent = tab
        continue
      }
      child.liveState.pendingDeletion = false
      workspace.insertIntoTabs(child, at: newIndex)
    }
    tab.liveState.pendingDeletion = false
    workspace.insertIntoTabs(tab, at: newIndex)
  }
}

/// Lock/unlock selection filter.
@MainActor
public enum TabLockingUseCase {
  public static func selectionToLock(from tabs: [BrowserTab]) -> [BrowserTab] {
    let containsTopLevelTab = tabs.contains { $0.parent == nil }
    return tabs.filter { !containsTopLevelTab || $0.parent == nil }
  }
}
