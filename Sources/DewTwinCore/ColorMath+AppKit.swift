import AppKit

// The AppKit twin's side of the theme colour maths: ColorMath+SwiftUI.swift's `Color` operations
// on `NSColor`, the same dynamic providers and the same memoised operations, so a colour resolves to the same components
// in either app. SwiftUI's `ColorScheme`, as a plain value with the same cases.

/// A window's or a view's appearance (SwiftUI's `ColorScheme`, the twin's own type).
public enum ColorScheme: Hashable, Sendable, CaseIterable {
  case light, dark

  /// The AppKit appearance for it: with Increase Contrast on, the high-contrast one, as SwiftUI's `.colorScheme` keeps it.
  public var appearance: NSAppearance? {
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    switch self {
    case .dark: return NSAppearance(named: contrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
    case .light: return NSAppearance(named: contrast ? .accessibilityHighContrastAqua : .aqua)
    }
  }
}

extension NSColor {
  /// A theme-maths colour (extended sRGB), public for the twin's app module (`NSColor(themeRGBA:)` is DewCore's own).
  public static func theme(_ rgba: RGBA) -> NSColor { NSColor(themeRGBA: rgba) }

  /// A colour whose value is computed per appearance (`NSColor(name:dynamicProvider:)`).
  public static func dynamic(_ provider: @escaping @Sendable (NSAppearance) -> NSColor) -> NSColor {
    NSColor(name: nil, dynamicProvider: provider)
  }

  /// `Color.dynamicColor(light:dark:)`.
  public static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
    .dynamic { ColorMath.isDark($0) ? dark : light }
  }

  /// Light/dark pair of theme-maths values.
  public static func dynamic(light: RGBA, dark: RGBA) -> NSColor {
    guard light != dark else { return NSColor(themeRGBA: light) }
    let lightColor = NSColor(themeRGBA: light), darkColor = NSColor(themeRGBA: dark)
    return .dynamic { ColorMath.isDark($0) ? darkColor : lightColor }
  }

  /// `Color(hex:)` (`RGB`, `RRGGBB` or `AARRGGBB`, sRGB).
  public convenience init?(hex: String) {
    guard let rgba = RGBA(hex: hex) else { return nil }
    self.init(themeRGBA: rgba)
  }

  /// `Color(hex:)` for compile-time literals.
  convenience init(hexLiteral: String) {
    self.init(themeRGBA: RGBA(hex: hexLiteral) ?? RGBA(r: 0, g: 0, b: 0, a: 0))
  }

  /// Components as the theme maths sees them in `appearance`.
  public func rgba(for appearance: NSAppearance) -> RGBA {
    themeRGBA(in: appearance) ?? RGBA(r: 0, g: 0, b: 0, a: 0)
  }

  /// Gamut-mapped sRGB components in `appearance` (for `BrowserConfig.backgroundColor` etc.).
  public func srgbRGBA(for appearance: NSAppearance) -> RGBA {
    var converted: NSColor?
    appearance.performAsCurrentDrawingAppearance { converted = self.usingColorSpace(.sRGB) }
    guard let converted else { return rgba(for: appearance) }
    return RGBA(r: converted.redComponent, g: converted.greenComponent, b: converted.blueComponent, a: converted.alphaComponent)
  }

  public func isBasicallyMonochrome(for appearance: NSAppearance) -> Bool { rgba(for: appearance).isBasicallyMonochrome }

  /// `Color.colorSchemeToUse` in `appearance`.
  public func preferredColorScheme(for appearance: NSAppearance) -> ColorScheme {
    rgba(for: appearance).prefersLightScheme ? .light : .dark
  }

  /// Applies `operation` per appearance, memoised (ColorMath+SwiftUI.swift's `applying`).
  func applying(_ operation: @escaping @Sendable (_ isDark: Bool) -> ColorOperation) -> NSColor {
    let source = self
    return .dynamic { appearance in
      guard let rgba = source.themeRGBA(in: appearance) else { return source }
      let result = ColorOperationCache.colorOperations.value(for: rgba, operation: operation(ColorMath.isDark(appearance)))
      return NSColor(themeRGBA: result)
    }
  }

  public func highlighted(_ amount: HighlightAmount) -> NSColor {
    applying { _ in .highlight(amount: amount.rawValue, uncapped: false) }
  }

  public func highlighted(_ amount: HighlightAmount?) -> NSColor {
    guard let amount else { return self }
    return highlighted(amount)
  }

  public func highlightedUncapped(_ amount: HighlightAmount?) -> NSColor {
    guard let amount else { return self }
    return applying { _ in .highlight(amount: amount.rawValue, uncapped: true) }
  }

