import Foundation
import Observation

/// Where the dragged page would land: next to `tab`, above or below it (the projection anchor), in `membership`'s folder
/// section (`FolderLayout`): next to a page, its section; above a folder's first page, in the folder or right above it.
public struct DropSlot: Equatable {
  public var tab: BrowserTab
  public var above: Bool
  public var membership: FolderMembership?
  /// In `tab`'s section.
  @MainActor
  public init(tab: BrowserTab, above: Bool) {
    self.init(tab: tab, above: above, membership: FolderLayout.membership(of: tab))
  }
  public init(tab: BrowserTab, above: Bool, membership: FolderMembership?) {
    self.tab = tab
    self.above = above
    self.membership = membership
  }
  public static func == (a: DropSlot, b: DropSlot) -> Bool { a.tab === b.tab && a.above == b.above && a.membership == b.membership }
}

/// Non-row drop targets.
public enum SidebarDropTarget: Hashable {
  case emptyArea(TabListSection)
  case createPage(TabListSection)
  case workspace(UUID)
  case newWorkspaceButton
  case splitScreen(toSide: Bool)
  /// The applets section: pins the dragged page.
  case applets
  /// An open folder without pages ("Drop pages here", also when there's no page to place a slot by): the pages go in.
  case folder(UUID)
}

/// State of an in-progress tab drag (a projection model).
/// The model is NOT mutated during the drag; the list renders a projection from this state and the
/// drop is resolved once on mouse-up (`TabDropResolver`).
@MainActor
@Observable
public final class TabDragSession {
  public let draggingTab: BrowserTab
  /// Dragged tab first, then its children, plus the multi-selection (and their children).
  public private(set) var selectedTabs: [BrowserTab]
  @ObservationIgnored public private(set) var selectedSet: Set<ObjectIdentifier>
  public var draggedPosition: DropSlot?
  /// The slot it was picked up with (its own place).
  @ObservationIgnored private var pickUp: DropSlot?
  public var draggedIsSubTab: Bool?
  public var isOutsideWindow = false
  public var hoveredTarget: SidebarDropTarget?
  /// A section the page stays out of while it looks empty: the pointer is on the empty Side section's label, which
  /// stands for Main's end (`DragController`), and the page back in its place there would move the label from under the
  /// pointer (with Main's empty area as the target, a side page put back moved the label up 40 pt, and the release
  /// found the page's own row instead).
  public var keptEmpty: TabListSection?
  /// The side panel was closed at drag start and opened in hover mode (restored at the end).
  public var openedSplitScreenForDrag = false
  /// A folder dragged by its row: its pages move together and the folder with them (`draggingTab` is its first page,
  /// shown as the folder's row). Into another folder it becomes a divider where it's dropped (`BrowserActions.mergeFolder`).
  public private(set) var draggedFolder: PageFolder?
  /// A divider dragged by its row, as a page is: its pages move together and the
  /// divider with them (`draggingTab` is its first page, shown as the divider's row). In a folder it goes where it's
  /// dropped, between dividers, never in one, taking no page (`BrowserActions.moveDivider`); outside
  /// folders it becomes a folder (`BrowserActions.makeFolder(of:at:)`).
  public private(set) var draggedDivider: PageDivider?
  /// A folder or a divider is dragged by its row: it moves in Main only, loose in a folder (never in a divider), and is
  /// never indented.
  public var movesGroup: Bool { draggedFolder != nil || draggedDivider != nil }

  public init(draggingTab tab: BrowserTab) {
    self.draggingTab = tab
    var selected: [BrowserTab] = [tab]
    func add(_ t: BrowserTab) { if !selected.contains(t) { selected.append(t) } }
    for child in tab.childTabs where !child.liveState.pendingDeletion { add(child) }
    // The selection joins the page and its subpages (a page dragged without being selected left its subpages out: they
    // showed in place, yet the drop took them along).
    if let ws = tab.workspace, ws.isSelectMode {
      for s in ws.liveState.selection {
        add(s)
        for child in s.childTabs where !child.liveState.pendingDeletion { add(child) }
      }
    }
    self.selectedTabs = selected
    self.selectedSet = Set(selected.map(ObjectIdentifier.init))

    // Initial slot: the first non-selected tab below (above: true), else the last one above (above: false), in the
    // page's own folder section, so nothing jumps at pick-up.
    if let list = tab.workspace?.tabList(for: tab), let i = list.firstIndex(of: tab) {
      let membership = FolderLayout.membership(of: tab)
      if let below = list.dropFirst(i + 1).first(where: { !selectedSet.contains(ObjectIdentifier($0)) }) {
        draggedPosition = DropSlot(tab: below, above: true, membership: membership)
      } else if let above = list.prefix(i).last(where: { !selectedSet.contains(ObjectIdentifier($0)) }) {
        draggedPosition = DropSlot(tab: above, above: false, membership: membership)
      }
    }
    pickUp = draggedPosition
  }

