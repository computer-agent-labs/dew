import Foundation

/// Applies a finished drag, through `BrowserActions`, in one pass.
///
/// Multi-drops are applied as a batch that keeps selection order (never reversed at the end of a list); workspace-tile
/// and "+" drops move ROOTS only (children travel with their parent instead of being flattened) and clear the SOURCE
/// selection; the "> 3 mini-windows" alert counts roots and its "Open N pages" button works (selection captured before
/// reset).
@MainActor
public enum TabDropResolver {
  public enum Outcome: Equatable {
    case reordered
    case sectionChanged
    case movedToWorkspace
    case createdWorkspace
    case pinnedAsApplet
    case unpinnedApplet
    case splitScreenToggled
    case miniWindows(count: Int)
    case miniWindowConfirmationRequested
    case cancelled
  }

  /// Drop on a tab row / "New Page" target (uses the session's projected slot and indent state).
  @discardableResult
  public static func dropOnList(_ session: TabDragSession, actions: BrowserActions) -> Outcome {
    // A page of another workspace released on this workspace's rows: they can't take it (it would get a parent in the
    // other workspace), so it stays where it was. The workspace's tile moves it.
    if let slotWorkspace = session.draggedPosition?.tab.workspace, slotWorkspace !== session.draggingTab.workspace {
      return .cancelled
    }
    if let folder = session.draggedFolder { return dropFolder(folder, session: session, actions: actions) }
    if let divider = session.draggedDivider { return dropDivider(divider, session: session, actions: actions) }
    let roots = session.roots
    var slot = session.draggedPosition
    for (i, tab) in roots.enumerated() {
      let sub = session.draggedIsSubTab ?? tab.isSubTab
      drop(tab, slot: slot, sub: sub, actions: actions, excluded: { session.isSelected($0) })
      // Out of a subpage, in Main: the slot's folder section (a subpage is in its parent's). In the split screen it keeps
      // its folder, for when it comes back (as a drop on their section does).
      if let slot, tab.parent == nil, FolderLayout.isMain(tab) { tab.setMembership(slot.membership) }
      if actions.preferences.orderedLockedTabList { actions.reorderForLockedList(tab, activelyFix: true) }
      tab.collapseChildren = false
      // Batch: each following root lands right after the previous one and its subpages (keeps selection order), in the
      // same section. After the page itself, the next one went between it and its subpages at the end of a list.
      if i < roots.count - 1, tab.workspace != nil { slot = DropSlot(tab: lastOfFamily(tab), above: false, membership: slot?.membership) }
    }
    if let workspace = session.draggingTab.workspace { FolderLayout.normalize(workspace) }
    return .reordered
  }

  /// A folder dragged by its row, released on a slot: its pages go there in their order, still in it, so the folder
  /// moves with them; in another folder's section it becomes a divider right there (one level of folders), its pages
  /// moved by `mergeFolder` (so its undo puts them back where they were).
  static func dropFolder(_ folder: PageFolder, session: TabDragSession, actions: BrowserActions) -> Outcome {
    guard let first = session.draggedPosition, let workspace = folder.workspace else { return .cancelled }
    if let m = first.membership, let target = workspace.folder(withID: m.folderID), target !== folder {
      actions.mergeFolder(folder, into: target, after: m.dividerID, splittingAt: split(at: first, session: session))
      return .reordered
    }
    var slot = first
    for root in session.roots {
      let membership = root.membership
      drop(root, slot: slot, sub: false, actions: actions, excluded: { session.isSelected($0) })
      root.setMembership(membership)
      slot = DropSlot(tab: lastOfFamily(root), above: false, membership: first.membership)
    }
    FolderLayout.normalize(workspace)
    return .reordered
  }

  /// A divider dragged by its row, released on a slot: in a folder it goes right there with its pages, splitting the
  /// section between two pages (`moveDivider`); outside folders it becomes a folder there (one level of folders).
  static func dropDivider(_ divider: PageDivider, session: TabDragSession, actions: BrowserActions) -> Outcome {
    guard let slot = session.draggedPosition, let workspace = divider.folder?.workspace else { return .cancelled }
    if let m = slot.membership, let target = workspace.folder(withID: m.folderID) {
      actions.moveDivider(divider, into: target, after: m.dividerID, splittingAt: split(at: slot, session: session))
    } else {
      actions.makeFolder(of: divider, at: FolderLayout.gap(at: slot, excluding: { session.isSelected($0) }))
    }
    return .reordered
  }

