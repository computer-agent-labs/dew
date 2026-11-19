import AppKit
import DewCore

// The twin's side of TabListTable+SwiftUI.swift: the sidebar list's rows as AppKit views. The table, its controller and
// its drag and scroll logic are today's (TabListTable.swift). A row's content is a description the cell applies to the
// view it already has (a recycled cell keeps its row view, as today's keeps its hosting view): no view is built per
// configure.

/// What a row shows: the list hands it to a cell (`HostingCellView.set`) or a pinned copy (`RowHost.setFresh`).
struct RowContent {
  enum Kind {
    case page(BrowserTab, TabListSection, isSubTab: Bool, card: SidebarRow.CardEdges?)
    case folder(PageFolder, card: SidebarRow.CardEdges?)
    case sectionLabel(TabListSection, atTop: Bool)
    case createPage(TabListSection?)
    case divider(PageDivider, PageFolder, card: SidebarRow.CardEdges?)
    case emptyDropArea(TabListSection)
    case folderDropArea(PageFolder, card: SidebarRow.CardEdges)
    /// A section's anchored unit stuck or pinned on its part's edge (`makeAnchoredCopy`).
    case anchored(TabListSection, titleAtTop: Bool?, unit: Bool, line: Bool, lineAtTop: Bool, workspace: Workspace?)
    /// The Locked section's end: its Tidy and Clear line (`WorkspaceActionsRow` in the list).
    case actions(Workspace, atTop: Bool)
    case sideLockLine
    /// "Drop here to lock"; `taken`: only its room past a page's row, drawn empty (the page's row took its place).
    case lockDropArea(taken: Bool)
    case notBuilt(String)
  }

  let app: AppState
  let kind: Kind
  /// A page row's title, address, favicon and load as the list's feed last took them (`SidebarRowFeed`); nil for other
  /// rows and with `DEW_ROW_UPDATES_EACH=1` (the row reads its page itself).
  var shown: RowShownFields?
  /// The window's current workspace as the cell gives it to a page row (`RowCellCurrentWorkspace`; today's
  /// `.environment(current)`); nil for other rows and with `DEW_ROWS_AFTER_SWITCH_OLD=1` (the row reads the window's).
  var cellCurrent: RowCellCurrentWorkspace?
  /// The window's inputs as the list watches them for its page rows (`TwinRowInputs`, the same object for every row);
  /// nil for other rows and with `DEW_ROW_INPUTS_EACH=1` (the row reads the window's).
  var inputs: TwinRowInputs?
  /// A row with the same identity in every workspace (a section's title, the line, New Page, a drop area) starts afresh
  /// in another workspace's list (TabListTable+SwiftUI.swift's `.id(switchKey)`): a different key, no view reused.
  var switchKey = 0
  /// A swipe preview's page row (`TwinTabRow.drawOnly`): drawn only, observing only while its preview is on screen;
  /// false for the list's rows and with `DEW_PREVIEW_ROWS_FULL=1`.
  var drawOnly = false

