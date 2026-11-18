import AppKit
import Observation
import SwiftUI

/// The user's theme setting. Persist the raw value; default `.magic`.
public enum ColorSchemeSetting: String, CaseIterable, Codable, Sendable {
  case light, dark, system, magic
  /// Your own colours, picked with the theme picker (`CustomTheme`, 2026-11-09).
  case custom

  public static let `default`: ColorSchemeSetting = .magic

  public var icon: String {
    switch self {
    case .light: return "☀️"
    case .dark: return "🌙"
    case .system: return "💻"
    case .magic: return "🔮"
    case .custom: return "🎨"
    }
  }

  public var title: String {
    switch self {
    case .light: return "Light"
    case .dark: return "Dark"
    case .system: return "System"
    case .magic: return "Magic"
    case .custom: return "Custom"
    }
  }

  /// Plain text: the Change color scheme picker and Settings show it as is (dogfood 2026-11-06).
  public var subtitle: String {
    switch self {
    case .light, .dark: return ""
    case .system: return "Automatically switch between Light and Dark to match your system theme."
    case .magic: return "Magically matches the active webpage. It was custom built by the Dew team to help you focus!"
    case .custom: return "Your own colours, from the theme picker."
    }
  }

  /// "🔮 Magic" etc.
  public var displayTitle: String { "\(icon) \(title)" }

  /// Appearance forced on web content: light/dark force it, system and magic follow the system
  /// (magic does not force pages dark). nil = follow system.
  public var webViewColorScheme: ColorScheme? {
    switch self {
    case .light: return .light
    case .dark: return .dark
    case .system, .magic, .custom: return nil
    }
  }
}

/// The page tint that drives the magic theme: either the brand static background (dynamic light/dark
/// asset) or a concrete, already quantised colour.
public enum PageColor: Hashable, Sendable {
  case staticBackground
  case color(RGBA)
}

/// Raw colour inputs of the active page, as reported by the engine.
public struct PageColors: Equatable, Sendable {
  /// Sampled colour of the page's top rows (`BrowserState.pageTopColor`; old `_sampledPageTopColor`).
  public var sampledTop: RGBA?
  /// `<meta name="theme-color">` (`BrowserState.themeColor`).
  public var themeColor: RGBA?
  /// Page / under-page background colour.
  public var background: RGBA?
  /// Favicon key colour (`KeyColorExtraction.colors(of:precision: .low, adjustAccent: true).accent`).
  public var faviconAccent: RGBA?
  /// Site-specific accent override, raw (old: Slack sidebar theme colour).
  public var accentOverride: RGBA?

  public init(sampledTop: RGBA? = nil, themeColor: RGBA? = nil, background: RGBA? = nil, faviconAccent: RGBA? = nil, accentOverride: RGBA? = nil) {
    self.sampledTop = sampledTop
    self.themeColor = themeColor
    self.background = background
    self.faviconAccent = faviconAccent
    self.accentOverride = accentOverride
  }

  /// Inputs from the engine's page state (`pageTopColor`, `themeColor`); background and favicon
  /// accent come from elsewhere (under-page colour, `KeyColorExtraction` on the favicon).
  public init(state: BrowserState, background: RGBA? = nil, faviconAccent: RGBA? = nil, accentOverride: RGBA? = nil) {
    self.init(sampledTop: state.pageTopColor, themeColor: state.themeColor, background: background, faviconAccent: faviconAccent, accentOverride: accentOverride)
  }

  /// `BrowserTab.pageColor`: sampled top ?? theme ?? background (each `roundedToHPLuv`); near-white or
  /// unsaturated light pages → static background, light pages on a dark system → static
  /// background, otherwise the colour `.highlighted(.low)`.
  public func pageColor(systemIsDark: Bool) -> PageColor? {
    guard let raw = sampledTop ?? themeColor ?? background else { return nil }
    let color = raw.roundedToHPLuv()
    let hp = color.hpluv
    if hp.lightness > 98 || hp.pastelSaturation < 10 && hp.lightness > 30 { return .staticBackground }
    if hp.lightness > 65 && systemIsDark { return .staticBackground }
    return .color(color.highlighted(.low))
  }

