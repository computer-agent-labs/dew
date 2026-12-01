import Foundation

/// Applets: up to six pages pinned above a workspace's pages. The workspaces on a profile
/// share its set (`AppletScope`). An applet is one live page for every workspace of its set (like a desktop app):
/// opening it shows it in the main pane of the current workspace, whose own page waits underneath until the user goes to
/// a page or another workspace.
extension BrowserActions {
  /// Every workspace shows applets; a private one only while the shared set has some, as nothing is added there:
  /// without any, the space stays empty.
  public func showsApplets(in workspace: Workspace?) -> Bool {
    guard let workspace else { return false }
    return editsApplets(in: workspace) || !library.applets(in: workspace.appletScope).isEmpty
  }

  /// Applets are pinned, added and unpinned in every workspace but a private one, which only opens the shared set's.
  public func editsApplets(in workspace: Workspace?) -> Bool {
    workspace?.editableAppletScope != nil
  }

  public func appletPlacesLeft(in workspace: Workspace?) -> Int {
    guard let scope = workspace?.editableAppletScope else { return 0 }
    return BrowserLibrary.maxApplets - library.applets(in: scope).count
  }

  /// In the current workspace's set.
  public var appletPlacesLeft: Int { appletPlacesLeft(in: library.currentWorkspace) }

  /// A real page of a workspace that edits applets, while its set has room (not one in a mini-window).
  public func canPinAsApplet(_ tab: BrowserTab) -> Bool {
    guard let workspace = tab.workspace, appletPlacesLeft(in: workspace) > 0 else { return false }
    // (The tour's practice pages stay in the Playground.)
    return tab.url != nil && !tab.isNewPage && !tab.liveState.pendingDeletion
      && tab.liveState.miniWindowID == nil && tab.dewPage != .agentThread && !library.agentThreadSourceIsPrivate(tab)
      && !tab.isPlaygroundPractice
  }

  /// A workspace that shows `scope`'s set: the current one if it does, else the most recently used workspace on the
  /// set's profile (a private one only when there's no other: a notification click shouldn't land in one).
  func workspace(showing scope: AppletScope) -> Workspace? {
    if library.currentWorkspace?.appletScope == scope { return library.currentWorkspace }
    let live = library.workspaces.filter { $0.archivedTimestamp == nil && $0.appletScope == scope }
    let candidates = live.contains { !$0.isPrivate } ? live.filter { !$0.isPrivate } : live
    return candidates.max { ($0.liveState.lastAccessed ?? .distantPast) < ($1.liveState.lastAccessed ?? .distantPast) }
  }

  /// Where the pages an applet opens go (its links, its popups sent to the side or popped out): the current workspace when
  /// it shows the applet's set and isn't private, else the most recently used one that does, else (the shared set) Quick.
  /// From a private workspace they follow the usual browser behaviour: they stay in the applet's
  /// profile, signed in, with `window.opener`, as an installed web app's links open in a normal window — never as private
  /// pages. Nil for an applet of a profile no workspace is on.
  public func workspace(forLinksOf applet: BrowserTab) -> Workspace? {
    guard applet.isApplet, let scope = applet.appletScope else { return nil }
    if let current = library.currentWorkspace, current.editableAppletScope == scope { return current }
    let live = library.workspaces.filter { $0.archivedTimestamp == nil && !$0.isSpecial && $0.editableAppletScope == scope }
    if let recent = live.max(by: { ($0.liveState.lastAccessed ?? .distantPast) < ($1.liveState.lastAccessed ?? .distantPast) }) {
      return recent
    }
    // The shared set's links with no workspace of the person's on it: Quick, where pages without a home go, on
    // Personal as the set is.
    return scope == .shared ? ensureQuick() : nil
  }

  /// Applets whose set no workspace shows (its own workspace archived, deleted, made private or back on the shared profile)
  /// stop running: they're exempt from suspension, and nothing could show them.
  public func unloadUnshownApplets() {
    for (scope, tabs) in library.appletSets where workspace(showing: scope) == nil {
      for tab in tabs where tab.liveState.hasBrowser {
        if library.activeApplet === tab { library.activeApplet = nil }
        fx.unload(tab)
      }
    }
  }

