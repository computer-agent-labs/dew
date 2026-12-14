import AppKit
import DewCore

/// A notch hanging from the window's top edge, like a MacBook's, made of the window frame itself: the frame's desktop
/// picture (`MaxGlassFrameUnderlay`) under the theme's frame fill at the frame's glass opacity, or that fill solid when
/// the frame is solid or its picture can't show. Its sides flare into the edge on concave curves and its bottom corners
/// are continuous. The bar stays laid out even when its segments are hidden, so
/// revealing it never changes the page's frame.
@MainActor
final class StoplightIsland: NSView {
  private let app: AppState
  private let lights: TrafficLights
  private let openFrame: CGRect
  /// The notch's shape: everything in it is cut to the notch path.
  /// Flipped, as the notch path is: top-down.
  private let body = FlippedView()
  private let cut = CAShapeLayer()
  /// The frame's fill, as big as the window and placed where the window's is, so a gradient lines up with the frame's.
  private let fill = GlassFillView()
  /// The frame's desktop picture under the fill, for a glass frame.
  private let underlay = MaxGlassFrameUnderlay()
  private var look = FrameBackground.Look()
  private var lookObservation: StateObservation?
  private let dropShadow = CAShapeLayer()
  /// Where the shadow shows: only below the notch's bottom edge, never along its sides.
  private let shadowCut = CAShapeLayer()
  private let fade = OpacityTransition()
  private var pending: Task<Void, Never>?
  private var observation: StateObservation?

