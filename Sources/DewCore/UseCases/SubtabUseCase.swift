import Foundation

/// Make/remove subtab compute.
@MainActor
public enum SubtabUseCase {
  /// The tab `tab` should become a child of (nearest tab above in its list sharing its parent), or nil
  /// if not allowed (no workspace, already a subtab, first tab, nothing above).
  public static func attachmentParent(for tab: BrowserTab) -> BrowserTab? {
    guard let workspace = tab.workspace else { return nil }
    guard tab.parent == nil else { return nil }
    guard workspace.tabsArray.first != tab else { return nil }
    let tabList = !tab.displayInSideView ? workspace.primaryTabs : workspace.secondaryTabs
    guard let indexInTabList = tabList.firstIndex(of: tab) else { return nil }
    let candidate = tabList[..<indexInTabList].last(where: { $0.parent == tab.parent })
    // Not across the hairline: the first page under it isn't made a subpage of the last locked one (`LockedSection`).
    if let candidate, LockedSection.contains(candidate) != LockedSection.contains(tab) { return nil }
    // Not into another folder or divider, or out of one (`FolderLayout`).
    if let candidate, !workspace.folders.isEmpty, FolderLayout.membership(of: candidate) != FolderLayout.membership(of: tab) {
      return nil
    }
    return candidate
  }

  /// Where a subtab lands when promoted (just after its parent's remaining children), plus the
  /// parent-relative delta used by undo (nil when the parent isn't in the same workspace).
  public static func promotionTarget(for tab: BrowserTab) -> (newIndex: Int, parentDeltaIndex: Int?)? {
    guard let workspace = tab.workspace, let parent = tab.parent else { return nil }
    guard let oldIndex = workspace.tabsArray.firstIndex(of: tab) else { return nil }

    if let parentIndex = workspace.tabsArray.firstIndex(of: parent) {
      let newIndex = min(parentIndex + parent.childTabs.filter { !$0.liveState.pendingDeletion }.count, workspace.tabsArray.count - 1)
      return (newIndex, oldIndex - parentIndex)
    } else {
      return (workspace.tabsArray.count - 1, nil)
    }
  }
}
