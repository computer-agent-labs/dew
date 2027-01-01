import AppKit
import DewCore

/// The New Page's search's toggle, on glass of its own beside the bar: Search, Ask and Commands (`NewPageSearchMode`) as
/// icons, the one it's in on a raised key that slides between them.
@MainActor
final class NewPageModeToggle: NSView {
  /// A mode picked with the pointer or VoiceOver.
  var pick: ((NewPageSearchMode) -> Void)?

  private let app: AppState
  /// The raised key, sliding as one: its side, shadow, face and light. Flipped, as the emboss lays its parts top-down
  /// (`Emboss.update`): in a plain view the light falls to the key's bottom.
  private let thumb = FlippedView()
  private let face = StillLayer()
  private let emboss = Emboss()
  private let keyEdge = KeyEdge()
  private var segments: [Segment] = []
  private var picked: NewPageSearchMode?

  /// The key's room in the toggle, and how wide each mode is.
  private static let inset: CGFloat = 4
  private static let segmentWidth: CGFloat = 34
  private static let keyRadius: CGFloat = 6

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    thumb.wantsLayer = true
    face.cornerCurve = .continuous
    for part in [emboss.shadow, keyEdge.side, face, keyEdge.foot, emboss.light] as [CALayer] { thumb.layer?.addSublayer(part) }
    addSubview(thumb)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel("Mode")
    setAccessibilityIdentifier("newPageSearch.modes")
    ViewAnchors.tag(self, "newPageSearch.modes")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// How wide it is for `count` modes.
  static func width(_ count: Int) -> CGFloat { 2 * inset + CGFloat(count) * segmentWidth }

  /// Shows `modes` with `picked` raised, in its frame, the key sliding there on `animation` (nil: at once).
  func show(_ modes: [NewPageSearchMode], picked: NewPageSearchMode, animation: Animation?) {
    if modes != segments.map(\.mode) {
      for segment in segments { segment.removeFromSuperview() }
      segments = modes.map { mode in
        let segment = Segment(mode: mode, app: app)
        segment.action = { [weak self] in self?.pick?(mode) }
        addSubview(segment)
        return segment
      }
    }
    self.picked = picked
    for segment in segments { segment.isPicked = segment.mode == picked }
    place(animation: animation)
  }

  override func layout() {
    super.layout()
    place(animation: nil)
  }

  private func place(animation: Animation?) {
    guard bounds.width > 0, let at = segments.firstIndex(where: { $0.mode == picked }) else { return }
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let scale = window?.backingScaleFactor ?? 2
    let levels = app.palette.levels
    for (k, segment) in segments.enumerated() {
      segment.frame = CGRect(x: Self.inset + CGFloat(k) * Self.segmentWidth, y: 0, width: Self.segmentWidth, height: bounds.height)
    }
    // The key's side falls under its face (design rule G14): the face sits that much higher, so the two are centered.
    LayerMotion.set(thumb, frame: segments[at].frame.insetBy(dx: 0, dy: Self.inset).offsetBy(dx: 0, dy: -0.5), animation: animation)
    let rect = thumb.bounds
    face.frame = rect
    face.cornerRadius = Self.keyRadius
    face.backgroundColor = levels.raisedSelected.cgColor(in: appearance)
    keyEdge.update(rect: rect, cornerRadius: Self.keyRadius, dark: dark, isOn: true, scale: scale)
    emboss.update(rect: rect, cornerRadius: Self.keyRadius, dark: dark, isOn: true, scale: scale,
                  rim: levels.rim(dark: dark, on: levels.raisedSelected.rgba(for: appearance)))
  }

  /// E2E: how far under the key's top its light starts (0: along it).
  var keyLightDropForTesting: CGFloat {
    guard let layer else { return .infinity }
    return emboss.light.convert(emboss.light.bounds, to: layer).minY - thumb.frame.minY
  }

  /// One mode: its icon, with its name in a tooltip.
  private final class Segment: NSView {
    let mode: NewPageSearchMode
    var action: (() -> Void)?
    var isPicked = false { didSet { if isPicked != oldValue { needsLayout = true } } }
    private let glyph = StillLayer()
    private let press = PressBounce(scale: 0.98)
    private var tip: ToolTip?
    private var hovered = false { didSet { if hovered != oldValue { needsLayout = true } } }
    private var tracking: NSTrackingArea?

    init(mode: NewPageSearchMode, app: AppState) {
      self.mode = mode
      super.init(frame: .zero)
      wantsLayer = true
      glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(glyph)
      tip = ToolTip(on: self, app: app, text: { mode.title })
      setAccessibilityElement(true)
      setAccessibilityRole(.radioButton)
      setAccessibilityLabel(mode.title)
      setAccessibilityIdentifier("newPageSearch.mode.\(mode.rawValue)")
      ViewAnchors.tag(self, "newPageSearch.mode.\(mode.rawValue)")
      HintAnchors.tag(self, .newPageAskMode, when: mode == .ask)
      Pointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// The first click into a window that isn't key presses it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { action?(); return true }
    override func accessibilityValue() -> Any? { isPicked ? 1 : 0 }

    override func layout() {
      super.layout()
      let scale = window?.backingScaleFactor ?? 2
      guard let drawn = IconGlyph.draw(mode.icon, .init(color: isPicked || hovered ? .textPrimary : .textSecondary, fontSize: 14, weight: .medium,
                                                        size: 18, height: 18),
                                       cache: nil, offline: false, appearance: effectiveAppearance, scale: scale) else { return }
      drawn.apply(to: glyph)
      glyph.frame = drawn.frame.offsetBy(dx: ((bounds.width - 18) / 2).rounded(), dy: ((bounds.height - 18) / 2 - 0.5).rounded())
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
    override func mouseEntered(with event: NSEvent) { hovered = true }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovered = false }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) { press.down(self) }
    // Pointer action: none — a button
    override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      press.up(self)
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
  }
}