  public func lighten(by amount: Double, invertInDarkMode: Bool = true) -> NSColor {
    applying { .lighten(amount: amount, invertInDarkMode: invertInDarkMode, isDark: $0) }
  }

  public func darken(by amount: Double, invertInDarkMode: Bool = true) -> NSColor {
    lighten(by: -amount, invertInDarkMode: invertInDarkMode)
  }

  public func rotateHue(by amount: Double) -> NSColor { applying { _ in .rotateHue(amount) } }
  public func saturate(by amount: Double) -> NSColor { applying { _ in .saturate(amount) } }
  public func withHue(_ hue: Double) -> NSColor { applying { _ in .withHue(hue) } }
  public func withLightness(_ lightness: Double) -> NSColor { applying { _ in .withLightness(lightness) } }
  public func withSaturation(_ saturation: Double) -> NSColor { applying { _ in .withSaturation(saturation) } }
  public var roundedToHPLuv: NSColor { applying { _ in .roundedToHPLuv } }
  public var monoChromeSafe: NSColor { applying { .monoChromeSafe(isDark: $0) } }

  /// `matchHue(to:threshold:)` with both colours resolved in the same appearance.
  public func matchHue(to other: NSColor, threshold: Double? = nil) -> NSColor {
    let source = self, target = other
    return .dynamic { appearance in
      guard let rgba = source.themeRGBA(in: appearance) else { return source }
      guard let toMatch = target.themeRGBA(in: appearance) else { return source }
      return NSColor(themeRGBA: ColorOperationCache.colorOperations.value(for: rgba, operation: .matchHue(toMatch, threshold: threshold)))
    }
  }

  /// SwiftUI's `Color.opacity(_:)`: the same colour at `alpha` times its own alpha, per appearance.
  public func opacity(_ alpha: Double) -> NSColor {
    let source = self
    return .dynamic { appearance in
      var resolved = source
      appearance.performAsCurrentDrawingAppearance { resolved = source.usingColorSpace(.extendedSRGB) ?? source }
      return resolved.withAlphaComponent(resolved.alphaComponent * alpha)
    }
  }

  /// This colour as `appearance` draws it (a `CGColor` for a layer, which doesn't follow the appearance by itself).
  ///
  /// A colour outside sRGB (the brand's Display P3 swatches: raspberry, mandarin, fig, and the accents made from them)
  /// comes back as a `CGColor` made from its extended-sRGB components. Core Animation clamps an NSColor's own `cgColor`
  /// (and a Display P3 or `converted(to:)` one) to sRGB before blending it, while one made with
  /// `CGColor(colorSpace: extendedSRGB, components:)` blends unclamped, as today's SwiftUI layers do (theirs are such
  /// colours): raspberry at 25 % on the light frame is red 255 in both, not the twin's 249 (19 Nov 2026,
  /// measured).
  public func cgColor(in appearance: NSAppearance) -> CGColor {
    var color = cgColor
    appearance.performAsCurrentDrawingAppearance { color = self.cgColor }
    return Self.composable(color)
  }

  private static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)

  /// `color` as Core Animation blends it unclamped: remade from its extended-sRGB components when they're outside sRGB.
  public static func composable(_ color: CGColor) -> CGColor {
    guard let space = color.colorSpace, space.model == .rgb, space.name != CGColorSpace.sRGB,
          let ext = extendedSRGB,
          let converted = space.name == CGColorSpace.extendedSRGB ? color : color.converted(to: ext, intent: .defaultIntent, options: nil),
          let c = converted.components, c.count == 4, c[0..<3].contains(where: { $0 > 1 || $0 < 0 }) else { return color }
    return CGColor(colorSpace: ext, components: c) ?? color
  }

  private static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!

  /// This colour as SwiftUI hands it to its layer (`cgColor(in:)` otherwise): a `CGColor` made from its extended sRGB
  /// components. A Display P3 brand colour (mandarin, raspberry, fig) has components past 1 there; at part opacity
  /// SwiftUI's layer keeps them and blends unclamped, while `NSColor.cgColor`'s colour is clamped to 1 when it's drawn
  /// (measured, 19 Nov: the selected page's pill, mandarin at 25 % over the frame, was (249, 220, 184) against
  /// today's (253, 220, 184); a test drew SwiftUI's red only from a `CGColor` built this way). For layers that
  /// stand in for a SwiftUI view of today's.
  public func swiftUICGColor(in appearance: NSAppearance) -> CGColor {
    var color: CGColor?
    appearance.performAsCurrentDrawingAppearance {
      guard let e = self.usingColorSpace(.extendedSRGB) else { return }
      color = CGColor(colorSpace: Self.extendedSRGB, components: [e.redComponent, e.greenComponent, e.blueComponent, e.alphaComponent])
    }
    return color ?? cgColor(in: appearance)
  }
}
