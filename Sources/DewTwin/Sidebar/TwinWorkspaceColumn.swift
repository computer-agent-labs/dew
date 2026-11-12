import AppKit
import DewCore

/// The workspace column (SidebarView.swift's `WorkspaceListView`, `WorkspaceTileButton`, Rows/WorkspaceViews.swift's
/// `WorkspaceTileView`, in AppKit): a 38 pt tile per workspace in a 44 pt pitch, the special ones pinned at the bottom
/// (7 pt above it). A tile: a 10 pt continuous corner filled with raspberry at 25 % (incognito's white) while it's the
/// current workspace, else the frame's highlight while hovered; the workspace's icon at 18 pt medium, centred. A click goes
/// to the workspace.
///
/// Not built yet: the "+" tile, image and symbol icons, the corner badges, the number badges, the pressed-in look of a
/// workspace shown in another window, the badge glow, drag and drop, scrolling, tooltips, the bouncy press (`TwinStub`).
@MainActor
final class TwinWorkspaceColumn: NSView {
  private let app: AppState
  private var tiles: [UUID: Tile] = [:]
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.app.library.visibleWorkspaces.map(\.id)
      _ = self.app.currentWorkspace?.id
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let visible = app.library.visibleWorkspaces
    let regular = visible.filter { !$0.isSpecial }
    let special = visible.filter(\.isSpecial)
    var seen = Set<UUID>()
    func place(_ ws: Workspace, y: CGFloat) {
      let tile = tiles[ws.id] ?? {
        let tile = Tile(app: app, workspace: ws)
        tiles[ws.id] = tile
        addSubview(tile)
        return tile
      }()
      seen.insert(ws.id)
      tile.frame = CGRect(x: 3, y: y, width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
      tile.needsLayout = true
    }
    // Each tile has 3 pt of padding around its 38 pt (the 44 pt pitch); the column starts 3 pt up.
    var y: CGFloat = 0
    for ws in regular {
      place(ws, y: y)
      y += Metrics.workspaceTilePitch
    }
    TwinStub.notBuilt("new workspace tile")
    var bottom = bounds.height - 7
    for ws in special.reversed() {
      bottom -= Metrics.workspaceTilePitch
      place(ws, y: bottom + 3)
    }
    for (id, tile) in tiles where !seen.contains(id) {
      tile.removeFromSuperview()
      tiles[id] = nil
    }
  }

  /// One workspace's tile.
  final class Tile: NSView {
    private let app: AppState
    let workspace: Workspace
    private let fill = CAShapeLayer()
    private let icon = NSTextField(labelWithString: "")
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var observation: TwinObservation?

    init(app: AppState, workspace: Workspace) {
      self.app = app
      self.workspace = workspace
      super.init(frame: .zero)
      wantsLayer = true
      fill.actions = ["path": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]
      layer?.addSublayer(fill)
      icon.font = .systemFont(ofSize: 18, weight: .medium)
      icon.alignment = .center
      addSubview(icon)
      setAccessibilityRole(.button)
      setAccessibilityLabel(workspace.displayTitle)
      observation = TwinObservation(read: { [weak self] in
        guard let self else { return }
        _ = self.workspace.workspaceIcon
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
      let color = selected || dropTarget ? (app.palette.neutralSelection?.tile ?? app.palette.accentComplement.opacity(0.25))
        : app.palette.frameHighlight
      fill.frame = bounds
      fill.path = TwinShapes.continuous(bounds, radius: 10)
      fill.fillColor = color.cgColor(in: appearance)
      fill.opacity = selected || dropTarget || hovered ? 1 : 0
      switch workspace.workspaceIcon {
      case .symbolOrEmoji(let text) where NSImage(systemSymbolName: text, accessibilityDescription: nil) == nil:
        icon.stringValue = text
      default:
        icon.stringValue = ""
        TwinStub.notBuilt("workspace tile symbol and image icons")
      }
      let size = icon.intrinsicContentSize
      icon.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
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

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      app.actions.goToWorkspace(workspace)
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }
}
