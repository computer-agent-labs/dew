import AppKit
import DewCore
import QuartzCore

/// The workspace row on screen (Sidebar/WorkspaceRow/WorkspaceRowView.swift's `WorkspaceRowView`, in AppKit throughout):
/// an AppKit view laid over the sidebar under the title, its tiles (`TwinWorkspaceRowTile`) in a native container (regular
/// workspaces scroll past three rows; Dew's built-in workspaces sit in the pinned carved well below, `TwinWorkspaceRowSpecialFooter`),
/// placed by `WorkspaceGridPlan` (one line, or balanced rows, 12 pt in from every side, 18 pt apart); everything that
/// moves moved by Core Animation. Nothing is laid out again while it moves: the container sits at its final frame under a
/// mask.
///
/// Opening (`WorkspaceDripGeometry`): the row is one liquid shape that pours out of the title icon's lifted circle on a
/// thick neck, drips, then stretches left and right into the row; one CA shape layer is the whole material while it moves
/// (its fill and the page rows' emboss shadow, from the one path, every frame from a display link); at rest the row's
/// background is the page rows' own emboss (`TwinEmboss`) on the row's colour (the frame's glass on a glass frame).
/// Closing is the same drip backwards, 1.4 × quicker. Reduce Motion: fades only. Animations off: no motion.
///
/// The controller (`WorkspaceRowController`) is today's; this view answers it under today's name (`WorkspaceRowView`).
@MainActor
final class TwinWorkspaceRowView: NSView {
  weak var controller: WorkspaceRowController?
  private weak var app: AppState?
  /// The row's material while it moves: its fill and its emboss shadow, from the one path. Over the frame's picture its
  /// fill is the underlay's `tint` (one edge with the picture), and this layer keeps the shadow.
  private let material = TwinStillShapeLayer()
  /// The material's own view (layer-hosting), so it lies where its view does among the row's subviews (today's
  /// `materialHost`, d0cbe63d3). A layer added by hand to the row's layer went under every subview's (AppKit orders
  /// those first): under the frame underlay, whose bare picture then covered the tint for the whole pour (a bright blue
  /// block mid-pour).
  private let materialHost = RowLayerHost()
  /// The tiles' mask: the same path, set only once they show.
  private let maskLayer = TwinStillShapeLayer()
  /// The row at rest: the page rows' emboss on the row's colour (8 pt bleed for its shadow), shown only when still.
  private let restBackground = RestBackground()
  /// Under the material and the still background: the frame's own picture, cut to the row's shape as it moves and at
  /// rest (`MaxGlassFrameUnderlay`, today's `WorkspaceRowView.frameUnderlay`). The row lies over the page rows, and our
  /// clear glass over them let their titles read through; the frame's picture under it hides them and reads as the
  /// frame, one sheet of glass. Where the window has no picture (live glass), the moving material is the frame colour,
  /// opaque, and the still background live glass.
  private let frameUnderlay = MaxGlassFrameUnderlay()
  /// The material's emboss shadow, outside its shape only (as `TwinEmboss` clips the still background's): drawn by the
  /// material itself it lay under the translucent fill too, darkening the moving row against the still one (
  /// dark: (20,30,45) mid-pour against (22,38,61) at rest). Today's `materialShadow` (a2869d514, 97c44388d).
  private let materialShadow = TwinStillShapeLayer()
  private let materialShadowMask = TwinStillShapeLayer()
  /// The underlay's layer (nil without our glass): with Reduce Motion it fades with the tint, so neither shows the bare
  /// picture before the other (opening) or after it (closing) (93cf92cf3).
  private var underlayLayer: CALayer? {
    return frameUnderlay.layer
  }
  /// The tiles (masked to the row's shape).
  private let shelf = Flipped()
  /// The tiles (faded in after the material).
  private let content = Flipped()
  private let scroll = TwinWorkspaceRowScrollView()
  private var regularHost: TwinWorkspaceRowStrip?
  /// Pinned built-in footer below `scroll` (column-locked carved well for Junk drawer, Agent hub, External links).
  private var footerHost: TwinWorkspaceRowSpecialFooter?
  private var colors = Colors()
  private var edgeScrollTimer: Timer?
  private var edgeScrollStep: CGFloat = 0
  private var colorObservation: TwinObservation?
  /// The workspaces the plan places (the regular ones in the row's order, a dragged tile at its place), plus built-in
  /// ids, kept from their observation: `layout()` reads no app state.
  private struct PlanIDs: Equatable {
    var regular: [UUID] = []
    var special: [UUID] = []
    init() {}
    @MainActor init(_ app: AppState) {
      regular = WorkspaceRowSlots.regular(app).map(\.id)
      special = WorkspaceRowSlots.special(app).map(\.id)
    }
  }
  private var planIDs = PlanIDs()
  private var planObservation: TwinObservation?
  /// Whether Tips can point at the row (open, taking the pointer).
  private var hintObservation: TwinObservation?
  /// The visible slots last handed to the controller (written only when they change).
  private var shownVisibleSlots: Range<Int>?

  struct Colors: Equatable {
    var surface: NSColor = .windowBackgroundColor
    var highlight: NSColor = .white
    var dark = false
    /// On a glass frame: how much of `surface` fills the frame's glass (`Palette.frameGlassFillOpacity`); nil on a solid one.
    var glassOpacity: Double?

    /// `WorkspaceRowPlacement`'s colours: the sidebar's (the frame colour).
    @MainActor static func current(_ app: AppState, dark: Bool) -> Colors {
      Colors(surface: app.palette.background, highlight: .white, dark: dark,
             glassOpacity: app.palette.glassFrame ? app.palette.frameGlassFillOpacity(dark: dark) : nil)
    }
  }

