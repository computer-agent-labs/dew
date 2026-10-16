import Foundation
import Observation

/// Where the dragged page would land: next to `tab`, above or below it (the projection anchor).
public struct DropSlot: Equatable {
  public var tab: BrowserTab
  public var above: Bool
  public init(tab: BrowserTab, above: Bool) { self.tab = tab; self.above = above }
  public static func == (a: DropSlot, b: DropSlot) -> Bool { a.tab === b.tab && a.above == b.above }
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

    // Initial slot: the first non-selected tab below (above: true), else the last one above (above: false),
    // so nothing jumps at pick-up.
    if let list = tab.workspace?.tabList(for: tab), let i = list.firstIndex(of: tab) {
      if let below = list.dropFirst(i + 1).first(where: { !selectedSet.contains(ObjectIdentifier($0)) }) {
        draggedPosition = DropSlot(tab: below, above: true)
      } else if let above = list.prefix(i).last(where: { !selectedSet.contains(ObjectIdentifier($0)) }) {
        draggedPosition = DropSlot(tab: above, above: false)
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
  /// 45–55 % keeps the previous value. Indenting is not allowed at the very top slot of a section.
  @discardableResult
  public func updateHorizontal(fractionX: Double) -> Bool {
    var subtabAllowed = true
    if let pos = draggedPosition, pos.above, let list = pos.tab.workspace?.tabList(for: pos.tab) {
      let filtered = list.filter { !isSelected($0) }
      if filtered.firstIndex(of: pos.tab) == 0 { subtabAllowed = false }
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
    case .workspace, .newWorkspaceButton, .applets, .emptyArea: return true
    case .splitScreen, .createPage: return false
    }
  }

  /// Pointer over no target (off every target "show nothing, cancel"): no slot and no target, the
  /// page shown in its place with its own indent; released there, nothing happens.
  public func leaveTargets() {
    if hoveredTarget != nil { hoveredTarget = nil }
    if draggedPosition != nil { draggedPosition = nil }
    if draggedIsSubTab != nil { draggedIsSubTab = nil }
  }
}
