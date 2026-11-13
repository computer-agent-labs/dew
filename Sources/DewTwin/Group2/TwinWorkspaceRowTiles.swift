import AppKit
import DewCore

// The workspace row's tiles (Sidebar/WorkspaceRow/WorkspaceRowContent.swift's `WorkspaceRowStrip`, `WorkspaceRowPinned`,
// `WorkspaceRowTile`, `WorkspaceRowCreateTile`, `WorkspaceRowIcon`, `WorkspaceRowCreateIcon` and `WorkspaceRowPressStyle`,
// in AppKit): placed at the plan's slots (`WorkspaceRowSlots`), hovered by the row (`WorkspaceRowController.hoveredTile`,
// not their own tracking), numbered while ⌘ is held on a still, open row.

/// What both containers share: the tiles by id, kept across updates, at the plan's slots.
@MainActor
class TwinWorkspaceRowTileContainer: NSView {
  let app: AppState
  let controller: WorkspaceRowController
  /// The row's width (`controller.rowFrame.width` today): the plan's slots are worked out from it.
  var rowWidth: CGFloat = 0 { didSet { if rowWidth != oldValue { needsLayout = true } } }
  private(set) var tiles: [UUID: TwinWorkspaceRowTile] = [:]
  private(set) var create: TwinWorkspaceRowCreateTile?
  private var observation: TwinObservation?
  private var lastPlan: WorkspaceGridPlan?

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
    create?.stop()
  }

  /// The cells this container draws: the scrolling part's, or the block's.
  func cells(_ plan: WorkspaceGridPlan, width: CGFloat) -> [(item: WorkspaceGridPlan.Item, slot: CGRect, place: Int?)] { [] }

  /// Whether this container reports plan changes to the controller (the strip does, as today's `onChange(of: plan)`).
  var reportsPlan: Bool { false }

  private func sync() {
    let width = controller.rowFrame.width
    let plan = WorkspaceRowSlots.plan(app, width: width)
    let byID = WorkspaceRowSlots.byID(app)
    let numbers = WorkspaceRowSlots.numbers(app)
    var keep = Set<UUID>()
    var wantsCreate = false
    for cell in cells(plan, width: width) {
      switch cell.item {
      case .workspace(let id):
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
      case .create:
        wantsCreate = true
      }
    }
    for (id, tile) in tiles where !keep.contains(id) {
      tile.stop()
      tile.removeFromSuperview()
      tiles[id] = nil
    }
    if wantsCreate, create == nil {
      let tile = TwinWorkspaceRowCreateTile(app: app, controller: controller)
      addSubview(tile)
      create = tile
    } else if !wantsCreate, let create {
      create.stop()
      create.removeFromSuperview()
      self.create = nil
    }
    // `.accessibilityHidden(!controller.isInteractive)`.
    setAccessibilityElement(false)
    for view in subviews { view.setAccessibilityElement(controller.isInteractive) }
    needsLayout = true
    if reportsPlan, plan != lastPlan {
      lastPlan = plan
      controller.planChanged()
    }
  }

  override func layout() {
    super.layout()
    let width = controller.rowFrame.width
    let plan = WorkspaceRowSlots.plan(app, width: width)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for cell in cells(plan, width: width) {
      // The tile at its own width (`WorkspaceRowSlots.pitch`), centred in its slot.
      let w = min(WorkspaceRowSlots.pitch, cell.slot.width)
      let frame = CGRect(x: cell.slot.midX - w / 2, y: cell.slot.minY, width: w, height: cell.slot.height)
      switch cell.item {
      case .workspace(let id): tiles[id]?.frame = frame
      case .create: create?.frame = frame
      }
    }
    CATransaction.commit()
  }
}

/// The scrolling part: the regular workspaces (and a special one waiting to join the block), in the plan's slots.
@MainActor
final class TwinWorkspaceRowStrip: TwinWorkspaceRowTileContainer {
  override func cells(_ plan: WorkspaceGridPlan, width: CGFloat) -> [(item: WorkspaceGridPlan.Item, slot: CGRect, place: Int?)] {
    plan.flow.enumerated().map { index, cell in (cell.item, plan.flowSlot(cell, width: width), index) }
  }

  override var reportsPlan: Bool { true }
}

