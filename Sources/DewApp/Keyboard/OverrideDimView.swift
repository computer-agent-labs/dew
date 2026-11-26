import DewCore
import SwiftUI

/// Dim overlay over a web area while the override key is held and that is what gives Dew the keys,
/// with the sidebar showing: when is `OverrideDim`'s.
struct OverrideDimView: View {
  typealias Area = OverrideDim.Area
  let env: CommandEnvironment
  let area: Area
  /// The side card's (`SideCardHost`): it dims only once the card has landed, read only while it would dim, so a landing
  /// re-renders nothing here otherwise.
  var sideMotion: SideCardMotion? = nil
  let cornerRadius: CGFloat

  private var dimmed: Bool { OverrideDim.dimmed(area, env: env) && (sideMotion?.landed ?? true) }

  var body: some View {
    ZStack {
      if dimmed {
        Color.black.opacity(0.4)
          .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(Motion.scaled(.fastSnap))))
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style))
    .allowsHitTesting(env.keyboard.overrideMode)
  }
}
