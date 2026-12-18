import AppKit
import Synchronization

private final class DewCoreBundleToken {}

extension Bundle {
  /// The DewCore framework bundle (design-system asset catalog and fonts).
  static let dewCore = Bundle(for: DewCoreBundleToken.self)
}

/// Named colors of the design-system asset catalog (`DesignSystem.xcassets/Colors/**`: Display-P3 brand colors,
/// light/dark and high-contrast variants). Each resolves per appearance.
///
/// Peach (#FFF1E6) and carbon (#494C50) are the brand's too, for its art and its pages, never the app's: they aren't in
/// the catalog. Orange, purple and red are mandarin, fig and raspberry (design rule C16).
public enum BrandColor: String, CaseIterable, Sendable {
  case zero, base, mandarin, raspberry, fig
  /// Mandarin as the app's accent (`Color.accentMain`). It holds the same values as `mandarin`: P3 #F75C00 in light
  /// windows (red leaning, so it stays vivid and reads at 3:1 on the light glass) and #FF7133 in dark ones.
  /// Raspberry (#FF405C / #FF6673) and fig (#9C6BFF / #A67FFF) follow the same scheme: a dark value is its light one
  /// 0.04 lighter in OKLCH, in the same hue, with as much of its color as Display P3 holds there (mandarin 92 %,
  /// raspberry 84 %, fig 87 %), as Apple's dark system colors keep theirs, never a paler pastel. The stoplights, the
  /// brand's art and every accent read these.
  case mandarinAccent
  case alertRed, lightModeOnlyShadow

  /// The catalog color (dynamic). Falls back to the light/dark values if the catalog is missing.
  public var nsColor: NSColor {
    if let color = NSColor(named: rawValue, bundle: .dewCore) { return color }
    let (light, dark) = fallback
    // The P3 colorsets' values are Display-P3 components (`isDisplayP3`): read them as such, not as sRGB.
    let p3 = [BrandColor.mandarin, .mandarinAccent, .raspberry, .fig].contains(self)
    let make: @Sendable (RGBA) -> NSColor = { c in p3 ? NSColor(displayP3Red: c.r, green: c.g, blue: c.b, alpha: c.a) : NSColor(themeRGBA: c) }
    return NSColor(name: nil) { ColorMath.isDark($0) ? make(dark) : make(light) }
  }

  /// The catalog color's components as stored (Display-P3 ones for the P3 colors) in the light or dark appearance: for
  /// code that needs the numbers (a CSS page, comparisons, mixing), so they're never typed out by hand.
  public func rgba(dark: Bool) -> RGBA {
    let stored = dark ? fallback.dark : fallback.light
    guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return stored }
    var resolved: RGBA?
    appearance.performAsCurrentDrawingAppearance { resolved = NSColor.themeRGBA(of: nsColor.cgColor) }
    return resolved ?? stored
  }

  /// Whether the catalog stores it in Display P3 (today mandarin, mandarinAccent, raspberry and fig) rather than sRGB, read from the
  /// colorset itself.
  var isDisplayP3: Bool {
    var isP3 = false
    NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
      isP3 = (nsColor.cgColor.colorSpace?.name as String?) == (CGColorSpace.displayP3 as String)
    }
    return isP3
  }

  /// Asset values (components as stored; P3 ones are Display-P3 components).
  private var fallback: (light: RGBA, dark: RGBA) {
    switch self {
    case .zero: return (RGBA(r: 1, g: 0.988, b: 0.980), RGBA(r: 0.082, g: 0.090, b: 0.118))
    case .base: return (RGBA(r: 1, g: 0.996, b: 0.992), RGBA(r: 0.078, g: 0.086, b: 0.118))
    case .mandarin: return (RGBA(r: 0.969, g: 0.361, b: 0), RGBA(r: 1, g: 0.443, b: 0.200))
    case .mandarinAccent: return (RGBA(r: 0.969, g: 0.361, b: 0), RGBA(r: 1, g: 0.443, b: 0.200))
    case .raspberry: return (RGBA(r: 1, g: 0.251, b: 0.361), RGBA(r: 1, g: 0.400, b: 0.451))
    case .fig: return (RGBA(r: 0.612, g: 0.420, b: 1), RGBA(r: 0.651, g: 0.498, b: 1))
    case .alertRed: return (RGBA(r: 0.918, g: 0.098, b: 0.259), RGBA(r: 1, g: 0.114, b: 0.290))
    case .lightModeOnlyShadow: return (RGBA(r: 0, g: 0, b: 0), RGBA(r: 0, g: 0, b: 0, a: 0))
    }
  }
}

