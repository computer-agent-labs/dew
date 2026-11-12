import AppKit
import Observation
import os
import DewCore
import SwiftUI

/// The sidebar tab list: `NSTableView`s (cell reuse, O(log n) row hit-testing, single-row move animations) whose cells
/// host the SwiftUI rows. Rows come from `SidebarRowsBuilder` (with the drag projection); the builder runs inside
/// `withObservationTracking`, so only structural changes (order, sections, nesting, collapse, drag slot) rebuild the row
/// list — titles/favicons/progress update inside the SwiftUI rows directly. The Side section has its own table under
/// the Main one: it follows Main, or sits on the list's bottom edge as tall as its pages, up to 70 % of the window's
/// height (`SideSectionPlacement`; 2026-10-07 and 2026-10-08), and a section's New Page row pins to its part's
/// bottom edge instead of scrolling out of sight (`TabListContainerView`).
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
    controller.trackPointer(in: table)
    controller.trackPointer(in: sideTable)
    app.dragController.tabList = controller
    controller.setWorkspace(workspace)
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

  /// Right-click where there's no page, folder or divider (a section's label, the New Page row, a drop area): New Page,
  /// New Folder (`SidebarEmptySpaceMenu`).
  override func menu(for event: NSEvent) -> NSMenu? {
    let index = row(at: convert(event.locationInWindow, from: nil))
    if let controller = delegate as? TabListController, controller.isEmptySpace(row: index, in: self) {
      return controller.emptySpaceMenu()
    }
    return super.menu(for: event)
  }

  /// Row updates re-apply the table's size, often unchanged. AppKit then still tells every descendant that its
  /// geometry in the window changed, so an unchanged size stops here.
  override func setFrameSize(_ newSize: NSSize) {
    guard newSize != frame.size else { return }
    super.setFrameSize(newSize)
  }
  override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

/// The list in two parts, top to bottom: Shared and Main, then the Side section, which starts right under Main or sits
/// on the list's bottom edge as tall as its pages, growing up to 70 % of the window's height (`SideSectionPlacement`).
/// Each part is a scroll view and, under it, a copy of the part's New Page row while
/// that row is pinned to the part's bottom edge (`StickyCreatePageRow`). The scroll view then ends at
/// the copy's top, so the pages behind it can't be hovered or clicked. The pages fade to 10 % over a scroll view's last
/// 5 pt, so above the pinned row too, and the row itself only where it hangs past its part's
/// bottom edge.
/// It reaches `bleed` past the tab column on both sides (`TabColumnView`), with the rows inset back to the column's edges
/// (the scroll views' content insets): a selected page's emboss shadow shows beyond its pill's right edge, as an applet
/// tile's does, instead of being cut off by the scroll view.
final class TabListContainerView: NSView {
  /// The room on each side, `EmbossedEdges.shadowReach`.
  static let bleed = EmbossedEdges.shadowReach

  struct Pin: Equatable {
    var section: TabListSection
    /// From the top edge of the part it's pinned in (the list's for the Main part).
    var top: CGFloat
    var height: CGFloat
  }

  /// One part of the list: its scroll view, the copy of its pinned New Page row, and the copy of the section label stuck
  /// on its top edge (`StickySectionHeader`).
  @MainActor final class Part {
    let scroll: NSScrollView
    fileprivate let pinnedRow = RowHostingView(rootView: AnyView(EmptyView()))
    fileprivate let pinnedLabel = RowHostingView(rootView: AnyView(EmptyView()))
    fileprivate let pagesFade = CAGradientLayer()
    fileprivate let pinnedRowFade = CAGradientLayer()
    fileprivate(set) var pin: Pin?
    /// The section label stuck on the part's top edge (`top` negative while the next one pushes it out).
    fileprivate(set) var label: Pin?
    /// The part's frame in the list.
    fileprivate(set) var frame: NSRect = .zero

    fileprivate init(scroll: NSScrollView) { self.scroll = scroll }
  }

  /// Shared and Main (everything when there's no Side section).
  let main: Part
  /// The Side section, under `main`.
  let side: Part
  /// The Main part's scroll view.
  var scroll: NSScrollView { main.scroll }
  /// The Main part's pinned row.
  var pin: Pin? { main.pin }
  /// The Side part's top edge from the list's, nil while there's no Side section (`main` takes the whole list).
  private(set) var sideTop: CGFloat?
  /// Called when the list's size changes (the controller places the Side section and re-reads the pins).
  var onResize: (() -> Void)?

  init(scroll: NSScrollView, sideScroll: NSScrollView) {
    main = Part(scroll: scroll)
    side = Part(scroll: sideScroll)
    super.init(frame: .zero)
    clipsToBounds = true
    for part in [main, side] {
      part.scroll.wantsLayer = true
      addSubview(part.scroll)
      for copy in [part.pinnedRow, part.pinnedLabel] {
        copy.sizingOptions = []
        copy.wantsLayer = true
        copy.isHidden = true
        addSubview(copy)
      }
    }
    side.scroll.isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `content` makes the copy's view for a section; it's made again each time a row pins, so the copy never starts out
  /// hovered.
  func setPin(_ new: Pin?, in part: Part, content: (TabListSection) -> AnyView) {
    guard new != part.pin else { return }
    // A new identity: a copy hidden while hovered would otherwise come back hovered.
    if let new, new.section != part.pin?.section { part.pinnedRow.rootView = AnyView(content(new.section).id(UUID())) }
    part.pin = new
    // A slide still in flight went to the old place: the row is in its new one at once, unless a row change slides it
    // there from where it was drawn (`slidePinnedRows`).
    part.pinnedRow.layer?.removeAnimation(forKey: "dew.slide")
    place()
  }

  /// Sticks a copy of a section's label on `part`'s top edge, or takes it away. `content` makes the copy's view for a
  /// section, again each time another section's label sticks.
  func setLabel(_ new: Pin?, in part: Part, content: (TabListSection) -> AnyView) {
    guard new != part.label else { return }
    if let new, new.section != part.label?.section { part.pinnedLabel.rootView = AnyView(content(new.section).id(UUID())) }
    part.label = new
    place()
  }

  /// Where `part`'s stuck label ends, from its top edge (0 without one): the rows above it are hidden under it.
  func labelBottom(in part: Part) -> CGFloat { part.label.map { max(0, $0.top + $0.height) } ?? 0 }

  /// Moves the Side part's top edge (nil: no Side section). `animated` slides it from where it's drawn, with the rows
  /// that moved above it (the tables' 0.1 s ease-in-out), instead of jumping there; otherwise it's there at once, a slide
  /// still in flight included.
  func setSideTop(_ top: CGFloat?, animated: Bool) {
    guard top != sideTop else { return }
    let from = sideTop.map { $0 + Self.slideOffset(of: side.scroll.layer) }
    sideTop = top
    place()
    // The pinned row moves with the part (a row change slides it from where it was drawn, `slidePinnedRows`).
    for layer in [side.scroll.layer, side.pinnedRow.layer] { layer?.removeAnimation(forKey: "dew.slide") }
    guard animated, let from, let top, abs(from - top) > 0.5, let layer = side.scroll.layer else { return }
    Self.slide(layer, by: from - top)
  }

  /// Ends the slides still in flight (the Side part's and the pinned rows'): a row change without animation (another
  /// workspace, a drop) puts everything in its place at once, even where that place didn't change.
  func endSlides() {
    for layer in [side.scroll.layer, main.pinnedRow.layer, side.pinnedRow.layer] { layer?.removeAnimation(forKey: "dew.slide") }
  }

  /// Where the parts' pinned New Page rows are drawn, Main's then the Side section's (top edges in the list, with any
  /// slide still in flight; nil where nothing is pinned): read before a row change for `slidePinnedRows(from:)`.
  var pinnedRowTops: [CGFloat?] {
    [main, side].map { $0.pinnedRow.isHidden ? nil : $0.pinnedRow.frame.minY + Self.slideOffset(of: $0.pinnedRow.layer) }
  }

  /// How far a slide still in flight draws `layer` from its place (`slide(_:by:)`), 0 without one.
  private static func slideOffset(of layer: CALayer?) -> CGFloat {
    guard let layer, layer.animation(forKey: "dew.slide") != nil, let shown = layer.presentation() else { return 0 }
    return shown.position.y - layer.position.y
  }

  /// Slides each pinned row from where it was before a row change (`pinnedRowTops`) to its place now, with the rows (the
  /// tables' 0.1 s ease-in-out). Each by its own move, not the Side part's: Main's may hang under Main's header rather
  /// than sit right above the Side header, and the Side section's stays on the list's bottom edge as the part moves.
  func slidePinnedRows(from oldTops: [CGFloat?]) {
    for (part, oldTop) in zip([main, side], oldTops) {
      guard let oldTop, let pin = part.pin, !part.pinnedRow.isHidden, let layer = part.pinnedRow.layer else { continue }
      let dy = oldTop - part.pinnedRow.frame.minY
      guard abs(dy) > 0.5 else { continue }
      Self.slide(layer, by: dy)
      lastPinnedRowSlides[pin.section] = dy
    }
  }

  /// The last slide of each section's pinned row (its start offset in points; tests check them load-independently).
  private(set) var lastPinnedRowSlides: [TabListSection: CGFloat] = [:]

  /// Draws `layer` `dy` points from its place (where it was), then slides it into its place.
  private static func slide(_ layer: CALayer, by dy: CGFloat) {
    let slide = CABasicAnimation(keyPath: "position")
    slide.isAdditive = true
    slide.fromValue = NSValue(point: NSPoint(x: 0, y: dy))
    slide.toValue = NSValue(point: .zero)
    slide.duration = 0.1
    slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.add(slide, forKey: "dew.slide")
  }

  /// The parts take the new size first: the controller reads the pins against their heights. Read against the old
  /// ones, a pin that came out the same stayed where it was, and a list that grew in one step (at launch, or a workspace
  /// without applets after one with them) stopped at its old bottom edge with the New Page row under it.
  override func resizeSubviews(withOldSize oldSize: NSSize) {
    place()
    onResize?()
  }

  /// The Side section's mark is measured on the window: placed again once the list is in one.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    onResize?()
  }

