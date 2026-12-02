import Foundation

/// Locking pages and folders, and their place in the Locked section (`LockedSection`): a Main page
/// that's locked goes above the workspace's hairline, one unlocked comes down under the New Page button, and a folder
/// is locked or unlocked with its pages. Each is one Undo. A page in the Side section isn't locked (`LockedSection.canPin`).
extension BrowserActions {
  // MARK: The lock itself

  /// Sets the page's lock where it is, without moving it (a drop already put it in its place; `toggleLock` moves it).
  /// Locked, it keeps the address it has; a New Page has none yet and takes its first one (`BrowserTab.url`). Dew Agent
  /// names a page locked by Lock itself (`onTabLocked`, `setLocked`) or by a drop (`applyDroppedLock`), not one locked
  /// here with its folder.
  /// A Main page unlocked lets go of its locked subpages: they stay above the hairline, pages of their own, as nothing
  /// under it is locked (`LockedSection`; the caller's `FolderLayout.normalize` puts them there).
  /// With Classic sidebar on, nothing: a drop, a folder or a section doesn't change a page's lock there.
  public func applyLock(_ locked: Bool, to tab: BrowserTab) {
    // Nothing is locked in Quick, whatever `LockedSection.isEnabled` is, nor in the Side section.
    if locked, tab.workspace?.isQuick == true || !LockedSection.canPin(tab) { return }
    guard LockedSection.isEnabled, tab.locked != locked else { return }
    tab.locked = locked
    tab.lockedURL = locked && !tab.isNewPage ? tab.url : nil
    if !locked, tab.parent == nil, FolderLayout.isMain(tab) {
      for child in tab.childTabs where child.locked && FolderLayout.isMain(child) && !child.liveState.pendingDeletion {
        LockedSection.promote(child)
      }
    }
  }

  /// A page going to the Side section, and its subpages going with it (`withSubpages`), let go of their pins: nothing
  /// is pinned there (`LockedSection.canPin`), a page paired with a main page included. Returns the pins it took, with their pinned addresses, for the way back (`SideTrip.pins`, `repin`). The move's own
  /// Undo gives them back.
  @discardableResult
  func unpinGoingToSide(_ tab: BrowserTab, withSubpages: Bool) -> [SideTrip.Pin] {
    // (Agents keeps its pages' pins beside a thread: they stay in its rows.)
    guard tab.workspace?.isAgents != true else { return [] }
    let pages = [tab] + (withSubpages ? tab.childTabs : [])
    var pins: [SideTrip.Pin] = []
    for page in pages where page.locked {
      pins.append(.init(tab: page, url: page.lockedURL))
      page.locked = false
      page.lockedURL = nil
    }
    return pins
  }

  /// The pins a page and its subpages let go of on their way to the split screen (`unpinGoingToSide`), back with them
  /// in Main: each page still in `workspace`, where it can be pinned. The caller puts them on their side of the
  /// hairline.
  func repin(_ pins: [SideTrip.Pin], in workspace: Workspace) {
    for pin in pins {
      guard let page = pin.tab, page.workspace === workspace, !page.locked, LockedSection.canPin(page) else { continue }
      page.locked = true
      page.lockedURL = pin.url
    }
  }

  /// A page a drop locks (on the Locked section, a slot above the hairline, the split screen's locked pages) takes the
  /// lock as `applyLock` gives it, and Dew Agent names it as Lock does (`onTabLocked`: moving a page into Locked renames
  /// it too). One already locked, or unlocked by the drop, isn't named.
  public func applyDroppedLock(_ locked: Bool, to tab: BrowserTab) {
    let wasLocked = tab.locked
    applyLock(locked, to: tab)
    if !wasLocked, tab.locked {
      hints.signal(.pageLocked)
      onTabLocked?(tab)
    }
  }

  /// The folder takes `locked`, and so does every page in it that isn't a subpage (wherever it is now: the split screen
  /// ones come back into it). Nothing moves: the folder shows on its side of the hairline with them.
  public func applyLock(_ locked: Bool, toFolder folder: PageFolder) {
    if locked, folder.workspace?.isQuick == true { return }
    guard LockedSection.isEnabled else { return }
    if folder.isLocked != locked { folder.isLocked = locked }
    guard let workspace = folder.workspace else { return }
    for page in workspace.tabs where page.parent == nil && page.folderID == folder.id { applyLock(locked, to: page) }
  }

