import DewCore
import SwiftUI

/// Dim overlay over a web area while the override key is held and that is what gives Dew the keys,
/// with the sidebar showing: when is `OverrideDim`'s.
struct OverrideDimView: View {
  typealias Area = OverrideDim.Area
  let env: CommandEnvironment
  let area: Area

  private var dimmed: Bool { OverrideDim.dimmed(area, env: env) }

  var body: some View {
    if dimmed {
      Color.black.opacity(0.4)
        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(Motion.scaled(.fastSnap))))
    }
  }
}