  /// The page a folder or divider dropped on `slot` splits its section at (it and the ones under it in the section go
  /// under the dropped one), nil at the section's end.
  static func split(at slot: DropSlot, session: TabDragSession) -> BrowserTab? {
    guard let below = FolderLayout.gap(at: slot, excluding: { session.isSelected($0) })?.below,
          FolderLayout.membership(of: below) == slot.membership else { return nil }
    return below
  }

  /// Drop on a folder without pages (`SidebarDropTarget.folder`): the roots go in, with their subpages, in selection
  /// order. Side and shared pages come to Main. A dragged folder becomes a divider there, after the folder's last one; a
  /// dragged divider goes there.
  @discardableResult
  public static func dropIntoFolder(_ folder: PageFolder, session: TabDragSession, actions: BrowserActions) -> Outcome {
    guard folder.workspace === session.draggingTab.workspace else { return .cancelled }
    if let dragged = session.draggedFolder {
      guard dragged !== folder else { return .cancelled }
      actions.mergeFolder(dragged, into: folder, after: folder.dividers.last?.id)
      return .reordered
    }
    if let divider = session.draggedDivider {
      actions.moveDivider(divider, into: folder, after: folder.dividers.last { $0 !== divider }?.id)
      return .reordered
    }
    actions.move(session.roots, into: folder)
    session.draggingTab.workspace?.liveState.selection = []
    return .reordered
  }

  /// `tab`'s last subpage in its list, or `tab`.
  static func lastOfFamily(_ tab: BrowserTab) -> BrowserTab {
    guard let workspace = tab.workspace, !tab.childTabs.isEmpty else { return tab }
    return tab.childTabs.compactMap { child in workspace.tabs.firstIndex(of: child).map { ($0, child) } }.max { $0.0 < $1.0 }?.1 ?? tab
  }

  /// One root's list drop.
  static func drop(_ tab: BrowserTab, slot: DropSlot?, sub: Bool, actions: BrowserActions, excluded: (BrowserTab) -> Bool = { _ in false }) {
    guard let slot, var overTab = Optional(slot.tab), let ws = overTab.workspace else {
      if sub && !tab.isSubTab { actions.makeSubtab(tab, canUndo: false) }
      if !sub && tab.isSubTab { actions.removeSubtab(tab, canUndo: false) }
      return
    }
    let list = ws.tabList(for: overTab)
    guard let overIndex = list.firstIndex(of: overTab) else { return }

    if sub {
      if slot.above {
        // The visual row above the gap (skipping the dragged tab and its selection — fix fded02b09, generalised).
        guard let above = list[..<overIndex].last(where: { $0 !== tab && !excluded($0) }) else {
          if list[safe: overIndex - 1] == nil { actions.moveTab(tab, relativeTo: overTab, isAbove: true) }
          return
        }
        overTab = above
      }
      guard overTab !== tab else { return }
      let realParent = overTab.parent ?? overTab
      guard realParent !== tab else { return }
      actions.removeSubtab(tab, canUndo: false)
      actions.moveTab(tab, relativeTo: overTab, isAbove: false)
      tab.parent = realParent
      for child in tab.childTabs { child.parent = realParent }
    } else {
      var moveAbove = true
      if !slot.above || (overTab.isSubTab && !overTab.displayInSideView) {
        if let next = list.dropFirst(overIndex + 1).first(where: { !$0.isSubTab && $0 !== tab && !excluded($0) }) {
          overTab = next
        } else {
          moveAbove = false
          if let last = list.dropFirst(overIndex + 1).last(where: { $0 !== tab && !excluded($0) }) { overTab = last }
        }
      }
      actions.removeSubtab(tab, canUndo: false)
      guard overTab !== tab else { return }
      actions.moveTab(tab, relativeTo: overTab, isAbove: moveAbove)
    }
  }

  /// Drop on an empty section area: every root goes into that section with its children (position unchanged).
  @discardableResult
  public static func dropOnSection(_ section: TabListSection, session: TabDragSession, actions: BrowserActions) -> Outcome {
    for tab in session.roots {
      if tab.displayInSideView != (section == .side) { actions.toggleTabInSideView(tab) }
      // Main's drop area (an empty Main): outside any folder.
      if section == .main { tab.setMembership(nil) }
      tab.collapseChildren = false
    }
    if let workspace = session.draggingTab.workspace { FolderLayout.normalize(workspace) }
    return .sectionChanged
  }

