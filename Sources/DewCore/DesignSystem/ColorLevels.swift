import AppKit

/// Dew's foundation colors (design rule C16): four backgrounds and four text levels, all made from one theme's background
/// (Background 1, the base) by one formula, stepped in OKLCH (`OKLCH`), where equal steps look equal at any hue.
///
/// Backgrounds: each level moves the base's lightness one even step (darker on a light base, lighter on a dark one) and
/// keeps its hue, with a little more of its color each step, so a stack (a key on a dialog, a field in a card) stands
/// apart and stays the theme's color. Mixing an ink over the base instead (the formula before) lost the color: a cool
/// ink over a warm base cancels toward gray, and #FFFCFA's steps came out a flat gray.
///
/// Text and icons are the same on every theme (design rule C9): Light's words on a light base, Dark's on a dark one (`fixedLight` / `fixedDark`), an ink, not a gray (Dew's
/// navy at four lightnesses; near white in Dark's hue). Only where a theme's base would put a level under its floor on
/// Background 4 is it moved, the least it takes, a small lightness step at a time.
///
/// Light, Dark and System draw fixed values: the formula's results on Brand zero, written out (`fixedLight`,
/// `fixedDark`), and a test holds the formula to them. Magic, Personal and Incognito run the same formula on their own
/// background, so their layers, words and the emboss's light (`rim(on:)`) keep the same steps and the same contrast.
public struct ColorLevels: Hashable, Sendable {
  /// Background 1, opaque.
  public let base: RGBA
  /// The base is light (HSLuv lightness 50 or more, `prefersLightScheme`): darker levels and dark text.
  public let isLight: Bool
  /// Background 1 (the base) to Background 4.
  public let backgrounds: [RGBA]
  /// Background 1 to 4 see-through, for glass: a deep shade in the level's own hue at a low opacity, which over the base
  /// is the level (Background 1's is clear). Over glass the desktop shows through it as it does through the glass, and
  /// it moves any surface under it as far as the solid step moves the base.
  public let glass: [RGBA]
  /// Text: primary, secondary, tertiary, disabled.
  public let texts: [RGBA]
  /// A raised face with no fill of its own (a favorite, Ask Dew's key, a chip on the frame; design rule G13) at rest,
  /// hovered and picked, see-through (`raisedFace`).
  public let raised: [RGBA]

  public init(base: RGBA) {
    let base = RGBA(r: base.r, g: base.g, b: base.b)
    let isLight = base.prefersLightScheme
    let start = base.oklch
    let growth = Swift.min(start.c * Self.chromaGrowth, Self.chromaGrowthCap)
    let backgrounds = (0..<4).map { i -> RGBA in
      i == 0 ? base : RGBA(oklch: OKLCH(l: start.l + Double(i) * (isLight ? -Self.lightStep : Self.darkStep),
                                         c: start.c + Double(i) * growth, h: start.h))
    }
    let glass = backgrounds.map { Self.seeThrough($0, over: base) }
    let deepest = backgrounds[backgrounds.count - 1]
    var texts: [RGBA] = []
    for (fixed, floor) in zip(isLight ? Self.lightWords : Self.darkWords, Self.textFloor) {
      var text = fixed
      // A base the fixed words can't hold the floor on (a mid-dark Personal color) moves them further, a small
      // lightness step at a time, in their own hue and color.
      let tone = fixed.oklch
      var lightness = tone.l
      while let floor, text.contrastRatio(with: deepest) < floor, lightness > 0.005, lightness < 0.995 {
        lightness += isLight ? -0.005 : 0.005
        text = RGBA(oklch: OKLCH(l: lightness, c: tone.c, h: tone.h))
      }
      texts.append(text)
    }
    self.base = base
    self.isLight = isLight
    self.backgrounds = backgrounds
    self.glass = glass
    self.texts = texts
    let recipe = [GlassRecipe.raised, GlassRecipe.raisedHover, GlassRecipe.raisedSelected]
    raised = recipe.map { Self.raisedFace(opacity: isLight ? $0.light : $0.dark, over: base) }
  }

