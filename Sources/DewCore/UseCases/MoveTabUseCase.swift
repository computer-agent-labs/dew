import Foundation

/// Keyboard reorder (move tab up/down) and relative moves, computed as a plan.
@MainActor
public enum MoveTabUseCase {
  public struct Plan {
    /// Optional reparent applied before the moves (childless subtab moved with `ignoreChildren`);
    /// `newParent` may be nil (promotes the tab to top level).
    public let reparent: (tab: BrowserTab, newParent: BrowserTab?)?
    /// Moves to apply in order, each via `moveTab(_:to:)` (clamp to 0…count-1, remove, insert).
    public let moves: [(tab: BrowserTab, toIndex: Int)]
    public init(reparent: (tab: BrowserTab, newParent: BrowserTab?)?, moves: [(tab: BrowserTab, toIndex: Int)]) {
      self.reparent = reparent
      self.moves = moves
    }
  }

  /// nil when the move can't proceed (no workspace,
  /// nothing above, or already first in its parent group).
  public static func planMoveUp(_ tab: BrowserTab, ignoreChildren: Bool) -> Plan? {
    guard let workspace = tab.workspace else { return nil }
    let primary = !tab.displayInSideView
    let tabList = primary ? workspace.primaryTabs : workspace.secondaryTabs

    guard let oldIndex = workspace.tabsArray.firstIndex(of: tab),
          let oldIndexInTabList = tabList.firstIndex(of: tab) else { return nil }

    guard let otherTab = ignoreChildren
      ? tabList[..<oldIndexInTabList].last
      : tabList[..<oldIndexInTabList].last(where: { $0.parent?.id == tab.parent?.id }) else { return nil }

    // ⌥↑ stops at its list's line (`LockedSection`; the split screen's too): the first page under it doesn't go up
    // among the locked ones. Only Lock puts a page there, never a key held a moment too long.
    guard LockedSection.contains(otherTab) == LockedSection.contains(tab) else { return nil }
    guard let newIndex = workspace.tabsArray.firstIndex(of: otherTab) else { return nil }

    if let tabParent = tab.parent, !ignoreChildren {
      guard let parentIndex = workspace.tabsArray.firstIndex(of: tabParent) else { return nil }
      if parentIndex >= newIndex { return nil }
    }

    var reparent: (tab: BrowserTab, newParent: BrowserTab?)?
    if ignoreChildren && tab.childTabs.isEmpty && tab.isSubTab {
      reparent = (tab, workspace.tabsArray[safe: newIndex - 1]?.parent ?? workspace.tabsArray[safe: newIndex - 1])
    }

    let delta = ignoreChildren ? 1 : oldIndex - newIndex
    let children = orderedChildren(of: tab, in: workspace, ascending: true)

    var moves: [(tab: BrowserTab, toIndex: Int)] = [(tab, oldIndex - delta)]
    moves += children.map { ($0.1, $0.0 - delta) }
    return Plan(reparent: reparent, moves: moves)
  }

  /// Symmetric to `planMoveUp` (nothing below to move past → nil).
  public static func planMoveDown(_ tab: BrowserTab, ignoreChildren: Bool) -> Plan? {
    guard let workspace = tab.workspace else { return nil }
    let primary = !tab.displayInSideView
    let tabList = primary ? workspace.primaryTabs : workspace.secondaryTabs

    guard let oldIndex = workspace.tabsArray.firstIndex(of: tab),
          let oldIndexInTabList = tabList.firstIndex(of: tab) else { return nil }

    guard let otherTab = ignoreChildren
      ? tabList[(oldIndexInTabList + 1)...].first
      : tabList[(oldIndexInTabList + 1)...].first(where: { ignoreChildren || $0.parent == tab.parent }) else { return nil }

    // ⌥↓ stops at the line too: the last locked page doesn't go down among the others.
    guard LockedSection.contains(otherTab) == LockedSection.contains(tab) else { return nil }
    guard let newIndex = workspace.tabsArray.firstIndex(of: otherTab) else { return nil }

    var reparent: (tab: BrowserTab, newParent: BrowserTab?)?
    if ignoreChildren && tab.childTabs.isEmpty {
      reparent = (tab, workspace.tabsArray[newIndex].parent ?? workspace.tabsArray[newIndex])
    }

    let liveChildren = { (t: BrowserTab) in t.childTabs.filter { !$0.liveState.pendingDeletion }.count }
    let delta = newIndex - oldIndex + (ignoreChildren ? 0 : liveChildren(workspace.tabsArray[newIndex]) - liveChildren(tab))
    let children = orderedChildren(of: tab, in: workspace, ascending: false)

    var moves: [(tab: BrowserTab, toIndex: Int)] = children.map { ($0.1, $0.0 + delta) }
    moves.append((tab, oldIndex + delta))
    return Plan(reparent: reparent, moves: moves)
  }

  /// Ordered moves placing `tab` (and its subtree) adjacent to `otherTab`, honouring `isAbove`.
  /// nil if either tab isn't in `workspace`; `[]` when no move is needed.
  public static func plan(moving tab: BrowserTab, relativeTo otherTab: BrowserTab, isAbove: Bool, in workspace: Workspace) -> [(tab: BrowserTab, toIndex: Int)]? {
    guard let oldIndex = workspace.tabsArray.firstIndex(where: { $0.id == tab.id }),
          var newIndex = workspace.tabsArray.firstIndex(where: { $0.id == otherTab.id }) else { return nil }

    if isAbove {
      if newIndex > oldIndex { newIndex -= 1 }
    } else {
      if newIndex < oldIndex { newIndex += 1 }
    }

    let delta: Int
    if newIndex > oldIndex {
      delta = newIndex - oldIndex - tab.childTabs.filter { !$0.liveState.pendingDeletion }.count
    } else {
      delta = newIndex - oldIndex
    }
    guard delta != 0 else { return [] }

    let compare: ((Int, BrowserTab), (Int, BrowserTab)) -> Bool = delta > 0 ? { $0.0 > $1.0 } : { $0.0 < $1.0 }
    let children = tab.childTabs.compactMap { child -> (Int, BrowserTab)? in
      guard let index = workspace.tabsArray.firstIndex(of: child) else { return nil }
      return (index, child)
    }.sorted(by: compare)

    var moves: [(tab: BrowserTab, toIndex: Int)] = []
    if delta > 0 { moves += children.map { ($0.1, $0.0 + delta) } }
    moves.append((tab, oldIndex + delta))
    if delta < 0 { moves += children.map { ($0.1, $0.0 + delta) } }
    return moves
  }

  private static func orderedChildren(of tab: BrowserTab, in workspace: Workspace, ascending: Bool) -> [(Int, BrowserTab)] {
    tab.childTabs.compactMap { child -> (Int, BrowserTab)? in
      guard let index = workspace.tabsArray.firstIndex(of: child) else { return nil }
      return (index, child)
    }.sorted { ascending ? $0.0 < $1.0 : $0.0 > $1.0 }
  }
}

extension Array {
  public subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
