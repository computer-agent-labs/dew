import AppKit
import DewCore

/// The previews a dragged workspace tile and a dragged applet hang from the cursor with (Sidebar/DragController+SwiftUI.swift's
/// `.workspace` and `.applet` cases, Rows/WorkspaceViews.swift's `WorkspaceDragPreviewView` and AppletsSectionView.swift's
/// `AppletDragPreviewView`, in AppKit), for the drag panel (`DragPreviewPanel.show`): each is the panel's whole size with its
/// tile centred in it, as the panel's hosting view centred today's.
@MainActor
enum TwinGroup2DragPreviews {
  struct Preview {
    let view: NSView
    let size: CGSize
    let cursorOffsetFromTop: CGFloat
  }

  /// A workspace tile: the column's tile, picked (38 pt), in a 190 × 175 panel, 18 pt under the cursor's top.
  static func workspace(_ workspace: Workspace, app: AppState) -> Preview {
    let size = CGSize(width: max(Metrics.workspaceTileSize + 20, 190), height: 175)
    return Preview(view: TwinWorkspaceDragPreview(app: app, workspace: workspace, panel: size), size: size, cursorOffsetFromTop: 18)
  }

  /// An applet: its tile as wide as it is in the grid, 20 pt down, the panel 40 pt larger each way for its shadow.
  static func applet(_ tab: BrowserTab, app: AppState) -> Preview {
    let applets = tab.appletScope.map { app.library.applets(in: $0) } ?? []
    let place = applets.firstIndex(of: tab) ?? 0
    let width = app.sidebar.dropFrames.applets.map { section -> CGFloat in
      let places = AppletGrid.places(applets: applets.count, width: section.width)
      return AppletGrid.frames(places: places, width: section.width).dropFirst(place).first?.width ?? 72
    } ?? 72
    let size = CGSize(width: width + 40, height: AppletGrid.tileHeight + 40)
    return Preview(view: TwinAppletDragPreview(app: app, tab: tab, width: width, panel: size), size: size,
                   cursorOffsetFromTop: 20 + AppletGrid.tileHeight / 2)
  }
}

/// `WorkspaceTileView(isSelected: true)` at 38 pt: the selection's tile colour (r10), the unread glow in the accent, the
/// icon (18 pt medium in a 24 pt box, images r5), the corner badge at full ink with the bolt's glow.
@MainActor
final class TwinWorkspaceDragPreview: NSView {
  private let app: AppState
  private let workspace: Workspace
  private let tile: CGRect
  private let fill = TwinStillShapeLayer()
  private let icon = TwinStillLayer()
  private let corner = TwinStillLayer()
  private let cornerGlow = TwinStillLayer()
  private let cornerHalo = TwinStillLayer()
  private var observation: TwinObservation?

  /// What the tile draws, read in its observation: `layout()` reads only this.
  private struct Shown: Equatable {
    var tile = NSColor.clear
    var accent = NSColor.clear
    var background = NSColor.clear
    var showBadge = false
    var placeholder = false
    var icon: WorkspaceIcon?
    var loaded: NSImage?
    var isPrivate = false
    var incognitoIcon = false
    var bolt = false

    init() {}

    @MainActor init(_ app: AppState, _ workspace: Workspace) {
      let palette = app.palette
      tile = palette.neutralSelection?.tile ?? palette.accentComplement.opacity(0.25)
      accent = palette.accent
      background = palette.background
      showBadge = workspace.showBadge
      let shown: WorkspaceIcon = placeholder ? .symbolOrEmoji("plus") : workspace.workspaceIcon
      icon = shown
      loaded = TwinWorkspaceIcon.loadedImage(shown)
      isPrivate = workspace.isPrivate
      incognitoIcon = workspace.icon == Workspace.incognitoIcon
    }
  }

  private var shown = Shown()