  /// A raised face over `base`: the glass recipe's white at its own `opacity` (`GlassRecipe.raised` …), so it stays as
  /// see-through, tinted so that over the base it is as light as the white makes it but in the base's own hue with its
  /// color kept. White alone drains a colorful base: a light green frame (OKLCH chroma 0.065) came out cream under
  /// white 42 % (0.037); tinted, 0.060. As far as the base is colorful (`rimTint`, as the emboss's light): Brand zero's
  /// near-neutral bases keep the recipe's white, so Light, Dark and System draw exactly `NSColor.raisedWhite` and its
  /// steps.
  static func raisedFace(opacity: Double, over base: RGBA) -> RGBA {
    let white = RGBA(r: 1, g: 1, b: 1, a: opacity)
    let tone = base.oklch
    let share = Swift.min(1, Swift.max(0, (tone.c - rimTint.from) / (rimTint.full - rimTint.from)))
    guard share > 0 else { return white }
    let lit = white.composited(over: base)
    let shown = lit.oklch
    // The white's lightness in the base's hue, at the base's chroma (or the white's, if more); mixed in OKLab by how
    // colorful the base is.
    let kept = RGBA(oklch: OKLCH(l: shown.l, c: Swift.max(shown.c, tone.c), h: tone.h)).oklab
    let from = lit.oklab
    let l = from.l + (kept.l - from.l) * share, a = from.a + (kept.a - from.a) * share
    let b = from.b + (kept.b - from.b) * share
    let hue = atan2(b, a) * 180 / .pi
    let face = RGBA(oklch: OKLCH(l: l, c: (a * a + b * b).squareRoot(), h: hue < 0 ? hue + 360 : hue))
    // The shade that, at the white's opacity, lies on the base as `face` (as near as sRGB holds).
    func shade(_ to: Double, _ from: Double) -> Double { Swift.min(1, Swift.max(0, from + (to - from) / opacity)) }
    return RGBA(r: shade(face.r, base.r), g: shade(face.g, base.g), b: shade(face.b, base.b), a: opacity)
  }

  /// `level` as a shade over `base`: the step from the base to the level carried on as far as sRGB allows, less
  /// `glassHeadroom`, at the opacity that makes it the level over the base. The deeper the shade, the more it moves a
  /// darker or lighter surface under it (a light window's glass over a dark desktop), as the solid step moves the base.
  static func seeThrough(_ level: RGBA, over base: RGBA) -> RGBA {
    guard level != base else { return RGBA(r: level.r, g: level.g, b: level.b, a: 0) }
    var least = 0.0
    for (to, from) in [(level.r, base.r), (level.g, base.g), (level.b, base.b)] {
      let d = to - from
      if d < 0, from > 0 { least = Swift.max(least, -d / from) }
      if d > 0, from < 1 { least = Swift.max(least, d / (1 - from)) }
    }
    guard least > 0 else { return RGBA(r: level.r, g: level.g, b: level.b, a: 0) }
    let a = Swift.min(1, least * glassHeadroom)
    func tint(_ to: Double, _ from: Double) -> Double { Swift.min(1, Swift.max(0, from + (to - from) / a)) }
    return RGBA(r: tint(level.r, base.r), g: tint(level.g, base.g), b: tint(level.b, base.b), a: a)
  }

  /// Background 2 (one step from `base`) without building the full level set, text contrast floors, or raised faces.
  public static func background2(base: RGBA) -> RGBA {
    let base = RGBA(r: base.r, g: base.g, b: base.b)
    let isLight = base.prefersLightScheme
    let start = base.oklch
    let growth = Swift.min(start.c * chromaGrowth, chromaGrowthCap)
    return RGBA(oklch: OKLCH(l: start.l + (isLight ? -lightStep : darkStep), c: start.c + growth, h: start.h))
  }

