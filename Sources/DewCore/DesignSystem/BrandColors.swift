import AppKit
import SwiftUI
import Synchronization

private final class DewCoreBundleToken {}

extension Bundle {
  /// The DewCore framework bundle (design-system asset catalog and fonts).
  static let dewCore = Bundle(for: DewCoreBundleToken.self)
}

/// Named colours of the design-system asset catalog (`DesignSystem.xcassets/Colors/**`: Display-P3 brand colours,
/// light/dark and high-contrast variants). Each resolves per appearance.
public enum BrandColor: String, CaseIterable, Sendable {
  case zero, base, mandarin, raspberry, fig, peachCarbon
  case alertRed, lightModeOnlyShadow, brandOrange, brandPurple, brandRed

  /// The catalog colour (dynamic). Falls back to the light/dark values if the catalog is missing.
  public var nsColor: NSColor {
    if let color = NSColor(named: rawValue, bundle: .dewCore) { return color }
    let (light, dark) = fallback
    return NSColor(name: nil) { ColorMath.isDark($0) ? NSColor(themeRGBA: dark) : NSColor(themeRGBA: light) }
  }

  public var color: Color { Color(nsColor: nsColor) }

  /// Asset values (components as stored; P3 ones are Display-P3 components).
  private var fallback: (light: RGBA, dark: RGBA) {
    switch self {
    case .zero: return (RGBA(r: 1, g: 0.988, b: 0.980), RGBA(r: 0.082, g: 0.090, b: 0.118))
    case .base: return (RGBA(r: 1, g: 0.996, b: 0.992), RGBA(r: 0.078, g: 0.086, b: 0.118))
    case .mandarin: return (RGBA(r: 0.969, g: 0.361, b: 0), RGBA(r: 1, g: 0.600, b: 0.341))
    case .raspberry: return (RGBA(r: 1, g: 0.251, b: 0.361), RGBA(r: 1, g: 0.522, b: 0.620))
    case .fig: return (RGBA(r: 0.612, g: 0.420, b: 1), RGBA(r: 0.780, g: 0.659, b: 1))
    case .peachCarbon: return (RGBA(r: 1, g: 0.945, b: 0.902), RGBA(r: 0.286, g: 0.298, b: 0.314))
    case .alertRed: return (RGBA(r: 0.918, g: 0.098, b: 0.259), RGBA(r: 1, g: 0.114, b: 0.290))
    case .lightModeOnlyShadow: return (RGBA(r: 0, g: 0, b: 0), RGBA(r: 0, g: 0, b: 0, a: 0))
    case .brandOrange: return (RGBA(r: 0.922, g: 0.451, b: 0.122), RGBA(r: 0.969, g: 0.612, b: 0.427))
    case .brandPurple: return (RGBA(r: 0.600, g: 0.502, b: 0.961), RGBA(r: 0.718, g: 0.659, b: 0.961))
    case .brandRed: return (RGBA(r: 0.949, g: 0.392, b: 0.439), RGBA(r: 0.965, g: 0.596, b: 0.624))
    }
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
  public static let yc = Color(hexLiteral: "F26522")
  public static let slack = Color(hexLiteral: "441949")
}

/// Semantic brand colours.
public extension Color {
  /// `Brand/zero`: #FFFCFA light / #15171E dark. The non-magic app background.
  static let staticBackground = Swatch.zero
  /// `Brand/base` (unused by the old UI; kept for parity).
  static let base = BrandColor.base.color
  /// Mandarin (brand orange), the default accent.
  static let accentMain = Swatch.mandarin
  /// Fig (brand purple), the default `accentAlt`.
  static let accentSide = Swatch.fig
  /// Raspberry, the default `accentComplement`.
  static let accentComplement = Swatch.raspberry
  static let peachCarbon = Swatch.peachCarbon
  static let alertRed = Swatch.alertRed
  static let alert = Swatch.alertRed
  static let failure = Swatch.alertRed
  static let success = Swatch.teal
  static let collaboration = Swatch.blue
  static let information = Swatch.blue
  static let star = Swatch.yellow
  static let lookItUp = Swatch.yellow
  static let duplicate = Swatch.yellow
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

/// Custom symbol assets (`.symbolset`).
public enum DewSymbol: String, CaseIterable, Sendable {
  /// Dew Agent sparkle (`custom.sparkle.svg`).
  case dewAgent = "dew.sparkle"
  /// Dew Agent filled (`dew.sparkle.3.svg`).
  case dewAgentFilled = "dew.sparkle.filled"
  /// Dew logo, used as the favicon of internal pages (tinted accent).
  case dewLogoFill = "dew.logo.fill"
  /// Sign-in wordmark (height 26).
  case dewWatermarkFill = "dew.watermark.fill"
  /// Incognito's hat and glasses: SF Symbols' `hat.widebrim.fill` over `eyeglasses` (bold),
  /// from their own outlines, in Ultralight, Regular and Black. The
  /// incognito workspace's tile badge and sidebar title, its top-bar tag, Lazy Search's banner and the command that makes
  /// one.
  case incognito = "dew.incognito"
  /// Tidy's broom with its sweeping swoosh (pick, 2026-11-07: Quiver's bold broom, strokes ×1.3), on the
  /// workspace row beside Clear. In a 24 pt box, drawn as a template.
  case tidyBroom = "tidy.broom"
  /// The same broom without its swoosh, and the swoosh alone: while Tidy works the broom moves along the swoosh, which
  /// stays put (2026-11-08). Both in the broom's own 24 pt box, so they lay over each other exactly.
  case tidyBroomBody = "tidy.broom.body"
  case tidyBroomSwoosh = "tidy.broom.swoosh"
  /// The All workspaces box standing still (`ClutterBoxGlyph` at rest, its gaps cut out), where it can't move: the
  /// command bar's "Show all workspaces" (one action, one icon).
  case clutterBox = "clutter.box"
}

/// Images from the DewCore asset catalog.
public enum DewImage {
  /// A custom symbol by asset name (`dew.sparkle`, `dew.sparkle.filled`, `dew.logo.fill`, ...).
  /// Behaves like an SF Symbol: takes `.font`, `.foregroundStyle`, `.symbolRenderingMode`.
  public static func symbol(_ name: String) -> Image {
    Image(name, bundle: .dewCore)
  }

