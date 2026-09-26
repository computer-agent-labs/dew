import AppKit
import Observation
import os
import DewCore
import SwiftUI

/// The sidebar tab list: an `NSTableView` (cell reuse, O(log n) row hit-testing, single-row move animations)
/// whose cells host the SwiftUI rows. Rows come from `SidebarRowsBuilder` (with the drag projection); the builder
/// runs inside `withObservationTracking`, so only structural changes (order, sections, nesting, collapse, drag
/// slot) rebuild the row list — titles/favicons/progress update inside the SwiftUI rows directly.
struct TabListTable: NSViewRepresentable {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  func makeCoordinator() -> TabListController { TabListController(app: app, palette: palette) }

  func makeNSView(context: Context) -> NSScrollView {
    let controller = context.coordinator
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    scroll.verticalScrollElasticity = .allowed
    let table = TabListNSTableView()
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
    controller.table = table
    app.dragController.tabList = controller
    controller.setWorkspace(workspace)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.palette = palette
    context.coordinator.setWorkspace(workspace)
  }

  /// Fills the offer. Without this SwiftUI measures the scroll view through Auto Layout (`fittingSize` over every
  /// visible cell) on each root layout pass: ~20 ms per scroll step / drag frame at 500 tabs.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  static func dismantleNSView(_ nsView: NSScrollView, coordinator: TabListController) {
    coordinator.stop()
  }
}

final class TabListNSTableView: NSTableView {
  override var acceptsFirstResponder: Bool { false }
  override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

@MainActor
final class TabListController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  unowned let app: AppState
  var palette: Palette
  weak var table: NSTableView?
  private(set) var rows: [SidebarRow] = []
  private var workspace: Workspace?
  private var generation = 0
  private var rebuildScheduled = false
  private var builtDuringDrag = false
  private let signposter = OSSignposter(subsystem: "com.dewbrowser.macos", category: "sidebar")
  /// Perf instrumentation: durations (ms) of row rebuild+apply passes.
  var recordTimings = false
  private(set) var rebuildDurations: [Double] = []
  func resetTimings() { rebuildDurations = [] }

  init(app: AppState, palette: Palette) {
    self.app = app
    self.palette = palette
  }

