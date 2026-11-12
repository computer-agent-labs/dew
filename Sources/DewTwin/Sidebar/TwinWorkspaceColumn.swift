import AppKit
import DewCore

/// The workspace column (SidebarView.swift's `WorkspaceListView`, `WorkspaceTileButton`, Rows/WorkspaceViews.swift's
/// `WorkspaceTileView`, in AppKit): a 38 pt tile per workspace in a 44 pt pitch, the special ones pinned at the bottom
/// (7 pt above it). A tile: a 10 pt continuous corner filled with raspberry at 25 % (incognito's white) while it's the
/// current workspace, else the frame's highlight while hovered; the workspace's icon at 18 pt medium, centred. A click goes
/// to the workspace.
///
/// After the regular tiles, the "+" tile (a new workspace): ＋ at title size, small, secondary at 50 %, on the frame's
/// highlight while hovered.
///
/// ⌘ held, the first nine tiles show their number (`ShortcutNumberBadge`); a click bounces the tile
/// (`BouncyButtonStyle.workspace`).
///
/// A tile dragged 10 pt is picked up (its place an empty tile, the others making room over 0.1 s).
///
/// Not built yet: the corner badges, the pressed-in look of a workspace shown in another window, the badge glow,
/// scrolling, tooltips (`TwinStub`).
@MainActor
final class TwinWorkspaceColumn: NSView {
  private let app: AppState
  private var tiles: [UUID: Tile] = [:]
  private let plus = NewWorkspaceTile()
  private var plusTip: TwinToolTip?
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(plus)
    plus.action = { [weak app] in app?.actions.createWorkspace(title: "", icon: "", editTitle: true) }
    plusTip = TwinToolTip(on: plus, app: app, side: .trailing) { [weak self] in
      guard let self else { return [] }
      let has = self.app.library.visibleWorkspaces.contains { !$0.isSpecial }
      return [DewToolTip("\(has ? "New" : "Create your first") workspace", shortcut: self.app.keycaps(.createWorkspace))]
    }
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.app.library.visibleWorkspaces.map(\.id)
      _ = self.app.currentWorkspace?.id
      _ = self.app.sidebar.showWorkspaceNumbers
      _ = self.app.sidebar.workspaceDrag.map { $0.projected(self.app.library.visibleWorkspaces.filter { !$0.isSpecial }).map(\.id) }
      _ = self.app.sidebar.workspaceDrag?.draggingWorkspace.id
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  /// The tiles' order last laid out: a change (a dragged tile making room) moves them over 0.1 s.
  private var lastOrder: [UUID] = []

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let visible = app.library.visibleWorkspaces
    // While a tile is dragged, the column as it would be with the tile at its place.
    let unprojected = visible.filter { !$0.isSpecial }
    let regular = app.sidebar.workspaceDrag?.projected(unprojected) ?? unprojected
    let order = regular.map(\.id)
    let motion = order != lastOrder && !lastOrder.isEmpty ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil
    lastOrder = order
    let special = visible.filter(\.isSpecial)
    var seen = Set<UUID>()
    func place(_ ws: Workspace, y: CGFloat, number: Int? = nil) {
      let tile = tiles[ws.id] ?? {
        let tile = Tile(app: app, workspace: ws)
        tiles[ws.id] = tile
        addSubview(tile)
        return tile
      }()
      seen.insert(ws.id)
      TwinLayerMotion.set(tile, frame: CGRect(x: 3, y: y, width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize), animation: motion)
      tile.number = number
      tile.isPlaceholder = app.sidebar.workspaceDrag?.draggingWorkspace === ws
      tile.needsLayout = true
    }
    // Each tile has 3 pt of padding around its 38 pt (the 44 pt pitch); the column starts 3 pt up.
    var y: CGFloat = 0
    for (index, ws) in regular.enumerated() {
      place(ws, y: y, number: app.sidebar.showWorkspaceNumbers && index < 9 ? index + 1 : nil)
      y += Metrics.workspaceTilePitch
    }
    // NewWorkspaceButton: 1 pt above and below its 3 pt padding; always there (no quick workspace
    // stands for it any more).
    do {
      plus.isHidden = false
      plus.frame = CGRect(x: 3, y: y + 1, width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
      plus.palette = app.palette
      plus.pulse = regular.isEmpty
      if regular.isEmpty { TwinStub.notBuilt("new workspace tile's pulse") }
      plus.needsLayout = true
    }
    var bottom = bounds.height - 7
    for ws in special.reversed() {
      bottom -= Metrics.workspaceTilePitch
      place(ws, y: bottom + 3)
    }
    for (id, tile) in tiles where !seen.contains(id) {
      tile.removeFromSuperview()
      tiles[id] = nil
      app.sidebar.dropFrames.workspaces[id] = nil
      app.sidebar.dropFrames.scrollingWorkspaceIDs.remove(id)
    }
    registerDropFrames(regular: regular)
  }

