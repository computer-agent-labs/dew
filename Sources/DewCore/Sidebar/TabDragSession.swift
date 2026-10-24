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
  /// A closed or empty folder: the pages go in, at its end.
  case folder(UUID)
  /// A closed or empty divider: the pages go under it, at its end.
  case divider(UUID)
}

/// State of an in-progress tab drag, as a projection model.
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
  public var draggedIsSubTab: Bool?
  public var isOutsideWindow = false
  public var hoveredTarget: SidebarDropTarget?
  /// A section the page stays out of while it looks empty: the pointer is on the empty Side section's label, which
  /// stands for Main's end (`DragController`), and the page back in its place there would move the label from under the
  /// pointer (Main's empty area as the target put a side page back, the label went up 40 pt, and the
  /// release found the page's own row instead).
  public var keptEmpty: TabListSection?
  /// The side panel was closed at drag start and opened in hover mode (restored at the end).
  public var openedSplitScreenForDrag = false

  public init(draggingTab tab: BrowserTab) {
    self.draggingTab = tab
    var selected: [BrowserTab] = [tab]
    func add(_ t: BrowserTab) { if !selected.contains(t) { selected.append(t) } }
    for child in tab.childTabs where !child.liveState.pendingDeletion { add(child) }
    if let ws = tab.workspace, ws.isSelectMode {
      selected = [tab]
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
    let above = fractionY < 0.5
    let new = DropSlot(tab: tab, above: above)
    guard draggedPosition != new else { return false }
    let haptic = draggedPosition.map { $0.tab === tab || $0.above == above } ?? true
    draggedPosition = new
    if hoveredTarget != nil { hoveredTarget = nil }
    return haptic
  }

  /// Horizontal rule over any row (including the placeholder): x < 45 % → top level, x > 55 % → sub-page,
  /// 45–55 % keeps the previous value. Indenting is not allowed at the very top slot of a section, nor of a folder's
  /// section (the page above is in another one).
  @discardableResult
  public func updateHorizontal(fractionX: Double) -> Bool {
    var subtabAllowed = true
    if let pos = draggedPosition, pos.above, let list = pos.tab.workspace?.tabList(for: pos.tab) {
      if FolderLayout.isMain(pos.tab), !(pos.tab.workspace?.folders.isEmpty ?? true) {
        subtabAllowed = FolderLayout.pageAbove(pos.tab, above: true, membership: pos.membership, excluding: { self.isSelected($0) }) != nil
      } else {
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
    draggedPosition = list.last(where: { !isSelected($0) }).map { DropSlot(tab: $0, above: false) }
    hoveredTarget = .createPage(section)
  }

  /// Pointer on a drop target that isn't a slot in the list (workspace tile, "+", split screen, applets, a section's
  /// empty area). One target at a time: the list shows no slot meanwhile, the page in its place. Returns true when a
  /// haptic `.alignment` should fire: each workspace tile the page moves onto, the "+" below them, the applets and an
  /// empty area tick like a new slot in the list. The gap between two
  /// tiles is no target, so the next tile ticks again.
  @discardableResult
  public func enter(_ target: SidebarDropTarget) -> Bool {
    guard hoveredTarget != target else { return false }
    hoveredTarget = target
    if draggedPosition != nil { draggedPosition = nil }
    switch target {
    case .workspace, .newWorkspaceButton, .applets, .emptyArea, .folder, .divider: return true
    case .splitScreen, .createPage: return false
    }
  }

  /// Over a folder's row (`rowOf` the folder's rows): its upper half is right above the folder, outside it; its lower half
  /// the top of the folder. A closed folder, or one without other pages, takes the pages (one lit target, `enter`).
  /// Returns true when a haptic should fire.
  @discardableResult
  public func updateOverFolder(_ folder: PageFolder, fractionY: Double) -> Bool {
    let excluded: (BrowserTab) -> Bool = { self.isSelected($0) }
    let hasPages = FolderLayout.pages(in: folder).contains { !isSelected($0) }
    guard !folder.isCollapsed, hasPages,
          let gap = fractionY < 0.5 ? FolderLayout.gap(above: folder, excluding: excluded)
            : FolderLayout.gap(in: folder, divider: nil, atEnd: false, excluding: excluded) else {
      return enter(.folder(folder.id))
    }
    return update(to: gap)
  }

  /// Over a divider's row: its upper half is the end of the section above, its lower half the top of the divider's. A
  /// closed divider, or one without other pages, takes the pages (one lit target).
  @discardableResult
  public func updateOverDivider(_ divider: PageDivider, fractionY: Double) -> Bool {
    guard let folder = divider.folder else { return false }
    let excluded: (BrowserTab) -> Bool = { self.isSelected($0) }
    let hasPages = FolderLayout.pages(under: divider).contains { !isSelected($0) }
    guard !divider.isCollapsed, hasPages, let gap = FolderLayout.gap(in: folder, divider: divider, atEnd: false, excluding: excluded) else {
      return enter(.divider(divider.id))
    }
    if fractionY < 0.5, let index = folder.dividers.firstIndex(of: divider) {
      // The section above's end: the same place, in that section.
      let above = index > 0 ? folder.dividers[index - 1] : nil
      return update(to: FolderLayout.Gap(below: gap.below, last: gap.last,
                                         membership: FolderMembership(folderID: folder.id, dividerID: above?.id)))
    }
    return update(to: gap)
  }

  /// The slot for `gap` (above the page under it, or below the last page).
  private func update(to gap: FolderLayout.Gap) -> Bool {
    let slot: DropSlot
    if let below = gap.below {
      slot = DropSlot(tab: below, above: true, membership: gap.membership)
    } else if let last = gap.last {
      slot = DropSlot(tab: last, above: false, membership: gap.membership)
    } else {
      return false
    }
    guard draggedPosition != slot else { return false }
    let haptic = draggedPosition.map { $0.tab === slot.tab || $0.above == slot.above } ?? true
    draggedPosition = slot
    if hoveredTarget != nil { hoveredTarget = nil }
    return haptic
  }

  /// Pointer over no target (off every target "show nothing, cancel"): no slot and no target, the
  /// page shown in its place with its own indent; released there, nothing happens.
  public func leaveTargets() {
    if hoveredTarget != nil { hoveredTarget = nil }
    if draggedPosition != nil { draggedPosition = nil }
    if draggedIsSubTab != nil { draggedIsSubTab = nil }
  }
}
