import AppKit
import DewCore

/// A dark glass squircle floating just below the top edge. The bar stays laid out even when
/// its segments are hidden, so revealing the tab never changes the page's frame.
@MainActor
final class StoplightIsland: NSView {
  private let app: AppState
  private let lights: TrafficLights
  private let openFrame: CGRect
  private let emboss = Emboss()
  private let fade = OpacityTransition()
  private var pending: Task<Void, Never>?
  private var observation: StateObservation?

  init(app: AppState, lights: TrafficLights) {
    self.app = app
    self.lights = lights
    let size = lights.intrinsicContentSize
    let padding = Metrics.appMargin
    let height = size.height + 2 * padding
    let center = (Metrics.topBarHeight + Metrics.appMargin) / 2 - Metrics.topBarRowLift
    // Keep the lights at their normal window coordinates, with equal padding on every side.
    openFrame = CGRect(x: TopBar.stoplightsInset - padding, y: center - height / 2,
                       width: size.width + 2 * padding, height: height)
    super.init(frame: openFrame)
    wantsLayer = true
    isHidden = true
    // The squircle follows Dew's small-card radius while the black surface echoes the iPhone Dynamic Island.
    let glass = GlassView()
    glass.frame = bounds
    glass.cornerRadius = Metrics.tabRowCornerRadius
    // Design exception C4, G13: keep the cutout black in every theme, with live frost underneath (2026-12-13).
    // Let the lights inherit the same dark backdrop so their rims stay bright in a light window.
    appearance = NSAppearance(named: .darkAqua)
    let fill = GlassFillView()
    fill.wantsLayer = true
    fill.layer?.backgroundColor = NSColor.black.withAlphaComponent(InkGlass.glassFillOpacity).cgColor
    glass.contentView = fill
    layer?.addSublayer(emboss.shadow)
    addSubview(glass)
    emboss.light.zPosition = 1
    layer?.addSublayer(emboss.light)
    lights.zoomActive = false
    lights.isHidden = false
    lights.frame = CGRect(origin: CGPoint(x: padding, y: padding), size: size)
    addSubview(lights)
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
    emboss.update(rect: bounds, cornerRadius: Metrics.tabRowCornerRadius, dark: true, isOn: true)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard isOpen else { return nil }
    let shape = Shapes.continuous(bounds, radius: Metrics.tabRowCornerRadius)
    return shape.contains(convert(point, from: superview)) ? super.hitTest(point) : nil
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
    let closed = openFrame.offsetBy(dx: 0, dy: -openFrame.maxY - EmbossMetrics.shadowReach)
    if isHidden { LayerMotion.set(self, frame: Motion.reduceMotion ? openFrame : closed, animation: nil) }
    lights.zoomActive = on
    fade.show(self, on, animation: motion)
    LayerMotion.set(self, frame: on || Motion.reduceMotion ? openFrame : closed, animation: motion)
    app.updateMouseShield()
  }
}
