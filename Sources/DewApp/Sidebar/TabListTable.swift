import AppKit
import Observation
import os
import DewCore
import SwiftUI

/// The sidebar tab list: an `NSTableView` (cell reuse, O(log n) row hit-testing, single-row move animations)
/// whose cells host the SwiftUI rows. Rows come from `SidebarRowsBuilder` (with the drag projection); the builder
/// runs inside `withObservationTracking`, so only structural changes (order, sections, nesting, collapse, drag
/// slot) rebuild the row list — titles/favicons/progress update inside the SwiftUI rows directly. A section's New Page
/// row pins to the list's bottom edge instead of scrolling out of sight (`TabListContainerView`).
struct TabListTable: NSViewRepresentable {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  func makeCoordinator() -> TabListController { TabListController(app: app, palette: palette) }

  func makeNSView(context: Context) -> TabListContainerView {
    let controller = context.coordinator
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
    let container = TabListContainerView(scroll: scroll)
    controller.table = table
    controller.container = container
    app.dragController.tabList = controller
    controller.setWorkspace(workspace)
    return container
  }

  func updateNSView(_ container: TabListContainerView, context: Context) {
    context.coordinator.palette = palette
    context.coordinator.setWorkspace(workspace)
  }

  /// Fills the offer. Without this SwiftUI measures the scroll view through Auto Layout (`fittingSize` over every
  /// visible cell) on each root layout pass: ~20 ms per scroll step / drag frame at 500 tabs.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: TabListContainerView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  static func dismantleNSView(_ nsView: TabListContainerView, coordinator: TabListController) {
    coordinator.stop()
  }
}

final class TabListNSTableView: NSTableView {
  override var acceptsFirstResponder: Bool { false }

  /// Row updates re-apply the table's size, often unchanged. AppKit then still tells every descendant that its
  /// geometry in the window changed, so an unchanged size stops here.
  override func setFrameSize(_ newSize: NSSize) {
    guard newSize != frame.size else { return }
    super.setFrameSize(newSize)
  }
  override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

/// The list's scroll view and, under it, a copy of the New Page row while that row is pinned to the bottom edge
/// (`StickyCreatePageRow`; 2026-10-01). The scroll view then ends at the copy's top, so the pages behind it
/// can't be hovered or clicked. The pages fade to 10 % over the scroll view's last 5 pt, so above
/// the pinned row too, and the row itself only where it hangs past the list's bottom edge.
/// It reaches `bleed` past the tab column on both sides (`TabColumnView`), with the rows inset back to the column's edges
/// (the scroll view's content insets): a selected page's emboss shadow shows beyond its pill's right edge, as an applet
/// tile's does, instead of being cut off by the scroll view.
final class TabListContainerView: NSView {
  /// The room on each side, `EmbossedEdges.shadowReach`.
  static let bleed = EmbossedEdges.shadowReach

  struct Pin: Equatable {
    var section: TabListSection
    /// From the list's top edge.
    var top: CGFloat
    var height: CGFloat
  }

  let scroll: NSScrollView
  /// Called when the list's size changes (the controller re-reads the pin).
  var onResize: (() -> Void)?
  private(set) var pin: Pin?
  private let pinnedRow = RowHostingView(rootView: AnyView(EmptyView()))
  private let pagesFade = CAGradientLayer()
  private let pinnedRowFade = CAGradientLayer()

  init(scroll: NSScrollView) {
    self.scroll = scroll
    super.init(frame: .zero)
    clipsToBounds = true
    scroll.wantsLayer = true
    addSubview(scroll)
    pinnedRow.sizingOptions = []
    pinnedRow.wantsLayer = true
    pinnedRow.isHidden = true
    addSubview(pinnedRow)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `content` makes the copy's view for a section; it's made again each time a row pins, so the copy never starts out
  /// hovered.
  func setPin(_ new: Pin?, content: (TabListSection) -> AnyView) {
    guard new != pin else { return }
    // A new identity: a copy hidden while hovered would otherwise come back hovered.
    if let new, new.section != pin?.section { pinnedRow.rootView = AnyView(content(new.section).id(UUID())) }
    pin = new
    place()
  }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    onResize?()
    place()
  }

