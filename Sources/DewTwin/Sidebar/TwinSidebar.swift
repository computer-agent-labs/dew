import AppKit
import DewCore

/// The sidebar (Sidebar/SidebarView.swift's `SidebarContainer`, `SidebarView` and `TabColumnView`, in AppKit): docked on
/// the frame, its column 8 pt in from the window's left edge; the workspace column (44 pt + 8), then the page column: the
/// workspace's title, its actions row, and the page list, 8 pt off the column's right and bottom edges. The list is
/// today's (`TabListController` and `TabListContainerView`, made as `TabListTable` makes them); only its rows are the
/// twin's. Hidden, it slides past the window's left edge on the shell's animation.
///
/// Built so far: the docked column and its page list. Not yet: the floating panel and its header, the workspace column's
/// tiles, the applets, the workspace's title and actions row, the cards under the list, the player card, the workspace
/// row option, the swipe between workspaces (`TwinStub`; their room is kept).
@MainActor
final class TwinSidebar: NSView {
  private let app: AppState
  private let controller: TabListController
  private let list: TabListContainerView
  private let workspaceTitle: TwinWorkspaceTitle
  private let workspaceColumn: TwinWorkspaceColumn
  private let actionsRow: TwinWorkspaceActions
  private var observation: TwinObservation?
  private var workspaceID: UUID?

  init(app: AppState) {
    self.app = app
    controller = TabListController(app: app, palette: app.palette)
    let (scroll, table) = Self.makeList(controller)
    let (sideScroll, sideTable) = Self.makeList(controller)
    list = TabListContainerView(scroll: scroll, sideScroll: sideScroll)
    workspaceTitle = TwinWorkspaceTitle(app: app)
    workspaceColumn = TwinWorkspaceColumn(app: app)
    actionsRow = TwinWorkspaceActions(app: app)
    controller.table = table
    controller.sideTable = sideTable
    controller.container = list
    controller.trackPointer(in: table)
    controller.trackPointer(in: sideTable)
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(workspaceColumn)
    addSubview(workspaceTitle)
    addSubview(actionsRow)
    addSubview(list)
    app.dragController.tabList = controller
    observation = TwinObservation(read: { [weak self] in
      _ = self?.app.currentWorkspace?.id
      _ = self?.app.workspaceRow.isOn
      _ = self?.app.actions.showsApplets(in: self?.app.currentWorkspace)
    }, changed: { [weak self] _ in self?.updateWorkspace() })
    updateWorkspace()
    E2EViewFramesTwin.tag(self, "sidebar")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func updateWorkspace() {
    if let workspace = app.currentWorkspace {
      controller.setWorkspace(workspace)
    }
    if app.workspaceRow.isOn { TwinStub.notBuilt("workspace row option") }
    needsLayout = true
  }

  /// Places the column (docked: `dockedSidebarColumn`; hidden: past the window's left edge) on the change's animation.
  func place(_ geometry: ShellGeometry, motion: Animation?) {
    let shown = geometry.input.sidebarVisible
    if geometry.sidebarPanel != nil { TwinStub.notBuilt("floating sidebar panel") }
    let column = geometry.dockedSidebarColumn
    let frame = shown ? column : column.offsetBy(dx: -(column.maxX + 24), dy: 0)
    TwinLayerMotion.set(self, frame: frame, animation: motion)
    isHidden = false
    setAccessibilityElement(shown)
  }

  override func layout() {
    super.layout()
    // SidebarView: 8 pt in, 1 pt down; the workspace column 44 pt + 8 (no column with the workspace row on).
    let row = app.workspaceRow.isOn
    let left: CGFloat = 8 + (row ? 0 : Metrics.workspaceTilePitch + 8)
    workspaceColumn.isHidden = row
    // The column: 44 pt wide, from 1 pt below the top (its tiles start 3 pt above their padding) to the bottom.
    workspaceColumn.frame = CGRect(x: 8 - 3, y: 1 - 3, width: Metrics.workspaceTilePitch, height: bounds.height - 1 + 3)
    let columnWidth = max(0, bounds.width - left - 8)
    var y: CGFloat = 1
    // TabColumnView: the applets (when shown) and 16 pt, the title (36), 2 pt, the actions row (22), then 8 − 2 pt to the
    // list (its rows' pills are 2 pt inside them).
    if let workspace = app.currentWorkspace, app.actions.showsApplets(in: workspace) {
      TwinStub.notBuilt("applets")
    } else if !row {
      y += (Metrics.workspaceTileSize - Metrics.tabPillHeight) / 2
    }
    workspaceTitle.frame = CGRect(x: left, y: y, width: columnWidth, height: Metrics.tabPillHeight)
    y += Metrics.tabPillHeight + 2
    actionsRow.frame = CGRect(x: left, y: y, width: columnWidth, height: 22)
    y += 22 + (8 - 4) - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2
    let bleed = TabListContainerView.bleed
    list.frame = CGRect(x: left - bleed, y: y, width: columnWidth + 2 * bleed, height: max(0, bounds.height - y - 8))
  }

  /// `TabListTable.makeList`: a scroll view and its table, both driven by `controller`.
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
    table.wantsLayer = true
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
}