  /// Pins a page into its workspace's set: it leaves the workspace's list (subpages stay there, outdented) and keeps its
  /// live page, so a page on screen stays on screen, now as the open applet. The workspace shows the next page of its
  /// list. Where it was is remembered (`appletOrigin`) for unpinning.
  @discardableResult
  public func pinAsApplet(_ tab: BrowserTab, at index: Int? = nil) -> Bool {
    guard canPinAsApplet(tab), let workspace = tab.workspace, let scope = workspace.editableAppletScope,
          let position = workspace.tabs.firstIndex(of: tab) else { return false }
    let isCurrent = workspace === library.currentWorkspace
    let wasShown = isCurrent && library.activeApplet == nil && !tab.displayInSideView && workspace.primaryTab === tab
    let parent = tab.parent
    let familyPosition = parent.flatMap { workspace.tabs.firstIndex(of: $0) } ?? position
    let origin = AppletOrigin(workspaceID: workspace.id,
                              previousTabID: workspace.tabs[..<familyPosition].last { $0.parent == nil }?.id,
                              parentTabID: parent?.id,
                              previousSiblingID: parent.flatMap { p in workspace.tabs[..<position].last { $0.parent === p }?.id })
    let side = tab.displayInSideView
    if tab === (side ? workspace.secondaryTab : workspace.primaryTab) {
      let list = (side ? workspace.secondaryTabs : workspace.primaryTabs).filter { !$0.liveState.pendingDeletion }
      let successor = list.firstIndex(of: tab).flatMap { i in list[(i + 1)...].first ?? list[..<i].last }
      if side {
        workspace.secondaryTab = successor
        if successor == nil && isCurrent { fx.setSplitScreen(open: false) }
      } else {
        workspace.primaryTab = successor
      }
      if isCurrent, !wasShown, let successor { fx.didActivate(successor) }
    }
    for child in tab.childTabs where child.parent === tab { child.parent = nil }
    if tab.parent != nil { tab.parent = nil }
    tab.collapseChildren = false
    tab.displayInSideView = false
    // Back at its first page goes nowhere (it would mark the applet as done and go to the page that opened it).
    tab.liveState.opener = nil
    workspace.selectionRemove(tab)
    workspace.removeFromTabs(tab)
    library.insertApplet(tab, in: scope, at: index)
    tab.appletOrigin = origin
    checkToClosePrivateWorkspace(workspace)
    if wasShown, library.currentWorkspace?.appletScope == scope {
      library.activeApplet = tab
      fx.didActivate(tab)
    }
    Analytics.capture(.appletAdded(from: "page"))
    return true
  }

  /// Unpins an applet. A pinned subpage goes back under its parent while that is still a page of a workspace with the
  /// same set (wherever it is now, in its main or side list), after the subpage it followed: first if it was the first
  /// (right after its old parent if that has become a subpage since), last if that subpage is gone.
  /// Otherwise a pinned page goes back where it was as a top-level page (its workspace, after the page it followed: a
  /// subpage after the subpage it followed, else where its family was), while that workspace still exists with the same
  /// set; otherwise, and for an applet that was never a page, it goes to the bottom of `fallback` (default: the current
  /// workspace). Never into a private workspace (`editableAppletScope`). It keeps its live page; an applet on screen
  /// stays on screen when it lands in the current workspace.
  public func unpinApplet(_ tab: BrowserTab, otherwise fallback: Workspace? = nil) {
    guard tab.isApplet, let scope = tab.appletScope else { return }
    func eligible(_ ws: Workspace?) -> Workspace? {
      guard let ws, ws.editableAppletScope == scope, library.workspaces.contains(ws), ws.archivedTimestamp == nil else { return nil }
      return ws
    }
    let origin = tab.appletOrigin
    let parent = origin.flatMap { returningParent(for: $0, in: eligible) }
    // Pinned from External links (an earlier build): it goes back to Junk drawer, where External links' pages went.
    let originWorkspace = eligible(origin.flatMap { library.workspace(withID: LinkRule.target($0.workspaceID)) })
    guard let destination = parent?.workspace ?? originWorkspace ?? eligible(fallback ?? library.currentWorkspace)
            ?? eligible(library.currentWorkspace) else { return }
    // The page it goes after (and after that page's subpages, for a top-level page); else first or the bottom.
    var below: BrowserTab?
    var index = destination.tabs.count
    if let origin, let parent {
      let family = destination.tabs.filter { $0.parent === parent }
      below = family.first { $0.id == origin.previousSiblingID }
      if below == nil, origin.previousSiblingID == nil || origin.parentTabID != parent.id {
        below = ([parent] + family).first { $0.id == origin.parentTabID }
      }
    } else if let origin, destination === originWorkspace {
      below = [origin.previousSiblingID, origin.previousTabID].lazy.compactMap { id in destination.tabs.first { $0.id == id } }.first
      if below == nil && origin.previousTabID == nil { index = 0 }
    }
    let wasActive = library.activeApplet === tab
    library.removeApplet(tab)
    Analytics.capture(.appletRemoved)
    tab.appletOrigin = nil
    if let parent {
      tab.displayInSideView = parent.displayInSideView
      // Back under a side page: nothing is pinned in Side (`LockedSection.canPin`).
      if tab.displayInSideView, !destination.isAgents { unpinGoingToSide(tab, withSubpages: false) }
      tab.parent = parent
    }
    if parent != nil || below != nil {
      index = CreateTabUseCase.insertionIndex(for: tab, in: destination, belowTab: below)
    }
    destination.insertIntoTabs(tab, at: index)
    // On its lock's side of the hairline, whatever changed there while it was pinned (`LockedSection`).
    leaveFolderAcrossHairline(tab)
    FolderLayout.normalize(destination)
    // (With Classic sidebar on and "Keep locked pages on top": among the locked pages, as before.)
    if tab.locked { reorderForLockedList(tab) }
    let isCurrent = destination === library.currentWorkspace
    if wasActive && isCurrent {
      if let parent, parent.collapseChildren { parent.collapseChildren = false }
      if tab.displayInSideView {
        destination.liveState.focusedOn = .secondary
        setSecondary(tab, in: destination)
        fx.setSplitScreen(open: true)
      } else {
        destination.liveState.focusedOn = .primary
        setPrimary(tab, in: destination)
      }
    } else {
      if !tab.displayInSideView && destination.primaryTab == nil { destination.primaryTab = tab }
      if wasActive, let page = library.currentWorkspace?.activeTab { fx.didActivate(page) }
    }
    if !isCurrent {
      fx.present(toast: .init(title: "Back in \(destination.titleWithIcon())", icon: "star.slash", primary: true, showsUndo: false))
    }
  }