  /// Applies itself to `current` when it's the right kind, else makes a view.
  @MainActor func view(reusing current: NSView?) -> NSView {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("cell.content", launchTally) }
    switch kind {
    case let .page(tab, section, isSubTab, card):
      if let card {
        if let carded = current as? TwinCardedTabRow {
          carded.row.show(tab, section: section, isSubTab: isSubTab, feed: shown, cellCurrent: cellCurrent, inputs: inputs)
          carded.show(card)
          return carded
        }
        let row = TwinTabRow(app: app, tab: tab, section: section, isSubTab: isSubTab, feed: shown, cellCurrent: cellCurrent,
                             inputs: inputs, drawOnly: drawOnly)
        return TwinCardedTabRow(app: app, row: row, edges: card)
      }
      if let row = current as? TwinTabRow {
        row.show(tab, section: section, isSubTab: isSubTab, feed: shown, cellCurrent: cellCurrent, inputs: inputs)
        return row
      }
      return TwinTabRow(app: app, tab: tab, section: section, isSubTab: isSubTab, feed: shown, cellCurrent: cellCurrent,
                        inputs: inputs, drawOnly: drawOnly)
    case let .folder(folder, card):
      if let card {
        if let carded = current as? TwinCardedFolderRow {
          carded.row.show(folder)
          carded.show(card)
          return carded
        }
        return TwinCardedFolderRow(app: app, row: TwinFolderRow(app: app, folder: folder), edges: card)
      }
      if let row = current as? TwinFolderRow {
        row.show(folder)
        return row
      }
      return TwinFolderRow(app: app, folder: folder)
    case let .sectionLabel(section, atTop):
      if let label = current as? TwinSectionLabel {
        label.show(section, atTop: atTop)
        return label
      }
      return TwinSectionLabel(app: app, section: section, atTop: atTop)
    case .createPage(let section):
      if let row = current as? TwinCreatePageRow {
        row.show(section)
        return row
      }
      return TwinCreatePageRow(app: app, section: section)
    case let .divider(divider, folder, card):
      if let row = current as? TwinDividerRow {
        row.show(divider, folder: folder, card: card)
        return row
      }
      return TwinDividerRow(app: app, divider: divider, folder: folder, card: card)
    case .emptyDropArea(let section):
      if let area = current as? TwinEmptyDropArea {
        area.show(section)
        return area
      }
      return TwinEmptyDropArea(app: app, section: section)
    case let .folderDropArea(folder, card):
      if let area = current as? TwinFolderDropArea {
        area.show(folder, card: card)
        return area
      }
      return TwinFolderDropArea(app: app, folder: folder, card: card)
    case let .anchored(section, titleAtTop, unit, line, lineAtTop, workspace):
      let copy = (current as? TwinAnchoredCopy) ?? TwinAnchoredCopy(app: app)
      copy.show(section, titleAtTop: titleAtTop, unit: unit, line: line, lineAtTop: lineAtTop, workspace: workspace)
      return copy
    case let .actions(workspace, atTop):
      if let row = current as? TwinActionsListRow {
        row.show(workspace: workspace, atTop: atTop)
        return row
      }
      return TwinActionsListRow(app: app, workspace: workspace, atTop: atTop)
    case .sideLockLine:
      return (current as? TwinSideLockLine) ?? TwinSideLockLine(app: app)
    case .lockDropArea(let taken):
      // Taken: the room left by the page's row, which took its place (`if !taken { LockDropAreaCell() }`).
      if taken { return current.flatMap { type(of: $0) == NSView.self ? $0 : nil } ?? NSView() }
      return (current as? TwinLockDropArea) ?? TwinLockDropArea(app: app)
    case .notBuilt(let what):
      TwinStub.notBuilt(what)
      return current.flatMap { $0 is TwinTabRow || $0 is TwinCardedTabRow || $0 is TwinFolderRow || $0 is TwinSectionLabel || $0 is TwinCreatePageRow
        || $0 is TwinDividerRow || $0 is TwinCardedFolderRow || $0 is TwinEmptyDropArea || $0 is TwinFolderDropArea
        || $0 is TwinActionsListRow || $0 is TwinSideLockLine || $0 is TwinLockDropArea ? nil : $0 } ?? NSView()
    }
  }
}

/// The view a pinned row's copy is drawn in (`TabListContainerView.Part`).
final class RowHost: NSView {
  private var content: NSView?

  /// Before it's added: sized by the list, not by its content.
  func prepare() {}

  /// Counted as today's (a `RowHostingView` there): `rowHostsJoinedWindow`.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { SidebarCellCounters.rowHostsJoinedWindow += 1 }
  }

  /// Shows `content` afresh (a copy never starts out hovered).
  func setFresh(_ row: RowContent) {
    content?.removeFromSuperview()
    let view = row.view(reusing: nil)
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    addSubview(view)
    content = view
  }
}

