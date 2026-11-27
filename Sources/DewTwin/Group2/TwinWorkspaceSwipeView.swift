import AppKit
import DewCore

/// The column between workspaces, as desktop Spaces (Sidebar/WorkspaceRow/WorkspaceSwipe.swift's `WorkspaceSwipeCarousel`
/// and `WorkspaceSwipeView`, in AppKit): the current column is the real one (`live`: the sidebar puts the column's views,
/// applets to the list, in it; its table never laid out again while it moves); the neighbours (two each way) are live,
/// read-only previews (`TwinWorkspaceColumnPreview`) that wait just outside the column, laid out and drawn, clipped away.
/// Each waits in a `Slot` over the column, moved aside by its layer only (AppKit never draws a view it counts as outside
/// its ancestors).
/// A swipe only moves two layers (Core Animation transforms): nothing is built, laid out or drawn per trackpad packet, and
/// nothing is ever rendered into a bitmap. A missing preview is built at idle, one per run-loop turn, never during a press,
/// a drag, a swipe or the row's drip.
///
/// Its frame is the column's (the swipe's pitch is its width + 8, `WorkspaceSwipeState.pitch`). The controller's swipe
/// state talks to it under today's name (`WorkspaceSwipeView`).
@MainActor
final class TwinWorkspaceSwipeView: NSView {
  weak var swipe: WorkspaceSwipeState?
  private let app: AppState
  /// The real column: the sidebar adds the column's views here, in this view's coordinates.
  let live = LiveColumn()
  /// Clips the waiting neighbours away (they sit at ± one column and more).
  private let viewport = Viewport()
  /// Carries the neighbours across with the fingers.
  private let strip = Flipped()
  /// The neighbours' previews, by workspace, at their offset from the current one (−2…2; 0 is the current workspace's,
  /// hidden behind the real column unless it stands in for it, `cover`).
  private var previews: [UUID: TwinWorkspaceColumnPreview] = [:]
  private var offsets: [UUID: Int] = [:]
  private var previewSize: CGSize = .zero
  private var warmup: DispatchWorkItem?
  private var handingOff = false
  private var lastFrame: CFTimeInterval = 0
  private(set) var maxFrameGap: CFTimeInterval = 0
  private var maxTrackingFrameGap: CFTimeInterval = 0
  private var samplingMotion = false
  private var motionSampleLastFrame: CFTimeInterval = 0
  private(set) var maxMovingFrameGap: CFTimeInterval = 0
  private(set) var motionUpdates = 0
  private(set) var tableLayoutsDuringMotion = 0
  private var initialLayouts = 0
  private var displayLink: CADisplayLink?
  private var observation: TwinObservation?
  private var scheme: ColorScheme?
  /// The neighbours that should be waiting (`neighbours`), kept by `sync` from the observation: `layout()` places the
  /// previews from these only.
  private var wanted: [Int: Workspace] = [:]
  var isCompositing: Bool { layer?.masksToBounds == true }
  var liveIsHidden: Bool { live.isHidden }
  /// A landed workspace's preview standing in for the real column until its list shows that workspace (a quick next swipe,
  /// or a click, ended the hand-over before it had).
  private var cover: (id: UUID, host: TwinWorkspaceColumnPreview)?
  var isCovered: Bool { cover != nil }
  override var isFlipped: Bool { true }

