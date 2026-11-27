import AppKit
import DewCore

// The workspace row's tiles (Sidebar/WorkspaceRow/WorkspaceRowContent.swift's `WorkspaceRowStrip`, `WorkspaceRowTile`,
// `WorkspaceRowIcon` and `WorkspaceRowPressStyle`, in AppKit): placed at the plan's slots (`WorkspaceRowSlots`), hovered
// by the row (`WorkspaceRowController.hoveredTile`, not their own tracking), numbered while ⌘ is held on a still, open
// row. Regular workspaces scroll above; Dew's built-in workspaces (Junk drawer, Agent hub, External links when non-empty)
// sit in the pinned column-locked carved well below (`TwinWorkspaceRowSpecialFooter`), while the bottom bar keeps only
// All workspaces and "+".

/// The tiles by id, kept across updates, at the plan's slots.
@MainActor
class TwinWorkspaceRowTileContainer: NSView {
  let app: AppState
  let controller: WorkspaceRowController
  /// The row's width (`controller.rowFrame.width` today): the plan's slots are worked out from it.
  var rowWidth: CGFloat = 0 { didSet { if rowWidth != oldValue { needsLayout = true } } }
  private(set) var tiles: [UUID: TwinWorkspaceRowTile] = [:]
  private var observation: TwinObservation?
  private var lastPlan: WorkspaceGridPlan?
  /// The plan and the row's width it was worked out for, kept by `sync` (from the observation): `layout()` places the
  /// tiles from these only.
  private var shownPlan: (plan: WorkspaceGridPlan, width: CGFloat)?

  init(app: AppState, controller: WorkspaceRowController) {
    self.app = app
    self.controller = controller
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = WorkspaceRowSlots.plan(self.app, width: self.controller.rowFrame.width)
      _ = WorkspaceRowSlots.numbers(self.app)
      _ = self.controller.rowFrame.width
      _ = self.controller.isInteractive
    }, changed: { [weak self] _ in self?.sync() })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func stop() {
    observation?.cancel()
    for tile in tiles.values { tile.stop() }
  }

  /// The cells this container draws.
  func cells(_ plan: WorkspaceGridPlan, width: CGFloat) -> [(id: UUID, slot: CGRect, place: Int?)] { [] }

  /// Whether this container reports plan changes to the controller (the strip does, as today's `onChange(of: plan)`).
  var reportsPlan: Bool { false }

  private func sync() {
    let width = controller.rowFrame.width
    let plan = WorkspaceRowSlots.plan(app, width: width)
    shownPlan = (plan, width)
    let byID = WorkspaceRowSlots.byID(app)
    let numbers = WorkspaceRowSlots.numbers(app)
    var keep = Set<UUID>()
    for cell in cells(plan, width: width) {
      let id = cell.id
      guard let workspace = byID[id] else { continue }
      keep.insert(id)
      let tile = tiles[id] ?? {
        let tile = TwinWorkspaceRowTile(app: app, controller: controller, workspace: workspace)
        addSubview(tile)
        tiles[id] = tile
        return tile
      }()
      tile.place = cell.place
      tile.number = numbers[id]
    }
    for (id, tile) in tiles where !keep.contains(id) {
      tile.stop()
      tile.removeFromSuperview()
      tiles[id] = nil
    }
    // `.accessibilityHidden(!controller.isInteractive)`.
    setAccessibilityElement(false)
    let interactive = controller.isInteractive
    for view in subviews { view.setAccessibilityElement(interactive) }
    needsLayout = true
    if reportsPlan, plan != lastPlan {
      lastPlan = plan
      controller.planChanged()
    }
  }

  override func layout() {
    super.layout()
    guard let shownPlan else { return }
    let plan = shownPlan.plan, width = shownPlan.width
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for cell in cells(plan, width: width) {
      // The tile is its slot (its cell centred in it takes the click, as `tile(at:)` finds it).
      tiles[cell.id]?.frame = cell.slot
    }
    CATransaction.commit()
  }
}

/// The workspaces, in the plan's slots (they scroll past three rows).
@MainActor
final class TwinWorkspaceRowStrip: TwinWorkspaceRowTileContainer {
  override func cells(_ plan: WorkspaceGridPlan, width: CGFloat) -> [(id: UUID, slot: CGRect, place: Int?)] {
    plan.cells.enumerated().map { index, cell in (cell.id, plan.slot(cell, width: width), index) }
  }

  override var reportsPlan: Bool { true }
}