/// Reusable table cell holding a row's view.
final class HostingCellView: NSTableCellView, TwinPixelSnapped {
  private var content: NSView?
  /// How far its content was moved down to a whole window pixel (`placeContent`).
  private(set) var pixelSnap: CGFloat = 0
  /// The row it was last given (tests: `rowsMismatchFreshReading`; TabListTable+SwiftUI.swift's has it too).
  var rowID: SidebarRow.RowID?
  /// The window's current workspace as its page rows read it (`RowCellCurrentWorkspace`; TabListTable+SwiftUI.swift's
  /// has it too).
  private(set) var current = RowCellCurrentWorkspace()

  /// Its current workspace for a row it's given: the one it has if it's `workspace`, else a new one. Written, the one it
  /// has would draw the row it showed until now again (today's: the write came inside the list's layout pass, before
  /// the new row replaced the old one).
  func current(for workspace: Workspace?) -> RowCellCurrentWorkspace {
    if current.id != workspace?.id { current = RowCellCurrentWorkspace(workspace) }
    return current
  }

  init(identifier: NSUserInterfaceItemIdentifier) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("cell.init", launchTally) }
    super.init(frame: .zero)
    self.identifier = identifier
    SidebarCellCounters.cellsMade += 1
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// The switch key of the row last shown (`RowContent.switchKey`).
  private var shownKey = 0

  func set(_ row: RowContent) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("cell.set", launchTally) }
    SidebarCellCounters.configures += 1
    let view = row.view(reusing: row.switchKey == shownKey ? content : nil)
    shownKey = row.switchKey
    if view !== content {
      content?.removeFromSuperview()
      content = view
      addSubview(view)
    }
    placeContent()
  }

  /// The row at the cell's bounds, moved down to the next whole pixel in the window when the cell starts between two:
  /// SwiftUI lays every view out on whole pixels in the window (a half going down), and rows under a section's label
  /// (24.5 / 32.5 pt) start on a half point, where the twin's text and icons were drawn a pixel off.
  private func placeContent() {
    guard let content else { return }
    var frame = bounds
    // Within its table: the half points come from the rows' heights (a section label's 24.5 / 32.5 pt). The list's own
    // scroll isn't rounded again (today's rows keep the place they were laid out in as the list scrolls; measured: a
    // drag's rows rounded in the window sat a pixel low).
    var table: NSView? = superview
    while let t = table, !(t is NSTableView) { table = t.superview }
    if let window, let table {
      let p = convert(NSPoint(x: 0, y: isFlipped ? bounds.minY : bounds.maxY), to: table)
      let top = table.isFlipped ? p.y : table.bounds.height - p.y
      let shift = TwinPixel.round(top, scale: window.backingScaleFactor) - top
      // Not while a page is dragged: today's rows making room for it keep their unrounded places (snapped,
      // every row of a drag sat a pixel below today's; measured, not explained).
      let dragging = (NSApp.delegate as? AppDelegate)?.appState?.sidebar.tabDrag != nil
      let snap = abs(shift) > 0.001 && !dragging ? shift : 0
      // Its shapes take the snap back (`TwinPixel.cellSnap`): laid out again when it changes.
      if snap != pixelSnap { pixelSnap = snap; content.needsLayout = true }
      frame.origin.y += isFlipped ? pixelSnap : -pixelSnap
    }
    if content.frame != frame { content.frame = frame }
  }

  // Launch tally: the cell and its row joining the window (layers, tracking areas, tooltips), and its tracking areas.
  // Counted as today's row hosting view counts its joins (`rowHostsJoinedWindow`, UISidebarSwitchRowsTests): the cell
  // is what stays in the window when a switch gives it its new row in place (`giveRowsInPlace`), as today's hosting
  // view does; its row view inside may be another (`set`), which has no accessibility focus to render.
  override func viewDidMoveToWindow() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("cell.moveToWindow", launchTally) }
    super.viewDidMoveToWindow()
    if window != nil { SidebarCellCounters.rowHostsJoinedWindow += 1 }
    placeContent()
  }

  /// The row view the cell is in, followed as the table moves it (a row inserted or gone above): the content's pixel
  /// snap goes with it (`placeContent`).
  private var rowViewMoves: NSObjectProtocol?
  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    if let rowViewMoves { NotificationCenter.default.removeObserver(rowViewMoves) }
    rowViewMoves = nil
    guard let rowView = superview else { return }
    rowView.postsFrameChangedNotifications = true
    rowViewMoves = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: rowView, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { self?.placeContent() }
    }
  }

  override func updateTrackingAreas() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("cell.trackingAreas", launchTally) }
    super.updateTrackingAreas()
  }

  /// What marked the cell as needing layout, by the call stack (today's RowHostingView; perf harness only, nil as
  /// shipped: one check per invalidation).
  override var needsLayout: Bool {
    didSet {
      guard needsLayout, !oldValue, SidebarCellCounters.invalidations != nil else { return }
      SidebarCellCounters.invalidations?[SidebarCellCounters.stack(skipping: 2, depth: 16), default: 0] += 1
    }
  }

  /// Counted as today's row host counts its passes, so the shell-perf trials read both the same.
  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("cell.layout", launchTally) }
    SidebarCellCounters.layouts += 1
    SidebarCellCounters.distinct?.insert(ObjectIdentifier(self))
    let t0 = CACurrentMediaTime()
    super.layout()
    placeContent()
    SidebarCellCounters.layoutMs += (CACurrentMediaTime() - t0) * 1000
    SwitchCost.add("layout.rows", ms: (CACurrentMediaTime() - t0) * 1000)
  }
}

