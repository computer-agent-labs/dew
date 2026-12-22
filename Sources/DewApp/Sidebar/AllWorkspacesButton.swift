import AppKit
import DewCore

/// The All workspaces tile (Sidebar/SidebarView.swift's `AllWorkspacesButton`, in AppKit): the workspace column's last
/// tile, or (`compact`, a quarter bigger than the workspace row's 28 pt cells: `SidebarCornerButton`) the sidebar's
/// bottom-left corner with the workspace row on. A click opens the Workspaces sheet (`showAllWorkspaces`); in the
/// sidebar's corner, the workspace picker (`opensPicker`), whose last line opens the sheet. Quiet at rest as "+" is (the box at 50 %); on the
/// frame's hover chip under the pointer (not during a drag) and while the sheet is up in this window (the key one), the
/// box at full ink with its lid up (`ClutterBoxGlyph`, 25 pt compact, else 22). The press bounce of a workspace tile,
/// the pointing hand, "All workspaces" with its keys in a tooltip on its right.
@MainActor
final class AllWorkspacesButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  /// Enabled to an assistive app (`NSView`'s own answer reads as dimmed); it's never disabled.
  override func isAccessibilityEnabled() -> Bool { true }
  private let app: AppState
  let compact: Bool
  /// The sidebar's corner opening the picker (`Sidebar.syncCornerPicker`), not the Workspaces sheet.
  var opensPicker = false {
    didSet {
      guard opensPicker != oldValue else { return }
      refresh()
    }
  }
  private var label: String { opensPicker ? "Workspaces" : "All workspaces" }
  private let chip = StillLayer()
  private let glyph = ClutterBoxGlyph()
  /// Agent hub's ✋ over the picker's box, where its tile has it (`needsYou`).
  private let hand = StillLayer()
  /// Tips' workspaces while the picker is closed (`.workspaceRow`): a view of its own, since a view holds one tag and this
  /// one's is `.allWorkspacesButton`.
  private let pickerSpot = HintAnchorSpot()
  /// Short hover-intent wait before popping the box lid open and hopping its items on hover.
  private let hoverIntent = HoverIntent(delay: HoverIntentTiming.reaction)
  private var hovering = false {
    didSet {
      guard hovering != oldValue else { return }
      hoverIntent.setHovering(hovering && !shown.dragging && window != nil && !isHiddenOrHasHiddenAncestor)
      needsLayout = true
    }
  }
  private var tracking: NSTrackingArea?
  private let press = PressBounce.workspace
  private var tip: ToolTip?
  private var observation: StateObservation?

  /// What it shows, read under observation (never in `layout`).
  private struct Shown: Equatable {
    /// The Workspaces sheet is up in this window.
    var isOpen = false
    /// It opens the picker, which isn't open: Tips point at the workspaces from it.
    var standsForPicker = false
    var dragging = false
    var frameHighlight: NSColor = .clear
    /// An agent waits on the person and nothing else in the bar says so: the picker's box has the ✋ of Agent hub, which is
    /// a line in the picker. Not with the picker open or the hub in front (its line, its tile there have it).
    var needsYou = false
    var accentIcon: NSColor = .clear
    var background: NSColor = .clear
    /// Beat 1 highlight / "Show me" press cue while the walkthrough points at this box.
    var tourCue: HintSystem.WorkspaceTitleCue?
  }
  private var shown = Shown()

  /// Its square: the corner's 35 pt (`compact`, `SidebarCornerButton.cell`), else a workspace tile's 38 pt.
  var side: CGFloat { compact ? SidebarCornerButton.cell : Metrics.workspaceTileSize }

  init(app: AppState, compact: Bool) {
    self.app = app
    self.compact = compact
    super.init(frame: .zero)
    wantsLayer = true
    hoverIntent.onChange = { [weak self] _ in self?.needsLayout = true }
    chip.actions = ["backgroundColor": NSNull(), "cornerRadius": NSNull(), "opacity": NSNull()]
    layer?.addSublayer(chip)
    layer?.addSublayer(glyph.layer)
    hand.isHidden = true
    layer?.addSublayer(hand)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityLabel("All workspaces")
    Pointer.button(self)
    tip = ToolTip(on: self, app: app, side: .trailing) { [weak self] in
      guard let self else { return [] }
      if self.opensPicker { return self.shown.isOpen ? [] : [DewToolTip(self.label)] }
      return [DewToolTip(self.label, shortcut: self.app.keycaps(.showAllWorkspaces))]
    }
    observation = StateObservation(value: { [weak self] in self?.read() ?? Shown() }, changed: { [weak self] _ in self?.refresh() })
    shown = read()
    ViewAnchors.tag(self, "sidebar.allWorkspaces")
    // Tips' "See every workspace", "Your workspaces" and Agent hub's point at it.
    HintAnchors.tag(self, .allWorkspacesButton)
    addSubview(pickerSpot)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func refresh() {
    let wasPressed = shown.tourCue == .clickPress
    shown = read()
    let isPressed = shown.tourCue == .clickPress
    if wasPressed != isPressed {
      if isPressed { press.down(self) } else { press.up(self) }
    }
    setAccessibilityLabel(shown.needsYou ? "\(label), an agent needs you" : label)
    HintAnchors.tag(pickerSpot, .workspaceRow, when: shown.standsForPicker)
    needsLayout = true
  }

  private func read() -> Shown {
    // Read every input regardless of `opensPicker` so `StateObservation` keeps watching when the mode flips.
    let picker = app.workspaceRow.isVisible
    let sheet = app.isKeyWindow && app.commandSystem?.env.modals.modal == .workspaceOverview
    let cue = app.hints?.tourCornerPickerCue(inWindow: app.window?.windowNumber)
    return Shown(isOpen: opensPicker ? picker : sheet, standsForPicker: opensPicker && !app.workspaceRow.isInteractive,
                 dragging: app.sidebar.isDragging, frameHighlight: app.palette.frameHighlight,
                 needsYou: opensPicker && !picker && app.library.needsYouAgentThreadCount > 0 && app.currentWorkspace?.isAgents != true,
                 accentIcon: app.palette.accentIcon, background: app.palette.background,
                 tourCue: opensPicker ? cue : nil)
  }

  override func layout() {
    super.layout()
    pickerSpot.frame = bounds
    let appearance = effectiveAppearance
    let lit = (hovering && !shown.dragging) || shown.isOpen || shown.tourCue != nil
    Shapes.fill(chip, bounds, radius: compact ? SidebarCornerButton.radius : 10)
    chip.backgroundColor = shown.frameHighlight.cgColor(in: appearance)
    chip.opacity = lit ? 1 : 0
    // A box stuffed with pages, its lid up on the pile: lit, the lid lifts and the pages hop.
    let size: CGFloat = compact ? 20 * SidebarCornerButton.scale : 22
    var place = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    if opensPicker { place = Self.pickerGlyph(in: bounds) }
    glyph.place(place, color: .textSecondary, appearance: appearance)
    glyph.layer.opacity = lit ? 1 : 0.5
    placeHand(appearance)
    hoverIntent.setHovering(hovering && !shown.dragging && window != nil && !isHiddenOrHasHiddenAncestor)
    glyph.set(open: (hoverIntent.isActive && hovering && !shown.dragging) || shown.isOpen || shown.tourCue != nil)
  }

  /// The box's square as the picker's button: 18 pt tall, its ink's middle on the cell's (the drawing sits low in its
  /// square), level with the "+".
  static func pickerGlyph(in cell: CGRect) -> CGRect {
    let ink = ClutterBoxGlyph.ink, k = 18 / ink.height
    return CGRect(x: cell.midX - ink.midX * k, y: cell.midY - (ink.midY + 1) * k, width: 24 * k, height: 24 * k)
  }

  /// The ✋ at the top trailing corner of the row's cell in the box's middle, as on a tile (`WorkspaceRowTile`).
  private func placeHand(_ appearance: NSAppearance) {
    let scale = window?.backingScaleFactor ?? 2
    let badge = shown.needsYou ? AgentsNeedYouBadge.image(accent: shown.accentIcon, ring: shown.background, appearance: appearance, scale: scale) : nil
    hand.isHidden = badge == nil
    hand.contents = badge?.image
    guard let badge else { return }
    let cell = WorkspaceRowSlots.cell
    hand.contentsScale = scale
    hand.frame = CGRect(x: bounds.midX + cell / 2 - (badge.size.width - 3), y: bounds.midY - cell / 2 - 3, width: badge.size.width, height: badge.size.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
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
  override func mouseEntered(with event: NSEvent) { hovering = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false }

  /// Not hovered any more (its sidebar hid under the pointer: a hidden view's area gets no exit).
  func resetHover() { hovering = false }

  override func viewDidHide() {
    super.viewDidHide()
    hovering = false
    hoverIntent.reset()
    if press.isPressed { press.up(self) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      hovering = false
      hoverIntent.reset()
      if press.isPressed { press.up(self) }
    }
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { press.down(self) }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    press.up(self)
    guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    open()
  }

  private func open() {
    if opensPicker {
      let opens = !app.workspaceRow.isPinned
      app.workspaceRow.iconClicked()
      if opens { app.actions.hints.signal(.workspacePickerOpened) }
    } else {
      app.commandSystem?.env.run(.showAllWorkspaces)
    }
  }

  override func accessibilityPerformPress() -> Bool {
    open()
    return true
  }
}
