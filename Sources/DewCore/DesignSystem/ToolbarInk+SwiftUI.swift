import AppKit
import SwiftUI

// SwiftUI's side of ToolbarInk (ToolbarInk.swift): kept apart so the AppKit twin shares the ink's
// maths without SwiftUI.

public extension ToolbarInk {
  /// Icon ink: secondary, or primary on a band the secondary ink doesn't read on.
  var icon: Color { strong ? .primary : .secondary }

  /// `accent` drawn at `opacity` on the band: the accent itself where it reaches 3:1 over every point of the band, else
  /// the band's ink. The accent is never recoloured (the problem is the icons' and text's colour,
  /// not the accent); on a band of its own colour an active glyph shows in plain ink, its fill still marking the state.
  @MainActor func accent(_ accent: Color, opacity: Double = 1) -> Color {
    guard let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua) else { return accent.opacity(opacity) }
    let reads = accent.srgbRGBA(for: appearance).minimumContrast(over: backgrounds, opacity: opacity) >= Contrast.icon
    return reads ? accent.opacity(opacity) : Color.primary.opacity(opacity)
  }
}

extension EnvironmentValues {
  /// The toolbar band's ink under the controls on it (`ToolbarInk`); nil off the band.
  @Entry public var toolbarInk: ToolbarInk? = nil
}
