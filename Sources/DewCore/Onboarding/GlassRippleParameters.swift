import Foundation

/// The glass ripple's parameters (the glass intro study's `render.swift`, its GlassIntro.metal reading `P[P_<name>]`):
/// every name in order with its default, then the study's base and the `signin` variant over them (its sheet
/// sized to the card). Vectors are `<name>X`/`Y`, colours `<name>R`/`G`/`B`. Two are the app's own: `origin`, the card's
/// centre (`GlassRippleSheet`), and `fade`, the overlay's opacity (the sheet leaving as the card's glass comes in).
///
/// To retune: paste the study's variant over `signin` (its `paneHalf` and `paneRadius` are replaced by the card's).
public enum GlassRippleParameters {
  public static let defaults: [(name: String, value: Float)] = {
    var list: [(name: String, value: Float)] = []
    func s(_ name: String, _ v: Float) { list.append((name, v)) }
    func v2(_ name: String, _ x: Float, _ y: Float) { s(name + "X", x); s(name + "Y", y) }
    func c3(_ name: String, _ r: Float, _ g: Float, _ b: Float) { s(name + "R", r); s(name + "G", g); s(name + "B", b) }

    s("exposure", 1.0)
    // Room: an empty screen that darkens.
    c3("roomFrom", 0.20, 0.20, 0.21); c3("roomTo", 0.004, 0.004, 0.005)
    s("darkStart", 0.15); s("darkDur", 1.3); s("undimStart", 6.0); s("undimDur", 3.5); s("vignette", 0.4)
    s("undimMid", 0.0); s("undimMidLevel", 0.45); s("undimEnd", 8.95)
    // The app's glass sheet coming up: window-sized, springing up and in.
    v2("paneHalf", 0.5, 0.31); s("paneRadius", 0.024)
    s("paneStart", 0.6); s("paneFade", 0.9); s("paneOmega", 7.0); s("paneZeta", 0.75)
    s("paneScaleFrom", 0.94); s("paneRiseFrom", -0.04)
    // Light from a sunrise far behind the glass: the sun stays below the horizon (under the sheet), so only its glow
    // comes up over the horizon and lights the glass from below.
    s("dawnStart", 1.0); s("dawnDur", 2.6)
    s("sunRiseStart", 1.2); s("sunRiseDur", 5.0)
    v2("sunFrom", 0.0, -0.66); v2("sunTo", 0.0, -0.34)
    s("horizonY", -0.5); s("horizonSoft", 0.012); s("groundFade", 0.08); s("groundDark", 0.0); s("groundBlock", 0.0)
    s("skyHeight", 0.75); c3("skyTop", 0.015, 0.03, 0.08); c3("skyHorizon", 0.20, 0.08, 0.09); s("skyI", 0.3); s("skyCurve", 0.4)
    s("bandWidth", 0.7); s("bandHeight", 0.15); s("bandI", 1.2)
    c3("glowLow", 1.0, 0.32, 0.10); c3("glowHigh", 1.0, 0.62, 0.30)
    s("sunR", 0.032); s("sunEdge", 4.0); s("sunI", 0.0); c3("sunLow", 1.0, 0.55, 0.22); c3("sunHigh", 1.0, 0.90, 0.72)
    s("sunLowI", 0.35); s("sunHighY", 0.25); s("sunSquash", 0.55)
    s("haloR", 0.14); s("haloI", 1.6); s("bloomR", 0.32); s("bloomI", 0.3)
    s("roseI", 0.0); s("roseR", 0.5); c3("roseCol", 0.95, 0.38, 0.5)
    s("scatterI", 0.0); s("scatterR", 0.35)
    // The disc itself is whiter than its halo (0 = the halo's colour).
    s("discWhite", 0.0)
    // How much dimmer the horizon is away from the sun (0 = not at all), how high that reaches and how far from the sun
    // it is full.
    s("horizonDark", 0.0); s("horizonDarkH", 0.08); s("horizonDarkW", 0.3)
    s("swellI", 0.0); s("swellStart", 5.5); s("swellDur", 4.0)
    // Hills on the horizon (flat at height 0); with the sun kept behind them, the light comes over the crest instead.
    s("hillX", 0.12); s("hillW", 0.32); s("hillH", 0.0); s("hill2X", -0.3); s("hill2W", 0.25); s("hill2H", 0.0)
    s("crestI", 0.0); s("crestW", 0.012); s("crestReach", 0.22)
    s("beamsI", 0.0); s("beamsSharp", 2.5); s("beamsReach", 0.35)
    s("sweepSoft", 0.0); s("sweepFrom", -0.45); s("sweepTo", 0.6); s("sweepDur", 5.0)
    // Frosted glass: hazy and slightly wavy, so the light blooms inside it.
    s("waviness", 0.005); s("wavinessScale", 20.0)
    s("transmit", 0.5); c3("glassTint", 0.97, 0.98, 1.0); c3("glassBase", 0.006, 0.006, 0.008)
    s("haze", 0.4); c3("hazeTint", 1.0, 0.95, 0.9)
    s("refract", 0.9); s("dispersion", 0.4); s("caustic", 0.05); s("causticDark", 1.0)
    s("glint", 1.2); s("glintTilt", 0.06); s("glintPower", 3000); s("glintReach", 0.25); s("glintFloor", 0.02)
    s("reflDistort", 0.6); c3("reflColor", 0.75, 0.85, 1.0)
    s("sheen", 0.0); v2("sheenDir", 1.0, 0.6); s("sheenOffset", 0.1); s("sheenWidth", 0.05)
    s("topBox", 0.02); s("topBoxLow", 0.15); s("topBoxHigh", 0.5)
    s("rim", 0.8); s("rimWidth", 0.0018); c3("rimColor", 1.0, 0.85, 0.65)
    s("bevelWidth", 0.008); s("bevelSlope", 0.08); s("edgeDark", 0.0); s("edgeFade", 0.006)
    s("spill", 0.06); s("spillWidth", 0.05)
    s("edgeGlow", 0.0); s("edgeGlowWidth", 0.01)
    // One drop: a lens dome that opens into a single ring (and a faint follower).
    s("dropTime", 3.8); v2("drop", 0.0, 0.0)
    s("domeAmp", 0.006); s("domeR", 0.05); s("domeRise", 0.12); s("domeDecay", 0.35)
    s("ringAmp", 0.0016); s("ringSpeed", 0.22); s("ringLength", 0.075); s("ringSpread", 0.15)
    s("ringFront", 0.014); s("ringFollow", 0.9); s("ringDecay", 2.6); s("ringFalloff", 0.12)
    s("reflect", 0.12)
    // Dew on the glass (off at 0): fine, low, soft beads in three sizes, as water sits on frosted glass. Each clears the
    // frosting under it and catches the light where it is bright. The ring shakes them, and with `dewWipe` clears the
    // finer ones as it passes.
    s("dew", 0.0); s("dewCell", 0.0055); s("dewCellGrow", 1.8); s("dewDensity", 0.6); s("dewDensityBig", 0.12)
    s("dewSize", 0.42); s("dewSizeMin", 0.2); s("dewSag", 0.08); s("dewSteep", 0.6); s("dewEdge", 0.6)
    s("dewPatch", 0.5); s("dewPatchScale", 9.0); s("dewLow", 0.0); s("dewLowFrom", -0.25); s("dewLowTo", 0.2)
    s("dewLens", 0.35); s("dewClear", 0.5); s("dewTransmit", 0.6); s("dewSparkle", 0.25)
    s("dewRim", 0.0); s("dewRimStart", 0.68); s("dewGlint", 0.0); s("dewGlintTilt", 0.15); s("dewShake", 0.05)
    s("dewStart", 0.0); s("dewGrow", 0.0); s("dewSpread", 0.0)
    s("dewWipe", 0.0); s("dewWipeSoft", 0.05); s("dewWipeClear", 0.0); s("dewWipeBig", 0.0)
    // Over the real desktop (set when a desktop screenshot is given): how dark it gets, how much of it shows through
    // the glass, how blurred and how bent it is there.
    s("desktop", 0.0); s("desktopDim", 0.93); s("desktopThrough", 0.45); s("desktopBlur", 6.0); s("desktopRefract", 0.6)
    // Over the live desktop instead: a transparent window whose alpha darkens what is behind it.
    s("overlay", 0.0)
    s("tonemapHue", 0.0); s("tonemapSoft", 0.0)
    s("supersample", 4.0)
    // The app's: the card's centre (the whole scene moves with it) and the overlay's opacity.
    v2("origin", 0.0, 0.0)
    s("fade", 1.0)
    return list
  }()

