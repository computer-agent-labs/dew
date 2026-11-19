import AppKit
import DewCore

/// The command modals' surfaces (Modals/Design/CommandSurfaces.swift, as Core Animation layers with the same blend
/// modes: SwiftUI's `blendMode` is a compositing filter on a layer here).
@MainActor
enum TwinCommandSurfaces {
  private static func fill(_ color: NSColor, _ alpha: CGFloat, blend: String?, appearance: NSAppearance, rawBlend: Bool = false) -> CALayer {
    let layer = TwinStillLayer()
    layer.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer.backgroundColor = color.opacity(alpha).cgColor(in: appearance)
    if let blend { layer.compositingFilter = rawBlend ? blend : ciName(blend) }
    return layer
  }

  /// Core Animation's blend filter for a SwiftUI (W3C) blend mode named as Core Image names it. Core Image's
  /// luminosity and color are the other way round from SwiftUI's: its "luminosity" keeps the source's hue and
  /// saturation, so the twin's dim and hover turned what was under them grey (a white page came out 191 against
  /// today's 203, a blue tint lost its blue).
  static func ciName(_ swiftUIName: String) -> String {
    switch swiftUIName {
    case "luminosityBlendMode": return "colorBlendMode"
    case "colorBlendMode": return "luminosityBlendMode"
    default: return swiftUIName
    }
  }

  /// `DarkerSurface`: black 8 % in luminosity, then #D6D6D6 at 45 % in colour burn.
  static func darker(appearance: NSAppearance) -> [CALayer] {
    [fill(.black, 0.08, blend: "luminosityBlendMode", appearance: appearance),
     fill(NSColor(srgbRed: 0xD6 / 255, green: 0xD6 / 255, blue: 0xD6 / 255, alpha: 1), 0.45, blend: "colorBurnBlendMode", appearance: appearance)]
  }

  /// `HoveredSurface(tint:)`: a highlighted row's ground.
  /// `raw`: Core Animation's own names for SwiftUI's color and luminosity (as the backdrop's `direct` tone, measured ±2
  /// against today's), not Core Image's swapped ones: the list highlight on the glass came out a dark tan (241,206,166)
  /// for today's (253,225,193) with the swap.
  static func hovered(tint: NSColor?, appearance: NSAppearance, raw: Bool = false) -> [CALayer] {
    var layers: [CALayer] = []
    if let tint { layers.append(fill(tint.monoChromeSafe, 0.3, blend: "colorBlendMode", appearance: appearance, rawBlend: raw)) }
    if ColorMath.isDark(appearance) {
      layers += raw ? [fill(.black, 0.08, blend: "luminosityBlendMode", appearance: appearance, rawBlend: true),
                       fill(NSColor(srgbRed: 0xD6 / 255, green: 0xD6 / 255, blue: 0xD6 / 255, alpha: 1), 0.45, blend: "colorBurnBlendMode",
                            appearance: appearance)]
        : darker(appearance: appearance)
    } else {
      layers.append(fill(NSColor(srgbRed: 0x5E / 255, green: 0x5E / 255, blue: 0x5E / 255, alpha: 1), 0.17, blend: "colorDodgeBlendMode",
                         appearance: appearance))
      if let tint, !tint.isBasicallyMonochrome(for: NSAppearance(named: .aqua)!) {
        layers.append(fill(tint, 0.15, blend: nil, appearance: appearance))
      } else {
        layers.append(fill(.black, 0.1, blend: "luminosityBlendMode", appearance: appearance, rawBlend: raw))
      }
    }
    return layers
  }

