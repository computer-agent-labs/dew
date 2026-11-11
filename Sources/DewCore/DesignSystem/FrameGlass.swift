import SwiftUI

/// The frame's glass, in `shape`: `fill` at the frame's glass fill for the appearance (`Palette.glassFillOpacity`) inside
/// regular Liquid Glass. What sits on the frame or reads as it uses it (the mini-windows' background, the floating
/// sidebar's panel), so a change to the frame's glass reaches them all.
public struct FrameGlass<S: Shape>: View {
  public let fill: Color
  public let shape: S
  /// Another fill than the appearance's (the incognito frame's, `Palette.frameGlassFillOpacity`).
  public var fillOpacity: Double?
  @Environment(\.colorScheme) private var colorScheme

  public init(fill: Color, shape: S, fillOpacity: Double? = nil) {
    self.fill = fill
    self.shape = shape
    self.fillOpacity = fillOpacity
  }

  public var body: some View {
    shape.fill(fill.opacity(fillOpacity ?? Palette.glassFillOpacity(dark: colorScheme == .dark)))
      .liquidGlass(in: shape)
  }
}