  /// The pinned row isn't inside the scroll view: wheel and trackpad scrolls over it (passed up from its view) scroll
  /// the list.
  override func scrollWheel(with event: NSEvent) {
    scroll.scrollWheel(with: event)
  }

  private func place() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if let pin {
      scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, pin.top))
      pinnedRow.frame = NSRect(x: Self.bleed, y: pin.top, width: max(0, bounds.width - 2 * Self.bleed), height: pin.height)
      pinnedRow.isHidden = false
      // Hanging under the side section's header, partly below the list's bottom edge: it fades out there like a page.
      Self.fade(pinnedRow, with: pinnedRowFade, above: pin.top + pin.height > bounds.height + 0.5 ? bounds.height - pin.top : nil)
    } else {
      scroll.frame = bounds
      pinnedRow.isHidden = true
    }
    Self.fade(scroll, with: pagesFade, above: scroll.bounds.height)
  }

  /// Masks `view` so its content fades to 10 % over the 5 pt above `edge` (from the view's top), or removes the mask.
  /// The gradient runs from the top edge: y = 1 in the layer's unit space, unless the layer is drawn flipped (the scroll
  /// view's is).
  private static func fade(_ view: NSView, with gradient: CAGradientLayer, above edge: CGFloat?) {
    guard let layer = view.layer else { return }
    guard let edge, view.bounds.height > 0 else {
      if layer.mask != nil { layer.mask = nil }
      return
    }
    let height = view.bounds.height
    let flipped = layer.contentsAreFlipped()
    gradient.frame = view.bounds
    gradient.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
    gradient.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
    let faded = NSColor.black.withAlphaComponent(0.1).cgColor
    gradient.colors = [NSColor.black.cgColor, NSColor.black.cgColor, faded, faded]
    gradient.locations = [0, NSNumber(value: Double(max(0, (edge - 5) / height))), NSNumber(value: Double(min(1, edge / height))), 1]
    if layer.mask !== gradient { layer.mask = gradient }
  }
}

