import AppKit
import SwiftUI

/// How the controls on a card's toolbar band are inked, from the colours the band really shows (unified top bar). The
/// band takes the page's own top colour, unrounded (`PageColors.toolbarAppearance`), so unlike the frame (snapped away from
/// mid-tones by `roundedToHPLuv`) it can be a mid-tone, where the top bar's secondary ink (~50 %) falls under 3:1: a blue
/// or red header (#1877f2: 2.6:1). And in Magic the accent comes from that same colour (`roundedToAccent`: its hue,
/// lightness 55–75), so an accent glyph on the band can match it exactly; there it takes the band's ink instead
/// (icons on the toolbar went missing). Set on the band's controls with `.environment(\.toolbarInk, …)`; nil
/// off the band.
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

  /// Icon ink: secondary, or primary on a band the secondary ink doesn't read on.
  public var icon: Color { strong ? .primary : .secondary }

  /// A text's opacity on the band: `normal`, or full on a band where faded text doesn't read.
  public func textOpacity(_ normal: Double) -> Double { strong ? 1 : normal }

  /// `accent` drawn at `opacity` on the band: the accent itself where it reaches 3:1 over every point of the band, else
  /// the band's ink. The accent is never recoloured (the problem is the icons' and text's colour,
  /// not the accent); on a band of its own colour an active glyph shows in plain ink, its fill still marking the state.
  @MainActor public func accent(_ accent: Color, opacity: Double = 1) -> Color {
    guard let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua) else { return accent.opacity(opacity) }
    let reads = accent.srgbRGBA(for: appearance).minimumContrast(over: backgrounds, opacity: opacity) >= Contrast.icon
    return reads ? accent.opacity(opacity) : Color.primary.opacity(opacity)
  }
}

extension EnvironmentValues {
  /// The toolbar band's ink under the controls on it (`ToolbarInk`); nil off the band.
  @Entry public var toolbarInk: ToolbarInk? = nil
}