  /// The drag controller's targets (WorkspaceTileButton's, WorkspaceListView's and NewWorkspaceButton's geometry
  /// readers): each tile's frame, the "+" tile's, the column's visible part, in the window's top-left coordinates.
  private func registerDropFrames(regular: [Workspace]) {
    guard let window, let content = window.contentView else { return }
    func global(_ view: NSView, _ rect: CGRect) -> CGRect {
      let r = view.convert(rect, to: nil)
      return CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
    }
    var frames = app.sidebar.dropFrames
    for (id, tile) in tiles { frames.workspaces[id] = global(tile, tile.bounds) }
    frames.scrollingWorkspaceIDs = Set(regular.map(\.id))
    frames.workspaceListViewport = global(self, bounds)
    frames.newWorkspaceButton = plus.isHidden ? nil : global(plus, plus.bounds)
    frames.newWorkspaceButtonPinned = false
    app.sidebar.dropFrames = frames
  }

  /// One workspace's tile.
  final class Tile: NSView {
    private let app: AppState
    let workspace: Workspace
    private let fill = CAShapeLayer()
    private let icon = CALayer()
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var observation: TwinObservation?
    private let badge = TwinNumberBadge()
    /// ⌘ held: the number ⌘ and it takes (1…9).
    var number: Int?
    /// This tile is being dragged: its place an empty tile in the selection's colour at 40 %.
    var isPlaceholder = false { didSet { if isPlaceholder != oldValue { needsLayout = true } } }
    private var mouseDownPoint: CGPoint?

    init(app: AppState, workspace: Workspace) {
      self.app = app
      self.workspace = workspace
      super.init(frame: .zero)
      wantsLayer = true
      fill.actions = ["path": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]
      layer?.addSublayer(fill)
      icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(icon)
      addSubview(badge)
      setAccessibilityRole(.button)
      setAccessibilityLabel(workspace.displayTitle)
      observation = TwinObservation(read: { [weak self] in
        guard let self else { return }
        _ = self.workspace.workspaceIcon
        _ = TwinWorkspaceIcon.loadedImage(self.workspace.workspaceIcon)
        _ = self.workspace.liveState.isTabDropTarget
        _ = self.app.palette.accentComplement
        _ = self.app.palette.frameHighlight
        _ = self.app.palette.neutralSelection == nil
      }, changed: { [weak self] _ in self?.needsLayout = true })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let selected = workspace === app.currentWorkspace
      let dropTarget = workspace.liveState.isTabDropTarget
      let hovered = hovering && !app.sidebar.isDragging
      let color = selected || dropTarget || isPlaceholder ? (app.palette.neutralSelection?.tile ?? app.palette.accentComplement.opacity(0.25))
        : app.palette.frameHighlight
      fill.frame = bounds
      fill.path = TwinShapes.continuous(bounds, radius: 10)
      fill.fillColor = (isPlaceholder ? color.opacity(0.4) : color).cgColor(in: appearance)
      fill.opacity = selected || dropTarget || hovered || isPlaceholder ? 1 : 0
      icon.opacity = isPlaceholder ? 0 : 1
      badge.alphaValue = isPlaceholder ? 0 : 1
      // The icon (SidebarIconView: 18 pt medium, semibold accent "+" for a placeholder, in a 24 pt box, glyphs at their
      // own size, wider than 38 pt fitted, images r5), centred on the tile.
      let placeholder = false
      let shown: WorkspaceIcon = placeholder ? .symbolOrEmoji("plus") : workspace.workspaceIcon
      _ = TwinWorkspaceIcon.loadedImage(shown)
      if let drawn = TwinWorkspaceIcon.draw(shown, color: placeholder ? app.palette.accent : nil, fontSize: 18, weight: placeholder ? .semibold : .medium,
                                            box: 24, imageCornerRadius: 5, maxGlyphWidth: 38, appearance: appearance,
                                            scale: window?.backingScaleFactor ?? 2) {
        icon.contents = drawn.image
        icon.contentsScale = window?.backingScaleFactor ?? 2
        icon.frame = drawn.frame.offsetBy(dx: (bounds.width - 24) / 2, dy: (bounds.height - 24) / 2)
      }
      badge.isHidden = number == nil
      if let number { badge.show(number, inCornerOf: bounds) }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      hovering = true
      needsLayout = true
    }

