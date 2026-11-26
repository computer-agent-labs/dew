import AppKit

// The AppKit twin's side of the brand colours (BrandColors+SwiftUI.swift's, on NSColor).

public extension BrandColor {
  var color: NSColor { nsColor }

  /// The catalog colour as the light (or dark) appearance draws it, the same in both (today's `color(dark:)`, main
  /// 30e89c16f): for art that doesn't follow the appearance (the sign-in spark, the Update ready sketch) and for chrome
  /// that is always dark (incognito's ink glass).
  func nsColor(dark: Bool) -> NSColor {
    guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return nsColor }
    var resolved: CGColor?
    appearance.performAsCurrentDrawingAppearance { resolved = nsColor.cgColor }
    return resolved.flatMap { NSColor(cgColor: $0) } ?? nsColor
  }
}

/// Code swatches.
public enum Swatch {
  public static let zero = BrandColor.zero.nsColor
  public static let peachCarbon = BrandColor.peachCarbon.nsColor
  public static let mandarin = BrandColor.mandarin.nsColor
  public static let raspberry = BrandColor.raspberry.nsColor
  public static let fig = BrandColor.fig.nsColor
  public static let alertRed = BrandColor.alertRed.nsColor
  public static let red = BrandColor.brandRed.nsColor
  public static let orange = BrandColor.brandOrange.nsColor
  public static let purple = BrandColor.brandPurple.nsColor
  public static let blue = NSColor(hexLiteral: "82b6f5")
  public static let pink = NSColor(hexLiteral: "f695bf")
  public static let yellow = NSColor(hexLiteral: "ddab41")
  public static let green = NSColor(hexLiteral: "8bc341")
  public static let teal = NSColor(hexLiteral: "42ca7c")
}

/// Semantic brand colours (the twin's, on NSColor).
public extension NSColor {
  /// `Brand/zero`: #FFFCFA light / #15171E dark. The non-magic app background.
  static let staticBackground = Swatch.zero
  /// `Brand/base` (unused by the old UI; kept for parity).
  static let base = BrandColor.base.nsColor
  /// Mandarin (brand orange), the default accent: readable on light glass (`BrandColor.mandarinAccent`).
  static let accentMain = BrandColor.mandarinAccent.nsColor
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
  static let heavyShadow = BrandColor.lightModeOnlyShadow.nsColor.opacity(0.18)
  static let brandOrange = Swatch.orange
  static let brandPurple = Swatch.purple
  static let brandRed = Swatch.red

  /// Old call sites use `.swatch.pink` etc.
  static var swatch: Swatch.Type { Swatch.self }
}

