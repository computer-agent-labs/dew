import AppKit

/// What a color says (design rule C17): success, warning, information, error and star. Each role has its color in light
/// and in dark (`fill`), the words drawn on it (`onFill`), and two versions for Dew's own surfaces: a `mark` (an icon,
/// a dot, a small state mark) that reads at 3:1 and an `ink` (words) that reads at 4.5:1 on every background level
/// (design rule C10). These are the fixed themes'; a themed view takes its theme's (`palette.levels.mark(.success)`,
/// `ink(_:)`), which a Magic or Personal base deeper than Light's moves further. The marks and inks are the role's color with its OKLCH lightness moved the least it takes, in its
/// own hue and chroma, so a role keeps its color wherever it's drawn small.
///
/// Success, warning and information are the role palette's (malachite, sunrise and sky, light and dark, and the
/// words it draws on each); error is Dew's alert red; star is Dew's yellow, one value in both looks.
public enum Role: CaseIterable, Sendable {
  case success, warning, information, error, star

  /// The role's color in the light and the dark look: a fill, a large mark.
  public var fill: (light: RGBA, dark: RGBA) {
    switch self {
    case .success: return (Self.hex("00BC39"), Self.hex("05D346"))
    case .warning: return (Self.hex("F4810C"), Self.hex("FAA72D"))
    case .information: return (Self.hex("0CA0EB"), Self.hex("2EB6FA"))
    case .error: return (Self.hex("EA1942"), Self.hex("FF1D4A"))
    case .star: return (Self.hex("DDAB41"), Self.hex("DDAB41"))
    }
  }

  /// The words and glyphs drawn on `fill` (white on light, a deep shade of the role on dark).
  public var onFill: (light: RGBA, dark: RGBA) {
    switch self {
    case .success: return (Self.hex("FFFFFF"), Self.hex("03230D"))
    case .warning: return (Self.hex("FFFFFF"), Self.hex("251302"))
    case .information: return (Self.hex("FFFFFF"), Self.hex("08222E"))
    case .error: return (Self.hex("FFFFFF"), Self.hex("FFFFFF"))
    case .star: return (Self.hex("251302"), Self.hex("251302"))
    }
  }

  /// A mark in the role's color on Dew's surfaces: 3:1 on every background level (`Contrast.icon`).
  public var mark: (light: RGBA, dark: RGBA) {
    (fill.light.reaching(Contrast.icon, over: Self.lightLevels), fill.dark.reaching(Contrast.icon, over: Self.darkLevels))
  }

  /// Words in the role's color on Dew's surfaces: 4.5:1 on every background level (`Contrast.text`).
  public var ink: (light: RGBA, dark: RGBA) {
    (fill.light.reaching(Contrast.text, over: Self.lightLevels), fill.dark.reaching(Contrast.text, over: Self.darkLevels))
  }

  /// The levels words and marks sit on: the fixed themes' four backgrounds (Magic's and Personal's are as far from
  /// their words, design rule C16).
  static let lightLevels = ColorLevels.fixedLight.backgrounds.compactMap { RGBA(hex: $0) }
  static let darkLevels = ColorLevels.fixedDark.backgrounds.compactMap { RGBA(hex: $0) }

  private static func hex(_ value: String) -> RGBA { RGBA(hex: value) ?? RGBA(r: 0, g: 0, b: 0) }
}

extension RGBA {
  /// This color with its OKLCH lightness moved the least it takes to reach `minimum` contrast on every one of
  /// `backgrounds` (darker over light ones, lighter over dark ones), in its own hue and chroma (gamut-fitted). Itself
  /// when it already does. Opaque colors only: the contrast here ignores alpha (`minimumContrast` blends a translucent
  /// one over each background first).
  public func reaching(_ minimum: Double, over backgrounds: [RGBA]) -> RGBA {
    guard !backgrounds.isEmpty else { return self }
    let bgLums = backgrounds.map(\.relativeLuminance)
    func minContrast(_ color: RGBA) -> Double {
      let l = color.relativeLuminance
      var worst = Double.infinity
      for bg in bgLums {
        let hi = Swift.max(l, bg), lo = Swift.min(l, bg)
        let ratio = (hi + 0.05) / (lo + 0.05)
        if ratio < worst { worst = ratio }
      }
      return worst
    }
    guard minContrast(self) < minimum else { return self }
    let tone = oklch
    let darker = backgrounds.allSatisfy { $0.prefersLightScheme }
    var lightness = tone.l, moved = self
    while minContrast(moved) < minimum, lightness > 0.005, lightness < 0.995 {
      lightness += darker ? -0.005 : 0.005
      moved = RGBA(oklch: OKLCH(l: lightness, c: tone.c, h: tone.h), alpha: a)
    }
    return moved
  }
}

/// The roles on NSColor, each resolved per appearance.
public extension NSColor {
  /// Success: a fill or a large mark (malachite). `successMark` for an icon, `successInk` for words.
  static let success = role(.success, \.fill)
  static let successMark = role(.success, \.mark)
  static let successInk = role(.success, \.ink)
  static let onSuccess = role(.success, \.onFill)
  /// Warning, and something running: Dew is fixing it or it needs a look, not a failure (sunrise).
  static let warning = role(.warning, \.fill)
  static let warningMark = role(.warning, \.mark)
  static let warningInk = role(.warning, \.ink)
  static let onWarning = role(.warning, \.onFill)
  /// Information (sky).
  static let information = role(.information, \.fill)
  static let informationMark = role(.information, \.mark)
  static let informationInk = role(.information, \.ink)
  static let onInformation = role(.information, \.onFill)
  /// Error, failure, an alert (Dew's alert red).
  /// The catalog's alert red (it carries the high-contrast values too); the same as `Role.error.fill`.
  static let failure = Swatch.alertRed
  static let failureMark = role(.error, \.mark)
  static let failureInk = role(.error, \.ink)
  static let onFailure = role(.error, \.onFill)
  static let alert = failure
  /// A favorite's star (Dew's yellow).
  static let star = role(.star, \.fill)
  static let starMark = role(.star, \.mark)

  private static func role(_ role: Role, _ part: KeyPath<Role, (light: RGBA, dark: RGBA)>) -> NSColor {
    let pair = role[keyPath: part]
    return .dynamic(light: pair.light, dark: pair.dark)
  }
}