  /// Pages put in a folder take its lock (rule for the Locked section: what's above the hairline is locked).
  func matchLock(of roots: [BrowserTab], to folder: PageFolder) {
    guard LockedSection.isEnabled else { return }
    for root in roots where root.parent == nil { applyLock(folder.isLocked, to: root) }
  }

  /// A page back in Main (woken, unpinned, back from the split screen) whose folder is on the other side of the hairline
  /// than its lock leaves that folder: it shows on its own side.
  func leaveFolderAcrossHairline(_ tab: BrowserTab) {
    guard LockedSection.isEnabled, tab.parent == nil, let workspace = tab.workspace, let id = tab.folderID, let folder = workspace.folder(withID: id),
          folder.isLocked != tab.locked else { return }
    tab.setMembership(nil)
  }

  // MARK: Lock / Unlock

  public func toggleLock(_ tab: BrowserTab, notify: Bool = true) {
    if !tab.locked, tab.workspace?.isQuick == true { return refuseLockInQuick() }
    if !tab.locked, !LockedSection.canPin(tab) { return refuseLockInSide(paired: tab.workspace?.attachedMain(of: tab) != nil) }
    let undoable = setLocked(!tab.locked, [tab])
    guard notify else { return }
    let title = tab.titleForTabRow
    let suffix = title.isEmpty ? "" : ": \(title)"
    fx.present(toast: .init(title: tab.locked ? "Pinned\(suffix)" : "Unpinned\(suffix)", subtitle: tab.url?.host(),
                            icon: tab.locked ? "dew.pin.fill" : "dew.pin.slash.fill", sentiment: tab.locked ? .positive : .neutral,
                            primary: !tab.displayInSideView, showsUndo: undoable))
  }

  public func lockTabs(_ tabs: [BrowserTab], locked: Bool) {
    if locked, tabs.contains(where: { $0.workspace?.isQuick == true }) { return refuseLockInQuick() }
    // Side pages in the selection stay as they are: pinned are the others.
    let pinnable = locked ? tabs.filter(LockedSection.canPin) : tabs
    if pinnable.isEmpty, !tabs.isEmpty { return refuseLockInSide(paired: false) }
    let targets = TabLockingUseCase.selectionToLock(from: pinnable)
    let undoable = setLocked(locked, targets)
    fx.present(toast: .init(title: " \(targets.count) \(targets.count == 1 ? "page" : "pages") \(locked ? "pinned" : "unpinned")",
                            icon: locked ? "dew.pin.fill" : "dew.pin.slash.fill", showsUndo: undoable))
  }

