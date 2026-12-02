import AppKit
import DewCore

/// The favorites above the workspace's title: the set's tiles laid out by `FavoriteGrid` (rows of three, four sharing one
/// row while they fit, columns that no longer fit hidden), then the "+" place while the last row has room; with no
/// favorite, the dashed "Add favorites +" box. A tile: the page's favicon (18 pt, r3.8) on a light chip (white 42 %
/// light / 6 % dark) with the rows' emboss, the open favorite's tint at 28 % (14 % hovered), easing over 0.1 s. A click
/// opens the favorite; a right-click its menu.
///
/// ⌥ held, the current set's tiles show their number; a click bounces a tile (0.95, the add box 0.98).
///
/// Rest the pointer on a tile and its page's preview card comes out beside the sidebar, level with the tile, as a page
/// row's does (`PageHoverCardController`). The card replaces the tile's title tooltip then.
///
/// A tile dragged 10 pt is picked up (its place faded to 35 % as the set makes room, on fastSnap); a page dragged over
/// the set becomes a favorite there (one outline around it, lit while it's over it).
@MainActor
final class Favorites: NSView {
  private let app: AppState
  private var workspace: Workspace?
  private var tiles: [UUID: Tile] = [:]
  private let slot = Slot()
  private let addBox = AddBox()
  private var slotTip: ToolTip?
  private var addTip: ToolTip?
  private var observation: StateObservation?
  /// A page dragged that this set can take: one outline around the set (r13, 3 pt out), lit while the page is over it.
  private let dropOutline = DropOutline()
  private var wasDragging = false
  /// The tiles' order last laid out: a change moves them on fastSnap.
  private var lastOrder: [UUID] = []
  /// `.e2eFrame("favorites.dropZone")`: the outline's place while a page that this set can take is dragged and it has room.
  private let dropZone = ClickThroughView()
  /// The drop frame last handed to the drag controller (`dropFrames.favorites`), so it's written only when it moves.
  private var reportedDropFrame: CGRect?
  /// The preview card of the page whose tile the pointer rests on (its own: the list's follows the list's rows). Made
  /// on the first hover.
  private var hoverCard: PageHoverCardController?
  /// The tile under the pointer.
  private weak var hoveredTile: Tile?
  /// The card was last handed a tile: a layout under a still pointer checks it again (the tile moved or went).
  private var reportedTile = false

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(slot)
    addSubview(addBox)
    dropOutline.layer.zPosition = 5
    dropOutline.layer.opacity = 0
    layer?.addSublayer(dropOutline.layer)
    dropZone.isHidden = true
    addSubview(dropZone)
    ViewAnchors.tag(dropZone, "applets.dropZone")
    ViewAnchors.anchor(self, "applets")  // the favorites section's UI anchor
    slot.action = { [weak self] in self?.openPicker() }
    addBox.action = { [weak self] in self?.openPicker() }
    slotTip = ToolTip(on: slot, app: app, text: { "Add a favorite" })
    addTip = ToolTip(on: addBox, app: app, text: { [weak self] in
      self?.workspace?.favoriteScope != .shared ? "Favorites for this workspace (it has its own profile, so its own favorites)"
        : "Your favorite sites, one click away"
    })
    ViewAnchors.tag(self, "applets")
    observe()
  }

  /// What the set shows, read here and kept: `layout()` (and the tiles') read only `shown` and `favorites`.
  private func observe() {
    observation?.cancel()
    take()
    observation = StateObservation(value: { [weak self] in self?.readShown() ?? Shown() }, changed: { [weak self] _ in
      self?.take()
      self?.needsLayout = true
    })
  }

  private func take() {
    shown = readShown()
    guard let workspace else { favorites = []; return }
    // While a tile of this set is dragged, the set as it would be with the tile at its place.
    favorites = app.sidebar.favoriteDrag.map { $0.projected(app.library.favorites(for: workspace)) } ?? app.library.favorites(for: workspace)
    // Their tiles made here, not in layout (a tile reads its page's title as it's made).
    for tab in favorites where tiles[tab.id] == nil {
      let tile = Tile(app: app, tab: tab, workspace: workspace)
      tile.hoverChanged = { [weak self, weak tile] inside in
        guard let self, let tile else { return }
        if inside { self.hoveredTile = tile } else if self.hoveredTile === tile { self.hoveredTile = nil }
        self.reportHover()
      }
      addSubview(tile, positioned: .below, relativeTo: dropZone)
      tiles[tab.id] = tile
    }
  }

  /// FavoritesSectionView's inputs, worked out as it uses them.
  private struct Shown: Equatable {
    var workspace: UUID?
    /// The set's tiles in order (the projected order while one of them is dragged).
    var order: [UUID] = []
    var placeholder: UUID?
    var isDropTarget = false
    /// A page being dragged that this set can take (none in a private workspace: it only opens the shared set).
    var dragging = false
    var sidebarDragging = false
    var editsFavorites = false
    /// The person hid "Add favorites" (`ButtonLayout.Part.addFavorites`): no Add box, no "+" after the tiles.
    var hidesAdd = false
    /// ⌥-hold's numbered places (the current workspace's set only).
    var numbered: [Int] = []
    /// The open favorite's tile, when it's this window's current workspace's.
    var activeFavorite: UUID?
    var accent = NSColor.clear
    /// Plain glass for the selection (`Palette.plainGlassSelection`): the open tile's (`neutralSelection.tile`) and
    /// hover's glass (`frameHighlight`).
    var plain: Tile.Plain?
  }

  private var shown = Shown()
  private var favorites: [BrowserTab] = []

  private func readShown() -> Shown {
    var shown = Shown()
    shown.accent = app.palette.accent
    if app.palette.plainGlassSelection {
      shown.plain = Tile.Plain(open: app.palette.neutralSelection?.tile, hover: app.palette.frameHighlight)
    }
    shown.sidebarDragging = app.sidebar.isDragging
    guard let workspace else { return shown }
    shown.workspace = workspace.id
    let set = app.library.favorites(for: workspace)
    shown.order = (app.sidebar.favoriteDrag.map { $0.projected(set) } ?? set).map(\.id)
    shown.placeholder = app.sidebar.favoriteDrag?.draggingFavorite.id
    shown.isDropTarget = app.sidebar.tabDrag?.hoveredTarget == .favorites
    shown.dragging = app.sidebar.tabDrag.flatMap { session in
      session.draggingTab.map { tab in
        workspace.editableFavoriteScope.map { tab.workspace?.editableFavoriteScope == $0 } == true && app.actions.canMakeFavorite(tab)
      }
    } ?? false
    shown.editsFavorites = app.actions.editsFavorites(in: workspace)
    shown.hidesAdd = app.preferences.buttonLayout.hides(.addFavorites)
    let badged = app.commandSystem?.env.keyboard.favoriteBadgePlaces ?? []
    shown.numbered = workspace.favoriteScope == app.currentWorkspace?.favoriteScope ? Array(badged).sorted() : []
    shown.activeFavorite = workspace === app.currentWorkspace ? app.activeFavorite?.id : nil
    return shown
  }

  /// The drag controller's target (`dropFrames.favorites`): the section's frame in the window's top-left coordinates,
  /// while it's shown in a window; nil once it's gone. Its column calls it as it moves (a slide or a scroll lays
  /// nothing out). Written on the next main-queue turn, after the root's layout pass that moves the sidebar (a write
  /// there reads the drop frames too, as `SplitDropTarget.appear` says); only when the frame changed, and only the
  /// newest of several in one turn.
  func reportDropFrame() {
    var frame: CGRect?
    if let window, let content = window.contentView, !isHiddenOrHasHiddenAncestor {
      let r = convert(bounds, to: nil)
      frame = CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
    }
    guard frame != reportedDropFrame else { return }
    reportedDropFrame = frame
    // The app strongly: a section taken away still clears its frame after it's gone.
    let app = self.app
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        // A newer frame is on its way.
        if let self, self.reportedDropFrame != frame { return }
        if app.sidebar.dropFrames.favorites != frame { app.sidebar.dropFrames.favorites = frame }
      }
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    reportDropFrame()
    if window == nil {
      hoveredTile = nil
      reportedTile = false
      hoverCard?.close(animated: false)
    }
  }

  /// Hands the card the hovered tile and where it is (window coordinates), or none: a tile hidden, gone, moved from
  /// under the pointer, or another workspace's set shown has no card.
  private func reportHover() {
    guard let tile = hoveredTile, tile.superview === self, !tile.isHiddenOrHasHiddenAncestor, let window,
          tile.bounds.contains(tile.convert(AgentHoverPointer.pointer(in: window), from: nil)) else {
      hoveredTile = nil
      if reportedTile { hoverCard?.hoverChanged(nil, in: window, sidebar: nil) }
      reportedTile = false
      return
    }
    let card = hoverCard ?? PageHoverCardController(app: app, rowButtons: false)
    hoverCard = card
    reportedTile = true
    let column = PageHoverCardController.sidebarColumn(rows: convert(bounds, to: nil), in: window, app: app)
    card.hoverChanged((tile.tab, tile.convert(tile.bounds, to: nil)), in: window, sidebar: column)
  }

  override func viewDidHide() {
    super.viewDidHide()
    reportDropFrame()
    // A card waiting or shown for one of its tiles goes with it.
    if reportedTile { reportHover() }
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    reportDropFrame()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func show(_ workspace: Workspace) {
    guard workspace !== self.workspace else { return }
    self.workspace = workspace
    hoveredTile = nil
    if reportedTile { reportHover() }
    // The box's tooltip and VoiceOver help name the workspace's favorite set: set before it had one, it said "for this
    // workspace (it has its own profile…)" in every workspace (axdump with the grant; today: "above your
    // pages, in every workspace" for one on the shared profile).
    addTip?.textChanged()
    observe()
    needsLayout = true
  }

  /// The grid's height at `width`.
  func height(width: CGFloat) -> CGFloat {
    guard let workspace else { return 0 }
    return Self.height(width: width, count: app.library.favorites(for: workspace).count)
  }

  /// The grid's height for `count` favorites at `width` (the one "+" tile with none).
  static func height(width: CGFloat, count: Int) -> CGFloat {
    if count == 0 { return FavoriteGrid.tileHeight }
    let places = FavoriteGrid.places(favorites: count, fitsFour: FavoriteGrid.fitsFourInARow(width: width))
    return FavoriteGrid.height(places: places, width: width)
  }

  private func openPicker() {
    guard let workspace, app.actions.favoritePlacesLeft(in: workspace) > 0 else { return }
    app.commandSystem?.env.modals.present(.favoritePicker)
  }

  override func layout() {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("applets.layout", launchTally) }
    super.layout()
    let shown = self.shown
    guard workspace != nil, shown.workspace != nil else { return }
    reportDropFrame()
    let favorites = self.favorites
    let isDropTarget = shown.isDropTarget
    let dragging = shown.dragging
    let room = favorites.count < BrowserLibrary.maxFavorites
    let order = shown.order
    let reorder = order != lastOrder && !lastOrder.isEmpty ? AnimationPolicy.app(.fastSnap) : nil
    lastOrder = order
    let numbered = shown.numbered
    let width = bounds.width
    addBox.isHidden = !favorites.isEmpty
    // The drop outline fades in and out over 0.12 s.
    let showsOutline = dragging && (favorites.isEmpty || room)
    if showsOutline != wasDragging {
      wasDragging = showsOutline
      LayerMotion.set(dropOutline.layer, "opacity", to: showsOutline ? 1 : 0, animation: AnimationPolicy.app(.easeInOut(duration: 0.12)))
    }
    // The `favorites.dropZone` frame is the outline around a set with room (not the empty set's add box).
    dropZone.isHidden = !(dragging && room && !favorites.isEmpty)
    dropZone.frame = bounds.insetBy(dx: -3, dy: -3)
    if favorites.isEmpty {
      for tile in tiles.values { tile.removeFromSuperview() }
      tiles = [:]
      if reportedTile { reportHover() }
      slot.isHidden = true
      addBox.frame = CGRect(x: 0, y: 0, width: width, height: FavoriteGrid.tileHeight)
      addBox.dragging = dragging
      addBox.isDropTarget = isDropTarget
      addBox.needsLayout = true
      dropOutline.update(addBox.frame, in: bounds, color: shown.accent, lit: isDropTarget, appearance: effectiveAppearance)
      return
    }
    dropOutline.update(bounds.insetBy(dx: -3, dy: -3), in: bounds, color: shown.accent, lit: isDropTarget,
                       cornerRadius: Metrics.tabRowCornerRadius + 3, appearance: effectiveAppearance)
    let fitsFour = FavoriteGrid.fitsFourInARow(width: width)
    let places = FavoriteGrid.places(favorites: favorites.count, fitsFour: fitsFour)
    let showPlus = places > favorites.count && !shown.sidebarDragging && shown.editsFavorites && !shown.hidesAdd
    let shownColumns = FavoriteGrid.shownColumns(width: width)
    let frames = FavoriteGrid.frames(places: places, width: width, shownColumns: shownColumns)
    var seen = Set<UUID>()
    for (index, tab) in favorites.enumerated() {
      guard let tile = tiles[tab.id] else { continue }
      seen.insert(tab.id)
      let placeShown = FavoriteGrid.isShown(place: index, places: places, shownColumns: shownColumns)
      tile.isHidden = !placeShown
      if index < frames.count { LayerMotion.set(tile, frame: frames[index], animation: reorder) }
      tile.isPlaceholder = shown.placeholder == tab.id
      ViewAnchors.tag(tile, placeShown ? "applets.tile.\(index)" : "applets.tile.\(index).hidden")
      // A hidden tile has no badge (nor its E2E frame).
      tile.number = placeShown && numbered.contains(index) ? index + 1 : nil
      tile.look = Tile.Look(active: shown.activeFavorite == tab.id, dragging: shown.sidebarDragging, accent: shown.accent, plain: shown.plain)
      tile.needsLayout = true
    }
    for (id, tile) in tiles where !seen.contains(id) { tile.removeFromSuperview(); tiles[id] = nil }
    // A tile moved, went or was hidden under a still pointer: its card follows it, or goes.
    if reportedTile { reportHover() }
    slot.isHidden = !(showPlus && FavoriteGrid.isShown(place: favorites.count, places: places, shownColumns: shownColumns))
    if favorites.count < frames.count { slot.frame = frames[favorites.count] }
    slot.needsLayout = true
  }

  /// One favorite's tile.
  final class Tile: NSView {
    /// Enabled to an assistive app (`NSView`'s own answer reads as dimmed); it's never disabled.
    override func isAccessibilityEnabled() -> Bool { true }
    private let app: AppState
    let tab: BrowserTab
    private let workspace: Workspace
    private let chip = StillLayer()
    private let tint = StillLayer()
    private let emboss = Emboss()
    private let favicon: Favicon
    private var hovered = false
    private var tracking: NSTrackingArea?
    private var toolTip2: ToolTip?
    private let badge = NumberBadge()
    /// ⌥ held: the number ⌥ and it takes (1…6).
    var number: Int?
    /// The pointer came onto the tile (true) or left it: its set shows the page's card.
    var hoverChanged: ((Bool) -> Void)?
    /// What its set kept for it: the open favorite's, a drag going on (no hover), the tint's colour.
    struct Look: Equatable {
      var active = false
      var dragging = false
      var accent = NSColor.clear
      var plain: Plain?
    }
    /// Magic with nothing lending a colour, or a grey Personal theme (`Palette.plainGlassSelection`): the open tile is
    /// plain glass, as a page's pill (`Palette.neutralSelection`), the hovered one hover's glass.
    struct Plain: Equatable {
      var open: NSColor?
      var hover: NSColor
    }
    var look = Look()
    /// This tile is being dragged: its place shows it faded.
    var isPlaceholder = false { didSet { if isPlaceholder != oldValue { alphaValue = isPlaceholder ? 0.35 : 1 } } }
    private var mouseDownPoint: CGPoint?
    /// Lit (hovered or the open favorite) and a drag on, as last laid out: only a change of these eases the tint.
    private var shownLit: (lit: Bool, dragging: Bool)?

    init(app: AppState, tab: BrowserTab, workspace: Workspace) {
      self.app = app
      self.tab = tab
      self.workspace = workspace
      favicon = Favicon(app: app)
      super.init(frame: .zero)
      wantsLayer = true
      layerUsesCoreImageFilters = true
      for l in [chip, tint] { l.actions = ["backgroundColor": NSNull(), "cornerRadius": NSNull(), "bounds": NSNull(), "position": NSNull()] }
      layer?.addSublayer(emboss.shadow)
      layer?.addSublayer(chip)
      layer?.addSublayer(tint)
      layer?.addSublayer(emboss.light)
      favicon.tab = tab
      favicon.size = FaviconLoader.favoriteTileIconSize
      favicon.cornerRadius = 3.8
      addSubview(favicon)
      addSubview(badge)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      setAccessibilityLabel(tab.titleForTabRow)
      // A page's place in the sidebar, by its id as its row's is (`tabRow.<id>`), for clients outside the app.
      setAccessibilityIdentifier("appletTile.\(tab.id.uuidString)")
      // Its page's title; none while page previews are on and the page isn't on screen (its card shows the whole title),
      // as a page row's (`TabRow.titleTip`).
      toolTip2 = ToolTip(on: self, app: app, text: { [weak app, weak tab] in
        guard let app, let tab, !(app.preferences.pagePreviews && !app.runtime.visibleTabIDs.contains(tab.id)) else { return "" }
        return tab.titleForTabRow
      })
      Pointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let dark = ColorMath.isDark(appearance)
      let radius = Metrics.tabRowCornerRadius
      Shapes.fill(chip, bounds, radius: radius)
      chip.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.06 : 0.42).cgColor
      Shapes.fill(tint, bounds, radius: radius)
      let lit: CGFloat = look.active ? 0.28 : (hovered && !look.dragging ? 0.14 : 0)
      // `favoriteTint`: the accent in Magic, else Main's colour (the accent). Eased on `value: hovered || active` (and
      // the drag's own change, as before); a theme switch or a new accent gives the new colour at once.
      let now = (lit: hovered || look.active, dragging: look.dragging)
      let eases = shownLit.map { $0.lit != now.lit || $0.dragging != now.dragging } ?? false
      shownLit = now
      let fill: NSColor = lit == 0 ? .clear
        : look.plain.map { plain in look.active ? plain.open ?? .clear : plain.hover } ?? look.accent.opacity(lit)
      LayerMotion.replace(tint, "backgroundColor", to: fill.cgColor(in: appearance),
                              animation: eases ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil)
      emboss.update(rect: bounds, cornerRadius: radius, dark: dark, isOn: true)
      let icon = FaviconLoader.favoriteTileIconSize
      favicon.frame = CGRect(x: (bounds.width - icon) / 2, y: (bounds.height - icon) / 2, width: icon, height: icon)
      badge.isHidden = number == nil
      if let number {
        badge.show(number, inCornerOf: bounds)
        ViewAnchors.tag(badge, "applets.number.\(number)")
      }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // The hover look and the page's card.
      // Pointer action: page-hover-card
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // The hover look, and its set shows the page's card.
    // Pointer action: page-hover-card
    override func mouseEntered(with event: NSEvent) { hovered = true; needsLayout = true; hoverChanged?(true) }
    // The hover look, and its set takes the page's card away.
    // Pointer action: page-hover-card
    override func mouseExited(with event: NSEvent) { hovered = false; needsLayout = true; hoverChanged?(false) }
    private let press = PressBounce(scale: 0.95)
    /// The click that makes the window key also presses the tile, as a system button does since macOS 15
    /// (`allowsWindowActivationEvents`). That press never starts a drag.
    private var activatingPress: Int?  // the activating press's event number
    private var dragBlocked = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
      activatingPress = ActivatingPress.isActivating(in: window) ? event?.eventNumber : nil
      return true
    }
    // Pointer action: favorite-drag
    override func mouseDown(with event: NSEvent) {
      mouseDownPoint = convert(event.locationInWindow, from: nil)
      dragBlocked = activatingPress != nil && activatingPress == event.eventNumber  // only that press
      activatingPress = nil
      press.down(self)
    }
    // Pointer action: favorite-drag
    override func mouseDragged(with event: NSEvent) {
      press.dragged(event, in: self)
      guard !dragBlocked, let start = mouseDownPoint, !app.sidebar.isDragging else { return }
      let at = convert(event.locationInWindow, from: nil)
      if hypot(at.x - start.x, at.y - start.y) >= 10 {
        mouseDownPoint = nil
        press.up(self)
        app.dragController.beginFavoriteDrag(tab)
      }
    }
    // Pointer action: favorite-drag
    override func mouseUp(with event: NSEvent) {
      press.up(self)
      guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      app.actions.goToFavorite(tab)
    }

    // Pointer action: favorite-menu
    override func menu(for event: NSEvent) -> NSMenu? {
      var items: [DewMenuItem] = []
      if app.actions.editsFavorites(in: workspace) {
        items.append(.button("Remove from Favorites", systemImage: "star.slash") { [app, tab, workspace] in app.actions.unfavorite(tab, otherwise: workspace) })
      }
      items.append(.button("Reload", systemImage: "arrow.clockwise", enabled: tab.liveState.hasBrowser) { [app, tab] in app.runtime.reload(tab) })
      items.append(.button("Free (unload)", systemImage: "bolt.fill", enabled: tab.liveState.hasBrowser) { [app, tab] in app.effects.unload(tab) })
      items.append(.divider)
      items.append(.button("Copy Link", systemImage: "link", enabled: tab.url != nil) { [tab] in
        guard let url = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
      })
      return Menus.menu(items)
    }
  }

  /// The dashed outline (`FavoriteDashedShape`): primary at 20 %, 1 pt, 3 on 3 off; solid at 32 % while hovered.
  class Dashed: NSView {
    /// Enabled to an assistive app (`NSView`'s own answer reads as dimmed); it's never disabled.
    override func isAccessibilityEnabled() -> Bool { true }
    var action: (() -> Void)?
    let outline = StillShapeLayer()
    var hovered = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      outline.fillColor = nil
      outline.lineWidth = 1
      outline.actions = ["path": NSNull(), "strokeColor": NSNull(), "lineDashPattern": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(outline)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      Pointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      outline.bounds = bounds
      outline.position = CGPoint(x: bounds.midX, y: bounds.midY)
      // The bouncy button's rest scale (0.9999) on the outline's own layer about the label's centre (the whole box):
      // Core Animation's filtering of it moves the dashes' edges by a level. Not while held
      // (the press is the view's then).
      let k = RestScaledWords.enabled && !press.isPressed ? RestScaledWords.restScale : 1
      outline.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
      outline.path = Shapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: Metrics.tabRowCornerRadius - 0.5)
      outline.strokeColor = NSColor.labelColor.opacity(hovered ? 0.32 : 0.2).cgColor(in: effectiveAppearance)
      outline.lineDashPattern = hovered ? nil : [3, 3]
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { hovered = true; ease() }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovered = false; ease() }

    private func ease() {
      let fade = CATransition()
      fade.duration = AnimationPolicy.app.enabled ? Motion.duration(0.1) : 0
      fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      layer?.add(fade, forKey: "dew.hover")
      needsLayout = true
    }

    /// `BouncyButtonStyle(scale: 0.95)`; the add box's 0.98.
    var press = PressBounce(scale: 0.95)
    /// The click that makes the window key also presses the box, as a system button does since macOS 15
    /// (`allowsWindowActivationEvents`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) { press.down(self) }
    // Pointer action: none — a button
    override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      press.up(self)
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
    /// VoiceOver's press: the click's action (without it the box had no action to VoiceOver).
    override func accessibilityPerformPress() -> Bool {
      guard let action else { return false }
      action()
      return true
    }
  }

  /// A free place (`FavoriteSlot`): "+", 13 pt, primary at 28 % (50 % hovered).
  final class Slot: Dashed {
    private let plus = StillLayer()

    override init(frame: NSRect) {
      super.init(frame: frame)
      layer?.addSublayer(plus)
      setAccessibilityLabel("Add a favorite")
      ViewAnchors.tag(self, "applets.slot.0")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
      super.layout()
      if let image = SymbolImages.image("plus", pointSize: 13, color: NSColor.labelColor.opacity(hovered ? 0.5 : 0.28),
                                       appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2) {
        image.apply(to: plus)
        plus.bounds = CGRect(origin: .zero, size: image.size)
        plus.position = CGPoint(x: bounds.midX, y: bounds.midY)
      }
    }
  }

  /// No favorite yet (`FavoriteAddBox`): "Add favorites +" over "or drag a page here to add it" (11 pt), the second line
  /// shortened, then gone, then only the "+", as it narrows; primary at 38 % (60 % hovered).
  final class AddBox: Dashed {
    /// A page this set can take is being dragged: the drop outline in the dashed box's place (the set's own layer draws it).
    var dragging = false
    var isDropTarget = false
    private let first = Label(labelWithString: "Add favorites")
    private let second = Label(labelWithString: "")
    private let plus = StillLayer()
    /// `DEW_RENDER=public`: the two lines drawn at the button's rest scale (`RestScaledWords`), the labels kept
    /// for their sizes and the box's name but not drawn.
    private let restWords = RestScaledWords.enabled ? [RestScaledWords(), RestScaledWords()] : []

    override init(frame: NSRect) {
      super.init(frame: frame)
      press = PressBounce(scale: 0.98)
      for words in restWords { layer?.addSublayer(words.layer) }
      if !restWords.isEmpty { first.alphaValue = 0; second.alphaValue = 0 }
      first.font = .systemFont(ofSize: 13)
      second.font = .systemFont(ofSize: 11)
      // The box reads the lines it shows as its name ("Add favorites, or drag a page here to add it"): no texts of
      // their own.
      first.setAccessibilityElement(false)
      second.setAccessibilityElement(false)
      addSubview(first)
      addSubview(second)
      layer?.addSublayer(plus)
      ViewAnchors.tag(self, "applets.add")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The lines it shows, as the last layout left them (only the "+" left: "Add favorites").
    override func accessibilityLabel() -> String? {
      let words = [first, second].filter { !$0.isHidden }.map(\.stringValue).filter { !$0.isEmpty }
      return words.isEmpty ? "Add favorites" : words.joined(separator: ", ")
    }

    override func layout() {
      super.layout()
      outline.isHidden = dragging
      let ink = NSColor.labelColor.opacity(hovered || isDropTarget ? 0.6 : 0.38)
      first.textColor = ink
      second.textColor = ink
      let plusImage = SymbolImages.image("plus", pointSize: 12, color: ink, appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
      let plusSize = plusImage?.size ?? .zero
      plus.contents = plusImage?.image
      plus.contentsScale = plusImage?.scale ?? 2
      let fs = first.intrinsicContentSize
      let addWidth = fs.width - 4 + 6 + plusSize.width
      // `ViewThatFits`: the longest that fits.
      var secondText: String?
      for candidate in ["or drag a page here to add it", "or drag a page here"] {
        second.stringValue = candidate
        if second.intrinsicContentSize.width - 4 <= bounds.width, addWidth <= bounds.width { secondText = candidate; break }
      }
      let showsAdd = addWidth <= bounds.width
      first.isHidden = !showsAdd
      second.isHidden = secondText == nil
      let lineGap: CGFloat = 1
      let ss = second.intrinsicContentSize
      let block = (showsAdd ? fs.height : plusSize.height) + (secondText != nil ? lineGap + ss.height : 0)
      // Every piece's origin on whole pixels (measured: the ＋ a pixel high, the second line a pixel left).
      let scale = window?.backingScaleFactor ?? 2
      var y = (bounds.height - block) / 2
      if showsAdd {
        let x = (bounds.width - addWidth) / 2
        first.frame = CGRect(x: x - 2, y: y, width: fs.width, height: fs.height)
        plus.frame = Pixel.centred(plusSize, on: CGPoint(x: x + fs.width - 4 + 6 + plusSize.width / 2, y: y + fs.height / 2), scale: scale)
        y += fs.height + lineGap
      } else {
        plus.frame = Pixel.centred(plusSize, on: CGPoint(x: bounds.midX, y: bounds.midY), scale: scale)
      }
      if secondText != nil {
        let x = Pixel.round((bounds.width - (ss.width - 4)) / 2, scale: scale)
        second.frame = CGRect(x: x - 2, y: y, width: ss.width, height: ss.height)
      }
      if restWords.count == 2 {
        // The words' own frames are the labels' minus their 2 pt padding; the button's label is the whole box.
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        for (words, (label, size)) in zip(restWords, [(first, CGFloat(13)), (second, CGFloat(11))]) {
          words.layer.isHidden = label.isHidden
          guard !label.isHidden else { continue }
          words.update(label.stringValue, size: size, color: ink, frame: label.frame.insetBy(dx: 2, dy: 0), centre: centre,
                       appearance: effectiveAppearance, scale: scale)
        }
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
      super.viewDidChangeBackingProperties()
      needsLayout = true
    }
  }
}