  /// A page row's corners.
  static let cornerRadius: CGFloat = Metrics.tabRowCornerRadius
  /// The rest background's room for the emboss shadow (`EmbossedEdges.shadowReach`). With our glass too: the row's only
  /// shadow is the page rows' own, down and right.
  private static let bleed: CGFloat = 8

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = false
    clipsToBounds = false
    restBackground.wantsLayer = true
    restBackground.layer?.opacity = 0
    restBackground.isHidden = true
    addSubview(frameUnderlay)
    frameUnderlay.onShowingChange = { [weak self] _ in self?.applyColors() }
    // Over the underlay, under the still background, as the hand-added layer was over a plain sidebar (the still
    // background's light then comes in over the moving one).
    addSubview(materialHost)
    addSubview(restBackground)
    setMaterialOpacity(0)
    material.actions = ["path": NSNull(), "shadowPath": NSNull(), "opacity": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    materialHost.layer?.addSublayer(material)
    // A sublayer: it takes the material's opacity and its mask (the drop's circle) as the material's own shadow did. No
    // fill: the shadow is drawn from its shadowPath alone.
    materialShadow.fillColor = nil
    materialShadow.mask = materialShadowMask
    material.addSublayer(materialShadow)
    maskLayer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]
    shelf.wantsLayer = true
    shelf.layer?.mask = maskLayer
    shelf.layer?.opacity = 0
    maskLayer.fillColor = NSColor.black.cgColor
    addSubview(shelf)
    content.wantsLayer = true
    content.layer?.opacity = 0
    shelf.addSubview(content)
    scroll.drawsBackground = false
    scroll.wantsLayer = true
    scroll.hasHorizontalScroller = false
    scroll.hasVerticalScroller = false
    scroll.horizontalScrollElasticity = .none
    scroll.verticalScrollElasticity = .none
    scroll.contentView.postsBoundsChangedNotifications = true
    content.addSubview(scroll)
    shelf.isHidden = true
    NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled), name: NSView.boundsDidChangeNotification,
                                           object: scroll.contentView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  // MARK: Content

  /// `WorkspaceRowHost.makeNSView`: the tiles, and the row's colours, which follow the sidebar's.
  func install(app: AppState, controller: WorkspaceRowController) {
    // The controller takes this view (`controller.view = row`) where the sidebar places it: under today's name, once the
    // twin's `WorkspaceRowView` is this type.
    self.controller = controller
    self.app = app
    guard regularHost == nil else { return }
    let regular = TwinWorkspaceRowStrip(app: app, controller: controller)
    scroll.documentView = regular
    regularHost = regular
    let footer = TwinWorkspaceRowSpecialFooter(app: app, controller: controller)
    footer.isHidden = true
    content.addSubview(footer)
    footerHost = footer
    planIDs = PlanIDs(app)
    planObservation = TwinObservation(value: { [weak self] in self?.app.map { PlanIDs($0) } ?? PlanIDs() }, changed: { [weak self] _ in
      guard let self, let app = self.app else { return }
      self.planIDs = PlanIDs(app)
      self.needsLayout = true
    })
    colorObservation = TwinObservation(read: { [weak self] in
      guard let app = self?.app else { return }
      _ = app.palette.background
      _ = app.palette.glassFrame
      _ = app.palette.resolvedColorScheme
    }, changed: { [weak self] _ in self?.syncColors() })
    syncColors()
    // Tips point at the open row (WorkspaceRowPlacement's `.hintAnchor(.workspaceRow, when: controller.isInteractive)`).
    hintObservation = TwinObservation(value: { [weak self] in self?.controller?.isInteractive ?? false }, changed: { [weak self] _ in
      guard let self else { return }
      HintAnchors.tag(self, .workspaceRow, when: self.controller?.isInteractive ?? false)
    })
    HintAnchors.tag(self, .workspaceRow, when: controller.isInteractive)
    needsLayout = true
  }

  /// `WorkspaceRowHost.dismantleNSView`: the row leaves the sidebar (the setting went off).
  func uninstall() {
    if let controller, controller.view === self {
      controller.resetAll()
      controller.view = nil
    }
    colorObservation?.cancel()
    planObservation?.cancel()
    regularHost?.stop()
    footerHost?.stop()
  }

  private func syncColors() {
    guard let app else { return }
    setColors(.current(app, dark: ColorMath.isDark(effectiveAppearance)))
  }

  func setColors(_ new: Colors) {
    guard new != colors else { return }
    colors = new
    applyColors()
  }

  private func applyColors() {
    let appearance = effectiveAppearance
    // The sidebar's own look: its colour, and on a glass frame the frame's glass (`WorkspaceRowRestBackground`). The moving
    // shape can't be glass: it's the colour at the glass's fill, which over the sidebar reads the same.
    let solid = colors.surface.cgColor(in: appearance)
    // Over the frame's picture, the glass's fill (the frame's look); without it, the frame colour, opaque: never the page
    // rows through it. Over our flat colour (Reduce Transparency, unsupported glass) no picture lies under it, and its
    // resting glass is the fill over the flat grey: the moving shape is that same colour, opaque, so opening and closing
    // keep the colour (main's d37e276d6).
    // Over the picture the fill is drawn by the underlay inside the same cut (`MaxGlassFrameUnderlay.tint`, main's
    // 439617073): one edge for both, no light rim round the moving shape in dark.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if frameUnderlay.isShowing {
      material.fillColor = nil
      frameUnderlay.tint.backgroundColor = colors.glassOpacity.flatMap { solid.copy(alpha: CGFloat($0)) } ?? solid
    } else if MaxGlass.drawsFlat, let alpha = colors.glassOpacity {
      material.fillColor = Self.over(solid, alpha: alpha, on: MaxGlass.flatColour(dark: colors.dark)) ?? solid
      frameUnderlay.tint.backgroundColor = nil
    } else {
      material.fillColor = solid
      frameUnderlay.tint.backgroundColor = nil
    }
    CATransaction.commit()
    // `EmbossedEdges`'s shadow, exactly: black 11.5 % (45 % dark), 1.5 pt blur, 0.75 pt right and 1.25 pt down.
    let shadowed: CALayer = materialShadow
    shadowed.shadowColor = NSColor.black.cgColor
    shadowed.shadowOpacity = colors.dark ? 0.45 : 0.115
    shadowed.shadowRadius = 1.5
    shadowed.shadowOffset = TwinShadow.offset(down: 1.25, dx: 0.75, for: shadowed)
    // Offset by its path instead (`setShadowPath`), in the shape's own y-down coordinates: on this sublayer the offset
    // went up (a test Mac: mid-pour the band above the shape was darker, the one below not).
    materialShadow.shadowOffset = .zero
    // Its glass clear only where the frame's picture lies under it (the same question the underlay asks); in a see-through
    // window, or with the picture view hidden, our live glass: never the page rows through clear glass.
    restBackground.show(fill: colors.surface, glassOpacity: colors.glassOpacity, dark: colors.dark,
                        overFramePicture: MaxGlassFrameUnderlay.canShow(in: window))
  }

  /// `top` at `alpha` over `base`, opaque, in sRGB (the resting glass's fill over the flat grey): today's
  /// `WorkspaceRowView.over`, word for word.
  static func over(_ top: CGColor, alpha: Double, on base: CGColor) -> CGColor? {
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let t = top.converted(to: srgb, intent: .defaultIntent, options: nil)?.components,
          let b = base.converted(to: srgb, intent: .defaultIntent, options: nil)?.components, t.count >= 3, b.count >= 3
    else { return nil }
    let a = CGFloat(min(1, max(0, alpha)))
    return CGColor(srgbRed: t[0] * a + b[0] * (1 - a), green: t[1] * a + b[1] * (1 - a), blue: t[2] * a + b[2] * (1 - a), alpha: 1)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    syncColors()
    applyColors()
  }

  /// The tiles' places changed (a workspace added or gone, their order while a tile is dragged, the panel's width): the
  /// panel is laid out again and the drop frames follow at once, by id.
  func planChanged() {
    needsLayout = true
    refreshDropGeometry()
  }

  private var refreshQueued = false

  /// The old frames go at once (a drop never lands on a tile that moved); the new ones once laid out, one pass per turn.
  private func refreshDropGeometry() {
    guard controller?.isInteractive == true else { return }
    controller?.clearDropFrames()
    guard !refreshQueued else { return }
    refreshQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.refreshQueued = false
      guard self.controller?.isInteractive == true else { return }
      self.layoutSubtreeIfNeeded()
      self.registerDropFrames()
    }
  }

  // MARK: Layout (the plan's slots)

  /// Where the tiles go for the panel's width now (`WorkspaceGridPlan`).
  private var plan: WorkspaceGridPlan {
    // `WorkspaceRowSlots.plan(app, width:)`, from the ids its observation kept.
    WorkspaceGridPlan(planIDs.regular, across: WorkspaceGridPlan.across(width: bounds.width))
  }

  // The row moved (its applets above grew, the swipe docked): its tiles keep their frames, so their glyphs snap again.
  override var frame: NSRect {
    didSet { if frame.origin != oldValue.origin { resnapTiles() } }
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { resnapTiles() }
  }

  override func layout() {
    super.layout()
    defer { resnapTiles() }
    if controller?.pendingOpenWaiting == true { DispatchQueue.main.async { [weak self] in self?.controller?.startPendingOpen() } }
    let b = bounds
    let plan = plan
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shelf.frame = b
    content.frame = b
    // All the user workspaces' rows, the plan's rows of them in view; pinned built-in footer sits directly below `scroll`.
    let width = max(1, b.width)
    let footerH: CGFloat = planIDs.special.isEmpty ? 0 : WorkspaceRowSlots.specialFooterHeight
    let scrollH = max(0, min(b.height - footerH, plan.height))
    scroll.frame = CGRect(x: 0, y: 0, width: width, height: scrollH)
    regularHost?.frame = CGRect(x: 0, y: 0, width: width, height: max(plan.contentHeight, scroll.frame.height))
    regularHost?.rowWidth = b.width
    footerHost?.frame = CGRect(x: 0, y: scrollH, width: width, height: footerH)
    footerHost?.isHidden = footerH <= 0
    footerHost?.rowWidth = b.width
    materialHost.frame = b
    material.frame = b
    materialShadow.frame = material.bounds
    materialShadowMask.frame = materialShadow.bounds
    maskLayer.frame = b
    frameUnderlay.frame = b
    restBackground.frame = b.insetBy(dx: -Self.bleed, dy: -Self.bleed)
    // Open (not mid-drip): the row's shape follows its size.
    if controller?.state.phase == .open, drip == nil { setShape(restingPath, mask: true) }
    CATransaction.commit()
    clampScroll()
    updateVisibleSlots()
  }

  func layoutMovedWhileOpen() {
    controller?.tilesMoved()
    needsLayout = true
    refreshDropGeometry()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // An open that waited for the view to be in a window.
    DispatchQueue.main.async { [weak self] in self?.controller?.startPendingOpen() }
  }

  // MARK: Scrolling (past three rows, up and down)

  /// Every tile's glyph back onto the window's pixels (the row moved or scrolled under tiles that kept their frames).
  private func resnapTiles() {
    for tile in regularHost?.subviews ?? [] { (tile as? TwinWorkspaceRowTileBase)?.resnap() }
    footerHost?.resnapTiles()
  }

  @objc private func clipScrolled() {
    // The tiles' icons back onto the window's pixels: a scroll moves them without moving their frames.
    resnapTiles()
    controller?.tilesMoved()
    updateVisibleSlots()
    if controller?.isInteractive == true { registerDropFrames() }
  }

  private var maxScroll: CGFloat { max(0, (regularHost?.frame.height ?? 0) - scroll.contentView.bounds.height) }

  private func scroll(to y: CGFloat) {
    let clip = scroll.contentView
    let target = min(max(0, y), maxScroll)
    guard target != clip.bounds.minY else { return }
    clip.scroll(to: NSPoint(x: 0, y: target))
    scroll.reflectScrolledClipView(clip)
  }

  /// Fewer rows than it was scrolled to (a workspace closed, the panel wider).
  private func clampScroll() {
    if scroll.contentView.bounds.minY > maxScroll { scroll(to: maxScroll) }
  }

  /// The workspaces fade out where more rows are, above or below: a mask on the tiles, not a gradient in the row's colour
  /// (the row is glass on a glass frame, and its light runs on unbroken).
  private let fadeMask = TwinStillGradientLayer()

  private func updateEdgeFades() {
    let clip = scroll.contentView.bounds
    let above = clip.minY > 0.5
    let below = clip.minY < maxScroll - 0.5
    let opaque = NSColor.black.cgColor, clear = NSColor.clear.cgColor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if above || below {
      let height = Double(max(1, scroll.bounds.height))
      // The layer's own y runs down when AppKit flipped it.
      let down = scroll.layer?.isGeometryFlipped ?? true
      let top = min(0.5, 12 / height), bottom = min(0.5, 16 / height)
      fadeMask.frame = scroll.bounds
      fadeMask.startPoint = CGPoint(x: 0.5, y: down ? 0 : 1)
      fadeMask.endPoint = CGPoint(x: 0.5, y: down ? 1 : 0)
      fadeMask.colors = [above ? clear : opaque, opaque, opaque, below ? clear : opaque]
      fadeMask.locations = [0, NSNumber(value: top), NSNumber(value: 1 - bottom), 1]
      scroll.layer?.mask = fadeMask
    } else {
      scroll.layer?.mask = nil
    }
    CATransaction.commit()
  }

  /// The tiles whose rows are wholly in view (their numbers show; a cut one's would be cut too).
  private func updateVisibleSlots() {
    updateEdgeFades()
    let plan = plan
    let clip = scroll.contentView.bounds
    let across = max(1, plan.columns)
    // A row's cell under an edge's fade (12 pt above, 16 pt below, `updateEdgeFades`) doesn't count.
    let above: CGFloat = clip.minY > 0.5 ? 12 : 0, below: CGFloat = clip.minY < maxScroll - 0.5 ? 16 : 0
    let pitch = WorkspaceGridPlan.rowPitch, edge = WorkspaceGridPlan.edge
    let first = max(0, Int(((clip.minY + above - edge) / pitch).rounded(.up)))
    let last = Int(((clip.maxY - below - edge - WorkspaceGridPlan.cell) / pitch).rounded(.down))
    let range = first * across..<max(first, last + 1) * across
    // Compared with what it last wrote, not read back from the controller (app state, in a layout pass).
    if shownVisibleSlots != range {
      shownVisibleSlots = range
      controller?.fullyVisibleSlots = range
    }
  }

  /// The current workspace's row wholly in view, without animating (on opening, and when it changes with the row out).
  func revealCurrent() {
    guard let current = controller?.app.currentWorkspace else { return }
    reveal(current)
  }

  /// `workspace`'s tile wholly in view and clear of the edges' fades, a peek of the row before or after it showing
  /// (the row's own edge at the first and last rows), without animating.
  func reveal(_ workspace: Workspace) {
    layoutSubtreeIfNeeded()
    let plan = plan
    guard let cell = plan.cells.first(where: { $0.id == workspace.id }) else { return }
    let clip = scroll.contentView.bounds
    let slot = plan.slot(cell, width: bounds.width)
    let top = cell.row > 0 ? slot.minY - WorkspaceGridPlan.peek : 0
    let bottom = cell.row < plan.allRows - 1 ? slot.maxY + WorkspaceGridPlan.peek : plan.contentHeight
    if top < clip.minY {
      scroll(to: top)
    } else if bottom > clip.maxY {
      scroll(to: bottom - clip.height)
    }
  }

  /// A page or a tile dragged near the top or the bottom of the scrolling part: it scrolls under it (up to 180 pt/s).
  func autoscroll(atWindowTopLeft point: CGPoint) {
    guard let window, let windowContent = window.contentView else { return }
    // In the clip view's own coordinates (the tiles': y runs down), measured from what's in view.
    let clip = scroll.contentView
    let local = clip.convert(NSPoint(x: point.x, y: windowContent.bounds.height - point.y), from: nil)
    let fromTop = local.y - clip.bounds.minY, fromBottom = clip.bounds.maxY - local.y
    let zone: CGFloat = 12
    var step: CGFloat = 0
    if maxScroll > 0, local.x >= clip.bounds.minX, local.x <= clip.bounds.maxX {
      if fromTop < zone, fromTop > -zone { step = -3 * (1 - max(0, fromTop) / zone) }
      if fromBottom < zone, fromBottom > -zone { step = 3 * (1 - max(0, fromBottom) / zone) }
    }
    edgeScrollStep = step
    if step == 0 {
      edgeScrollTimer?.invalidate(); edgeScrollTimer = nil
    } else if edgeScrollTimer == nil {
      let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.edgeScrollTick() }
      }
      RunLoop.main.add(timer, forMode: .common)
      edgeScrollTimer = timer
    }
  }

  func stopAutoscroll() {
    edgeScrollTimer?.invalidate()
    edgeScrollTimer = nil
  }

  private func edgeScrollTick() {
    let before = scroll.contentView.bounds.minY
    scroll(to: before + edgeScrollStep)
    guard scroll.contentView.bounds.minY != before else { return }
    controller?.app.dragController.retrackAfterListMoved()
  }

  // MARK: Drop frames (window, top-left)

  /// The tiles' frames for drags (`SidebarDropFrames`): from the plan's slots, only once the row is open.
  func registerDropFrames() {
    guard controller?.isInteractive == true, let app = controller?.app, let window, let contentView = window.contentView,
          let regularHost else { return }
    let height = contentView.bounds.height
    func toWindow(_ r: CGRect, from view: NSView) -> CGRect {
      let w = view.convert(r, to: nil)
      return CGRect(x: w.minX, y: height - w.maxY, width: w.width, height: w.height)
    }
    let plan = plan
    var frames = app.sidebar.dropFrames
    frames.workspaces = [:]
    frames.scrollingWorkspaceIDs = []
    // Register user workspaces (scrolling) and built-in workspaces in the pinned footer (always in view).
    for placed in plan.cells {
      frames.workspaces[placed.id] = toWindow(cell(plan.slot(placed, width: bounds.width)), from: regularHost)
      frames.scrollingWorkspaceIDs.insert(placed.id)
    }
    if let footerHost, !footerHost.isHidden {
      for (id, rect) in WorkspaceRowSlots.footerCellFrames(app, width: bounds.width) {
        frames.workspaces[id] = toWindow(rect, from: footerHost)
      }
    }
    frames.workspaceListViewport = toWindow(scroll.contentView.bounds, from: scroll.contentView)
    app.sidebar.dropFrames = frames
    // A drag held still over the row is tracked again against the new frames, once per change.
    let snapshot = "\(frames.workspaces.sorted { $0.key.uuidString < $1.key.uuidString }.map { "\($0.key)\($0.value)" })\(String(describing: frames.workspaceListViewport))"
    if snapshot != lastFramesSnapshot {
      lastFramesSnapshot = snapshot
      if app.sidebar.isDragging { app.dragController.retrackAfterListMoved() }
    }
  }

  private var lastFramesSnapshot = ""

  /// A slot's 28 pt cell.
  private func cell(_ slot: CGRect) -> CGRect {
    CGRect(x: slot.midX - WorkspaceRowSlots.cell / 2, y: slot.minY + WorkspaceRowSlots.insetY, width: WorkspaceRowSlots.cell, height: WorkspaceRowSlots.cell)
  }

  /// The tile whose cell is at `point` (the row's coordinates) as the row is on screen now: a scrolling one only where
  /// it's in view (`WorkspaceRowController.hoveredTile`).
  func tile(at point: CGPoint) -> UUID? {
    guard bounds.contains(point) else { return nil }
    if let app, let footerHost, !footerHost.isHidden, footerHost.frame.contains(point) {
      let local = CGPoint(x: point.x - footerHost.frame.minX, y: point.y - footerHost.frame.minY)
      return WorkspaceRowSlots.footerCellFrames(app, width: bounds.width).first { $0.1.contains(local) }?.0
    }
    let plan = plan
    guard scroll.frame.contains(point) else { return nil }
    let local = CGPoint(x: point.x - scroll.frame.minX, y: point.y - scroll.frame.minY + scroll.contentView.bounds.minY)
    return plan.cells.first { cell(plan.slot($0, width: bounds.width)).contains(local) }?.id
  }

  // MARK: Hit testing

  /// Only the row itself: never the shadow or the drop, and nothing while it's hidden. Opening or closing it's a shield: a
  /// click on a tile that isn't there yet does nothing.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let controller, controller.state.isVisible else { return nil }
    let local = convert(point, from: superview)
    guard bounds.contains(local) else { return nil }
    guard controller.state.isInteractive else { return self }
    return super.hitTest(point) ?? self
  }

  /// Nothing reaches the pages under the row (the controller sends the row's gestures to `scrollRow` anyway).
  // Pointer action: none — scrolls over the row stay off the page
  override func scrollWheel(with event: NSEvent) {}

  /// A scroll gesture that began over the row, wherever the pointer is now: its workspaces' rows move up and down.
  func scrollRow(with event: NSEvent) {
    scroll.scrollWheel(with: event)
  }

  /// The page list's slide after a swipe ends at once (a click or a drag comes).
  func finishListSlide() {
    controller?.app.dragController.tabList?.finishSlide()
  }

  // MARK: Animations

  private var reduceMotion: Bool { reduceMotionForTests || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// E2E: Reduce Motion's fades without the Mac's setting.
  var reduceMotionForTests = false
  /// E2E: what's on screen now (presentation) of the underlay's and the still tint's opacity; nil without our glass.
  var fadeOpacitiesForTests: (underlay: Float, tint: Float)? {
    guard let u = underlayLayer, let t = restBackground.layer else { return nil }
    return ((u.presentation() ?? u).opacity, (t.presentation() ?? t).opacity)
  }
  private var animated: Bool { AnimationPolicy.app.enabled }
  /// The drip being drawn (`WorkspaceDripGeometry`), forward (opening) or backward (closing), frame by frame.
  private struct Drip {
    var geometry: WorkspaceDripGeometry
    /// When the timeline's t was `t0`.
    var start: CFTimeInterval
    var t0: Double
    var reverse: Bool
    var completion: () -> Void
    /// Its timeline's speeds, taken when it starts (`timelineSpeeds`).
    var speeds = TwinWorkspaceRowView.timelineSpeeds
  }
  private var drip: Drip?
  /// E2E: where the drop is coming from or going back into now (row coordinates), while the drip runs.
  var dripSourceForTests: CGPoint? { drip?.geometry.source }
  private var displayLink: CADisplayLink?
  /// UI scenarios: the drip's clock runs this much slower (the clip captures).
  var dripTimeScale: Double = 1
  /// E2E (`glass legibility:`): the drip held at this time (s), so a capture sees the moving shape over the rows.
  var dripHeldAt: Double?
  /// Closing runs the opening backwards (an exact inverse), a little quicker, as a dismissal is: as designed, 0.73 s open,
  /// 0.52 s closed.
  nonisolated private static let closingSpeed = 1.4
  /// The lengths (replacing the app's 25 % here; today's `WorkspaceRowView.openLength`): the whole
  /// opening settles in 400 ms and the whole closing in 300 ms. The drip's one timeline (0.73 s) plays forward at
  /// 0.73 / 0.4 = 1.825× and backward at 0.73 / 0.3 = 2.433×, so every part keeps its curve and its place in the timeline.
  /// With Reduce Motion or "Allow Animations" off (or `Motion.factor` 1 in tests) it plays as designed
  /// (`Motion.effectiveFactor`). `dripTimeScale` (scenarios) stays a separate slow-down on top.
  nonisolated static let openLength: Double = 0.4, closeLength: Double = 0.3
  /// The timeline's speeds now: (opening, closing), in timeline seconds per second.
  nonisolated static var timelineSpeeds: (open: Double, close: Double) {
    guard Motion.effectiveFactor != 1 else { return (1, closingSpeed) }
    return (WorkspaceDripGeometry.duration / openLength, WorkspaceDripGeometry.duration / closeLength)
  }
  /// The material never covers the title's glyph: a hole the size of the icon's bubble (which is the same colour) where
  /// the drop is born and goes back.
  private let materialMask = TwinStillShapeLayer()

  /// The row at rest.
  private var restingPath: CGPath { WorkspaceDripGeometry.roundedRect(bounds, radius: Self.cornerRadius) }

  private func dripGeometry() -> WorkspaceDripGeometry? {
    guard let source = dripSource() else { return nil }
    return WorkspaceDripGeometry(source: source, sourceRadius: TwinWorkspaceRowTitle.bubble / 2, row: bounds,
                                 rowCornerRadius: Self.cornerRadius)
  }

  /// The lifted circle's centre (the glyph's own), in the row's coordinates, read live from the title's native anchor.
  private func dripSource() -> CGPoint? {
    guard let controller else { return nil }
    let glyph = controller.currentGlyphFrame()
    let origin = controller.rowFrame.origin
    return CGPoint(x: glyph.midX - origin.x, y: glyph.midY - origin.y)
  }

  /// Where the drip's timeline is now (a reversal continues from there).
  private func currentT() -> Double? {
    guard let drip else { return nil }
    if let held = dripHeldAt { return held }
    let elapsed = (CACurrentMediaTime() - drip.start) / max(0.01, dripTimeScale)
    return drip.reverse ? drip.t0 - elapsed * drip.speeds.close : drip.t0 + elapsed * drip.speeds.open
  }

  func animateOpen(generation: UInt64) {
    layoutSubtreeIfNeeded()
    shelf.isHidden = false
    restBackground.isHidden = false   // its glass draws only while the row is out (`hideAll`)
    frameUnderlay.active = true
    applyColors()   // the material's fill: over the picture, or opaque without one
    revealCurrent()
    let done: () -> Void = { [weak self] in self?.controller?.animationFinished(generation: generation) }
    let resumeAt = currentT()
    stopDrip()
    guard animated else {
      showResting()
      done()
      return
    }
    if reduceMotion {
      // Fades only: the row's shape at once.
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      CATransaction.setCompletionBlock(done)
      material.removeAllAnimations()
      setMaterialOpacity(0)
      setShape(restingPath, mask: true)
      restBackground.layer?.opacity = 0
      underlayLayer?.removeAllAnimations()
      underlayLayer?.opacity = 0
      for l in [underlayLayer, restBackground.layer, shelf.layer, content.layer].compactMap({ $0 }) { animate(l, "opacity", to: 1, duration: 0.12) }
      CATransaction.commit()
      return
    }
    guard let geometry = dripGeometry() else { return }
    // A closing drip turned back continues forward from where it is; otherwise from the start.
    startDrip(Drip(geometry: geometry, start: CACurrentMediaTime(), t0: max(0, resumeAt ?? 0), reverse: false, completion: done))
  }

  func animateClose(generation: UInt64) {
    let done: () -> Void = { [weak self] in
      guard let self, let controller = self.controller else { return }
      self.hideAll()
      controller.animationFinished(generation: generation)
    }
    let resumeAt = currentT()
    stopDrip()
    stopAutoscroll()
    guard animated else {
      hideAll()
      done()
      return
    }
    if reduceMotion {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      CATransaction.setCompletionBlock(done)
      for l in [underlayLayer, restBackground.layer, shelf.layer, content.layer, material, frameUnderlay.tint].compactMap({ $0 }) { animate(l, "opacity", to: 0, duration: 0.12) }
      CATransaction.commit()
      return
    }
    guard let geometry = dripGeometry() else { return done() }
    // The opening backwards, from where it is: from where the opening is now (a row still opening closes from there),
    // else from fully open.
    startDrip(Drip(geometry: geometry, start: CACurrentMediaTime(), t0: min(WorkspaceDripGeometry.duration, resumeAt ?? WorkspaceDripGeometry.duration),
                   reverse: true, completion: done))
  }

  private func startDrip(_ d: Drip) {
    // The moving material takes over from the still background (same fill; the background's light goes with it).
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    materialMask.frame = bounds
    materialMask.fillRule = .evenOdd
    setHole(for: d.geometry)
    material.mask = materialMask
    restBackground.layer?.removeAllAnimations()
    material.removeAllAnimations()
    shelf.layer?.removeAllAnimations()
    shelf.layer?.opacity = 1
    underlayLayer?.removeAllAnimations()
    underlayLayer?.opacity = 1
    CATransaction.commit()
    drip = d
    drawDrip()
    guard drip != nil else { return }
    let link = displayLink(target: TwinRowDisplayLinkProxy(self), selector: #selector(TwinRowDisplayLinkProxy.tick(_:)))
    link.add(to: .main, forMode: .common)
    displayLink = link
    // The drip's whole length counts as motion (`ShellPerfCounters.motion` for every CA animation's full length).
    ShellPerfCounters.motion(d.reverse ? d.t0 / d.speeds.close * dripTimeScale : (WorkspaceDripGeometry.duration - d.t0) / d.speeds.open * dripTimeScale)
  }

  /// The material never covers the circle the drop comes from and goes back into.
  private func setHole(for geometry: WorkspaceDripGeometry) {
    let hole = CGMutablePath()
    hole.addRect(bounds.insetBy(dx: -200, dy: -200))
    let rh = geometry.sourceRadius - 0.5
    hole.addEllipse(in: CGRect(x: geometry.source.x - rh, y: geometry.source.y - rh, width: 2 * rh, height: 2 * rh))
    materialMask.path = hole
    frameUnderlay.setHole(CGPath(ellipseIn: CGRect(x: geometry.source.x - rh, y: geometry.source.y - rh, width: 2 * rh, height: 2 * rh),
                                 transform: nil))
  }

  fileprivate func drawDrip() {
    guard var drip, let t = currentT() else { return stopDrip() }
    let ended = drip.reverse ? t <= 0 : t >= WorkspaceDripGeometry.duration
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // The drop follows the icon: a workspace picked with a longer or shorter name moves it as the row closes.
    if let source = dripSource(), hypot(source.x - drip.geometry.source.x, source.y - drip.geometry.source.y) > 0.25 {
      drip.geometry.source = source
      self.drip = drip
      setHole(for: drip.geometry)
    }
    let frame = drip.geometry.frame(at: min(max(t, 0), WorkspaceDripGeometry.duration))
    if ended && !drip.reverse {
      showResting()
    } else if ended {
      material.path = nil
      setShadowPath(nil)
      frameUnderlay.setShape(nil)
    } else {
      // The tiles' mask only once they show (it costs a pass of the tiles every frame), set before they do.
      setShape(frame.path, mask: frame.contentAlpha > 0)
      content.layer?.opacity = Float(frame.contentAlpha)
      // The last moments, with the shape already the row's: the still background (the page rows' emboss and light, opaque,
      // the same colour) is fully there under the moving one, which fades off it, so the light ramps in rather than popping
      // (and out first when closing). Never two half-clear layers: the pages under the row showed through them.
      restBackground.layer?.opacity = frame.lightAlpha > 0 ? 1 : 0
      setMaterialOpacity(Float(1 - frame.lightAlpha))
      // Over the frame's picture nothing can show through, so the still background fades in over the moving one with
      // its light, and the moving one fades under it just so the two together stay the still tint: still at `l` over
      // moving at `(1 − l) / (1 − l·a)` (a = the glass's fill) is the still look alone at every `l`. Stacked, the still
      // glass's fill went over the moving one's: lighter in light by up to 16/255 at 0.70 s (a test Mac; c675b0c66).
      if frameUnderlay.isShowing, let a = colors.glassOpacity, frame.lightAlpha > 0 {
        let l = Float(frame.lightAlpha)
        restBackground.layer?.opacity = l
        let m = (1 - l) / max(0.001, 1 - l * Float(a))
        setMaterialOpacity(m)
        // Its shadow fades as the tint does, not as the material: 1 − l·a, so it shows at m·(1 − l·a) = 1 − l while the
        // still one's comes in at l (7e2cd740e, 0379e1c04).
        materialShadow.opacity = 1 - l * Float(a)
      } else {
        materialShadow.opacity = 1
      }
    }
    CATransaction.commit()
    if ended {
      let completion = drip.completion
      stopDrip()
      completion()
    }
  }

  private func stopDrip() {
    displayLink?.invalidate()
    displayLink = nil
    drip = nil
  }

  /// Still and open: the page rows' emboss under the tiles, the moving material hidden.
  private func showResting() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    setShape(restingPath, mask: true)
    setMaterialOpacity(0)
    underlayLayer?.removeAllAnimations()
    underlayLayer?.opacity = 1
    restBackground.layer?.opacity = 1
    shelf.layer?.opacity = 1
    content.layer?.opacity = 1
    CATransaction.commit()
  }

  /// Still (the view left its window, or detached): no ticking.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil { stopDrip() }
  }

  private func hideAll() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for l in [underlayLayer, restBackground.layer, shelf.layer, content.layer, material, frameUnderlay.tint].compactMap({ $0 }) {
      l.removeAllAnimations()
      l.opacity = 0
    }
    material.path = nil
    setShadowPath(nil)
    frameUnderlay.setShape(nil)
    CATransaction.commit()
    shelf.isHidden = true
    // Off the render tree while the row is in: a closed row's glass (live where the window has no picture) samples
    // nothing, and its underlay follows no picture.
    restBackground.isHidden = true
    frameUnderlay.active = false
  }

  /// Gone at once (the window stopped being active, the setting went off).
  func snapHidden() {
    stopDrip()
    stopAutoscroll()
    hideAll()
  }

  /// A swipe past the row's last (or first) workspace: the tiles lean that way by a few points and come back.
  func nudgeEnd(_ step: Int) {
    guard animated, !reduceMotion, let l = content.layer else { return }
    let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
    a.values = [0, CGFloat(-step) * 4, 0]
    a.keyTimes = [0, 0.35, 1]
    a.duration = Motion.duration(0.28)
    a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
    l.add(a, forKey: "row.nudge")
    ShellPerfCounters.motion(a.duration)
  }

  // MARK: Animation helpers

  /// The row's one shape: its material and its shadow, and (`mask`) the tiles' mask.
  /// The moving material's opacity: its shadow, and its fill wherever that's drawn (over the frame's picture, the
  /// underlay's `tint`).
  private func setMaterialOpacity(_ opacity: Float) {
    material.opacity = opacity
    frameUnderlay.tint.opacity = opacity
  }

  private func setShape(_ path: CGPath, mask: Bool) {
    material.path = path
    setShadowPath(path)
    frameUnderlay.setShape(path)
    if mask { maskLayer.path = path }
  }

  /// The material's shadow follows its shape: on the material itself, or (our glass) on its outside-only layer.
  private func setShadowPath(_ path: CGPath?) {
    var down = CGAffineTransform(translationX: 0.75, y: 1.25)
    materialShadow.shadowPath = path.flatMap { $0.copy(using: &down) }
    // Outside the shape as the material fills it (the drop and its neck overlap on purpose).
    materialShadowMask.path = path.map { WorkspaceDripGeometry.outside(of: $0, in: bounds) }
  }

  /// `layer.keyPath` to `value`, from where it is on screen now (so a reversal never jumps).
  private func animate(_ layer: CALayer, _ keyPath: String, to value: Any, duration: CFTimeInterval) {
    let from = layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
    let a = CABasicAnimation(keyPath: keyPath)
    a.fromValue = from
    a.toValue = value
    a.duration = Motion.duration(duration)
    a.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.setValue(value, forKeyPath: keyPath)
    CATransaction.commit()
    layer.add(a, forKey: "row.\(keyPath)")
    ShellPerfCounters.motion(a.duration)
  }

  // MARK: Pieces

  private final class Flipped: NSView {
    override var isFlipped: Bool { true }
  }

  /// A view that only hosts its layers (AppKit never draws into it or reorders them), flipped like the row, hit-testing
  /// nothing (today's `WorkspaceRowLayerHost`).
  private final class RowLayerHost: NSView {
    override init(frame: NSRect) {
      super.init(frame: frame)
      let root = CALayer()
      root.isGeometryFlipped = true   // top-left, like the row's paths
      root.masksToBounds = false
      layer = root
      wantsLayer = true
      clipsToBounds = false   // the material's shadow
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// `WorkspaceRowRestBackground`: the row's colour (the frame's glass at its fill on a glass frame) with the page rows' own
  /// emboss, `bleed` inside its frame all round for the shadow. Never takes the pointer.
  final class RestBackground: NSView {
    private let fill = TwinStillLayer()
    private let emboss = TwinEmboss()
    private var glass: NSView?
    private let glassFill = TwinGlassFillView()
    private var dark = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      // Today's still background is an NSHostingView, whose layer has group opacity off: while it fades in over the moving
      // shape (the drip's last moments) each piece takes the opacity on its own, straight onto what's under it. Faded as a
      // group, the fill went through an 8-bit offscreen pass and came out a level apart (light 247,245,244 for 245; dark
      // 36,39,44 for 38,45; layer trees of both apps logged at t = 0.72 s).
      layer?.allowsGroupOpacity = false
      fill.actions = ["backgroundColor": NSNull(), "cornerRadius": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(emboss.shadow)
      layer?.addSublayer(fill)
      layer?.addSublayer(emboss.light)
      // The light over the glass too (the glass is a subview, whose layer comes after these).
      emboss.light.zPosition = 10
      glassFill.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `overFramePicture` (max glass): the row lays the frame's picture under itself now (`MaxGlassFrameUnderlay.canShow`).
    func show(fill color: NSColor, glassOpacity: Double?, dark: Bool, overFramePicture: Bool = false) {
      self.dark = dark
      let appearance = effectiveAppearance
      if let glassOpacity, #available(macOS 26, *) {
        let view = (glass as? TwinGlassView) ?? {
          let view = TwinGlassView()
          view.contentView = glassFill
          addSubview(view)
          glass = view
          return view
        }()
        // Clear over the frame's own picture, which the row lays under itself (`frameUnderlay`): one sheet with the frame,
        // and the page rows under the row hidden. Where the frame shows no picture (live glass, a see-through window, the
        // picture view hidden), live: glass on glass. Changes only when the window's backing does, never per frame.
        view.overDesktop = overFramePicture
        view.cornerRadius = TwinWorkspaceRowView.cornerRadius
        // Today's `fill.opacity(glassOpacity)`: the colour at that alpha on one layer, not an opaque colour under a view's
        // alpha (19 Nov: the dark row read (36,38,45) for today's (37,38,45), the two composites rounding apart).
        glassFill.layer?.backgroundColor = color.opacity(glassOpacity).cgColor(in: appearance)
        glassFill.alphaValue = 1
        fill.isHidden = true
      } else {
        glass?.removeFromSuperview()
        glass = nil
        fill.isHidden = false
        fill.backgroundColor = color.cgColor(in: appearance)
      }
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let shape = bounds.insetBy(dx: TwinWorkspaceRowView.bleed, dy: TwinWorkspaceRowView.bleed)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      TwinShapes.fill(fill, shape, radius: TwinWorkspaceRowView.cornerRadius)
      glass?.frame = shape
      glassFill.frame = glass?.bounds ?? .zero
      emboss.update(rect: shape, cornerRadius: TwinWorkspaceRowView.cornerRadius, dark: dark, isOn: true)
      CATransaction.commit()
    }
  }
}

/// The display link's target (it keeps its target alive: this keeps the view weak). The link runs on the main run loop.
@MainActor
private final class TwinRowDisplayLinkProxy: NSObject {
  weak var view: TwinWorkspaceRowView?
  init(_ view: TwinWorkspaceRowView) { self.view = view }
  @objc func tick(_ link: CADisplayLink) { view?.drawDrip() }
}

/// The workspaces' rows: they scroll up and down only (a sideways swipe over the row moves nothing).
final class TwinWorkspaceRowScrollView: NSScrollView {
  // Pointer action: none — the row scrolls up and down only
  override func scrollWheel(with event: NSEvent) {
    guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) || event.phase == [] && event.momentumPhase != [] else { return }
    super.scrollWheel(with: event)
  }
}
