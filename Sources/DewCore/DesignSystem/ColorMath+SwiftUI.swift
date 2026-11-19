import AppKit
import SwiftUI

// SwiftUI `Color`'s side of the theme colour maths (ColorMath.swift): kept apart so the AppKit twin
// compiles the maths without SwiftUI.

// MARK: - SwiftUI Color (dynamic, per appearance)

extension Color {
  /// Static colour from theme maths (extended sRGB).
  public init(rgba: RGBA) {
    self.init(nsColor: NSColor(themeRGBA: rgba))
  }

  /// A colour whose value is computed per appearance (`NSColor(name:dynamicProvider:)`).
  public static func dynamic(_ provider: @escaping @Sendable (NSAppearance) -> NSColor) -> Color {
    Color(nsColor: NSColor(name: nil, dynamicProvider: provider))
  }

  /// `Color.dynamicColor(light:dark:)`.
  public static func dynamic(light: Color, dark: Color) -> Color {
    let light = NSColor(light), dark = NSColor(dark)
    return .dynamic { ColorMath.isDark($0) ? dark : light }
  }

  /// Light/dark pair of theme-maths values.
  public static func dynamic(light: RGBA, dark: RGBA) -> Color {
    guard light != dark else { return Color(rgba: light) }
    let lightColor = NSColor(themeRGBA: light), darkColor = NSColor(themeRGBA: dark)
    return .dynamic { ColorMath.isDark($0) ? darkColor : lightColor }
  }

  /// Components as the theme maths sees them in `appearance` (raw components of the resolved
  /// colour; Display-P3 assets are *not* converted).
  /// Use `srgbRGBA(for:)` when handing a colour to the engine.
  public func rgba(for appearance: NSAppearance) -> RGBA {
    NSColor(self).themeRGBA(in: appearance) ?? RGBA(r: 0, g: 0, b: 0, a: 0)
  }

  /// Gamut-mapped sRGB components in `appearance` (for `BrowserConfig.backgroundColor` etc.).
  public func srgbRGBA(for appearance: NSAppearance) -> RGBA {
    var converted: NSColor?
    let ns = NSColor(self)
    appearance.performAsCurrentDrawingAppearance {
      converted = ns.usingColorSpace(.sRGB)
    }
    guard let converted else { return rgba(for: appearance) }
    return RGBA(r: converted.redComponent, g: converted.greenComponent, b: converted.blueComponent, a: converted.alphaComponent)
  }

  public func hsluv(for appearance: NSAppearance) -> HSLuvColor { rgba(for: appearance).hsluv }
  public func hpluv(for appearance: NSAppearance) -> HPLuvColor { rgba(for: appearance).hpluv }

  public func isBasicallyMonochrome(for appearance: NSAppearance) -> Bool {
    rgba(for: appearance).isBasicallyMonochrome
  }

  /// `Color.colorSchemeToUse` in `appearance`.
  public func preferredColorScheme(for appearance: NSAppearance) -> ColorScheme {
    rgba(for: appearance).prefersLightScheme ? .light : .dark
  }

  /// Applies `operation` per appearance, memoised.
  func applying(_ operation: @escaping @Sendable (_ isDark: Bool) -> ColorOperation) -> Color {
    let source = NSColor(self)
    return .dynamic { appearance in
      guard let rgba = source.themeRGBA(in: appearance) else { return source }
      let result = ColorOperationCache.colorOperations.value(for: rgba, operation: operation(ColorMath.isDark(appearance)))
      return NSColor(themeRGBA: result)
    }
  }

  /// `Color.highlighted(_:)`, resolved per appearance. See `RGBA.highlighted(_:)`.
  public func highlighted(_ amount: HighlightAmount) -> Color {
    applying { _ in .highlight(amount: amount.rawValue, uncapped: false) }
  }

  public func highlighted(_ amount: HighlightAmount?) -> Color {
    guard let amount else { return self }
    return highlighted(amount)
  }

  public func highlightedUncapped(_ amount: HighlightAmount?) -> Color {
    guard let amount else { return self }
    return applying { _ in .highlight(amount: amount.rawValue, uncapped: true) }
  }

  /// `Color.lighten(by:invertInDarkMode:)`: lighter in light mode, darker in dark mode by default.
  public func lighten(by amount: Double, invertInDarkMode: Bool = true) -> Color {
    applying { .lighten(amount: amount, invertInDarkMode: invertInDarkMode, isDark: $0) }
  }

  public func darken(by amount: Double, invertInDarkMode: Bool = true) -> Color {
    lighten(by: -amount, invertInDarkMode: invertInDarkMode)
  }

  public func rotateHue(by amount: Double) -> Color {
    applying { _ in .rotateHue(amount) }
  }

  public func saturate(by amount: Double) -> Color {
    applying { _ in .saturate(amount) }
  }

  public func withHue(_ hue: Double) -> Color {
    applying { _ in .withHue(hue) }
  }

  public func withLightness(_ lightness: Double) -> Color {
    applying { _ in .withLightness(lightness) }
  }

  public func withSaturation(_ saturation: Double) -> Color {
    applying { _ in .withSaturation(saturation) }
  }

  public var roundedToHPLuv: Color {
    applying { _ in .roundedToHPLuv }
  }

  /// `Color.monoChromeSafe`: monochrome colours get a readable lightness per appearance.
  public var monoChromeSafe: Color {
    applying { .monoChromeSafe(isDark: $0) }
  }

  /// `NSColor.matchHue(to:threshold:)` with both colours resolved in the same appearance.
  public func matchHue(to other: Color, threshold: Double? = nil) -> Color {
    let source = NSColor(self), target = NSColor(other)
    return .dynamic { appearance in
      guard let rgba = source.themeRGBA(in: appearance) else { return source }
      guard let toMatch = target.themeRGBA(in: appearance) else { return source }
      return NSColor(themeRGBA: ColorOperationCache.colorOperations.value(for: rgba, operation: .matchHue(toMatch, threshold: threshold)))
    }
  }
}