/// Custom symbol assets (`.symbolset`).
public enum DewSymbol: String, CaseIterable, Sendable {
  /// The Dew mark as an outline: the app icon's sun and glass wave as lines, where its neighbors are outline symbols and
  /// the colored mark (`DewMark`) would stand out (Settings' AI tab, design rule I4).
  case markOutline = "dew.mark.outline"
  /// Incognito's hat and glasses: SF Symbols' `hat.widebrim.fill` over `eyeglasses` (bold),
  /// drawn from those two symbols' own outlines, in Ultralight, Regular and Black. The
  /// incognito workspace's tile badge and sidebar title, its top-bar tag, Lazy Search's banner and the command that makes
  /// one.
  case incognito = "dew.incognito"
  /// Tidy's broom, on the workspace row beside Clear: a solid straw broom leaning right, its handle, the band across its
  /// top and the bristles with a scalloped edge. In a 24 pt box,
  /// drawn as a template.
  case tidyBroom = "tidy.broom"
  /// The same broom, and the swoosh alone: while Tidy works the broom moves along the swoosh, which stays put. Both in
  /// the broom's own 24 pt box, so they lay over each other exactly.
  case tidyBroomBody = "tidy.broom.body"
  case tidyBroomSwoosh = "tidy.broom.swoosh"
  /// The All workspaces box standing still (`ClutterBoxGlyph` at rest, its gaps cut out), where it can't move: the
  /// command bar's "Show all workspaces" (one action, one icon).
  case clutterBox = "clutter.box"
  /// Pinned pages' pin: SF Symbols' `pin`, `pin.fill` and their slashes turned 45°, head up-right and point down-left, as
  /// a pushpin sits. Made from the system's own outlines, weights included.
  // Design exception I6: not a glyph of Dew's own drawing (the All workspaces box's parts and springs) but SF Symbols' pin
  // turned, so it keeps the system's weight and size beside the other symbols in menus and rows (design rule I4).
  case pin = "dew.pin"
  case pinFill = "dew.pin.fill"
  case pinSlash = "dew.pin.slash"
  case pinSlashFill = "dew.pin.slash.fill"
  /// Keep loaded's mug with three curls of steam (`KeepMarkGlyph` at rest, its gaps cut out), where it can't move: the
  /// page's menu, the command bar and the warning (the row's own mug moves).
  case keepLoaded = "dew.keep.loaded"

}

/// Images from the DewCore asset catalog.
public enum DewImage {
  /// The pick, for what's drawn away from the app's windows (Apple's sign-in return page); the app keeps it current.
  public static var logoChoice: String {
    get { pickedLogo.withLock { $0 } }
    set { pickedLogo.withLock { $0 = newValue } }
  }

  private static let pickedLogo = Mutex("dew")

  public static func logoName(_ icon: String) -> String { icon == "dew" ? "logo_icon" : "logo_icon_\(icon)" }

  /// The Dew mark's picture (`DewMark`) for an icon drawn `points` across: the small one (made for a 15-18 pt row) up
  /// to `DewMark.smallUpTo`, else the big one. Each holds its Light and Dark look.
  public static func markName(_ icon: String, points: CGFloat) -> String {
    (icon == "dew" ? "dew_mark" : "dew_mark_\(icon)") + (points <= DewMark.smallUpTo ? "_small" : "")
  }

  /// AppKit image of any asset in the catalog (symbols included), a custom symbol by its name (`DewSymbol`'s raw value).
  public static func nsImage(named name: String) -> NSImage? {
    Bundle.dewCore.image(forResource: name)
  }
}

// The brand colors on NSColor (docs/app-ui.md).

public extension BrandColor {
  var color: NSColor { nsColor }

  /// The catalog color as the light (or dark) appearance draws it, the same in both: for art that
  /// doesn't follow the appearance (the sign-in spark, the Update ready sketch) and for chrome that is always dark
  /// (incognito's ink glass).
  func nsColor(dark: Bool) -> NSColor {
    guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return nsColor }
    var resolved: CGColor?
    appearance.performAsCurrentDrawingAppearance { resolved = nsColor.cgColor }
    return resolved.flatMap { NSColor(cgColor: $0) } ?? nsColor
  }
}

/// Code swatches: the brand's colors (design rule C16's first level), which the roles below and the theme name. A view
/// reads a role, not a swatch; a swatch by name is for what is that color itself (a workspace's color, an agent's).
public enum Swatch {
  public static let zero = BrandColor.zero.nsColor
  public static let mandarin = BrandColor.mandarin.nsColor
  public static let raspberry = BrandColor.raspberry.nsColor
  public static let fig = BrandColor.fig.nsColor
  public static let alertRed = BrandColor.alertRed.nsColor
  /// The agents' sunrise (`AgentColor.sunrise`): a soft amber, one value for light and dark (the warning role is the role
  /// palette's own sunrise, `Role.warning`).
  public static let sunrise = NSColor(hexLiteral: "fbbc4e")
  public static let blue = NSColor(hexLiteral: "82b6f5")
  public static let pink = NSColor(hexLiteral: "f695bf")
  public static let yellow = NSColor(hexLiteral: "ddab41")
  public static let green = NSColor(hexLiteral: "8bc341")
  public static let teal = NSColor(hexLiteral: "42ca7c")
}

/// Semantic brand colors (the app's, on NSColor).
public extension NSColor {
  /// `Brand/zero`: #FFFCFA light / #15171E dark. The non-magic app background.
  static let staticBackground = Swatch.zero
  /// `Brand/base` (kept with the brand set).
  static let base = BrandColor.base.nsColor
  /// Mandarin (brand orange), the default accent: readable on light glass (`BrandColor.mandarinAccent`).
  static let accentMain = BrandColor.mandarinAccent.nsColor
  /// Fig (brand purple), the default `accentAlt`.
  static let accentSide = Swatch.fig
  /// Raspberry, the default `accentComplement`.
  static let accentComplement = Swatch.raspberry
  static let alertRed = Swatch.alertRed
  static let dewAgent = Swatch.fig
  static let mildDanger = Swatch.raspberry
  // The roles (success, warning, information, failure and alert, star) are in RoleColors.swift (design rule C17).

  /// Old call sites use `.swatch.pink` etc.
  static var swatch: Swatch.Type { Swatch.self }
}
