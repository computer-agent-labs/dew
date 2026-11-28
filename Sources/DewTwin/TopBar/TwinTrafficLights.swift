import AppKit
import DewCore

extension NSView {
  /// This view is the fig light's system zoom button or inside it: a title-bar strip that holds its window unmovable
  /// (`TwinTopBar`, the mini-window's header) lets it go here, or macOS's window menu shows only Full Screen.
  var isInNativeZoomButton: Bool { sequence(first: self, next: \.superview).contains { $0 is NativeZoomButtonNSView } }
}

/// The window's stoplights (TrafficLightsView.swift, in Core Animation): raspberry close, mandarin minimize, fig full
/// screen, 12 pt, 7 pt apart. Each light: its colour (grey at 50 % in a window that isn't key), a 1 pt ring inside it
/// at 50 % multiplied over it, and its glyph (SF Rounded, heavy) in dark ink (`StoplightGlyph.ink`), all three shown
/// while the pointer is on any light or the gaps between them (0.1 s ease in out), as macOS's own stoplights. The fig light is the system's own zoom button under a veil (`NativeZoomButtonNSView`), so its
/// hover menu (tiling, full screen) is macOS's.
@MainActor
final class TwinTrafficLights: NSView {
  private let app: AppState
  private var lights: [Light] = []
  private var observation: TwinObservation?
  /// The lights under the pointer (the fig light's from its system zoom button, which its own tracking reports).
  private var hoveredLights = Set<ObjectIdentifier>()
  /// The pointer over the group's shape, the gaps included (its own tracking area).
  private var groupHovered = false
  private var groupTracking: NSTrackingArea?

  /// Grey while this is false (the window isn't key); the main window's by default.
  private let isKey: () -> Bool
  /// The main window's lights go grey and back on RootView's `animationWrapper(.easeInOut(duration: 0.2), value:
  /// isKeyWindow)`; a mini-window's change at once (`MiniWindowTrafficLights` has no animation).
  private var animatesKey = false

  /// The main window's lights.
  convenience init(app: AppState) {
    self.init(app: app, prefix: "topbar", isKey: { [weak app] in app?.isKeyWindow ?? true }, close: { [weak app] in
      guard let app else { return }
      app.services.windows.close(app)
    }, minimize: { [weak app] in (app?.window ?? NSApp.keyWindow)?.miniaturize(nil) })
    animatesKey = true
    // A modal's backdrop and onboarding cover the whole window, stoplights included (a mini-window's modal covers only
    // its page). Under onboarding the fig light stops being macOS's zoom button (`.nativeZoomButtonActive(app.onboarding
    // == nil)`: taken away); behind a modal the button stays, hidden and disabled (`.nativeZoomButtonShown(
    // !app.isAnyModalShowing)`): modals come and go all the time (⌘T, ⌘K, Esc).
    let covered: @MainActor () -> Cover = { [weak app] in
      guard let app else { return Cover() }
      return Cover(modal: app.isAnyModalShowing, onboarding: app.onboarding != nil)
    }
    cover = covered()
    coverObservation = TwinObservation(value: covered, changed: { [weak self] _ in
      guard let self else { return }
      self.cover = covered()
      self.updateZoom()
    })
    updateZoom()
  }

  /// The fig light is macOS's zoom button while its host has it live (`nativeZoomButtonActive`: the top bar's left segment
  /// shown and not under the floating panel, the panel's header not leaving) and nothing covers the window.
  var zoomActive = true { didSet { if zoomActive != oldValue { updateZoom() } } }
  private struct Cover: Equatable { var modal = false, onboarding = false }
  private var cover = Cover()
  private var coverObservation: TwinObservation?

  private func updateZoom() {
    let active = zoomActive && !cover.onboarding && !isHidden
    for light in lights { light.setZoom(active: active, shown: !cover.modal) }
  }

