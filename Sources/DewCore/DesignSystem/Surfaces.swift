import SwiftUI

// Corner clipping, the content-card overlay, shadows and elevation.

extension View {
  /// Internal `if` helper for modifier chains.
  @ViewBuilder
  func applyIf<Transformed: View>(_ condition: Bool, _ transform: (Self) -> Transformed) -> some View {
    if condition { transform(self) } else { self }
  }
}

// MARK: - Corner radius

private struct CornerRadiusModifier: ViewModifier {
  let radius: CGFloat
  let style: RoundedCornerStyle
  let inset: CGFloat

  func body(content: Content) -> some View {
    content.clipShape(
      RoundedRectangle(cornerRadius: radius, style: style)
        .inset(by: inset)
    )
  }
}

public extension View {
  /// Clip to a rounded rect.
  func cornerRadius(_ radius: CGFloat, style: RoundedCornerStyle, insetBy inset: CGFloat = 0) -> some View {
    modifier(CornerRadiusModifier(radius: radius, style: style, inset: inset))
  }

  /// The standard clip, continuous like the window's corners and the outlines and glass drawn on it.
  func smoothCornerRadius(_ radius: CGFloat, insetBy inset: CGFloat = 0) -> some View {
    cornerRadius(radius, style: .continuous, insetBy: inset)
  }
}

// MARK: - Panel overlay (content card look)

private struct PanelOverlayModifier: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(Palette.self) private var palette: Palette?

  let showShadow: Bool
  let showOverlay: Bool
  let heavyShadow: Bool
  let highlighted: Bool
  let accentOverride: Color?
  let cornerRadius: CGFloat

  static let highlightedLineWidth: CGFloat = 2

  private var accent: Color { accentOverride ?? palette?.accent ?? .accentMain }

  private var inset: CGFloat {
    if highlighted { return colorScheme == .dark ? -1.5 : 1 }
    return 0.5
  }

  @ViewBuilder
  private var overlay: some View {
    if showOverlay {
      RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .inset(by: inset)
        .stroke(highlighted ? accent : Color.primary.opacity(0.05), lineWidth: highlighted ? Self.highlightedLineWidth : 1)
    }
  }

  @ViewBuilder
  private var background: some View {
    if showOverlay && heavyShadow {
      RoundedRectangle(cornerRadius: 10)
        .fill(Color(white: 0.1))
        .offset(y: 12)
        .scaleEffect(x: 1.02, y: 1.05)
        .blur(radius: 8)
        .opacity(0.06)
        .allowsHitTesting(false)
    }
  }

  func body(content: Content) -> some View {
    content
      .smoothCornerRadius(cornerRadius, insetBy: 1)
      .overlay(overlay)
      .background(background)
      .compositingGroup()
      .shadow(color: Color(white: 0.1).opacity(!highlighted && showOverlay ? 0.03 : 0), radius: 3, y: 1)
      .shadow(color: accent.opacity(highlighted && showOverlay ? 0.12 : 0), radius: 4, y: 0)
      .shadow(color: accent.opacity(highlighted && showOverlay ? 0.12 : 0), radius: 4, y: 0)
      .shadow(color: accent.opacity(highlighted && showOverlay ? 0.12 : 0), radius: 4, y: 0)
      .shadow(color: Color(white: 0.1).opacity(showOverlay && showShadow ? 0.045 : 0), radius: 5, x: 0, y: 0)
  }
}

public extension View {
  /// The content card look (`PanelOverlay`): clip r(8) inset 1, 1pt `primary@5%` outline and a
  /// resting shadow; `highlighted` (typing) swaps the outline for a 2pt accent ring with glow.
  /// `accent` defaults to the environment `Palette`'s accent (mandarin without one).
  func panelOverlay(showShadow: Bool = false, showOverlay: Bool, heavyShadow: Bool = false, highlighted: Bool = false, accent: Color? = nil, cornerRadius: CGFloat = Metrics.appCornerRadius) -> some View {
    modifier(PanelOverlayModifier(showShadow: showShadow, showOverlay: showOverlay, heavyShadow: heavyShadow, highlighted: highlighted, accentOverride: accent, cornerRadius: cornerRadius))
  }
}

// MARK: - Shadows & elevation

