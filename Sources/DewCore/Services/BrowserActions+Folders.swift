import Foundation

/// Folders of Main pages (`PageFolder`, 2026-10-23): one level of folders; inside a folder, dividers
/// (`PageDivider`) split it into sections. Grouping pages, moving them in and out, renaming, icons, closing a folder,
/// removing one (its pages stay), and marking its pages as done.
extension BrowserActions {
  /// What grouping pages made: a folder, or a divider when they're all in one folder already.
  public enum FolderGrouping {
    case folder(PageFolder)
    case divider(PageDivider)
  }

  // MARK: Creating

  /// New Folder (right-click on the list's empty space, the command bar): an empty folder at the end of Main, named
  /// "New Folder". The caller starts its rename.
  @discardableResult
  public func createFolder(in workspace: Workspace? = nil, name: String = PageFolder.defaultName) -> PageFolder? {
    guard let workspace = workspace ?? library.currentWorkspace else { return nil }
    let folder = PageFolder(name: name)
    // After the last Main page: pages added at the end later show under it.
    folder.anchor = FolderAnchor(after: FolderLayout.entries(of: workspace).last { !$0.families.isEmpty }?.families.last?.root.id)
    workspace.insertFolder(folder)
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
    guard let workspace = pages.first?.workspace else { return false }
    return !groupedRoots(pages).isEmpty
  }

  /// "New Folder with N Pages": a folder where the first of `pages` shows, holding them with their subpages, in their
  /// order. Pages in another folder leave it. When they're all in one folder: a divider there instead, holding them
  /// (one level of folders).
  @discardableResult
  public func group(_ pages: [BrowserTab]) -> FolderGrouping? {
    if let folder = sharedFolder(of: pages) {
      return createDivider(with: pages, in: folder).map(FolderGrouping.divider)
    }
    let roots = groupedRoots(pages)
    guard let workspace = roots.first?.workspace else { return nil }
    let folder = PageFolder()
    workspace.insertFolder(folder)
    // The folder shows where its first page is, with its pages in their order (`FolderLayout.normalize`).
    for root in roots { root.setMembership(FolderMembership(folderID: folder.id)) }
    FolderLayout.normalize(workspace)
    workspace.liveState.selection = []
    return .folder(folder)
  }

  /// "New Divider Above" on a page in a folder: a divider right above it, with the page and the ones under it in its
  /// section.
  @discardableResult
  public func createDivider(above page: BrowserTab) -> PageDivider? {
    let root = page.parent ?? page
    guard let folder = FolderLayout.folder(of: root), let workspace = folder.workspace else { return nil }
    let current = FolderLayout.divider(of: root)
    let section = current.map { FolderLayout.pages(under: $0) }
      ?? FolderLayout.pages(in: folder).filter { FolderLayout.divider(of: $0) == nil }
    let roots = section.filter { $0.parent == nil }
    guard let at = roots.firstIndex(of: root) else { return nil }
    let divider = PageDivider()
    folder.insertDivider(divider, at: current.flatMap { folder.dividers.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
    for moved in roots[at...] { moved.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id)) }
    FolderLayout.normalize(workspace)
    return divider
  }

  /// "New Divider" on a folder: an empty one at the folder's end. The folder opens.
  @discardableResult
  public func createDivider(in folder: PageFolder) -> PageDivider {
    let divider = PageDivider()
    folder.insertDivider(divider, at: folder.dividers.count)
    if folder.isCollapsed { folder.isCollapsed = false }
    return divider
  }