  func setWorkspace(_ ws: Workspace) {
    guard ws !== workspace else { return }
    workspace = ws
    generation += 1
    rebuild(animated: false)
    DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.scrollToActive() } }
    trackActiveTab()
  }

  /// Keeps the active page scrolled into view when it changes.
  private func trackActiveTab() {
    guard let workspace else { return }
    let gen = generation
    _ = withObservationTracking {
      (workspace.primaryTab, workspace.secondaryTab, workspace.liveState.focusedOn)
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.generation == gen else { return }
          self.scrollToActive(animated: true)
          self.trackActiveTab()
        }
      }
    }
  }

  func stop() {
    generation += 1
    workspace = nil
  }

  // MARK: Rows

  private func rebuild(animated: Bool) {
    guard let workspace else { return }
    let t0 = recordTimings ? CACurrentMediaTime() : 0
    defer { if recordTimings { rebuildDurations.append((CACurrentMediaTime() - t0) * 1000) } }
    let gen = generation
    let state = signposter.beginInterval("buildRows")
    let newRows = withObservationTracking {
      SidebarRowsBuilder.rows(for: workspace, drag: app.sidebar.tabDrag)
    } onChange: { [weak self] in
      // Model mutations happen on the main actor, so this fires synchronously there; mark dirty now and
      // coalesce the rebuild to the end of the current runloop turn.
      if Thread.isMainThread {
        MainActor.assumeIsolated {
          guard let self, self.generation == gen else { return }
          self.scheduleRebuild()
        }
      } else {
        Task { @MainActor [weak self] in
          guard let self, self.generation == gen else { return }
          self.scheduleRebuild()
        }
      }
    }
    signposter.endInterval("buildRows", state)
    // Drop: the projection already showed the final order, so the drag-only rows (section headers, empty drop areas)
    // go away without a fade (a fading drop area overlapped the rows sliding up into its place).
    let dragging = app.sidebar.tabDrag != nil
    let dragJustEnded = builtDuringDrag && !dragging
    builtDuringDrag = dragging
    apply(newRows, animated: animated && !dragJustEnded)
  }

  /// Runs a pending rebuild now (perf harness: measure a whole "frame" synchronously).
  func flushPendingRebuild() {
    guard rebuildScheduled else { return }
    rebuildScheduled = false
    rebuild(animated: true)
  }

  private func scheduleRebuild() {
    guard !rebuildScheduled else { return }
    rebuildScheduled = true
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.rebuildScheduled else { return }
        self.rebuildScheduled = false
        self.rebuild(animated: true)
      }
    }
  }

  private func apply(_ newRows: [SidebarRow], animated: Bool) {
    guard let table else { rows = newRows; return }
    let old = rows
    guard old.map(\.id) != newRows.map(\.id) else {
      rows = newRows
      return
    }
    let state = signposter.beginInterval("applyRows")
    defer { signposter.endInterval("applyRows", state) }
    let dragging = app.sidebar.tabDrag != nil
    guard animated, app.preferences.enableAnimations else {
      rows = newRows
      table.reloadData()
      return
    }
    // Single moved row (the drag projection's common case) → one animated move.
    if old.count == newRows.count, let move = Self.singleMove(from: old.map(\.id), to: newRows.map(\.id)) {
      rows = newRows
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.1
        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        table.moveRow(at: move.from, to: move.to)
      }
      return
    }
    let diff = newRows.map(\.id).difference(from: old.map(\.id))
    var removals = IndexSet()
    var insertions = IndexSet()
    for change in diff {
      switch change {
      case .remove(let offset, _, _): removals.insert(offset)
      case .insert(let offset, _, _): insertions.insert(offset)
      }
    }
    rows = newRows
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = dragging ? 0.1 : 0.1
      ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      table.beginUpdates()
      if !removals.isEmpty { table.removeRows(at: removals, withAnimation: [.effectFade]) }
      if !insertions.isEmpty { table.insertRows(at: insertions, withAnimation: [.effectFade]) }
      table.endUpdates()
    }
  }

  /// If `new` equals `old` with exactly one element moved, returns that move.
  static func singleMove<ID: Hashable>(from old: [ID], to new: [ID]) -> (from: Int, to: Int)? {
    guard old.count == new.count, old != new, Set(old) == Set(new) else { return nil }
    var first = 0
    while first < old.count && old[first] == new[first] { first += 1 }
    var last = old.count - 1
    while last > first && old[last] == new[last] { last -= 1 }
    // Moved down: old[first] went to position last.
    if Array(old[(first + 1)...last]) == Array(new[first..<last]) && old[first] == new[last] { return (first, last) }
    // Moved up: old[last] went to position first.
    if Array(old[first..<last]) == Array(new[(first + 1)...last]) && old[last] == new[first] { return (last, first) }
    return nil
  }

  func scrollToActive(animated: Bool = false) {
    guard let table, app.sidebar.tabDrag == nil, let active = workspace?.activeTab,
          let i = rows.firstIndex(where: { $0.tab === active }), let clip = table.enclosingScrollView?.contentView else { return }
    let rect = table.rect(ofRow: i)
    let visible = clip.documentVisibleRect
    guard !visible.contains(rect) else { return }
    guard animated, app.preferences.enableAnimations else { table.scrollRowToVisible(i); return }
    let y = rect.minY < visible.minY ? rect.minY : rect.maxY - visible.height
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.2
      clip.animator().setBoundsOrigin(NSPoint(x: 0, y: max(0, y)))
    }
  }

  func row(at index: Int) -> SidebarRow? { rows[safe: index] }

  // MARK: NSTableViewDataSource / Delegate

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    guard let r = rows[safe: row] else { return 40 }
    switch r.kind {
    case .header: return 34
    case .tab, .createPage: return Metrics.tabRowPitch
    case .emptyDropArea(let section):
      let width = max(100, tableView.bounds.width - 36)
      let text = EmptyAreaCopy.text(for: section) as NSString
      let h = text.boundingRect(with: NSSize(width: width, height: 200), options: [.usesLineFragmentOrigin],
                                attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).height
      return ceil(h) + 36 + 5
    }
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let r = rows[safe: row] else { return nil }
    let id = NSUserInterfaceItemIdentifier("row")
    let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? HostingCellView) ?? HostingCellView(identifier: id)
    cell.set(AnyView(content(for: r).environment(app).environment(palette).environment(app.library)))
    return cell
  }

  @ViewBuilder
  private func content(for row: SidebarRow) -> some View {
    switch row.kind {
    case .header(let section):
      TabListDividerView(section: section)
    case .tab(let tab, let section):
      TabRowCell(tab: tab, section: section)
    case .createPage(let section):
      CreatePageButtonView(section: section)
    case .emptyDropArea(let section):
      EmptyAreaCell(section: section)
    }
  }
}