private let realisticShadowOpacities: [CGFloat] = [0.02 * 14.28, 0.028 * 14.28, 0.035 * 14.28, 0.042 * 14.28, 0.05 * 14.28, 0.07 * 14.28]
private let realisticShadowScales: [CGFloat] = [0.0275, 0.06625, 0.125, 0.2375, 0.4175, 1]

private struct RealisticShadowModifier: ViewModifier {
  let color: Color
  let radius: CGFloat
  let x: CGFloat
  let y: CGFloat
  let reverseAlpha: Bool

  func body(content: Content) -> some View {
    let o = reverseAlpha ? Array(realisticShadowOpacities.reversed()) : realisticShadowOpacities
    let s = realisticShadowScales
    content
      .shadow(color: color.opacity(o[0]), radius: radius * s[0], x: x * s[0], y: y * s[0])
      .shadow(color: color.opacity(o[1]), radius: radius * s[1], x: x * s[1], y: y * s[1])
      .shadow(color: color.opacity(o[2]), radius: radius * s[2], x: x * s[2], y: y * s[2])
      .shadow(color: color.opacity(o[3]), radius: radius * s[3], x: x * s[3], y: y * s[3])
      .shadow(color: color.opacity(o[4]), radius: radius * s[4], x: x * s[4], y: y * s[4])
      .shadow(color: color.opacity(o[5]), radius: radius * s[5], x: x * s[5], y: y * s[5])
  }
}

private struct RealisticRectangleShadowModifier: ViewModifier {
  let cornerRadius: CGFloat
  let color: Color
  let radius: CGFloat
  let x: CGFloat
  let y: CGFloat
  let reverseAlpha: Bool

  func body(content: Content) -> some View {
    let o = reverseAlpha ? Array(realisticShadowOpacities.reversed()) : realisticShadowOpacities
    let s = realisticShadowScales
    content.background(
      ZStack {
        ForEach(0..<6, id: \.self) { i in
          RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(color.opacity(o[i]))
            // The old 4th layer used `x * x * 0.2375` (a typo); kept for pixel parity.
            .offset(x: i == 3 ? x * x * s[i] : x * s[i], y: y * s[i])
            .blur(radius: radius * s[i])
        }
      }
    )
  }
}

/// Shadow depth presets (`Elevation` in `RealisticShadow.swift`). The `.recessed` inner-shadow
/// variant is not ported.
public enum Elevation: Sendable {
  case base
  /// Apple "small": color @10%, r4, y2.
  case low
  /// Apple "big", reversed alpha: color @30% r10 y7 + @9% r80 y4.
  case high
}

private struct ElevationModifier: ViewModifier {
  let elevation: Elevation
  let color: Color

  func body(content: Content) -> some View {
    switch elevation {
    case .base:
      content
    case .low:
      content.shadow(color: color.opacity(0.1), radius: 4, x: 0, y: 2)
    case .high:
      content.appleShadowBig(color: color, reverseAlpha: true)
    }
  }
}

public extension View {
  func withElevation(_ elevation: Elevation, color: Color = .black) -> some View {
    modifier(ElevationModifier(elevation: elevation, color: color))
  }

  /// Six stacked shadows scaled {0.0275 … 1} × radius/offset for a natural falloff.
  func realisticShadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0, reverseAlpha: Bool = false) -> some View {
    modifier(RealisticShadowModifier(color: color, radius: radius, x: x, y: y, reverseAlpha: reverseAlpha))
  }

  /// `realisticShadow` drawn as blurred rounded rects behind the view (cheaper on large views).
  func realisticRectangleShadow(cornerRadius: CGFloat = 8, color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0, reverseAlpha: Bool = false) -> some View {
    modifier(RealisticRectangleShadowModifier(cornerRadius: cornerRadius, color: color, radius: radius, x: x, y: y, reverseAlpha: reverseAlpha))
  }

  func appleShadowBig(color: Color, reverseAlpha: Bool = false) -> some View {
    shadow(color: color.opacity(reverseAlpha ? 0.3 : 0.09), radius: 10, x: 0, y: 7)
      .shadow(color: color.opacity(reverseAlpha ? 0.09 : 0.3), radius: 80, x: 0, y: 4)
  }
}

public extension View {
  /// Old `whenHovered`: hover tracking that also reports exit when the view disappears.
  func cmdHover(_ action: @escaping (Bool) -> Void) -> some View {
    onHover(perform: action).onDisappear { action(false) }
  }
}
