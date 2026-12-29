import AppKit
import DewCore

/// Attaches the two pages on screen, or detaches them: a small button on the gutter between them, just under the split
/// screen's handle. The handle itself only ever resizes, and never turns into this.
///
/// It comes in while the pointer rests on the handle, and stays while it's on the button, never by itself. Its icon
/// (`PairGlyph`) leans towards what a click does while the pointer is on it, and its tooltip says it. Lit in the accent
/// while the pages are attached. A press that moves is the handle's: it resizes the pages.
@MainActor
final class PairButton: NSView {
  static let anchor = "split.attachPages"
  static let attachWords = "Attach pages"
  static let detachWords = "Detach pages"
  /// How long it stays once the pointer has left, so the way from the handle to it is an easy one.
  static let linger: TimeInterval = 0.22
  /// How far a press may move and still be a click, as on the handle.
  private static let clickSlop: CGFloat = 3
  private static let spring = Animation.spring(response: 0.3, dampingFraction: 0.86)

  /// The two pages on screen, and whether they're attached. Nil: nothing to attach.
  struct Pair: Equatable {
    var main: UUID
    var side: UUID
    var attached: Bool

    @MainActor init?(_ app: AppState) {
      guard let workspace = app.currentWorkspace, !workspace.isAgents, app.splitScreenShowsSideTab, !app.rightPanel.showHover,
            !app.buttonEditing.isEditing, let main = workspace.primaryTab, main === app.mainPaneTab, let side = workspace.secondaryTab
      else { return nil }
      // (A chat's page beside it isn't attached by hand, and can't be let go here: `drawnSide`.)
      let attached = workspace.drawnSide(of: main) === side
      guard attached || app.actions.canAttach(side, to: main) else { return nil }
      self.main = main.id
      self.side = side.id
      self.attached = attached
    }
  }

  private let app: AppState
  /// The handle over it: rested on, the button comes in; a press on the button that moves is its drag.
  private weak var handle: SplitHandle?
  private let card: EmbossedCard
  private let glyph = PairGlyph()
  private let press = WorkspaceRowPress()
  private var tip: ToolTip?
  private var tracking: NSTrackingArea?
  private var observation: StateObservation?

  private var pair: Pair?
  /// Something else has the pointer (a page dragged in the sidebar, a dialog). Read outside layout.
  private var blocked = false
  /// The accent and the ink on it, read outside layout.
  private var accent: (fill: NSColor, ink: NSColor)
  private var handleHovered = false
  private var handleDragged = false
  private var hovering = false
  /// Where a press on it started (window x).
  private var pressedAt: CGFloat?
  /// The press moved: the handle has it.
  private var resizing = false
  /// Clicked under the pointer: its icon shows what the two are now, and leans again once the pointer comes back.
  private var clicked = false
  private var hideTurn = 0
  private(set) var shown = false
  /// The shell has the two cards side by side and at rest, with the handle's middle here (its top-left coordinates).
  private var middle: CGPoint?

  init(app: AppState, handle: SplitHandle) {
    self.app = app
    self.handle = handle
    card = EmbossedCard(app: app)
    accent = (app.palette.accent, HintInk.onAccentFill(app.palette))
    super.init(frame: .zero)
    wantsLayer = true
    layer?.opacity = 0
    isHidden = true
    card.stepsUp = false
    card.liveGlass = true
    card.cornerRadius = 8
    card.washMotion = Animation.easeOut(duration: 0.15)
    addSubview(card)
    glyph.layer.zPosition = 2
    layer?.addSublayer(glyph.layer)
    setAccessibilityElement(false)
    setAccessibilityRole(.checkBox)
    setAccessibilityLabel(Self.attachWords)
    setAccessibilityIdentifier(Self.anchor)
    ViewAnchors.tag(self, Self.anchor)
    Pointer.button(self) { [weak self] in self?.shown ?? false }
    let tip = ToolTip(on: self, app: app, text: { [weak self] in self?.pair?.attached == true ? Self.detachWords : Self.attachWords })
    tip.hiddenWhen = { [weak self] in !(self?.shown ?? false) }
    self.tip = tip
    press.changed = { [weak self] pressed in self?.pressChanged(pressed) }
    handle.onHover = { [weak self] on in
      self?.handleHovered = on
      self?.update()
    }
    handle.onDrag = { [weak self] on in
      self?.handleDragged = on
      self?.update()
    }
    observation = StateObservation(value: { [weak self] () -> Reads in
      var reads = Reads()
      guard let app = self?.app else { return reads }
      reads.add(Pair(app))
      reads.add(app.palette.accent)
      reads.add(HintInk.onAccentFill(app.palette))
      reads.add(app.layout.isDraggingSidebarItem)
      reads.add(app.isAnyModalShowing)
      return reads
    }, changed: { [weak self] _ in self?.read() })
    read()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  /// The first click into a window that isn't key presses it.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { shown && frame.contains(point) ? self : nil }

  // MARK: Where and when

  /// Places it under the handle whose middle is `middle`; nil while the two cards aren't side by side at rest (one slides in
  /// or out, the two trade places, a Peek is over them): then it goes at once.
  func place(under middle: CGPoint?, motion: Animation?) {
    let was = self.middle
    self.middle = middle
    if let middle { LayerMotion.set(self, frame: rect(middle), animation: was == nil ? nil : motion) }
    if (was == nil) != (middle == nil) { update(atOnce: middle == nil) }
  }

  /// Its frame: centered on the gutter, a small gap under the handle.
  private func rect(_ middle: CGPoint) -> CGRect {
    let height = DewType.height(28)
    let rect = CGRect(x: middle.x - height / 2, y: middle.y + 31, width: height, height: height)
    return superview.map { PixelSnap.snap(rect, in: $0) } ?? rect
  }

  private func read() {
    pair = Pair(app)
    blocked = app.layout.isDraggingSidebarItem || app.isAnyModalShowing
    accent = (app.palette.accent, HintInk.onAccentFill(app.palette))
    setAccessibilityValue(NSNumber(value: pair?.attached == true))
    needsLayout = true
    update()
  }

  private var available: Bool { pair != nil && middle != nil && !blocked }

  private var wanted: Bool {
    available && !handleDragged && (handleHovered || hovering || pressedAt != nil)
  }

  /// Shows or hides it for what holds now: in at once, out after a moment (`linger`), so the pointer can cross to it.
  private func update(atOnce: Bool = false) {
    hideTurn &+= 1
    if wanted { return show(true) }
    guard shown else { return }
    if atOnce || !available || handleDragged { return show(false) }
    let turn = hideTurn
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger) { [weak self] in
      guard let self, self.hideTurn == turn, !self.wanted else { return }
      self.show(false)
    }
  }

