import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of the sidebar's list (TabListTable.swift): the list as a SwiftUI view, and its rows: each row's SwiftUI
// view in a hosting view (`RowHost`, `HostingCellView`). Kept apart so the AppKit twin shares the
// table, its controller and its drag and scroll logic, and draws its own rows.

/// A row's view as the list makes it (the twin's is an NSView).
typealias RowContent = AnyView

/// The sidebar tab list: `NSTableView`s (cell reuse, O(log n) row hit-testing, single-row move animations) whose cells
/// host the SwiftUI rows. Rows come from `SidebarRowsBuilder` (with the drag projection); the builder runs inside
/// `withObservationTracking`, so only structural changes (order, sections, nesting, collapse, drag slot) rebuild the row
/// list — titles/favicons/progress update inside the SwiftUI rows directly (a page's title, address, favicon and load
/// start or stop once per display frame at most, `SidebarRowFeed`). The Side section has its own table under
/// the Main one: it follows Main, or sits on the list's bottom edge as tall as its pages, up to 70 % of the window's
/// height (`SideSectionPlacement`; 2026-10-07 and 2026-10-08). Main's rows are the Locked section, the hairline
/// with Tidy and Clear, the New Page button, then the rest (`LockedSection`; 2026-11-11); a section's New Page
/// row stays in view on its part's top or bottom edge instead of scrolling out of sight (`TabListContainerView`).
struct TabListTable: NSViewRepresentable {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  func makeCoordinator() -> TabListController { TabListController(app: app, palette: palette) }

  func makeNSView(context: Context) -> TabListContainerView {
    let controller = context.coordinator
    let (scroll, table) = Self.makeList(controller)
    let (sideScroll, sideTable) = Self.makeList(controller)
    let container = TabListContainerView(scroll: scroll, sideScroll: sideScroll)
    controller.table = table
    controller.sideTable = sideTable
    controller.container = container
    app.tabListContainer = container
    controller.trackPointer(in: container)
    app.dragController.tabList = controller
    controller.setWorkspace(workspace)
    TabListController.listen(controller)
    return container
  }

  /// A scroll view and its table, both driven by `controller`.
  private static func makeList(_ controller: TabListController) -> (NSScrollView, NSTableView) {
    let scroll = NSScrollView()
    scroll.contentView = TabListClipView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets(top: 0, left: TabListContainerView.bleed, bottom: 0, right: TabListContainerView.bleed)
    scroll.verticalScrollElasticity = .allowed
    let table = TabListNSTableView()
    table.wantsLayer = true   // row animations run on the row views' layers
    table.headerView = nil
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.selectionHighlightStyle = .none
    table.gridStyleMask = []
    table.style = .plain
    table.usesAutomaticRowHeights = false
    table.focusRingType = .none
    table.allowsEmptySelection = true
    table.allowsColumnSelection = false
    let column = NSTableColumn(identifier: .init("rows"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.dataSource = controller
    table.delegate = controller
    scroll.documentView = table
    return (scroll, table)
  }

  func updateNSView(_ container: TabListContainerView, context: Context) {
    if app.tabListContainer !== container { app.tabListContainer = container }
    SwitchCost.measure("sidebar.update") {
      context.coordinator.palette = palette
      context.coordinator.setWorkspace(workspace)
      // Read here, so the list is updated when the window's current workspace changes, its own staying (a page clicked
      // in a workspace listed on hover becomes current; a swipe's hand-over).
      context.coordinator.rowsTakeCurrentWorkspace(app.currentWorkspace)
    }
  }

  /// Fills the offer. Without this SwiftUI measures the scroll view through Auto Layout (`fittingSize` over every
  /// visible cell) on each root layout pass: ~20 ms per scroll step / drag frame at 500 tabs.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: TabListContainerView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  static func dismantleNSView(_ nsView: TabListContainerView, coordinator: TabListController) {
    if coordinator.app.tabListContainer === nsView { coordinator.app.tabListContainer = nil }
    coordinator.stop()
  }
}

extension TabListController {
  /// The pinned New Page row's copy for `section`.
  func makeCreatePageRow(_ section: TabListSection) -> RowContent {
    AnyView(CreatePageButtonView(section: section)
      .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app))
  }

