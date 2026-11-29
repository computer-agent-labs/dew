import Foundation

/// Folders of Main pages (`PageFolder`): one level of folders; inside a folder, dividers
/// (`PageDivider`), boxes of pages. Grouping pages, moving them in and out, renaming, icons, closing a folder, removing
/// one (its pages stay), and marking its pages as done.
extension BrowserActions {
  /// What grouping pages made: a folder, or a divider when they're all in one folder already.
  public enum FolderGrouping {
    case folder(PageFolder)
    case divider(PageDivider)
  }

  // MARK: Creating

  /// New Folder from the "+" menu, the command bar or its shortcut: with pages selected, a folder of them (or a divider,
  /// all in one folder; `group`), else an empty folder (`createFolder`). Returns what to name. Not in Agents.
  @discardableResult
  public func newFolder(in workspace: Workspace) -> FolderGrouping? {
    guard canMakeNewFolder(in: workspace) else { return nil }
    if workspace.isSelectMode, let grouping = group(workspace.liveState.selection) { return grouping }
    return createFolder(in: workspace).map(FolderGrouping.folder)
  }

  /// Whether New Folder can run. "New Folder with Selected Pages" can't when none of them can go in a folder (Side
  /// pages only), rather than make an empty folder and leave them where they are.
  public func canMakeNewFolder(in workspace: Workspace) -> Bool {
    // Not in Shared with me, nor in Agents (its folders are its threads', made by them).
    guard !workspace.isSharedWithMe, !workspace.isAgents else { return false }
    return !workspace.isSelectMode || canGroup(workspace.liveState.selection)
  }

  /// New Folder (right-click on the list's empty space, the command bar): an empty folder at the end of Main, named
  /// "New Folder"; `locked` ("New Locked Folder"): at the end of the Locked section, above the hairline
  /// (`LockedSection`). The caller starts its rename.
  @discardableResult
  public func createFolder(in workspace: Workspace? = nil, name: String = PageFolder.defaultName, locked: Bool = false) -> PageFolder? {
    guard let workspace = workspace ?? library.currentWorkspace else { return nil }
    let folder = PageFolder(name: name, isLocked: locked)
    // After the last page on its side of the hairline: pages added at the end later show under it.
    let entries = FolderLayout.entries(of: workspace).filter { !$0.families.isEmpty && (!locked || LockedSection.holds($0)) }
    folder.anchor = FolderAnchor(after: entries.last?.families.last?.root.id)
    workspace.insertFolder(folder)
    if !workspace.isPrivate { Analytics.capture(.folderCreated(divider: false)) }
    return folder
  }

  /// The Main pages of `pages` (a subpage's page), once each, as they show.
  func groupedRoots(_ pages: [BrowserTab]) -> [BrowserTab] {
    guard let workspace = pages.first?.workspace else { return [] }
    let wanted = Set(pages.map { ObjectIdentifier($0.parent ?? $0) })
    return FolderLayout.shownOrder(of: workspace, hidden: false).filter { $0.parent == nil && wanted.contains(ObjectIdentifier($0)) }
  }

  /// The folder all of `pages` are in, when they're in one.
  public func sharedFolder(of pages: [BrowserTab]) -> PageFolder? {
    let roots = groupedRoots(pages)
    guard let first = roots.first.flatMap(FolderLayout.folder(of:)) else { return nil }
    return roots.allSatisfy { FolderLayout.folder(of: $0) === first } ? first : nil
  }

  /// Whether `pages` can be grouped (some are Main pages of an editable workspace).
  public func canGroup(_ pages: [BrowserTab]) -> Bool {
    // Agents' folders are its threads': pages there aren't grouped into others.
    guard let workspace = pages.first?.workspace, !workspace.isAgents else { return false }
    return !groupedRoots(pages).isEmpty
  }

  /// "Turn into Folder": a folder where the first of `pages` shows, holding them with their subpages, in their order.
  /// Pages in another folder leave it. When they're all in one folder: "Turn into Divider" instead (one level of
  /// folders).
  @discardableResult
  public func group(_ pages: [BrowserTab]) -> FolderGrouping? {
    guard pages.first?.workspace?.isAgents != true else { return nil }
    if let folder = sharedFolder(of: pages) {
      return createDivider(with: pages, in: folder).map(FolderGrouping.divider)
    }
    let roots = groupedRoots(pages)
    guard let workspace = roots.first?.workspace else { return nil }
    // On the first page's side of the hairline (`LockedSection`): the others take that side's lock with it.
    let folder = PageFolder(isLocked: roots.first.map(LockedSection.contains) ?? false)
    workspace.insertFolder(folder)
    // The folder shows where its first page is, with its pages in their order (`FolderLayout.normalize`).
    for root in roots { root.setMembership(FolderMembership(folderID: folder.id)) }
    matchLock(of: roots, to: folder)
    FolderLayout.normalize(workspace)
    workspace.liveState.selection = []
    if !workspace.isPrivate { Analytics.capture(.folderCreated(divider: false)) }
    return .folder(folder)
  }

