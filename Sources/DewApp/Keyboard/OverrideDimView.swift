import DewCore
import SwiftUI

/// Dim overlay over a web area while the override key is held and that is what gives Dew the keys
/// (`CommandEnvironment.overrideGivesDewTheKeys`), with the sidebar showing. Where Dew has the keys anyway, nothing dims.
struct OverrideDimView: View {
  enum Area { case main, side }
  let env: CommandEnvironment
  let area: Area

  private var dimmed: Bool { env.overrideGivesDewTheKeys && env.context.chrome.leftPanelShowing }

  var body: some View {
    if dimmed {
      Color.black.opacity(0.4)
        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(Motion.scaled(.fastSnap))))
    }
  }
}