  /// The copy of a section's anchored unit (stuck on its part's top edge, or pinned on its bottom edge): its line as the
  /// list has it, and its New Page button; `titleAtTop` non-nil: the part's title row stuck above it; `unit` false: the
  /// title alone. The copy takes the clicks, and VoiceOver reads the rows themselves.
  func makeAnchoredCopy(_ section: TabListSection, titleAtTop: Bool?, unit: Bool, line: Bool, lineAtTop: Bool) -> RowContent {
    let workspace = self.workspace
    return AnyView(VStack(spacing: 0) {
      if let titleAtTop { TabListDividerView(section: section, atTop: titleAtTop) }
      if unit {
        if line, section == .main, let workspace {
          WorkspaceActionsRow(workspace: workspace, atTop: lineAtTop)
        } else if line, section == .side {
          SideLockLine()
        }
        CreatePageButtonView(section: section)
      }
    }
    .accessibilityHidden(true)
    .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app))
  }

  /// The copy of `section`'s label stuck on a part's top edge.
  func makeSectionLabelRow(_ section: TabListSection, atTop: Bool) -> RowContent {
    AnyView(TabListDividerView(section: section, atTop: atTop)
      .accessibilityHidden(true)
      .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app))
  }

  /// Solid fixed-height "Drop here to lock" copy hosted in `pinnedDrop` while Main's stuck header reveals it.
  func makeStuckDropCopy() -> RowContent {
    guard let workspace else { return AnyView(EmptyView()) }
    return AnyView(LockDropAreaCell(workspace: workspace)
      .accessibilityHidden(true)
      .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app))
  }

  /// A cell's row. A reused cell (scrolling, or a drag move handing the cell another row) must not animate from the
  /// previous row's values (indent, progress pill, hover) to this row's. `shown`: a page row's fields as the feed last
  /// took them (`SidebarRowFeed`), nil for other rows and with `DEW_ROW_UPDATES_EACH=1`. `current`: the window's current
  /// workspace as the cell gives it to its page rows (`RowCellCurrentWorkspace`), nil with `DEW_ROWS_AFTER_SWITCH_OLD=1`.
  func makeRowContent(for row: SidebarRow, atTop: Bool, shown: RowShownFields?,
                      current: RowCellCurrentWorkspace?) -> RowContent {
    // A row with the same identity in every workspace (a section's title, the line with Tidy and Clear, New Page, a drop
    // area) starts afresh in another workspace's list, as a new cell did: no state, hover or animation carried over
    // from the last workspace's row in the cell it reuses.
    let switchKey = row.id.tabID == nil ? generation : 0
    return AnyView(content(for: row, atTop: atTop)
      .id(switchKey)
      .transaction(value: TabListRowKey(id: row.id, switchKey: switchKey)) { $0.disablesAnimations = true }
      .environment(\.sidebarRowShown, shown)
      .environment(current)
      .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app))
  }

  @ViewBuilder
  private func content(for row: SidebarRow, atTop: Bool) -> some View {
    switch row.kind {
    case .header(let section):
      TabListDividerView(section: section, atTop: atTop)
    case .actions:
      if let workspace { WorkspaceActionsRow(workspace: workspace, atTop: atTop) }
    case .lockDropArea(let taken):
      // Taken: the room left by the page's row, which took its place.
      if !taken { LockDropAreaCell(workspace: workspace) }
    case .sideLockLine:
      SideLockLine()
    case .tab(let tab, let section):
      TabRowCell(tab: tab, section: section, rowID: row.id, card: row.card)
    case .createPage(let section):
      CreatePageButtonView(section: section)
    case .emptyDropArea(let section):
      EmptyAreaCell(section: section)
    case .folder(let folder):
      FolderRowView(folder: folder, card: row.card)
    case .divider(let divider, let folder):
      DividerRowView(divider: divider, folder: folder, card: row.card)
    case .folderDropArea(let folder):
      FolderDropAreaRowView(folder: folder, card: row.card ?? .init(top: true, bottom: true))
    case .newChat:
      Color.clear.frame(height: Metrics.tabRowPitch)
    case .liveWall:
      Color.clear.frame(height: Metrics.tabRowPitch)
    case .hubHeader:
      // The Agents hub's header is the private side's (`AppExtras`): none here.
      EmptyView()
    }
  }
}

