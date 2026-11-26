import Foundation
import Observation

/// Freeze the order for one hold: moving the highlight must not update page recency.
@MainActor @Observable
public final class RecentPagesSwitcher {
  public private(set) var pages: [TabSummary] = []
  public private(set) var highlightedIndex = 0
  public private(set) var isOpen = false
  public private(set) var isVisible = false
  public private(set) var openedAt: TimeInterval = 0
  /// Called right before `isVisible` becomes `true` so deferred overlay layers can mount on demand.
  @ObservationIgnored public var onReveal: (@MainActor () -> Void)?
  public static let revealDelay: TimeInterval = 0.15

  public init() {}

  public static func ordered(tabs: [TabSummary], workspaces: [WorkspaceSummary], currentWorkspaceID: UUID?,
                             activeTabID: UUID?, limit: Int = 12) -> [TabSummary] {
    let privateMode = workspaces.first { $0.id == currentWorkspaceID }?.isPrivate == true
    let allowed = Set(workspaces.filter { $0.archivedAt == nil && (!$0.isPrivate || privateMode) }.map(\.id))
    return Array(tabs.enumerated().filter { _, tab in
      tab.workspaceID.map { allowed.contains($0) } == true && !tab.isPendingDeletion
        && (!tab.isPrivate || privateMode)
    }.sorted { lhs, rhs in
      if lhs.element.id == activeTabID { return rhs.element.id != activeTabID }
      if rhs.element.id == activeTabID { return false }
      let left = lhs.element.lastAccessed ?? .distantPast, right = rhs.element.lastAccessed ?? .distantPast
      return left == right ? lhs.offset < rhs.offset : left > right
    }.prefix(max(0, limit)).map(\.element))
  }

  public func open(pages: [TabSummary], backwards: Bool = false, now: TimeInterval) {
    guard !pages.isEmpty else { return }
    self.pages = pages
    openedAt = now
    isOpen = true
    isVisible = false
    highlightedIndex = backwards ? pages.count - 1 : 1 % pages.count
  }

  public func move(backwards: Bool) {
    guard isOpen, !pages.isEmpty else { return }
    highlightedIndex = (highlightedIndex + (backwards ? pages.count - 1 : 1)) % pages.count
  }

  public func reveal(now: TimeInterval) {
    if isOpen && now - openedAt >= Self.revealDelay {
      if !isVisible { onReveal?() }
      isVisible = true
    }
  }

  public func commit(index: Int? = nil) -> UUID? {
    guard isOpen, pages.indices.contains(index ?? highlightedIndex) else { return nil }
    let id = pages[index ?? highlightedIndex].id
    cancel()
    return id
  }

  public func cancel() {
    isOpen = false
    isVisible = false
    pages = []
    highlightedIndex = 0
  }
}

public extension CommandEnvironment {
  func cycleRecentPages(backwards: Bool, keyboardShortcut: Bool) {
    if recentPages.isOpen {
      recentPages.move(backwards: backwards)
    } else {
      modals.dismiss()
      recentPages.open(pages: RecentPagesSwitcher.ordered(tabs: context.tabs, workspaces: context.workspaces,
        currentWorkspaceID: context.currentWorkspaceID, activeTabID: context.activeTabID), backwards: backwards,
        now: ProcessInfo.processInfo.systemUptime)
      if recentPages.isOpen { hints.signal(.recentPagesOpened) }
    }
    // A menu click or a remapped key without Control has no modifier release to wait for.
    if !keyboardShortcut { commitRecentPage() }
  }

  func commitRecentPage(index: Int? = nil) {
    guard let id = recentPages.commit(index: index), let tab = context.tab(id), !tab.isPendingDeletion,
          let workspace = context.workspaces.first(where: { $0.id == tab.workspaceID }),
          workspace.archivedAt == nil else { return }
    let privateMode = context.workspaces.first { $0.id == context.currentWorkspaceID }?.isPrivate == true
    guard privateMode || (!workspace.isPrivate && !tab.isPrivate) else { return }
    context.goToTab(id)
  }
}