  // MARK: The emboss's light

  /// The thin light along a raised part's top (the emboss's, `Emboss`) on `face`, the fill it lies on: white on a light
  /// base, near white in the base's hue on a dark one, as bright as it takes to read the same on every face (a square root of how far it has to go, so a
  /// colored face isn't left unlit): full on a near-white key, about a third on a mandarin one, a quarter on a dark
  /// one. On a colorful base (Magic's and Personal's) the light takes the face's own color instead, lifted (`rimLift`), as
  /// a colored key's lit edge does, as far as the base is colorful (`rimTint`): Brand zero's bases are near neutral, so
  /// Light, Dark and System keep their white light on their fixed faces.
  public func rim(on face: RGBA) -> RimLight {
    Self.rim(base: base, isLight: isLight, on: face)
  }

  /// The emboss's light on `face` over `base` without building a full `ColorLevels`.
  public static func rim(base: RGBA, on face: RGBA) -> RimLight {
    let base = RGBA(r: base.r, g: base.g, b: base.b)
    return rim(base: base, isLight: base.prefersLightScheme, on: face)
  }

  private static func rim(base: RGBA, isLight: Bool, on face: RGBA) -> RimLight {
    let tone = base.oklch
    // The neutral light: white on a light base (any tint would only dim it on a near-white key); near white in the base's
    // hue on a dark one.
    let neutral = isLight ? RGBA(r: 1, g: 1, b: 1)
      : RGBA(oklch: OKLCH(l: Self.rimLightness, c: Swift.min(Self.rimChromaCap, tone.c * 0.5), h: tone.h))
    let share = Swift.min(1, Swift.max(0, (tone.c - Self.rimTint.from) / (Self.rimTint.full - Self.rimTint.from)))
    var color = neutral
    if share > 0 {
      let lit = RGBA(r: face.r, g: face.g, b: face.b).oklch
      let lift = isLight ? Self.rimLift.light : Self.rimLift.dark
      let top = isLight ? Self.rimLift.lightest : Self.rimLift.darkest
      let tinted = RGBA(oklch: OKLCH(l: Swift.min(top, lit.l + lift), c: lit.c + Self.rimLift.chroma, h: lit.h)).oklab
      // Mixed in OKLab, so the hue turns straight from the neutral light's to the face's.
      let white = neutral.oklab
      let l = white.l + (tinted.l - white.l) * share, a = white.a + (tinted.a - white.a) * share
      let b = white.b + (tinted.b - white.b) * share
      let hue = atan2(b, a) * 180 / .pi
      color = RGBA(oklch: OKLCH(l: l, c: (a * a + b * b).squareRoot(), h: hue < 0 ? hue + 360 : hue))
    }
    // As bright as the neutral light would read (its opacity times how far it is from the face): a tinted light is
    // closer to its face, so it takes more opacity for the same lift, not a dimmer edge.
    let opaque = RGBA(r: face.r, g: face.g, b: face.b)
    let reach = ((isLight ? Self.lightRimStep : Self.darkRimStep) * Swift.max(0.001, neutral.oklabDistance(to: opaque))).squareRoot()
    let peak = Swift.min(1, reach / Swift.max(0.001, color.oklabDistance(to: opaque)))
    return RimLight(color: color, peak: peak)
  }

  /// The light on the theme's key face, Background 2: what a raised part with no face of its own takes.
  public var rim: RimLight { rim(on: backgrounds[1]) }

  // MARK: The formula's numbers

