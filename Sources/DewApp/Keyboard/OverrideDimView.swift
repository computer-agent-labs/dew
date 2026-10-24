import DewCore
import SwiftUI

/// Dim overlay while the override key is held: in prefer-website mode every area except the
/// focused one dims; in prefer-Dew mode the web areas dim.
struct OverrideDimView: View {
  enum Area { case background, main, side }
  let env: CommandEnvironment
  let area: Area

  private var dimmed: Bool {
    guard env.keyboard.overrideMode else { return false }
    guard area == .background || env.context.chrome.leftPanelShowing else { return false }
    let focused: Area? = env.context.focusedArea == .primary ? .main : env.context.focusedArea == .secondary ? .side : nil
    if env.currentShortcutMode == .preferWebsite { return area != focused }
    return area != .background
  }

  var body: some View {
    if dimmed {
      Color.black.opacity(0.4)
        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.fastSnap)))
    }
  }
}