extension TabListController {
  func makeCreatePageRow(_ section: TabListSection) -> RowContent {
    RowContent(app: app, kind: .createPage(section))
  }

  func makeAnchoredCopy(_ section: TabListSection, titleAtTop: Bool?, unit: Bool, line: Bool, lineAtTop: Bool) -> RowContent {
    RowContent(app: app, kind: .anchored(section, titleAtTop: titleAtTop, unit: unit, line: line, lineAtTop: lineAtTop, workspace: workspace))
  }

  func makeSectionLabelRow(_ section: TabListSection, atTop: Bool) -> RowContent {
    RowContent(app: app, kind: .sectionLabel(section, atTop: atTop))
  }

  /// A cell's row. A row with the same identity in every workspace (a section's title, the line with Tidy and Clear, New
  /// Page, a drop area) starts afresh in another workspace's list, as a new cell did: no state or hover carried over
  /// from the last workspace's row in the cell it reuses (today's `.id(switchKey)`). `shown`: a page row's fields as the
  /// feed last took them (today's `.environment(\.sidebarRowShown, shown)`). `current`: the window's current workspace as
  /// the cell gives it to its page rows (today's `.environment(current)`), nil with `DEW_ROWS_AFTER_SWITCH_OLD=1`. A page
  /// row also gets the window's inputs, watched once for all of them (`TwinRowInputs`).
  func makeRowContent(for row: SidebarRow, atTop: Bool, shown: RowShownFields?,
                      current: RowCellCurrentWorkspace?) -> RowContent {
    var content = makeRowContentKind(for: row, atTop: atTop)
    content.switchKey = row.id.tabID == nil ? generation : 0
    content.shown = shown
    content.cellCurrent = current
    if case .page = content.kind { content.inputs = TwinRowInputs.of(app) }
    return content
  }

  private func makeRowContentKind(for row: SidebarRow, atTop: Bool) -> RowContent {
    switch row.kind {
    case .tab(let tab, let section):
      return RowContent(app: app, kind: .page(tab, section, isSubTab: tab.isSubTab, card: row.card))
    case .header(let section): return RowContent(app: app, kind: .sectionLabel(section, atTop: atTop))
    case .actions:
      // (Today's shows nothing without the list's workspace.)
      guard let workspace else { return RowContent(app: app, kind: .notBuilt("the Tidy and Clear line without a workspace")) }
      return RowContent(app: app, kind: .actions(workspace, atTop: atTop))
    case .sideLockLine: return RowContent(app: app, kind: .sideLockLine)
    case .lockDropArea(let taken): return RowContent(app: app, kind: .lockDropArea(taken: taken))
    case .createPage(let section): return RowContent(app: app, kind: .createPage(section))
    case .emptyDropArea(let section): return RowContent(app: app, kind: .emptyDropArea(section))
    case .folder(let folder): return RowContent(app: app, kind: .folder(folder, card: row.card))
    case .divider(let divider, let folder): return RowContent(app: app, kind: .divider(divider, folder, card: row.card))
    case .folderDropArea(let folder): return RowContent(app: app, kind: .folderDropArea(folder, card: row.card ?? .init(top: true, bottom: true)))
    }
  }
}