  /// Title-bar colour: sampled top ?? background (both `roundedToHPLuv`). Theme colour is not used.
  public var pageTitleColor: RGBA? {
    (sampledTop ?? background)?.roundedToHPLuv()
  }

  /// Colour of the toolbar band atop the page's card (the unified top bar, any theme): sampled top ?? theme colour ??
  /// background, unrounded, so the band meets the page's top without a seam.
  public var toolbarColor: RGBA? {
    sampledTop ?? themeColor ?? background
  }

  /// `BrowserTab.updatePageAccentColor`: override ?? theme colour → accent ?? sampled top → accent ??
  /// favicon accent (each `roundedToAccent(failable: true)`; raw inputs, not quantised).
  public func accentCandidate(targetSaturation: Double = ColorMath.defaultColorfulTargetSaturation) -> RGBA? {
    if let override = accentOverride?.roundedToAccent(failable: true, targetSaturation: targetSaturation) { return override }
    if let theme = themeColor?.roundedToAccent(failable: true, targetSaturation: targetSaturation) { return theme }
    if let top = sampledTop?.roundedToAccent(failable: true, targetSaturation: targetSaturation) { return top }
    return faviconAccent
  }

  /// `Palette.pageAccentColor` for this page (without the previous-page memory): monochrome
  /// candidates (only possible from the favicon) are dropped unless `includeFaviconColor`.
  public func pageAccentColor(includeFaviconColor: Bool, targetSaturation: Double = ColorMath.defaultColorfulTargetSaturation) -> RGBA? {
    guard let candidate = accentCandidate(targetSaturation: targetSaturation) else { return nil }
    return !includeFaviconColor && candidate.isBasicallyMonochrome ? nil : candidate
  }
}

/// Colours derived from the new-page wallpaper. See `KeyColorExtraction.colors(of:)`.
public struct WallpaperColors: Equatable, Sendable {
  /// Image average colour, `roundedToHPLuv` → palette background.
  public var average: RGBA?
  /// Best light-appearance background colour among the key colours (`roundedToHPLuv`).
  public var neutral: RGBA?
  /// Best dark-appearance background colour (the dark half of `neutral`).
  public var neutralDark: RGBA?
  /// Most colourful key colour (lightness/saturation adjusted) → palette accent.
  public var accent: RGBA?
  /// 5th key colour.
  public var mid: RGBA?

  public init(average: RGBA? = nil, neutral: RGBA? = nil, neutralDark: RGBA? = nil, accent: RGBA? = nil, mid: RGBA? = nil) {
    self.average = average
    self.neutral = neutral
    self.neutralDark = neutralDark
    self.accent = accent
    self.mid = mid
  }

  /// `ImageColors.isBasicallyMonochrome`.
  public var isBasicallyMonochrome: Bool {
    accent == mid && accent?.isBasicallyMonochrome == true
  }
}

/// The app theme, with no singleton: the owner feeds it the active page's colours
/// (`apply(page:)`), the wallpaper
/// (`apply(wallpaper:)`) and a few UI states, and views read the resulting colours. Inject with
/// `.environment(palette)`; read with `@Environment(Palette.self)`.
///
/// Outputs are computed once per input change and cached, so view bodies never run HSLuv
/// (dynamic colours are additionally memoised per appearance).
@MainActor
@Observable
public final class Palette {
  // MARK: Inputs

  /// Theme setting (`UserPreferences.preferredColorScheme`).
  public var setting: ColorSchemeSetting {
    didSet { if oldValue != setting { recompute() } }
  }

  /// Whether the system appearance is dark (`ColorSchemeSetting.systemColorScheme`). Update it
  /// from `NSApp.effectiveAppearance`; it affects the page-colour rules.
  public var systemIsDark: Bool {
    didSet { if oldValue != systemIsDark { updatePageState(); recompute() } }
  }

  /// Old `includeFaviconColor`: magic + focus mode + no sidebar + no top bar (+ not animating).
  /// Allows monochrome (favicon) accents.
  public var includeFaviconColor: Bool {
    didSet { if oldValue != includeFaviconColor { recompute() } }
  }

  /// Old `showBackground` / onboarding: the new-page wallpaper drives the colours.
  public var showsWallpaper: Bool {
    didSet { if oldValue != showsWallpaper { recompute() } }
  }