  /// "New Divider" on a folder: an empty one at the folder's end. The folder opens.
  @discardableResult
  public func createDivider(in folder: PageFolder) -> PageDivider {
    // Every divider placed where it shows first (`FolderLayout.normalize`), so a new one changes no other's place.
    folder.workspace.map(FolderLayout.normalize)
    let divider = PageDivider(anchor: FolderAnchor(after: FolderLayout.rootPages(in: folder).last?.id))
    folder.insertDivider(divider, at: folder.dividers.count)
    if folder.isCollapsed { folder.isCollapsed = false }
    if folder.workspace?.isPrivate != true { Analytics.capture(.folderCreated(divider: true)) }
    return divider
  }

  /// "Turn into Divider" (pages in one folder): a divider right where the first of them is, holding
  /// only them with their subpages, never the pages under them. The first one in a divider: right after that divider
  /// (one level of dividers), the others going with it.
  @discardableResult
  public func createDivider(with pages: [BrowserTab], in folder: PageFolder) -> PageDivider? {
    let roots = groupedRoots(pages).filter { FolderLayout.folder(of: $0) === folder }
    guard let first = roots.first, let workspace = folder.workspace else { return nil }
    FolderLayout.normalize(workspace)
    let moving = Set(roots.map(ObjectIdentifier.init))
    let excluded: (BrowserTab) -> Bool = { moving.contains(ObjectIdentifier($0.parent ?? $0)) }
    let source = FolderLayout.divider(of: first)
    let gap = source.flatMap { FolderLayout.gap(after: $0, excluding: excluded) } ?? FolderLayout.Gap(below: first, last: nil, membership: nil)
    // Its divider left without pages stays above the new one.
    if let source, FolderLayout.pages(under: source).allSatisfy({ excluded($0) }) { source.setAnchor(FolderAnchor(before: first.id)) }
    let divider = PageDivider()
    folder.insertDivider(divider, at: folder.dividers.count)
    if !workspace.isPrivate { Analytics.capture(.folderCreated(divider: true)) }
    place(roots, at: gap, in: workspace)
    for root in roots { root.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id)) }
    FolderLayout.normalize(workspace)
    workspace.liveState.selection = []
    return divider
  }

  /// A New Page in the folder, at its end (or at the end of `divider`'s pages), shown, with the command bar; with `url`
  /// ("Paste Link into Folder"), that page instead, without the command bar.
  @discardableResult
  public func newPage(in folder: PageFolder, divider: PageDivider? = nil, url: URL? = nil, openCommandBar: Bool = true) -> BrowserTab? {
    guard let workspace = folder.workspace,
          let tab = createTab(in: workspace, url: url ?? BrowserTab.newPageURL, switchToTab: false, placement: .end) else { return nil }
    // (In a locked folder it's locked with it: a New Page takes its first address as its locked one, `applyLock`.)
    move([tab], into: folder, divider: divider)
    if folder.isCollapsed { folder.isCollapsed = false }
    if divider?.isCollapsed == true { divider?.isCollapsed = false }
    if url == nil { rememberShownBefore(tab, in: workspace, inSide: false) }
    endAppletForMainPage(in: workspace)
    setPrimary(tab, in: workspace)
    workspace.liveState.focusedOn = .primary
    if openCommandBar && url == nil { fx.openCommandBarForNewPage(inSide: false) }
    return tab
  }

  // MARK: Opening a shelf

  /// Shelves' Open, in the current workspace as a folder: the shelf's pages in a new
  /// folder at the end of Main, named and iconed after the shelf; its own pages loose in it, its folders as dividers
  /// named by their path ("Baking", "Baking › Bread"). The first page is shown. One Undo takes the folder and its pages
  /// away. A shelf already open here (a folder of its name holding every one of its pages) isn't added again: that
  /// folder opens and its first page is shown. Returns the folder, and whether it was already there.
  @discardableResult
  public func openShelf(_ source: ImportedSessionWorkspace, in workspace: Workspace? = nil) -> (folder: PageFolder, existing: Bool)? {
    guard let workspace = workspace ?? library.currentWorkspace, !source.tabs.isEmpty else { return nil }
    let wanted = Set(source.tabs.map { ShelfItem.addressKey($0.url) })
    if let open = workspace.folders.first(where: { folder in
      folder.name == source.title
        && wanted.isSubset(of: Set(FolderLayout.pages(in: folder).compactMap { ($0.lockedURL ?? $0.url).map(ShelfItem.addressKey) }))
    }) {
      if open.isCollapsed { open.isCollapsed = false }
      if let first = FolderLayout.pages(in: open).first { show(first, in: workspace) }
      return (open, true)
    }
    let previous = workspace.primaryTab
    guard let folder = createFolder(in: workspace, name: source.title) else { return nil }
    folder.icon = source.icon
    var dividers: [String: PageDivider] = [:]
    var created: [BrowserTab] = []
    for page in source.tabs {
      let tab = BrowserTab(url: page.url, title: page.title ?? "")
      workspace.addToTabs(tab)
      var divider: PageDivider?
      if !page.folders.isEmpty {
        let name = page.folders.joined(separator: ShelfSection.pathSeparator)
        divider = dividers[name] ?? {
          let new = PageDivider(name: name)
          folder.insertDivider(new, at: folder.dividers.count)
          dividers[name] = new
          return new
        }()
      }
      tab.setMembership(FolderMembership(folderID: folder.id, dividerID: divider?.id))
      created.append(tab)
    }
    FolderLayout.normalize(workspace)
    if let first = created.first { show(first, in: workspace) }
    // Only the pages it made (closed if still there) and its folder.
    fx.registerUndo(title: "Shelf opened", menuName: "Open Shelf", stack: false, scope: .pages(created, in: [workspace]),
                    undo: { [weak self, weak workspace] in
      guard let self, let workspace else { return }
      // Back to the page shown before, when it's still there (a fresh New Page left for the shelf went: `setPrimary`)…
      if let previous, previous.workspace === workspace, !previous.liveState.pendingDeletion { self.setPrimary(previous, in: workspace) }
      // …then the pages go the way any page closes (`removingTab`): unloaded, and the next page shown if one of them
      // still was. (Not into "recently closed": ⇧⌘T keeps reopening what the person closed.)
      self.keepingRecentlyClosed {
        for tab in created where tab.workspace === workspace { self.removingTab(tab, userInitiated: false, canUndo: false) }
      }
      if workspace.folders.contains(folder) { workspace.removeFolder(folder) }
      FolderLayout.normalize(workspace)
    }, cleanup: nil)
    let count = created.count
    fx.present(toast: .init(title: "Opened \(source.title)", subtitle: "\(count) \("page".pluralize(count: count)) in a folder", icon: "folder",
                            primary: true, showsUndo: true))
    return (folder, false)
  }

  /// `tab` shown as the workspace's main page.
  private func show(_ tab: BrowserTab, in workspace: Workspace) {
    endAppletForMainPage(in: workspace)
    setPrimary(tab, in: workspace)
    workspace.liveState.focusedOn = .primary
  }

  // MARK: Moving pages in and out

  /// Moves `pages` (their pages, with subpages) into the folder, at its end (loose there) or at the end of `divider`'s,
  /// in the order they show. Split screen and shared pages come to Main; applets stay.
  public func move(_ pages: [BrowserTab], into folder: PageFolder, divider: PageDivider? = nil) {
    guard let workspace = folder.workspace else { return }
    bringOver(pages, to: workspace)
    // Pages that change thread in Agents take its sign-ins (`BrowserLibrary.agentPageRefiled`, after the move).
    let roots = rootsToMove(pages, in: workspace).filter { mayFile($0, into: folder) }
    guard !roots.isEmpty else { return }
    let moving = Set(roots.map(ObjectIdentifier.init))
    let excluded: (BrowserTab) -> Bool = { moving.contains(ObjectIdentifier($0.parent ?? $0)) }
    let gap = FolderLayout.gap(in: folder, divider: divider, atEnd: true, excluding: excluded)
    let membership = FolderMembership(folderID: folder.id, dividerID: divider?.id)
    place(roots, at: gap, in: workspace)
    for root in roots { root.setMembership(membership) }
    // In a locked folder they're locked, in one under the hairline unlocked (`LockedSection`).
    matchLock(of: roots, to: folder)
    FolderLayout.normalize(workspace)
  }

  /// Pages from another workspace, moved into `workspace` first (Move to Folder ▸ a folder in another workspace).
  /// Not across the private browsing boundary (`moveTab` skips those).
  func bringOver(_ pages: [BrowserTab], to workspace: Workspace) {
    let foreign = pages.filter { $0.workspace != nil && $0.workspace !== workspace }
    guard !foreign.isEmpty else { return }
    let roots = groupedRoots(foreign).filter { canMove($0, to: workspace) }
    guard !roots.isEmpty else { return }
    // Undo puts them back in the folders they were in too (`moveTab`'s brings them back to their workspace only): under
    // the moves, chained to them, so it runs once they're back, for the ones that went back.
    let before = roots.map { ($0, $0.membership) }
    // These pages' folder places (read here, before they leave their workspaces).
    fx.registerUndo(title: "Page moved", menuName: "Move Page", stack: false, scope: .pages(roots, in: [workspace]), undo: {
      for (root, membership) in before where root.workspace !== workspace { root.setMembership(membership) }
    }, cleanup: nil)
    for root in roots { moveTab(root, to: workspace, stackUndo: true) }
  }

  /// "Copy All Links": the links of the folder's pages (or `divider`'s), subpages too, top to bottom, without New Pages.
  public func links(in folder: PageFolder, divider: PageDivider? = nil) -> [URL] {
    let pages = divider.map(FolderLayout.pages(under:)) ?? FolderLayout.pages(in: folder)
    return pages.filter { !$0.isNewPage }.compactMap(\.url)
  }

  /// Takes the pages out of their folders: right under the folder of the first, in the order they show.
  public func takeOutOfFolder(_ pages: [BrowserTab]) {
    let roots = groupedRoots(pages).filter { FolderLayout.folder(of: $0) != nil }
    guard let first = roots.first, let folder = FolderLayout.folder(of: first), let workspace = folder.workspace else { return }
    let moving = Set(roots.map(ObjectIdentifier.init))
    let excluded: (BrowserTab) -> Bool = { moving.contains(ObjectIdentifier($0.parent ?? $0)) }
    let gap = FolderLayout.gap(in: folder, divider: nil, atEnd: true, excluding: excluded)
    place(roots, at: gap, in: workspace)
    for root in roots { root.setMembership(nil) }
    // Left without pages, the folder stays above them: it shows at its anchor, which was the page under it.
    if FolderLayout.pages(in: folder).isEmpty { folder.setAnchor(FolderAnchor(before: first.id)) }
    FolderLayout.normalize(workspace)
    // Out of a thread's folder in Agents: the hub's own sign-ins from now on, at once.
    if workspace.isAgents { _ = fx.reopenInWorkspaceProfile(roots + roots.flatMap(\.childTabs)) }
  }

  /// The roots of `pages` in `workspace` that can move into a folder, as they show (Main first, then the split screen's
  /// in its list's order).
  private func rootsToMove(_ pages: [BrowserTab], in workspace: Workspace) -> [BrowserTab] {
    let wanted = Set(pages.filter { $0.workspace === workspace && !$0.isApplet }.map { ObjectIdentifier($0.parent ?? $0) })
    let main = FolderLayout.shownOrder(of: workspace, hidden: false)
    let others = workspace.secondaryTabs
    return (main + others).filter { $0.parent == nil && wanted.contains(ObjectIdentifier($0)) }
  }

  /// Puts `roots` (with their subpages) at `gap`, in order: above the page under it, or after the last Main page. Split
  /// screen and shared pages come to Main.
  private func place(_ roots: [BrowserTab], at gap: FolderLayout.Gap?, in workspace: Workspace) {
    var last = gap?.last
    var below = gap?.below
    for root in roots {
      // The page under the gap is one of them (Turn into Divider where the first is): the next ones go after it.
      if root === below { below = nil }
      if let below {
        moveTab(root, relativeTo: below, isAbove: true)
      } else if let after = last, after !== root {
        moveTab(root, relativeTo: after, isAbove: false)
      } else if root.displayInSideView {
        toggleTabInSideView(root, userInitiated: false)
      }
      last = workspace.runEnd(of: root)
    }
  }

  /// "Move to Folder ▸ … ▸ As a New Divider": the pages at the folder's end in a new divider holding them. The caller
  /// starts its rename.
  @discardableResult
  public func moveAsDivider(_ pages: [BrowserTab], into folder: PageFolder) -> PageDivider? {
    guard let workspace = folder.workspace else { return nil }
    bringOver(pages, to: workspace)
    guard !rootsToMove(pages, in: workspace).isEmpty else { return nil }
    let divider = createDivider(in: folder)
    move(pages, into: folder, divider: divider)
    workspace.liveState.selection = []
    return divider
  }

  /// A folder moved into another (dropped there, or "Move to Folder"): one level of folders, so it becomes a divider at
  /// `gap` (a place loose in `target`; nil: its end) named after it, holding its loose pages, followed by its dividers
  /// with theirs, taking no page that was there. `asDivider` false ("As Pages"): no divider for it,
  /// its loose pages loose there. The target stays open or closed. Undoable.
  public func mergeFolder(_ folder: PageFolder, into target: PageFolder, at gap: FolderLayout.Gap? = nil, asDivider: Bool = true) {
    guard folder !== target, let workspace = target.workspace, folder.workspace === workspace else { return }
    // Agents: a thread's folder never takes another's pages (Move to Folder, a drop).
    if workspace.isAgents, library.agentThread(folder: folder.id)?.id != library.agentThread(folder: target.id)?.id { return }
    let snapshot = LockSnapshot(workspace)
    FolderLayout.normalize(workspace)
    let sections = FolderLayout.sections(of: folder)
    let head = asDivider ? PageDivider(name: folder.name == PageFolder.defaultName ? "" : folder.name, icon: folder.icon) : nil
    // Its loose pages first (under the new divider), then each divider with its pages, in their order.
    let loose = sections.filter { $0.divider == nil }.flatMap(\.families).map(\.root)
    let boxed = sections.filter { $0.divider != nil }.flatMap(\.families).map(\.root)
    let roots = loose + boxed
    let moving = Set(roots.map(ObjectIdentifier.init))
    let excluded: (BrowserTab) -> Bool = { moving.contains(ObjectIdentifier($0.parent ?? $0)) }
    let at = gap ?? FolderLayout.gap(in: target, divider: nil, atEnd: true, excluding: excluded)
    let carried = sections.compactMap(\.divider)
    let items: [(divider: PageDivider?, roots: [BrowserTab])] =
      [(head, loose)] + sections.compactMap { section in section.divider.map { ($0, section.families.map(\.root)) } }
    for (k, item) in items.enumerated() {
      guard let divider = item.divider else { continue }
      folder.removeDivider(divider)
      target.insertDivider(divider, at: target.dividers.count)
      // One without pages shows where it was among the moved pages: before the next one's, else after the last one's,
      // else at the gap.
      let next = items[(k + 1)...].lazy.compactMap { $0.roots.first }.first
      let previous = items[..<k].reversed().lazy.compactMap { $0.roots.last }.first
      divider.setAnchor(next.map { FolderAnchor(before: $0.id) } ?? previous.map { FolderAnchor(after: $0.id) }
        ?? FolderAnchor(before: at?.below?.id, after: at?.below == nil ? at?.last.map { $0.parent ?? $0 }?.id : nil))
    }
    place(roots, at: at, in: workspace)
    let kept = Set(carried.map(\.id))
    for page in workspace.tabs where page.parent == nil && page.folderID == folder.id {
      let divider = page.dividerID.flatMap { kept.contains($0) ? $0 : nil } ?? head?.id
      page.setMembership(FolderMembership(folderID: target.id, dividerID: divider))
      // Across the hairline they take the target's lock.
      applyLock(target.isLocked, to: page)
    }
    workspace.removeFolder(folder)
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Folder moved", menuName: "Move Folder", stack: false, scope: .orderOf([workspace]), undo: { snapshot.restore() },
                    cleanup: nil)
    fx.present(toast: .init(title: asDivider ? "Now a divider in “\(target.displayName)”" : "Moved to “\(target.displayName)”",
                            icon: asDivider ? "minus" : "folder", primary: true, showsUndo: true))
  }

  /// A divider moved, in its folder or into another (dragged by its row, as a page is, or "Move to Folder"): it goes to
  /// `gap` (a place loose in `target`; nil: its end) with its pages, taking no page that was there. It keeps its name,
  /// icon, and open or closed. `asDivider` false ("As Pages"): the divider goes away, its pages loose there. Undoable.
  public func moveDivider(_ divider: PageDivider, into target: PageFolder, at gap: FolderLayout.Gap? = nil, asDivider: Bool = true) {
    guard let source = divider.folder, let workspace = target.workspace, source.workspace === workspace else { return }
    let snapshot = LockSnapshot(workspace)
    FolderLayout.normalize(workspace)
    let roots = FolderLayout.pages(under: divider).filter { $0.parent == nil }
    let named = pagesNaming(divider, in: source)
    let moving = Set(roots.map(ObjectIdentifier.init))
    let at = gap ?? FolderLayout.gap(in: target, divider: nil, atEnd: true, excluding: { moving.contains(ObjectIdentifier($0.parent ?? $0)) })
    source.removeDivider(divider)
    if asDivider {
      target.insertDivider(divider, at: target.dividers.count)
      divider.setAnchor(FolderAnchor(before: at?.below?.id, after: at?.below == nil ? at?.last.map { $0.parent ?? $0 }?.id : nil))
    }
    place(roots, at: at, in: workspace)
    // Its pages in the split screen too, for when they come back.
    for page in named {
      page.setMembership(FolderMembership(folderID: target.id, dividerID: asDivider ? divider.id : nil))
      applyLock(target.isLocked, to: page)
    }
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Divider moved", menuName: "Move Divider", stack: false, scope: .orderOf([workspace]), undo: { snapshot.restore() },
                    cleanup: nil)
  }

  /// A divider dragged out of its folder, or "Turn into Folder" on it (`gap` nil: right under its folder): one level of
  /// folders, so it becomes a folder there named after it, with its pages, its icon, and open or closed (the mirror of a
  /// folder dropped into another). Undoable.
  /// `locked` (nil: as its folder): the side of the hairline it lands on; its pages take that lock.
  @discardableResult
  public func makeFolder(of divider: PageDivider, at gap: FolderLayout.Gap? = nil, locked: Bool? = nil) -> PageFolder? {
    guard let source = divider.folder, let workspace = source.workspace else { return nil }
    let snapshot = LockSnapshot(workspace)
    let roots = FolderLayout.pages(under: divider).filter { $0.parent == nil }
    let named = pagesNaming(divider, in: source)
    let moving = Set(roots.map(ObjectIdentifier.init))
    var at = gap ?? FolderLayout.gap(in: source, divider: nil, atEnd: true, excluding: { moving.contains(ObjectIdentifier($0.parent ?? $0)) })
    at?.membership = nil
    // Its folder left without pages stays above the new one.
    if gap == nil, let first = roots.first, FolderLayout.rootPages(in: source).allSatisfy({ moving.contains(ObjectIdentifier($0)) }) {
      source.setAnchor(FolderAnchor(before: first.id))
    }
    let folder = PageFolder(name: divider.name.isEmpty ? PageFolder.defaultName : divider.name, icon: divider.icon,
                            isCollapsed: divider.isCollapsed, isLocked: locked ?? LockedSection.isLocked(source))
    // One without pages shows there too.
    folder.anchor = FolderAnchor(before: at?.below?.id, after: at?.below == nil ? at?.last.map { $0.parent ?? $0 }?.id : nil)
    place(roots, at: at, in: workspace)
    source.removeDivider(divider)
    workspace.insertFolder(folder)
    for page in named {
      page.setMembership(FolderMembership(folderID: folder.id))
      applyLock(folder.isLocked, to: page)
    }
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Divider moved", menuName: "Move Divider", stack: false, scope: .orderOf([workspace]), undo: { snapshot.restore() },
                    cleanup: nil)
    fx.present(toast: .init(title: "Now a folder", icon: "folder", primary: true, showsUndo: true))
    return folder
  }

  /// The pages naming `divider` of `folder` (its Main pages, and those in the split screen).
  private func pagesNaming(_ divider: PageDivider, in folder: PageFolder) -> [BrowserTab] {
    folder.workspace?.tabs.filter { $0.parent == nil && $0.folderID == folder.id && $0.dividerID == divider.id } ?? []
  }

  // MARK: Editing

  /// An empty name gives the folder its default name back.
  public func renameFolder(_ folder: PageFolder, as name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    folder.name = trimmed.isEmpty ? PageFolder.defaultName : trimmed
    // A thread's folder in Agents: the thread's name is the person's now.
    if !trimmed.isEmpty, folder.workspace?.isAgents == true, let thread = library.agentThread(folder: folder.id) {
      agentThreadRenamedByPerson(thread.id, as: trimmed)
    }
  }

  /// A divider may have no name (its icon and dashes then).
  public func renameDivider(_ divider: PageDivider, as name: String) {
    divider.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public func setIcon(_ icon: String?, for folder: PageFolder) { folder.icon = icon?.isEmpty == true ? nil : icon }
  public func setIcon(_ icon: String?, for divider: PageDivider) { divider.icon = icon?.isEmpty == true ? nil : icon }

  /// Opens or closes the folder. Closed, the page shown (if it's in the folder) peeks out under it.
  public func toggleCollapse(_ folder: PageFolder) { folder.isCollapsed.toggle() }
  public func toggleCollapse(_ divider: PageDivider) { divider.isCollapsed.toggle() }

  // MARK: Removing

  /// "Remove Folder, Keep Pages": the pages stay where they are, outside folders. Undoable.
  public func removeFolder(_ folder: PageFolder) {
    guard let workspace = folder.workspace else { return }
    // A thread's folder in Agents is its thread's: its pages keep its sign-ins while they're in it. It goes with its
    // thread (`deleteAgentThread`), never by itself.
    if workspace.isAgents, library.agentThread(folder: folder.id) != nil { return }
    let snapshot = FolderSnapshot(workspace)
    for page in FolderLayout.rootPages(in: folder) { page.setMembership(nil) }
    // Pages elsewhere (the split screen, closed, pinned) forget it too.
    for page in workspace.tabs where page.folderID == folder.id { page.setMembership(nil) }
    workspace.removeFolder(folder)
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Folder removed", menuName: "Remove Folder", stack: false, scope: .orderOf([workspace]), undo: { snapshot.restore() },
                    cleanup: nil)
    fx.present(toast: .init(title: "Folder removed", icon: "folder", primary: true, showsUndo: true))
  }

  /// "Remove Divider": its pages stay where they are, loose in the folder. Undoable.
  public func removeDivider(_ divider: PageDivider) {
    guard let folder = divider.folder, let workspace = folder.workspace else { return }
    let snapshot = FolderSnapshot(workspace)
    for page in pagesNaming(divider, in: folder) { page.setMembership(FolderMembership(folderID: folder.id)) }
    folder.removeDivider(divider)
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Divider removed", menuName: "Remove Divider", stack: false, scope: .orderOf([workspace]), undo: { snapshot.restore() },
                    cleanup: nil)
    fx.present(toast: .init(title: "Divider removed", icon: "minus", primary: true, showsUndo: true))
  }

  /// ✓ on a folder asks first. A folder
  /// without pages is removed without asking (undoable).
  public func requestMarkFolderAsDone(_ folder: PageFolder) {
    // A thread's folder in Agents: the thread is archived, its pages kept.
    if markAgentThreadDone(folder: folder) { return }
    let pages = FolderLayout.pages(in: folder)
    guard !pages.isEmpty else {
      removeFolder(folder)
      return
    }
    let count = pages.filter { !$0.locked }.count
    // Only locked pages: nothing would close.
    guard count > 0 else { return }
    let locked = pages.count - count
    var message = "The \(count == 1 ? "page" : "\(count) pages") in “\(folder.displayName)” will close"
    message += locked > 0 ? ". Locked pages stay, and the folder with them." : ", and the folder goes with them."
    message += " You can undo it."
    fx.present(confirmation: .init(
      title: "Mark \(count == 1 ? "1 page" : "\(count) pages") as done?", message: message, icon: "checkmark",
      buttons: [
        .init(title: "Mark as Done", style: .main) { [weak self, weak folder] in
          if let folder { self?.markFolderAsDone(folder) }
          self?.fx.dismissModal()
        },
        .init(title: "Cancel", style: .cancel) { [weak self] in self?.fx.dismissModal() },
      ]))
  }

  /// Marks the folder's unlocked pages as done (a locked page's unlocked subpages too) and removes the folder unless
  /// locked pages stay in it. One Undo brings everything back.
  public func markFolderAsDone(_ folder: PageFolder) {
    guard let workspace = folder.workspace else { return }
    var stacked = false
    // A page takes its unlocked subpages with it (those are gone by their turn).
    var closed: [BrowserTab] = []
    for page in FolderLayout.pages(in: folder) where !page.locked && page.workspace === workspace {
      closed.append(page)
      removingTab(page, userInitiated: false, canUndo: true, stackUndo: stacked)
      stacked = true
    }
    if !closed.isEmpty, !workspace.isPrivate { Analytics.capture(.folderMarkedDone(pages: closed.count)) }
    // Locked subpages of a closed page stay, out of their page: they keep the folder too.
    if FolderLayout.pages(in: folder).isEmpty, workspace.folders.contains(folder) {
      workspace.removeFolder(folder)
      // (Also when the folder is back already: one of its pages was picked from Recent Pages, see below.)
      let putBack: @MainActor () -> Void = { [weak workspace] in
        guard let workspace else { return }
        workspace.insertFolder(folder)
        FolderLayout.normalize(workspace)
      }
      // The folder back, the workspace's folders tidied (chained to the pages' closes).
      fx.registerUndo(title: Self.markedAsDoneTitle, menuName: Self.markAsDoneMenuName, stack: stacked, scope: .orderOf([workspace]),
                      undo: putBack, cleanup: nil)
      // One of its pages picked from Recent Pages comes back in its folder: the folder first, as in the Undo.
      closedPages(closed, comeBackAfter: putBack)
      stacked = true
    }
    guard stacked else { return }
    fx.present(toast: .init(title: "Marked as done", icon: "checkmark", sentiment: .positive, primary: true, showsUndo: true))
  }
}