  /// The pinned rows aren't inside the scroll views: wheel and trackpad scrolls over one (passed up from its view)
  /// scroll its part.
  override func scrollWheel(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    let part = sideTop.map { point.y >= $0 } == true ? side : main
    part.scroll.scrollWheel(with: event)
  }

  private func place() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let split = sideTop.map { min(max(0, $0), bounds.height) }
    main.frame = NSRect(x: 0, y: 0, width: bounds.width, height: split ?? bounds.height)
    side.frame = NSRect(x: 0, y: split ?? bounds.height, width: bounds.width, height: split.map { bounds.height - $0 } ?? 0)
    side.scroll.isHidden = split == nil
    place(main)
    place(side)
  }

  private func place(_ part: Part) {
    let frame = part.frame
    if let pin = part.pin, !part.scroll.isHidden {
      part.scroll.frame = NSRect(x: 0, y: frame.minY, width: frame.width, height: max(0, pin.top))
      part.pinnedRow.frame = NSRect(x: Self.bleed, y: frame.minY + pin.top, width: max(0, frame.width - 2 * Self.bleed),
                                    height: pin.height)
      part.pinnedRow.isHidden = false
      // Hanging under the section's header, partly below the part's bottom edge: it fades out there like a page.
      Self.fade(part.pinnedRow, with: part.pinnedRowFade,
                above: pin.top + pin.height > frame.height + 0.5 ? frame.height - pin.top : nil)
    } else {
      part.scroll.frame = frame
      part.pinnedRow.isHidden = true
    }
    // The stuck label over the scroll view's top: the pages going under it are hidden, and fade in under it like at the
    // bottom edge.
    if let label = part.label, !part.scroll.isHidden {
      part.pinnedLabel.frame = NSRect(x: Self.bleed, y: frame.minY + label.top, width: max(0, frame.width - 2 * Self.bleed),
                                      height: label.height)
      part.pinnedLabel.isHidden = false
    } else {
      part.pinnedLabel.isHidden = true
    }
    Self.fade(part.scroll, with: part.pagesFade, below: part.pinnedLabel.isHidden ? 0 : labelBottom(in: part),
              above: part.scroll.bounds.height)
  }

  /// Masks `view` so its content fades to 10 % over the 5 pt above `edge` (from the view's top), and, with `top`, is
  /// hidden above `top` and fades in from 10 % over the 5 pt under it; or removes the mask. The gradient runs from the
  /// top edge: y = 1 in the layer's unit space, unless the layer is drawn flipped (the scroll view's is).
  private static func fade(_ view: NSView, with gradient: CAGradientLayer, below top: CGFloat = 0, above edge: CGFloat?) {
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
    let clear = NSColor.clear.cgColor, faded = NSColor.black.withAlphaComponent(0.1).cgColor, opaque = NSColor.black.cgColor
    // Stops from the top, in points.
    var stops: [(CGFloat, CGColor)] = []
    if top > 0 {
      stops += [(0, clear), (top, clear), (top, faded), (min(top + 5, max(top, edge - 5)), opaque)]
    } else {
      stops += [(0, opaque)]
    }
    stops += [(max(stops.last?.0 ?? 0, edge - 5), opaque), (max(stops.last?.0 ?? 0, edge), faded), (height, faded)]
    gradient.colors = stops.map { $0.1 }
    gradient.locations = stops.map { NSNumber(value: Double(min(1, max(0, $0.0 / height)))) }
    if layer.mask !== gradient { layer.mask = gradient }
  }
}