/// Wraps the row with the drag-session-derived inputs (so the list's row identity doesn't depend on them).
struct TabRowCell: View {
  let tab: BrowserTab
  let section: TabListSection
  /// The table's row (page and section): it changes when the cell is given another row.
  let rowID: SidebarRow.RowID
  /// On a folder's card: indented, its part of the card behind it (`FolderCardSlice`).
  var card: SidebarRow.CardEdges? = nil
  @Environment(AppState.self) private var app

  var body: some View {
    // Only the dragged row observes the drag session (slot / indent); the others read nothing of it. The dragged page
    // is never shown in the list as a page: in a slot it's the lit outline where it lands; with no slot (over no
    // target, or another one lit) the outline of its own place, faint.
    let isDragged = tab.liveState.isDraggedInSidebar
    let drag = isDragged ? app.sidebar.tabDrag : nil
    // Held on a page's row to pair with it (`TabDragSession.attachTarget`): the slot it would have taken goes faint, as
    // its own place does with no slot, so only the row it pairs with is lit.
    // `DEW_PAIR_HOLD_SLOT=lit`: the slot stays lit, as before, for side-by-side captures.
    let inSlot = isDragged && drag?.draggedPosition != nil && (drag?.attachTarget == nil || TabRowView.pairHoldKeepsSlotLit)
    let isSub = inSlot ? (drag?.draggedIsSubTab ?? tab.isSubTab) : tab.isSubTab
    // A row's indent slides when it changes depth in place (its drag slot crossing between page and sub-page, Indent,
    // Remove indent); a cell given another row (scrolling, or a move handing it another page) takes that row's depth at
    // once. `configure` marks a row change `disablesAnimations`, under which `animation(_:value:)` skips without taking
    // the new value: the row's next update (it measures its new width) slid it instead. So the indent's animation sees
    // the row change, and is cleared there.
    TabRowView(tab: tab, section: section, isSubTab: isSub, isDragPlaceholder: drag != nil, isDragPlaceholderLit: inSlot)
      .transaction(value: rowID) {
        $0.animation = nil
        $0.disablesAnimations = true
      }
      .animationWrapper(.easeInOut(duration: 0.1), value: isSub)
      .transaction(value: rowID) { $0.disablesAnimations = false }
      .padding(.leading, card != nil ? FolderMetrics.indent : 0)
      .padding(.trailing, card != nil ? FolderMetrics.cardInset : 0)
      .padding(.top, card?.paddingTop ?? 0)
      .padding(.bottom, card?.paddingBottom ?? 0)
      .background { if let card { FolderCardSlice(edges: card) } }
  }
}

struct EmptyAreaCell: View {
  let section: TabListSection
  @Environment(AppState.self) private var app
  var body: some View {
    EmptyTabsDropAreaView(section: section, isTargeted: app.sidebar.tabDrag?.hoveredTarget == .emptyArea(section),
                          quick: app.sidebar.tabDrag == nil && app.currentWorkspace?.isQuick == true && app.currentWorkspace?.tabs.isEmpty == true,
                          quickKeys: app.glyphs(.goToQuick),
                          explains: app.sidebar.tabDrag == nil && app.currentWorkspace?.liveState.showsSections == true
                            && !HintLook.sidebarOneAtATime)
  }
}