  /// Locks or unlocks `tabs` and puts each in its place (`relocate`), in the order they show. One Undo for all of them:
  /// their locks, locked addresses, pages, folders and places as they were. Returns whether it registered that Undo
  /// (not when no lock changed, nor for pages in no workspace: the toast offers Undo only then).
  @discardableResult
  private func setLocked(_ locked: Bool, _ tabs: [BrowserTab]) -> Bool {
    // (Not in Quick or the Side section, Classic sidebar or not.)
    let changing = tabs.filter { $0.locked != locked && !(locked && ($0.workspace?.isQuick == true || !LockedSection.canPin($0))) }
    guard !changing.isEmpty else { return false }
    // Lock, Lock all and the lock commands all come here (docs/analytics.md).
    if changing.contains(where: { $0.workspace?.isPrivate != true }) { Analytics.capture(.pageLockChanged(locked: locked, pages: changing.count)) }
    if locked { hints.signal(.pageLocked) }
    guard LockedSection.isEnabled else {
      // Classic sidebar: as before the Locked section, the lock alone (and "Keep locked pages on top"'s order), no Undo.
      for tab in changing {
        tab.locked = locked
        tab.lockedURL = locked ? tab.url : nil
        reorderForLockedList(tab)
        if locked { onTabLocked?(tab) }
      }
      return false
    }
    var workspaces: [Workspace] = []
    for tab in changing { if let ws = tab.workspace, !workspaces.contains(ws) { workspaces.append(ws) } }
    let snapshots = workspaces.map(LockSnapshot.init)
    // (Favorites and pages out of any list only take the lock.)
    let loose = changing.filter { $0.workspace == nil }
    for tab in loose {
      applyLock(locked, to: tab)
      if locked { onTabLocked?(tab) }
    }
    for workspace in workspaces {
      FolderLayout.normalize(workspace)
      let ordered = workspace.tabs.filter { tab in changing.contains { $0 === tab } }
      // A folder all of whose pages are locked (or unlocked) here goes with them, as by its own menu, so locking a
      // folder's only page doesn't pull that page out of the folder. One that keeps other pages lets the page go
      // (`relocate`).
      var withFolder: Set<ObjectIdentifier> = []
      for folder in workspace.folders where folder.isLocked != locked {
        // (Its pages in Main: one whose pages are in the split screen stays where it is.)
        let roots = workspace.tabs.filter { $0.parent == nil && $0.folderID == folder.id }
        guard !roots.isEmpty, roots.allSatisfy({ root in FolderLayout.isMain(root) && ordered.contains { $0 === root } }) else { continue }
        withFolder.formUnion(roots.map(ObjectIdentifier.init))
        moveAcrossHairline(folder, locked: locked, in: workspace)
        if locked { roots.forEach { onTabLocked?($0) } }
      }
      // Locked pages join the Locked section's end one after the other; unlocked ones come under the New Page button
      // last first, so they end up in their order there.
      for tab in locked ? ordered : ordered.reversed() where !withFolder.contains(ObjectIdentifier(tab)) {
        applyLock(locked, to: tab)
        if locked { onTabLocked?(tab) }
        relocate(tab)
      }
      FolderLayout.normalize(workspace)
    }
    guard !snapshots.isEmpty else { return false }
    // Each workspace's lock snapshot: its whole list.
    fx.registerUndo(title: locked ? "Pinned" : "Unpinned", menuName: locked ? "Pin" : "Unpin", stack: false, scope: .orderOf(workspaces),
                    undo: { for snapshot in snapshots { snapshot.restore(keepingAdditions: true) } }, cleanup: nil)
    return true
  }

  /// Puts a page whose lock just changed where the Locked section's rule has it (`LockedSection`):
  /// - a Main page outside folders: the Locked section's end, or the first place under the hairline;
  /// - one in a folder on the other side of the hairline: out of that folder, to the same place;
  /// - a subpage locked under a page that isn't above the hairline: a page of its own, at the Locked section's end
  ///   (as Done on its page already leaves a locked subpage on its own); under a page above it, it stays;
  /// - a subpage unlocked: it stays where it is;
  /// - a page in the split screen (one unpinned there, or in Agents, `LockedSection.canPin`): it stays, and forgets a
  ///   folder on the other side of Main's hairline.
  private func relocate(_ tab: BrowserTab) {
    guard let workspace = tab.workspace else { return }
    guard FolderLayout.isMain(tab) else { return leaveFolderAcrossHairline(tab) }
    if let parent = tab.parent {
      guard tab.locked, !(FolderLayout.isMain(parent) && LockedSection.contains(parent)) else { return }
      LockedSection.promote(tab)
    } else if let folder = FolderLayout.folder(of: tab) {
      guard folder.isLocked != tab.locked else { return }
      tab.setMembership(nil)
    }
    let own: (BrowserTab) -> Bool = { $0 === tab || $0.parent === tab }
    moveBlock(workspace.tabs.filter(own), to: LockedSection.boundaryIndex(in: workspace, excluding: own), in: workspace)
    if tab.locked { putLastAboveHairline(tab) } else { putFirstUnderHairline(tab) }
  }

  /// A page that joins the Locked section's end (locked by Lock, dropped on the hairline) shows last there: the locked
  /// folders without pages that showed after it (placed by their anchors, `FolderLayout.entries`) come before it
  /// (else a newly locked subpage would show above the last folder).
  func putLastAboveHairline(_ root: BrowserTab) {
    guard LockedSection.isEnabled, let workspace = root.workspace, !workspace.folders.isEmpty else { return }
    let entries = FolderLayout.entries(of: workspace)
    guard let place = entries.firstIndex(where: { entry in entry.families.contains { $0.root === root } }) else { return }
    for entry in entries[(place + 1)...] {
      guard case .folder(let folder, _) = entry, folder.isLocked, entry.families.isEmpty else { continue }
      folder.setAnchor(FolderAnchor(before: root.id))
    }
  }