/// The anchored block: the special workspaces (Shared with me), then "+"; the row's right end in one line, a column beside
/// the workspaces' rows otherwise.
@MainActor
final class TwinWorkspaceRowPinned: TwinWorkspaceRowTileContainer {
  override func cells(_ plan: WorkspaceGridPlan, width: CGFloat) -> [(item: WorkspaceGridPlan.Item, slot: CGRect, place: Int?)] {
    plan.block.map { cell in (cell.item, plan.blockSlot(cell, width: width), nil) }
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
/// focus ring, the number. Subclassed by the workspace tile and "+".
@MainActor
class TwinWorkspaceRowTileBase: NSView {
  let app: AppState
  let controller: WorkspaceRowController
  let chip = TwinStillShapeLayer()
  let ring = TwinStillShapeLayer()
  let press = TwinWorkspaceRowPress()
  var tooltip: TwinToolTip?
  private var mouseDownPoint: CGPoint?
  var observation: TwinObservation?
  /// The chip's shown state, to animate only its changes (easeOut 0.12).
  var shownOn: Bool?

  init(app: AppState, controller: WorkspaceRowController) {
    self.app = app
    self.controller = controller
    super.init(frame: .zero)
    wantsLayer = true
    chip.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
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
    let snapped = convert(window.convertPointFromBacking(CGPoint(x: p.x.rounded(), y: p.y.rounded())), from: nil)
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

  /// The id `WorkspaceRowController` hovers and focuses this tile by.
  var tileID: UUID { WorkspaceRowController.createFocusID }

  var isHovered: Bool { controller.hoveredTile == tileID }

  /// ← → on a pinned row: a ring on the tile Return goes to (accent at 80 %, 2 pt, its cell's corners + 2, 2 pt out).
  func layoutRing(appearance: NSAppearance) {
    let focused = controller.keyboardFocus == tileID
    ring.isHidden = !focused
    guard focused else { return }
    ring.frame = bounds
    ring.path = TwinShapes.continuous(cell.insetBy(dx: -1, dy: -1), radius: WorkspaceRowSlots.cellRadius + 1)
    ring.strokeColor = NSColor.controlAccentColor.opacity(0.8).cgColor(in: appearance)
  }

  func pressChanged(_ pressed: Bool) {}

  /// What a click does (when the row takes clicks).
  func activate() {}
  /// Whether a drag of 10 pt picks the tile up.
  var draggable: Bool { false }
  func beginDrag() {}

  override func mouseDown(with event: NSEvent) {
    mouseDownPoint = convert(event.locationInWindow, from: nil)
    press.down()
  }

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
  /// Its place in the scrolling part's order (nil: in the block).
  var place: Int? { didSet { if place != oldValue { needsLayout = true } } }
  var number: Int? { didSet { if number != oldValue { needsLayout = true } } }
  private let icon = TwinStillLayer()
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
    layerUsesCoreImageFilters = true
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
    let tip = TwinToolTip(on: self, app: app, side: .below) { [weak self] in
      guard let self, self.controller.isSettledIdle else { return [] }
      return [self.tip]
    }
    tip.showWhen = { [weak self] in self.map { $0.isHovered } ?? false }
    tooltip = tip
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      let ws = self.workspace
      _ = ws.workspaceIcon
      _ = TwinWorkspaceIcon.loadedImage(ws.workspaceIcon)
      _ = ws.displayTitle
      _ = ws.liveState.isTabDropTarget
      _ = ws.showBadge
      _ = ws.isPrivate
      _ = ws.onlyContainsFreshNewPage
      _ = self.app.currentWorkspace?.id
      _ = self.app.isShownInAnotherWindow(ws)
      _ = self.app.sidebar.workspaceDrag?.draggingWorkspace.id
      _ = self.app.sidebar.isDragging
      _ = self.app.sidebar.showWorkspaceNumbers
      _ = self.app.palette.accentComplement
      _ = self.app.palette.frameHighlight
      _ = self.app.palette.accent
      _ = self.controller.hoveredTile
      _ = self.controller.keyboardFocus
      _ = self.controller.isSettledIdle
      _ = self.controller.fullyVisibleSlots
    }, changed: { [weak self] motion in
      self?.needsLayout = true
    })
  }

  override var tileID: UUID { workspace.id }

  private var tip: DewToolTip {
    return DewToolTip(workspace.displayTitle, shortcut: number.map { app.keycaps(.goToWorkspace($0 - 1)) } ?? [])
  }

  private var isSelected: Bool { workspace === app.currentWorkspace }
  private var isDragPlaceholder: Bool { app.sidebar.workspaceDrag?.draggingWorkspace === workspace }
  private var shownElsewhere: Bool { !isSelected && app.isShownInAnotherWindow(workspace) }

  override var draggable: Bool { !workspace.isSpecial }
  override func beginDrag() { app.dragController.beginWorkspaceDrag(workspace) }
  override func activate() { controller.picked(workspace) }

  override func pressChanged(_ pressed: Bool) {
    // A press sinks the chip half a point (no emboss on the selected one).
    let t = pressed ? CATransform3DMakeTranslation(0.5, 1, 0) : CATransform3DIdentity
    TwinLayerMotion.replace(chip, "transform", to: NSValue(caTransform3D: t), animation: TwinWorkspaceRowPress.motion)
  }

