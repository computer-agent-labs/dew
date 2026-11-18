import AppKit
import DewCore
import SwiftUI

// The frosted glass panel from before macOS 26 (the old onboarding's; the password list's still uses it).

/// Old `OldGlassPanel` (within window): background gradient 60 % → 90 % (× 0.6 with Magic), a saturated full-screen-UI
/// material, and the specular glass gradient at 33 %.
struct OnboardingGlassPanel: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  /// Old `overrideBackground` (the credentials list uses the accent).
  var overrideBackground: Color?

  var body: some View {
    let background = overrideBackground ?? theme.background
    ZStack {
      LinearGradient(colors: [background.opacity(0.6), background.opacity(0.9)], startPoint: .bottom, endPoint: .top)
        .opacity(theme.isMagic ? 0.6 : 1)
      OnboardingVisualEffect()
        .saturation(1.8)
      OnboardingGlass.gradient.opacity(0.33)
    }
  }
}

enum OnboardingGlass {
  /// Old `GlassPanel.glassGradient`.
  static let gradient = LinearGradient(
    stops: [
      .init(color: .white.opacity(0.3), location: 0),
      .init(color: .white.opacity(0.01), location: 0.4),
      .init(color: .white.opacity(0.01), location: 0.6),
      .init(color: .white.opacity(0.1), location: 1),
    ],
    startPoint: UnitPoint(x: 0.1, y: 0),
    endPoint: UnitPoint(x: 0.25, y: 1.25))
}

private struct OnboardingVisualEffect: NSViewRepresentable {
  #if DEW_MAX_GLASS
  // The max glass twin (MaxGlass.swift): our material, unless the arm keeps Apple's.
  func makeNSView(context: Context) -> NSView {
    MaxGlass.drawsOwnMaterials ? MaxGlassMaterialView(material: .fullScreenUI) : makeSystemView()
  }

  func updateNSView(_ nsView: NSView, context: Context) {}
  #else
  func makeNSView(context: Context) -> NSVisualEffectView { makeSystemView() }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
  #endif

  private func makeSystemView() -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .fullScreenUI
    view.blendingMode = .withinWindow
    view.state = .active
    return view
  }
}