  /// Drop on another workspace's tile: move the roots (children travel), stacked undo.
  @discardableResult
  public static func dropOnWorkspace(_ target: Workspace, session: TabDragSession, actions: BrowserActions) -> Outcome {
    guard let source = session.draggingTab.workspace, source !== target, actions.canMove(session.draggingTab, to: target) else { return .cancelled }
    for (i, tab) in session.roots.enumerated() {
      tab.collapseChildren = false
      actions.moveTab(tab, to: target, stackUndo: i != 0)
    }
    source.liveState.selection = []
    return .movedToWorkspace
  }

  /// Drop on the applets: pins the dragged page (its subpages stay in the workspace).
  @discardableResult
  public static func dropOnApplets(session: TabDragSession, actions: BrowserActions) -> Outcome {
    let tab = session.draggingTab
    session.draggingTab.workspace?.liveState.selection = []
    return actions.pinAsApplet(tab) ? .pinnedAsApplet : .cancelled
  }

  /// An applet dragged off the tiles and released over `workspace`'s pages: it's unpinned where it was dropped — next to
  /// the slot's page, a subpage when indented, in that page's section; on an empty section, in that section — not where
  /// it was before it was pinned (Unpin in the tile's menu does that). A workspace that can't take it
  /// (`BrowserActions.canUnpinApplet`), or no place in it, leaves it pinned.
  @discardableResult
  public static func dropAppletOnList(_ session: TabDragSession, in workspace: Workspace, actions: BrowserActions) -> Outcome {
    let tab = session.draggingTab
    guard actions.canUnpinApplet(tab, into: workspace) else { return .cancelled }
    var section: TabListSection?
    switch session.hoveredTarget {
    case .emptyArea(let s)?: section = s
    case .workspace?, .newWorkspaceButton?, .splitScreen?, .applets?: return .cancelled
    case .folder(let id)?:
      guard let folder = workspace.folder(withID: id) else { return .cancelled }
      actions.unpinApplet(tab, into: workspace)
      guard !tab.isApplet else { return .cancelled }
      actions.move([tab], into: folder, divider: nil)
      return .unpinnedApplet
    case .createPage?, nil: break
    }
    let slot = session.draggedPosition.flatMap { $0.tab.workspace === workspace ? $0 : nil }
    guard section != nil || slot != nil else { return .cancelled }
    actions.unpinApplet(tab, into: workspace)
    guard !tab.isApplet else { return .cancelled }
    if let section {
      if section == .side && !tab.displayInSideView { actions.toggleTabInSideView(tab) }
    } else if let slot {
      drop(tab, slot: slot, sub: session.draggedIsSubTab ?? false, actions: actions)
      if tab.parent == nil { tab.setMembership(slot.membership) }
      if actions.preferences.orderedLockedTabList { actions.reorderForLockedList(tab, activelyFix: true) }
      FolderLayout.normalize(workspace)
    }
    return .unpinnedApplet
  }

  /// Drop on the "+" workspace button: a new workspace holding the roots (and their children), named for them
  /// (`BrowserActions.createWorkspace(movingIn:)`).
  @discardableResult
  public static func dropOnNewWorkspaceButton(session: TabDragSession, actions: BrowserActions) -> Outcome {
    let roots = session.roots
    let source = session.draggingTab.workspace
    // Private pages go to a new private workspace (`BrowserActions.canMove`).
    if session.draggingTab.isPrivatePage {
      let ws = actions.createPrivateWorkspace(goTo: false)
      for (i, tab) in roots.enumerated() { actions.moveTab(tab, to: ws, stackUndo: i != 0) }
      source?.liveState.selection = []
      actions.goToWorkspace(ws)
    } else {
      actions.createWorkspace(movingIn: roots)
      source?.liveState.selection = []
    }
    if let first = roots.first { actions.goToTab(first, userInitiated: false) }
    return .createdWorkspace
  }

  /// Drop on the split-screen target: toggles the dragged tab only.
  @discardableResult
  public static func dropOnSplitScreen(session: TabDragSession, actions: BrowserActions) -> Outcome {
    actions.toggleTabInSideView(session.draggingTab)
    return .splitScreenToggled
  }

