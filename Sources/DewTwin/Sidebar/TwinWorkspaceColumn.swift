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
/// The corner badges (the bolt, the hat and glasses), the unread glow and dot, a workspace open in another window sunk.
///
/// The regular tiles and the "+" scroll in the column above the special ones (no scroller), its frames clipped to the
/// visible part for drops; a tile's name (and its ⌘ number's keys) in a tooltip on its right.
///
/// The column's last tile, in the sidebar's bottom-left corner under the special ones: All workspaces
/// (`TwinAllWorkspacesButton`; 2026-11-12, after Arc's Library button there).
@MainActor
final class TwinWorkspaceColumn: NSView {
  private let app: AppState
  private var tiles: [UUID: Tile] = [:]
  private let plus = NewWorkspaceTile()
  private var plusTip: TwinToolTip?
  /// Its own, as the "+" drop target's owner: hidden or gone, it clears only its own (`unregisterNewWorkspaceButton`).
  private let plusOwner = UUID()
  /// The column's last tile: every workspace with its pages (the Workspaces sheet).
  private let allWorkspaces: TwinAllWorkspacesButton
  /// `ScrollView(.vertical, showsIndicators: false)` round the regular tiles and the "+".
  private let scroll = NSScrollView()
  private let column = TwinSettingsPage.Flipped()
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    allWorkspaces = TwinAllWorkspacesButton(app: app, compact: false)
    super.init(frame: .zero)
    wantsLayer = true
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.horizontalScrollElasticity = .none
    scroll.documentView = column
    addSubview(scroll)
    addSubview(allWorkspaces)
    column.addSubview(plus)
    plus.action = { [weak app] in app?.actions.createWorkspace(title: "", icon: "", editTitle: true) }
    plusTip = TwinToolTip(on: plus, app: app, side: .trailing) { [weak self] in
      guard let self else { return [] }
      let has = self.app.drawnWorkspaces.contains { !$0.isSpecial }
      return [DewToolTip("\(has ? "New" : "Create your first") workspace", shortcut: self.app.keycaps(.createWorkspace))]
    }
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      // `app.drawnWorkspaces`: all but a "+" placeholder another window shows.
      _ = self.app.drawnWorkspaces.map(\.id)
      _ = self.app.currentWorkspace?.id
      _ = self.app.sidebar.showWorkspaceNumbers
      _ = self.app.sidebar.workspaceDrag.map { $0.projected(self.app.drawnWorkspaces.filter { !$0.isSpecial }).map(\.id) }
      _ = self.app.sidebar.workspaceDrag?.draggingWorkspace.id
      _ = self.app.layout.sidebarVisible
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  /// The tiles' order last laid out: a change (a dragged tile making room) moves them over 0.1 s.
  private var lastOrder: [UUID] = []

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Hidden (the workspace row on) its "+" lets go of the drop target; shown again, it takes it back.
  override var isHidden: Bool {
    didSet {
      guard isHidden != oldValue else { return }
      if isHidden { releasePlus() } else { needsLayout = true }
    }
  }

  private func releasePlus() {
    guard app.sidebar.dropFrames.newWorkspaceButtonOwner == plusOwner else { return }
    app.sidebar.dropFrames.unregisterNewWorkspaceButton(owner: plusOwner)
  }