@MainActor
final class TabListController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  unowned let app: AppState
  var palette: Palette
  weak var table: NSTableView?
  weak var container: TabListContainerView? {
    didSet {
      if let old = oldValue?.scroll.contentView {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old)
      }
      guard let container else { return }
      container.onResize = { [weak self] in self?.updatePinnedRow() }
      let clip = container.scroll.contentView
      clip.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(self, selector: #selector(listScrolled), name: NSView.boundsDidChangeNotification, object: clip)
    }
  }
  private(set) var rows: [SidebarRow] = [] { didSet { tabRowIndex = nil; stickyAnchors = nil } }
  private var tabRowIndex: [UUID: Int]?

  /// Row index of a page (O(1) after the first lookup per row change; tests and the drag hit-testing helpers).
  func rowIndex(ofTab id: UUID) -> Int? {
    if tabRowIndex == nil {
      var index: [UUID: Int] = [:]
      index.reserveCapacity(rows.count)
      for (i, row) in rows.enumerated() { if let tab = row.tab { index[tab.id] = i } }
      tabRowIndex = index
    }
    return tabRowIndex?[id]
  }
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
    base = nil
    trackNewPageButtons()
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
          // Animated only where it's seen: the list stays mounted while the sidebar is hidden (`SidebarContainer`).
          self.scrollToActive(animated: self.app.layout.sidebarVisible)
          self.trackActiveTab()
        }
      }
    }
  }

  func stop() {
    generation += 1
    workspace = nil
    base = nil
    container = nil
  }

  // MARK: Rows

  /// How a row change reaches the table.
  enum RowUpdate {
    /// Slides / fades like the old list (0.1 s ease-in-out).
    case animated
    /// Final positions at once, cells kept (drop: the projection already showed the final order).
    case snap
    /// Everything re-created (another workspace).
    case reload
  }

  /// The model side of the rows (section lists), kept until the model changes: during a drag only the projection
  /// changes, so a move re-projects the cached lists instead of re-reading (and re-observing) every tab.
  private var base: SidebarRowsBuilder.Base?

  private func rebuild(animated: Bool) {
    guard let workspace else { return }
    let t0 = recordTimings ? CACurrentMediaTime() : 0
    defer { if recordTimings { rebuildDurations.append((CACurrentMediaTime() - t0) * 1000) } }
    let gen = generation
    let state = signposter.beginInterval("buildRows")
    // Model mutations happen on the main actor, so the change handlers fire synchronously there; mark dirty now and
    // coalesce the rebuild to the end of the current runloop turn.
    let changed: @Sendable (_ modelChanged: Bool) -> Void = { [weak self] modelChanged in
      if Thread.isMainThread {
        MainActor.assumeIsolated {
          guard let self, self.generation == gen else { return }
          if modelChanged { self.base = nil }
          self.scheduleRebuild()
        }
      } else {
        Task { @MainActor [weak self] in
          guard let self, self.generation == gen else { return }
          if modelChanged { self.base = nil }
          self.scheduleRebuild()
        }
      }
    }
    let base = self.base ?? withObservationTracking {
      SidebarRowsBuilder.base(for: workspace)
    } onChange: {
      changed(true)
    }
    self.base = base
    let newRows = withObservationTracking {
      SidebarRowsBuilder.rows(from: base, drag: app.sidebar.tabDrag)
    } onChange: {
      changed(false)
    }
    signposter.endInterval("buildRows", state)
    // Drop: the projection already showed the final order, so the drag-only rows (section headers, empty drop areas)
    // go away without a fade (a fading drop area overlapped the rows sliding up into its place).
    let dragging = app.sidebar.tabDrag != nil
    let dragJustEnded = builtDuringDrag && !dragging
    builtDuringDrag = dragging
    apply(newRows, update: !animated ? .reload : dragJustEnded ? .snap : .animated)
    updatePinnedRow()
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

  private func apply(_ newRows: [SidebarRow], update: RowUpdate) {
    guard let table else { rows = newRows; return }
    let old = rows
    let oldIDs = old.map(\.id), newIDs = newRows.map(\.id)
    guard oldIDs != newIDs else {
      rows = newRows
      return
    }
    let state = signposter.beginInterval("applyRows")
    defer { signposter.endInterval("applyRows", state) }
    if update == .reload {
      rows = newRows
      table.reloadData()
      return
    }
    let animate = update == .animated && app.preferences.enableAnimations
    let newIDSet = Set(newIDs)
    // Every change keeps the table's size unless rows come or go: a table resize tells every prepared row that its
    // geometry in the window changed. `NSTableView.moveRow` resized the table three times per move (−1 row, +1 row at
    // the average row height, then the real height).
    if oldIDs.count == newIDs.count, newIDSet == Set(oldIDs) {
      // Rows only moved (every drag move): the views stay where they are and the changed ones show their new rows.
      var changed = IndexSet()
      for i in newIDs.indices where oldIDs[i] != newIDs[i] { changed.insert(i) }
      let origins = animate ? rowOrigins(of: old, at: changed, in: table) : [:]
      let heightsChanged = changed.contains { rowHeight(old[$0], in: table) != rowHeight(newRows[$0], in: table) }
      rows = newRows
      // The prepared cells take their new rows directly: `reloadData(forRowIndexes:)` also rebuilt the key-view loop
      // of each reloaded row, a synchronous SwiftUI focus traversal (~3 ms per row). Rows without a view get the
      // right content from the data source when they are created.
      for i in changed {
        if let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? HostingCellView { configure(cell, for: newRows[i]) }
      }
      if heightsChanged {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0
          ctx.allowsImplicitAnimation = false
          table.noteHeightOfRows(withIndexesChanged: changed)
        }
      }
      if animate { animateRowLayers(newRows, from: origins, only: changed, inserted: [], in: table) }
      return
    }
    let visible = table.rows(in: table.visibleRect)
    var removals = IndexSet()
    var insertions = IndexSet()
    var visibleRowGoesAway = false
    for change in newIDs.difference(from: oldIDs) {
      switch change {
      case .remove(let offset, let id, _):
        removals.insert(offset)
        if !newIDSet.contains(id), NSLocationInRange(offset, visible) { visibleRowGoesAway = true }
      case .insert(let offset, _, _):
        insertions.insert(offset)
      }
    }
    // A visible row that goes away fades out in place; only NSTableView can keep its view around for that.
    if animate, visibleRowGoesAway {
      rows = newRows
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.1
        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        table.beginUpdates()
        table.removeRows(at: removals, withAnimation: [.effectFade])
        if !insertions.isEmpty { table.insertRows(at: insertions, withAnimation: [.effectFade]) }
        table.endUpdates()
      }
      return
    }
    // Insertions (the drag-start headers) and removals nobody sees: the table takes the final layout at once and the
    // row LAYERS slide from where their rows were / fade in. The table's own animation moved the row views frame by
    // frame on the main thread, and every frame re-rendered each moving row's SwiftUI host, re-laid out the root host
    // and recomputed the window's drag margins and cursor.
    var around = IndexSet()
    let margin = insertions.count + removals.count + 1
    if visible.length > 0 {
      around.insert(integersIn: max(0, visible.location - margin)..<min(old.count, visible.location + visible.length + margin))
    }
    around.formUnion(removals)
    let origins = animate ? rowOrigins(of: old, at: around, in: table) : [:]
    rows = newRows
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0
      ctx.allowsImplicitAnimation = false
      table.beginUpdates()
      if !removals.isEmpty { table.removeRows(at: removals, withAnimation: []) }
      if !insertions.isEmpty { table.insertRows(at: insertions, withAnimation: []) }
      table.endUpdates()
    }
    if animate { animateRowLayers(newRows, from: origins, only: nil, inserted: insertions, in: table) }
  }

  private func rowHeight(_ row: SidebarRow, in table: NSTableView) -> CGFloat {
    switch row.kind {
    case .header: return 34
    case .tab, .createPage: return Metrics.tabRowPitch
    case .emptyDropArea(let section):
      let width = max(100, table.bounds.width - 36)
      let text = EmptyAreaCopy.text(for: section) as NSString
      let h = text.boundingRect(with: NSSize(width: width, height: 200), options: [.usesLineFragmentOrigin],
                                attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).height
      return ceil(h) + 36 + 5
    }
  }

  /// Where the old rows at `indexes` are on screen right now (table coordinates, top edge): the row's frame plus any
  /// slide still in flight, so a row that moves again continues from where it is drawn.
  private func rowOrigins(of old: [SidebarRow], at indexes: IndexSet, in table: NSTableView) -> [SidebarRow.RowID: CGFloat] {
    var origins: [SidebarRow.RowID: CGFloat] = [:]
    origins.reserveCapacity(indexes.count)
    for i in indexes where i < old.count {
      var y = table.rect(ofRow: i).minY
      if let layer = table.rowView(atRow: i, makeIfNecessary: false)?.layer, let shown = layer.presentation() {
        y += shown.position.y - layer.position.y
      }
      origins[old[i].id] = y
    }
    return origins
  }

  /// Render-server animations on the visible row views (0.1 s ease-in-out, like the table's own): slide from where
  /// the row was drawn, fade in inserted rows. Row-view layers are positioned in the table's flipped view space
  /// (position = frame origin), so a view-space offset is the layer-space offset (checked on screen captures by the
  /// ui test "sidebar: a reordered row slides from its old place to its new one").
  /// The slides started by the last row update (row → start offset in points; tests check them load-independently).
  private(set) var lastSlides: [SidebarRow.RowID: CGFloat] = [:]

  private func animateRowLayers(_ newRows: [SidebarRow], from origins: [SidebarRow.RowID: CGFloat], only: IndexSet?,
                                inserted: IndexSet, in table: NSTableView) {
    lastSlides = [:]
    let visible = table.rows(in: table.visibleRect)
    guard visible.length > 0 else { return }
    let timing = CAMediaTimingFunction(name: .easeInEaseOut)
    for i in visible.location..<min(visible.location + visible.length, newRows.count) {
      if let only, !only.contains(i) { continue }
      let isNew = inserted.contains(i)
      guard let rowView = table.rowView(atRow: i, makeIfNecessary: isNew), let layer = rowView.layer else { continue }
      if let oldY = origins[newRows[i].id] {
        let dy = oldY - rowView.frame.minY
        layer.removeAnimation(forKey: "dew.slide")
        guard abs(dy) > 0.5 else { continue }
        let slide = CABasicAnimation(keyPath: "position")
        slide.isAdditive = true
        slide.fromValue = NSValue(point: NSPoint(x: 0, y: dy))
        slide.toValue = NSValue(point: .zero)
        slide.duration = 0.1
        slide.timingFunction = timing
        layer.add(slide, forKey: "dew.slide")
        lastSlides[newRows[i].id] = dy
      } else if isNew {
        layer.removeAnimation(forKey: "dew.slide")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.1
        fade.timingFunction = timing
        layer.add(fade, forKey: "dew.fade")
      }
    }
  }

  func scrollToActive(animated: Bool = false) {
    guard app.sidebar.tabDrag == nil, let active = workspace?.activeTab, let i = rowIndex(ofTab: active.id) else { return }
    scrollRowToVisible(i, animated: animated)
  }

  /// Scrolls row `i` into view above the New Page row that pins under it (`NSTableView.scrollRowToVisible` put a row
  /// on the bottom edge, where that row then covered it).
  func scrollRowToVisible(_ i: Int, animated: Bool = false) {
    guard let table, let container, i < table.numberOfRows, let clip = table.enclosingScrollView?.contentView else { return }
    let rect = table.rect(ofRow: i)
    let visible = clip.documentVisibleRect
    guard !visible.contains(rect) else { return }
    let y = rect.minY < visible.minY ? rect.minY : rect.maxY - (container.bounds.height - pinnedRowHeight(under: i))
    guard animated, app.preferences.enableAnimations else { table.scroll(NSPoint(x: 0, y: max(0, y))); return }
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.2
      clip.animator().setBoundsOrigin(NSPoint(x: 0, y: max(0, y)))
    }
  }

  // MARK: New Page row pinned to the bottom

  /// The main / side New Page rows and where their sections start (made again when the rows change).
  private var stickyAnchors: [StickyCreatePageRow.Anchor]?
  private var anchors: [StickyCreatePageRow.Anchor] {
    if let stickyAnchors { return stickyAnchors }
    let anchors = StickyCreatePageRow.anchors(in: rows)
    stickyAnchors = anchors
    return anchors
  }
  /// The sections whose New Page row shows its button: it's empty while the section holds a fresh New Page, and an
  /// empty row isn't pinned.
  private var sectionsWithNewPageButton: Set<TabListSection> = []
  private var updatingPin = false

  @objc private func listScrolled(_ note: Notification) { updatePinnedRow() }

  /// Pins the New Page row of the section running past the bottom edge, or unpins it (no pin while a page is dragged:
  /// the list keeps all of its rows as drop places, and the row is a drop target in its own place).
  func updatePinnedRow() {
    guard !updatingPin, let container, let table else { return }
    let clip = container.scroll.contentView
    updatingPin = true
    defer { updatingPin = false }
    // Resizing the scroll view can move its scroll offset (at the end of the list): read the pin again.
    for _ in 0..<3 {
      let pin = pinnedRow(viewport: container.bounds.height, offset: clip.bounds.minY, in: table)
      guard pin != container.pin else { return }
      container.setPin(pin) { [app, palette] section in
        AnyView(CreatePageButtonView(section: section)
          .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app))
      }
    }
  }

  private func pinnedRow(viewport: CGFloat, offset: CGFloat, in table: NSTableView) -> TabListContainerView.Pin? {
    guard app.sidebar.tabDrag == nil, rows.count == table.numberOfRows else { return nil }
    for anchor in anchors where sectionsWithNewPageButton.contains(anchor.section) {
      let rect = table.rect(ofRow: anchor.row)
      if let top = StickyCreatePageRow.pinnedTop(naturalTop: rect.minY - offset,
                                                 contentTop: table.rect(ofRow: anchor.contentRow).minY - offset,
                                                 height: rect.height, viewport: viewport) {
        return .init(section: anchor.section, top: top, height: rect.height)
      }
    }
    return nil
  }

  /// The height of the New Page row that pins under row `i` when `i` sits on the bottom edge (0 for rows outside the
  /// main and side sections, and while a page is dragged).
  private func pinnedRowHeight(under i: Int) -> CGFloat {
    guard app.sidebar.tabDrag == nil, let table, rows.count == table.numberOfRows else { return 0 }
    guard let anchor = anchors.first(where: { $0.contentRow <= i && i < $0.row }),
          sectionsWithNewPageButton.contains(anchor.section) else { return 0 }
    return table.rect(ofRow: anchor.row).height
  }

  /// Follows which sections hold a fresh New Page (`CreatePageButtonView` hides its button then). Any change to a
  /// page's address re-reads them: one pass over the workspace's pages.
  private func trackNewPageButtons() {
    guard let workspace else { return }
    let gen = generation
    sectionsWithNewPageButton = withObservationTracking {
      var sections: Set<TabListSection> = []
      if !workspace.holdsFreshNewPage(inSide: false) { sections.insert(.main) }
      if !workspace.holdsFreshNewPage(inSide: true) { sections.insert(.side) }
      return sections
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.generation == gen else { return }
          self.trackNewPageButtons()
          self.updatePinnedRow()
        }
      }
    }
  }

  func row(at index: Int) -> SidebarRow? { rows[safe: index] }

  // MARK: NSTableViewDataSource / Delegate

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    guard let r = rows[safe: row] else { return 40 }
    return rowHeight(r, in: tableView)
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let id = NSUserInterfaceItemIdentifier("rowView")
    return (tableView.makeView(withIdentifier: id, owner: nil) as? UnclippedRowView) ?? UnclippedRowView(identifier: id)
  }

  /// Recycled row views must not carry a slide / fade that belonged to their previous row.
  func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
    guard let layer = rowView.layer else { return }
    for key in layer.animationKeys() ?? [] where key.hasPrefix("dew.") { layer.removeAnimation(forKey: key) }
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let r = rows[safe: row] else { return nil }
    let id = NSUserInterfaceItemIdentifier("row")
    let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? HostingCellView) ?? HostingCellView(identifier: id)
    configure(cell, for: r)
    return cell
  }

  private func configure(_ cell: HostingCellView, for row: SidebarRow) {
    // A reused cell (scrolling, or a drag move handing the cell another row) must not animate from the previous
    // row's values (indent, progress pill, hover) to this row's.
    cell.set(AnyView(content(for: row)
      .transaction(value: row.id) { $0.disablesAnimations = true }
      .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app)))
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
    // Only the dragged row observes the drag session (slot / indent); the others read nothing of it.
    let isDragged = tab.liveState.isDraggedInSidebar
    let drag = isDragged ? app.sidebar.tabDrag : nil
    let isPlaceholder = isDragged && drag?.draggedPosition != nil
    let isSub = isPlaceholder ? (drag?.draggedIsSubTab ?? tab.isSubTab) : tab.isSubTab
    TabRowView(tab: tab, section: section, isSubTab: isSub, isDragPlaceholder: isPlaceholder)
      .animationWrapper(.easeInOut(duration: 0.1), value: isSub)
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
  /// Main-thread time (ms) spent in row hosting-view layout passes (perf harness).
  static var layoutMs = 0.0
  /// The main window's root hosting view: layout passes and their time (perf harness).
  static var rootLayouts = 0
  static var rootLayoutMs = 0.0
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
    let t0 = CACurrentMediaTime()
    super.layout()
    SidebarCellCounters.layoutMs += (CACurrentMediaTime() - t0) * 1000
  }
}

/// The list's clip view. With the room beside the rows (`TabListContainerView.bleed`, the scroll view's left / right
/// content insets) its x rests at minus the left inset: `setBoundsOrigin` and `NSView.scroll(_:)` keep it there, but
/// `scroll(to:)` takes the x it's given, and x 0 would move the rows off the column's edges.
private final class TabListClipView: NSClipView {
  override func scroll(to newOrigin: NSPoint) {
    super.scroll(to: NSPoint(x: -contentInsets.left, y: newOrigin.y))
  }
}

/// A row that draws past its bounds (`NSTableRowView` clips by default): a selected page's emboss shadow reaches past its
/// pill, into the row below and the room beside the list (`TabListContainerView.bleed`).
private final class UnclippedRowView: NSTableRowView {
  init(identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    clipsToBounds = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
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