  /// The window's frame is Liquid Glass (macOS 26+, not in full screen; `AppState.frameIsGlass`): the frame shows
  /// what's behind the window through glass tinted with `background`, so views drawn on it (the sidebar, the
  /// stoplights row) leave it clear (`frameFill`) and highlight with a translucent chip (`frameHighlight`).
  public var glassFrame = false

  /// An incognito workspace is current (`AppState.updatePalette`): the chrome takes the Ink glass look (`InkGlass`),
  /// dark whatever the theme and the Mac's appearance are, and Magic takes no colour from the
  /// page or the wallpaper meanwhile. Only Dew's chrome: web content keeps its own colours (`webContentColorScheme`).
  public var incognito: Bool {
    didSet { if oldValue != incognito { recompute() } }
  }

  /// The Custom theme's colours (`Preferences.customTheme`), used while `setting` is `.custom`.
  public var customTheme: CustomTheme = .default {
    didSet { if oldValue != customTheme { recompute() } }
  }

  // MARK: Outputs on the frame

  /// How much of `background` fills the glass frame (and a mini-window's glass) in a dark or light window: 85 % dark,
  /// 65 % light, fixed rather than a Clear ↔ Tinted slider. The views pass the appearance they render
  /// in (the theme's, Magic's from the page, or the system's, live). The rest is the desktop through the glass, frosted
  /// as much as System Settings › Appearance › Liquid Glass says (`NSGlassTintAmount`, which AppKit reads at launch).
  /// In the max-glass twin, `--dew-glass-fill=` (`MaxGlass.fill`) replaces both, for every glass style alike.
  public static func glassFillOpacity(dark: Bool) -> Double {
    #if DEW_MAX_GLASS
    if let fill = MaxGlass.fill { return fill.opacity(dark: dark) }
    #endif
    return dark ? 0.85 : 0.65
  }

  /// How much of `background` fills the frame's glass here: almost opaque in incognito (`InkGlass.glassFillOpacity`),
  /// else by appearance (`glassFillOpacity(dark:)`), a touch more for a bold Custom theme (`frameGlassBoost`).
  /// In the max-glass twin, `--dew-glass-fill=` is exact here (no Custom boost), so glass is compared at one fill;
  /// incognito keeps its own.
  public func frameGlassFillOpacity(dark: Bool) -> Double {
    #if DEW_MAX_GLASS
    if !incognito, let fill = MaxGlass.fill { return fill.opacity(dark: dark) }
    #endif
    return incognito ? InkGlass.glassFillOpacity : min(1, Self.glassFillOpacity(dark: dark) + frameGlassBoost)
  }

  /// Fill for views drawn on the frame or the floating sidebar's panel that hide what's under them (the tab list's
  /// section headers): the frame colour, or nothing on glass (the glass is under them).
  public var frameFill: Color { glassFrame ? .clear : background }

  /// Hover / pseudo-selection chip on the frame (workspace tiles, rows): `background.highlighted(.low)`, or on glass a
  /// translucent black that darkens a light window's glass and a translucent white that brightens a dark one's. The
  /// appearance follows the frame's lightness (Magic's frames are snapped to dark or light ones, `roundedToHPLuv`), so
  /// the chip always contrasts with the theme's part of the glass; over any desktop it changes the lightness by at least
  /// the `highlighted(.low)` step. Not a white chip on light glass: at 50 % it's invisible over a near-white frame.
  public var frameHighlight: Color { glassFrame ? Self.glassHighlight : background.highlighted(.low) }

  /// The selected page's pill and the selected workspace tile, on the frame: their accent tint, or in incognito the
  /// neutral white of the Ink glass look (`InkGlass.selection` / `tileSelection`; nil = the caller's accent tint).
  public var neutralSelection: (page: Color, tile: Color)? { incognito ? (InkGlass.selection, InkGlass.tileSelection) : nil }

  private static let glassHighlight = Color.dynamic(light: Color.black.opacity(0.08), dark: Color.white.opacity(0.1))

  // MARK: Outputs