  /// "New Divider with N Pages" (pages in one folder): a divider right under the first page's section, holding them.
  @discardableResult
  public func createDivider(with pages: [BrowserTab], in folder: PageFolder) -> PageDivider? {
    let roots = groupedRoots(pages).filter { FolderLayout.folder(of: $0) === folder }
    guard let first = roots.first, let workspace = folder.workspace else { return nil }
    let divider = PageDivider()
    let after = FolderLayout.divider(of: first).flatMap { folder.dividers.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
    folder.insertDivider(divider, at: after)
    for root in roots { root.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id)) }
    FolderLayout.normalize(workspace)
    workspace.liveState.selection = []
    return divider
  }

  /// A New Page in the folder, at the end of its own pages (or of `divider`'s), shown, with the command bar.
  @discardableResult
  public func newPage(in folder: PageFolder, divider: PageDivider? = nil, openCommandBar: Bool = true) -> BrowserTab? {
    guard let workspace = folder.workspace,
          let tab = createTab(in: workspace, url: BrowserTab.newPageURL, switchToTab: false, createLastTab: true) else { return nil }
    move([tab], into: folder, divider: divider)
    if folder.isCollapsed { folder.isCollapsed = false }
    if divider?.isCollapsed == true { divider?.isCollapsed = false }
    endAppletForMainPage(in: workspace)
    setPrimary(tab, in: workspace)
    workspace.liveState.focusedOn = .primary
    if openCommandBar { fx.openCommandBarForNewPage(inSide: false) }
    return tab
  }

  // MARK: Opening a shelf

  /// Shelves' Open, in the current workspace as a folder: the shelf's pages in a new
  /// folder at the end of Main, named and iconed after the shelf, its pages loose in it.
  /// The first page is shown. One Undo takes the folder and its pages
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
    var created: [BrowserTab] = []
    for page in source.tabs {
      let tab = BrowserTab(url: page.url, title: page.title ?? "")
      workspace.addToTabs(tab)
      tab.setMembership(FolderMembership(folderID: folder.id, dividerID: nil))
      created.append(tab)
    }
    FolderLayout.normalize(workspace)
    if let first = created.first { show(first, in: workspace) }
    fx.registerUndo(title: "Shelf opened", stack: false, undo: { [weak self, weak workspace] in
      guard let self, let workspace else { return }
      // Back to the page shown before, when it's still there (a fresh New Page left for the shelf went: `setPrimary`)…
      if let previous, previous.workspace === workspace, !previous.liveState.pendingDeletion { self.setPrimary(previous, in: workspace) }
      // …then the pages go the way any page closes (`removingTab`): unloaded, and the next page shown if one of them
      // still was. (Not into "recently closed": ⇧⌘T keeps reopening what the person closed.)
      let closedBefore = self.recentlyClosed
      for tab in created where tab.workspace === workspace { self.removingTab(tab, userInitiated: false, canUndo: false) }
      self.restoreRecentlyClosed(closedBefore)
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

  /// Moves `pages` (their pages, with subpages) into the folder, at the end of its own pages or of `divider`'s, in the
  /// order they show. Split screen and shared pages come to Main; applets stay.
  public func move(_ pages: [BrowserTab], into folder: PageFolder, divider: PageDivider? = nil) {
    guard let workspace = folder.workspace else { return }
    let roots = rootsToMove(pages, in: workspace)
    guard !roots.isEmpty else { return }
    let moving = Set(roots.map(ObjectIdentifier.init))
    let excluded: (BrowserTab) -> Bool = { moving.contains(ObjectIdentifier($0.parent ?? $0)) }
    let gap = FolderLayout.gap(in: folder, divider: divider, atEnd: true, excluding: excluded)
    let membership = FolderMembership(folderID: folder.id, dividerID: divider?.id)
    place(roots, at: gap, in: workspace)
    for root in roots { root.setMembership(membership) }
    FolderLayout.normalize(workspace)
  }

  /// Takes the pages out of their folders: right under the folder of the first, in the order they show.
  public func takeOutOfFolder(_ pages: [BrowserTab]) {
    let roots = groupedRoots(pages).filter { FolderLayout.folder(of: $0) != nil }
    guard let first = roots.first, let folder = FolderLayout.folder(of: first), let workspace = folder.workspace else { return }
    let moving = Set(roots.map(ObjectIdentifier.init))
    let excluded: (BrowserTab) -> Bool = { moving.contains(ObjectIdentifier($0.parent ?? $0)) }
    let gap = FolderLayout.gap(in: folder, divider: folder.dividers.last, atEnd: true, excluding: excluded)
    place(roots, at: gap, in: workspace)
    for root in roots { root.setMembership(nil) }
    FolderLayout.normalize(workspace)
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
    for root in roots {
      if let below = gap?.below, below !== root {
        moveTab(root, relativeTo: below, isAbove: true)
      } else if let after = last, after !== root {
        moveTab(root, relativeTo: after, isAbove: false)
      } else if root.displayInSideView {
        toggleTabInSideView(root, userInitiated: false)
      }
      last = root.childTabs.compactMap { child in workspace.tabs.firstIndex(of: child).map { ($0, child) } }.max { $0.0 < $1.0 }?.1 ?? root
    }
  }

  /// A folder dropped into another: one level of folders, so it becomes a divider there named after it, with its own
  /// pages, followed by its dividers with theirs, right after the section `after` (nil: the folder's own pages). Dropped
  /// between two pages of that section (`split`, the one under it), it goes right there (2026-10-24): `split` and
  /// the pages under it in the section go under its last divider, as under New Divider Above. The target stays open or
  /// closed. Undoable.
  public func mergeFolder(_ folder: PageFolder, into target: PageFolder, after dividerID: UUID?, splittingAt split: BrowserTab? = nil) {
    guard folder !== target, let workspace = target.workspace, folder.workspace === workspace else { return }
    let snapshot = FolderSnapshot(workspace)
    let tail = split.map { sectionRoots(of: target, divider: dividerID, from: $0) } ?? []
    let head = PageDivider(name: folder.name == PageFolder.defaultName ? "" : folder.name, icon: folder.icon)
    var at = dividerID.flatMap { id in target.dividers.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
    target.insertDivider(head, at: at)
    at += 1
    let carried = folder.dividers
    for divider in carried {
      folder.removeDivider(divider)
      target.insertDivider(divider, at: at)
      at += 1
    }
    // Its pages go to their place in the target first: a folder shows where its first page is, and the target stays put.
    let roots = FolderLayout.rootPages(in: folder)
    let moving = Set(roots.map(ObjectIdentifier.init))
    let last = carried.last ?? head
    place(roots, at: split.map { FolderLayout.Gap(below: $0, last: nil, membership: nil) }
      ?? FolderLayout.gap(in: target, divider: last, atEnd: true, excluding: { moving.contains(ObjectIdentifier($0.parent ?? $0)) }),
      in: workspace)
    let kept = Set(carried.map(\.id))
    for page in workspace.tabs where page.parent == nil && page.folderID == folder.id {
      let divider = page.dividerID.flatMap { kept.contains($0) ? $0 : nil } ?? head.id
      page.setMembership(FolderMembership(folderID: target.id, dividerID: divider))
    }
    for page in tail { page.setMembership(FolderMembership(folderID: target.id, dividerID: last.id)) }
    workspace.removeFolder(folder)
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Folder moved", stack: false, undo: { snapshot.restore() }, cleanup: nil)
    fx.present(toast: .init(title: "Now a divider in “\(target.displayName)”", icon: "minus", primary: true, showsUndo: true))
  }

  /// A divider dragged by its row into a folder, its own or another (dividers drag like pages):
  /// it goes right after the section `after` (nil: the folder's own pages) with its pages. Dropped between two pages of
  /// that section (`split`, the one under it), it goes right there: `split` and the pages under it in the section go
  /// under it, as under New Divider Above. It keeps its name, icon, and open or closed. Undoable.
  public func moveDivider(_ divider: PageDivider, into target: PageFolder, after dividerID: UUID?, splittingAt split: BrowserTab? = nil) {
    guard let source = divider.folder, let workspace = target.workspace, source.workspace === workspace, dividerID != divider.id,
          let from = source.dividers.firstIndex(of: divider) else { return }
    // Back in its place: nothing moves.
    let to = dividerID.flatMap { id in target.dividers.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
    if source === target, split == nil, to == from { return }
    let snapshot = FolderSnapshot(workspace)
    let tail = split.map { sectionRoots(of: target, divider: dividerID, from: $0) } ?? []
    let roots = FolderLayout.pages(under: divider).filter { $0.parent == nil }
    let named = pagesNaming(divider, in: source)
    source.removeDivider(divider)
    target.insertDivider(divider, at: dividerID.flatMap { id in target.dividers.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0)
    let moving = Set(roots.map(ObjectIdentifier.init))
    place(roots, at: split.map { FolderLayout.Gap(below: $0, last: nil, membership: nil) }
      ?? FolderLayout.gap(in: target, divider: divider, atEnd: false, excluding: { moving.contains(ObjectIdentifier($0.parent ?? $0)) }),
      in: workspace)
    // Its pages in the split screen too, for when they come back.
    for page in named + tail { page.setMembership(FolderMembership(folderID: target.id, dividerID: divider.id)) }
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Divider moved", stack: false, undo: { snapshot.restore() }, cleanup: nil)
  }

  /// A divider dragged out of its folder: one level of folders, so it becomes a folder at `gap` named after it, with its
  /// pages, its icon, and open or closed (the mirror of a folder dropped into another). Undoable.
  @discardableResult
  public func makeFolder(of divider: PageDivider, at gap: FolderLayout.Gap?) -> PageFolder? {
    guard let source = divider.folder, let workspace = source.workspace else { return nil }
    let snapshot = FolderSnapshot(workspace)
    let roots = FolderLayout.pages(under: divider).filter { $0.parent == nil }
    let named = pagesNaming(divider, in: source)
    let folder = PageFolder(name: divider.name.isEmpty ? PageFolder.defaultName : divider.name, icon: divider.icon,
                            isCollapsed: divider.isCollapsed)
    place(roots, at: gap, in: workspace)
    source.removeDivider(divider)
    workspace.insertFolder(folder)
    for page in named { page.setMembership(FolderMembership(folderID: folder.id)) }
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Divider moved", stack: false, undo: { snapshot.restore() }, cleanup: nil)
    fx.present(toast: .init(title: "Now a folder", icon: "folder", primary: true, showsUndo: true))
    return folder
  }

  /// The pages naming `divider` of `folder` (its Main pages, and those in the split screen).
  private func pagesNaming(_ divider: PageDivider, in folder: PageFolder) -> [BrowserTab] {
    folder.workspace?.tabs.filter { $0.parent == nil && $0.folderID == folder.id && $0.dividerID == divider.id } ?? []
  }

  /// The pages of `folder`'s section `dividerID` (nil: its own pages) from `page` on, as they show.
  private func sectionRoots(of folder: PageFolder, divider dividerID: UUID?, from page: BrowserTab) -> [BrowserTab] {
    guard let workspace = folder.workspace else { return [] }
    for entry in FolderLayout.entries(of: workspace) {
      guard case .folder(let f, let sections) = entry, f === folder,
            let section = sections.first(where: { $0.divider?.id == dividerID }) else { continue }
      let roots = section.families.map(\.root)
      return roots.firstIndex { $0 === page }.map { Array(roots[$0...]) } ?? []
    }
    return []
  }

  // MARK: Editing

  /// An empty name gives the folder its default name back.
  public func renameFolder(_ folder: PageFolder, as name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    folder.name = trimmed.isEmpty ? PageFolder.defaultName : trimmed
  }

  /// A divider may have no name (its icon and dashes then).
  public func renameDivider(_ divider: PageDivider, as name: String) {
    divider.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public func setIcon(_ icon: String?, for folder: PageFolder) { folder.icon = icon?.isEmpty == true ? nil : icon }
  public func setIcon(_ icon: String?, for divider: PageDivider) { divider.icon = icon?.isEmpty == true ? nil : icon }

  /// Opens or closes the folder. Closed, the page shown (if it's in the folder) peeks out under it (Arc).
  public func toggleCollapse(_ folder: PageFolder) { folder.isCollapsed.toggle() }
  public func toggleCollapse(_ divider: PageDivider) { divider.isCollapsed.toggle() }

  // MARK: Removing

  /// "Remove Folder, Keep Pages": the pages stay where they are, outside folders. Undoable.
  public func removeFolder(_ folder: PageFolder) {
    guard let workspace = folder.workspace else { return }
    let snapshot = FolderSnapshot(workspace)
    for page in FolderLayout.rootPages(in: folder) { page.setMembership(nil) }
    // Pages elsewhere (the split screen, closed, pinned) forget it too.
    for page in workspace.tabs where page.folderID == folder.id { page.setMembership(nil) }
    workspace.removeFolder(folder)
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Folder removed", stack: false, undo: { snapshot.restore() }, cleanup: nil)
    fx.present(toast: .init(title: "Folder removed", icon: "folder", primary: true, showsUndo: true))
  }

  /// "Remove Divider": its pages join the section above (the previous divider's, or the folder's own). Undoable.
  public func removeDivider(_ divider: PageDivider) {
    guard let folder = divider.folder, let workspace = folder.workspace, let index = folder.dividers.firstIndex(of: divider) else { return }
    let snapshot = FolderSnapshot(workspace)
    let above = FolderMembership(folderID: folder.id, dividerID: index > 0 ? folder.dividers[index - 1].id : nil)
    for page in workspace.tabs where page.parent == nil && page.folderID == folder.id && page.dividerID == divider.id {
      page.setMembership(above)
    }
    folder.removeDivider(divider)
    FolderLayout.normalize(workspace)
    fx.registerUndo(title: "Divider removed", stack: false, undo: { snapshot.restore() }, cleanup: nil)
    fx.present(toast: .init(title: "Divider removed", icon: "minus", primary: true, showsUndo: true))
  }

  /// ✓ on a folder asks first. A folder without pages is removed without asking (undoable).
  public func requestMarkFolderAsDone(_ folder: PageFolder) {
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
    for page in FolderLayout.pages(in: folder) where !page.locked && page.workspace === workspace {
      removingTab(page, userInitiated: false, canUndo: true, stackUndo: stacked)
      stacked = true
    }
    // Locked subpages of a closed page stay, out of their page: they keep the folder too.
    if FolderLayout.pages(in: folder).isEmpty, workspace.folders.contains(folder) {
      workspace.removeFolder(folder)
      fx.registerUndo(title: "Marked as done", stack: stacked, undo: { [weak workspace] in
        guard let workspace else { return }
        workspace.insertFolder(folder)
        FolderLayout.normalize(workspace)
      }, cleanup: nil)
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
  let memberships: [(tab: BrowserTab, membership: FolderMembership?)]
  let order: [BrowserTab]

  init(_ workspace: Workspace) {
    self.workspace = workspace
    folders = workspace.folders.map { ($0, $0.dividers, $0.anchor) }
    memberships = workspace.tabs.map { ($0, $0.membership) }
    order = workspace.tabs
  }

  /// Back as it was: the folders, their dividers and anchors, each page's section, and the order of the pages still there
  /// (pages added since go after them).
  func restore() {
    guard let workspace else { return }
    let wanted = Set(folders.map { ObjectIdentifier($0.folder) })
    for folder in workspace.folders where !wanted.contains(ObjectIdentifier(folder)) { workspace.removeFolder(folder) }
    for (folder, dividers, anchor) in folders {
      workspace.insertFolder(folder)
      folder.setAnchor(anchor)
      for divider in folder.dividers where !dividers.contains(divider) { folder.removeDivider(divider) }
      for (i, divider) in dividers.enumerated() where folder.dividers[safe: i] !== divider { folder.insertDivider(divider, at: i) }
    }
    for (tab, membership) in memberships where tab.workspace === workspace && tab.parent == nil {
      tab.setMembership(membership)
    }
    let rank = Dictionary(order.enumerated().map { (ObjectIdentifier($1), $0) }, uniquingKeysWith: { a, _ in a })
    let current = workspace.tabs
    let kept = current.filter { rank[ObjectIdentifier($0)] != nil }.sorted { rank[ObjectIdentifier($0)]! < rank[ObjectIdentifier($1)]! }
    workspace.reorderTabs(kept + current.filter { rank[ObjectIdentifier($0)] == nil })
    FolderLayout.normalize(workspace)
  }
}