  /// The OKLab lightness between two background levels: down on a light base, up on a dark one (even ~0.03
  /// steps).
  public static let lightStep = 0.030
  public static let darkStep = 0.032
  /// Each level adds this share of the base's chroma, at most `chromaGrowthCap`: a deeper level is a touch richer, never
  /// grayer (a near-white base stays near white).
  public static let chromaGrowth = 0.2
  public static let chromaGrowthCap = 0.004
  /// How far short of sRGB's edge a see-through level's shade stops (its opacity over the least it could take).
  public static let glassHeadroom = 1.15
  /// Text (and icons) primary, secondary, tertiary and disabled on every light base and every dark one: Light's and
  /// Dark's written-out words (`fixedLight.texts`, `fixedDark.texts`). Light's are Dew's ink, #15171E's navy hue, at
  /// OKLCH lightness 0.29, 0.42, 0.53 and 0.66 (chroma about 0.023); Dark's near white in Dark's hue at 0.93,
  /// 0.80, 0.70 and 0.54, a touch more color as they dim.
  static let lightWords = fixedLight.texts.compactMap { RGBA(hex: $0) }
  static let darkWords = fixedDark.texts.compactMap { RGBA(hex: $0) }
  /// The least contrast each text level keeps on Background 4, the deepest surface words sit on (a pressed key, a
  /// selected row), so it keeps it on every level: primary 7:1, secondary 4.5:1 (text, design rule C10), tertiary 3:1
  /// (icons and hints), disabled none.
  public static let textFloor: [Double?] = [7, Contrast.text, Contrast.icon, nil]
  /// The emboss's light on a dark base: its lightness and most chroma; and the OKLab step it aims for on its face, light
  /// and dark.
  public static let rimLightness = 0.99
  public static let rimChromaCap = 0.01
  public static let lightRimStep = 0.06
  public static let darkRimStep = 0.068
  /// A base this colorful (OKLCH chroma) starts tinting the light with its face's color, and this colorful tints it
  /// fully: Brand zero's bases (about 0.003 light, 0.013 dark) and Incognito's stay below it.
  public static let rimTint = (from: 0.015, full: 0.025)
  /// A tinted light against its face (OKLCH): this much lighter on a light base and on a dark one, at most `lightest` /
  /// `darkest`, and this much more colorful, so a pale face's light still shows its hue.
  public static let rimLift = (light: 0.10, dark: 0.4, lightest: 0.97, darkest: 0.92, chroma: 0.03)

  /// Brand zero, light and dark: the two bases of the fixed themes. Dark's hue is the light theme's ink.
  public static let lightZero = RGBA(r: 1, g: 252.0 / 255, b: 250.0 / 255)
  public static let darkZero = RGBA(r: 21.0 / 255, g: 23.0 / 255, b: 30.0 / 255)

  // MARK: The fixed values (Light, Dark, System)

  /// Light: Background 1 to 4, then text primary, secondary, tertiary and disabled (the formula on #FFFCFA).
  public static let fixedLight = (backgrounds: ["FFFCFA", "F5F2EF", "ECE8E5", "E2DEDB"],
                                  texts: ["272B38", "484C5B", "686B78", "8F929B"])
  /// Dark: the same, on #15171E.
  public static let fixedDark = (backgrounds: ["15171E", "1C1E27", "232630", "2A2E3A"],
                                 texts: ["E7E8EB", "BCBDC3", "9C9EA5", "6C6E77"])
}

/// The emboss's light (`ColorLevels.rim(on:)`): its color and its opacity where it's brightest.
public struct RimLight: Hashable, Sendable {
  public let color: RGBA
  public let peak: Double
  public init(color: RGBA, peak: Double) { self.color = color; self.peak = peak }
}