  /// Released outside the main window → mini-windows (alert when more than 3 roots).
  @discardableResult
  public static func dropOutsideWindow(session: TabDragSession, actions: BrowserActions, effects: (any ActionEffects)?) -> Outcome {
    let roots = session.roots
    let workspace = session.draggingTab.workspace
    guard roots.count > 3 else {
      effects?.openMiniWindows(for: roots)
      workspace?.liveState.selection = []
      return .miniWindows(count: roots.count)
    }
    let dragged = session.draggingTab
    effects?.present(confirmation: .init(
      title: "Open mini-windows",
      message: "\(roots.count) pages will open in their own mini-window",
      icon: "pip",
      buttons: [
        .init(title: "Open \(roots.count) pages", style: .main) { [weak effects] in
          effects?.openMiniWindows(for: roots)
          workspace?.liveState.selection = []
          effects?.dismissModal()
        },
        .init(title: "Open \(dragged.userFacingTitle ?? "dragged page") in mini-window", style: .secondary) { [weak effects] in
          effects?.openMiniWindows(for: [dragged])
          workspace?.liveState.selection = []
          effects?.dismissModal()
        }
      ]))
    return .miniWindowConfirmationRequested
  }
}

/// Applet tile drag: the dragged tile takes the place under the pointer and the others shift along the grid (row by
/// row); its set is reordered on drop. The tiles render `projected(_:)`, so the place under the pointer stays the
/// dragged tile's while it rests there.
@MainActor
@Observable
public final class AppletDragSession {
  public let draggingApplet: BrowserTab
  /// The dragged tile's place in the projected set (0-based).
  public private(set) var targetIndex: Int

  public init?(draggingApplet tab: BrowserTab) {
    guard let scope = tab.appletScope, let index = tab.appletLibrary?.applets(in: scope).firstIndex(of: tab) else { return nil }
    draggingApplet = tab
    targetIndex = index
  }

  /// The pointer is over the place `index` of the projected grid. Returns true when the tiles move (a haptic).
  @discardableResult
  public func update(overPlace index: Int) -> Bool {
    guard index != targetIndex, index >= 0 else { return false }
    targetIndex = index
    return true
  }

  /// `applets` (the dragged tile's set) with the dragged tile at its target place.
  public func projected(_ applets: [BrowserTab]) -> [BrowserTab] {
    guard applets.contains(draggingApplet) else { return applets }
    var out = applets.filter { $0 !== draggingApplet }
    out.insert(draggingApplet, at: min(targetIndex, out.count))
    return out
  }

  public func drop(in library: BrowserLibrary) {
    library.moveApplet(draggingApplet, to: targetIndex)
  }
}

/// Workspace tile drag: vertical midline rule, no indent; special workspaces excluded.
@MainActor
@Observable
public final class WorkspaceDragSession {
  public let draggingWorkspace: Workspace
  public var draggedPosition: (workspace: Workspace, above: Bool)?
  public var isOutsideWindow = false

  public init(draggingWorkspace ws: Workspace, in library: BrowserLibrary) {
    self.draggingWorkspace = ws
    let list = library.workspaces
    if let i = list.firstIndex(of: ws) {
      if let below = list.dropFirst(i + 1).first(where: { !$0.isSpecial }) {
        draggedPosition = (below, true)
      } else if let above = list.prefix(i).last {
        draggedPosition = (above, false)
      }
    }
  }

  /// Returns true when a haptic should fire.
  @discardableResult
  public func updateVertical(over ws: Workspace, fractionY: Double) -> Bool {
    guard ws !== draggingWorkspace, !ws.isSpecial else { return false }
    let above = fractionY < 0.5
    if let pos = draggedPosition, pos.workspace === ws, pos.above == above { return false }
    let haptic = draggedPosition.map { $0.workspace === ws || $0.above == above } ?? true
    draggedPosition = (ws, above)
    return haptic
  }

  public func drop(actions: BrowserActions) {
    guard let (over, above) = draggedPosition else { return }
    let list = actions.library.workspaces
    guard let overIndex = list.firstIndex(of: over) else { return }
    var target = over
    var moveAbove = true
    if !above {
      if let next = list.dropFirst(overIndex + 1).first(where: { $0 !== draggingWorkspace }) {
        target = next
      } else {
        moveAbove = false
      }
    }
    actions.moveWorkspace(draggingWorkspace, relativeTo: target, isAbove: moveAbove)
  }

  /// Projection of the visible workspace list with the dragged tile at its slot.
  public func projected(_ visible: [Workspace]) -> [Workspace] {
    var out: [Workspace] = []
    for ws in visible where ws !== draggingWorkspace {
      if let pos = draggedPosition, pos.workspace === ws {
        out += pos.above ? [draggingWorkspace, ws] : [ws, draggingWorkspace]
      } else {
        out.append(ws)
      }
    }
    if !out.contains(draggingWorkspace) {
      let specialsStart = out.firstIndex(where: \.isSpecial) ?? out.count
      out.insert(draggingWorkspace, at: specialsStart)
    }
    return out
  }
}