  init(app: AppState, lights: TrafficLights) {
    self.app = app
    self.lights = lights
    let size = lights.intrinsicContentSize
    let padding = Metrics.appMargin
    let center = (Metrics.topBarHeight + Metrics.appMargin) / 2 - Metrics.topBarRowLift
    // A little above the row's center, so the notch stays short.
    let lightsTop = center - size.height / 2 - Self.lift
    // From the top edge down to the lights' padding below them, plus a flare on each side.
    let flare = Self.flare
    openFrame = CGRect(x: TopBar.stoplightsInset - padding - flare, y: 0,
                       width: size.width + 2 * (padding + flare), height: lightsTop + size.height + padding)
    super.init(frame: openFrame)
    wantsLayer = true
    isHidden = true
    // Design exception C4, G13, G2: a notch in the window frame's own fill, attached to the edge as part of the frame, so
    // no glass levels of its own, no rim light and only a drop shadow under it (2026-12-14).
    for l in [dropShadow, cut, shadowCut] { l.actions = ["path": NSNull(), "shadowPath": NSNull(), "bounds": NSNull(), "position": NSNull()] }
    dropShadow.fillColor = nil
    dropShadow.shadowColor = NSColor.black.cgColor
    dropShadow.shadowRadius = Self.shadowDrop
    dropShadow.shadowOffset = .zero
    dropShadow.mask = shadowCut
    layer?.addSublayer(dropShadow)
    body.wantsLayer = true
    body.layer?.mask = cut
    fill.wantsLayer = true
    underlay.onShowingChange = { [weak self] _ in self?.needsLayout = true }
    body.addSubview(underlay)
    body.addSubview(fill)
    addSubview(body)
    lights.zoomActive = false
    lights.isHidden = false
    lights.frame = CGRect(origin: CGPoint(x: padding + flare, y: lightsTop), size: size)
    addSubview(lights)
    look = FrameBackground.Look(app.palette)
    arrange()
    lookObservation = StateObservation(value: { [weak self] in self.map { FrameBackground.Look($0.app.palette) } ?? .init() },
                                       onChange: { [weak self] next, _ in
      guard let self else { return }
      self.look = next
      self.arrange()
      self.needsLayout = true
    })
    observation = StateObservation(value: { [weak self] in self?.canReveal == true }, onChange: { [weak self] allowed, _ in
      if !allowed { self?.dismiss() }
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  var isOpen: Bool { fade.isShown(self) }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func layout() {
    super.layout()
    let path = Self.notch(in: bounds)
    body.frame = bounds
    cut.frame = body.bounds
    cut.path = path
    layOutFill()
    dropShadow.frame = bounds
    // Straight down: the shape moved down, shown only below the bottom edge (from where its corners start to round).
    var down = CGAffineTransform(translationX: 0, y: Self.shadowDrop)
    dropShadow.shadowPath = path.copy(using: &down)
    let below = CGMutablePath()
    below.addRect(CGRect(x: bounds.minX, y: bounds.maxY - Metrics.tabRowCornerRadius,
                         width: bounds.width, height: Metrics.tabRowCornerRadius + 2 * Self.shadowDrop))
    below.addPath(path)
    shadowCut.frame = dropShadow.bounds
    shadowCut.fillRule = .evenOdd
    shadowCut.path = below
    dropShadow.shadowOpacity = ColorMath.isDark(effectiveAppearance) ? 0.35 : 0.12
  }

  /// The frame's picture under the fill when the frame is glass, and the theme's gradient and grain on the fill: on a
  /// change of the palette or the appearance, as the frame does.
  private func arrange() {
    underlay.active = look.glassFrame
    ThemeFrameFill.apply(app.palette, to: fill.layer, appearance: effectiveAppearance)
  }

  /// The fill at the window's size, its top-left corner on the window's (so a gradient and grain line up with the
  /// frame's), one cut with the picture under it.
  private func layOutFill() {
    let size = window?.contentView?.bounds.size ?? bounds.size
    let appearance = effectiveAppearance
    underlay.frame = body.bounds
    underlay.setShape(CGPath(rect: underlay.bounds, transform: nil))
    let overPicture = look.glassFrame && underlay.isShowing && MaxGlassFrameUnderlay.canShow(in: window)
    fill.frame = CGRect(origin: CGPoint(x: -openFrame.minX, y: -openFrame.minY), size: size)
    fill.alphaValue = overPicture ? (ColorMath.isDark(appearance) ? look.darkFill : look.lightFill) : 1
    fill.layer?.backgroundColor = look.background.cgColor(in: appearance)
    if let layer = fill.layer { ThemeFrameFill.fit(layer) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { arrange(); needsLayout = true }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    arrange()
    needsLayout = true
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard isOpen else { return nil }
    return Self.notch(in: bounds).contains(convert(point, from: superview)) ? super.hitTest(point) : nil
  }

  /// How far above the top bar row's center the lights sit, which shortens the notch by as much.
  static let lift = Metrics.appMargin * 3 / 4

  /// How far the shadow falls below the notch, and how soft it is: within `EmbossMetrics.shadowReach`, which the closed
  /// notch hides above the edge.
  static let shadowDrop: CGFloat = 2.5
  /// How far each side curves out into the top edge.
  static let flare = Metrics.appMargin

  /// The notch in `rect` (flipped, y down): a body `flare` in from each side with continuous bottom corners at the small
  /// card radius, its top corners cut off at the edge, and a concave quarter curve on each side joining it to the edge.
  static func notch(in rect: CGRect) -> CGPath {
    let radius = Metrics.tabRowCornerRadius
    let body = Shapes.continuous(CGRect(x: rect.minX + flare, y: rect.minY - radius,
                                        width: rect.width - 2 * flare, height: rect.height + radius), radius: radius)
      .intersection(CGPath(rect: rect, transform: nil))
    let band = CGPath(rect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: flare), transform: nil)
    let curves = CGMutablePath()
    for x in [rect.minX, rect.maxX] {
      curves.addEllipse(in: CGRect(x: x - flare, y: rect.minY, width: 2 * flare, height: 2 * flare))
    }
    return body.union(band.subtracting(curves))
  }

  override func accessibilityChildren() -> [Any]? { isOpen ? super.accessibilityChildren() : [] }

  private var canReveal: Bool {
    app.isKeyWindow && !app.isAnyModalShowing && app.onboarding == nil && app.signInIntro == nil
      && (app.backend == nil || !app.requiresSignIn) && !app.sidebar.isDragging && !app.layout.isDraggingSidebarItem
      && app.stoplightPlacement == .island
  }

  /// Window coordinates from the top left. Either edge near the rounded corner opens it.
  /// Once open the entire trip from the corner to any of the three buttons keeps it open.
  func track(_ point: CGPoint, canOpen: Bool) {
    let shown = isOpen
    let inside = point.x >= 0 && point.y >= 0
    let corner = max(point.x, point.y) <= 32 && min(point.x, point.y) <= Metrics.appMargin
    let over = point.x <= openFrame.maxX && point.y <= openFrame.maxY
    let wantsOpen = inside && (shown ? over : corner)
    guard wantsOpen != shown else {
      pending?.cancel()
      pending = nil
      return
    }
    guard pending == nil, shown || (canOpen && canReveal) else { return }
    pending = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(shown ? 100 : 50)) } catch { return }
      guard let self, !Task.isCancelled else { return }
      self.pending = nil
      self.show(wantsOpen && self.canReveal && self.window?.isKeyWindow == true)
    }
  }

  func dismiss() {
    pending?.cancel()
    pending = nil
    guard isOpen else { return }
    lights.zoomActive = false
    fade.show(self, false, animation: nil)
    app.updateMouseShield()
  }

  private func show(_ on: Bool) {
    guard on != isOpen else { return }
    let motion = AnimationPolicy.app(Motion.reduceMotion ? .easeInOut(duration: 0.15) : .fastSnap)
    // Up behind the top edge, shadow and all.
    let closed = openFrame.offsetBy(dx: 0, dy: -openFrame.maxY - EmbossMetrics.shadowReach)
    if isHidden { LayerMotion.set(self, frame: Motion.reduceMotion ? openFrame : closed, animation: nil) }
    if on { layOutFill() }
    lights.zoomActive = on
    fade.show(self, on, animation: motion)
    LayerMotion.set(self, frame: on || Motion.reduceMotion ? openFrame : closed, animation: motion)
    app.updateMouseShield()
  }
}