/// The levels as the colors views draw with, for one theme: each a light/dark pair (`ColorLevels` for each
/// appearance), so it follows the window's (System, Personal's Auto). Equal when their levels are.
public struct ThemeLevels: Equatable, Sendable {
  public let light: ColorLevels
  public let dark: ColorLevels
  /// The window, the sidebar, a dialog's or a menu's glass: the theme's background.
  public let background1: NSColor
  /// Set on Background 1: a key at rest, a field, a well, a card, the title bar.
  public let background2: NSColor
  /// A hovered key or row, a selected row with no accent, a thing set on Background 2.
  public let background3: NSColor
  /// A pressed key or row; the deepest a word sits on.
  public let background4: NSColor
  /// Background 2 to 4 see-through, for glass: a deep shade in the level's hue (`ColorLevels.glass`). Over the base it is the
  /// level; over glass the desktop shows through it as it does through the glass.
  public let background2Glass: NSColor
  public let background3Glass: NSColor
  public let background4Glass: NSColor
  /// Titles, body text, values.
  public let textPrimary: NSColor
  /// Supporting text, subtitles, a quiet key's words.
  public let textSecondary: NSColor
  /// Hints, placeholders, icons beside words.
  public let textTertiary: NSColor
  /// What can't be used now.
  public let textDisabled: NSColor
  /// A raised face with no fill of its own (a favorite, Ask Dew's key, a chip on the frame; design rule G13), at rest,
  /// hovered and picked (`ColorLevels.raised`): the recipe's white on Light, Dark and System (`NSColor.raisedWhite`,
  /// `raisedWhiteHover`, `raisedWhiteSelected`), the theme's own color lifted on Magic and Personal.
  public let raised: NSColor
  public let raisedHover: NSColor
  public let raisedSelected: NSColor
  /// Glass at rest that rises when picked (a favorite, Ask Dew), and what its hover lays over it: frosted, the raised
  /// face, which is milky on any base it can be lighter than. On a near-white one (Light, Magic on a white page, the
  /// palest Personal ones) white glass shows nothing, so it's Background 2 see-through, the address field's: a step down
  /// in the window's own color. Never a solid level at part strength: the glass takes the desktop's color, and the
  /// level's near-gray over it is a gray or pink patch. Not on a deeper Personal base, where a deeper level is beige or
  /// gray, nor in dark, where it's a hole in the window.
  public let resting: NSColor
  public let restingHover: NSColor
  /// Each role's mark (3:1) and ink (4.5:1) on this theme's own four backgrounds (design rule C17, `Role`), computed on
  /// first read so theme switches don't run 20 contrast searches up front.
  private let roleCache: RoleCache

  /// The role's mark on this theme: an icon, a dot, a state mark (`Contrast.icon` on every level).
  public func mark(_ role: Role) -> NSColor { roleCache.color(role, ink: false) }
  /// The role's ink on this theme: words (`Contrast.text` on every level).
  public func ink(_ role: Role) -> NSColor { roleCache.color(role, ink: true) }

  public init(light: ColorLevels, dark: ColorLevels) {
    self.init(light: light, dark: dark, lightHex: nil, darkHex: nil)
  }

  /// A theme's levels from its background: resolved in the light and the dark appearance, the formula on each.
  public init(base: NSColor) {
    let lightBase = base.rgba(for: Self.aqua)
    let darkBase = base.rgba(for: Self.darkAqua)
    if lightBase == darkBase {
      let one = ColorLevels(base: lightBase)
      self.init(light: one, dark: one)
    } else {
      self.init(light: ColorLevels(base: lightBase), dark: ColorLevels(base: darkBase))
    }
  }

