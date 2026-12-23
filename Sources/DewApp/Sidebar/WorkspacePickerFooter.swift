import AppKit
import DewCore

/// The end of the workspace picker, past a hairline under its list: Agent hub's line (its ✋ and its working look, as its
/// tile's), then "Show gallery view", which opens the Workspaces sheet. Both drawn as the list's lines are. The strip's
/// picker has them over its corner buttons (`StripWorkspaceRowFooter`).
@MainActor
final class WorkspacePickerFooter: NSView {
  /// From the footer's top to its lines: the hairline in the middle of it.
  private static let rule: CGFloat = 9
  private let app: AppState
  private let hairline = StillLayer()
  private let gallery: GalleryLine
  private var agents: SidebarBottomWorkspaceButton?
  private var observation: StateObservation?
  /// A line came or went: the picker's height follows.
  var heightChanged: (() -> Void)?
  var height: CGFloat { Self.rule + (agents == nil ? 1 : 2) * WorkspaceGridPlan.listPitch }
  /// The least width "Show gallery view" shows whole at.
  static var fittingWidth: CGFloat { 2 * WorkspaceGridPlan.listEdge + GalleryLine.fittingWidth }

  init(app: AppState) {
    self.app = app
    gallery = GalleryLine(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    hairline.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(hairline)
    addSubview(gallery)
    observation = StateObservation(value: { [weak self] in self?.hub()?.id }, changed: { [weak self] _ in
      guard let self else { return }
      let was = self.height
      self.sync()
      if self.height != was { self.heightChanged?() }
    })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func stop() {
    observation?.cancel()
    agents?.stop()
  }

  private func hub() -> Workspace? { app.drawnWorkspaces.first(where: \.isAgents) }

  private func sync() {
    let hub = hub()
    if agents?.workspace !== hub {
      agents?.stop()
      agents?.removeFromSuperview()
      agents = hub.map { SidebarBottomWorkspaceButton(app: app, workspace: $0, line: true) }
      if let agents { addSubview(agents) }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let b = bounds
    let edge = WorkspaceGridPlan.listEdge, pitch = WorkspaceGridPlan.listPitch
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let scale = window?.backingScaleFactor ?? 2
    hairline.frame = CGRect(x: edge + 6, y: floor(Self.rule / 2 * scale) / scale, width: max(0, b.width - 2 * (edge + 6)), height: 1 / scale)
    hairline.backgroundColor = NSColor.line.cgColor(in: effectiveAppearance)
    CATransaction.commit()
    var line = CGRect(x: edge, y: Self.rule, width: max(0, b.width - 2 * edge), height: pitch)
    if let agents {
      agents.frame = line
      agents.refreshAccessibility()
      line.origin.y += pitch
    }
    gallery.frame = line
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// The picker's last line: a row of cards and "Show gallery view", drawn as the list's lines are. A click closes the
/// picker and opens the Workspaces sheet.
@MainActor
private final class GalleryLine: NSView {
  private let app: AppState
  private let chip = StillLayer()
  private let glyph = SpringGlyph()
  private let name = CATextLayer()
  private var tracking: NSTrackingArea?
  private var hovering = false { didSet { if hovering != oldValue { needsLayout = true } } }
  private static let title = "Show gallery view"
  /// From the name to the line's end.
  private static let trailing: CGFloat = 8
  private static var font: NSFont { DewType.font(WorkspaceRowSlots.listNameSize, weight: .medium) }
  private static var nameX: CGFloat { WorkspaceGridPlan.listCell + 4 }
  static var fittingWidth: CGFloat { nameX + ceil(NSAttributedString(string: title, attributes: [.font: font]).size().width) + trailing }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    chip.actions = ["backgroundColor": NSNull(), "cornerRadius": NSNull(), "opacity": NSNull()]
    name.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
    name.truncationMode = .end
    layer?.addSublayer(chip)
    layer?.addSublayer(glyph.layer)
    layer?.addSublayer(name)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityLabel(Self.title)
    Pointer.button(self)
    ViewAnchors.tag(self, "workspaceRow.gallery")
    DewType.observe(self) { [weak self] in self?.needsLayout = true }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let side = WorkspaceGridPlan.listCell
    let cell = CGRect(x: 0, y: (bounds.height - side) / 2, width: bounds.width, height: side)
    Shapes.fill(chip, cell, radius: WorkspaceRowSlots.cellRadius)
    chip.backgroundColor = app.palette.frameHighlight.cgColor(in: appearance)
    chip.opacity = hovering ? 1 : 0
    // The size Dew's own glyphs are in the list, in the lines' icon box.
    let size = 24 * WorkspaceRowSlots.listIconSize / 18
    let place = CGRect(x: (side - size) / 2, y: cell.midY - size / 2, width: size, height: size)
    glyph.show(.galleryCards, open: hovering, frame: place, color: .textSecondary, appearance: appearance, scale: scale, host: self)
    let font = Self.font
    name.contentsScale = scale
    name.string = NSAttributedString(string: Self.title, attributes: [.font: font, .foregroundColor: NSColor.textPrimary.cgColor(in: appearance)])
    let height = ceil(font.ascender - font.descender + font.leading)
    let y = ((cell.midY - height / 2) * scale).rounded() / scale
    name.frame = CGRect(x: Self.nameX, y: y, width: max(0, cell.maxX - Self.trailing - Self.nameX), height: height)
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

  override func viewDidHide() {
    super.viewDidHide()
    hovering = false
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { glyph.stop() }
    needsLayout = true
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    open()
  }

  override func accessibilityPerformPress() -> Bool {
    open()
    return true
  }

  private func open() {
    hovering = false
    app.workspaceRow.dismiss()
    app.commandSystem?.env.run(.showAllWorkspaces)
  }
}
