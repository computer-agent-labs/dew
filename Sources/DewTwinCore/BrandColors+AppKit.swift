import AppKit

// The AppKit twin's side of the brand colours (BrandColors+SwiftUI.swift's, on NSColor).

public extension BrandColor {
  var color: NSColor { nsColor }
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
  public static let yc = NSColor(hexLiteral: "F26522")
  public static let slack = NSColor(hexLiteral: "441949")
}

/// Semantic brand colours (the twin's, on NSColor).
public extension NSColor {
  /// `Brand/zero`: #FFFCFA light / #15171E dark. The non-magic app background.
  static let staticBackground = Swatch.zero
  /// `Brand/base` (unused by the old UI; kept for parity).
  static let base = BrandColor.base.nsColor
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
  static let heavyShadow = BrandColor.lightModeOnlyShadow.nsColor.opacity(0.18)
  static let brandOrange = Swatch.orange
  static let brandPurple = Swatch.purple
  static let brandRed = Swatch.red

  /// Old call sites use `.swatch.pink` etc.
  static var swatch: Swatch.Type { Swatch.self }
}

