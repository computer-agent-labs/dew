import AppKit
import DewCore

/// Lazy Search's highlighted row (LazySearchRowViews.swift's `LazySearchHighlight` without a tint, `LazySearchRaisedRow`;
/// main 3d9571b41 to aedc30da4): a raised glass key, a step up from the panel it sits on. Our glass, live over the panel's
/// (glass on glass, not clear over the desktop), from macOS 26 also in full screen (the panel's own rule, `PanelGlass`),
/// filled with the theme's tint: in light at 0.92, in dark lifted 10 levels at the frame's fill, incognito its ink glass.
/// Before macOS 26, white 8 % dark / 60 % light. Under it a key's bottom (`TwinKeyEdge`), over it the page rows' emboss
/// (`TwinEmboss`), its light full white in light (a neutral face: the rows' 55 % read as nothing). Every highlighted row
/// of the bar wears it (pages, History, Hindsight's passages, the answer) and the recent pages switcher's.
///
/// A background: its layer sits under the layers the row adds to itself (`zPosition` -1, as `TwinEmbossedCard`), the
/// pointer goes through it, and its shadow and the key's side reach past its bounds (nothing clips them).
@MainActor
final class TwinLazySearchRaisedRow: NSView {
  static let cornerRadius: CGFloat = 8

  private let app: AppState
  private let fill = TwinGlassFillView()
  private var glass: NSView?
  /// Before macOS 26: the plain face.
  private let plain = TwinStillShapeLayer()
  private let emboss = TwinEmboss()
  private let keyEdge = TwinKeyEdge()
  /// The palette's part of the look, kept from its observation: `layout()` reads only this (port rule 1).
  private struct Shown: Equatable {
    var background = NSColor.clear
    var incognito = false
    init() {}
    @MainActor init(_ palette: Palette) {
      background = palette.background
      incognito = palette.incognito
    }
  }
  private var shown: Shown
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    shown = Shown(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.zPosition = -1
    plain.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    // Under the face: the emboss's shadow, then the key's side (`.keyEdge` inside `.embossed`). A subview's layer is drawn
    // over the layers added to its superview's own layer, so these lie under the glass as they are.
    layer?.addSublayer(emboss.shadow)
    layer?.addSublayer(keyEdge.side)
    layer?.addSublayer(plain)
    // Over the face: the pressed foot, then the emboss's light, over the glass's layer too.
    keyEdge.foot.zPosition = 1
    emboss.light.zPosition = 2
    layer?.addSublayer(keyEdge.foot)
    layer?.addSublayer(emboss.light)
    fill.wantsLayer = true
    if #available(macOS 26, *) {
      let view = TwinGlassView()
      // Live over the panel's glass, never clear over the desktop (main cec14f676: glass on glass).
      view.overDesktop = false
      view.contentView = fill
      addSubview(view)
      glass = view
    }
    observation = TwinObservation(value: { [weak self] in self.map { Shown($0.app.palette) } ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = Shown(self.app.palette)
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func accessibilityChildren() -> [Any]? { [] }
  override func isAccessibilityElement() -> Bool { false }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  /// The face's tint and its opacity in the glass (`LazySearchRaisedRow`'s `FrameGlass(fill:fillOpacity:)`).
  static func face(background: NSColor, incognito: Bool, dark: Bool) -> (color: NSColor, opacity: Double) {
    let color = dark && !incognito ? background.lighten(by: 10, invertInDarkMode: false) : background
    let opacity = incognito ? InkGlass.glassFillOpacity : dark ? Palette.glassFillOpacity(dark: true) : 0.92
    return (color, opacity)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let scale = window?.backingScaleFactor ?? 2
    let radius = min(Self.cornerRadius, bounds.height / 2)
    if #available(macOS 26, *), let view = glass as? TwinGlassView {
      view.frame = bounds
      view.cornerRadius = radius
      fill.frame = view.bounds
      let face = Self.face(background: shown.background, incognito: shown.incognito, dark: dark)
      // The opacity in the colour, as today's `FrameGlass`.
      fill.layer?.backgroundColor = face.color.opacity(face.opacity).cgColor(in: appearance)
      fill.alphaValue = 1
      plain.isHidden = true
    } else {
      plain.isHidden = false
      plain.frame = bounds
      plain.path = TwinShapes.continuous(bounds, radius: radius)
      plain.fillColor = NSColor.white.withAlphaComponent(dark ? 0.08 : 0.6).cgColor
    }
    keyEdge.update(rect: bounds, cornerRadius: radius, dark: dark, isOn: true, scale: scale)
    emboss.update(rect: bounds, cornerRadius: radius, dark: dark, isOn: true, scale: scale, peak: dark ? nil : 1)
  }
}

extension TwinLazySearchRaisedRow {
  /// Shows the raised key on `frame` in `host` while `on` (today's `if highlighted { LazySearchHighlight() }`), making it
  /// the first time a row is highlighted: rows never highlighted carry no glass.
  static func place(_ raised: inout TwinLazySearchRaisedRow?, in host: NSView, app: AppState?, frame: CGRect, on: Bool) {
    if on, raised == nil, let app {
      let view = TwinLazySearchRaisedRow(app: app)
      host.addSubview(view, positioned: .below, relativeTo: nil)
      raised = view
    }
    guard let raised else { return }
    if raised.isHidden == on { raised.isHidden = !on }
    if on, raised.frame != frame { raised.frame = frame }
  }
}
