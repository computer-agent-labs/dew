import AppKit
import DewCore

/// A workspace in the sidebar's bottom bar with the workspace row on, between the picker's button and the "+": the current
/// one, or one a step or two from it (`WorkspaceRing.around`). The row's tile at the row's size (`WorkspaceRowTile` drawn as
/// `WorkspaceRowIcon`, 28 pt), centered in a cell the corner buttons' size (`SidebarCornerButton.cell`) so the bar keeps one
/// line. A click goes to it, a page dropped on it moves there (its frame is `SidebarDropFrames.bottomBarWorkspaces`), it has
/// the tiles' menu, its name and keys in a tooltip above; it isn't dragged (its place follows the current workspace).
/// Pressed as a tile in the row is.
///
/// Agent hub's line at the end of the picker (`WorkspacePickerFooter`) is one too, drawn as the list's lines (`line`).
@MainActor
final class SidebarBottomWorkspaceButton: NSView {
  let workspace: Workspace
  private let app: AppState
  /// Steps from the current workspace (0: it is), left to right.
  var offset = 0 { didSet { if offset != oldValue { resetHover() } } }
  /// The tile's own box (`sidebar.bottomWorkspace.tile.<id>`): the row's 28 pt cell.
  private let tileBox = NSView()
  private let tile: WorkspaceRowTile
  private var tracking: NSTrackingArea?
  private var tip: ToolTip?
  private var mouseDownInside = false
  /// The frame last written to the drop frames (window, top-left), so a write happens only when it moved.
  private var registered: CGRect?
  private var registerQueued = false
  /// One of the picker's lines (icon and name, the chip as wide as the button): a click picks it as a row's tile does, and
  /// it takes no drop frame.
  private let line: Bool

  init(app: AppState, workspace: Workspace, line: Bool = false) {
    self.app = app
    self.workspace = workspace
    self.line = line
    tile = WorkspaceRowTile(app: app, controller: app.workspaceRow, workspace: workspace, rowAnchors: false)
    super.init(frame: .zero)
    wantsLayer = true
    tile.inBottomBar = true
    tile.pinnedListLine = line
    tileBox.wantsLayer = true
    tileBox.addSubview(tile)
    addSubview(tileBox)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    Pointer.button(self)
    refreshAccessibility()
    if line {
      ViewAnchors.tag(self, "workspaceRow.pinned.\(workspace.id.uuidString)")
      return
    }
    tip = ToolTip(on: self, app: app, side: .above) { [weak self] in
      guard let self else { return [] }
      return [DewToolTip(self.name, shortcut: WorkspaceRowSlots.keycaps(self.app, self.workspace))]
    }
    ViewAnchors.tag(self, "sidebar.bottomWorkspace.\(workspace.id.uuidString)")
    ViewAnchors.tag(tileBox, "sidebar.bottomWorkspace.tile.\(workspace.id.uuidString)")
    // The tour's way back rings the workspace to go back to.
    HintAnchors.tag(self, .homeWorkspaceTile, of: workspace.id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func stop() {
    tile.stop()
    tip?.dismiss()
    unregister()
  }

  /// No exit comes when the sidebar slides away from under a still pointer.
  func resetHover() { tile.bottomBarHovered = false }

  /// Nor when the picker closes under it.
  override func viewDidHide() {
    super.viewDidHide()
    resetHover()
  }

  /// Its name and what its tile's mark says (`SidebarBottomWorkspaceButton.accessibilityLabel`): Agents' ✋ (an agent
  /// waits on the person) or its working state, else unread; and whether it's the current workspace.
  /// Its tooltip and label: the workspace's name.
  private var name: String { workspace.displayTitle }

  func refreshAccessibility() {
    var parts = [name]
    if workspace.agentsNeedYou { parts.append("an agent needs you") }
    if workspace.isAgents, !workspace.isGrayedOut { parts.append("working") }
    if workspace.showBadge, !workspace.agentsNeedYou { parts.append("unread") }
    setAccessibilityLabel(parts.joined(separator: ", "))
    let selected = workspace === app.currentWorkspace
    if isAccessibilitySelected() != selected { setAccessibilitySelected(selected) }
  }

  override func layout() {
    super.layout()
    if line {
      tileBox.frame = bounds
      tile.frame = tileBox.bounds
      return
    }
    let cell = WorkspaceRowSlots.cell
    // 28 pt centered in the 35 pt cell is 3.5 pt in. Across, the tile goes on the window's pixel grid (a half going
    // right): unsnapped, a glyph sat 0.35 px left of the reference capture. Down, it belongs where the unsnapped
    // frame is (measured: snapped, it went 0.6 px low), so only x is snapped.
    let centered = CGRect(x: (bounds.width - cell) / 2, y: (bounds.height - cell) / 2, width: cell, height: cell)
    tileBox.frame = CGRect(x: PixelSnap.snap(centered, in: self).minX, y: centered.minY, width: cell, height: cell)
    tile.frame = tileBox.bounds
    queueRegister()
  }

  // MARK: Hover, click, menu

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { tile.bottomBarHovered = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { tile.bottomBarHovered = false }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Every click inside is the button's: the tile inside only draws (it takes none in the bottom bar), so the box
  /// holding it would take the click, and AppKit would ask that box, not the button, whether a first click in a window
  /// that isn't key goes through. It doesn't, and with Dew behind another app the click only brought the window forward.
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    mouseDownInside = true
    tile.press.down()
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    tile.press.up()
    let inside = mouseDownInside && bounds.contains(convert(event.locationInWindow, from: nil))
    mouseDownInside = false
    if inside { activate() }
  }

  private func activate() {
    if line { app.workspaceRow.picked(workspace) } else { app.pickWorkspace(workspace) }
  }

  override func accessibilityPerformPress() -> Bool {
    activate()
    return true
  }

  // Pointer action: workspace-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    Menus.menu(WorkspaceMenu.items(for: workspace, app: app))
  }

  // MARK: Its drop frame (`SidebarDropFrames.bottomBarWorkspaces`; window top-left)

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { unregister() } else { queueRegister() }
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    // Moved without a new size, the tile snaps to the pixels again (`PixelSnap` depends on where it is).
    if moved { needsLayout = true }
    queueRegister()
  }

  /// On the next turn, outside layout: the frame it's at then, written only when it moved (the sidebar's own frame moves
  /// it too).
  private func queueRegister() {
    guard !registerQueued else { return }
    registerQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.registerQueued = false
      self.register()
    }
  }

  private func register() {
    guard !line else { return }
    guard let window, let content = window.contentView, !isHidden, superview != nil else { return unregister() }
    let w = convert(bounds, to: nil)
    let frame = CGRect(x: w.minX, y: content.bounds.height - w.maxY, width: w.width, height: w.height)
    guard frame != registered else { return }
    registered = frame
    app.sidebar.dropFrames.bottomBarWorkspaces[workspace.id] = frame
  }

  private func unregister() {
    guard registered != nil else { return }
    registered = nil
    app.sidebar.dropFrames.bottomBarWorkspaces[workspace.id] = nil
  }

  override var isHidden: Bool {
    didSet { if isHidden != oldValue { if isHidden { unregister() } else { queueRegister() } } }
  }
}

extension HintAnchorID {
  /// The tip anchor a special workspace's button or tile carries (the Agents hub), nil for others.
  @MainActor
  static func specialButton(of workspace: Workspace) -> HintAnchorID? {
    workspace.isAgents ? .agentsHubButton : nil
  }
}