  /// Window frame colour (behind cards, sidebar and top bar).
  public private(set) var background: Color = .staticBackground
  /// Title-bar pill colour.
  public private(set) var titleBar: Color = .staticBackground
  /// Accent (mandarin unless magic found a page/wallpaper accent).
  public private(set) var accent: Color = .accentMain
  /// Secondary accent (fig, or the accent re-hued to 273.2).
  public private(set) var accentAlt: Color = .accentSide
  /// Raspberry, or the accent in magic mode.
  public private(set) var accentComplement: Color = .accentComplement
  /// Accent for "here" modifiers (pink fallback).
  public private(set) var accentHereModifier: Color = Swatch.pink
  /// The Custom theme's frame gradient, top-leading to bottom-trailing (nil: the frame is `background`, flat).
  public private(set) var frameGradient: [Color]?
  /// How much grain lies over the frame (the Custom theme's, 0 otherwise): the grain layer's opacity.
  public private(set) var frameGrain: Double = 0
  /// How much more of `background` fills the frame's glass (the Custom theme's: up to 4 points at full intensity, so a
  /// bold theme reads a little more solid, deliberately only slightly; 0 otherwise).
  public private(set) var frameGlassBoost: Double = 0
  /// Window appearance; nil = follow the system.
  public private(set) var preferredColorScheme: ColorScheme?
  /// Title-bar appearance; nil = follow the system.
  public private(set) var titleBarColorScheme: ColorScheme?

  /// `preferredColorScheme`, with "follow the system" spelled out (the system's appearance, `systemIsDark`): what a
  /// window's SwiftUI root asks for. SwiftUI keeps the last scheme it was given when asked for nil, so a window that had
  /// been dark (the Dark theme, a dark page in Magic, an incognito workspace) stayed dark on a light Mac after going
  /// back to following the system.
  public var resolvedColorScheme: ColorScheme { preferredColorScheme ?? (systemIsDark ? .dark : .light) }

  /// Appearance forced on web content (nil = follow system; magic never forces it).
  public var webContentColorScheme: ColorScheme? { setting.webViewColorScheme }

  // MARK: State

  @ObservationIgnored private var page: PageColors?
  @ObservationIgnored private var wallpaper: WallpaperColors?
  @ObservationIgnored private var pageColor: PageColor?
  @ObservationIgnored private var pageTitleColor: RGBA?
  @ObservationIgnored private var pageAccentColor: RGBA?
  @ObservationIgnored private var lastPageColor: PageColor?
  @ObservationIgnored private var lastPageTitleColor: RGBA?
  @ObservationIgnored private var lastPageAccentColor: RGBA?
  @ObservationIgnored private var lastInputs: Inputs?
  /// The colourful target saturation, fixed at creation.
  @ObservationIgnored public let colorfulTargetSaturation: Double

  public init(setting: ColorSchemeSetting = .magic, systemIsDark: Bool = false, includeFaviconColor: Bool = false, showsWallpaper: Bool = false,
              incognito: Bool = false) {
    self.setting = setting
    self.systemIsDark = systemIsDark
    self.includeFaviconColor = includeFaviconColor
    self.showsWallpaper = showsWallpaper
    self.incognito = incognito
    self.colorfulTargetSaturation = ColorMath.colorfulTargetSaturation(systemIsDark: systemIsDark)
    recompute()
  }

  /// Convenience for the `NSApp.effectiveAppearance` observer. The same appearance again writes
  /// nothing: an observed property's write re-renders its readers even when the value is the same.
  public func updateSystemAppearance(_ appearance: NSAppearance) {
    let dark = ColorMath.isDark(appearance)
    if Self.writesEqualUpdates || dark != systemIsDark { systemIsDark = dark }
  }

  /// `DEW_PALETTE_WRITE_ALWAYS=1` (set once by the app, `AppState.paletteWritesAlways`): every input written re-derives
  /// and rewrites the outputs as before, even when they come out the same (perf comparison). Off: an update whose
  /// outputs equal the current ones writes no state, so nothing re-renders.
  public static var writesEqualUpdates = false

  /// The page colours last fed with `apply(page:)` (diagnostics / E2E).
  public var appliedPage: PageColors? { page }

  /// Feed the active page's colours. `nil` = no active tab or a new page: clears the page colours
  /// *and* the previous-page memory. A page with no colours yet keeps showing the previous
  /// page's colours until its own arrive.
  public func apply(page: PageColors?) {
    self.page = page
    updatePageState()
    recompute()
  }

