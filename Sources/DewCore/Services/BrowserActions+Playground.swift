import Foundation

/// The tour's Playground 🛝 (`Workspace.playgroundWorkspaceID`): made when the tour starts, put away when it ends. Both
/// are the tour's doing, not the person's: no toast, no Undo, nothing in Recent Pages, and nothing reported to Tips.
extension BrowserActions {
  /// The Playground, if there is one (open or, by some other build's mistake, archived).
  public var playground: Workspace? { library.workspace(withID: Workspace.playgroundWorkspaceID) }

  /// Makes the Playground with its practice pages right after `home` (the workspace the person is on), or gives back
  /// the one there is: never two. `restoringPages`: one left over with pages missing gets them back (a tour that
  /// starts again has all three); false while a tour is under way, where a page marked done stays done.
  @discardableResult
  public func makePlayground(after home: Workspace?, restoringPages: Bool = true) -> Workspace {
    hints.automated {
      let workspace: Workspace
      if let existing = playground {
        workspace = existing
        if library.archivedWorkspaces.contains(existing) { WorkspaceArchivalUseCase.unarchive(existing, in: library) }
        guard restoringPages else { return workspace }
      } else {
        workspace = Workspace(id: Workspace.playgroundWorkspaceID, title: PlaygroundPages.workspaceTitle, icon: PlaygroundPages.workspaceIcon)
        let index = home.flatMap { library.workspaces.firstIndex(of: $0) }.map { $0 + 1 }
          ?? library.workspaces.firstIndex(where: \.isSpecial) ?? library.workspaces.count
        library.insertIntoWorkspaces(workspace, at: index)
      }
      let present = Set(workspace.tabs.compactMap { $0.isPlaygroundPractice ? $0.url : nil })
      for (index, page) in PlaygroundPages.pages.enumerated() {
        let url = PlaygroundPages.url(for: page)
        guard !present.contains(url) else { continue }
        workspace.insertIntoTabs(BrowserTab(url: url, title: page.title), at: min(index, workspace.tabs.count))
      }
      if workspace.primaryTab == nil || workspace.primaryTab?.workspace !== workspace {
        workspace.primaryTab = workspace.primaryTabs.first
      }
      return workspace
    }
  }

  /// Puts the Playground away, silently: the practice pages still in it go (no Undo, no toast, not in Recent Pages);
  /// anything else the person opened there moves to `home` (the workspace they came from; else the first of their own),
  /// a folder they made with its pages; then the workspace goes. A window showing it goes to `home` first. Only practice
  /// pages are ever removed: a page of the person's that can't be moved (the Playground was made incognito by an older
  /// build, and a page doesn't cross that boundary) stays, and the Playground with it. Safe to call again (a quit
  /// half-way): what's left is finished. Returns whether the Playground is gone.
  @discardableResult
  public func putAwayPlayground(home: Workspace? = nil) -> Bool {
    guard let playground else {
      forgetPracticePages()
      return true
    }
    return hints.automated {
      // Where its pages can go: an ordinary workspace for an ordinary Playground.
      let library = self.library
      let takes: (Workspace) -> Bool = { workspace in
        if workspace === playground || workspace.isBuiltIn { return false }
        return library.workspaces.contains(workspace)
      }
      let back = [home].compactMap { $0 }.first { takes($0) && $0.isPrivate == playground.isPrivate }
        ?? library.workspaces.first { takes($0) && !$0.isPrivate }
      if library.archivedWorkspaces.contains(playground) { WorkspaceArchivalUseCase.unarchive(playground, in: library) }
      // What the person opened there is theirs: it goes home, in its order, before anything is removed.
      let kept = playground.tabs.filter { !$0.isPlaygroundPractice && !$0.isFreshNewPage }
      // No workspace of their own to take them (everything else private or gone): one is made for them. (Not for an
      // incognito Playground's pages: nothing ordinary can take those.)
      if !kept.isEmpty, let target = back ?? (playground.isPrivate ? nil : CreateWorkspaceUseCase().execute(.init(library: library, title: "Home", icon: "🏠"))) {
        // A folder they made there comes along, so its pages are still in it (a folder of practice pages only goes).
        let folders = playground.folders.filter { folder in kept.contains { $0.folderID == folder.id } }
        // (A page moved to another workspace leaves its folder there: noted first, and put back once the folder came too.)
        let memberships = Dictionary(uniqueKeysWithValues: kept.compactMap { tab in tab.membership.map { (ObjectIdentifier(tab), $0) } })
        for tab in kept where tab.workspace === playground && tab.parent.map({ kept.contains($0) }) != true {
          moveTab(tab, to: target, canUndo: false)
        }
        for tab in kept where tab.workspace === playground { moveTab(tab, to: target, canUndo: false) }
        for folder in folders {
          let members = kept.filter { memberships[ObjectIdentifier($0)]?.folderID == folder.id && $0.workspace === target }
          guard !members.isEmpty else { continue }
          playground.removeFolder(folder)
          target.insertFolder(folder)
          for tab in members { tab.setMembership(memberships[ObjectIdentifier(tab)]) }
        }
        if !folders.isEmpty { FolderLayout.normalize(target) }
      }
      // Only the practice pages (and an untouched New Page) are removed.
      for tab in playground.tabs where tab.isPlaygroundPractice || tab.isFreshNewPage {
        tab.liveState.pendingDeletion = true
        playground.removeFromTabs(tab)
        fx.unload(tab)
      }
      forgetPracticePages()
      // A page that couldn't move stays where it is, in a Playground that stays too.
      guard playground.tabs.isEmpty else {
        if playground.primaryTab.map({ !playground.tabs.contains($0) }) ?? true { playground.primaryTab = playground.primaryTabs.first }
        return false
      }
      playground.primaryTab = nil
      playground.secondaryTab = nil
      if library.currentWorkspace === playground {
        if let back, !library.isShownInOtherWindow(back) { goToWorkspace(back, userInitiated: false) } else { goToLastAccessedWorkspace() }
      }
      library.removeFromWorkspaces(playground)
      if library.currentWorkspace === playground {
        library.currentWorkspace = library.workspaces.first { !library.isShownInOtherWindow($0) } ?? library.workspaces.first
      }
      unloadUnshownApplets()
      return true
    }
  }

  /// The practice pages marked done during the tour leave Recent Pages: nothing of the Playground can be opened again
  /// from there (their Undo does nothing once the Playground is gone: `removingTab`).
  private func forgetPracticePages() {
    forgetClosed { $0.isPlaygroundPractice }
  }
}