  /// `hovered(tint:)` as one plain colour, its blend modes worked out over `base` (the panel's fill): a row inside a
  /// scroll view is composited in the clip view's own group, where the blend layers had nothing under them to blend
  /// with (measured: (217,166,128) for today's (231,187,155) in light, far off in dark).
  static func hoveredColor(tint: NSColor?, over base: NSColor, appearance: NSAppearance) -> NSColor {
    func rgb(_ c: NSColor) -> (r: Double, g: Double, b: Double, a: Double) {
      var r = (0.0, 0.0, 0.0, 1.0)
      appearance.performAsCurrentDrawingAppearance {
        let s = c.usingColorSpace(.sRGB) ?? c
        r = (Double(s.redComponent), Double(s.greenComponent), Double(s.blueComponent), Double(s.alphaComponent))
      }
      return r
    }
    typealias C = (r: Double, g: Double, b: Double)
    func lum(_ c: C) -> Double { 0.3 * c.r + 0.59 * c.g + 0.11 * c.b }
    func clip(_ c: C) -> C {
      let l = lum(c), n = min(c.r, c.g, c.b), x = max(c.r, c.g, c.b)
      var o = c
      if n < 0 { o = (l + (o.r - l) * l / (l - n), l + (o.g - l) * l / (l - n), l + (o.b - l) * l / (l - n)) }
      if x > 1 { o = (l + (o.r - l) * (1 - l) / (x - l), l + (o.g - l) * (1 - l) / (x - l), l + (o.b - l) * (1 - l) / (x - l)) }
      return o
    }
    func setLum(_ c: C, _ l: Double) -> C { let d = l - lum(c); return clip((c.r + d, c.g + d, c.b + d)) }
    enum Mode { case normal, color, colorDodge, colorBurn, luminosity }
    func blend(_ b: C, _ src: NSColor, _ alpha: Double, _ mode: Mode) -> C {
      let sc = rgb(src)
      let s: C = (sc.r, sc.g, sc.b)
      let a = alpha * sc.a
      func dodge(_ cb: Double, _ cs: Double) -> Double { cb == 0 ? 0 : cs >= 1 ? 1 : min(1, cb / (1 - cs)) }
      func burn(_ cb: Double, _ cs: Double) -> Double { cb >= 1 ? 1 : cs <= 0 ? 0 : 1 - min(1, (1 - cb) / cs) }
      let mixed: C
      switch mode {
      case .normal: mixed = s
      case .color: mixed = setLum(s, lum(b))
      case .luminosity: mixed = setLum(b, lum(s))
      case .colorDodge: mixed = (dodge(b.r, s.r), dodge(b.g, s.g), dodge(b.b, s.b))
      case .colorBurn: mixed = (burn(b.r, s.r), burn(b.g, s.g), burn(b.b, s.b))
      }
      return (b.r + (mixed.r - b.r) * a, b.g + (mixed.g - b.g) * a, b.b + (mixed.b - b.b) * a)
    }
    let bc = rgb(base)
    var c: C = (bc.r, bc.g, bc.b)
    if let tint { c = blend(c, tint.monoChromeSafe, 0.3, .color) }
    if ColorMath.isDark(appearance) {
      c = blend(c, .black, 0.08, .luminosity)
      c = blend(c, NSColor(srgbRed: 0xD6 / 255, green: 0xD6 / 255, blue: 0xD6 / 255, alpha: 1), 0.45, .colorBurn)
    } else {
      c = blend(c, NSColor(srgbRed: 0x5E / 255, green: 0x5E / 255, blue: 0x5E / 255, alpha: 1), 0.17, .colorDodge)
      if let tint, !tint.isBasicallyMonochrome(for: NSAppearance(named: .aqua)!) {
        c = blend(c, tint, 0.15, .normal)
      } else {
        c = blend(c, .black, 0.1, .luminosity)
      }
    }
    return NSColor(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: 1)
  }

  /// How the command modals' backdrop tone is drawn: `direct` by default (re-checked on a test Mac, 16 Nov:
  /// max |Δ| 2 against today over 48 samples, saturated colours too; the veil was 25-34 off on colours, `direct-a` 11-20
  /// too bright). `-TwinBackdropBlend2 veil|direct-a` still pick the others, for measuring. The old measuring key
  /// `TwinBackdropBlend` (a|b|c|d, the blend layers inside the backdrop's holder layer, which blended with nothing) is
  /// read nowhere now, so a Mac that still has it set gets the veil, not the old wash.
  enum BackdropBlend: Equatable {
    /// One plain veil fitted to today's chain (greys right, saturated colours 25-34 off).
    case veil
    /// `direct` (the default): today's three blend layers straight on the backdrop view's own layer, no holder, the luminosity layers
    /// with Core Animation's own `luminosityBlendMode` (as `TwinShellModals.Backdrop`'s tone, measured blending
    /// to ±2 from the same level of the window).
    case direct
    /// `direct-a`: as `direct`, but the black 8 % in `colorBlendMode` (the old `a` pairing).
    case directA
  }

