import AppKit

/// How the controls on a card's toolbar band are inked, from the colours the band really shows (unified top bar). The
/// band takes the page's own top colour, unrounded (`PageColors.toolbarAppearance`), so unlike the frame (snapped away from
/// mid-tones by `roundedToHPLuv`) it can be a mid-tone, where the top bar's secondary ink (~50 %) falls under 3:1: a blue
/// or red header (#1877f2: 2.6:1). And in Magic the accent comes from that same colour (`roundedToAccent`: its hue,
/// lightness 55–75), so an accent glyph on the band can match it exactly and vanish; there it takes the band's ink
/// instead. Set on the band's controls with `.environment(\.toolbarInk, …)`;
/// nil off the band.
public struct ToolbarInk: Equatable, Sendable {
  /// The band's colours (sRGB, opaque): one, or points along a gradient.
  public let backgrounds: [RGBA]
  /// The controls' appearance on the band.
  public let isDark: Bool
  /// The secondary ink doesn't reach 3:1 here: icons take the primary ink, and text drops its fading.
  public let strong: Bool

  public init(backgrounds: [RGBA], isDark: Bool) {
    let opaque = backgrounds.map { RGBA(r: $0.r, g: $0.g, b: $0.b) }
    self.backgrounds = opaque.isEmpty ? [isDark ? RGBA(r: 0, g: 0, b: 0) : RGBA(r: 1, g: 1, b: 1)] : opaque
    self.isDark = isDark
    strong = LabelInk.secondary(dark: isDark).minimumContrast(over: self.backgrounds) < Contrast.icon
  }


  /// A text's opacity on the band: `normal`, or full on a band where faded text doesn't read.
  public func textOpacity(_ normal: Double) -> Double { strong ? 1 : normal }
}