  /// Hidden by its host in full screen (the title bar's own stoplights show there): today's `if !app.isFullScreen` (the
  /// top bar, the panel's header) and `if !window.isFullScreen` (a mini-window's header) take the stoplights out of the
  /// window, the fig light's system button with them, and a new one comes with them out of full screen. The same here:
  /// a system zoom button kept hidden through full screen and shown again opened no window menu on hover (ui/window full
  /// screen, the fig light's hover, after a full-screen round).
  /// Hidden, the group and its lights get no exit: their hover ends here, so the glyphs don't come back lit out of full
  /// screen. Shown again under a still pointer, the lights report it (deferred, after the layout that places them).
  override var isHidden: Bool {
    didSet {
      guard isHidden != oldValue else { return }
      if isHidden {
        groupHovered = false
        hoveredLights.removeAll()
        for light in lights { light.endHover() }
        updateGlyphs()
      } else {
        for light in lights { light.reportHoverUnderPointer() }
      }
      updateZoom()
    }
  }

  /// Lights acting on another window (a mini-window's: `MiniWindowTrafficLights`).
  init(app: AppState, prefix: String, isKey: @escaping () -> Bool, close: @escaping () -> Void, minimize: @escaping () -> Void) {
    self.app = app
    self.isKey = isKey
    super.init(frame: .zero)
    wantsLayer = true
    lights = [
      Light(color: .accentComplement, symbol: "multiply", label: "Close", identifier: "\(prefix).trafficLights.close", action: close),
      Light(color: Swatch.mandarin, symbol: "minus", label: "Minimize", identifier: "\(prefix).trafficLights.minimize", action: minimize),
      Light(color: .accentSide, symbol: "arrow.up.backward.and.arrow.down.forward", label: nil,
            identifier: "\(prefix).trafficLights.fullScreen", action: nil),
    ]
    for light in lights {
      addSubview(light)
      light.onHover = { [weak self, weak light] inside in
        guard let self, let light else { return }
        if inside { self.hoveredLights.insert(ObjectIdentifier(light)) } else { self.hoveredLights.remove(ObjectIdentifier(light)) }
        self.updateGlyphs()
      }
    }
    // Value-compared (port rule 2): a write that leaves the window's key state as it was doesn't restyle the lights.
    observation = TwinObservation(value: { [weak self] in self?.isKey() ?? true }, changed: { [weak self] _ in
      self?.updateKey()
    })
    updateKey()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func updateGlyphs() {
    let shown = (groupHovered || !hoveredLights.isEmpty) && !app.sidebar.isDragging
    for light in lights { light.setHovered(shown) }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let groupTracking { removeTrackingArea(groupTracking) }
    // Pointer action: none — the lights' glyphs
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    groupTracking = area
  }

  // Pointer action: none — the lights' glyphs
  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    groupHovered = true
    updateGlyphs()
  }