  /// Unpins an applet to the bottom of `workspace` (one that shows its set), whatever it was before it was pinned: a drag
  /// out of the tiles puts it where it's dropped next. It keeps its live page; the open applet stays
  /// on screen when `workspace` is the current one.
  public func unpinApplet(_ tab: BrowserTab, into workspace: Workspace) {
    guard canUnpinApplet(tab, into: workspace) else { return }
    tab.appletOrigin = nil
    unpinApplet(tab, otherwise: workspace)
  }

  /// `workspace` can take the applet as a page: it edits its set (not a private one), the user can edit it (a shared
  /// workspace's member may not), and it's in the library, not archived (what `unpinApplet` itself requires of a
  /// destination).
  public func canUnpinApplet(_ tab: BrowserTab, into workspace: Workspace) -> Bool {
    guard tab.isApplet, let scope = tab.appletScope else { return false }
    return workspace.editableAppletScope == scope && workspace.archivedTimestamp == nil && library.workspaces.contains(workspace)
  }

  /// The page a pinned subpage goes back under: its parent, or the parent's parent if the parent has become a subpage
  /// since (one level of subpages; its subpages went there too), while that is a page of a workspace `eligible` accepts
  /// that can have subpages (not shared). Nil once the parent is gone, pinned, or one of those.
  private func returningParent(for origin: AppletOrigin, in eligible: (Workspace?) -> Workspace?) -> BrowserTab? {
    guard let id = origin.parentTabID, let parent = library.tab(withID: id) else { return nil }
    let root = parent.parent ?? parent
    guard eligible(root.workspace) != nil, !root.isApplet,
          !root.liveState.pendingDeletion else { return nil }
    return root
  }

  /// Shows an applet in the main pane (the workspace's main page stays where it is, pseudo-active). From a workspace that
  /// doesn't show its set (a notification click, `window.focus()`), it first goes to one that does.
  public func goToApplet(_ tab: BrowserTab) {
    guard tab.isApplet, let scope = tab.appletScope else { return }
    if library.currentWorkspace?.appletScope != scope {
      guard let target = workspace(showing: scope) else { return }
      goToWorkspace(target, userInitiated: false)
    }
    guard let workspace = library.currentWorkspace, workspace.appletScope == scope else { return }
    workspace.liveState.focusedOn = .primary
    noteAccessed(tab)
    voluntaryChange = true
    if library.activeApplet !== tab { library.activeApplet = tab }
    fx.didActivate(tab)
    Analytics.capture(.appletOpened)
  }

  /// Back from the open applet to the page shown before it (⌘W / ⌘D on an applet: it stays pinned and loaded).
  public func leaveApplet() {
    guard library.activeApplet != nil else { return }
    library.activeApplet = nil
    if let page = library.currentWorkspace?.activeTab { fx.didActivate(page) }
  }

  /// A new applet at `url` in the current workspace's set, opened at once unless `open` is false.
  @discardableResult
  public func addApplet(url: URL, title: String? = nil, open: Bool = true) -> BrowserTab? {
    guard let scope = library.currentWorkspace?.editableAppletScope, appletPlacesLeft > 0 else { return nil }
    let tab = BrowserTab(url: url, title: title)
    library.insertApplet(tab, in: scope)
    if open { goToApplet(tab) }
    return tab
  }

  /// A picker choice: a page of the current workspace that is that app / site / address is pinned (with its live page,
  /// out of the list), the shown page first, else the most recently used; otherwise a new applet.
  @discardableResult
  public func addApplet(_ choice: AppletChoice) -> BrowserTab? {
    guard let workspace = library.currentWorkspace, appletPlacesLeft > 0 else { return nil }
    let candidates = workspace.tabs.filter { AppletPicker.page($0.url, isFor: choice) && canPinAsApplet($0) }
    let page = candidates.first { $0 === workspace.primaryTab && library.activeApplet == nil }
      ?? candidates.max { ($0.lastAccessed ?? .distantPast) < ($1.lastAccessed ?? .distantPast) }
    guard let page else {
      let added = addApplet(url: choice.url, title: choice.kind == .address ? nil : choice.name)
      if added != nil { Analytics.capture(.appletAdded(from: "new")) }
      return added
    }
    pinAsApplet(page)
    goToApplet(page)
    return page
  }

  /// The main pane is about to show one of the workspace's pages: the open applet closes.
  func endAppletForMainPage(in workspace: Workspace) {
    guard library.activeApplet != nil, workspace === library.currentWorkspace else { return }
    library.activeApplet = nil
  }
}