  /// Feed the wallpaper colours (used while `showsWallpaper`).
  public func apply(wallpaper: WallpaperColors?) {
    self.wallpaper = wallpaper
    recompute()
  }

  // MARK: Page state

  private func updatePageState() {
    guard let page else {
      pageColor = nil
      pageTitleColor = nil
      pageAccentColor = nil
      lastPageColor = nil
      lastPageTitleColor = nil
      lastPageAccentColor = nil
      return
    }
    let newPageColor = page.pageColor(systemIsDark: systemIsDark)
    if newPageColor != pageColor {
      if let pageColor { lastPageColor = pageColor }
      pageColor = newPageColor
    }
    let newTitleColor = page.pageTitleColor
    if newTitleColor != pageTitleColor {
      if let pageTitleColor { lastPageTitleColor = pageTitleColor }
      pageTitleColor = newTitleColor
    }
    let newAccent = page.accentCandidate(targetSaturation: colorfulTargetSaturation)
    if newAccent != pageAccentColor {
      if let pageAccentColor { lastPageAccentColor = pageAccentColor }
      pageAccentColor = newAccent
    }
  }

  // MARK: Derivation

  private struct Inputs: Equatable {
    var incognito: Bool
    var setting: ColorSchemeSetting
    var systemIsDark: Bool
    var pageColor: PageColor?
    var titleSource: TitleSource?
    var accentSource: RGBA?
    var customTheme: CustomTheme?
  }

  /// Title colour: a concrete colour, or the wallpaper's light/dark neutral pair.
  private enum TitleSource: Equatable {
    case color(RGBA)
    case neutral(light: RGBA, dark: RGBA)
  }

  private func recompute() {
    let activeWallpaper = showsWallpaper ? wallpaper : nil
    let effectivePageColor: PageColor? = activeWallpaper.flatMap(wallpaperFrame) ?? pageColor ?? lastPageColor

    var titleSource: TitleSource?
    if let neutral = activeWallpaper?.neutral {
      titleSource = .neutral(light: neutral, dark: activeWallpaper?.neutralDark ?? neutral)
    } else if let title = pageTitleColor ?? lastPageTitleColor {
      titleSource = .color(title)
    }

    var pageAccent = pageAccentColor ?? lastPageAccentColor
    if !includeFaviconColor, pageAccent?.isBasicallyMonochrome == true {
      pageAccent = nil
    }
    let accentSource = pageAccent ?? activeWallpaper?.accent

    // Non-magic outputs don't depend on the page, so page changes don't republish them; nor do incognito's.
    let isMagic = setting == .magic && !incognito
    // Magic's outputs read the Mac's appearance only through the page colour (in `pageColor`, from `updatePageState` and
    // `wallpaperFrame`) and for a wallpaper's neutral title colour when no page colour sets the window's appearance
    // (`titleBar` below). Elsewhere a light ↔ dark change gives the same outputs: they aren't written again.
    let readsSystem: Bool
    if Self.writesEqualUpdates {
      readsSystem = isMagic
    } else if case .neutral? = titleSource, isMagic {
      if case .color? = effectivePageColor { readsSystem = false } else { readsSystem = true }
    } else {
      readsSystem = false
    }
    let inputs = Inputs(incognito: incognito, setting: setting, systemIsDark: readsSystem && systemIsDark, pageColor: isMagic ? effectivePageColor : nil,
                        titleSource: isMagic ? titleSource : nil, accentSource: isMagic ? accentSource : nil,
                        customTheme: setting == .custom && !incognito ? customTheme : nil)
    guard inputs != lastInputs else { return }
    lastInputs = inputs

    frameGradient = nil
    frameGrain = 0
    frameGlassBoost = 0
    guard !incognito else {
      // Ink glass: the frame and the toolbar bands ink, the brand accents (their dark shades), always dark.
      background = InkGlass.frame
      titleBar = InkGlass.band
      accent = .accentMain
      accentAlt = .accentSide
      accentComplement = .accentComplement
      accentHereModifier = Swatch.pink
      preferredColorScheme = .dark
      titleBarColorScheme = .dark
      return
    }

    if setting == .custom {
      applyCustom(customTheme)
      return
    }

    guard setting == .magic else {
      background = .staticBackground
      titleBar = Self.staticTitleBar
      accent = .accentMain
      accentAlt = .accentSide
      accentComplement = .accentComplement
      accentHereModifier = Swatch.pink
      preferredColorScheme = setting == .light ? .light : setting == .dark ? .dark : nil
      titleBarColorScheme = preferredColorScheme
      return
    }

    // accent / accentHereModifier: (page accent ?? wallpaper accent)?.monoChromeSafe ?? fallback
    let magicAccent: Color? = accentSource.map(Self.monoChromeSafeColor)
    accent = magicAccent ?? .accentMain
    accentHereModifier = magicAccent ?? Swatch.pink
    accentComplement = accent

    // accentAlt: fig when the accent is monochrome, else the accent re-hued to 273.2
    if let accentSource {
      accentAlt = Self.accentAlt(for: accentSource)
    } else {
      accentAlt = Self.mandarinAlt
    }

    // background: page colour; the static background is hue-matched to the accent
    switch effectivePageColor {
    case nil:
      background = .staticBackground
    case .staticBackground?:
      background = Color.staticBackground.matchHue(to: accent)
    case .color(let color)?:
      background = Self.isStaticBackground(color) ? Color.staticBackground.matchHue(to: accent) : Color(rgba: color)
    }

    // Appearance: from page colour lightness; static background (or none) follows the system.
    switch effectivePageColor {
    case .color(let color)?:
      preferredColorScheme = color.prefersLightScheme ? .light : .dark
    case .staticBackground?, nil:
      preferredColorScheme = nil
    }

    // titleBar: page title colour ?? background.highlighted(.low), and the appearance on it.
    switch titleSource {
    case nil:
      titleBar = background.highlighted(.low)
      titleBarColorScheme = nil
    case .color(let color)?:
      titleBar = Color(rgba: color)
      titleBarColorScheme = color.prefersLightScheme ? .light : .dark
    case let .neutral(light, dark)?:
      // The wallpaper's neutral for the window's appearance (the wallpaper average's, else the Mac's), chosen here with
      // its own appearance: a light/dark pair resolved by the window while the appearance came from the Mac gave dark
      // controls on the dark neutral of a dark wallpaper on a light Mac (and the reverse).
      let windowIsDark = preferredColorScheme.map { $0 == .dark } ?? systemIsDark
      let resolved = (windowIsDark ? dark : light).highlighted(.low)
      titleBar = Color(rgba: resolved)
      titleBarColorScheme = resolved.prefersLightScheme ? .light : .dark
    }
  }