/// `makeAnchoredCopy` (TabListTable+SwiftUI.swift's `VStack`): the part's title stuck above (`titleAtTop`), then the
/// section's line when it has one, then its New Page button; hidden from VoiceOver, which reads the rows themselves.
@MainActor
final class TwinAnchoredCopy: NSView {
  private let app: AppState
  private var title: TwinSectionLabel?
  /// Main's Tidy and Clear line, or Side's line over its locked pages.
  private var lineView: NSView?
  private var create: TwinCreatePageRow?
  private var titleAtTop: Bool?
  private var unit = true
  private var line = false
  private var lineAtTop = false
  private var section: TabListSection = .main

  init(app: AppState) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("anchoredCopy.init", launchTally) }
    self.app = app
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// (`.accessibilityHidden(true)`: VoiceOver reads the rows themselves, not their copy.)
  override func accessibilityChildren() -> [Any]? { [] }

  func show(_ section: TabListSection, titleAtTop: Bool?, unit: Bool, line: Bool, lineAtTop: Bool, workspace: Workspace?) {
    self.section = section
    self.titleAtTop = titleAtTop
    self.unit = unit
    self.line = line
    self.lineAtTop = lineAtTop
    if let titleAtTop {
      if let title { title.show(section, atTop: titleAtTop) } else {
        let view = TwinSectionLabel(app: app, section: section, atTop: titleAtTop)
        addSubview(view)
        title = view
      }
    } else {
      title?.removeFromSuperview()
      title = nil
    }
    // (Today's: Main's line only with the list's workspace.)
    if unit, line, section == .main, let workspace {
      if let row = lineView as? TwinActionsListRow { row.show(workspace: workspace, atTop: lineAtTop) } else {
        lineView?.removeFromSuperview()
        let row = TwinActionsListRow(app: app, workspace: workspace, atTop: lineAtTop)
        addSubview(row)
        lineView = row
      }
    } else if unit, line, section == .side {
      if !(lineView is TwinSideLockLine) {
        lineView?.removeFromSuperview()
        let row = TwinSideLockLine(app: app)
        addSubview(row)
        lineView = row
      }
    } else {
      lineView?.removeFromSuperview()
      lineView = nil
    }
    if unit {
      if let create { create.show(section) } else {
        let view = TwinCreatePageRow(app: app, section: section)
        addSubview(view)
        create = view
      }
    } else {
      create?.removeFromSuperview()
      create = nil
    }
    needsLayout = true
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("anchoredCopy.layout", launchTally) }
    super.layout()
    var y: CGFloat = 0
    if let title, let titleAtTop {
      let h = TabListRowMetrics.dividerHeight(atTop: titleAtTop)
      title.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
      y += h
    }
    if let lineView {
      let h = section == .side ? TabListRowMetrics.sideLockLineHeight : TabListRowMetrics.actionsRowHeight(atTop: lineAtTop)
      lineView.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
      y += h
    }
    create?.frame = CGRect(x: 0, y: y, width: bounds.width, height: Metrics.tabRowPitch)
  }
}

/// Today's empty drop area's height (`EmptyTabsDropAreaView.height`, a SwiftUI view's static): the twin's rows take the
/// same `TabListRowMetrics.emptyDropAreaHeight` through `TabListController`; shared E2E suites name it by today's view.
enum EmptyTabsDropAreaView {
  @MainActor
  static func height(for section: TabListSection, width: CGFloat, icon: Bool = false, quick: Bool = false,
                     quickKeys: String? = nil) -> CGFloat {
    TabListRowMetrics.emptyDropAreaHeight(for: section, width: width, icon: icon, quick: quick, quickKeys: quickKeys)
  }
}
