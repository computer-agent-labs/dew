import AppKit
import SwiftUI

// SwiftUI's side of the brand colours and images (BrandColors.swift): kept apart so the AppKit twin
// compiles the catalog lookups without SwiftUI.

public extension BrandColor {
  var color: Color { Color(nsColor: nsColor) }

  /// The catalog colour as the light (or dark) appearance draws it, the same in both: for art that doesn't follow the
  /// appearance (the sign-in spark, the Update ready sketch) and for chrome that is always dark (incognito's ink glass).
  func color(dark: Bool) -> Color {
    guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return color }
    var resolved: CGColor?
    appearance.performAsCurrentDrawingAppearance { resolved = nsColor.cgColor }
    return resolved.flatMap { NSColor(cgColor: $0) }.map { Color(nsColor: $0) } ?? color
  }
}

extension Color {
  /// `Color(hex:)` (`Utilities/CodeExtensions/Color.swift`): `RGB`, `RRGGBB` or `AARRGGBB`, sRGB.
  public init?(hex: String) {
    guard let rgba = RGBA(hex: hex) else { return nil }
    self.init(rgba: rgba)
  }

  /// `Color(hex:)` for compile-time literals.
  init(hexLiteral: String) {
    self.init(rgba: RGBA(hex: hexLiteral) ?? RGBA(r: 0, g: 0, b: 0, a: 0))
  }
}

/// Code swatches.
public enum Swatch {
  public static let zero = BrandColor.zero.color
  public static let peachCarbon = BrandColor.peachCarbon.color
  public static let mandarin = BrandColor.mandarin.color
  public static let raspberry = BrandColor.raspberry.color
  public static let fig = BrandColor.fig.color
  public static let alertRed = BrandColor.alertRed.color
  public static let red = BrandColor.brandRed.color
  public static let orange = BrandColor.brandOrange.color
  public static let purple = BrandColor.brandPurple.color
  public static let blue = Color(hexLiteral: "82b6f5")
  public static let pink = Color(hexLiteral: "f695bf")
  public static let yellow = Color(hexLiteral: "ddab41")
  public static let green = Color(hexLiteral: "8bc341")
  public static let teal = Color(hexLiteral: "42ca7c")
}

/// Semantic brand colours.
public extension Color {
  /// `Brand/zero`: #FFFCFA light / #15171E dark. The non-magic app background.
  static let staticBackground = Swatch.zero
  /// `Brand/base` (unused by the old UI; kept for parity).
  static let base = BrandColor.base.color
  /// Mandarin (brand orange), the default accent: readable on light glass (`BrandColor.mandarinAccent`).
  static let accentMain = BrandColor.mandarinAccent.color
  /// Fig (brand purple), the default `accentAlt`.
  static let accentSide = Swatch.fig
  /// Raspberry, the default `accentComplement`.
  static let accentComplement = Swatch.raspberry
  static let peachCarbon = Swatch.peachCarbon
  static let alertRed = Swatch.alertRed
  static let alert = Swatch.alertRed
  static let failure = Swatch.alertRed
  static let success = Swatch.teal
  static let information = Swatch.blue
  static let star = Swatch.yellow
  static let dewAgent = Swatch.fig
  static let mildDanger = Swatch.raspberry
  /// `lightModeOnlyShadow` @ 18%: black shadow in light mode, invisible in dark mode.
  static let heavyShadow = BrandColor.lightModeOnlyShadow.color.opacity(0.18)
  static let brandOrange = Swatch.orange
  static let brandPurple = Swatch.purple
  static let brandRed = Swatch.red

  /// Old call sites use `.swatch.pink` etc.
  static var swatch: Swatch.Type { Swatch.self }
}

/// Images from the DewCore asset catalog, as SwiftUI images.
public extension DewImage {
  /// A custom symbol by asset name (`dew.sparkle`, `dew.sparkle.filled`, `dew.logo.fill`, ...).
  /// Behaves like an SF Symbol: takes `.font`, `.foregroundStyle`, `.symbolRenderingMode`.
  static func symbol(_ name: String) -> Image {
    Image(name, bundle: .dewCore)
  }

  static func symbol(_ symbol: DewSymbol) -> Image {
    Image(symbol.rawValue, bundle: .dewCore)
  }

  /// Glass noise tile (`noise.imageset`, tile it at 3% overlay).
  /// Texture only: VoiceOver doesn't read it (it read "noise" on the command bar's glass before macOS 26).
  static var noise: Image { Image(decorative: "noise", bundle: .dewCore) }

  /// The Dew logo in Dew's windows and pages: the full tile of the app icon picked in Settings › App icon (`dew`,
  /// `luna`, `nebula`, `neptune` or `mars`; `Logo icon/logo_icon*.imageset`), with its Light look and its Dark one.
  static func logoIcon(_ icon: String) -> Image { Image(logoName(icon), bundle: .dewCore) }

  /// The Dew mark (`DewMark`) of the icon picked in Settings › App icon, to draw `points` across: its art without the
  /// tile, Light or Dark with the surface it's drawn on. Decorative: it stands for a page or for Dew, named beside it.
  static func mark(_ icon: String, points: CGFloat) -> Image { Image(decorative: markName(icon, points: points), bundle: .dewCore) }

  /// A member card's mascot by its key (`MemberMascot`; `Mascots/mascot.<key>.imageset`), in its own colours.
  static func mascot(_ key: String) -> Image { Image(MemberMascot.assetName(key), bundle: .dewCore) }

  /// A member card's landscape (`MemberLandscape`; `Landscapes/landscape.<key>.imageset`), a 108 × 97 pixel picture.
  static func landscape(_ landscape: MemberLandscape) -> Image { Image(landscape.assetName, bundle: .dewCore) }
}