  /// The Custom theme (`CustomTheme`): its frame colour and gradient on the HSLuv rails, its accent (mandarin for a grey
  /// main dot), its grain, and its appearance (auto follows the Mac, so its colours are light/dark pairs).
  private func applyCustom(_ theme: CustomTheme) {
    let fixedDark: Bool? = theme.appearance == .auto ? nil : theme.appearance == .dark
    func color(_ make: (Bool) -> RGBA) -> Color {
      if let fixedDark { return Color(rgba: make(fixedDark)) }
      return .dynamic(light: make(false), dark: make(true))
    }
    background = color { theme.frameColor(dark: $0) }
    titleBar = background.highlighted(.low)
    if theme.isGradient, let light = theme.frameGradient(dark: false), let dark = theme.frameGradient(dark: true) {
      frameGradient = zip(light, dark).map { pair in
        if let fixedDark { return Color(rgba: fixedDark ? pair.1 : pair.0) }
        return .dynamic(light: pair.0, dark: pair.1)
      }
    }
    frameGrain = theme.grainOpacity
    frameGlassBoost = 0.04 * theme.intensity
    if let lightAccent = theme.accent(dark: false), let darkAccent = theme.accent(dark: true) {
      accent = color { $0 ? darkAccent : lightAccent }
      accentAlt = color { ($0 ? darkAccent : lightAccent).withHue(273.2) }
    } else {
      accent = .accentMain
      accentAlt = .accentSide
    }
    accentComplement = accent
    accentHereModifier = theme.hasOwnAccent ? accent : Swatch.pink
    preferredColorScheme = fixedDark.map { $0 ? .dark : .light }
    titleBarColorScheme = preferredColorScheme
  }