  public static func symbol(_ symbol: DewSymbol) -> Image {
    Image(symbol.rawValue, bundle: .dewCore)
  }

  /// Glass noise tile (`noise.imageset`, tile it at 3% overlay).
  /// Texture only: VoiceOver doesn't read it (it read "noise" on the command bar's glass before macOS 26).
  public static var noise: Image { Image(decorative: "noise", bundle: .dewCore) }

  /// The Dew logo in Dew's windows and pages: the full tile of the app icon picked in Settings › App icon (`dew`,
  /// `luna`, `nebula`, `neptune` or `mars`; `Logo icon/logo_icon*.imageset`), with its Light look and its Dark one.
  public static func logoIcon(_ icon: String) -> Image { Image(logoName(icon), bundle: .dewCore) }

  /// The pick, for what's drawn away from the app's windows (Apple's sign-in return page); the app keeps it current.
  public static var logoChoice: String {
    get { pickedLogo.withLock { $0 } }
    set { pickedLogo.withLock { $0 = newValue } }
  }

  private static let pickedLogo = Mutex("dew")

  static func logoName(_ icon: String) -> String { icon == "dew" ? "logo_icon" : "logo_icon_\(icon)" }

  /// The Dew mark's picture (`DewMark`) for an icon drawn `points` across: the small one (made for a 15-18 pt row) up
  /// to `DewMark.smallUpTo`, else the big one. Each holds its Light and Dark look.
  public static func markName(_ icon: String, points: CGFloat) -> String {
    (icon == "dew" ? "dew_mark" : "dew_mark_\(icon)") + (points <= DewMark.smallUpTo ? "_small" : "")
  }

  /// AppKit image of any asset in the catalog (symbols included).
  public static func nsImage(named name: String) -> NSImage? {
    Bundle.dewCore.image(forResource: name)
  }
}