/// A workspace's folders, page sections and page order, to undo a change to its folders (`BrowserActions.removeFolder`).
@MainActor
struct FolderSnapshot {
  weak var workspace: Workspace?
  let folders: [(folder: PageFolder, dividers: [PageDivider], anchor: FolderAnchor)]
  let dividerAnchors: [(divider: PageDivider, anchor: FolderAnchor)]
  let memberships: [(tab: BrowserTab, membership: FolderMembership?)]
  let order: [BrowserTab]

  init(_ workspace: Workspace) {
    self.workspace = workspace
    folders = workspace.folders.map { ($0, $0.dividers, $0.anchor) }
    dividerAnchors = workspace.folders.flatMap(\.dividers).map { ($0, $0.anchor) }
    memberships = workspace.tabs.map { ($0, $0.membership) }
    order = workspace.tabs
  }

  /// Back as it was: the folders, their dividers and their anchors, each page's section, and the order of the pages still
  /// there. A page added since stays by the page it's after now (so one opened right under a page that goes back down
  /// goes down with it). (A page's folder gone since, by sync, shows it outside folders: `FolderLayout.resolve`.)
  /// `keepingAdditions` (a lock's Undo, which made and removed no folder): the folders and dividers stay
  /// as they are, one made since too; only the anchors of the ones still there go back.
  func restore(keepingAdditions: Bool = false) {
    guard let workspace else { return }
    if keepingAdditions {
      for (folder, _, anchor) in folders where folder.workspace === workspace { folder.setAnchor(anchor) }
      for (divider, anchor) in dividerAnchors where divider.folder?.workspace === workspace { divider.setAnchor(anchor) }
    } else {
      let wanted = Set(folders.map { ObjectIdentifier($0.folder) })
      for folder in workspace.folders where !wanted.contains(ObjectIdentifier(folder)) { workspace.removeFolder(folder) }
      for (folder, dividers, anchor) in folders {
        workspace.insertFolder(folder)
        folder.setAnchor(anchor)
        for divider in folder.dividers where !dividers.contains(divider) { folder.removeDivider(divider) }
        for (i, divider) in dividers.enumerated() where folder.dividers[safe: i] !== divider {
          divider.folder?.removeDivider(divider)
          folder.insertDivider(divider, at: i)
        }
      }
      for (divider, anchor) in dividerAnchors { divider.setAnchor(anchor) }
    }
    for (tab, membership) in memberships where tab.workspace === workspace && tab.parent == nil {
      tab.setMembership(membership)
    }
    let rank = Dictionary(order.enumerated().map { (ObjectIdentifier($1), $0) }, uniquingKeysWith: { a, _ in a })
    let current = workspace.tabs
    var ordered = current.filter { rank[ObjectIdentifier($0)] != nil }.sorted { rank[ObjectIdentifier($0)]! < rank[ObjectIdentifier($1)]! }
    // A page added since stays by the page it's after now, not at the list's end: a subpage at the end of its page's
    // subpages, a page after that page and its subpages as they are back (a page's subpages are the rows right after
    // it; a page opened right under one whose subpage is back mustn't part them).
    func familyEnd(from index: Int) -> Int {
      var end = index + 1
      while end < ordered.count, ordered[end].parent != nil { end += 1 }
      return end
    }
    for (i, tab) in current.enumerated() where rank[ObjectIdentifier(tab)] == nil {
      let anchor = tab.parent.flatMap { parent in ordered.firstIndex { $0 === parent } }
        ?? (i > 0 ? ordered.firstIndex { $0 === current[i - 1] } : nil)
      ordered.insert(tab, at: anchor.map(familyEnd) ?? 0)
    }
    workspace.reorderTabs(ordered)
    FolderLayout.normalize(workspace)
  }
}