    override func mouseExited(with event: NSEvent) {
      hovering = false
      needsLayout = true
    }

    private let press = TwinPress.workspace
    override func mouseDown(with event: NSEvent) {
      mouseDownPoint = convert(event.locationInWindow, from: nil)
      press.down(self)
    }
    /// 10 pt from where it went down, the tile is picked up (not a special workspace's).
    override func mouseDragged(with event: NSEvent) {
      press.dragged(event, in: self)
      guard let start = mouseDownPoint, !workspace.isSpecial, !app.sidebar.isDragging else { return }
      let at = convert(event.locationInWindow, from: nil)
      if hypot(at.x - start.x, at.y - start.y) >= 10 {
        mouseDownPoint = nil
        press.up(self)
        app.dragController.beginWorkspaceDrag(workspace)
      }
    }
    override func mouseUp(with event: NSEvent) {
      press.up(self)
      mouseDownPoint = nil
      guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      app.actions.goToWorkspace(workspace)
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: .pointingHand)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      TwinMenus.menu(TwinWorkspaceMenu.items(for: workspace, app: app))
    }
  }
}

/// The "+" tile (Rows/WorkspaceViews.swift's `WorkspaceCreateButtonView`).
@MainActor
final class NewWorkspaceTile: NSView {
  var action: (() -> Void)?
  var palette: Palette?
  var pulse = false
  private let chip = CAShapeLayer()
  private let glyph = CALayer()
  private var hovering = false
  private var tracking: NSTrackingArea?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    chip.actions = ["path": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]
    layer?.addSublayer(chip)
    layer?.addSublayer(glyph)
    setAccessibilityRole(.button)
    setAccessibilityIdentifier("workspace.create")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    setAccessibilityLabel(pulse ? "Create your first workspace" : "New workspace")
    chip.frame = bounds
    chip.path = TwinShapes.continuous(bounds, radius: 10)
    chip.fillColor = (palette?.frameHighlight ?? .clear).cgColor(in: appearance)
    chip.opacity = hovering ? 1 : (pulse ? 0.5 : 0)
    let color = pulse ? (palette?.accentComplement ?? .accentComplement) : .secondaryLabelColor
    let config = NSImage.SymbolConfiguration(pointSize: 22, weight: pulse ? .semibold : .medium, scale: .small)
      .applying(.init(paletteColors: [color]))
    if let image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
      let scale = window?.backingScaleFactor ?? 2
      glyph.contents = image.layerContents(forContentsScale: scale)
      glyph.contentsScale = scale
      glyph.bounds = CGRect(origin: .zero, size: image.size)
      glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
      glyph.opacity = hovering || pulse ? 1 : 0.5
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  private let press = TwinPress.workspace
  override func mouseDown(with event: NSEvent) { press.down(self) }
  override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
  override func mouseUp(with event: NSEvent) {
    press.up(self)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}
