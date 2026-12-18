import AppKit

/// The setup preview spec's color: an sRGB color, so the spec stays `Sendable` and `Equatable`.
public struct SetupPreviewColor: Hashable, Sendable {
  public var red: Double
  public var green: Double
  public var blue: Double
  public var opacity: Double

  public init(red: Double, green: Double, blue: Double, opacity: Double = 1) {
    self.red = red
    self.green = green
    self.blue = blue
    self.opacity = opacity
  }

  /// `color` in sRGB (a dynamic color as it is in the current appearance).
  public init(_ color: NSColor) {
    let c = color.usingColorSpace(.sRGB) ?? .black
    self.init(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent), opacity: Double(c.alphaComponent))
  }

  // color: the spec's stored color, as it was given
  public var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: opacity) }

  /// SwiftUI's `Color.opacity(_:)`: this color with its alpha multiplied.
  public func opacity(_ factor: Double) -> SetupPreviewColor {
    SetupPreviewColor(red: red, green: green, blue: blue, opacity: opacity * factor)
  }

  /// This color as a tint over a surface, at one of the four steps (`NSColor.tint(_:)`).
  public func tint(_ step: TintStep) -> SetupPreviewColor { opacity(step.rawValue) }
}