  static var backdropBlend: BackdropBlend {
    switch UserDefaults.standard.string(forKey: "TwinBackdropBlend2") {
    case "veil": return .veil
    case "direct-a": return .directA
    default: return .direct
    }
  }

  /// `ModalBackdrop` without the blur (CommandModalLayer.swift:313-314): grey (0.6 light, 0.4 dark) at 30 % in
  /// luminosity, then `DarkerSurface` (black 8 % luminosity, #D6D6D6 45 % colour burn), as one plain veil by default.
  ///
  /// Inside the backdrop's `TwinSurfaceLayer` holder those blend layers had nothing under them to blend with (a look
  /// check: the dark shell came out a flat light grey, (25,38,50) → (96,101,105) where today's gives
  /// (24,36,49); the twin's numbers are the three layers composited on clear, alpha 0.646, then laid over the window).
  /// Today's chain worked out on a neutral grey x is nearly a straight line, so a plain grey at an opacity redraws it with
  /// no blending at all: light y = 0.700 x + 0.094 (exact), dark y = 0.693 x + 0.038 (within 1/255 above 10 % grey,
  /// 6/255 at black). Least squares over x in 0…1 of today's chain: light grey 0.312 at 30.0 %, dark grey 0.124 at 30.7 %.
  /// A coloured shell keeps only about 0.7 of its distance from grey where today's luminosity blend keeps all of it (a
  /// pure orange 230,120,40 in dark: 169,93,37 here, 195,85,14 today; 26-43/255 off on saturated colours, looks-list
  /// row 61); a greyish one is the same. `blend` `.direct`/`.directA` give the three blend layers instead, for the
  /// backdrop to put on its own layer (`TwinModalLayer.Backdrop`).
  static func backdropTone(appearance: NSAppearance, blend: BackdropBlend) -> [CALayer] {
    let dark = ColorMath.isDark(appearance)
    guard blend != .veil else {
      let level: CGFloat = dark ? 0.124 : 0.312
      return [fill(NSColor(srgbRed: level, green: level, blue: level, alpha: 1), dark ? 0.307 : 0.300, blend: nil, appearance: appearance)]
    }
    // sRGB, as SwiftUI's `Color(white:)`: `NSColor(white:)` is a gamma 2.2 grey, ~1.5/255 lighter once in sRGB.
    let level: CGFloat = dark ? 0.4 : 0.6
    let grey = NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
    // Over the whole window Core Animation's own luminosity reproduces today's `.blendMode(.luminosity)` (the shell
    // prompts' identical tone matched it to ±2), so the raw name, not `ciName`.
    let blackName = blend == .directA ? "colorBlendMode" : "luminosityBlendMode"
    let burn = NSColor(srgbRed: 0xD6 / 255, green: 0xD6 / 255, blue: 0xD6 / 255, alpha: 1)
    return [fill(grey, 0.3, blend: "luminosityBlendMode", appearance: appearance, rawBlend: true),
            fill(.black, 0.08, blend: blackName, appearance: appearance, rawBlend: true),
            fill(burn, 0.45, blend: "colorBurnBlendMode", appearance: appearance)]
  }
}

/// A layer that holds surface layers and keeps them at its bounds.
final class TwinSurfaceLayer: TwinStillLayer {
  override init() {
    super.init()
    actions = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull()]
  }

  override init(layer: Any) { super.init(layer: layer) }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func show(_ layers: [CALayer]) {
    sublayers = layers
    setNeedsLayout()
  }

  override func layoutSublayers() {
    super.layoutSublayers()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for layer in sublayers ?? [] { layer.frame = bounds }
    CATransaction.commit()
  }
}