  /// The frame colour from the wallpaper (New Page, an empty workspace, setup): its average when that is light on a light
  /// Mac or dark on a dark one, else its neutral for the Mac's appearance, else the static background. With no website to
  /// follow, Magic follows the Mac, so an empty workspace isn't light on a dark Mac under a light wallpaper.
  private func wallpaperFrame(_ wallpaper: WallpaperColors) -> PageColor? {
    guard let average = wallpaper.average else { return nil }
    if average.prefersLightScheme != systemIsDark { return .color(average) }
    if let neutral = systemIsDark ? wallpaper.neutralDark : wallpaper.neutral, neutral.prefersLightScheme != systemIsDark {
      return .color(neutral)
    }
    return .staticBackground
  }

  private static let staticTitleBar = Color.staticBackground.highlighted(.low)
  private static let mandarinAlt = Color.accentMain.withHue(273.2)
  private static let staticBackgroundHexes: Set<String> = [RGBA(r: 1, g: 252 / 255, b: 250 / 255).hex, RGBA(r: 21 / 255, g: 23 / 255, b: 30 / 255).hex]

  /// Old code compared `pageColor.hex` with `staticBackground.hex` (either appearance).
  private static func isStaticBackground(_ color: RGBA) -> Bool {
    staticBackgroundHexes.contains(color.hex)
  }

  private static func monoChromeSafeColor(_ color: RGBA) -> Color {
    guard color.isBasicallyMonochrome else { return Color(rgba: color) }
    return .dynamic(light: color.monoChromeSafe(isDark: false), dark: color.monoChromeSafe(isDark: true))
  }

  private static func accentAlt(for source: RGBA) -> Color {
    let light = source.monoChromeSafe(isDark: false)
    let dark = source.monoChromeSafe(isDark: true)
    let lightAlt = light.isBasicallyMonochrome ? nil : light.withHue(273.2)
    let darkAlt = dark.isBasicallyMonochrome ? nil : dark.withHue(273.2)
    switch (lightAlt, darkAlt) {
    case let (l?, d?):
      return .dynamic(light: l, dark: d)
    case (nil, nil):
      return .accentSide
    default:
      let fig = BrandColor.fig.nsColor
      let lightColor = lightAlt.map(NSColor.init(themeRGBA:)) ?? fig
      let darkColor = darkAlt.map(NSColor.init(themeRGBA:)) ?? fig
      return .dynamic { ColorMath.isDark($0) ? darkColor : lightColor }
    }
  }
}

/// Incognito's look, "Ink glass": the Liquid Glass frame kept but almost opaque ink; neutral white selections; the
/// toolbar bands ink too. Dark whatever the theme and the Mac's appearance are (`Palette.incognito`). No line around the
/// window: the ink frame, the top bar's tag and the hat-and-glasses icon say incognito.
public enum InkGlass {
  /// The frame (`#121216`); on glass it fills `glassFillOpacity` of it.
  public static let frame = Color(hexLiteral: "121216")
  /// How much of `frame` fills the glass: almost opaque (dark windows' glass is 85 %), a little of the desktop shows.
  public static let glassFillOpacity = 0.94
  /// The cards' toolbar bands, under the URL row (`#18181c`).
  public static let band = Color(hexLiteral: "18181c")
  /// A new incognito page (`#141417`).
  public static let newPage = Color(hexLiteral: "141417")
  /// The selected page's pill (white 9 %) and the selected workspace tile (white 12 %).
  public static let selection = Color.white.opacity(0.09)
  public static let tileSelection = Color.white.opacity(0.12)
  /// The top bar's "Incognito" tag: fig's dark shade (`#c1b4ff`) at 16 % under `#d9d1ff`.
  public static let tag = Color(hexLiteral: "c1b4ff").opacity(0.16)
  public static let tagText = Color(hexLiteral: "d9d1ff")
  /// Lazy Search's "Incognito" banner: fig at 14 % (`IncognitoSearchBanner`).
  public static let searchBanner = Color(hexLiteral: "c1b4ff").opacity(0.14)
  /// Secondary text on ink (`#96969d`).
  public static let mutedText = Color(hexLiteral: "96969d")
  /// Text on ink (`#ececee`).
  public static let text = Color(hexLiteral: "ececee")
}