@MainActor
final class TabListController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  unowned let app: AppState
  var palette: Palette
  /// Shared and Main (every row when there's no Side section).
  weak var table: NSTableView?
  /// The Side section, from its header (`SideSectionPlacement`).
  weak var sideTable: NSTableView?
  weak var container: TabListContainerView? {
    didSet {
      for part in [oldValue?.main, oldValue?.side].compactMap({ $0 }) {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: part.scroll.contentView)
      }
      guard let container else { return }
      container.onResize = { [weak self] in
        self?.placeSideSection(animated: false)
        self?.updatePinnedRow()
        self?.scheduleHoverReconcile()
      }
      for part in [container.main, container.side] {
        let clip = part.scroll.contentView
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listScrolled), name: NSView.boundsDidChangeNotification, object: clip)
      }
    }
  }
  private(set) var rows: [SidebarRow] = [] {
    didSet {
      tabRowIndex = nil
      stickyAnchors = nil
      headerRows = nil
      sideStart = SidebarRowsBuilder.sideSectionStart(in: rows) ?? rows.count
    }
  }
  /// Where the Side section starts in `rows` (`rows.count` without one): `table` shows the rows before it, `sideTable`
  /// the rest.
  private(set) var sideStart = 0
  private var tabRowIndex: [UUID: Int]?

  /// Row index of a page in `rows` (O(1) after the first lookup per row change; tests and the drag hit-testing helpers).
  func rowIndex(ofTab id: UUID) -> Int? {
    if tabRowIndex == nil {
      var index: [UUID: Int] = [:]
      index.reserveCapacity(rows.count)
      for (i, row) in rows.enumerated() { if let tab = row.tab { index[tab.id] = i } }
      tabRowIndex = index
    }
    return tabRowIndex?[id]
  }

  /// The list's tables, top to bottom.
  var tables: [NSTableView] { [table, sideTable].compactMap { $0 } }

  /// The table showing row `i` of `rows`, and the row's index there.
  func place(ofRow i: Int) -> (table: NSTableView, row: Int)? {
    guard i >= 0, i < rows.count else { return nil }
    if i < sideStart { return table.map { ($0, i) } }
    return sideTable.map { ($0, i - sideStart) }
  }

  /// Row `i` of `rows` in window coordinates (the table's rect, not clipped to what's in view).
  func rowRectInWindow(_ i: Int) -> NSRect? {
    guard let (table, row) = place(ofRow: i), row < table.numberOfRows else { return nil }
    return table.convert(table.rect(ofRow: row), to: nil)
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
    super.init()
    pointer.onEvent = { [weak self] moved in self?.reconcileHover(pointerMoved: moved) }
    // The pointer went onto or off a row's button, which the list's own samples don't see.
    app.sidebar.onPageButtonHoverChange = { [weak self] in self?.scheduleHoverReconcile() }
    for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
    }
    trackHoverInputs()
  }

  func setWorkspace(_ ws: Workspace) {
    guard ws !== workspace else { return }
    workspace = ws
    generation += 1
    base = nil
    stopScrollAnimations()
    trackNewPageButtons()
    rebuild(animated: false)
    DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.scrollToActive() } }
    trackActiveTab()
  }

  /// Stops a scroll still sliding to the previous workspace's active page (`scrollRowToVisible(animated:)`, 0.2 s): it
  /// carried on in the next workspace's list and took it to the old target, its end when that was shorter.
  private func stopScrollAnimations() {
    guard let container else { return }
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0
      for part in [container.main, container.side] {
        let clip = part.scroll.contentView
        clip.animator().setBoundsOrigin(clip.bounds.origin)
      }
    }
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
    hoverCard.tearDown()
    generation += 1
    workspace = nil
    base = nil
    container = nil
    stopped = true
    // Not during the update that takes the list down.
    DispatchQueue.main.async { [app] in MainActor.assumeIsolated { app.sidebar.hover.clear() } }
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
    let t0 = CACurrentMediaTime()
    defer {
      if recordTimings { rebuildDurations.append((CACurrentMediaTime() - t0) * 1000) }
      SwitchCost.add("sidebar.rebuild", ms: (CACurrentMediaTime() - t0) * 1000)
      if ShellPerfCounters.enabled {
        ShellPerfCounters.tableRebuilds += 1
        ShellPerfCounters.tableRebuildMs += (CACurrentMediaTime() - t0) * 1000
        ShellPerfCounters.touch()
      }
    }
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
    let dragStarted = dragging && !builtDuringDrag
    let pickedUp = dragStarted ? pickedUpRow() : nil
    let dropTops = dragJustEnded && animated && app.preferences.enableAnimations ? mainRowTops() : nil
    builtDuringDrag = dragging
    let update: RowUpdate = !animated ? .reload : dragJustEnded ? .snap : .animated
    let pinnedRowTops = container?.pinnedRowTops
    apply(newRows, update: update)
    let animate = update == .animated && app.preferences.enableAnimations
    if !animate { container?.endSlides() }
    placeSideSection(animated: animate)
    updatePinnedRow()
    if animate, let pinnedRowTops { container?.slidePinnedRows(from: pinnedRowTops) }
    if let pickedUp { shiftForDragStart(pickedUp, animated: animate) }
    if let dropTops { slideMainRows(from: dropTops) }
    // Rows came, went or moved, maybe under a still pointer.
    scheduleHoverReconcile()
    // The drag's rows came in (its headers, the Side section's drop area, the lift) under the pointer: the drag tracks
    // it again, so what shows under a pointer held still from the pick-up is what a release does.
    if dragStarted { app.dragController.retrackAfterListMoved() }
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
    guard let table, let sideTable else { rows = newRows; return }
    let old = rows, oldStart = sideStart
    // A row kept on a folder's card whose ends changed (a page came or went next to it) draws its new part of the card.
    defer { if update != .reload { refreshCards(from: old) } }
    guard old.map(\.id) != newRows.map(\.id) else {
      rows = newRows
      return
    }
    let state = signposter.beginInterval("applyRows")
    defer { signposter.endInterval("applyRows", state) }
    if update == .reload {
      rows = newRows
      table.reloadData()
      sideTable.reloadData()
      return
    }
    let animate = update == .animated && app.preferences.enableAnimations
    // Each table takes its part of the rows (a page moved between Main and Side leaves one and comes into the other).
    let newStart = SidebarRowsBuilder.sideSectionStart(in: newRows) ?? newRows.count
    let changes = [
      plan(table, from: Array(old[..<oldStart]), to: Array(newRows[..<newStart]), animate: animate),
      plan(sideTable, from: Array(old[oldStart...]), to: Array(newRows[newStart...]), animate: animate),
    ]
    rows = newRows
    lastSlides = [:]
    for change in changes { perform(change, animate: animate) }
    // The list's first row is a label under the workspace title (`TabListDividerView.height(atTop:)`): one that came to
    // or left that place without being inserted takes its height and look there.
    if old.first?.id != newRows.first?.id {
      let moved = IndexSet([old.first?.id, newRows.first?.id].compactMap { id in
        newRows[..<newStart].firstIndex { $0.id == id }.flatMap { i -> Int? in
          if case .header = newRows[i].kind { return i } else { return nil }
        }
      })
      for i in moved {
        if let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? HostingCellView {
          configure(cell, for: newRows[i], atTop: isListTop(i, in: table))
        }
      }
      if !moved.isEmpty {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0
          ctx.allowsImplicitAnimation = false
          table.noteHeightOfRows(withIndexesChanged: moved)
        }
      }
    }
  }

  /// Rows of `rows` that were in `old` with other card ends (`SidebarRow.card`, not part of a row's identity) are given
  /// their row again.
  private func refreshCards(from old: [SidebarRow]) {
    guard old.contains(where: { $0.card != nil }) || rows.contains(where: { $0.card != nil }) else { return }
    let before = Dictionary(old.map { ($0.id, $0.card) }, uniquingKeysWith: { first, _ in first })
    for (i, row) in rows.enumerated() {
      guard let card = before[row.id], card != row.card, let (table, index) = place(ofRow: i) else { continue }
      // Now (or no longer) the card's first or last row: its height changes with the card's room.
      if card?.paddingTop != row.card?.paddingTop || card?.paddingBottom != row.card?.paddingBottom {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0
          ctx.allowsImplicitAnimation = false
          table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        }
      }
      guard let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? HostingCellView else { continue }
      configure(cell, for: row, atTop: isListTop(index, in: table))
    }
  }

  /// What one table does for a row change, read before `rows` changes (the old rows' places on screen).
  private enum TableChange {
    case none
    /// Rows only moved (every drag move inside a part): the views stay where they are and the changed ones show their
    /// new rows.
    case moves(NSTableView, changed: IndexSet, origins: [SidebarRow.RowID: CGFloat], heightsChanged: Bool, rows: [SidebarRow])
    /// A visible row goes away: it fades out in place (only NSTableView can keep its view around for that).
    case fade(NSTableView, removals: IndexSet, insertions: IndexSet)
    /// Insertions and removals nobody sees: the final layout at once, the row layers slide / fade in. `fadeIn`: kept rows
    /// that fade in where they now are instead of sliding there.
    case layout(NSTableView, removals: IndexSet, insertions: IndexSet, fadeIn: IndexSet, origins: [SidebarRow.RowID: CGFloat],
                rows: [SidebarRow])
  }

  private func plan(_ table: NSTableView, from old: [SidebarRow], to newRows: [SidebarRow], animate: Bool) -> TableChange {
    let oldIDs = old.map(\.id), newIDs = newRows.map(\.id)
    guard oldIDs != newIDs else { return .none }
    let newIDSet = Set(newIDs)
    // Every change keeps the table's size unless rows come or go: a table resize tells every prepared row that its
    // geometry in the window changed. `NSTableView.moveRow` resized the table three times per move (−1 row, +1 row at
    // the average row height, then the real height).
    if oldIDs.count == newIDs.count, newIDSet == Set(oldIDs) {
      var changed = IndexSet()
      for i in newIDs.indices where oldIDs[i] != newIDs[i] { changed.insert(i) }
      let origins = animate ? rowOrigins(of: old, at: changed, in: table) : [:]
      let heightsChanged = changed.contains { rowHeight(old[$0], in: table, at: $0) != rowHeight(newRows[$0], in: table, at: $0) }
      return .moves(table, changed: changed, origins: origins, heightsChanged: heightsChanged, rows: newRows)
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
    // A fresh New Page left (Esc, a click out): ⌘T made it in its section's New Page row's place (`createLastTab`) and
    // the button went at once, so the page's row goes at once and the button fades in where it was, as ⌘T swapped them.
    // The fade, with the button's row sliding up under it, read as a second New Page row coming up. Only a fresh one:
    // the button was hidden while it was there (a New Page with a report or subpages left it shown). Not during a drag,
    // whose projection takes rows away without closing anything.
    var swapped = IndexSet()
    if app.sidebar.tabDrag == nil {
      for i in removals {
        guard case .tab(let tab, let section) = old[i].kind, tab.isFreshNewPage, !newIDSet.contains(old[i].id),
              i + 1 < old.count, case .createPage(let next) = old[i + 1].kind, next == section else { continue }
        swapped.insert(i)
      }
    }
    let swappedButtons = Set(swapped.map { old[$0 + 1].id })
    // Every other row going away in sight is the section's button giving way to the empty workspace's one.
    let swapsBack = !swapped.isEmpty && removals.allSatisfy { i in
      guard !newIDSet.contains(old[i].id), NSLocationInRange(i, visible), !swapped.contains(i) else { return true }
      if case .createPage = old[i].kind { return true }
      return false
    }
    let fadeIn = !swapsBack ? IndexSet() : IndexSet(newRows.indices.filter { i in
      guard case .createPage = newRows[i].kind else { return false }
      return swappedButtons.contains(newRows[i].id) || insertions.contains(i)
    })
    if animate, visibleRowGoesAway, !swapsBack { return .fade(table, removals: removals, insertions: insertions) }
    // The table's own animation moved the row views frame by frame on the main thread, and every frame laid each moving
    // row out again and recomputed the window's drag margins and cursor.
    var around = IndexSet()
    let margin = insertions.count + removals.count + 1
    if visible.length > 0 {
      around.insert(integersIn: max(0, visible.location - margin)..<min(old.count, visible.location + visible.length + margin))
    }
    around.formUnion(removals)
    var origins = animate ? rowOrigins(of: old, at: around, in: table) : [:]
    for i in fadeIn { origins[newRows[i].id] = nil }
    return .layout(table, removals: removals, insertions: insertions, fadeIn: fadeIn, origins: origins, rows: newRows)
  }

  private func perform(_ change: TableChange, animate: Bool) {
    switch change {
    case .none:
      break
    case .moves(let table, let changed, let origins, let heightsChanged, let newRows):
      // The prepared cells take their new rows directly: `reloadData(forRowIndexes:)` also rebuilt the key-view loop of
      // each reloaded row, a synchronous focus traversal (~3 ms per row). Rows without a view get the right content
      // from the data source when they are created.
      for i in changed {
        if let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? HostingCellView {
          configure(cell, for: newRows[i], atTop: isListTop(i, in: table))
        }
      }
      if heightsChanged {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0
          ctx.allowsImplicitAnimation = false
          table.noteHeightOfRows(withIndexesChanged: changed)
        }
      }
      if animate { animateRowLayers(newRows, from: origins, only: changed, inserted: [], in: table) }
    case .fade(let table, let removals, let insertions):
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.1
        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        table.beginUpdates()
        table.removeRows(at: removals, withAnimation: [.effectFade])
        if !insertions.isEmpty { table.insertRows(at: insertions, withAnimation: [.effectFade]) }
        table.endUpdates()
      }
    case .layout(let table, let removals, let insertions, let fadeIn, let origins, let newRows):
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0
        ctx.allowsImplicitAnimation = false
        table.beginUpdates()
        if !removals.isEmpty { table.removeRows(at: removals, withAnimation: []) }
        if !insertions.isEmpty { table.insertRows(at: insertions, withAnimation: []) }
        table.endUpdates()
      }
      if animate { animateRowLayers(newRows, from: origins, only: nil, inserted: insertions.union(fadeIn), in: table) }
    }
  }

  /// Row `index` of `table` is the list's first row, right under the workspace title.
  private func isListTop(_ index: Int, in table: NSTableView) -> Bool { index == 0 && table === self.table }

  private func rowHeight(_ row: SidebarRow, in table: NSTableView, at index: Int) -> CGFloat {
    // The first and last rows of a folder's card: its room above and under them too.
    let card = (row.card?.paddingTop ?? 0) + (row.card?.paddingBottom ?? 0)
    return card + plainHeight(row, in: table, at: index)
  }

  private func plainHeight(_ row: SidebarRow, in table: NSTableView, at index: Int) -> CGFloat {
    switch row.kind {
    case .header: return TabListDividerView.height(atTop: isListTop(index, in: table))
    case .tab, .createPage, .folder, .folderDropArea: return Metrics.tabRowPitch
    case .divider: return FolderMetrics.dividerRowHeight
    case .emptyDropArea(let section):
      let natural = EmptyTabsDropAreaView.height(for: section, width: table.bounds.width,
                                                  quick: workspace?.isQuick == true && workspace?.tabs.isEmpty == true)
      return section == .side ? max(natural, sideDropAreaHeight ?? 0) : natural
    }
  }

  // MARK: The Side section's place

  /// The Side section's drop area's height during a drag (`placeSideSection`).
  private var sideDropAreaHeight: CGFloat?
  /// Whether that drop area grew to fit the split screen's icon (`SideSectionPlacement.dropAreaGrows`).
  private var sideDropAreaGrows = false

  /// Puts the Side section right under Main, or on the list's bottom edge as tall as its pages once Main reaches it, up
  /// to 70 % of the window's height, and sizes an empty Side section's drop area during a drag: as tall as its text
  /// needs, like Main's, or with the split screen's icon above its text on the list's bottom edge once Main fills the
  /// list (`SideSectionPlacement`). Runs after every row change and when the list's size changes.
  func placeSideSection(animated: Bool) {
    guard let container, let table, let sideTable else { return }
    guard sideStart < rows.count else {
      container.setSideTop(nil, animated: false)
      sideDropAreaHeight = nil
      sideDropAreaGrows = false
      return
    }
    let windowHeight = container.window?.contentView?.bounds.height ?? container.bounds.height
    let listTop = container.window?.contentView.map { $0.bounds.height - container.convert(NSPoint.zero, to: nil).y } ?? 0
    let listHeight = container.bounds.height
    let mainHeight = Self.contentHeight(of: table)
    // While a page is dragged an empty Side section is its header and drop area, counted at the height its text needs.
    let drop = (0..<sideTable.numberOfRows).last.flatMap { i -> Int? in
      if case .emptyDropArea(.side)? = row(i, in: sideTable)?.kind { return i } else { return nil }
    }
    let others = drop.map { drop in
      (0..<drop).reduce(CGFloat(0)) { sum, i in sum + (row(i, in: sideTable).map { rowHeight($0, in: sideTable, at: i) } ?? 0) }
    }
    let natural = EmptyTabsDropAreaView.height(for: .side, width: sideTable.bounds.width)
    let sideHeight = others.map { $0 + natural } ?? Self.contentHeight(of: sideTable)
    // While its drop area is the target the Side section stays where it is, grown or not. The area is
    // there because the dragged side pages are shown elsewhere; as the target it takes their slot out of Main, and
    // following Main's rows would move it from under the pointer: up with a short Main, leaving the pointer under it,
    // or down from the mark when Main no longer fills the list without the slot, the next move making the slot again.
    // A list shrinking under it raises it, so it still fits on the bottom edge (`heldTop`).
    // So does it while the pointer is on its label, which stands for Main's end (`TabDragSession.keptEmpty`).
    let held = drop != nil && (app.sidebar.tabDrag?.hoveredTarget == .emptyArea(.side) || app.sidebar.tabDrag?.keptEmpty == .side)
      ? container.sideTop.map {
        SideSectionPlacement.heldTop(current: $0, mainHeight: mainHeight, sideHeight: sideHeight, grows: sideDropAreaGrows,
                                     listTop: listTop, listHeight: listHeight, windowHeight: windowHeight)
      } : nil
    let top = held ?? SideSectionPlacement.top(mainHeight: mainHeight, sideHeight: sideHeight, dragging: drop != nil,
                                               listTop: listTop, listHeight: listHeight, windowHeight: windowHeight)
    container.setSideTop(top, animated: animated)
    guard let drop, let others else {
      sideDropAreaHeight = nil
      sideDropAreaGrows = false
      return
    }
    let grows = held != nil
      ? sideDropAreaGrows
      : SideSectionPlacement.dropAreaGrows(mainHeight: mainHeight, sideHeight: sideHeight, listHeight: listHeight)
    sideDropAreaGrows = grows
    let height = grows
      ? SideSectionPlacement.dropAreaHeight(natural: natural, sideHeight: listHeight - top, others: others)
      : natural
    guard height != sideDropAreaHeight else { return }
    sideDropAreaHeight = height
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0
      ctx.allowsImplicitAnimation = false
      sideTable.noteHeightOfRows(withIndexesChanged: [drop])
    }
  }

  /// The height of `table`'s rows, laid out in full.
  private static func contentHeight(of table: NSTableView) -> CGFloat {
    table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
  }

  // MARK: Scrolling under a dragged page

  /// The picked-up page's row in Main's part as a drag starts, read before the drag's rows (`DragStartShift`).
  private struct PickedUpRow {
    var tabID: UUID
    /// Its top in the table.
    var top: CGFloat
    /// Its middle from the top of Main's rows in view.
    var midY: CGFloat
    /// The height of Main's rows in view (above a pinned New Page row).
    var viewHeight: CGFloat
  }

  private func pickedUpRow() -> PickedUpRow? {
    guard let container, let table, let tab = app.sidebar.tabDrag?.draggingTab, let i = rowIndex(ofTab: tab.id), i < sideStart
    else { return nil }
    let rect = table.rect(ofRow: i)
    return PickedUpRow(tabID: tab.id, top: rect.minY, midY: rect.midY - container.main.scroll.contentView.bounds.minY,
                       viewHeight: container.main.scroll.frame.height)
  }

  /// A page picked up in the bottom quarter of Main's rows: Main scrolls so every row shows as far above where it was as
  /// the drag's Side section took from Main's part (its drop area on the list's bottom edge), with what the Main header
  /// coming in above pushed down, and the rows slide up there (`DragStartShift`).
  private func shiftForDragStart(_ picked: PickedUpRow, animated: Bool) {
    guard let container, let table, let i = rowIndex(ofTab: picked.tabID), i < sideStart else { return }
    let scroll = container.main.scroll
    guard let shift = DragStartShift.scroll(rowMidY: picked.midY, partHeight: picked.viewHeight,
                                            rowShift: table.rect(ofRow: i).minY - picked.top,
                                            partShrink: picked.viewHeight - scroll.frame.height),
          let moved = scrollPart(scroll, of: table, by: shift) else { return }
    guard animated else { return }
    // Each row in view now starts where it was drawn: the slide the row change gave it (same start, same timing), plus
    // the scroll. Rows that just came into view come up from under the Side section.
    let visible = table.rows(in: table.visibleRect)
    for i in visible.location..<visible.location + visible.length {
      guard let row = row(i, in: table), let layer = table.rowView(atRow: i, makeIfNecessary: true)?.layer else { continue }
      slide(row, layer, from: (layer.animation(forKey: "dew.slide") != nil ? lastSlides[row.id] ?? 0 : 0) + moved)
    }
  }

  /// Where Main's rows in view and around them are drawn, from the top of Main's part, with any slide in flight: read
  /// before a drop's row change (`slideMainRows`).
  private func mainRowTops() -> [SidebarRow.RowID: CGFloat] {
    guard let container, let table else { return [:] }
    let offset = container.main.scroll.contentView.bounds.minY
    let visible = table.rows(in: table.visibleRect)
    // As far as the list can move under them: its own height.
    let margin = Int((container.bounds.height / Metrics.tabRowPitch).rounded(.up)) + 1
    var tops: [SidebarRow.RowID: CGFloat] = [:]
    for i in max(0, visible.location - margin)..<min(sideStart, visible.location + visible.length + margin) {
      guard let row = row(i, in: table) else { continue }
      var y = table.rect(ofRow: i).minY - offset
      if let layer = table.rowView(atRow: i, makeIfNecessary: false)?.layer, let shown = layer.presentation() {
        y += shown.position.y - layer.position.y
      }
      tops[row.id] = y
    }
    return tops
  }

  /// A drop puts the projection's order in place at once, and Main's rows that move with it slide from where they were
  /// drawn (`tops`): the drag's Main header going away above them, and, at the list's end, the list coming down into the
  /// room the drag's Side section gives back (it was moved up by `shiftForDragStart`, or scrolled there under the page).
  private func slideMainRows(from tops: [SidebarRow.RowID: CGFloat]) {
    guard let container, let table else { return }
    let offset = container.main.scroll.contentView.bounds.minY
    let visible = table.rows(in: table.visibleRect)
    lastSlides = [:]
    for i in visible.location..<visible.location + visible.length {
      guard let row = row(i, in: table), let top = tops[row.id],
            let layer = table.rowView(atRow: i, makeIfNecessary: true)?.layer else { continue }
      slide(row, layer, from: top - (table.rect(ofRow: i).minY - offset))
    }
  }

  /// Draws `row`'s `layer` `dy` points from its place, then slides it there (the rows' 0.1 s ease-in-out).
  private func slide(_ row: SidebarRow, _ layer: CALayer, from dy: CGFloat) {
    // A Tidy glide still under way gives way entirely, its dim and raise too (`animateRowLayers`).
    layer.removeAnimation(forKey: "dew.slide")
    layer.removeAnimation(forKey: "dew.dim")
    layer.zPosition = 0
    guard abs(dy) > 0.5 else { return }
    let slide = CABasicAnimation(keyPath: "position")
    slide.isAdditive = true
    slide.fromValue = NSValue(point: NSPoint(x: 0, y: dy))
    slide.toValue = NSValue(point: .zero)
    slide.duration = 0.1
    slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.add(slide, forKey: "dew.slide")
    lastSlides[row.id] = dy
  }

  /// The list's parts while a page is dragged, in window coordinates from the top-left (as the drag's): Main's, then the
  /// Side section's when it shows (`DragEdgeScroll`).
  func dragScrollParts() -> [DragEdgeScroll.Part]? {
    guard let container, let table, let sideTable, let content = container.window?.contentView else { return nil }
    return [(0, container.main, table), (1, container.side, sideTable)].compactMap { id, part, table in
      guard !part.scroll.isHidden, part.scroll.frame.height > 0 else { return nil }
      let top = content.bounds.height - container.convert(NSPoint(x: 0, y: part.scroll.frame.minY), to: nil).y
      let offset = part.scroll.contentView.bounds.minY
      let end = table.frame.height - part.scroll.frame.height
      let labelled = if case .header? = row(0, in: table)?.kind { true } else { false }
      return DragEdgeScroll.Part(id: id, top: top, bottom: top + part.scroll.frame.height,
                                 labelHeight: labelled ? stuckLabelHeight(in: table) : 0, canScrollUp: offset > 0.5,
                                 canScrollDown: offset < end - 0.5)
    }
  }

  /// Whether `point` (window, from the top-left) is over the rows' column.
  func isInRowsColumn(_ point: CGPoint) -> Bool {
    guard let table, let content = table.window?.contentView else { return false }
    let local = table.convert(NSPoint(x: point.x, y: content.bounds.height - point.y), from: nil)
    return local.x >= table.bounds.minX && local.x < table.bounds.maxX
  }

  /// `y` (window, from the top) where a dragged page is on the rows. In a scroll zone past the list's edge (Main's
  /// label's reaches into the room under the workspace title, the bottom one past the list's bottom edge): on the rows
  /// at that edge, the slot following them as they scroll by. On the Side section's label scrolling Main down (`zone`),
  /// and on an empty Side section's label even when Main doesn't scroll: on Main's last rows in view, half a row up
  /// from its edge, the slot going down with them; only the split screen's drop area under that label takes the page
  /// there.
  func dragHitY(_ y: CGFloat, zone: (part: Int, edge: DragEdgeScroll.Edge)?) -> CGFloat {
    guard let parts = dragScrollParts(), let first = parts.first, let last = parts.last else { return y }
    if y < first.top || y > last.bottom {
      guard DragEdgeScroll.zones(parts).contains(where: { $0.contains(y) }) else { return y }
      return y < first.top ? first.top + 0.5 : last.bottom - 0.5
    }
    guard parts.count > 1, y > first.bottom else { return y }
    let scrollsMain = zone.map { $0 == (0, .bottom) } == true
    guard scrollsMain || isOnEmptySideLabel(y, parts: parts) else { return y }
    // Main's rows can end above its part's edge: the Side section held where it was over a slot taken out of Main
    // (`placeSideSection`). Then Main's last row is its New Page row: Main's end, no row moving.
    return min(first.bottom, mainRowsBottom() ?? first.bottom) - Metrics.tabRowPitch / 2
  }

  /// Where Main's last row ends (window, from the top), nil without rows.
  private func mainRowsBottom() -> CGFloat? {
    guard let table, table.numberOfRows > 0, let content = table.window?.contentView else { return nil }
    let end = table.rect(ofRow: table.numberOfRows - 1).maxY
    return content.bounds.height - table.convert(NSPoint(x: 0, y: end), to: nil).y
  }

  /// Whether `point` (window, from the top-left) is on the label of a Side section that shows only the split screen's
  /// drop area (empty, while a page is dragged): Main's end (`dragHitY`).
  func isOnEmptySideLabel(_ point: CGPoint) -> Bool {
    guard isInRowsColumn(point), let parts = dragScrollParts() else { return false }
    return isOnEmptySideLabel(point.y, parts: parts)
  }

  private func isOnEmptySideLabel(_ y: CGFloat, parts: [DragEdgeScroll.Part]) -> Bool {
    guard parts.count > 1, y >= parts[1].top, y < parts[1].top + parts[1].labelHeight, let sideTable,
          case .emptyDropArea? = row(1, in: sideTable)?.kind else { return false }
    return true
  }

  /// Scrolls part `id` of `dragScrollParts` by `dy` points (down the list when positive), as far as its rows go. Returns
  /// whether it moved.
  func scrollDragPart(_ id: Int, by dy: CGFloat) -> Bool {
    guard let container, let table = id == 0 ? table : sideTable else { return false }
    let scroll = id == 0 ? container.main.scroll : container.side.scroll
    return !scroll.isHidden && scrollPart(scroll, of: table, by: dy) != nil
  }

  /// Scrolls `scroll` by `dy`, within its rows; the distance it moved, or nil.
  private func scrollPart(_ scroll: NSScrollView, of table: NSTableView, by dy: CGFloat) -> CGFloat? {
    let clip = scroll.contentView
    let from = clip.bounds.minY
    let to = min(max(0, table.frame.height - scroll.frame.height), max(0, from + dy))
    guard abs(to - from) > 0.01 else { return nil }
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: to))
    scroll.reflectScrolledClipView(clip)
    return to - from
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
    let visible = table.rows(in: table.visibleRect)
    guard visible.length > 0 else { return }
    let timing = CAMediaTimingFunction(name: .easeInEaseOut)
    // Tidy's reorder glides in: each moved page 0.07 s after the one above it, over 0.5 s and
    // softly, so you can follow where things went.
    let glide = table === self.table && workspace.map { AppExtras.sidebar?.takeTidyGlide(for: $0.id, app: app) ?? false } ?? false
    let glideTiming = CAMediaTimingFunction(controlPoints: 0.25, 0.85, 0.3, 1)
    var glideOrder = 0
    var raised: [CALayer] = []
    for i in visible.location..<min(visible.location + visible.length, newRows.count) {
      if let only, !only.contains(i) { continue }
      let isNew = inserted.contains(i)
      guard let rowView = table.rowView(atRow: i, makeIfNecessary: isNew), let layer = rowView.layer else { continue }
      if let oldY = origins[newRows[i].id] {
        let dy = oldY - rowView.frame.minY
        // A glide still under way (an Undo right after Tidy) gives way entirely, its dim and raise too.
        layer.removeAnimation(forKey: "dew.slide")
        layer.removeAnimation(forKey: "dew.dim")
        layer.zPosition = 0
        guard abs(dy) > 0.5 else { continue }
        let slide = CABasicAnimation(keyPath: "position")
        slide.isAdditive = true
        slide.fromValue = NSValue(point: NSPoint(x: 0, y: dy))
        slide.toValue = NSValue(point: .zero)
        slide.duration = 0.1
        slide.timingFunction = timing
        if glide {
          slide.duration = Self.glideDuration
          slide.timingFunction = glideTiming
          slide.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + Self.glideStagger * Double(glideOrder)
          slide.fillMode = .backwards
          // Where rows cross, a page going up passes over the others, and one going down all but fades as it passes
          // under them, so their texts never read over each other.
          if dy * (table.isFlipped ? 1 : -1) > 0 {
            layer.zPosition = 1
            raised.append(layer)
          } else {
            let dim = CAKeyframeAnimation(keyPath: "opacity")
            dim.values = [1, 0.08, 0.08, 1]
            dim.keyTimes = [0, 0.2, 0.65, 1]
            dim.duration = slide.duration
            dim.beginTime = slide.beginTime
            dim.fillMode = .backwards
            layer.add(dim, forKey: "dew.dim")
          }
          glideOrder += 1
        }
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
    if !raised.isEmpty {
      let done = Self.glideDuration + Self.glideStagger * Double(glideOrder)
      Task { @MainActor [raised] in
        try? await Task.sleep(for: .seconds(done))
        // A row still sliding is a later glide's: it lowers it when that ends.
        for layer in raised where layer.animation(forKey: "dew.slide") == nil { layer.zPosition = 0 }
      }
    }
  }

  /// Tidy's glide (`animateRowLayers`): each moved row's slide, and the wait before the next row's.
  private static let glideDuration: CFTimeInterval = 0.5, glideStagger: CFTimeInterval = 0.07

  /// Scrolls the folder's row into view (Lazy Search's "Folders" row).
  func scrollToFolder(_ id: UUID, animated: Bool = false) {
    guard let i = rows.firstIndex(where: { if case .folder(let f) = $0.kind { return f.id == id } else { return false } }) else { return }
    scrollRowToVisible(i, animated: animated)
  }

  func scrollToActive(animated: Bool = false) {
    guard app.sidebar.tabDrag == nil, let active = workspace?.activeTab, let i = rowIndex(ofTab: active.id) else { return }
    scrollRowToVisible(i, animated: animated)
  }

  /// Scrolls row `i` of `rows` into view in its part, above the New Page row that pins under it
  /// (`NSTableView.scrollRowToVisible` put a row on the bottom edge, where that row then covered it).
  func scrollRowToVisible(_ i: Int, animated: Bool = false) {
    guard let container, let (table, row) = place(ofRow: i), row < table.numberOfRows,
          let clip = table.enclosingScrollView?.contentView else { return }
    let part = table === sideTable ? container.side : container.main
    let rect = table.rect(ofRow: row)
    let visible = clip.documentVisibleRect
    // Under its section's label stuck on the part's top edge, a row is out of view: it goes right under the label.
    let labelRoom = headers(in: table).contains { $0 < row } ? stuckLabelHeight(in: table) : 0
    guard !visible.contains(rect) || rect.minY < visible.minY + labelRoom - 0.5 else { return }
    let y = rect.minY < visible.minY + labelRoom ? rect.minY - labelRoom : rect.maxY - (part.frame.height - pinnedRowHeight(under: i))
    guard animated, app.preferences.enableAnimations else { table.scroll(NSPoint(x: 0, y: max(0, y))); return }
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.2
      clip.animator().setBoundsOrigin(NSPoint(x: 0, y: max(0, y)))
    }
  }

  // MARK: Row hover

  /// The list's tracking areas' owner (an area doesn't retain it).
  private let pointer = PointerTracker()
  private var stopped = false
  private var hoverReconcileScheduled = false
  private var hoverSettle = 0
  /// The page whose row the last full sample found uncovered (`isFrontmost`): pointer moves inside it reuse that answer,
  /// asked again 0.1 s later (the window server can take milliseconds to answer, and the pointer moves at 120 Hz).
  private weak var uncoveredTab: BrowserTab?
  private var coverRecheckScheduled = false

  /// Pointer moves over a table (in its visible part, whatever window is key) sample the hover.
  func trackPointer(in table: NSTableView) {
    table.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                         owner: pointer))
  }

  /// Samples the real pointer and hands the hover to the page row whose pill is under it, in view and not covered (by
  /// another window, or a modal, popup or panel of this window's own), or to none (`SidebarHoverTracker`). Runs on
  /// every pointer move over the list and after anything that can move a row under a still pointer (rows changing,
  /// scrolling, resizing, another workspace's list, the sidebar sliding in or out, a modal, a drag); writes only when
  /// the hovered row or its zone changes. Deliberately not a hover kept by each row, set and cleared by hover
  /// callbacks of its own: one that moved, was handed another page or was hidden under a still pointer could miss its
  /// "exited" and
  /// stay hovered (a phantom ✓), and its ✓'s "mark as done" preview could stay on its sub-pages.
  func reconcileHover(pointerMoved: Bool = false) {
    let t0 = CACurrentMediaTime()
    defer {
      SidebarCellCounters.hoverSamples += 1
      SidebarCellCounters.hoverMs += (CACurrentMediaTime() - t0) * 1000
    }
    let window = table?.window
    let reused = pointerMoved ? uncoveredTab : nil
    let target = window.flatMap { hoverTarget(at: $0.mouseLocationOutsideOfEventStream, in: $0, uncovered: reused) }
    if let target, target.tab === reused { scheduleCoverRecheck() } else { uncoveredTab = target?.tab }
    app.sidebar.hover.set(target?.tab, zone: target?.zone ?? .none)
    hoverCard.hoverChanged(target.map { ($0.tab, $0.pill) }, in: window, sidebar: sidebarColumnInWindow)
    let folderItem = target == nil ? window.flatMap { folderItemHover(at: $0.mouseLocationOutsideOfEventStream, in: $0) } : nil
    if app.sidebar.hoveredFolderItemID != folderItem {
      app.sidebar.hoveredFolderItemID = folderItem
      FolderPeek.hoverChanged(app)
    }
  }

  /// The sidebar's column in window coordinates, out to the sidebar's own edge: where the page starts beside a docked
  /// sidebar, the panel's edge for a floating one (`ShellGeometry`), not the rows' (the list less the room it leaves on
  /// its sides for their shadows).
  private var sidebarColumnInWindow: CGRect? {
    guard let container, container.window != nil else { return nil }
    let rows = container.convert(container.bounds, to: nil).insetBy(dx: TabListContainerView.bleed, dy: 0)
    let layout = app.layout
    let width = app.sidebar.liveResizeWidth ?? layout.savedLeftPanelWidth
    let edge = layout.leftPanelFloatingEnabled ? ShellGeometry.floatingSidebarPanelMaxX(sidebarWidth: width) : width
    var column = rows
    column.size.width = max(rows.width, edge - rows.minX)
    return column
  }

  /// The card of the page whose row the pointer rests on (`PageHoverCardController`).
  private(set) lazy var hoverCard = PageHoverCardController(app: app)

  /// The folder or divider whose row is under the pointer at `point` (window coordinates), in view and not covered.
  func folderItemHover(at point: NSPoint, in window: NSWindow) -> UUID? {
    guard !stopped, workspace != nil, !app.sidebar.isDragging, app.layout.sidebarVisible, window.isVisible,
          !window.isMiniaturized, window.occlusionState.contains(.visible) else { return nil }
    for table in tables where table.window === window && !table.isHiddenOrHasHiddenAncestor {
      let local = table.convert(point, from: nil)
      guard table.visibleRect.contains(local) else { continue }
      let index = table.row(at: local)
      let id: UUID
      switch row(index, in: table)?.kind {
      case .folder(let folder)?: id = folder.id
      case .divider(let divider, _)?:
        guard local.x - table.rect(ofRow: index).minX >= FolderMetrics.indent else { return nil }
        id = divider.id
      default: return nil
      }
      return isFrontmost(table, at: point, in: window) ? id : nil
    }
    return nil
  }

  /// The page row and zone the pointer at `point` (window coordinates) hovers (the perf harness samples it directly).
  /// `uncovered`: a page whose row is known to be uncovered (`isFrontmost` isn't asked again for it).
  /// `pill`: the row's pill, in window coordinates.
  func hoverTarget(at point: NSPoint, in window: NSWindow, uncovered: BrowserTab? = nil)
    -> (tab: BrowserTab, zone: SidebarRowHover, pill: CGRect)? {
    guard !stopped, workspace != nil, !app.sidebar.isDragging, app.layout.sidebarVisible, window.isVisible,
          !window.isMiniaturized, window.occlusionState.contains(.visible) else { return nil }
    for table in tables where table.window === window && !table.isHiddenOrHasHiddenAncestor {
      let local = table.convert(point, from: nil)
      // Only the part in view: the pinned New Page row sits over the rows past the scroll view's bottom edge.
      guard table.visibleRect.contains(local) else { continue }
      let index = table.row(at: local)
      guard let listRow = row(index, in: table), case .tab(let tab, _) = listRow.kind else { return nil }
      // A folder card's first or last row: its pill sits off the row's middle by the card's room (`CardEdges.paddingTop`).
      var rowRect = table.rect(ofRow: index)
      rowRect.origin.y += listRow.card?.paddingTop ?? 0
      rowRect.size.height -= (listRow.card?.paddingTop ?? 0) + (listRow.card?.paddingBottom ?? 0)
      let zone = SidebarHoverGeometry.zone(at: local, inRow: rowRect, isSubTab: tab.isSubTab,
                                           folderIndent: listRow.isInFolder ? FolderMetrics.indent : 0,
                                           trailingInset: listRow.isInFolder ? FolderMetrics.cardInset : 0)
      guard zone != .none, tab === uncovered || isFrontmost(table, at: point, in: window) else { return nil }
      let pill = SidebarHoverGeometry.pillRect(inRow: rowRect, isSubTab: tab.isSubTab,
                                               folderIndent: listRow.isInFolder ? FolderMetrics.indent : 0,
                                               trailingInset: listRow.isInFolder ? FolderMetrics.cardInset : 0)
      return (tab, zone, table.convert(pill, to: nil))
    }
    return nil
  }

  /// Nothing over the list at `point` (window coordinates): no other window, and nothing of this window's own that
  /// takes the pointer there (a modal's backdrop, an extension popup). Tracking areas see the pointer through both.
  private func isFrontmost(_ table: NSTableView, at point: NSPoint, in window: NSWindow) -> Bool {
    guard NSWindow.windowNumber(at: window.convertPoint(toScreen: point), belowWindowWithWindowNumber: 0) == window.windowNumber,
          let content = window.contentView else { return false }
    return content.hitTest(content.superview?.convert(point, from: nil) ?? point)?.isDescendant(of: table) == true
  }

  /// A full sample once pointer moves have reused the cover check for 0.1 s: a window or a panel that came over the row
  /// since (or that the pointer moved onto) ends its hover then.
  private func scheduleCoverRecheck() {
    guard !coverRecheckScheduled else { return }
    coverRecheckScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.coverRecheckScheduled = false
        if !self.stopped { self.reconcileHover() }
      }
    }
  }

  /// Samples the hover once the current runloop turn is done (never inside an update flush: `setWorkspace` runs in
  /// one), however many changes asked for it.
  func scheduleHoverReconcile() {
    guard !hoverReconcileScheduled else { return }
    hoverReconcileScheduled = true
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.hoverReconcileScheduled = false
        self.reconcileHover()
      }
    }
  }

  /// A drag starting or ending, the sidebar sliding in or out, a modal opening or closing, page previews turned on or off.
  private func trackHoverInputs() {
    _ = withObservationTracking {
      (app.sidebar.isDragging, app.layout.sidebarVisible, app.isAnyModalShowing, app.preferences.pagePreviews)
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, !self.stopped else { return }
          self.trackHoverInputs()
          self.reconcileHover()
          // Again once a slide (`.fastSnap`, `.slowSmooth` in focus mode) has settled under a still pointer.
          self.hoverSettle += 1
          let settle = self.hoverSettle
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
              guard let self, !self.stopped, self.hoverSettle == settle else { return }
              self.reconcileHover()
            }
          }
        }
      }
    }
  }

  /// The list's window was covered, minimised or closed (it gets no pointer moves then).
  @objc private func windowChanged(_ note: Notification) {
    guard let window = note.object as? NSWindow, window === table?.window else { return }
    scheduleHoverReconcile()
  }

  // MARK: New Page row pinned to the bottom

  /// Each part's New Page rows and where their sections start, in the part's own row indexes (made again when the rows
  /// change).
  private var stickyAnchors: (main: [StickyCreatePageRow.Anchor], side: [StickyCreatePageRow.Anchor])?
  private func anchors(in table: NSTableView) -> [StickyCreatePageRow.Anchor] {
    let anchors = stickyAnchors ?? (StickyCreatePageRow.anchors(in: Array(rows[..<sideStart])),
                                    StickyCreatePageRow.anchors(in: Array(rows[sideStart...])))
    stickyAnchors = anchors
    return table === sideTable ? anchors.side : anchors.main
  }
  /// The sections whose New Page row shows its button: it's empty while the section holds a fresh New Page, and an
  /// empty row isn't pinned.
  private var sectionsWithNewPageButton: Set<TabListSection> = []
  private var updatingPin = false

  @objc private func listScrolled(_ note: Notification) {
    updatePinnedRow()
    scheduleHoverReconcile()
  }

  /// Pins the New Page row of the section running past its part's bottom edge, or unpins it (no pin while a page is
  /// dragged: the list keeps all of its rows as drop places, and the row is a drop target in its own place).
  func updatePinnedRow() {
    guard !updatingPin, let container else { return }
    updatingPin = true
    defer { updatingPin = false }
    for (part, table) in [(container.main, table), (container.side, sideTable)] {
      guard let table else { continue }
      let clip = part.scroll.contentView
      // Resizing the scroll view can move its scroll offset (at the end of the list): read the pin again.
      for _ in 0..<3 {
        let pin = part.scroll.isHidden ? nil : pinnedRow(in: table, viewport: part.frame.height, offset: clip.bounds.minY)
        guard pin != part.pin else { break }
        container.setPin(pin, in: part) { [app, palette] section in
          AnyView(CreatePageButtonView(section: section)
            .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app))
        }
      }
    }
    updateStuckLabels()
  }

  // MARK: Section labels stuck on the top edge

  /// Each part's header rows, in the part's own row indexes (made again when the rows change).
  private var headerRows: (main: [Int], side: [Int])?
  private func headers(in table: NSTableView) -> [Int] {
    func indexes(_ part: ArraySlice<SidebarRow>) -> [Int] {
      part.indices.compactMap { i in if case .header = part[i].kind { return i - part.startIndex } else { return nil } }
    }
    let headers = headerRows ?? (indexes(rows[..<sideStart]), indexes(rows[sideStart...]))
    headerRows = headers
    return table === sideTable ? headers.side : headers.main
  }

  /// The height of the label stuck on `table`'s part: on Main's, it's under the workspace title, as the list's first row.
  private func stuckLabelHeight(in table: NSTableView) -> CGFloat { TabListDividerView.height(atTop: table === self.table) }

  /// Sticks the label of the section at the top of each part on the part's top edge while the label's own row is
  /// scrolled past, the next label pushing it out (`StickySectionHeader`).
  private func updateStuckLabels() {
    guard let container else { return }
    for (part, table) in [(container.main, table), (container.side, sideTable)] {
      guard let table else { continue }
      var label: TabListContainerView.Pin?
      if !part.scroll.isHidden, numberOfRows(in: table) == table.numberOfRows {
        let headers = headers(in: table).map { (index: $0, top: table.rect(ofRow: $0).minY) }
        if let pin = StickySectionHeader.pin(headers: headers, height: stuckLabelHeight(in: table), offset: part.scroll.contentView.bounds.minY),
           case .header(let section)? = row(pin.index, in: table)?.kind {
          label = .init(section: section, top: pin.top, height: stuckLabelHeight(in: table))
        }
      }
      let atTop = table === self.table
      container.setLabel(label, in: part) { [app, palette] section in
        AnyView(TabListDividerView(section: section, atTop: atTop)
          .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app))
      }
    }
  }

  /// Where the label stuck on `table`'s part ends, in the table's coordinates; nil without one. The rows above it are
  /// under the label: hidden, and no place to drop a page on (`DragController.tabListHit`).
  func stuckLabelBottom(in table: NSTableView) -> CGFloat? {
    guard let container else { return nil }
    let part = table === sideTable ? container.side : container.main
    guard part.label != nil, !part.scroll.isHidden else { return nil }
    return part.scroll.contentView.bounds.minY + container.labelBottom(in: part)
  }

  private func pinnedRow(in table: NSTableView, viewport: CGFloat, offset: CGFloat) -> TabListContainerView.Pin? {
    guard app.sidebar.tabDrag == nil, numberOfRows(in: table) == table.numberOfRows else { return nil }
    for anchor in anchors(in: table) where sectionsWithNewPageButton.contains(anchor.section) {
      let rect = table.rect(ofRow: anchor.row)
      if let top = StickyCreatePageRow.pinnedTop(naturalTop: rect.minY - offset,
                                                 contentTop: table.rect(ofRow: anchor.contentRow).minY - offset,
                                                 height: rect.height, viewport: viewport) {
        return .init(section: anchor.section, top: top, height: rect.height)
      }
    }
    return nil
  }

  /// The height of the New Page row that pins under row `i` of `rows` when `i` sits on its part's bottom edge (0 for
  /// rows outside the main and side sections, and while a page is dragged).
  private func pinnedRowHeight(under i: Int) -> CGFloat {
    guard app.sidebar.tabDrag == nil, let (table, row) = place(ofRow: i), numberOfRows(in: table) == table.numberOfRows else { return 0 }
    guard let anchor = anchors(in: table).first(where: { $0.contentRow <= row && row < $0.row }),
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

  /// Row `index` of `rows`.
  func row(at index: Int) -> SidebarRow? { rows[safe: index] }

  /// Row `index` of `tableView`.
  func row(_ index: Int, in tableView: NSTableView) -> SidebarRow? {
    guard index >= 0, index < numberOfRows(in: tableView) else { return nil }
    return rows[safe: (tableView === sideTable ? sideStart : 0) + index]
  }

  // MARK: NSTableViewDataSource / Delegate

  func numberOfRows(in tableView: NSTableView) -> Int { tableView === sideTable ? rows.count - sideStart : sideStart }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    guard let r = self.row(row, in: tableView) else { return 40 }
    return rowHeight(r, in: tableView, at: row)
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
    guard let r = self.row(row, in: tableView) else { return nil }
    let id = NSUserInterfaceItemIdentifier("row")
    let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? HostingCellView) ?? HostingCellView(identifier: id)
    configure(cell, for: r, atTop: isListTop(row, in: tableView))
    return cell
  }

  private func configure(_ cell: HostingCellView, for row: SidebarRow, atTop: Bool) {
    // A reused cell (scrolling, or a drag move handing the cell another row) must not animate from the previous
    // row's values (indent, progress pill, hover) to this row's.
    cell.set(AnyView(content(for: row, atTop: atTop)
      .transaction(value: row.id) { $0.disablesAnimations = true }
      .environment(app).environment(palette).environment(app.library).sidebarAnimationPolicy(app)))
  }

  @ViewBuilder
  private func content(for row: SidebarRow, atTop: Bool) -> some View {
    switch row.kind {
    case .header(let section):
      TabListDividerView(section: section, atTop: atTop)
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
    }
  }

  // MARK: Empty space

  /// Row `index` of `table` (or none, -1) is no page, folder or divider: right-clicking it is on the list's empty space.
  func isEmptySpace(row index: Int, in table: NSTableView) -> Bool {
    guard let listRow = row(index, in: table) else { return true }
    switch listRow.kind {
    case .header, .createPage, .emptyDropArea: return true
    case .tab, .folder, .divider, .folderDropArea: return false
    }
  }

  func emptySpaceMenu() -> NSMenu? { SidebarEmptySpaceMenu.make(app: app) }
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
    let inSlot = isDragged && drag?.draggedPosition != nil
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
                          quick: app.sidebar.tabDrag == nil && app.currentWorkspace?.isQuick == true && app.currentWorkspace?.tabs.isEmpty == true)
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
  /// Row hover samples (`TabListController.reconcileHover`) and their main-thread time (ms).
  static var hoverSamples = 0
  static var hoverMs = 0.0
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
    SwitchCost.add("layout.rows", ms: (CACurrentMediaTime() - t0) * 1000)
  }
}