final class RowHostingView: NSHostingView<AnyView> {
  /// Rows sit well inside the window and never use safe areas, but AppKit re-announces the safe-area keys to every
  /// descendant whenever the table's frame changes or the clip view scrolls, and each NSHostingView answers with a full
  /// SwiftUI update — ~100 row re-layouts per drag frame / scroll step at 500 tabs. Swallow those notifications.
  private static func isSafeAreaKey(_ key: String) -> Bool {
    key == "safeAreaInsets" || key == "_propagatedSafeAreaCornerInsets" || key == "safeAreaRect" || key == "safeAreaLayoutGuide"
  }
  override func willChangeValue(forKey key: String) {
    guard !Self.isSafeAreaKey(key) else { return }
    super.willChangeValue(forKey: key)
  }
  override func didChangeValue(forKey key: String) {
    guard !Self.isSafeAreaKey(key) else { return }
    super.didChangeValue(forKey: key)
  }
  override var needsLayout: Bool {
    didSet {
      guard needsLayout, !oldValue, SidebarCellCounters.invalidations != nil else { return }
      SidebarCellCounters.invalidations?[SidebarCellCounters.stack(skipping: 2, depth: 16), default: 0] += 1
    }
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { SidebarCellCounters.rowHostsJoinedWindow += 1 }
  }
  override func layout() {
    SidebarCellCounters.layouts += 1
    SidebarCellCounters.distinct?.insert(ObjectIdentifier(self))
    let t0 = CACurrentMediaTime()
    super.layout()
    SidebarCellCounters.layoutMs += (CACurrentMediaTime() - t0) * 1000
    SwitchCost.add("layout.rows", ms: (CACurrentMediaTime() - t0) * 1000)
  }
}

/// The hosting view a pinned row's copy is drawn in (`TabListContainerView.Part`).
typealias RowHost = RowHostingView

extension RowHostingView {
  convenience init() { self.init(rootView: AnyView(EmptyView())) }

  /// Before it's added: sized by the list, not by its content.
  func prepare() { sizingOptions = [] }

  /// Shows `content` with a new identity: a copy hidden while hovered would otherwise come back hovered.
  func setFresh(_ content: RowContent) { rootView = AnyView(content.id(UUID())) }

  /// Empties the host when a stuck copy or drop box is hidden.
  func clear() { rootView = AnyView(EmptyView()) }
}

/// Reusable table cell hosting a SwiftUI row.
final class HostingCellView: NSTableCellView {
  private let hosting = RowHostingView(rootView: AnyView(EmptyView()))
  /// The row it was last given (tests: `rowsMismatchFreshReading`).
  var rowID: SidebarRow.RowID?
  /// The window's current workspace as its page rows read it (`RowCellCurrentWorkspace`).
  private(set) var current = RowCellCurrentWorkspace()

  /// Its current workspace for a row it's given: the one it has if it's `workspace`, else a new one. Written, the one
  /// it has would draw the row it showed until now again (seen once per switch: the write came inside the list's layout
  /// pass, where SwiftUI updated the old row before the new one replaced it).
  func current(for workspace: Workspace?) -> RowCellCurrentWorkspace {
    if current.id != workspace?.id { current = RowCellCurrentWorkspace(workspace) }
    return current
  }

  init(identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    wantsLayer = true
    SidebarCellCounters.cellsMade += 1
    hosting.sizingOptions = []
    hosting.translatesAutoresizingMaskIntoConstraints = true
    hosting.autoresizingMask = [.width, .height]
    addSubview(hosting)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func set(_ view: RowContent) {
    SidebarCellCounters.configures += 1
    hosting.rootView = view
    hosting.frame = bounds
  }

  override func layout() {
    super.layout()
    hosting.frame = bounds
  }
}

/// A row's identity in its cell (`makeRowContent`).
private struct TabListRowKey: Hashable {
  let id: SidebarRow.RowID
  let switchKey: Int
}