/// Recessed carved glass well in AppKit matching `DewCarvedWell` (same `FolderCardSlice` inner shadow + bottom rim
/// recipe, tuned lighter in Light mode so it reads as a soft inset tray inside Liquid Glass).
@MainActor
final class TwinDewCarvedWell: NSView {
  private let shape = TwinStillShapeLayer()
  private let carve = TwinStillLayer()
  private var carveKey: CarveKey?
  private let light = TwinStillGradientLayer()
  private let lightMask = TwinStillShapeLayer()
  private var frameHighlight = NSColor.clear

  private struct CarveKey: Equatable {
    var size: CGSize
    var dark: Bool
    var scale: CGFloat
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    for l in [shape, carve, light, lightMask] as [CALayer] {
      l.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(),
                   "colors": NSNull(), "hidden": NSNull(), "contents": NSNull()]
    }
    layer?.addSublayer(shape)
    layer?.addSublayer(carve)
    light.mask = lightMask
    lightMask.fillColor = nil
    lightMask.lineWidth = 0.75
    lightMask.strokeColor = NSColor.black.cgColor
    layer?.addSublayer(light)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func update(frameHighlight: NSColor) {
    guard frameHighlight != self.frameHighlight else { return }
    self.frameHighlight = frameHighlight
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let b = bounds
    guard b.width > 0, b.height > 0 else { return }
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let r = WorkspaceRowSlots.specialWellRadius
    let path = TwinCardSlice.path(b, top: r, bottom: r)
    shape.frame = b
    shape.path = path
    shape.fillColor = frameHighlight.opacity(dark ? 0.55 : 0.40).cgColor(in: appearance)
    carve.frame = b
    let scale = window?.backingScaleFactor ?? 2
    let key = CarveKey(size: b.size, dark: dark, scale: scale)
    if key != carveKey {
      carveKey = key
      carve.contents = TwinCardSlice.bakeCarve(size: b.size, scale: scale, outline: path, clip: path,
                                               ink: NSColor.black.withAlphaComponent(dark ? 0.54 : 0.08).cgColor)
      carve.contentsScale = scale
    }
    light.frame = b
    light.colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.withAlphaComponent(dark ? 0.09 : 0.60).cgColor]
    light.startPoint = CGPoint(x: 0.5, y: 0.5)
    light.endPoint = CGPoint(x: 0.5, y: 1)
    lightMask.frame = b
    let inner = b.insetBy(dx: 0.375, dy: 0.375)
    lightMask.path = TwinCardSlice.path(inner, top: max(0, r - 0.375), bottom: max(0, r - 0.375))
  }
}

/// Pinned built-in footer in AppKit (`WorkspaceRowSpecialFooter`) below `scroll` inside `TwinWorkspaceRowView.content`:
/// holds Dew's built-in workspaces (Junk drawer, Agent hub, External links when non-empty) inside a column-locked
/// carved well hugging only the filled columns.
@MainActor
final class TwinWorkspaceRowSpecialFooter: NSView {
  let app: AppState
  let controller: WorkspaceRowController
  var rowWidth: CGFloat = 0 { didSet { if rowWidth != oldValue { needsLayout = true } } }
  private let well = TwinDewCarvedWell()
  private var tiles: [UUID: TwinWorkspaceRowTile] = [:]
  private var observation: TwinObservation?
  private var lastSpecialIDs: [UUID] = []
  private var shownCells: [(UUID, CGRect)] = []
  private var shownWell: CGRect?