  init(app: AppState, swipe: WorkspaceSwipeState) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("swipeView.init", launchTally) }
    self.app = app
    self.swipe = swipe
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = false
    live.wantsLayer = true
    live.clipsToBounds = false
    addSubview(live)
    viewport.wantsLayer = true
    viewport.clipsToBounds = true
    viewport.layer?.masksToBounds = true
    addSubview(viewport)
    strip.wantsLayer = true
    strip.clipsToBounds = false
    viewport.addSubview(strip)
    // The neighbours follow the current workspace and the list; the previews take a new look (light / dark) at once.
    wanted = neighbours
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.app.workspaceRow.isOn
      _ = self.app.currentWorkspace?.id
      _ = self.app.library.visibleWorkspacesInThisWindow.map(\.id)
      _ = self.app.palette.resolvedColorScheme
    }, changed: { [weak self] _ in self?.sync() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// `WorkspaceSwipeCarousel.dismantleNSView`: the swipe ends with the view.
  func uninstall() {
    observation?.cancel()
    swipe?.end()
  }

  /// `canWarm`: no build during a press, a drag, a swipe, or the row opening or closing.
  private var canWarm: Bool {
    let row: WorkspaceRowController = app.workspaceRow
    return !row.pointerPressed && !app.sidebar.isDragging && !row.swipe.isActive && (row.state.phase == .hidden || row.state.phase == .open)
  }

  /// Offsets from the current workspace to the ones that should be waiting. 0: the current workspace's own preview, parked
  /// out of sight behind the real column; after a switch it is the one just left, so a switch builds one preview, not two.
  private var neighbours: [Int: Workspace] {
    guard app.workspaceRow.isOn, let current = app.currentWorkspace else { return [:] }
    // Where a swipe steps: every workspace with a tile, Quick, Agents and a shown Shared with me too (`visibleWorkspacesInThisWindow`, main ee1543911).
    let list = app.library.visibleWorkspacesInThisWindow
    guard let index = list.firstIndex(of: current) else { return [:] }
    var wanted: [Int: Workspace] = [:]
    for k in [-2, -1, 0, 1, 2] where list.indices.contains(index + k) { wanted[k] = list[index + k] }
    return wanted
  }

  private func sync() {
    wanted = neighbours
    let scheme = app.palette.resolvedColorScheme
    if self.scheme != scheme {
      self.scheme = scheme
      for preview in previews.values { preview.needsLayout = true; preview.refresh() }
    }
    if swipe?.isActive != true { placePreviews() }
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("swipeView.layout", launchTally) }
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    live.frame = bounds
    viewport.frame = bounds
    strip.frame = viewport.bounds
    CATransaction.commit()
    if previewSize != bounds.size {
      previewSize = bounds.size
      // A new height shows a different number of pages.
      for preview in previews.values { preview.size = bounds.size }
    }
    if swipe?.isActive != true { placePreviews() }
  }

  /// Each neighbour at its offset (at ± one column the swipe brings it in); the ones no longer needed go, the missing ones
  /// are built at idle.
  private func placePreviews() {
    let wanted = self.wanted
    var next: [UUID: Int] = [:]
    for (k, workspace) in wanted { next[workspace.id] = k }
    if let cover { next[cover.id] = 0 }
    for (id, preview) in previews where next[id] == nil {
      Slot.remove(preview)
      previews[id] = nil
    }
    offsets = next
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (id, preview) in previews {
      let k = offsets[id] ?? 0
      place(preview, at: k)
      preview.isHidden = k == 0 && cover?.id != id
    }
    CATransaction.commit()
    if previews.count < wanted.count { scheduleWarmup() }
  }

  private func scheduleWarmup(after delay: TimeInterval = 0.25) {
    warmup?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.warmOne() }
    warmup = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  /// One missing neighbour, nearest first; then the next on a later turn.
  private func warmOne() {
    guard !bounds.isEmpty, window != nil else { return }
    guard swipe?.isActive != true, canWarm else { scheduleWarmup(); return }
    let wanted = neighbours
    // The next ones first, then the current one's (the next switch's "just left"), then the far ones.
    func rank(_ k: Int) -> Int { k == 0 ? 1 : abs(k) == 1 ? 0 : 2 }
    guard let pick = wanted.filter({ previews[$0.value.id] == nil }).min(by: { rank($0.key) < rank($1.key) }) else { return }
    build(pick.value, at: pick.key)
    if wanted.contains(where: { previews[$0.value.id] == nil }) { scheduleWarmup(after: 0.05) }
  }

  @discardableResult
  private func build(_ workspace: Workspace, at k: Int) -> TwinWorkspaceColumnPreview? {
    let started = CACurrentMediaTime()
    SwitchCost.count("preview.build")
    let preview = TwinWorkspaceColumnPreview(app: app, workspace: workspace, size: bounds.size)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let slot = Slot(preview)
    strip.addSubview(slot)
    place(preview, at: k)
    preview.isHidden = k == 0 && cover?.id != workspace.id
    // Built while a swipe is under way (the fingers head its way): on screen, so its rows observe.
    if displayLink != nil { preview.rowsLive = true }
    preview.layoutSubtreeIfNeeded()
    CATransaction.commit()
    previews[workspace.id] = preview
    offsets[workspace.id] = k
    SwitchCost.add("layout.preview", ms: (CACurrentMediaTime() - started) * 1000)
    return preview
  }

  // MARK: Test hooks (WorkspaceSwipe.swift's, for UIWorkspaceRowTests)

  /// Test only (`UIRowWakeTests+Twin.swift`; never read by the app): the previews this column should have are all
  /// built, none is left to go, and none waits to be built again or for its observation, nor does the column's own: the
  /// warm-up (the nearest after 0.25 s, the rest 0.05 s apart, the parked current one after the nearest) and the
  /// refreshes it leaves have run. Read from what's built, so nothing is kept for it on the build path.
  var previewsSettledForTesting: Bool {
    guard observation?.pendingForTesting != true else { return false }
    var ids = Set(neighbours.values.map(\.id))
    if let cover { ids.insert(cover.id) }
    return Set(previews.keys) == ids && previews.values.allSatisfy { $0.settledForTesting }
  }


  /// Test only (renders both): how far the current workspace's parked preview differs from the real column, as the
  /// share of compared pixels that differ visibly (any channel off by more than 40 of 255), over the column's top
  /// `height` points; nil without a parked preview. Both images are written next to the E2E's temp files for a look.
  func debugPreviewMismatch(height: CGFloat) -> Double? {
    guard let id = offsets.first(where: { $0.value == 0 })?.key, let parked = previews[id] else { return nil }
    let wasHidden = parked.isHidden
    parked.isHidden = false
    defer { parked.isHidden = wasHidden }
    // Its rows as a swipe would show them (draw-only rows read again as their preview comes on screen).
    let wasLive = parked.rowsLive
    parked.rowsLive = true
    defer { parked.rowsLive = wasLive }
    let rect = CGRect(x: 0, y: 0, width: bounds.width, height: min(height, bounds.height))
    func render(_ view: NSView) -> CGImage? {
      view.layoutSubtreeIfNeeded()
      guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
      view.cacheDisplay(in: rect, to: rep)
      return rep.cgImage
    }
    guard let a = render(live), let b = render(parked) else { return nil }
    for (name, image) in [("live", a), ("preview", b)] {
      let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wsrow-preview-check-\(name).png")
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
    let w = Int(rect.width), h = Int(rect.height)
    func pixels(_ image: CGImage) -> [UInt8] {
      var data = [UInt8](repeating: 0, count: w * h * 4)
      data.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      }
      return data
    }
    let pa = pixels(a), pb = pixels(b)
    var differing = 0
    for i in stride(from: 0, to: pa.count, by: 4) {
      if (0..<4).contains(where: { abs(Int(pa[i + $0]) - Int(pb[i + $0])) > 40 }) { differing += 1 }
    }
    return Double(differing) / Double(max(1, w * h))
  }

  /// The current workspace's own preview is built, parked behind the real column (tests).
  var currentPreviewBuilt: Bool { offsets.contains { $0.value == 0 && previews[$0.key] != nil } }

  /// The UI regression rejects a blank neighbour: the next one's preview has drawn something (test only: it renders it).
  var nextPreviewHasInk: Bool {
    guard let id = offsets.first(where: { $0.value == 1 })?.key, let previewHost = previews[id],
          let rep = previewHost.bitmapImageRepForCachingDisplay(in: previewHost.bounds) else { return false }
    // Its rows as a swipe would show them (draw-only rows read again as their preview comes on screen).
    let wasLive = previewHost.rowsLive
    previewHost.rowsLive = true
    defer { previewHost.rowsLive = wasLive }
    previewHost.layoutSubtreeIfNeeded()
    previewHost.cacheDisplay(in: previewHost.bounds, to: rep)
    guard let image = rep.cgImage else { return false }
    var pixels = [UInt8](repeating: 0, count: 32 * 32 * 4)
    return pixels.withUnsafeMutableBytes { bytes in
      guard let context = CGContext(data: bytes.baseAddress, width: 32, height: 32, bitsPerComponent: 8,
        bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
      let values = bytes.bindMemory(to: UInt8.self)
      return stride(from: 3, to: values.count, by: 4).filter { values[$0] > 16 }.count > 5
    }
  }

  func begin(previous: Workspace?, next: Workspace?) {
    warmup?.cancel()
    layoutSubtreeIfNeeded()
    placePreviews()
    // The previews the swipe can bring on screen (every neighbour, and a landed one standing in) read what they show now
    // and observe while it runs (their draw-only rows wait off screen without observing), laid out before the
    // first frame moves.
    for (id, preview) in previews where offsets[id] != 0 || cover?.id == id {
      preview.rowsLive = true
      preview.layoutSubtreeIfNeeded()
    }
    // A neighbour not built yet (a swipe right after a switch) is built once the fingers head its way, once (never per
    // packet), so a swipe the other way never pays for it.
    pending = [-1: previous, 1: next].compactMapValues { workspace in
      workspace.flatMap { previews[$0.id] == nil ? $0 : nil }
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // The moving column stays inside the sidebar's column.
    layer?.masksToBounds = true
    CATransaction.commit()
    initialLayouts = SidebarCellCounters.layouts
    motionUpdates = 0
    maxFrameGap = 0
    maxTrackingFrameGap = 0
    handingOff = false
    lastFrame = 0
    let link = displayLink(target: TwinSwipeDisplayLink(self), selector: #selector(TwinSwipeDisplayLink.tick(_:)))
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  /// Neighbours this swipe still lacks, by side.
  private var pending: [Int: Workspace] = [:]

  func move(to x: CGFloat) {
    if x != 0, let workspace = pending.removeValue(forKey: x > 0 ? -1 : 1) { build(workspace, at: x > 0 ? -1 : 1) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let t = CATransform3DMakeTranslation(x, 0, 0)
    strip.layer?.transform = t
    live.layer?.transform = t
    CATransaction.commit()
    motionUpdates += 1
    ShellPerfCounters.touch()
  }

  /// The synthetic progress test samples continuous movement separately from its deliberate stationary hold.
  func beginMotionSample() {
    maxMovingFrameGap = 0
    motionSampleLastFrame = 0
    samplingMotion = true
  }

  func endMotionSample() { samplingMotion = false }

  fileprivate func frameTick(_ link: CADisplayLink) {
    if samplingMotion {
      if motionSampleLastFrame > 0 { maxMovingFrameGap = max(maxMovingFrameGap, link.timestamp - motionSampleLastFrame) }
      motionSampleLastFrame = link.timestamp
    }
    if lastFrame > 0 {
      let gap = link.timestamp - lastFrame
      maxFrameGap = max(maxFrameGap, gap)
      if !handingOff { maxTrackingFrameGap = max(maxTrackingFrameGap, gap) }
    }
    lastFrame = link.timestamp
  }

  /// Landed: the neighbour's preview stays where the fingers left it, filling the column, while the real column (now one
  /// column off to the side, clipped away, still drawing) switches to that workspace out of sight.
  func land(previous: Bool) {
    handingOff = true
    move(to: (previous ? 1 : -1) * (bounds.width + 8))
  }

  /// The landed workspace's preview (in the column now, as the swipe left it) stays over the real column, in place.
  func coverLive(with workspace: Workspace) {
    guard let preview = previews[workspace.id] ?? build(workspace, at: 0) else { return }
    cover = (workspace.id, preview)
    // On screen in the column's place: its rows observe until it's taken away.
    preview.rowsLive = true
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.isHidden = false
    live.isHidden = true
    CATransaction.commit()
  }

  /// The real column shows again (one transaction); the stand-in waits as a neighbour if it's one now (parked out of sight
  /// if it's the current one's), or goes.
  func uncover(_ id: UUID) {
    guard let cover, cover.id == id else { return }
    self.cover = nil
    // Off screen again, unless a swipe under way shows it (its end takes it off then).
    if displayLink == nil { cover.host.rowsLive = false }
    let k = neighbours.first(where: { $0.value.id == id })?.key
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    live.isHidden = false
    if let k {
      offsets[id] = k
      place(cover.host, at: k)
      cover.host.isHidden = k == 0
    } else {
      Slot.remove(cover.host)
      previews[id] = nil
      offsets[id] = nil
    }
    CATransaction.commit()
  }

  func prepareLive() {
    live.layoutSubtreeIfNeeded()
    live.displayIfNeeded()
  }

  func end() {
    displayLink?.invalidate()
    displayLink = nil
    tableLayoutsDuringMotion = SidebarCellCounters.layouts - initialLayouts
    live.layoutSubtreeIfNeeded()
    live.displayIfNeeded()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // One transaction: the real column back in place as the preview leaves.
    live.layer?.transform = CATransform3DIdentity
    strip.layer?.transform = CATransform3DIdentity
    layer?.masksToBounds = false
    live.isHidden = cover != nil
    CATransaction.commit()
    handingOff = false
    pending = [:]
    placePreviews()
    // Off screen again: their rows keep what they drew and stop observing, but a landed one standing in.
    for (id, preview) in previews where cover?.id != id { preview.rowsLive = false }
    // The missing one (the far one ahead) is built once things are quiet: not during the hand-over, and a quick next swipe
    // finds its neighbours already waiting.
    if offsets.contains(where: { previews[$0.key] == nil }) { scheduleWarmup(after: 0.25) }
  }

  /// A preview `k` columns from the current one (the swipe's pitch, `WorkspaceSwipeState.pitch`, is the column's width + 8).
  private func place(_ preview: TwinWorkspaceColumnPreview, at k: Int) {
    guard let slot = preview.superview as? Slot else { return }
    slot.frame = strip.bounds
    preview.frame = slot.bounds
    slot.offset = CGFloat(k) * (bounds.width + 8)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    if swipe?.isActive == true, bounds.contains(convert(point, from: superview)) { return self }
    let hit = super.hitTest(point)
    // The waiting neighbours never take the pointer.
    if let hit, hit === viewport || hit.isDescendant(of: viewport) { return nil }
    return hit
  }

  final class Flipped: NSView {
    override var isFlipped: Bool { true }
  }

  /// The real column's host (WorkspaceSwipe.swift's `LiveColumnHost`): its layout passes are timed (`SwitchCost`), so the swipe chain's perf run reports the column's part for the twin too. Its rows are in the
  /// accessibility tree whenever an assistive app first asks (today's carousel reads `accessibilityEnabled` so its
  /// host's copied environment fills in): AppKit asks each view for its elements at that request, nothing is copied, so
  /// the twin needs no read. Only the previews stay out (`TwinWorkspaceColumnPreview`), and the column while a landed
  /// preview stands in for it (hidden, as today's).
  final class LiveColumn: NSView {
    override var isFlipped: Bool { true }
    override func layout() {
      let t0 = CACurrentMediaTime()
      super.layout()
      SwitchCost.add("layout.column", ms: (CACurrentMediaTime() - t0) * 1000)
    }
  }

  /// Clips the neighbours away and never takes the pointer.
  final class Viewport: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// Where a preview waits: framed over the column, and moved `offset` points aside by its layer's `sublayerTransform`
  /// alone. AppKit draws only views it counts as visible, from their frames: a preview framed beside the column (outside
  /// its ancestors' bounds) and brought in by the strip's transform was never drawn, so its labels (the workspace's name,
  /// Clear, New Page, the pages' titles) were blank while its icons (layer contents) showed (measured 19 Nov).
  /// Framed in the column, AppKit draws it, text and all, and keeps it drawn as it changes; Core
  /// Animation shows it aside, cut by the viewport. A view's own `transform` AppKit resets (to place its layer), its
  /// `sublayerTransform` it leaves.
  final class Slot: NSView {
    var offset: CGFloat = 0 { didSet { apply() } }

    init(_ preview: TwinWorkspaceColumnPreview) {
      super.init(frame: .zero)
      wantsLayer = true
      clipsToBounds = false
      setAccessibilityElement(false)
      addSubview(preview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityChildren() -> [Any]? { [] }

    /// Again after AppKit placed the layer (a new frame, a new window), in case it set its transforms back.
    override func layout() {
      super.layout()
      apply()
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      apply()
    }

    private func apply() {
      let moved = CATransform3DMakeTranslation(offset, 0, 0)
      guard let layer, !CATransform3DEqualToTransform(layer.sublayerTransform, moved) else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.sublayerTransform = moved
      CATransaction.commit()
    }

    /// The preview goes, and its slot with it.
    static func remove(_ preview: TwinWorkspaceColumnPreview) {
      let slot = preview.superview as? Slot
      preview.removeFromSuperview()
      slot?.removeFromSuperview()
    }
  }
}

@MainActor
private final class TwinSwipeDisplayLink: NSObject {
  weak var view: TwinWorkspaceSwipeView?
  init(_ view: TwinWorkspaceSwipeView) { self.view = view }
  @objc func tick(_ link: CADisplayLink) { view?.frameTick(link) }
}

/// A workspace's column as the sidebar would show it, read-only (WorkspaceSwipe.swift's `WorkspaceColumnPreview`,
/// `WorkspaceTitlePreview`, `WorkspaceActionsPreview` and `PreviewRow`): its applets, its title, the actions row at rest, and
/// the page rows that fit, drawn with the list's own row views (`RowContent`) in the list's row heights. Never interactive:
/// no clicks, hovers, cursors or tooltips (it waits beside the column, over the page); never built past its size.
@MainActor
final class TwinWorkspaceColumnPreview: NSView {
  private let app: AppState
  weak var workspace: Workspace?
  /// Another size shows another number of pages: the rows are built again just after the layout that set it, not inside it
  /// (building reads the workspace and makes the rows' observations).
  var size: CGSize { didSet { if size != oldValue { refreshSoon() } } }
  private var refreshQueued = false
  private var applets: PreviewApplets?
  private let title = TitlePreview()
  private let actions = ActionsPreview()
  private var rows: [NSView] = []
  private var observation: TwinObservation?

  /// On screen (a swipe under way, or standing in for the column): its draw-only page rows observe their pages; off screen
  /// they keep what they drew (`TwinTabRow.setPreviewLive`). Rows built while it's on screen observe at once.
  var rowsLive = false {
    didSet {
      guard rowsLive != oldValue else { return }
      for row in pageRows { row.setPreviewLive(rowsLive) }
    }
  }

  /// Its page rows (plain, or in a folder's card).
  private var pageRows: [TwinTabRow] { rows.compactMap { Self.pageRow($0) } }

  private static func pageRow(_ view: NSView) -> TwinTabRow? { (view as? TwinTabRow) ?? (view as? TwinCardedTabRow)?.row }

  init(app: AppState, workspace: Workspace, size: CGSize) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("swipePreview.init", launchTally) }
    self.app = app
    self.workspace = workspace
    self.size = size
    super.init(frame: CGRect(origin: .zero, size: size))
    wantsLayer = true
    layer?.masksToBounds = true
    identifier = NSUserInterfaceItemIdentifier(E2EViewFrames.previewIdentifier)
    setAccessibilityElement(false)
    addSubview(title)
    addSubview(actions)
    refresh()
    observation = TwinObservation(value: { [weak self] in
      guard let self, let ws = self.workspace else { return Shown() }
      return Shown(self.app, ws)
    }, changed: { [weak self] _ in self?.refresh() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func resetCursorRects() {}
  override var acceptsFirstResponder: Bool { false }
  override func isAccessibilityElement() -> Bool { false }
  /// `.accessibilityHidden(true)`: nothing of it (the live rows' elements and ids) in the tree.
  override func accessibilityChildren() -> [Any]? { [] }

  /// Test only: no rebuild queued and its observation not waiting to fire.
  var settledForTesting: Bool { !refreshQueued && observation?.pendingForTesting != true }

  private func refreshSoon() {
    guard !refreshQueued else { return }
    refreshQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.refreshQueued else { return }
      self.refresh()
    }
  }

  /// What the preview's parts show, read in its observation (the rows are built from it again when it changes).
  private struct Shown: Equatable {
    var title = TitlePreview.Info()
    var actions = ActionsPreview.Info()
    var tabs: [UUID] = []
    var showsApplets = false
    var applets: [UUID] = []
    var editsApplets = false
    var lockedSection = false
    var titleToList: CGFloat = 0

    init() {}

    @MainActor init(_ app: AppState, _ ws: Workspace) {
      title = TitlePreview.Info(app, ws)
      actions = ActionsPreview.Info(app, ws)
      tabs = ws.tabs.map(\.id)
      showsApplets = app.actions.showsApplets(in: ws)
      applets = app.library.applets(for: ws).map(\.id)
      editsApplets = app.actions.editsApplets(in: ws)
      // Classic sidebar: the fixed line, or the list's own line and `titleToList` (what that reads).
      // Never the line over the Agents hub's list (`WorkspaceColumnPreview`'s `classicSidebar`).
      lockedSection = app.preferences.lockedSectionEnabled || ws.isAgents
      if lockedSection { titleToList = TwinSidebar.titleToList(of: ws) }
    }
  }

  private var shown = Shown()

  /// The rows again (its pages changed, or its height).
  func refresh() {
    refreshQueued = false
    guard let workspace else { return }
    shown = Shown(app, workspace)
    if shown.showsApplets {
      let view = applets ?? {
        let view = PreviewApplets(app: app)
        addSubview(view, positioned: .below, relativeTo: title)
        applets = view
        return view
      }()
      view.show(app.library.applets(for: workspace), edits: shown.editsApplets)
    } else {
      applets?.removeFromSuperview()
      applets = nil
    }
    title.show(shown.title)
    actions.show(shown.actions)
    for row in rows { row.removeFromSuperview() }
    rows = []
    let built = SidebarRowsBuilder.rows(for: workspace, drag: nil)
      .prefix(max(1, Int(size.height / Metrics.tabRowPitch) + 1))
    actions.isHidden = shown.lockedSection
    for (index, row) in built.enumerated() {
      // The line drawn only (`WorkspaceActionsPreview`); "Drop here to lock" as the list's; other drop areas clear
      // (`PreviewRow`: `Color.clear` at the row's pitch).
      let view: NSView
      if case .actions = row.kind {
        view = ActionsPreviewRow(info: shown.actions, atTop: index == 0)
      } else if case .lockDropArea(taken: false) = row.kind {
        // "Drop here to lock" as the list draws it (`PreviewRow`). The rows read here have no drag and no hover reveal, so
        // since main 472ce392a it isn't among them at rest (it shows only on hover or during a drag).
        view = TwinLockDropArea(app: app, preview: true)
      } else {
        view = Self.content(for: row, atTop: index == 0, app: app)?.view(reusing: nil) ?? NSView()
        // Its New Page button reads this workspace's sections, not the shown one's (`CreatePageButtonView.workspace`).
        (view as? TwinCreatePageRow)?.workspace = workspace
        // A page row draws as it will once its workspace is current (`\.sidebarPreview`): no applet over it, its side
        // page shown if it has one, nothing hovered.
        (view as? TwinTabRow)?.isPreview = true
      }
      view.setAccessibilityElement(false)
      addSubview(view)
      if rowsLive { Self.pageRow(view)?.setPreviewLive(true) }
      rows.append(view)
    }
    rowsBuilt = Array(built)
    needsLayout = true
  }

  private var rowsBuilt: [SidebarRow] = []

  /// `TabListController.makeRowContent`; nil for the line (`ActionsPreviewRow`, drawn only) and a drop area (clear).
  static func content(for row: SidebarRow, atTop: Bool, app: AppState) -> RowContent? {
    switch row.kind {
    case .actions, .lockDropArea, .emptyDropArea, .folderDropArea: return nil
    case .sideLockLine: return RowContent(app: app, kind: .sideLockLine)
    case .tab(let tab, let section):
      // The window's inputs as the list's page rows read them (`TwinRowInputs`: the palette, the preferences, the drag),
      // not the palette and the preferences on each row: a palette write (Magic's New Page, ⌘T) woke every row of
      // the five previews, each tracking them itself. The same values from the same sources; a preview row reads none of
      // its pane parts (`isPreview`). Nil with `DEW_ROW_INPUTS_EACH=1`: it reads the window's, as before.
      var content = RowContent(app: app, kind: .page(tab, section, isSubTab: tab.isSubTab, card: row.card))
      content.inputs = TwinRowInputs.of(app)
      // Draw-only: no pointer, tooltips, hover areas, or observations while off screen. `DEW_PREVIEW_ROWS_FULL=1`:
      // full rows, as before.
      content.drawOnly = !TwinTabRow.previewRowsFull
      return content
    case .header(let section): return RowContent(app: app, kind: .sectionLabel(section, atTop: atTop))
    case .createPage(let section): return RowContent(app: app, kind: .createPage(section))
    case .folder(let folder): return RowContent(app: app, kind: .folder(folder, card: row.card))
    case .divider(let divider, let folder): return RowContent(app: app, kind: .divider(divider, folder, card: row.card))
    case .newChat: return RowContent(app: app, kind: .newChat)
    case let .hubHeader(section, count): return RowContent(app: app, kind: .hubHeader(section, count: count))
    }
  }

  /// `PreviewRow`'s heights: the list's.
  static func height(_ row: SidebarRow, atTop: Bool) -> CGFloat {
    let card = (row.card?.paddingTop ?? 0) + (row.card?.paddingBottom ?? 0)
    switch row.kind {
    case .header: return TabListRowMetrics.dividerHeight(atTop: atTop)
    case .actions: return TabListRowMetrics.actionsRowHeight(atTop: atTop)
    case .sideLockLine: return TabListRowMetrics.sideLockLineHeight
    case .lockDropArea(taken: false): return TabListRowMetrics.lockDropAreaHeight(width: 0)
    case .lockDropArea: return Metrics.tabRowPitch
    case .tab, .folder: return Metrics.tabRowPitch + card
    case .createPage, .emptyDropArea, .folderDropArea: return Metrics.tabRowPitch
    case .divider: return FolderMetrics.dividerRowHeight + card
    case .newChat: return Metrics.tabRowPitch
    case .hubHeader: return TabListRowMetrics.dividerHeight(atTop: false)
    }
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("swipePreview.layout", launchTally) }
    super.layout()
    guard workspace != nil else { return }
    let width = bounds.width
    var y: CGFloat = 0
    // The applets, 16 pt above the title (the row on: no tile to centre on).
    if let applets {
      let h = applets.height(width: width)
      applets.frame = CGRect(x: 0, y: y, width: width, height: h)
      y += h + 16
    }
    title.frame = CGRect(x: 0, y: y, width: width, height: Metrics.tabPillHeight)
    y += Metrics.tabPillHeight
    // With Classic sidebar on, as the column has it: 2 pt to the fixed line, in its row's height at the top (22 + 6);
    // otherwise the list draws its own line and the title keeps `titleToList` from the list.
    if shown.lockedSection {
      y += shown.titleToList
    } else {
      y += TwinSidebar.titleToActions
      actions.frame = CGRect(x: 0, y: y, width: width, height: TabListRowMetrics.actionsHeight)
      y += TabListRowMetrics.actionsRowHeight(atTop: true)
    }
    // The rows at the column's width (the list's insets put them there).
    for (index, (view, row)) in zip(rows, rowsBuilt).enumerated() {
      let h = Self.height(row, atTop: index == 0)
      view.frame = CGRect(x: 0, y: y, width: width, height: h)
      y += h
    }
    // Read-only: no hover areas (they would answer the pointer while it waits beside the column). A draw-only page row has
    // none to take: the walk passes it by, and covers the other rows (folders, dividers, New Page) only.
    // `DEW_PREVIEW_ROWS_FULL=1`: every row walked, as before.
    Self.stripTracking(self)
  }

  private static func stripTracking(_ view: NSView) {
    if let row = view as? TwinTabRow, !row.ownsTrackingAreas { return }
    for area in view.trackingAreas where area.owner !== nil { view.removeTrackingArea(area) }
    for sub in view.subviews { stripTracking(sub) }
  }

  // MARK: Pieces

  /// The applets as `TwinApplets` draws them at rest, drawn only (`AppletsSectionView` under `sidebarPreview`): no drop
  /// frame, test frames, tooltips, hover or drag. Each tile its favicon (18 pt, r3.8) on a light chip in the applets'
  /// emboss; a free place's dashed "+"; no applet yet, the dashed "Add pinned pages +" box.
  final class PreviewApplets: NSView {
    private let app: AppState
    /// The workspace's applets and whether its set takes more, handed in by the preview (from its observation).
    private var applets: [BrowserTab] = []
    private var edits = false
    private var shownOnce = false
    private var tiles: [(chip: CALayer, emboss: TwinEmboss, favicon: TwinFavicon)] = []
    private let dashes = TwinStillShapeLayer()
    private let plus = TwinStillLayer()
    private let addTitle = TwinLabel(labelWithString: "Add pinned pages")
    private let addHint = TwinLabel(labelWithString: "")

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      wantsLayer = true
      dashes.fillColor = nil
      dashes.lineWidth = 1
      dashes.lineDashPattern = [3, 3]
      for l in [dashes, plus] as [CALayer] { l.actions = ["path": NSNull(), "contents": NSNull(), "bounds": NSNull(), "position": NSNull()] }
      layer?.addSublayer(dashes)
      layer?.addSublayer(plus)
      addTitle.font = .systemFont(ofSize: 13)
      addHint.font = .systemFont(ofSize: 11)
      addSubview(addTitle)
      addSubview(addHint)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ applets: [BrowserTab], edits: Bool) {
      self.applets = applets
      self.edits = edits
      shownOnce = true
      // A tile per applet, each favicon on its page (here, not in layout: a favicon's observation starts as it's given one).
      while tiles.count > applets.count {
        let gone = tiles.removeLast()
        gone.chip.removeFromSuperlayer(); gone.emboss.shadow.removeFromSuperlayer(); gone.emboss.light.removeFromSuperlayer()
        gone.favicon.removeFromSuperview()
      }
      while tiles.count < applets.count {
        let chip = TwinStillLayer()
        chip.actions = ["backgroundColor": NSNull(), "cornerRadius": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
        let emboss = TwinEmboss()
        layer?.addSublayer(emboss.shadow)
        layer?.addSublayer(chip)
        layer?.addSublayer(emboss.light)
        let favicon = TwinFavicon(app: app)
        favicon.size = 18
        favicon.cornerRadius = 3.8
        addSubview(favicon)
        tiles.append((chip, emboss, favicon))
      }
      for (tab, tile) in zip(applets, tiles) where tile.favicon.tab !== tab { tile.favicon.tab = tab }
      needsLayout = true
    }

    /// `TwinApplets.height(width:)`.
    func height(width: CGFloat) -> CGFloat {
      guard shownOnce else { return 0 }
      let applets = self.applets
      if applets.isEmpty { return AppletGrid.tileHeight }
      let places = AppletGrid.places(applets: applets.count, fitsFour: AppletGrid.fitsFourInARow(width: width))
      return AppletGrid.height(places: places, width: width)
    }

    override func layout() {
      super.layout()
      guard shownOnce else { return }
      // Drawn only: nothing in it ever fades on its own.
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      defer { CATransaction.commit() }
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      let dark = ColorMath.isDark(appearance)
      let applets = self.applets
      let ink = NSColor.labelColor
      if applets.isEmpty {
        // No applet yet: the dashed box, "Add pinned pages +" over "or drag a page here to pin it" (11 pt), primary at 38 %.
        let box = CGRect(x: 0, y: 0, width: bounds.width, height: AppletGrid.tileHeight)
        dashes.isHidden = false
        plus.isHidden = false
        dashes.frame = bounds
        dashes.path = TwinShapes.continuous(box.insetBy(dx: 0.5, dy: 0.5), radius: Metrics.tabRowCornerRadius - 0.5)
        dashes.strokeColor = ink.opacity(0.2).cgColor(in: appearance)
        let color = ink.opacity(0.38)
        addTitle.textColor = color
        addHint.textColor = color
        let plusImage = TwinSymbols.image("plus", pointSize: 12, color: color, appearance: appearance, scale: scale)
        let ps = plusImage?.size ?? .zero
        TwinSymbols.clear(plus); plus.contents = plusImage?.image
        plus.contentsScale = plusImage?.scale ?? scale
        let fs = addTitle.intrinsicContentSize
        let addWidth = fs.width - 4 + 6 + ps.width
        var hint: String?
        for candidate in ["or drag a page here to pin it", "or drag a page here"] {
          addHint.stringValue = candidate
          if addHint.intrinsicContentSize.width - 4 <= box.width, addWidth <= box.width { hint = candidate; break }
        }
        let showsAdd = addWidth <= box.width
        addTitle.isHidden = !showsAdd
        addHint.isHidden = hint == nil
        let hs = addHint.intrinsicContentSize
        let block = (showsAdd ? fs.height : ps.height) + (hint != nil ? 1 + hs.height : 0)
        var y = (box.height - block) / 2
        if showsAdd {
          let x = (box.width - addWidth) / 2
          addTitle.frame = CGRect(x: x - 2, y: y, width: fs.width, height: fs.height)
          plus.bounds = CGRect(origin: .zero, size: ps)
          plus.position = CGPoint(x: x + fs.width - 4 + 6 + ps.width / 2, y: y + fs.height / 2)
          y += fs.height + 1
        } else {
          plus.bounds = CGRect(origin: .zero, size: ps)
          plus.position = CGPoint(x: box.midX, y: box.midY)
        }
        if hint != nil { addHint.frame = CGRect(x: (box.width - hs.width) / 2, y: y, width: hs.width, height: hs.height) }
        return
      }
      addTitle.isHidden = true
      addHint.isHidden = true
      let width = bounds.width
      let places = AppletGrid.places(applets: applets.count, fitsFour: AppletGrid.fitsFourInARow(width: width))
      let shownColumns = AppletGrid.shownColumns(width: width)
      let frames = AppletGrid.frames(places: places, width: width, shownColumns: shownColumns)
      let radius = Metrics.tabRowCornerRadius
      for (index, (_, tile)) in zip(applets, tiles).enumerated() {
        let shown = index < frames.count && AppletGrid.isShown(place: index, places: places, shownColumns: shownColumns)
        tile.chip.isHidden = !shown
        tile.favicon.isHidden = !shown
        tile.emboss.update(rect: shown ? frames[index] : .zero, cornerRadius: radius, dark: dark, isOn: shown)
        guard shown else { continue }
        let frame = frames[index]
        TwinShapes.fill(tile.chip, frame, radius: radius)
        tile.chip.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.06 : 0.42).cgColor
        tile.favicon.frame = CGRect(x: frame.midX - 9, y: frame.midY - 9, width: 18, height: 18)
      }
      // A free place: the dashed "+" (13 pt, primary at 28 %), when this set can take more.
      let showPlus = places > applets.count && edits
        && AppletGrid.isShown(place: applets.count, places: places, shownColumns: shownColumns) && applets.count < frames.count
      dashes.isHidden = !showPlus
      plus.isHidden = !showPlus
      if showPlus {
        let slot = frames[applets.count]
        dashes.frame = bounds
        dashes.path = TwinShapes.continuous(slot.insetBy(dx: 0.5, dy: 0.5), radius: radius - 0.5)
        dashes.strokeColor = ink.opacity(0.2).cgColor(in: appearance)
        if let image = TwinSymbols.image("plus", pointSize: 13, color: ink.opacity(0.28), appearance: appearance, scale: scale) {
          image.apply(to: plus)
          plus.bounds = CGRect(origin: .zero, size: image.size)
          plus.position = CGPoint(x: slot.midX, y: slot.midY)
        }
      }
    }
  }

  /// The title as `TwinWorkspaceRowTitle` draws it at rest (the icon in the favicon column, then the name), without its
  /// controls.
  final class TitlePreview: NSView {
    /// What it draws, handed in by the preview (from its observation): `layout()` reads only this.
    struct Info: Equatable {
      var icon: WorkspaceIcon?
      var loaded: NSImage?
      var specialGlyph: SpecialWorkspaceGlyph?
      var specialGlyphInk = NSColor.clear
      var specialGrayedOut = false
      var title = ""
      var isPrivate = false
      var incognitoIcon = false
      init() {}
      @MainActor init(_ app: AppState, _ ws: Workspace) {
        icon = ws.workspaceIcon
        loaded = TwinWorkspaceIcon.loadedImage(ws.workspaceIcon)
        specialGlyph = SpecialWorkspaceGlyph.glyph(for: ws)
        specialGlyphInk = SpecialWorkspaceGlyph.ink(for: ws, accent: app.palette.accent)
        specialGrayedOut = ws.isGrayedOut && !ws.agentsNeedYou
        title = ws.displayTitle
        isPrivate = ws.isPrivate
        incognitoIcon = ws.icon == Workspace.incognitoIcon
      }
    }
    private var info = Info()
    func show(_ info: Info) {
      guard info != self.info else { return }
      self.info = info
      needsLayout = true
    }
    private let icon = TwinStillLayer()
    private var specialSpringGlyph: TwinSpringGlyph?
    private let hat = TwinStillLayer()
    private let name = TwinLabel(labelWithString: "")

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      for l in [icon, hat] {
        l.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(l)
      }
      name.lineBreakMode = .byTruncatingTail
      name.maximumNumberOfLines = 1
      addSubview(name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
      super.layout()
      let ws = info
      guard let workspaceIcon = ws.icon else { return }
      let appearance = effectiveAppearance
      let dark = ColorMath.isDark(appearance)
      let scale = window?.backingScaleFactor ?? 2
      let box = Metrics.workspaceTitleIconSize
      let column = CGRect(x: Metrics.tabPadding, y: 0, width: Metrics.leftIconWidth, height: bounds.height)
      if let specialGlyph = ws.specialGlyph {
        TwinSymbols.clear(icon)
        icon.contents = nil
        let spring: TwinSpringGlyph
        if let specialSpringGlyph {
          spring = specialSpringGlyph
        } else {
          spring = TwinSpringGlyph()
          icon.addSublayer(spring.layer)
          specialSpringGlyph = spring
        }
        spring.layer.isHidden = false
        let side = box + 4
        icon.frame = CGRect(x: column.midX - side / 2, y: (bounds.height - side) / 2, width: side, height: side)
        spring.show(specialGlyph, open: false, frame: icon.bounds, color: ws.specialGlyphInk, appearance: appearance,
                    scale: scale, host: self)
        spring.layer.opacity = ws.specialGrayedOut
          ? Float(TwinWorkspaceIcon.grayedOpacity(emphasized: true, light: !dark)) : 1
      } else {
        if let specialSpringGlyph {
          specialSpringGlyph.stop()
          specialSpringGlyph.layer.isHidden = true
        }
        if let drawn = TwinWorkspaceIcon.draw(workspaceIcon, loaded: ws.loaded, color: nil, fontSize: 14, weight: .regular, box: box, imageCornerRadius: 4,
                                              maxGlyphWidth: box + 6, appearance: appearance, scale: scale) {
          let w = max(box, drawn.frame.width)
          drawn.apply(to: icon)
          icon.contentsScale = scale
          var place = drawn.frame.offsetBy(dx: column.midX - w / 2 + (w - box) / 2, dy: (bounds.height - box) / 2)
          // A symbol: its own frame centred in the column (`SidebarIconView(ignoreSizeForIcons:)`).
          if let x = drawn.ownWidthMinX(centredOn: column.midX) { place.origin.x = x }
          icon.frame = place
        }
      }
      var x = column.maxX + TwinWorkspaceRowTitle.nameGap
      hat.isHidden = !(ws.isPrivate && !ws.incognitoIcon)
      // The custom symbol at its 14 pt symbol size, as SwiftUI sizes it by its font (`TwinWorkspaceRowTitle`'s hat).
      if !hat.isHidden, let image = TwinSymbols.image(DewSymbol.incognito.rawValue, pointSize: 14, color: NSColor.labelColor.opacity(0.8),
                                                      appearance: appearance, scale: scale) {
        image.apply(to: hat)
        hat.frame = CGRect(x: x, y: (bounds.height - image.size.height) / 2, width: image.size.width, height: image.size.height)
        x += image.size.width - 3 + TwinWorkspaceRowTitle.nameGap
      }
      // The name's room less the HStack's 8 pt gap before its Spacer, cut as SwiftUI cuts (`TwinWorkspaceRowTitle`'s name,
      // measured).
      let room = max(0, bounds.width - Metrics.tabPadding - x - TwinWorkspaceRowTitle.nameGap)
      name.attributedStringValue = TwinTailCut.cut(ws.title, attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
        .kern: 0.1,
        .foregroundColor: NSColor.labelColor.opacity(0.9),
        .paragraphStyle: TwinWorkspaceRowTitle.clipping,
      ], width: room)
      let s = name.intrinsicContentSize
      name.frame = CGRect(x: x - 2, y: (bounds.height - ceil(s.height)) / 2, width: room + 4, height: ceil(s.height))
    }
  }

  /// The workspace's actions row at rest (`WorkspaceActionsRow`: the hairline, Tidy's broom, Clear), drawn only.
  /// The list's line as a preview row (`PreviewRow`'s `.actions`): the line drawn only, in its row's height, the room
  /// above it when it isn't the first row.
  final class ActionsPreviewRow: NSView {
    private let line = ActionsPreview()
    private let atTop: Bool

    init(info: ActionsPreview.Info, atTop: Bool) {
      self.atTop = atTop
      super.init(frame: .zero)
      line.show(info)
      addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
      super.layout()
      line.frame = CGRect(x: 0, y: atTop ? 0 : TabListRowMetrics.actionsRoomBelow, width: bounds.width, height: TabListRowMetrics.actionsHeight)
    }
  }

  final class ActionsPreview: NSView {
    /// What it draws, handed in by the preview (from its observation): `layout()` reads only this.
    struct Info: Equatable {
      var showsTidy = false
      var canTidy = false
      var canClear = false
      init() {}
      @MainActor init(_ app: AppState, _ workspace: Workspace) {
        // Quick's broom is Organize; Shared with me has none.
        let tidy = AppExtras.sidebar?.tidy(workspace, app: app)
        showsTidy = tidy != nil
        canTidy = tidy?.canTidy ?? false
        canClear = workspace.tabs.contains(where: LockedSection.isClearTarget)
      }
    }
    private var info = Info()
    private var hasInfo = false
    func show(_ info: Info) {
      guard !hasInfo || info != self.info else { return }
      self.info = info
      hasInfo = true
      needsLayout = true
    }
    private let hairline = TwinStillLayer()
    private let broom = TwinStillLayer()
    /// The broom's picture from the build-time table, under `broom` (which carries the ink's alpha): `TwinBroomRaster`.
    private let broomRaster = TwinStillLayer()
    private let clear = TwinLabel(labelWithString: "Clear")

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      for l in [hairline, broom] {
        l.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "opacity": NSNull(),
                     "backgroundColor": NSNull()]
        layer?.addSublayer(l)
      }
      clear.font = .systemFont(ofSize: 12, weight: .medium)
      addSubview(clear)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
      super.layout()
      guard hasInfo else { return }
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      let showsTidy = info.showsTidy
      let canTidy = info.canTidy
      let canClear = info.canClear
      let ink = NSColor.labelColor.opacity(0.65)
      // From the right: Clear (12 pt medium, 7 pt each side), 4 pt, the broom in a 26 pt box; the hairline before them.
      let right = bounds.width - (Metrics.tabContentInset - 10)
      clear.textColor = ink
      let cs = clear.intrinsicContentSize
      let clearBox = CGRect(x: right - (cs.width - 4) - 14, y: 0, width: (cs.width - 4) + 14, height: bounds.height)
      clear.frame = CGRect(x: clearBox.minX + 7 - 2, y: (bounds.height - cs.height) / 2, width: cs.width, height: cs.height)
      clear.alphaValue = canClear ? 1 : 0.45
      var left = clearBox.minX
      broom.isHidden = !showsTidy
      if showsTidy {
        let box = CGRect(x: clearBox.minX - 4 - 26, y: 0, width: 26, height: bounds.height)
        broom.frame = CGRect(x: box.midX - 7.5, y: box.midY - 7.5, width: 15, height: 15)
        // SwiftUI's own raster of the SVG, from the build-time table, the 45 % on the picture's own layer.
        if TwinBroomRaster.apply(DewSymbol.tidyBroom.rawValue, points: 15, scale: scale, ink: ink, appearance: appearance,
                                 opacity: canTidy ? 1 : 0.45, to: broom, inner: broomRaster) {
        } else if let image = DewImage.nsImage(named: DewSymbol.tidyBroom.rawValue),
                  let tinted = TwinWorkspaceRowTile.tint(image, ink, pointSize: 15, appearance: appearance, scale: scale) {
          TwinBroomRaster.leave(broom, inner: broomRaster)
          broom.contents = tinted.image
          broom.contentsScale = scale
          broom.opacity = canTidy ? 1 : 0.45
        }
        left = box.minX
      }
      // `TidyWaveLine`'s resting hairline: primary at 14 %, 0.5 pt, 7 pt in from the row's start, 8 pt before the buttons.
      // Its edges on whole window pixels as SwiftUI frames a `Rectangle`: at 1x the half point rounds to
      // nothing and today's preview shows no line (the twin's drew a faint line over two pixel rows), at 2x one pixel.
      let start = Metrics.tabContentInset - 7 + 7
      hairline.backgroundColor = NSColor.labelColor.opacity(0.14).cgColor(in: appearance)
      let line = CGRect(x: start, y: (bounds.height - 0.5) / 2, width: max(0, left - 8 - start), height: 0.5)
      if let edges = TwinPixel.swiftUIEdges(line, in: self) {
        hairline.isHidden = false
        hairline.frame = edges
      } else {
        hairline.isHidden = true
      }
    }
  }
}