/// Forwards the list's pointer moves (`TabListController.trackPointer`); the controller samples the pointer itself, so
/// it doesn't matter which area an event came from, or whether an "exited" is missed.
private final class PointerTracker: NSResponder {
  /// `true` for a move (inside the list), `false` for entering or leaving it.
  var onEvent: (@MainActor (_ moved: Bool) -> Void)?
  override func mouseEntered(with event: NSEvent) { onEvent?(false) }
  override func mouseMoved(with event: NSEvent) { onEvent?(true) }
  override func mouseExited(with event: NSEvent) { onEvent?(false) }
}

/// The list's clip view. With the room beside the rows (`TabListContainerView.bleed`, the scroll view's left / right
/// content insets) its x rests at minus the left inset: `setBoundsOrigin` and `NSView.scroll(_:)` keep it there, but
/// `scroll(to:)` takes the x it's given, and x 0 would move the rows off the column's edges.
private final class TabListClipView: NSClipView {
  override func scroll(to newOrigin: NSPoint) {
    super.scroll(to: NSPoint(x: -contentInsets.left, y: newOrigin.y))
  }

  /// Under the last row: the list's empty space (`SidebarEmptySpaceMenu`).
  override func menu(for event: NSEvent) -> NSMenu? {
    if let table = documentView as? TabListNSTableView, let controller = table.delegate as? TabListController {
      return controller.emptySpaceMenu()
    }
    return super.menu(for: event)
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

// MARK: - The workspace row's swipe

@MainActor
extension TabListController {
  /// Two fingers sideways switched workspace (`WorkspaceRowController`): the new pages come in 24 pt from the side the
  /// next workspace is on (+1 the right), crossfading from the old ones, 180 ms (the list's own layer
  /// gets a CA fade and a small translation, nothing is laid out again; the title, applets and row stay still). Reduce
  /// Motion: the fade only. Animations off: nothing.
  func slideIn(from step: Int) {
    guard AnimationPolicy.app.enabled, let layer = container?.layer else { return }
    let fade = CATransition()
    fade.type = .fade
    fade.duration = 0.18
    layer.add(fade, forKey: "workspaceRow.swipeFade")
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    let slide = CABasicAnimation(keyPath: "transform.translation.x")
    slide.fromValue = CGFloat(step) * 24
    slide.toValue = 0
    slide.duration = 0.18
    slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
    layer.add(slide, forKey: "workspaceRow.swipeSlide")
  }

  /// The workspace whose pages the list holds now (a swipe's hand-over waits for the new one).
  var listedWorkspaceID: UUID? { workspace?.id }

  /// The slide ends at once: a click or a drag goes where the rows really are.
  func finishSlide() {
    container?.layer?.removeAnimation(forKey: "workspaceRow.swipeFade")
    container?.layer?.removeAnimation(forKey: "workspaceRow.swipeSlide")
  }
}
