import AppKit
import DewCore

/// The tip strip at the sidebar's foot and in a mini-window (Hints/HintSidebarCard.swift's `SidebarTipCardView`, in
/// AppKit): the strip (`HintStripView`) 11 pt in at the sides and 9 above and below, on the sidebar cards' look
/// (`EmbossedCardBackground`, `TwinEmbossedCard`), as wide as its place. The pointer over it pauses its fade (`onHover`);
/// its ✓ is "Got it". "Tip: <title>" to VoiceOver (`sidebar.tipCard`).
@MainActor
final class TwinSidebarTipCard: NSView {
  let model: HintCardModel
  private let background: TwinEmbossedCard
  private let strip: HintStripView
  private let onHover: (Bool) -> Void
  private var tracking: NSTrackingArea?
  private var hovering = false

  override var isFlipped: Bool { true }

  init(app: AppState, model: HintCardModel, gotIt: @escaping () -> Void, onHover: @escaping (Bool) -> Void = { _ in }) {
    self.model = model
    self.onHover = onHover
    background = TwinEmbossedCard(app: app)
    strip = HintStripView(model: model, palette: app.palette, mastered: model.mastered, gotIt: gotIt)
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(background)
    addSubview(strip)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Tip: \(model.title)")
    setAccessibilityIdentifier("sidebar.tipCard")
    E2EViewFramesTwin.tag(self, "sidebar.tipCard")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Its height at `width`: the strip's at the width inside, and its 9 pt above and below.
  static func height(_ model: HintCardModel, width: CGFloat) -> CGFloat {
    HintStripView.height(model, width: max(0, width - 22)) + 18
  }

  /// The tip was just learned while up: the ✓'s circle fills (`mastered: model.mastered`).
  func setMastered(_ mastered: Bool) {
    strip.check.setMastered(mastered, animated: true)
  }

  override func layout() {
    super.layout()
    background.frame = bounds
    strip.frame = bounds.insetBy(dx: 11, dy: 9)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — pauses the tip's fade while the pointer is over it
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — pauses the tip's fade while the pointer is over it
  override func mouseEntered(with event: NSEvent) { hover(true) }
  // Pointer action: none — the fade goes on once the pointer leaves
  override func mouseExited(with event: NSEvent) { hover(false) }

  /// Gone from its window with the pointer still over it: the hover ends (SwiftUI's `onHover(false)` as the view goes).
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil { hover(false) }
  }

  private func hover(_ inside: Bool) {
    guard inside != hovering else { return }
    hovering = inside
    onHover(inside)
  }
}

/// The card beside a Lazy Search row (Hints/HintSidebarCard.swift's `LazySearchSideTipCard`, in AppKit): Site Search's
/// tip beside the row it's about, Ask Hindsight's beside Hindsight's first row, its tip on its leading edge `tipY` down
/// (the row's middle); or over the bar with no tip (`side` nil) where the window has no room on the right. The strip
/// 244 pt wide, 11 pt in at the sides and 9 above and below, the tip outside that, on the hint card's surface
/// (`HintCardSurface`), its shadow black 18 % r14 6 down. "Tip: <title>" to VoiceOver (`lazySearch.sideTip`); its tip's
/// point is a 2 pt spot for the E2E suites (`lazySearch.sideTipBeak`).
@MainActor
final class TwinLazySearchSideTip: NSView {
  let model: HintCardModel
  private(set) var side: HintCardSide?
  private(set) var tipY: CGFloat
  private let palette: Palette
  private let shadowLayer = CAShapeLayer()
  private let surface = TwinStillLayer()
  private let strip: HintStripView
  private let beak = NSView()

  static let stripWidth: CGFloat = 244
  /// 244 inside, 22 of padding, the tip's 7.
  static let sideWidth: CGFloat = stripWidth + 22 + HintCardMetrics.tipLength

  override var isFlipped: Bool { true }

  init(app: AppState, model: HintCardModel, side: HintCardSide?, tipY: CGFloat, gotIt: @escaping () -> Void) {
    self.model = model
    self.side = side
    self.tipY = tipY
    palette = app.palette
    strip = HintStripView(model: model, palette: app.palette, gotIt: gotIt)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    shadowLayer.shadowColor = NSColor.black.cgColor
    shadowLayer.shadowOpacity = 0.18
    shadowLayer.shadowRadius = 14
    layer?.addSublayer(shadowLayer)
    TwinShadow.setOffset(down: 6, on: shadowLayer)
    layer?.addSublayer(surface)
    addSubview(strip)
    addSubview(beak)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Tip: \(model.title)")
    setAccessibilityIdentifier("lazySearch.sideTip")
    E2EViewFramesTwin.tag(self, "lazySearch.sideTip")
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Its size: the strip's height, 9 pt above and below; the tip's length beside it.
  var size: CGSize {
    CGSize(width: Self.stripWidth + 22 + (side == nil ? 0 : HintCardMetrics.tipLength),
           height: HintStripView.height(model, width: Self.stripWidth) + 18)
  }

  /// Beside the row (`side`, its tip `tipY` down) or over the bar.
  func set(side: HintCardSide?, tipY: CGFloat) {
    guard side != self.side || tipY != self.tipY else { return }
    self.side = side
    self.tipY = tipY
    sync()
  }

  private func sync() {
    if side == .leading {
      E2EViewFramesTwin.tag(beak, "lazySearch.sideTipBeak")
    } else {
      E2EViewFramesTwin.untag(beak)
    }
    beak.isHidden = side != .leading
    restyle()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    restyle()
  }

  private func restyle() {
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    let size = self.size
    let shape = HintCardShape(side: side, tip: side == nil ? nil : .centered(tipY))
    // The hint card's fill (`HintCardSurface`): warm paper, a warm charcoal in dark mode.
    let fill = dark ? CGColor(srgbRed: 47 / 255, green: 45 / 255, blue: 46 / 255, alpha: 1) : palette.background.cgColor(in: appearance)
    if let image = HintArt.surface(size: size, shape: shape, fill: fill, dark: dark, scale: scale) {
      surface.contents = image
      surface.contentsScale = scale
    }
    let reach = HintArt.surfaceReach
    surface.frame = CGRect(x: -reach, y: -reach, width: size.width + 2 * reach, height: size.height + 2 * reach)
    shadowLayer.frame = CGRect(origin: .zero, size: size)
    shadowLayer.path = shape.path(in: CGRect(origin: .zero, size: size))
    shadowLayer.fillColor = fill
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let lead = side == .leading ? HintCardMetrics.tipLength : 0
    strip.frame = CGRect(x: lead + 11, y: 9, width: Self.stripWidth, height: max(0, bounds.height - 18))
    beak.frame = CGRect(x: 0, y: max(0, tipY - 1), width: 2, height: 2)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    guard bounds.contains(local) else { return nil }
    return super.hitTest(point) ?? self
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