  private init(light: ColorLevels, dark: ColorLevels, lightHex: (backgrounds: [String], texts: [String])?,
               darkHex: (backgrounds: [String], texts: [String])?) {
    self.light = light
    self.dark = dark
    // The fixed themes draw the written-out values; any other theme the formula's.
    func values(_ levels: ColorLevels, _ hex: (backgrounds: [String], texts: [String])?) -> (backgrounds: [RGBA], texts: [RGBA]) {
      guard let hex else { return (levels.backgrounds, levels.texts) }
      return (hex.backgrounds.compactMap { RGBA(hex: $0) }, hex.texts.compactMap { RGBA(hex: $0) })
    }
    let l = values(light, lightHex), d = values(dark, darkHex)
    func pair(_ light: RGBA, _ dark: RGBA) -> NSColor { .dynamic(light: light, dark: dark) }
    background1 = pair(l.backgrounds[0], d.backgrounds[0])
    background2 = pair(l.backgrounds[1], d.backgrounds[1])
    background3 = pair(l.backgrounds[2], d.backgrounds[2])
    background4 = pair(l.backgrounds[3], d.backgrounds[3])
    func glass(_ level: Int) -> NSColor { pair(light.glass[level], dark.glass[level]) }
    background2Glass = glass(1)
    background3Glass = glass(2)
    background4Glass = glass(3)
    textPrimary = pair(l.texts[0], d.texts[0])
    textSecondary = pair(l.texts[1], d.texts[1])
    textTertiary = pair(l.texts[2], d.texts[2])
    textDisabled = pair(l.texts[3], d.texts[3])
    raised = pair(light.raised[0], dark.raised[0])
    raisedHover = pair(light.raised[1], dark.raised[1])
    raisedSelected = pair(light.raised[2], dark.raised[2])
    let nearWhite = light.base.oklch.l >= Self.nearWhite
    resting = pair(nearWhite ? light.glass[1] : light.raised[0], dark.raised[0])
    restingHover = pair(nearWhite ? light.glass[1] : light.raised[1], dark.raised[1])
    roleCache = RoleCache(lightBackgrounds: l.backgrounds, darkBackgrounds: d.backgrounds)
  }

  /// Lazily resolves role marks and inks against this theme's four light and dark backgrounds.
  private final class RoleCache: @unchecked Sendable {
    private let lock = NSLock()
    private let lightBackgrounds: [RGBA]
    private let darkBackgrounds: [RGBA]
    private var marks: [Role: NSColor] = [:]
    private var inks: [Role: NSColor] = [:]

    init(lightBackgrounds: [RGBA], darkBackgrounds: [RGBA]) {
      self.lightBackgrounds = lightBackgrounds
      self.darkBackgrounds = darkBackgrounds
    }

    func color(_ role: Role, ink: Bool) -> NSColor {
      lock.lock()
      if let hit = ink ? inks[role] : marks[role] {
        lock.unlock()
        return hit
      }
      lock.unlock()
      let minimum = ink ? Contrast.text : Contrast.icon
      let resolved = NSColor.dynamic(light: role.fill.light.reaching(minimum, over: lightBackgrounds),
                                     dark: role.fill.dark.reaching(minimum, over: darkBackgrounds))
      lock.lock()
      if ink { inks[role] = resolved } else { marks[role] = resolved }
      lock.unlock()
      return resolved
    }
  }

  /// A light base from this OKLCH lightness up has no room for a lighter face to show on it.
  static let nearWhite = 0.95

  /// A line's and a strong line's opacity over the primary words (`NSColor.line`, `lineStrong`).
  public static let lineOpacity = 0.09
  public static let lineStrongOpacity = 0.28

  /// Light, Dark and System: the fixed values on Brand zero.
  public static let fixed = ThemeLevels(light: ColorLevels(base: ColorLevels.lightZero), dark: ColorLevels(base: ColorLevels.darkZero),
                                        lightHex: ColorLevels.fixedLight, darkHex: ColorLevels.fixedDark)

  public static func == (lhs: ThemeLevels, rhs: ThemeLevels) -> Bool { lhs.light == rhs.light && lhs.dark == rhs.dark }

  /// The levels for one appearance.
  public func levels(dark: Bool) -> ColorLevels { dark ? self.dark : light }

  /// The emboss's light on `face` (opaque, or see-through over the base), in the light or the dark appearance: no face,
  /// Background 2's (`ColorLevels.rim`).
  public func rim(dark: Bool, on face: RGBA? = nil) -> RimLight {
    let levels = levels(dark: dark)
    guard let face else { return levels.rim }
    return levels.rim(on: face.a < 1 ? face.composited(over: levels.base) : face)
  }

