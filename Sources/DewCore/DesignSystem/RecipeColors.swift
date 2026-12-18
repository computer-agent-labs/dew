import AppKit

/// A role's or the accent's color laid over a surface as a tint (design rule C18): a chip or a row it marks, a match it
/// highlights, a danger key's hover. Four steps, never another opacity; the color itself (or its mark or ink) for a
/// fill that is the color, not a tint of it.
public enum TintStep: Double, CaseIterable, Sendable {
  /// A quiet wash: a reply bubble, a selected row's resting tint.
  case faint = 0.10
  /// A hovered tinted thing, a soft highlight.
  case soft = 0.16
  /// A selected chip, a found match, a pressed tinted key.
  case medium = 0.25
  /// The strongest wash, still a tint: an active state that must read on glass.
  case strong = 0.35
}

public extension NSColor {
  /// This color as a tint over a surface, at one of the four steps (`TintStep`).
  func tint(_ step: TintStep) -> NSColor { opacity(step.rawValue) }
}

/// The glass recipes' own whites and blacks (design rules G2, G13, G14 and §9's recipes) and the scrims, as tokens: the
/// only white or black at an opacity a view draws. A shadow's black (`shadowBlack`) takes its recipe's opacity on the
/// layer (`shadowOpacity`) or in its picture.
public extension NSColor {
  /// A raised face on glass with no fill of its own (a favorite, Ask Dew's key, a chip on the frame): white 42 % in
  /// light, 6 % in dark (G13).
  static let raisedWhite = NSColor.dynamic(light: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.raised.light),
                                           dark: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.raised.dark))
  /// The same face hovered: white 56 % / 10 %.
  static let raisedWhiteHover = NSColor.dynamic(light: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.raisedHover.light),
                                                dark: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.raisedHover.dark))
  /// The same face picked (a chosen tile, a segmented control's chosen half): white 85 % / 13 %, a step past hovered.
  static let raisedWhiteSelected = NSColor.dynamic(light: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.raisedSelected.light),
                                                   dark: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.raisedSelected.dark))
  /// A keycap's glass, lit from above (recipe 2): white 95 % at its top to 55 % at its bottom in light, 17 % to 6 % in
  /// dark.
  static let keycapTop = NSColor.dynamic(light: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.keycapTop.light),
                                         dark: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.keycapTop.dark))
  static let keycapBottom = NSColor.dynamic(light: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.keycapBottom.light),
                                            dark: RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.keycapBottom.dark))
  /// A keycap's side under its face (recipe 2): black 14 % / 40 %.
  static let keycapSide = NSColor.dynamic(light: RGBA(r: 0, g: 0, b: 0, a: GlassRecipe.keycapSide.light),
                                          dark: RGBA(r: 0, g: 0, b: 0, a: GlassRecipe.keycapSide.dark))
  /// The scrim under a modal or a popup (the window behind it dimmed): black 10 %.
  static let scrim = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: GlassRecipe.scrim)
  /// A stronger scrim (a sheet over the window, a game's veil): black 22 %.
  static let scrimStrong = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: GlassRecipe.scrimStrong)
  /// A shadow's color: black, at its recipe's opacity on the layer or in its picture.
  static let shadowBlack = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
}

/// The recipes' opacities, light / dark (design rules G2, G13, G14, §9).
public enum GlassRecipe {
  public static let raised = (light: 0.42, dark: 0.06)
  public static let raisedHover = (light: 0.56, dark: 0.10)
  public static let raisedSelected = (light: 0.85, dark: 0.13)
  public static let keycapTop = (light: 0.95, dark: 0.17)
  public static let keycapBottom = (light: 0.55, dark: 0.06)
  public static let keycapSide = (light: 0.14, dark: 0.40)
  /// Quieter words or a glyph on the accent (a shortcut's keys, a close glyph): the on-accent ink at 80 %.
  public static let onAccentQuiet = 0.8
  public static let scrim = 0.10
  public static let scrimStrong = 0.22
}