  private func show(_ show: Bool) {
    guard show != shown, let layer else { return }
    shown = show
    setAccessibilityElement(show)
    let motion = AnimationPolicy.app(show ? Self.spring : .easeOut(duration: 0.15))
    if show {
      if isHidden {
        if let middle { LayerMotion.set(self, frame: rect(middle), animation: nil) }
        needsLayout = true
        layer.transform = Motion.reduceMotion ? CATransform3DIdentity : small
      }
      isHidden = false
      LayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: CATransform3DIdentity), animation: motion)
    } else {
      setHovering(false)
      LayerMotion.after(motion, on: layer) { [weak self] in
        self?.hideIfGone()
      }
    }
    LayerMotion.set(layer, "opacity", to: show ? 1 : 0, animation: motion)
    Pointer.refresh(self)
  }

  /// Faded out, it's hidden. Not under a press that has become the handle's drag: the press's events come here.
  private func hideIfGone() {
    if !shown, pressedAt == nil { isHidden = true }
  }

  /// Nine tenths of its size, about its middle: where it comes in from.
  private var small: CATransform3D {
    guard let layer else { return CATransform3DIdentity }
    let dx = bounds.width * (0.5 - layer.anchorPoint.x), dy = bounds.height * (0.5 - layer.anchorPoint.y)
    var t = CATransform3DMakeTranslation(dx, dy, 0)
    t = CATransform3DScale(t, 0.9, 0.9, 1)
    return CATransform3DTranslate(t, -dx, -dy, 0)
  }

  // MARK: Look

  override func layout() {
    super.layout()
    let attached = pair?.attached == true
    card.frame = bounds
    // color: nothing over the glass, a clear the wash fades from
    card.washColor = attached ? accent.fill : hovering ? app.palette.levels.background3Glass : accent.fill.withAlphaComponent(0)
    let ink = attached ? accent.ink : NSColor.textPrimary
    let icon = DewType.icon(PairGlyph.side)
    glyph.place(CGRect(x: (bounds.width - icon) / 2, y: (bounds.height - icon) / 2, width: icon, height: icon), color: ink,
                appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
    glyph.show(attached: attached, leaning: hovering && !clicked, moving: shown)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// Pressed: down half a point right and one down with its emboss flat; let go, back on the press's spring.
  private func pressChanged(_ pressed: Bool) {
    card.embossed = !pressed
    guard let layer else { return }
    let t = pressed ? CATransform3DMakeTranslation(0.5, 1, 0) : CATransform3DIdentity
    LayerMotion.replace(layer, "sublayerTransform", to: NSValue(caTransform3D: t), animation: WorkspaceRowPress.motion)
  }

  // MARK: Pointer

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { if shown { setHovering(true) } }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { setHovering(false) }

  private func setHovering(_ on: Bool) {
    guard on != hovering else { return }
    hovering = on
    if on { clicked = false }
    needsLayout = true
    // It lies over the pages' edges: they don't hover under it. A turn later: this can run in the root's layout pass.
    app.pointerOnPairButton = on
    DispatchQueue.main.async { [weak app] in app?.updateMouseShield() }
    update()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { setHovering(false) }
  }

  // Pointer action: pair-button
  override func mouseDown(with event: NSEvent) {
    guard shown else { return }
    pressedAt = event.locationInWindow.x
    press.down()
  }

  // Pointer action: split-resize
  override func mouseDragged(with event: NSEvent) {
    guard let pressedAt, let handle else { return }
    if !resizing {
      guard abs(event.locationInWindow.x - pressedAt) >= Self.clickSlop else { return }
      resizing = true
      press.up()
      handle.grab(at: pressedAt)
    }
    handle.mouseDragged(with: event)
  }

  // Pointer action: pair-button
  override func mouseUp(with event: NSEvent) {
    guard pressedAt != nil else { return }
    pressedAt = nil
    if resizing {
      resizing = false
      handle?.mouseUp(with: event)
      update()
      return hideIfGone()
    }
    press.up()
    if bounds.contains(convert(event.locationInWindow, from: nil)) { toggle() }
    update()
  }

  override func accessibilityPerformPress() -> Bool {
    guard shown else { return false }
    toggle()
    return true
  }

  /// Attaches the two pages, or detaches them. Both stay on screen where they are.
  private func toggle() {
    guard let pair, let workspace = app.currentWorkspace, let main = workspace.primaryTab, main.id == pair.main,
          let side = workspace.secondaryTab, side.id == pair.side else { return }
    clicked = true
    needsLayout = true
    if pair.attached { app.actions.detach(side) } else { app.actions.attach(side, to: main) }
    app.refreshDisplayedTabs()
  }
}