  /// A folder picked up by its row (one with pages): they're the selection, its first page stands for it. It starts right
  /// under its place, outside folders, so nothing jumps at pick-up.
  public init?(draggingFolder folder: PageFolder) {
    let pages = FolderLayout.pages(in: folder)
    guard let first = pages.first(where: { $0.parent == nil }) else { return nil }
    draggingTab = first
    draggedFolder = folder
    selectedTabs = pages
    selectedSet = Set(pages.map(ObjectIdentifier.init))
    let gap = FolderLayout.gap(in: folder, divider: nil, atEnd: true, excluding: { pages.contains($0) })
    if let below = gap?.below {
      draggedPosition = DropSlot(tab: below, above: true, membership: nil)
    } else if let last = gap?.last {
      draggedPosition = DropSlot(tab: Self.shownRow(last), above: false, membership: nil)
    }
    pickUp = draggedPosition
  }

  /// A divider picked up by its row (one with pages): they're the selection, its first page stands for it. It starts in
  /// its place, loose in its folder, so nothing jumps at pick-up.
  public init?(draggingDivider divider: PageDivider) {
    let pages = FolderLayout.pages(under: divider)
    guard let folder = divider.folder, let first = pages.first(where: { $0.parent == nil }) else { return nil }
    draggingTab = first
    draggedDivider = divider
    selectedTabs = pages
    selectedSet = Set(pages.map(ObjectIdentifier.init))
    let gap = FolderLayout.gap(in: folder, divider: divider, atEnd: false, excluding: { pages.contains($0) })
    let loose = FolderMembership(folderID: folder.id)
    if let below = gap?.below {
      draggedPosition = DropSlot(tab: below, above: true, membership: loose)
    } else if let last = gap?.last {
      draggedPosition = DropSlot(tab: Self.shownRow(last), above: false, membership: loose)
    }
    pickUp = draggedPosition
  }

  public func isSelected(_ tab: BrowserTab) -> Bool { selectedSet.contains(ObjectIdentifier(tab)) }

  /// Roots of the selection (tabs whose parent is not also selected), dragged tab first.
  public var roots: [BrowserTab] {
    selectedTabs.filter { tab in tab.parent.map { !isSelected($0) } ?? true }
  }

  // MARK: Rules

  /// Vertical rule over row `tab`: upper half → above, lower half → below. Rows in the selection are
  /// ignored. Returns true when a haptic `.alignment` should fire (slot changed, but not when merely
  /// crossing the same visual gap: "below A" → "above B").
  @discardableResult
  public func updateVertical(over tab: BrowserTab, fractionY: Double) -> Bool {
    guard !isSelected(tab) else { return false }
    // The page peeking out of a closed folder or divider: as its row, the end of its section.
    if let folder = FolderLayout.folder(of: tab), folder.isCollapsed { return intoEnd(of: folder, divider: nil) }
    if let divider = FolderLayout.divider(of: tab), divider.isCollapsed, let folder = divider.folder {
      return intoEnd(of: folder, divider: divider)
    }
    // A dragged folder or divider shows right there, in another folder too (a folder dropped between two pages becomes
    // a divider right there).
    let slot = DropSlot(tab: tab, above: fractionY < 0.5)
    return move(to: movesGroup ? betweenFamilies(slot) : slot)
  }

  /// A folder or divider lands after a page's subpages, never between them (`TabDropResolver.drop`): its row shows there.
  /// Among a divider's pages it goes right after that divider, loose in the folder (one level of dividers).
  private func betweenFamilies(_ slot: DropSlot) -> DropSlot {
    if let m = slot.membership, m.dividerID != nil, let divider = FolderLayout.divider(of: slot.tab) {
      return self.slot(for: FolderLayout.gap(after: divider, excluding: { self.isSelected($0) })) ?? slot
    }
    guard let gap = FolderLayout.gap(at: slot, excluding: { self.isSelected($0) }) else { return slot }
    if let below = gap.below { return DropSlot(tab: below, above: true, membership: slot.membership) }
    if let last = gap.last { return DropSlot(tab: Self.shownRow(last), above: false, membership: slot.membership) }
    return slot
  }

