import Foundation

/// A page a rule tweak moves (`PageRules`): to a workspace, into a folder, or both. Not the person's own move: no ⌘Z step,
/// nothing counted as theirs; the rule's toast has its Undo.
extension BrowserActions {
  /// The workspace `place` is for `tab`; nil when it's gone or archived, or a page can't be put there.
  func ruleWorkspace(_ place: RulePlace, for tab: BrowserTab) -> Workspace? {
    guard let target = place.workspaceID.map({ library.workspace(withID: $0) }) ?? tab.workspace,
          target.archivedTimestamp == nil, !target.isPrivate, !target.isBuiltIn, !target.isAgents, canMove(tab, to: target) else { return nil }
    return target
  }

  /// Whether `tab` is there already.
  func isFiled(_ tab: BrowserTab, at place: RulePlace) -> Bool {
    guard let target = ruleWorkspace(place, for: tab), tab.workspace === target else { return false }
    guard let name = place.folder else { return true }
    return tab.folderID.flatMap(target.folder(withID:)).map { RulePlace.same($0.name, name) } == true
  }

  /// Moves `tab` there, making the folder when the workspace has none of that name. Returns what puts it back; nil when it
  /// didn't move.
  func file(_ tab: BrowserTab, at place: RulePlace) -> (@MainActor () -> Void)? {
    guard let source = tab.workspace, let target = ruleWorkspace(place, for: tab), !isFiled(tab, at: place) else { return nil }
    let spot = PageSpot(of: tab, in: source), membership = tab.membership
    if target !== source {
      moveTab(tab, to: target, canUndo: false)
      guard tab.workspace === target else { return nil }
    }
    var made: PageFolder?
    if let name = place.folder {
      let folder = target.folders.first { RulePlace.same($0.name, name) } ?? {
        made = createFolder(in: target, name: name)
        return made
      }()
      if let folder { move([tab], into: folder) }
    }
    let filed = tab.membership
    return { [weak self, weak tab, weak source, weak target] in
      // Only while it's where the rule put it: moved on since, it's the person's.
      guard let self, let tab, let source, let target, !tab.liveState.pendingDeletion, tab.workspace === target, tab.membership == filed,
            self.library.contains(source), self.canMove(tab, to: source) else { return }
      if target !== source { self.moveTab(tab, to: source, canUndo: false) }
      let back = membership.flatMap { source.folder(withID: $0.folderID) } == nil ? nil : membership
      tab.setMembership(back)
      if tab.pinned { self.applyPin(false, to: tab) }
      source.put(tab, at: spot)
      if let made, let home = made.workspace, !home.tabs.contains(where: { $0.folderID == made.id }) { home.removeFolder(made) }
      FolderLayout.normalize(source)
    }
  }
}