  /// A page put first under the hairline (a New Page, one just unlocked) shows right under the New Page button: the
  /// folders without pages that showed above it there (placed by their anchors, `FolderLayout.entries`) come after it.
  func putFirstUnderHairline(_ root: BrowserTab) {
    guard LockedSection.isEnabled, let workspace = root.workspace, !workspace.folders.isEmpty else { return }
    let entries = FolderLayout.entries(of: workspace)
    guard let place = entries.firstIndex(where: { entry in entry.families.contains { $0.root === root } }) else { return }
    for entry in entries[..<place] {
      guard case .folder(let folder, _) = entry, !folder.isLocked, entry.families.isEmpty else { continue }
      folder.setAnchor(FolderAnchor(after: root.id))
    }
  }

  /// Moves `block` (pages of `workspace`, in their order) so it starts at `index` of the list as it is now.
  private func moveBlock(_ block: [BrowserTab], to index: Int, in workspace: Workspace) {
    guard !block.isEmpty else { return }
    let moving = Set(block.map(ObjectIdentifier.init))
    var array = workspace.tabs
    let before = array.prefix(max(0, index)).filter { moving.contains(ObjectIdentifier($0)) }.count
    array.removeAll { moving.contains(ObjectIdentifier($0)) }
    array.insert(contentsOf: block, at: min(max(0, index - before), array.count))
    workspace.reorderTabs(array)
  }

  // MARK: Folders

  /// "Lock Folder" / "Unlock Folder": the folder goes to the Locked section's end with its pages locked (each keeping
  /// the address it has), or comes down to the first place under the hairline with them unlocked. Subpages keep their
  /// own lock. Undoable.
  public func setLocked(_ locked: Bool, for folder: PageFolder) {
    if locked, folder.workspace?.isQuick == true { return refuseLockInQuick() }
    guard LockedSection.isEnabled, folder.isLocked != locked, let workspace = folder.workspace else { return }
    let snapshot = LockSnapshot(workspace)
    FolderLayout.normalize(workspace)
    let count = workspace.tabs.filter { $0.folderID == folder.id && FolderLayout.isMain($0) && $0.parent == nil }.count
    if !workspace.isPrivate { Analytics.capture(.pageLockChanged(locked: locked, pages: count, folder: true)) }
    moveAcrossHairline(folder, locked: locked, in: workspace)
    fx.registerUndo(title: locked ? "Folder pinned" : "Folder unpinned", menuName: locked ? "Pin Folder" : "Unpin Folder", stack: false,
                    scope: .orderOf([workspace]), undo: { snapshot.restore(keepingAdditions: true) }, cleanup: nil)
    fx.present(toast: .init(title: "\(locked ? "Pinned" : "Unpinned") “\(folder.displayName)”",
                            subtitle: count == 0 ? nil : "\(count) \(count == 1 ? "page" : "pages")",
                            icon: locked ? "dew.pin.fill" : "dew.pin.slash.fill", sentiment: locked ? .positive : .neutral,
                            primary: true, showsUndo: true))
  }

  /// The folder takes `locked` with its pages and goes to its place on that side of the hairline: the Locked section's
  /// end, or the first place under the New Page button. (Also a folder without pages dropped on the hairline or a New Page
  /// button, `TabDropResolver`.)
  func moveAcrossHairline(_ folder: PageFolder, locked: Bool, in workspace: Workspace) {
    let own: (BrowserTab) -> Bool = { $0.folderID == folder.id && FolderLayout.isMain($0) }
    let pages = workspace.tabs.filter(own)
    // Where it goes, read while it's still on its side.
    let index = LockedSection.boundaryIndex(in: workspace, excluding: own)
    let others = FolderLayout.entries(of: workspace, excluding: own)
    let lastAbove = others.last { LockedSection.holds($0) && !$0.families.isEmpty }?.families.last?.root.id
    let firstUnder = others.first { !LockedSection.holds($0) && !$0.families.isEmpty }?.families.first?.root.id
    applyLock(locked, toFolder: folder)
    moveBlock(pages, to: index, in: workspace)
    // Without pages it shows by its anchor: after the last page above the hairline, or before the first one under it.
    folder.setAnchor(locked ? FolderAnchor(after: lastAbove) : FolderAnchor(before: firstUnder))
    FolderLayout.normalize(workspace)
  }