  /// Horizontal rule over any row (including the placeholder): x < 45 % → top level, x > 55 % → sub-page,
  /// 45–55 % keeps the previous value. Indenting is not allowed at the very top slot of a section, nor of a folder's
  /// section (the page above is in another one).
  @discardableResult
  public func updateHorizontal(fractionX: Double) -> Bool {
    // A folder or divider is never indented, nor a page into a closed folder or divider (its pages don't show).
    var subtabAllowed = !movesGroup && !inClosedSection && !(draggedPosition.map { isSelected($0.tab) } ?? false)
    if subtabAllowed, let pos = draggedPosition, let list = pos.tab.workspace?.tabList(for: pos.tab) {
      if FolderLayout.isMain(pos.tab), !(pos.tab.workspace?.folders.isEmpty ?? true) {
        // Under the page above, in the slot's section (a section's end below a page of the one before: not its subpage).
        subtabAllowed = pos.above
          ? FolderLayout.pageAbove(pos.tab, above: true, membership: pos.membership, excluding: { self.isSelected($0) }) != nil
          : FolderLayout.membership(of: pos.tab) == pos.membership
      } else if pos.above {
        let filtered = list.filter { !isSelected($0) }
        if filtered.firstIndex(of: pos.tab) == 0 { subtabAllowed = false }
      }
    }
    if fractionX < 0.45 || !subtabAllowed {
      if draggedIsSubTab != false { draggedIsSubTab = false; return true }
    } else if fractionX > 0.55 {
      if draggedIsSubTab != true { draggedIsSubTab = true; return true }
    }
    return false
  }

  /// Entering the "New Page" drop target: slot = below the last non-selected tab of that list (none when the dragged
  /// pages are the list's only ones: the page is shown in its place there, in that list).
  public func enterCreatePage(section: TabListSection, in workspace: Workspace) {
    let list: [BrowserTab]
    switch section {
    case .main: list = workspace.primaryTabs
    case .side: list = workspace.secondaryTabs
    }
    if section == .main, !workspace.folders.isEmpty {
      // Main's end, outside any folder (one ending the list keeps its pages). A folder or divider holding every Main page:
      // its first page's row (as in `intoEnd`), so a divider becomes a folder there.
      let last = FolderLayout.shownOrder(of: workspace, hidden: false).last { !isSelected($0) } ?? (movesGroup ? roots.first : nil)
      draggedPosition = last.map { DropSlot(tab: Self.shownRow($0), above: false, membership: nil) }
    } else {
      draggedPosition = list.last(where: { !isSelected($0) }).map { DropSlot(tab: $0, above: false) }
    }
    hoveredTarget = .createPage(section)
  }

  /// Pointer on a drop target that isn't a slot in the list (workspace tile, "+", split screen, applets, a section's
  /// empty area). One target at a time, and a release drops the page on the target shown: the list shows no slot
  /// meanwhile, the page in its place. Returns true when a haptic
  /// `.alignment` should fire: each workspace tile the page moves onto, the "+" below them, the applets and an empty
  /// area tick like a new slot in the list. The gap between two tiles is
  /// no target, so the next tile ticks again.
  @discardableResult
  public func enter(_ target: SidebarDropTarget) -> Bool {
    guard hoveredTarget != target else { return false }
    hoveredTarget = target
    if draggedPosition != nil { draggedPosition = nil }
    switch target {
    case .workspace, .newWorkspaceButton, .applets, .emptyArea, .folder: return true
    case .splitScreen, .createPage: return false
    }
  }

  /// Over a folder's row (`rowOf` the folder's rows): its upper half is right above the folder, outside it; its lower half
  /// the top of the folder. A closed folder, or one whose only pages are dragged, takes the pages at its end (`intoEnd`);
  /// one without pages is one target, its drop area lit.
  /// Returns true when a haptic should fire.
  @discardableResult
  public func updateOverFolder(_ folder: PageFolder, fractionY: Double) -> Bool {
    // The dragged folder's own row (its place in the list): the slot stays.
    guard folder !== draggedFolder else { return false }
    let excluded: (BrowserTab) -> Bool = { self.isSelected($0) }
    let hasPages = FolderLayout.pages(in: folder).contains { !isSelected($0) }
    guard !folder.isCollapsed, hasPages,
          let gap = fractionY < 0.5 ? FolderLayout.gap(above: folder, excluding: excluded)
            : FolderLayout.gap(in: folder, divider: nil, atEnd: false, excluding: excluded) else {
      // An open folder without any pages: its "Drop pages here" lights up.
      if !folder.isCollapsed, FolderLayout.pages(in: folder).isEmpty { return enter(.folder(folder.id)) }
      return intoEnd(of: folder, divider: nil)
    }
    return update(to: gap)
  }