  /// The study's base for every variant.
  public static let base = #"""
  {"dew": 1.0, "dewWipe": 1.0, "dewWipeBig": 1.0, "dewWipeClear": 0.5, "dewWipeSoft": 0.06}
  """#

  /// the pick (signin-variants-k.json's `signin`).
  public static let signin = #"""
  {"horizonY": -0.305, "sunFrom": [0.0, -0.45], "sunR": 0.04, "sunI": 7.4735, "sunEdge": 2.0, "sunLowI": 1.4984, "groundBlock": 0.92, "groundDark": 0.85, "groundFade": 0.03, "bandWidth": 0.3576, "bandHeight": 0.1234, "bandI": 2.2754, "haloR": 0.1037, "haloI": 1.8291, "bloomR": 0.1256, "bloomI": 0.2234, "skyI": 0.85, "skyCurve": 0.1652, "skyHeight": 1.2, "tonemapHue": 0.6468, "exposure": 0.7381, "haze": 0.3898, "roseI": 0.0075, "roseCol": [1.1298, 0.4537, 0.7201], "glowLow": [1.0359, 0.2502, 0.1552], "sunLow": [1.0, 0.6858, 0.0616], "skyHorizon": [0.24, 0.11, 0.15], "skyTop": [0.025, 0.035, 0.12], "horizonSoft": 0.02, "scatterI": 0.1409, "scatterR": 0.5, "sunTo": [0.0, -0.317], "paneHalf": [0.4226618705035971, 0.2517985611510791], "paneRadius": 0.014388489208633094, "undimDur": 3.1, "undimMid": 8.1, "undimMidLevel": 0.45, "undimEnd": 8.95}
  """#

  public struct UnknownName: Error, Equatable {
    public let name: String
  }

  /// The parameters live over the desktop, in `defaults`' order: the base and `variant` over the defaults, the sheet
  /// under the card, one sample per pixel, drawn as a transparent overlay.
  public static func values(variant: String = signin, sheet: GlassRippleSheet, fade: Double = 1) throws -> [Float] {
    var values = Dictionary(uniqueKeysWithValues: defaults.map { ($0.name, $0.value) })
    try apply(base, to: &values)
    try apply(variant, to: &values)
    values["paneHalfX"] = Float(sheet.halfSize.width)
    values["paneHalfY"] = Float(sheet.halfSize.height)
    values["paneRadius"] = Float(sheet.cornerRadius)
    values["originX"] = Float(sheet.center.x)
    values["originY"] = Float(sheet.center.y)
    values["fade"] = Float(fade)
    values["overlay"] = 1
    values["supersample"] = 1
    values["desktop"] = 0
    return defaults.map { values[$0.name] ?? $0.value }
  }

  /// Where each name is in `values`' list.
  public static let index: [String: Int] = Dictionary(uniqueKeysWithValues: defaults.enumerated().map { ($0.element.name, $0.offset) })

  /// JSON overrides: a number sets a scalar, [x, y] `<name>X`/`Y` and [r, g, b] `<name>R`/`G`/`B`.
  static func apply(_ json: String, to values: inout [String: Float]) throws {
    guard let overrides = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
      throw UnknownName(name: "(not an object)")
    }
    for (key, value) in overrides {
      var pairs: [(String, Float)] = []
      if let n = value as? NSNumber {
        pairs = [(key, n.floatValue)]
      } else if let a = value as? [NSNumber], a.count == 2 {
        pairs = [(key + "X", a[0].floatValue), (key + "Y", a[1].floatValue)]
      } else if let a = value as? [NSNumber], a.count == 3 {
        pairs = [(key + "R", a[0].floatValue), (key + "G", a[1].floatValue), (key + "B", a[2].floatValue)]
      }
      guard !pairs.isEmpty else { throw UnknownName(name: key) }
      for (name, v) in pairs {
        guard values[name] != nil else { throw UnknownName(name: name) }
        values[name] = v
      }
    }
  }
}
