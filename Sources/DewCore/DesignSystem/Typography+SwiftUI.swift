import SwiftUI

// SwiftUI's side of DewFont (Typography.swift): kept apart so the AppKit twin registers the fonts
// without SwiftUI.

public extension DewFont {
  /// PostScript name of the brand font named instance used for `weight` (the font has Light 228,
  /// Regular 336, Medium 470, Semibold 617, Bold 767 and Heavy 900 instances).
  static func brandPostScriptName(for weight: Font.Weight) -> String {
    switch weight {
    case .ultraLight, .thin, .light: return "BrandDisplay-Light"
    case .medium: return "BrandDisplay-Medium"
    case .semibold: return "BrandDisplay-Semibold"
    case .bold: return "BrandDisplay-Bold"
    case .heavy, .black: return "BrandDisplay-Heavy"
    default: return "BrandDisplay-Regular"
    }
  }

  /// The brand font at `size` (old uses: 55 bold "welcome home", 28 bold onboarding titles, Recap
  /// 26 semibold / 17 medium / 14 medium). Registers the font on first use.
  static func display(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
    registerBundledFonts()
    return .custom(brandPostScriptName(for: weight), size: size)
  }

  /// Press Start 2P, the pixel font, at `size` (it has one weight). Registers the font on first use.
  static func pixel(_ size: CGFloat) -> Font {
    registerBundledFonts()
    return .custom(pixelPostScriptName, size: size)
  }
}