  /// Over a divider's row: its upper half is right above it, loose in the folder; its lower half the top of its pages. A
  /// closed divider, or one without other pages, takes the pages at its end (`intoEnd`). A dragged folder or divider
  /// never goes in one: right above it, or right after it.
  @discardableResult
  public func updateOverDivider(_ divider: PageDivider, fractionY: Double) -> Bool {
    // The dragged divider's own row (its place in the list): the slot stays.
    guard let folder = divider.folder, divider !== draggedDivider else { return false }
    let excluded: (BrowserTab) -> Bool = { self.isSelected($0) }
    let top = FolderLayout.gap(in: folder, divider: divider, atEnd: false, excluding: excluded)
    if fractionY < 0.5, var above = top {
      above.membership = FolderMembership(folderID: folder.id)
      return update(to: above)
    }
    if movesGroup { return intoEnd(of: folder, divider: divider) }
    let hasPages = FolderLayout.pages(under: divider).contains { !isSelected($0) }
    guard !divider.isCollapsed, hasPages, let top else { return intoEnd(of: folder, divider: divider) }
    return update(to: top)
  }

  /// The end of a folder (closed, or without other pages), or of a divider's pages: what its row and its page peeking
  /// out stand for. The dragged page shows there, on the card, as in any slot (the same dashed drop
  /// area as pages); a dragged folder or divider goes right after the divider, loose. With no page to place a slot by
  /// (Main empty but for the folder), an open folder is one target and a closed one takes nothing.
  private func intoEnd(of folder: PageFolder, divider: PageDivider?) -> Bool {
    let excluded: (BrowserTab) -> Bool = { self.isSelected($0) }
    let found = movesGroup ? (divider.flatMap { FolderLayout.gap(after: $0, excluding: excluded) }
                              ?? FolderLayout.gap(in: folder, divider: nil, atEnd: true, excluding: excluded))
      : FolderLayout.gap(in: folder, divider: divider, atEnd: true, excluding: excluded)
    guard let gap = found else {
      return enter(.folder(folder.id))
    }
    if gap.below == nil && gap.last == nil {
      // No other page to place it by (Main has only the dragged ones): their first page's row, in that section.
      if let first = roots.first, FolderLayout.isMain(first), first.workspace === folder.workspace {
        return move(to: DropSlot(tab: first, above: false, membership: gap.membership))
      }
      // A page from elsewhere with Main empty: a closed folder has nothing to show it by, so it takes nothing.
      if folder.isCollapsed {
        leaveTargets()
        return false
      }
      return enter(.folder(folder.id))
    }
    return update(to: gap)
  }

  /// `tab`, or its page when it's a subpage hidden under it (the list has no row for it).
  private static func shownRow(_ tab: BrowserTab) -> BrowserTab {
    if let parent = tab.parent, parent.collapseChildren { return parent }
    return tab
  }

  /// The slot is in a closed folder or divider (not a subpage's own place, where it keeps its indent).
  private var inClosedSection: Bool {
    guard let slot = draggedPosition, slot != pickUp || !draggingTab.isSubTab, let m = slot.membership,
          let folder = slot.tab.workspace?.folder(withID: m.folderID) else {
      return false
    }
    return folder.isCollapsed || m.dividerID.flatMap(folder.divider(withID:))?.isCollapsed == true
  }

  /// The row standing for the closed folder or divider the slot is in: the folder's when it's closed (its dividers don't
  /// show then), else the divider's. Nil for a slot anywhere else. What a drop there goes into (`DragController`'s drop-in).
  public var closedRowID: UUID? {
    guard inClosedSection, let m = draggedPosition?.membership,
          let folder = draggedPosition?.tab.workspace?.folder(withID: m.folderID) else { return nil }
    return folder.isCollapsed ? folder.id : m.dividerID
  }

  /// The slot for `gap` (above the page under it, or below the last page).
  private func update(to gap: FolderLayout.Gap) -> Bool {
    slot(for: gap).map(move(to:)) ?? false
  }

  private func slot(for gap: FolderLayout.Gap?) -> DropSlot? {
    if let below = gap?.below { return DropSlot(tab: below, above: true, membership: gap?.membership) }
    if let last = gap?.last { return DropSlot(tab: Self.shownRow(last), above: false, membership: gap?.membership) }
    return nil
  }

  /// Takes `slot`. A haptic fires for a new place, not when only crossing the same gap ("below A" → "above B" in one
  /// section).
  private func move(to slot: DropSlot) -> Bool {
    guard draggedPosition != slot else { return false }
    let haptic = draggedPosition.map { $0.tab === slot.tab || $0.above == slot.above || $0.membership != slot.membership } ?? true
    draggedPosition = slot
    if hoveredTarget != nil { hoveredTarget = nil }
    return haptic
  }

  /// Pointer over no target (off every target, show nothing and cancel): no slot and no target, the
  /// page shown in its place with its own indent; released there, nothing happens.
  public func leaveTargets() {
    if hoveredTarget != nil { hoveredTarget = nil }
    if draggedPosition != nil { draggedPosition = nil }
    if draggedIsSubTab != nil { draggedIsSubTab = nil }
  }
}