  /// How far right of centre today's row draws an emoji: its glyph is bare text in the icon's 20 pt frame (no fixed size),
  /// so a 21 pt emoji is laid out 20 pt wide and drawn from that frame's left edge, half a point right of centre.
  private static func emojiOverflow(_ icon: WorkspaceIcon) -> CGFloat {
    let glyph: String
    switch icon {
    case .symbolOrEmoji(let s): glyph = s
    case .image(_, let fallback), .favicon(_, let fallback):
      guard TwinWorkspaceIcon.loadedImage(icon) == nil else { return 0 }
      glyph = fallback
    }
    guard case .emoji(let emoji) = SidebarGlyph.resolve(glyph) else { return 0 }
    let width = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium)]).size().width
    return max(0, width - 20) / 2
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
    let palette = app.palette
    let cell = self.cell
    content.frame = bounds
    // The chip: the workspace tiles' selected colour when lit (current, a page's drop target, the dragged tile's place),
    // the frame's hover chip while hovered (not during a drag).
    let lit = isSelected || workspace.liveState.isTabDropTarget || isDragPlaceholder
    let on = lit || isHovered && !app.sidebar.isDragging
    chip.frame = bounds
    chip.path = TwinShapes.continuous(cell, radius: WorkspaceRowSlots.cellRadius)
    chip.fillColor = (lit ? (palette.neutralSelection?.tile ?? palette.accentComplement.opacity(0.25)) : palette.frameHighlight).cgColor(in: appearance)
    // `.animationWrapper(.easeOut(duration: 0.12), value: isHovered)`.
    let motion = shownOn == nil || shownOn == on ? nil : AnimationPolicy.app(.easeOut(duration: 0.12))
    shownOn = on
    TwinLayerMotion.set(chip, "opacity", to: on ? 1 : 0, animation: motion)
    glass.isHidden = !shownElsewhere
    if shownElsewhere {
      glass.update(rect: cell, cornerRadius: WorkspaceRowSlots.cellRadius, dark: ColorMath.isDark(appearance))
    }
    // Every icon in the same 18 pt box (an emoji, a symbol and a picture take the same room), in a 20 pt frame.
    let placeholder = false
    let shown: WorkspaceIcon = placeholder ? .symbolOrEmoji("plus") : workspace.workspaceIcon
    _ = TwinWorkspaceIcon.loadedImage(shown)
    if let drawn = TwinWorkspaceIcon.draw(shown, color: placeholder ? palette.accent : nil, fontSize: 15, weight: .medium, box: 18,
                                          imageCornerRadius: 4, maxGlyphWidth: 20, appearance: appearance, scale: scale) {
      icon.contents = drawn.image
      icon.contentsScale = scale
      // On the window's pixel grid, as SwiftUI places its text: a glyph drawn between pixels sat about half a point off
      // today's. The tile itself sits at a fraction of a point (a slot is the row's width over its columns), so the icon is
      // rounded in the window's pixels, not the tile's.
      iconFrame = drawn.frame.offsetBy(dx: cell.midX - 9 + Self.emojiOverflow(shown), dy: cell.midY - 9)
      resnap()
    }
    icon.opacity = 1
    // `.scaleEffect(0.92)` about its centre, as today's: off the pixel grid again, as SwiftUI's is.
    let s: CGFloat = shownElsewhere ? 0.92 : 1
    icon.setAffineTransform(CGAffineTransform(scaleX: s, y: s))
    // Its corner: a dot when it has something new, else the hat and glasses (incognito with an icon of its own), else the
    // bolt (a quick workspace with a page).
    layoutCorner(cell: cell, appearance: appearance, scale: scale)
    content.opacity = isDragPlaceholder ? 0.4 : 1
    layoutRing(appearance: appearance)
    // Its number, not the tile's own: only once the row is open and still, only on a tile wholly in view; at 80 %, 6 pt
    // right and 5 down from its cell's corner.
    let showsNumber = controller.isSettledIdle && app.sidebar.showWorkspaceNumbers && (place.map { controller.fullyVisibleSlots.contains($0) } ?? true)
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
    }
    // Accessibility.
    var parts = [workspace.displayTitle]
    if workspace.showBadge { parts.append("unread") }
    if workspace.isPrivate { parts.append("incognito") }
    if !isSelected && app.isShownInAnotherWindow(workspace) { parts.append("in another window") }
    setAccessibilityLabel(parts.joined(separator: ", "))
    setAccessibilitySelected(isSelected)
  }

  private func layoutCorner(cell: CGRect, appearance: NSAppearance, scale: CGFloat) {
    dot.isHidden = true
    corner.isHidden = true
    if workspace.showBadge && !isSelected {
      dot.isHidden = false
      dot.backgroundColor = app.palette.accent.cgColor(in: appearance)
      dot.frame = CGRect(x: cell.maxX - 6 + 1, y: cell.minY - 1, width: 6, height: 6)
      return
    }
    let image: (image: CGImage, size: CGSize)?
    let offset: CGSize
    if workspace.isPrivate && workspace.icon != Workspace.incognitoIcon {
      image = DewImage.nsImage(named: DewSymbol.incognito.rawValue).flatMap { Self.tint($0, NSColor.labelColor.opacity(0.6), pointSize: 7,
                                                                                         appearance: appearance, scale: scale) }
      offset = CGSize(width: 2, height: -2)
    } else if false {
      image = TwinSymbols.image("bolt.fill", pointSize: 6, color: NSColor.labelColor.opacity(0.5), appearance: appearance, scale: scale)
        .map { ($0.image, $0.size) }
      offset = CGSize(width: 1, height: -1)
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

  override func menu(for event: NSEvent) -> NSMenu? {
    TwinMenus.menu(TwinWorkspaceMenu.items(for: workspace, app: app))
  }
}

/// "+": a new workspace (a page dropped on it starts one with that page).
@MainActor
final class TwinWorkspaceRowCreateTile: TwinWorkspaceRowTileBase {
  private let plus = TwinStillLayer()
  /// Where the "+" sits before it's moved onto the window's pixels.
  private var plusFrame: CGRect?
  private var shownWeight: Bool?

  override init(app: AppState, controller: WorkspaceRowController) {
    super.init(app: app, controller: controller)
    plus.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(plus)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityLabel("New workspace")
    setAccessibilityIdentifier("workspaceRow.create")
    E2EViewFramesTwin.tag(self, "workspaceRow.create")
    let tip = TwinToolTip(on: self, app: app, side: .below) { [weak self] in
      guard let self, self.controller.isSettledIdle else { return [] }
      return [DewToolTip("New workspace", shortcut: self.app.keycaps(.createWorkspace))]
    }
    tip.showWhen = { [weak self] in self.map { $0.isHovered } ?? false }
    tooltip = tip
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.app.sidebar.tabDrag?.hoveredTarget
      _ = self.app.sidebar.isDragging
      _ = self.app.palette.frameHighlight
      _ = self.app.palette.accentComplement
      _ = self.controller.hoveredTile
      _ = self.controller.keyboardFocus
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  override func activate() {
    controller.dismiss()
    app.actions.createWorkspace(title: "", icon: "", editTitle: true)
  }

  override func resnap() {
    guard let plusFrame, let host = layer else { return }
    let frame = onWindowPixels(plusFrame, in: host)
    plus.bounds = CGRect(origin: .zero, size: frame.size)
    plus.position = CGPoint(x: frame.midX, y: frame.midY)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let highlighted = app.sidebar.tabDrag?.hoveredTarget == .newWorkspaceButton
    let on = highlighted || isHovered && !app.sidebar.isDragging
    let motion = shownOn == nil || shownOn == on ? nil : AnimationPolicy.app(.easeOut(duration: 0.12))
    shownOn = on
    let cell = self.cell
    chip.frame = bounds
    chip.path = TwinShapes.continuous(cell, radius: WorkspaceRowSlots.cellRadius)
    chip.fillColor = app.palette.frameHighlight.cgColor(in: appearance)
    TwinLayerMotion.set(chip, "opacity", to: on ? 1 : 0, animation: motion)
    // "+" at 13 pt, semibold in the accent's complement when on, else medium in secondary.
    if let image = TwinSymbols.image("plus", pointSize: 13, weight: on ? .semibold : .medium, color: on ? app.palette.accentComplement : .secondaryLabelColor,
                                     appearance: appearance, scale: scale) {
      if motion != nil, plus.contents != nil {
        let fade = CABasicAnimation(keyPath: "contents")
        fade.duration = 0.12
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0, 0, 0.58, 1)
        plus.add(fade, forKey: "twin.contents")
        ShellPerfCounters.motion(0.12)
      }
      plus.contents = image.image
      plus.contentsScale = image.scale
      plusFrame = CGRect(x: cell.midX - image.size.width / 2, y: cell.midY - image.size.height / 2, width: image.size.width, height: image.size.height)
      resnap()
    }
    layoutRing(appearance: appearance)
  }

  override func pressChanged(_ pressed: Bool) {
    // `WorkspaceRowCreateIcon` doesn't read the press: the "+" stays put.
  }
}