  /// Lock in Quick: refused, with `moveOutOfQuickFirst`.
  private func refuseLockInQuick() {
    fx.present(toast: .init(title: "Pinning is off in \(Workspace.quickTitle)", subtitle: Self.moveOutOfQuickFirst, icon: "hand.raised.fill", sentiment: .negative))
  }

  /// Lock of a page in the Side section: refused (`LockedSection.canPin`). A pair is pinned through its main page.
  private func refuseLockInSide(paired: Bool) {
    fx.present(toast: .init(title: Self.sidePagesCantBePinned, subtitle: paired ? "Pin its main page to pin the pair." : "Move it to Main to pin it.",
                            icon: "hand.raised.fill", sentiment: .negative))
  }

  /// What Pin says on a page in the Side section (the toast, the command bar's Pin side page).
  public static let sidePagesCantBePinned = "Side pages can't be pinned"

  // MARK: Existing data

  /// Makes every workspace follow the Locked section's rule (`LockedSection.repair`): at launch and after a sync
  /// batch, for a Mac on an earlier build; `migrating` at the first launch with the Locked section, for the folders of
  /// data from before it. The changes are saved and synced like any made by hand.
  public func repairLockedSections(migrating: Bool = false) {
    for workspace in library.workspacesArray + library.archivedWorkspacesArray {
      if LockedSection.repair(workspace, migrating: migrating) { FolderLayout.normalize(workspace) }
    }
  }
}

/// A workspace's locks, pages' parents, folders and order, to undo a lock change (`BrowserActions.setLocked`).
@MainActor
struct LockSnapshot {
  weak var workspace: Workspace?
  let folders: FolderSnapshot
  let pages: [(tab: BrowserTab, locked: Bool, lockedURL: URL?, parent: BrowserTab?, side: Bool)]
  let folderLocks: [(folder: PageFolder, locked: Bool)]

  init(_ workspace: Workspace) {
    self.workspace = workspace
    folders = FolderSnapshot(workspace)
    pages = workspace.tabs.map { ($0, $0.locked, $0.lockedURL, $0.parent, $0.displayInSideView) }
    folderLocks = workspace.folders.map { ($0, $0.isLocked) }
  }

  /// Whether a page's or a folder's lock isn't what it was (a drop across the hairline: `TabDropResolver`).
  var locksChanged: Bool {
    pages.contains { $0.tab.locked != $0.locked } || folderLocks.contains { $0.folder.isLocked != $0.locked }
  }

  /// Back as it was, for the pages still in the workspace: their locks, locked addresses and parents, then the folders,
  /// each page's folder and the order (`FolderSnapshot.restore`). With `actions`, a page a drop brought from the split
  /// screen into Main (or the other way) goes back first. `keepingAdditions`: a change that made and removed no folder
  /// or divider (a lock, a drop across the hairline) leaves the ones made since alone.
  func restore(using actions: BrowserActions? = nil, keepingAdditions: Bool = false) {
    guard let workspace else { return }
    if let actions {
      for page in pages where page.tab.workspace === workspace && page.tab.parent == nil && page.tab.displayInSideView != page.side {
        actions.toggleTabInSideView(page.tab, userInitiated: false)
      }
    }
    for (folder, locked) in folderLocks where folder.isLocked != locked { folder.isLocked = locked }
    for page in pages where page.tab.workspace === workspace {
      if page.tab.locked != page.locked { page.tab.locked = page.locked }
      if page.tab.lockedURL != page.lockedURL { page.tab.lockedURL = page.lockedURL }
      if page.tab.parent !== page.parent, page.parent == nil || page.parent?.workspace === workspace { page.tab.parent = page.parent }
    }
    // A page in Side now (another Mac moved it since) doesn't get a pin back there (`LockedSection.canPin`).
    for page in pages where page.tab.workspace === workspace && page.tab.locked && !LockedSection.canPin(page.tab) {
      page.tab.locked = false
      page.tab.lockedURL = nil
    }
    folders.restore(keepingAdditions: keepingAdditions)
  }
}