/// Wraps the row with the drag-session-derived inputs (so the list's row identity doesn't depend on them).
struct TabRowCell: View {
  let tab: BrowserTab
  let section: TabListSection
  @Environment(AppState.self) private var app

  var body: some View {
    // Only the dragged row observes the projection state (slot / indent); other rows depend on `tabDrag` identity only.
    let drag = app.sidebar.tabDrag
    let isDragged = drag?.draggingTab === tab
    let isPlaceholder = isDragged && drag?.draggedPosition != nil
    let isSub = isPlaceholder ? (drag?.draggedIsSubTab ?? tab.isSubTab) : tab.isSubTab
    TabRowView(tab: tab, section: section, isSubTab: isSub, isDragPlaceholder: isPlaceholder)
      .animation(app.preferences.enableAnimations ? .easeInOut(duration: 0.1) : nil, value: isSub)
  }
}

struct EmptyAreaCell: View {
  let section: TabListSection
  @Environment(AppState.self) private var app
  var body: some View {
    EmptyTabsDropAreaView(section: section, isTargeted: app.sidebar.tabDrag?.hoveredTarget == .emptyArea(section))
  }
}

enum EmptyAreaCopy {
  /// Empty Quick's line.
  static let quick = "Pages that don't have a home yet. Press Q, or drop one here."

  static func text(for section: TabListSection, quick: Bool = false) -> String {
    if quick && section == .main { return Self.quick }
    switch section {
    case .main: return "Drop a page here to show it in the main area"
    case .side: return "Drop a page here to send it to the split screen"
    }
  }
}

/// Perf counters (read by `UIPerf`): row layouts and row-view configurations.
@MainActor enum SidebarCellCounters {
  static var layouts = 0
  static var configures = 0
  /// Distinct row views laid out since the last reset (perf harness only).
  static var distinct: Set<ObjectIdentifier>?
}

private final class RowHostingView: NSHostingView<AnyView> {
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
  override func layout() {
    SidebarCellCounters.layouts += 1
    SidebarCellCounters.distinct?.insert(ObjectIdentifier(self))
    super.layout()
  }
}

/// Reusable table cell hosting a SwiftUI row.
final class HostingCellView: NSTableCellView {
  private let hosting = RowHostingView(rootView: AnyView(EmptyView()))

  init(identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    hosting.sizingOptions = []
    hosting.translatesAutoresizingMaskIntoConstraints = true
    hosting.autoresizingMask = [.width, .height]
    addSubview(hosting)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func set(_ view: AnyView) {
    SidebarCellCounters.configures += 1
    hosting.rootView = view
    hosting.frame = bounds
  }

  override func layout() {
    super.layout()
    hosting.frame = bounds
  }
}