  init(app: AppState, workspace: Workspace, panel: CGSize) {
    self.app = app
    self.workspace = workspace
    let side = Metrics.workspaceTileSize
    tile = CGRect(x: (panel.width - side) / 2, y: (panel.height - side) / 2, width: side, height: side)
    super.init(frame: CGRect(origin: .zero, size: panel))
    wantsLayer = true
    for l in [fill, icon, cornerHalo, cornerGlow, corner] as [CALayer] {
      l.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "path": NSNull()]
      layer?.addSublayer(l)
    }
    shown = Shown(app, workspace)
    observation = TwinObservation(value: { [weak self] in self.map { Shown($0.app, $0.workspace) } ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = Shown(self.app, self.workspace)
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let palette = self.shown
    fill.frame = bounds
    fill.path = TwinShapes.continuous(tile, radius: 10)
    fill.fillColor = palette.tile.cgColor(in: appearance)
    fill.shadowColor = palette.accent.cgColor(in: appearance)
    fill.shadowOpacity = palette.showBadge ? 0.5 : 0
    fill.shadowRadius = 4
    fill.shadowOffset = .zero
    let placeholder = palette.placeholder
    let shown: WorkspaceIcon = palette.icon ?? .symbolOrEmoji("plus")
    if let drawn = TwinWorkspaceIcon.draw(shown, loaded: palette.loaded, color: placeholder ? palette.accent : nil, fontSize: 18, weight: placeholder ? .semibold : .medium, box: 24,
                                          imageCornerRadius: 5, maxGlyphWidth: 38, appearance: appearance, scale: scale) {
      icon.contents = drawn.image
      icon.contentsScale = scale
      icon.frame = drawn.frame.offsetBy(dx: tile.midX - 12, dy: tile.midY - 12)
    }
    // The badge 2 pt in from the icon box's top-right corner (12 pt box), full ink (picked); the bolt's glow (80 % r2, 30 % r5).
    let image: (image: CGImage, size: CGSize)?
    var glows = false
    if palette.isPrivate {
      image = palette.incognitoIcon ? nil
        : DewImage.nsImage(named: DewSymbol.incognito.rawValue).flatMap { TwinWorkspaceRowTile.tint($0, .labelColor, pointSize: 9, appearance: appearance, scale: scale) }
    } else if palette.bolt {
      image = TwinSymbols.image("bolt.fill", pointSize: 8, color: .labelColor, appearance: appearance, scale: scale).map { ($0.image, $0.size) }
      glows = true
    } else {
      image = nil
    }
    for l in [corner, cornerGlow, cornerHalo] { l.isHidden = image == nil }
    guard let image else { return }
    let box = CGRect(x: tile.maxX - 2 - 12, y: tile.minY + 2, width: 12, height: 12)
    for l in [corner, cornerGlow, cornerHalo] {
      l.contents = image.image
      l.contentsScale = scale
      l.bounds = CGRect(origin: .zero, size: image.size)
      l.position = CGPoint(x: box.midX, y: box.midY)
    }
    corner.shadowColor = palette.background.cgColor(in: appearance)
    corner.shadowOpacity = 1
    corner.shadowRadius = 1
    corner.shadowOffset = .zero
    for (l, radius, amount) in [(cornerGlow, CGFloat(2), Float(glows ? 0.8 : 0)), (cornerHalo, CGFloat(5), Float(glows ? 0.3 : 0))] {
      l.shadowColor = palette.accent.cgColor(in: appearance)
      l.shadowRadius = radius
      l.shadowOffset = .zero
      l.shadowOpacity = amount
    }
  }
}

/// `AppletDragPreviewView`: the applet's favicon (18 pt, r3.8) on its tile's surface (a light chip, white at 42 % / 6 %
/// dark, the applets' tint at 14 %, in the applets' emboss), as wide as in the grid, 20 pt down.
@MainActor
final class TwinAppletDragPreview: NSView {
  private let app: AppState
  private let tileFrame: CGRect
  private let chip = TwinStillShapeLayer()
  private let tint = TwinStillShapeLayer()
  private let emboss = TwinEmboss()
  private let favicon: TwinFavicon
  /// `appletTint`'s accent, kept from its observation: `layout()` reads only this.
  private var accent = NSColor.clear
  private var observation: TwinObservation?

  init(app: AppState, tab: BrowserTab, width: CGFloat, panel: CGSize) {
    self.app = app
    // The content (the tile 20 pt down) centred in the panel.
    let content = CGSize(width: width, height: AppletGrid.tileHeight + 20)
    let origin = CGPoint(x: (panel.width - content.width) / 2, y: (panel.height - content.height) / 2)
    tileFrame = CGRect(x: origin.x, y: origin.y + 20, width: width, height: AppletGrid.tileHeight)
    favicon = TwinFavicon(app: app)
    super.init(frame: CGRect(origin: .zero, size: panel))
    wantsLayer = true
    for l in [chip, tint] { l.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()] }
    layer?.addSublayer(emboss.shadow)
    layer?.addSublayer(chip)
    layer?.addSublayer(tint)
    layer?.addSublayer(emboss.light)
    favicon.tab = tab
    favicon.size = 18
    favicon.cornerRadius = 3.8
    addSubview(favicon)
    accent = app.palette.accent
    observation = TwinObservation(value: { [weak self] in self?.app.palette.accent }, changed: { [weak self] _ in
      guard let self else { return }
      self.accent = self.app.palette.accent
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let radius = Metrics.tabRowCornerRadius
    let path = TwinShapes.continuous(tileFrame, radius: radius)
    chip.frame = bounds
    chip.path = path
    chip.fillColor = NSColor.white.withAlphaComponent(dark ? 0.06 : 0.42).cgColor
    tint.frame = bounds
    tint.path = path
    // `appletTint`: the accent in Magic, else Main's colour (the accent).
    tint.fillColor = accent.opacity(0.14).cgColor(in: appearance)
    emboss.update(rect: tileFrame, cornerRadius: radius, dark: dark, isOn: true)
    favicon.frame = CGRect(x: tileFrame.midX - 9, y: tileFrame.midY - 9, width: 18, height: 18)
  }
}