  init(app: AppState, controller: WorkspaceRowController) {
    self.app = app
    self.controller = controller
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(well)
    E2EViewFramesTwin.tag(well, "workspaceRow.specialWell")
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      let width = self.controller.rowFrame.width
      _ = WorkspaceRowSlots.special(self.app).map(\.id)
      _ = WorkspaceRowSlots.plan(self.app, width: width)
      _ = WorkspaceRowSlots.numbers(self.app)
      _ = self.controller.isInteractive
      _ = self.app.palette.frameHighlight
    }, changed: { [weak self] _ in self?.sync() })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func stop() {
    observation?.cancel()
    for tile in tiles.values { tile.stop() }
  }

  func resnapTiles() {
    for tile in tiles.values { tile.resnap() }
  }

  private func sync() {
    let width = controller.rowFrame.width
    let specials = WorkspaceRowSlots.special(app)
    let specialIDs = specials.map(\.id)
    let cells = WorkspaceRowSlots.footerCellFrames(app, width: width)
    shownCells = cells
    shownWell = WorkspaceRowSlots.footerWellFrame(app, width: width)
    well.update(frameHighlight: app.palette.frameHighlight)
    let byID = WorkspaceRowSlots.byID(app)
    let numbers = WorkspaceRowSlots.numbers(app)
    let interactive = controller.isInteractive
    var keep = Set<UUID>()
    for (id, _) in cells {
      guard let ws = byID[id] else { continue }
      keep.insert(id)
      let tile = tiles[id] ?? {
        let made = TwinWorkspaceRowTile(app: app, controller: controller, workspace: ws)
        addSubview(made)
        E2EViewFramesTwin.tag(made, "workspaceRow.special.\(id.uuidString)")
        tiles[id] = made
        return made
      }()
      tile.place = nil
      tile.number = numbers[id]
      tile.setAccessibilityElement(interactive)
      if let id = HintAnchorID.specialButton(of: ws) {
        HintAnchors.tag(tile, id, when: interactive)
      }
    }
    for (id, tile) in tiles where !keep.contains(id) {
      HintAnchors.untag(tile)
      tile.stop()
      tile.removeFromSuperview()
      tiles[id] = nil
    }
    setAccessibilityElement(false)
    needsLayout = true
    if specialIDs != lastSpecialIDs {
      lastSpecialIDs = specialIDs
      controller.planChanged()
    }
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let shownWell {
      well.isHidden = false
      well.frame = shownWell
    } else {
      well.isHidden = true
    }
    for (id, rect) in shownCells {
      tiles[id]?.frame = rect
    }
    CATransaction.commit()
  }
}

/// A row tile's press (`WorkspaceRowPressStyle`): like a page row's key, the chip goes flat and sinks half a point, held at
/// least 90 ms so a trackpad tap shows it too, and springs back (0.22 s, 0.82).
@MainActor
final class TwinWorkspaceRowPress {
  private(set) var pressed = false
  private var since = Date.distantPast
  private var release: DispatchWorkItem?
  var changed: (Bool) -> Void = { _ in }

  func down() {
    release?.cancel()
    since = Date()
    set(true)
  }

  func up() {
    let wait = max(0, 0.09 - Date().timeIntervalSince(since))
    let work = DispatchWorkItem { [weak self] in self?.set(false) }
    release = work
    DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
  }

  private func set(_ on: Bool) {
    guard on != pressed else { return }
    pressed = on
    changed(on)
  }

  static var motion: Animation? { AnimationPolicy.app(.spring(response: 0.22, dampingFraction: 0.82)) }
}

/// The cell all row tiles draw in: the chip (the selection's tile colour, the frame's hover chip), the icon, the keyboard
/// focus ring, the number. Subclassed by the workspace tile.
@MainActor
class TwinWorkspaceRowTileBase: NSView {
  let app: AppState
  let controller: WorkspaceRowController
  let chip = TwinStillLayer()
  let ring = TwinStillShapeLayer()
  let press = TwinWorkspaceRowPress()
  var tooltip: TwinToolTip?
  private var mouseDownPoint: CGPoint?
  var observation: TwinObservation?
  /// The chip's shown state, to animate only its changes (easeOut 0.12).
  var shownOn: Bool?
  /// Keyboard focus on this tile (← → on a pinned row), kept from the tile's observation: `layoutRing` reads it.
  var isFocused = false

