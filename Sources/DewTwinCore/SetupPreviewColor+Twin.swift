import AppKit

/// The twin's colour for the setup preview's spec (SetupPreviewSpec+SwiftUI.swift's is SwiftUI's `Color`): an sRGB
/// colour, so the spec stays `Sendable` and `Equatable` as it is in today's app.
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

  /// `color` in sRGB (a dynamic colour as it is in the current appearance).
  public init(_ color: NSColor) {
    let c = color.usingColorSpace(.sRGB) ?? .black
    self.init(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent), opacity: Double(c.alphaComponent))
  }

  public var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: opacity) }

  /// SwiftUI's `Color.opacity(_:)`: this colour with its alpha multiplied.
  public func opacity(_ factor: Double) -> SetupPreviewColor {
    SetupPreviewColor(red: red, green: green, blue: blue, opacity: opacity * factor)
  }
}