  /// The emboss's light on `face` over `background` without building or caching a full `ThemeLevels`.
  public static func rim(for background: NSColor, dark: Bool, on face: RGBA) -> RimLight {
    let base = background == .staticBackground
      ? (dark ? ColorLevels.darkZero : ColorLevels.lightZero)
      : background.rgba(for: dark ? Self.darkAqua : Self.aqua)
    let opaque = face.a < 1 ? face.composited(over: base) : face
    return ColorLevels.rim(base: base, on: opaque)
  }

  /// The levels over `background` (a theme's background, as views are given it): `fixed` for Brand zero (the static
  /// background, or one that resolves to its colors), else the formula on it (`formula(on:)`).
  @MainActor public static func of(_ background: NSColor) -> ThemeLevels {
    if background == .staticBackground { return fixed }
    let key = Resolved(light: background.rgba(for: aqua), dark: background.rgba(for: darkAqua))
    if key.light == ColorLevels.lightZero && key.dark == ColorLevels.darkZero { return fixed }
    return formula(key)
  }

  /// `init(base:)`, kept for the backgrounds last asked about. It reads only the background's light and dark values, so
  /// a palette made new (a swipe's preview has its own) or a dynamic color made again takes the levels another worked
  /// out for the same background.
  @MainActor public static func formula(on background: NSColor) -> ThemeLevels {
    formula(Resolved(light: background.rgba(for: aqua), dark: background.rgba(for: darkAqua)))
  }

  @MainActor private static func formula(_ key: Resolved) -> ThemeLevels {
    if let hit = formulas[key] { return hit }
    let light = ColorLevels(base: key.light)
    let levels = ThemeLevels(light: light, dark: key.dark == key.light ? light : ColorLevels(base: key.dark))
    if formulas.count >= 128 { formulas.removeAll(keepingCapacity: true) }
    formulas[key] = levels
    return levels
  }

  private struct Resolved: Hashable {
    let light: RGBA
    let dark: RGBA
  }
  @MainActor private static var formulas: [Resolved: ThemeLevels] = [:]
  private static var aqua: NSAppearance { NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing() }
  private static var darkAqua: NSAppearance { NSAppearance(named: .darkAqua) ?? NSAppearance.currentDrawing() }
}

/// The fixed levels (Light, Dark, System), resolved per appearance: for what's drawn with no theme of its own (a badge,
/// a card's art). A view in a themed window reads its palette's `levels` instead, which follow Magic and Personal.
public extension NSColor {
  static let background1 = ThemeLevels.fixed.background1
  static let background2 = ThemeLevels.fixed.background2
  static let background3 = ThemeLevels.fixed.background3
  static let background4 = ThemeLevels.fixed.background4
  /// Background 2 to 4 see-through (`ThemeLevels.background2Glass`), the fixed themes': for fills on glass with no
  /// palette at hand (a menu's rows, a Settings card).
  static let background2Glass = ThemeLevels.fixed.background2Glass
  static let background3Glass = ThemeLevels.fixed.background3Glass
  static let background4Glass = ThemeLevels.fixed.background4Glass
  /// Text and icons, the same on every theme (design rule C16): titles, values and the glyph of a control that says
  /// something; supporting words and a toolbar's glyphs; hints, placeholders and icons beside words; what can't be used
  /// now. A theme's `levels` hold the same words, moved only where its base would put one under its floor.
  static let textPrimary = ThemeLevels.fixed.textPrimary
  static let textSecondary = ThemeLevels.fixed.textSecondary
  static let textTertiary = ThemeLevels.fixed.textTertiary
  static let textDisabled = ThemeLevels.fixed.textDisabled
  /// A hairline, divider, border or outline: the primary words at 9 %.
  static let line = textPrimary.opacity(ThemeLevels.lineOpacity)
  /// A line that must stand out (a drop outline, a track's edge, a focus ring's track): the primary words at 28 %.
  static let lineStrong = textPrimary.opacity(ThemeLevels.lineStrongOpacity)
}