  init(app: AppState, controller: WorkspaceRowController) {
    self.app = app
    self.controller = controller
    super.init(frame: .zero)
    wantsLayer = true
    chip.actions = ["backgroundColor": NSNull(), "cornerRadius": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(chip)
    ring.actions = ["path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
    ring.fillColor = nil
    ring.lineWidth = 2
    ring.zPosition = 20
    layer?.addSublayer(ring)
    press.changed = { [weak self] pressed in self?.pressChanged(pressed) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func stop() {
    observation?.cancel()
    tooltip?.dismiss()
  }

  /// A rect of `layer` (filling the tile) moved, keeping its size, so its corner sits on the nearest pixel of the window
  /// (of the tile when it has none), as SwiftUI places its text and images. The layer's y runs the other way from the
  /// view's when its geometry isn't flipped like it.
  func onWindowPixels(_ rect: CGRect, in layer: CALayer) -> CGRect {
    guard let window else {
      let scale: CGFloat = 2
      return CGRect(origin: CGPoint(x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale), size: rect.size)
    }
    let mirrored = layer.contentsAreFlipped() != isFlipped
    let corner = CGPoint(x: rect.minX, y: mirrored ? bounds.height - rect.maxY : rect.minY)
    let p = window.convertPointToBacking(convert(corner, to: nil))
    // A half pixel goes right and down the screen, as SwiftUI rounds (the backing's y runs up: down is the lower pixel;
    // 19 Nov: `.rounded()` took it up, every tile's glyph a pixel above today's at 1x).
    let snapped = convert(window.convertPointFromBacking(CGPoint(x: (p.x + 0.5).rounded(.down), y: (p.y - 0.5).rounded(.up))), from: nil)
    return CGRect(origin: CGPoint(x: snapped.x, y: mirrored ? bounds.height - snapped.y - rect.height : snapped.y), size: rect.size)
  }

  /// The tile's glyph back onto the window's pixels, from where layout put it, without drawing it again: after the tile
  /// moves, or the row moves or scrolls under it.
  func resnap() {}

  override var frame: NSRect {
    didSet { if frame.origin != oldValue.origin { resnap() } }
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { resnap() }
  }

  // Another display's scale: its glyphs drawn and placed again for its pixels.
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  /// The 28 pt cell, centred in the slot.
  var cell: CGRect {
    CGRect(x: (bounds.width - WorkspaceRowSlots.cell) / 2, y: (bounds.height - WorkspaceRowSlots.cell) / 2,
           width: WorkspaceRowSlots.cell, height: WorkspaceRowSlots.cell)
  }

  /// The id `WorkspaceRowController` hovers and focuses this tile by (nil: none).
  var tileID: UUID? { nil }

  var isHovered: Bool { tileID != nil && controller.hoveredTile == tileID }

  /// ← → on a pinned row: a ring on the tile Return goes to (accent at 80 %, 2 pt, its cell's corners + 2, 2 pt out).
  func layoutRing(appearance: NSAppearance) {
    let focused = isFocused
    ring.isHidden = !focused
    guard focused else { return }
    ring.frame = bounds
    ring.path = TwinShapes.continuous(cell.insetBy(dx: -1, dy: -1), radius: WorkspaceRowSlots.cellRadius + 1)
    ring.strokeColor = NSColor.controlAccentColor.opacity(0.8).cgColor(in: appearance)
  }

  func pressChanged(_ pressed: Bool) {}

  /// What a click does (when the row takes clicks).
  func activate() {}

  /// VoiceOver's press (today's tile is a Button): what a click does.
  override func accessibilityPerformPress() -> Bool {
    guard controller.isInteractive else { return false }
    activate()
    return true
  }
  /// Whether a drag of 10 pt picks the tile up.
  var draggable: Bool { false }
  func beginDrag() {}

  // Pointer action: workspace-drag
  override func mouseDown(with event: NSEvent) {
    mouseDownPoint = convert(event.locationInWindow, from: nil)
    press.down()
  }

  // Pointer action: workspace-drag
  override func mouseDragged(with event: NSEvent) {
    // `DragGesture(minimumDistance: 10)`: the press ends as the drag starts.
    guard let start = mouseDownPoint else { return }
    let at = convert(event.locationInWindow, from: nil)
    if hypot(at.x - start.x, at.y - start.y) >= 10 {
      mouseDownPoint = nil
      press.up()
      if controller.isInteractive, draggable { beginDrag() }
    }
  }

  // Pointer action: workspace-drag
  override func mouseUp(with event: NSEvent) {
    let wasDown = mouseDownPoint != nil
    mouseDownPoint = nil
    press.up()
    guard wasDown, bounds.contains(convert(event.locationInWindow, from: nil)), controller.isInteractive else { return }
    activate()
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

/// A workspace in the row: the column's tile at the row's size, a click goes to it, a drag moves it (regular ones), its
/// menu, its name as a tooltip below it, and its ⌘ number once the row is open.
@MainActor
final class TwinWorkspaceRowTile: TwinWorkspaceRowTileBase {
  let workspace: Workspace
  /// Its place in the row's order (`nil` for Dew's built-in workspaces pinned in the footer, always in view).
  var place: Int? { didSet { if place != oldValue { needsLayout = true } } }
  var number: Int? { didSet { if number != oldValue { needsLayout = true } } }
  private let icon = TwinStillLayer()
  /// Dew's own workspaces' glyph (`SpecialWorkspaceGlyph`), in place of the icon's picture (made on first use).
  private var springGlyph: TwinSpringGlyph?
  private let corner = TwinStillLayer()
  private let dot = TwinStillLayer()
  private let badge = TwinNumberBadge()
  private let content = TwinStillLayer()
  /// Open in another window: the tile pressed into the glass, over the chip and under the icon.
  private let glass = TwinPressedInGlass()

  init(app: AppState, controller: WorkspaceRowController, workspace: Workspace) {
    self.workspace = workspace
    super.init(app: app, controller: controller)
    content.actions = ["opacity": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(content)
    content.addSublayer(chip)
    content.addSublayer(glass)
    for l in [icon, corner, dot] {
      l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull(), "opacity": NSNull(),
                   "backgroundColor": NSNull()]
      content.addSublayer(l)
    }
    icon.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    dot.cornerRadius = 3
    addSubview(badge)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityIdentifier("workspaceRow.tile.\(workspace.id.uuidString)")
    E2EViewFramesTwin.tag(self, "workspaceRow.tile.\(workspace.id.uuidString)")
    // The tour's Workspaces step rings the tile of the workspace to go back to (WorkspaceRowTile's `.hintAnchor`).
    HintAnchors.tag(self, .homeWorkspaceTile, of: workspace.id)
    let tip = TwinToolTip(on: self, app: app, side: .below) { [weak self] in
      guard let self, self.controller.isSettledIdle else { return [] }
      return [self.tip]
    }
    tip.showWhen = { [weak self] in self.map { $0.isHovered } ?? false }
    tooltip = tip
    show(Shown(self))
    observation = TwinObservation(value: { [weak self] in self.map { Shown($0) } ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.show(Shown(self))
    })
  }

  override var tileID: UUID? { workspace.id }

  /// What the tile shows (WorkspaceRowTile's and WorkspaceRowIcon's inputs), read in its observation: `layout()` reads
  /// only this.
  private struct Shown: Equatable {
    var selected = false
    var dropTarget = false
    var dragPlaceholder = false
    var sidebarDragging = false
    var hovered = false
    var focused = false
    /// Open in another window (and not the current one): pressed into the glass, the icon at 0.92.
    var elsewhere = false
    var icon: WorkspaceIcon?
    var loaded: NSImage?
    /// `Workspace.isGrayedOut` while no agent waits on the person: Quick while it's empty, Agents while idle.
    var grayedOut = false
    /// Dew's own workspaces' glyph (`SpecialWorkspaceGlyph.glyph(for:)`, read here so a switch of `DewQuickGlyph` or
    /// `DewAgentsGlyph` draws again), and its ink (`specialWorkspaceGlyphLook`).
    var glyph: SpecialWorkspaceGlyph?
    var glyphInk = NSColor.clear
    var isPrivate = false
    var incognitoIcon = false
    var showBadge = false
    /// An agent waits on the person (`Workspace.agentsNeedYou`): the ✋ in the tile's corner.
    var agentsNeedYou = false
    /// Agents while a chat works (not grayed out): its glyph in the accent.
    var agentsWorking = false
    /// The bar's colour, the ✋'s ring.
    var background = NSColor.clear
    var title = ""
    var settledIdle = false
    var showNumbers = false
    var fullyVisible: Range<Int> = 0..<0
    var tileColor = NSColor.clear
    var frameHighlight = NSColor.clear
    var accent = NSColor.clear

    init() {}

    @MainActor init(_ tile: TwinWorkspaceRowTile) {
      let app = tile.app, ws = tile.workspace, controller = tile.controller
      selected = ws === app.currentWorkspace
      dropTarget = ws.liveState.isTabDropTarget
      dragPlaceholder = app.sidebar.workspaceDrag?.draggingWorkspace === ws
      sidebarDragging = app.sidebar.isDragging
      hovered = controller.hoveredTile == ws.id
      focused = controller.keyboardFocus == ws.id
      elsewhere = !selected && app.isShownInAnotherWindow(ws)
      let shown: WorkspaceIcon = ws.workspaceIcon
      icon = shown
      loaded = TwinWorkspaceIcon.loadedImage(shown)
      // Today's `grayedOutWorkspaceIcon(workspace.isGrayedOut && !workspace.agentsNeedYou, …)`: Agents waiting on the
      // person is lit, not grayed.
      grayedOut = ws.isGrayedOut && !ws.agentsNeedYou
      glyph = SpecialWorkspaceGlyph.glyph(for: ws)
      glyphInk = SpecialWorkspaceGlyph.ink(for: ws, accent: app.palette.accent)
      isPrivate = ws.isPrivate
      incognitoIcon = ws.icon == Workspace.incognitoIcon
      showBadge = ws.showBadge
      agentsNeedYou = ws.agentsNeedYou
      agentsWorking = ws.isAgents && !ws.isGrayedOut
      title = ws.displayTitle
      settledIdle = controller.isSettledIdle
      showNumbers = app.sidebar.showWorkspaceNumbers
      fullyVisible = controller.fullyVisibleSlots
      let palette = app.palette
      tileColor = palette.neutralSelection?.tile ?? palette.accentComplement.opacity(0.25)
      frameHighlight = palette.frameHighlight
      accent = palette.accent
      background = palette.background
    }
  }

  private var shown = Shown()
  /// The icon as last drawn and what from: drawn again only when one of them changed.
  private var drawnIcon: (key: IconKey, drawn: TwinWorkspaceIcon.Drawn, overflow: CGFloat)?
  private struct IconKey: Equatable {
    var icon: WorkspaceIcon
    var loaded: NSImage?
    var grayed: Bool
    /// Agents while a chat works: the accent (`SidebarIconView(color:)`).
    var color: NSColor?
    var appearance: NSAppearance.Name
    var scale: CGFloat
  }
  private var shownLabel: String?

  private func show(_ new: Shown) {
    shown = new
    isFocused = new.focused
    // Accessibility: its name, what's new about it, and whether it's the current one.
    var parts = [new.title]
    if new.agentsNeedYou { parts.append("an agent needs you") }
    if new.agentsWorking { parts.append("working") }
    if new.showBadge, !new.agentsNeedYou { parts.append("unread") }
    if new.isPrivate { parts.append("incognito") }
    if new.elsewhere { parts.append("in another window") }
    let label = parts.joined(separator: ", ")
    if label != shownLabel {
      shownLabel = label
      setAccessibilityLabel(label)
    }
    if isAccessibilitySelected() != new.selected { setAccessibilitySelected(new.selected) }
    needsLayout = true
  }

  private var tip: DewToolTip {
    return DewToolTip(workspace.displayTitle, shortcut: number.map { app.keycaps(.goToWorkspace($0 - 1)) } ?? [])
  }

  private var isSelected: Bool { shown.selected }
  private var isDragPlaceholder: Bool { shown.dragPlaceholder }
  private var shownElsewhere: Bool { shown.elsewhere }

  override var draggable: Bool { !workspace.isSpecial }
  override func beginDrag() { app.dragController.beginWorkspaceDrag(workspace) }
  override func activate() { controller.picked(workspace) }

  override func pressChanged(_ pressed: Bool) {
    // A press sinks the chip half a point (no emboss on the selected one).
    let t = pressed ? CATransform3DMakeTranslation(0.5, 1, 0) : CATransform3DIdentity
    TwinLayerMotion.replace(chip, "transform", to: NSValue(caTransform3D: t), animation: TwinWorkspaceRowPress.motion)
  }

  /// The icon at 15 pt (2026-11-16; it was 18): the glyph, its corners and its frame with it (`WorkspaceRowIcon`'s `k`).
  static let iconScale: CGFloat = WorkspaceRowSlots.iconSize / 18

  /// How far right of centre today's row draws an emoji: its glyph is bare text in the icon's 20 pt frame (no fixed size),
  /// so a 21 pt emoji is laid out 20 pt wide and drawn from that frame's left edge, half a point right of centre.
  private static func emojiOverflow(_ icon: WorkspaceIcon, loaded: NSImage?) -> CGFloat {
    let glyph: String
    switch icon {
    case .symbolOrEmoji(let s): glyph = s
    case .image(_, let fallback), .favicon(_, let fallback):
      guard loaded == nil else { return 0 }
      glyph = fallback
    }
    guard case .emoji(let emoji) = SidebarGlyph.resolve(glyph) else { return 0 }
    let k = Self.iconScale
    let width = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: 15 * k, weight: .medium)]).size().width
    return max(0, width - 20 * k) / 2
  }

  /// Where the icon sits before it's moved onto the window's pixels (layout draws it; a move only places it again).
  private var iconFrame: CGRect?

  override func resnap() {
    guard let iconFrame else { return }
    let frame = onWindowPixels(iconFrame, in: content)
    icon.bounds = CGRect(origin: .zero, size: frame.size)
    icon.position = CGPoint(x: frame.midX, y: frame.midY)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let shown = self.shown
    let cell = self.cell
    content.frame = bounds
    // The chip: the workspace tiles' selected colour when lit (current, a page's drop target, the dragged tile's place),
    // the frame's hover chip while hovered (not during a drag).
    let lit = isSelected || shown.dropTarget || isDragPlaceholder
    let on = lit || shown.hovered && !shown.sidebarDragging
    TwinShapes.fill(chip, cell, radius: WorkspaceRowSlots.cellRadius)
    chip.backgroundColor = (lit ? shown.tileColor : shown.frameHighlight).cgColor(in: appearance)
    // `.animationWrapper(.easeOut(duration: 0.12), value: isHovered)`.
    let motion = shownOn == nil || shownOn == on ? nil : AnimationPolicy.app(.easeOut(duration: 0.12))
    shownOn = on
    TwinLayerMotion.set(chip, "opacity", to: on ? 1 : 0, animation: motion)
    glass.isHidden = !shownElsewhere
    if shownElsewhere {
      glass.update(rect: cell, cornerRadius: WorkspaceRowSlots.cellRadius, dark: ColorMath.isDark(appearance))
    }
    // Every icon in the same box (an emoji, a symbol and a picture take the same room): 15 pt (it was 18), in a frame
    // 20 pt at that scale.
    let iconShown: WorkspaceIcon = shown.icon ?? .symbolOrEmoji("plus")
    let key = IconKey(icon: iconShown, loaded: shown.loaded, grayed: shown.grayedOut, color: shown.agentsWorking ? shown.accent : nil,
                      appearance: appearance.name, scale: scale)
    if let glyph = shown.glyph {
      // Dew's own workspaces draw their glyph like the All workspaces box beside them (`SpringGlyph(size: 24 * k)` in the
      // icon's 20 * k frame, 2026-11-24): quiet at rest, its parts springing out on hover (not during a drag);
      // Agents' in the accent while a chat works (`specialWorkspaceGlyphLook`).
      layoutGlyph(glyph, cell: cell, appearance: appearance, scale: scale)
    } else if let springGlyph {
      springGlyph.stop()
      springGlyph.layer.isHidden = true
    }
    // Always there and empty (Quick): grayed out (`.saturation(0)`, baked into the picture).
    if shown.glyph == nil, drawnIcon?.key != key,
       let drawn = TwinWorkspaceIcon.draw(iconShown, loaded: key.loaded, color: key.color, fontSize: 15 * Self.iconScale, weight: .medium,
                                          box: WorkspaceRowSlots.iconSize, imageCornerRadius: 4 * Self.iconScale,
                                          maxGlyphWidth: 20 * Self.iconScale, appearance: appearance, scale: scale)
        .map({ key.grayed ? TwinWorkspaceIcon.grayed($0, light: !ColorMath.isDark(appearance)) : $0 }) {
      drawnIcon = (key, drawn, Self.emojiOverflow(iconShown, loaded: shown.loaded))
      drawn.apply(to: icon)
      icon.contentsScale = scale
    }
    if shown.glyph == nil, let drawnIcon {
      let drawn = drawnIcon.drawn, overflow = drawnIcon.overflow
      // On the window's pixel grid, as SwiftUI places its text: a glyph drawn between pixels sat about half a point off
      // today's. The tile itself sits at a fraction of a point (a slot is the row's width over its columns), so the icon is
      // rounded in the window's pixels, not the tile's.
      let half = WorkspaceRowSlots.iconSize / 2
      iconFrame = drawn.frame.offsetBy(dx: cell.midX - half + overflow, dy: cell.midY - half)
      resnap()
    }
    // Grayed out (Quick, empty): 45 %, a little less (70 %) while it's the one shown or under the pointer (60 / 80 % light).
    icon.opacity = shown.grayedOut
      ? Float(TwinWorkspaceIcon.grayedOpacity(emphasized: isSelected || shown.hovered, light: !ColorMath.isDark(appearance))) : 1
    // `.scaleEffect(0.92)` about its centre, as today's: off the pixel grid again, as SwiftUI's is.
    let s: CGFloat = shownElsewhere ? 0.92 : 1
    icon.setAffineTransform(CGAffineTransform(scaleX: s, y: s))
    // Its corner: a dot when it has something new, else the hat and glasses (incognito with an icon of its own).
    layoutCorner(cell: cell, appearance: appearance, scale: scale)
    content.opacity = isDragPlaceholder ? 0.4 : 1
    layoutRing(appearance: appearance)
    // Its number, not the tile's own: only once the row is open and still, only on a tile wholly in view; at 80 %, 6 pt
    // right and 5 down from its cell's corner.
    let showsNumber = shown.settledIdle && shown.showNumbers && (place.map { shown.fullyVisible.contains($0) } ?? true)
    badge.isHidden = !(showsNumber && number != nil)
    if showsNumber, let number {
      badge.show(number, inCornerOf: cell)
      let size = badge.frame.size
      var t = CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0)
      t = CATransform3DScale(t, 0.8, 0.8, 1)
      t = CATransform3DTranslate(t, -size.width / 2, -size.height / 2, 0)
      badge.layer?.sublayerTransform = t
      badge.frame.origin.x += 6
      badge.frame.origin.y += 5
      // On the window's pixels, as SwiftUI places the overlay (the tile sits at a fraction of a point; 19 Nov:
      // the numbers were half a pixel left and up of today's).
      if let layer { badge.frame = onWindowPixels(badge.frame, in: layer) }
    }
  }

  /// The glyph, 24 * k square, centred on the cell: in the icon's layer (its picture cleared), so the icon's sink and gray
  /// move it too.
  private func layoutGlyph(_ glyph: SpecialWorkspaceGlyph, cell: CGRect, appearance: NSAppearance, scale: CGFloat) {
    if drawnIcon != nil || icon.contents != nil {
      TwinSymbols.clear(icon)
      icon.contents = nil
      drawnIcon = nil
    }
    let spring: TwinSpringGlyph
    if let springGlyph {
      spring = springGlyph
    } else {
      spring = TwinSpringGlyph()
      icon.addSublayer(spring.layer)
      springGlyph = spring
    }
    spring.layer.isHidden = false
    let side = 24 * Self.iconScale
    // On the window's pixels, as the picture is and SwiftUI places its canvas (`resnap` places it again after a move).
    iconFrame = CGRect(x: cell.midX - side / 2, y: cell.midY - side / 2, width: side, height: side)
    resnap()
    spring.show(glyph, open: shown.hovered && !shown.sidebarDragging, frame: icon.bounds, color: shown.glyphInk, appearance: appearance,
                scale: scale, host: self)
  }

  private func layoutCorner(cell: CGRect, appearance: NSAppearance, scale: CGFloat) {
    dot.isHidden = true
    corner.isHidden = true
    if shown.agentsNeedYou {
      // An agent waits on the person (2026-11-17): ✋, at full strength over the gray, the hand in the accent ringed
      // in the bar's colour, over the tile's corner, not past it (`.offset(x: 1.5, y: -1.5)` from
      // the top trailing corner; the ring reaches 1.5 pt round the glyph's frame).
      guard let badge = TwinAgentsNeedYouBadge.image(accent: shown.accent, ring: shown.background, appearance: appearance, scale: scale) else { return }
      corner.isHidden = false
      corner.contents = badge.image
      corner.contentsScale = scale
      corner.frame = CGRect(x: cell.maxX - (badge.size.width - 3) + 1.5 - 1.5, y: cell.minY - 1.5 - 1.5,
                            width: badge.size.width, height: badge.size.height)
      return
    }
    if shown.showBadge && !isSelected {
      dot.isHidden = false
      dot.backgroundColor = shown.accent.cgColor(in: appearance)
      dot.frame = CGRect(x: cell.maxX - 6 + 1, y: cell.minY - 1, width: 6, height: 6)
      return
    }
    let image: (image: CGImage, size: CGSize)?
    let offset: CGSize
    if shown.isPrivate && !shown.incognitoIcon {
      image = DewImage.nsImage(named: DewSymbol.incognito.rawValue).flatMap { Self.tint($0, NSColor.labelColor.opacity(0.6), pointSize: 7,
                                                                                         appearance: appearance, scale: scale) }
      offset = CGSize(width: 2, height: -2)
    } else {
      return
    }
    guard let image else { return }
    corner.isHidden = false
    corner.contents = image.image
    corner.contentsScale = scale
    corner.frame = CGRect(x: cell.maxX - image.size.width + offset.width, y: cell.minY + offset.height, width: image.size.width, height: image.size.height)
  }

  /// A template image drawn in `ink` at its point size.
  static func tint(_ image: NSImage, _ ink: NSColor, pointSize: CGFloat, appearance: NSAppearance, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
    let aspect = image.size.width / max(1, image.size.height)
    let size = CGSize(width: pointSize * aspect, height: pointSize)
    let drawn = TwinRaster.draw(size: size, scale: scale, appearance: appearance) {
      TwinTint.draw(image, in: NSRect(origin: .zero, size: size), color: ink)
    }
    return drawn.map { ($0, size) }
  }

  // Pointer action: workspace-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    TwinMenus.menu(TwinWorkspaceMenu.items(for: workspace, app: app))
  }
}