  override func layout() {
    super.layout()
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("workspaceColumn.layout", launchTally) }
    // The workspaces this window's sidebar draws (`app.drawnWorkspaces`, today's `WorkspaceListView`).
    let visible = app.drawnWorkspaces
    // While a tile is dragged, the column as it would be with the tile at its place.
    let unprojected = visible.filter { !$0.isSpecial }
    let regular = app.sidebar.workspaceDrag?.projected(unprojected) ?? unprojected
    let order = regular.map(\.id)
    let motion = order != lastOrder && !lastOrder.isEmpty ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil
    lastOrder = order
    let special = visible.filter(\.isSpecial)
    var seen = Set<UUID>()
    func place(_ ws: Workspace, y: CGFloat, number: Int? = nil) {
      let isNew = tiles[ws.id] == nil
      let tile = tiles[ws.id] ?? {
        let tile = Tile(app: app, workspace: ws)
        tiles[ws.id] = tile
        return tile
      }()
      // A regular tile scrolls with the column; a special one is pinned under it.
      let container: NSView = ws.isSpecial ? self : column
      if tile.superview !== container { container.addSubview(tile) }
      seen.insert(ws.id)
      // A new tile comes in at its place, fading in (ForEach's insertion under the column's 0.1 s), not grown from its zero
      // frame.
      TwinLayerMotion.set(tile, frame: CGRect(x: 3, y: y, width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize),
                          animation: isNew ? nil : motion)
      if isNew, let motion, let layer = tile.layer {
        layer.opacity = 0
        TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
      }
      tile.number = number
      tile.isPlaceholder = app.sidebar.workspaceDrag?.draggingWorkspace === ws
      tile.needsLayout = true
    }
    // Each tile has 3 pt of padding around its 38 pt (the 44 pt pitch); the column starts 3 pt up, so the first tile is 3 pt
    // into it (at 0 every tile and the "+" sat 3 pt above today's).
    var y: CGFloat = 0
    for (index, ws) in regular.enumerated() {
      place(ws, y: y + 3, number: app.sidebar.showWorkspaceNumbers && index < 9 ? index + 1 : nil)
      y += Metrics.workspaceTilePitch
    }
    // NewWorkspaceButton: 1 pt above and below its 3 pt padding; always there (no quick workspace
    // stands for it any more).
    do {
      plus.isHidden = false
      TwinLayerMotion.set(plus, frame: CGRect(x: 3, y: y + 3 + 1, width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize),
                          animation: motion)
      plus.palette = app.palette
      plus.pulse = unprojected.isEmpty // `hasWorkspaces: !regular.isEmpty`, before the drag projects it
      // `.pulsing(pulse && sidebarShown)`: only while the sidebar shows.
      plus.pulsing = unprojected.isEmpty && app.layout.sidebarVisible
      plus.needsLayout = true
    }
    // The scrolling part: from the top to the special tiles (7 pt over the bottom), as tall as its tiles or the room.
    let contentHeight = plus.isHidden ? y : y + 3 + 1 + Metrics.workspaceTileSize + 3 + 1
    // The pinned part: the special tiles, then All workspaces, each in the 44 pt pitch.
    let room = max(0, bounds.height - 7 - CGFloat(special.count + 1) * Metrics.workspaceTilePitch)
    scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: room)
    column.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(contentHeight, room))
    var bottom = bounds.height - 7 - Metrics.workspaceTilePitch
    allWorkspaces.frame = CGRect(x: 3, y: bottom + 3, width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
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
    // Hidden (the workspace row on), its tiles are no targets: the row's are (`WorkspaceRowView.registerDropFrames`).
    guard !isHidden, let window, let content = window.contentView else { return }
    func global(_ view: NSView, _ rect: CGRect) -> CGRect {
      let r = view.convert(rect, to: nil)
      return CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
    }
    var frames = app.sidebar.dropFrames
    for (id, tile) in tiles { frames.workspaces[id] = global(tile, tile.bounds) }
    frames.scrollingWorkspaceIDs = Set(regular.map(\.id))
    frames.workspaceListViewport = global(scroll, scroll.bounds)
    // The column's "+" scrolls with its tiles; hidden, it lets go of the target only while it's its own.
    if plus.isHidden {
      frames.unregisterNewWorkspaceButton(owner: plusOwner)
    } else {
      frames.registerNewWorkspaceButton(global(plus, plus.bounds), pinned: false, owner: plusOwner)
    }
    app.sidebar.dropFrames = frames
  }

  /// One workspace's tile.
  final class Tile: NSView {
    private let app: AppState
    let workspace: Workspace
    private let fill = TwinStillShapeLayer()
    /// Open in another window, pressed into the glass (`PressedInGlass`; group 2's, as the row's tile).
    private let glass = TwinPressedInGlass()
    private let icon = TwinStillLayer()
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var observation: TwinObservation?
    private let badge = TwinNumberBadge()
    /// ⌘ held: the number ⌘ and it takes (1…9).
    var number: Int?
    /// This tile is being dragged: its place an empty tile in the selection's colour at 40 %.
    var isPlaceholder = false { didSet { if isPlaceholder != oldValue { needsLayout = true } } }
    private var mouseDownPoint: CGPoint?
    /// The top-right corner's badge (an incognito workspace's hat and glasses, a quick workspace's bolt), its glow, the
    /// unread dot, and the icon's box (scaled with the badge's hover).
    private let iconBox = TwinStillLayer()
    private let corner = TwinStillLayer()
    private let cornerGlow = TwinStillLayer()
    private let cornerHalo = TwinStillLayer()
    private let dot = TwinStillLayer()
    private var wasLit: Bool?
    /// The icon as last drawn, and what it was drawn from: a layout for anything else (selection, hover, ⌘'s number, a
    /// drag) keeps it. Drawn on every layout it was most of the tiles' first layout (at launch: 21 tiles,
    /// 11.3 ms, an emoji or symbol rendered each time).
    private var drawnIcon: (key: IconKey, drawn: TwinWorkspaceIcon.Drawn)?

    private struct IconKey: Equatable {
      var icon: WorkspaceIcon
      var placeholder: Bool
      var accent: NSColor?
      var appearance: NSAppearance.Name
      var scale: CGFloat
      /// The loaded image or site icon, once it has loaded (its fallback glyph until then): held, so another image can't
      /// come back at its address.
      var image: NSImage?

      static func == (a: IconKey, b: IconKey) -> Bool {
        a.icon == b.icon && a.placeholder == b.placeholder && a.accent == b.accent && a.appearance == b.appearance
          && a.scale == b.scale && a.image === b.image
      }
    }

    private var tip: TwinToolTip?
    private var labelWatch: TwinObservation?

    init(app: AppState, workspace: Workspace) {
      let launchTally = TwinLaunchTally.begin()
      defer { TwinLaunchTally.end("workspaceTile.init", launchTally) }
      self.app = app
      self.workspace = workspace
      super.init(frame: .zero)
      wantsLayer = true
      // `.dewToolTip([tooltip], side: .trailing)`.
      tip = TwinToolTip(on: self, app: app, side: .trailing) { [weak self] in
        guard let self else { return [] }
        return [DewToolTip(self.workspace.displayTitle, shortcut: self.number.map { self.app.keycaps(.goToWorkspace($0 - 1)) } ?? [])]
      }
      fill.actions = ["path": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]
      layer?.addSublayer(fill)
      layer?.insertSublayer(glass, above: fill)
      layerUsesCoreImageFilters = true
      icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      iconBox.actions = ["bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(iconBox)
      iconBox.addSublayer(icon)
      for l in [cornerHalo, cornerGlow, corner] {
        l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        iconBox.addSublayer(l)
      }
      dot.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
      dot.cornerRadius = 4
      dot.shadowOffset = CGSize(width: -1, height: -1)
      dot.shadowRadius = 2
      dot.shadowOpacity = 1
      layer?.addSublayer(dot)
      addSubview(badge)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      setAccessibilityLabel(workspace.displayTitle)
      setAccessibilityIdentifier("workspaceTile.\(workspace.id.uuidString)")
      // Its name to accessibility follows a rename.
      labelWatch = TwinObservation(value: { [weak self] in
        self.map { $0.workspace.displayTitle } ?? ""
      }, changed: { [weak self] _ in
        guard let self else { return }
        self.setAccessibilityLabel(self.workspace.displayTitle)
      })
      observation = TwinObservation(read: { [weak self] in
        guard let self else { return }
        _ = self.workspace.workspaceIcon
        _ = TwinWorkspaceIcon.loadedImage(self.workspace.workspaceIcon)
        _ = self.workspace.liveState.isTabDropTarget
        _ = self.workspace.showBadge
        _ = self.workspace.isPrivate
        _ = self.workspace.onlyContainsFreshNewPage
        _ = self.app.isShownInAnotherWindow(self.workspace)
        _ = self.app.palette.accentComplement
        _ = self.app.palette.frameHighlight
        _ = self.app.palette.neutralSelection == nil
      }, changed: { [weak self] _ in self?.needsLayout = true })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      let launchTally = TwinLaunchTally.begin()
      defer { TwinLaunchTally.end("workspaceTile.layout", launchTally) }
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
      // An unread workspace's tile glows in the accent (50 %, r4).
      fill.shadowColor = app.palette.accent.cgColor(in: appearance)
      fill.shadowOpacity = workspace.showBadge ? 0.5 : 0
      fill.shadowRadius = 4
      fill.shadowOffset = .zero
      iconBox.opacity = isPlaceholder ? 0 : 1
      badge.alphaValue = isPlaceholder ? 0 : 1
      // The unread dot, 2 pt out of the top-right corner (8 pt, the accent, a soft shadow).
      dot.isHidden = !(workspace.showBadge && !selected) || isPlaceholder
      dot.frame = CGRect(x: bounds.maxX - 8 + 2, y: -2, width: 8, height: 8)
      dot.backgroundColor = app.palette.accent.cgColor(in: appearance)
      dot.shadowColor = NSColor.secondaryLabelColor.opacity(0.5).cgColor(in: appearance)
      // The icon (SidebarIconView: 18 pt medium, semibold accent "+" for a placeholder, in a 24 pt box, glyphs at their
      // own size, wider than 38 pt fitted, images r5), centred on the tile.
      let placeholder = false
      let shown: WorkspaceIcon = placeholder ? .symbolOrEmoji("plus") : workspace.workspaceIcon
      let loaded = TwinWorkspaceIcon.loadedImage(shown)
      let scale = window?.backingScaleFactor ?? 2
      let accent = placeholder ? app.palette.accent : nil
      let key = IconKey(icon: shown, placeholder: placeholder, accent: accent, appearance: appearance.name, scale: scale,
                        image: loaded)
      let drawn: TwinWorkspaceIcon.Drawn?
      if let last = drawnIcon, last.key == key {
        drawn = last.drawn
      } else {
        // A failed draw isn't kept: the next layout tries again, as every layout did.
        drawn = TwinWorkspaceIcon.draw(shown, color: accent, fontSize: 18, weight: placeholder ? .semibold : .medium,
                                       box: 24, imageCornerRadius: 5, maxGlyphWidth: 38, appearance: appearance, scale: scale)
        if let drawn {
          drawnIcon = (key, drawn)
          icon.contents = drawn.image
          icon.contentsScale = scale
        }
      }
      if let drawn { icon.frame = drawn.frame.offsetBy(dx: (bounds.width - 24) / 2, dy: (bounds.height - 24) / 2) }
      layoutCorner(selected: selected, hovered: hovered, appearance: appearance)
      badge.isHidden = number == nil
      if let number { badge.show(number, inCornerOf: bounds) }
    }

    private enum CornerBadge { case bolt, incognito }

    /// `WorkspaceTileView.cornerBadge`: the hat and glasses on an incognito workspace (none when its icon is them), else
    /// the bolt on a quick workspace once it has a page.
    private var cornerBadge: CornerBadge? {
      if workspace.isPrivate { return workspace.icon == Workspace.incognitoIcon ? nil : .incognito }
      return nil
    }

    /// The badge 2 pt in from the icon box's top-right corner (12 pt box; the bolt 8 pt, the hat 9), primary at 50 % (all
    /// of it picked; the accent hovered), on a ring of the background; hovered it grows to 1.25 from its corner as the
    /// icon shrinks to 0.8 from its bottom-left; the bolt glows in the accent picked (80 % r2, 30 % r5) or hovered (40 %
    /// r2). Open in another window, the icon sinks (0.92, half a point down). All on slowSmooth.
    private func layoutCorner(selected: Bool, hovered: Bool, appearance: NSAppearance) {
      let scale = window?.backingScaleFactor ?? 2
      iconBox.bounds = bounds
      iconBox.position = CGPoint(x: bounds.midX, y: bounds.midY)
      let badge = cornerBadge
      let elsewhere = !selected && app.isShownInAnotherWindow(workspace)
      glass.isHidden = !elsewhere
      if elsewhere { glass.update(rect: bounds, cornerRadius: 10, dark: ColorMath.isDark(appearance)) }
      for l in [corner, cornerGlow, cornerHalo] { l.isHidden = badge == nil }
      let lit = hovered || selected
      let motion = wasLit == nil || wasLit == lit ? nil : AnimationPolicy.app(.slowSmooth)
      wasLit = lit
      // The icon: shrunk toward its bottom-left while the badge grows, sunk while another window shows the workspace.
      let iconScale: CGFloat = (badge != nil && hovered ? 0.8 : 1) * (elsewhere ? 0.92 : 1)
      let pivot = CGPoint(x: badge != nil && hovered ? 0 : bounds.midX, y: badge != nil && hovered ? bounds.height : bounds.midY)
      var t = CATransform3DMakeTranslation(pivot.x - bounds.midX, pivot.y - bounds.midY + (elsewhere ? 0.5 : 0), 0)
      t = CATransform3DScale(t, iconScale, iconScale, 1)
      t = CATransform3DTranslate(t, -(pivot.x - bounds.midX), -(pivot.y - bounds.midY), 0)
      TwinLayerMotion.replace(icon, "transform", to: NSValue(caTransform3D: t), animation: motion)
      guard let badge else { return }
      let ink: NSColor = hovered && !selected ? app.palette.accent : NSColor.labelColor.opacity(selected ? 1 : 0.5)
      let image: CGImage?
      let size: CGSize
      switch badge {
      case .bolt:
        let drawn = TwinSymbols.image("bolt.fill", pointSize: 8, color: ink, appearance: appearance, scale: scale)
        image = drawn?.image
        size = drawn?.size ?? .zero
      case .incognito:
        let drawn = DewImage.nsImage(named: DewSymbol.incognito.rawValue).flatMap { Self.tint($0, ink, pointSize: 9, appearance: appearance, scale: scale) }
        image = drawn?.0
        size = drawn?.1 ?? .zero
      }
      let box = CGRect(x: bounds.maxX - 2 - 12, y: 2, width: 12, height: 12)
      for l in [corner, cornerGlow, cornerHalo] {
        l.contents = image
        l.contentsScale = scale
        l.bounds = CGRect(origin: .zero, size: size)
        l.position = CGPoint(x: box.midX, y: box.midY)
      }
      corner.shadowColor = app.palette.background.cgColor(in: appearance)
      corner.shadowOpacity = 1
      corner.shadowRadius = 1
      corner.shadowOffset = .zero
      let glows = badge == .bolt
      for (l, radius, amount) in [(cornerGlow, CGFloat(2), glows ? (selected ? 0.8 : hovered ? 0.4 : 0) : 0),
                                  (cornerHalo, CGFloat(5), glows && lit ? 0.3 : 0)] {
        l.shadowColor = app.palette.accent.cgColor(in: appearance)
        l.shadowRadius = radius
        l.shadowOffset = .zero
        TwinLayerMotion.set(l, "shadowOpacity", to: CGFloat(amount), animation: motion)
      }
      let s: CGFloat = hovered ? 1.25 : 1
      let alpha: CGFloat = lit ? 1 : 0.5
      for l in [corner, cornerGlow, cornerHalo] {
        // About the badge box's top-right corner.
        let dx = box.maxX - box.midX, dy = box.minY - box.midY
        var m = CATransform3DMakeTranslation(dx, dy, 0)
        m = CATransform3DScale(m, s, s, 1)
        m = CATransform3DTranslate(m, -dx, -dy, 0)
        TwinLayerMotion.replace(l, "transform", to: NSValue(caTransform3D: m), animation: motion)
        TwinLayerMotion.set(l, "opacity", to: alpha, animation: motion)
      }
    }

    /// A template image drawn in `ink` at its point size.
    private static func tint(_ image: NSImage, _ ink: NSColor, pointSize: CGFloat, appearance: NSAppearance, scale: CGFloat) -> (CGImage, CGSize)? {
      let aspect = image.size.width / max(1, image.size.height)
      let size = CGSize(width: pointSize * aspect, height: pointSize)
      guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
      rep.size = size
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      appearance.performAsCurrentDrawingAppearance {
        TwinTint.draw(image, in: NSRect(origin: .zero, size: size), color: ink)
      }
      NSGraphicsContext.restoreGraphicsState()
      return rep.cgImage.map { ($0, size) }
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

    /// Not hovered any more (its column hid under the pointer: a hidden view's area gets no exit).
    func resetHover() {
      guard hovering else { return }
      hovering = false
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
      guard isSidebarTile, let start = mouseDownPoint, !workspace.isSpecial, !app.sidebar.isDragging else { return }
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
      isSidebarTile ? TwinMenus.menu(TwinWorkspaceMenu.items(for: workspace, app: app)) : nil
    }
    /// The sidebar's tile (dragged to reorder, with its workspace menu); false: the workspace switcher's, which only goes
    /// to its workspace (`WorkspaceSwitcherHUD`'s plain button).
    var isSidebarTile = true
  }
}

/// The "+" tile (Rows/WorkspaceViews.swift's `WorkspaceCreateButtonView`).
@MainActor
final class NewWorkspaceTile: NSView {
  var action: (() -> Void)?
  var palette: Palette?
  var pulse = false
  /// WorkspaceCreateButtonView's `.pulsing(pulse && sidebarShown)` (regular): the chip and the "+" together swing
  /// between 1 and 1.1× once a second about their centre.
  var pulsing = false { didSet { if pulsing != oldValue { TwinPulse.set(pulsing, on: content) } } }
  /// The chip and the glyph, the layer the pulse scales.
  private let content = TwinStillLayer()
  private let chip = TwinStillShapeLayer()
  private let glyph = TwinStillLayer()
  private var hovering = false
  private var tracking: NSTrackingArea?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    chip.actions = ["path": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]
    layer?.addSublayer(content)
    content.addSublayer(chip)
    content.addSublayer(glyph)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityIdentifier("workspace.create")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("workspaceTile.plusLayout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    setAccessibilityLabel(pulse ? "Create your first workspace" : "New workspace")
    if content.frame != bounds {
      content.frame = bounds
      if pulsing { TwinPulse.set(true, on: content) }  // about the new centre
    }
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