  // Pointer action: none — the lights' glyphs
  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    groupHovered = false
    updateGlyphs()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Gone or moved: no exit comes.
    if groupHovered {
      groupHovered = false
      updateGlyphs()
    }
  }

  // `.contentShape(RoundedRectangle(cornerRadius: (stoplightSize + 10) / 2))`: the gaps between the lights are theirs, so
  // a click or double-click there neither drags nor zooms the window; outside that rounded shape the pointer passes on.
  override var mouseDownCanMoveWindow: Bool { false }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    guard hit === self else { return hit }
    let local = convert(point, from: superview)
    // SwiftUI's rounded rectangle clamps its corners to half the shorter side (a capsule here).
    let radius = min((Metrics.stoplightSize + 10) / 2, min(bounds.width, bounds.height) / 2)
    return CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil).contains(local) ? self : nil
  }

  // Pointer action: none — the lights take their clicks
  override func mouseDown(with event: NSEvent) {}

  override var intrinsicContentSize: NSSize {
    let size = Metrics.stoplightSize
    return NSSize(width: 3 * size + 2 * Metrics.stoplightSpacing, height: size)
  }

  override func layout() {
    super.layout()
    let size = Metrics.stoplightSize
    for (i, light) in lights.enumerated() {
      light.frame = CGRect(x: CGFloat(i) * (size + Metrics.stoplightSpacing), y: (bounds.height - size) / 2, width: size, height: size)
    }
  }

  private func updateKey() {
    let motion = animatesKey ? AnimationPolicy.app(.easeInOut(duration: 0.2)) : nil
    for light in lights where light.isKey != isKey() {
      light.keyMotion = motion
      light.isKey = isKey()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    for light in lights { light.needsLayout = true }
  }

  /// One light: its fill, its ring, its glyph; a button, or the veiled system zoom button.
  final class Light: TopBarTrackingNSView {
    /// Enabled to an assistive app as today's SwiftUI control is (`NSView`'s own answer reads as dimmed); it's never disabled.
    override func isAccessibilityEnabled() -> Bool { true }
    private let color: NSColor
    private let symbol: String
    private let action: (() -> Void)?
    private let fill = TwinStillShapeLayer()
    private let ring = TwinStillShapeLayer()
    private let glyph = TwinStillLayer()
    /// The glyph as SwiftUI's resizable symbol draws it (`TwinSymbols.resizable`), in `glyph`.
    private let glyphShape = TwinStillShapeLayer()
    /// The system zoom button while it's in the light (the fig light only); made again each time it comes back.
    private var zoom: NativeZoomButtonNSView?
    /// This light is the fig light: it carries the system zoom button while it may act as one.
    private let isZoom: Bool
    var isKey = true { didSet { if isKey != oldValue { needsLayout = true } } }
    /// The curve the next layout's colours run on (the window becoming key or not), nil otherwise.
    var keyMotion: Animation?
    private var shown = false

    init(color: NSColor, symbol: String, label: String?, identifier: String, action: (() -> Void)?) {
      self.color = color
      self.symbol = symbol
      self.action = action
      isZoom = action == nil
      zoom = action == nil ? NativeZoomButtonNSView() : nil
      super.init(frame: .zero)
      wantsLayer = true
      for sublayer in [fill, ring, glyph] {
        sublayer.actions = ["contents": NSNull(), "path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(),
                            "backgroundColor": NSNull(), "borderColor": NSNull(), "cornerRadius": NSNull(),
                            "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(sublayer)
      }
      // SwiftUI draws today's `Circle().fill` and `Circle().strokeBorder(lineWidth: 1)` as plain layers: a background
      // colour and a 1 pt border under a circular corner (a layer dump), not paths. A path's edge also tinted the
      // pixel just past each light's top, bottom and sides (16 px a capture).
      for sublayer in [fill, ring] { sublayer.cornerCurve = .circular }
      glyphShape.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
      ring.borderWidth = 1
      ring.compositingFilter = "multiplyBlendMode"
      glyph.opacity = 0
      if let zoom {
        zoom.onHover = { [weak self] inside in self?.zoomHovered(inside) }
        addSubview(zoom)
        setAccessibilityElement(false)
      } else {
        // A plain view isn't in the accessibility tree until it says it's an element: VoiceOver finds and presses it.
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label ?? "")
        // Close and minimize are Dew's own buttons: the pointing hand (zoom is the native one).
        TwinPointer.button(self)
      }
      setAccessibilityIdentifier(identifier)
      E2EViewFramesTwin.tag(self, identifier)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Out of the tree while it isn't drawn (hidden or faded out), as SwiftUI leaves it out.
    override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && TwinAccessibility.isDrawn(self) }

    override func layout() {
      super.layout()
      let size = bounds.size
      let appearance = effectiveAppearance
      let motion = keyMotion
      keyMotion = nil
      fill.frame = bounds
      fill.cornerRadius = size.width / 2
      // SwiftUI's `Color.gray` is the system grey (142,142,147 light, 152,152,157 dark), not `NSColor.gray`'s neutral 0.5.
      TwinLayerMotion.replace(fill, "backgroundColor", to: (isKey ? color : NSColor.systemGray.opacity(0.5)).cgColor(in: appearance),
                              animation: motion)
      // `strokeBorder`: the 1 pt line inside the circle, the layer's own border.
      ring.frame = bounds
      ring.cornerRadius = size.width / 2
      TwinLayerMotion.replace(ring, "borderColor",
                              to: (isKey ? color.opacity(0.5) : NSColor.secondaryLabelColor.opacity(0.5)).cgColor(in: appearance),
                              animation: motion)
      // The glyph fits a box half the light (the minus √2 times that, as wide as the others' diagonal): today's
      // `.resizable().aspectRatio(contentMode: .fit)`, its own size and placement as SwiftUI lays a resizable symbol out
      // (`TwinSymbols.resizable`; the hovered × filled 6 × 6 px in today's app, 4.5 in the twin's).
      let box = symbol == "minus" ? (size.width / 2) * 2.squareRoot() : size.width / 2
      let scale = window?.backingScaleFactor ?? 2
      let cell = CGRect(x: (size.width - box) / 2, y: (size.height - box) / 2, width: box, height: box)
      if let resizable = TwinSymbols.resizable(symbol, pointSize: 12, weight: .heavy, in: cell, scale: scale) {
        TwinSymbols.clear(glyph)
        glyph.contents = nil
        if glyphShape.superlayer !== glyph { glyph.addSublayer(glyphShape) }
        glyph.frame = resizable.frame
        glyphShape.frame = glyph.bounds
        glyphShape.path = resizable.path
        glyphShape.fillColor = StoplightGlyph.ink.cgColor(in: appearance)
        glyphShape.contentsScale = scale
      } else if let image = TwinSymbols.image(symbol, pointSize: 12, weight: .heavy, color: StoplightGlyph.ink,
                                              appearance: appearance, scale: scale) {
        glyphShape.removeFromSuperlayer()
        let fit = min(box / image.size.width, box / image.size.height)
        let drawn = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        image.apply(to: glyph)
        glyph.frame = CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height)
      }
      zoom?.frame = bounds
    }

    /// The system zoom button: taken away while not `active` (its host's switch, onboarding, the lights hidden in full
    /// screen), and a new one when it may act again, as today's SwiftUI surface is made again (`nativeZoomButtonHost`);
    /// hidden and disabled while not `shown` (behind a modal: `NativeZoomButtonNSView.setShown`), so it opens no window
    /// menu and is out of VoiceOver, and kept (the same one shows again). Taken away or hidden under the pointer, its hover
    /// ends; back under a still pointer, it's reported (`TopBarTrackingNSView`), as today's.
    func setZoom(active: Bool, shown: Bool) {
      guard isZoom else { return }
      if !active {
        zoom?.removeFromSuperview()
        zoom = nil
        return
      }
      let button: NativeZoomButtonNSView
      if let zoom {
        button = zoom
      } else {
        button = NativeZoomButtonNSView()
        button.onHover = { [weak self] inside in self?.zoomHovered(inside) }
        zoom = button
      }
      if button.superview == nil {
        addSubview(button)
        button.frame = bounds
        needsLayout = true
      }
      button.setShown(shown)
    }

    /// The system zoom button's hover, which opens macOS's window menu: the window is movable then, or the menu leaves out
    /// Move & Resize and Fill & Arrange. The bar's strip holds it unmovable under the pointer and lets go over this button
    /// on the pointer's next move; a button shown again under a still pointer (a modal's close, full screen's end) reports
    /// its hover here first.
    private func zoomHovered(_ inside: Bool) {
      if inside, let window, !window.isMovable { window.isMovable = true }
      onHover?(inside)
    }

    func setHovered(_ on: Bool) {
      guard on != shown else { return }
      shown = on
      TwinLayerMotion.set(glyph, "opacity", to: on ? 1 : 0, animation: AnimationPolicy.app(.easeInOut(duration: 0.1)))
    }

    /// The first click in a window that isn't key presses the light, as today's SwiftUI buttons in the window's hosting
    /// view do: a mini-window's close light closes it with the main window key (ui/mini-window: the close light leaves
    /// its page's pop-up with the page), rather than only making it key.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {
      if action == nil { super.mouseDown(with: event) }
    }

    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      guard let action, contains(event) else { return }
      action()
    }

    override func accessibilityPerformPress() -> Bool {
      guard let action else { return false }
      action()
      return true
    }
  }
}
