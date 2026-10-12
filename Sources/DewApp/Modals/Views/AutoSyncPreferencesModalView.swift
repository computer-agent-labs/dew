import DewCore
import SwiftUI

/// `.autoSyncPreferences`: the tiles (`AutoSyncGrid`), preselected with
/// Workspaces & Pages + Cookies while auto-sync is off; the main button says what it will do ("Turn on auto-sync",
/// "Save preferences", "Turn off auto-sync", or "Click an option to edit preferences" while nothing changed) and saves
/// with the "Auto-sync preferences updated!" toast. Turning auto-sync on while signed out asks to sign in.
struct AutoSyncPreferencesModalView: View {
  @Environment(\.commandEnvironment) private var env
  @State private var selection: AutoSyncOptions?

  var body: some View {
    let sync = env?.backend?.sync
    let current = sync?.autoSync ?? []
    let value = selection ?? (current.isEmpty ? [.session, .cookies] : current)
    ModalDialogView(
      title: "Auto-sync preferences", icon: .symbol("arrow.clockwise.icloud.fill"), text: "Every 5 minutes, Dew will sync your…",
      buttons: [
        ModalButton(title: Self.mainButtonTitle(value, current: current), style: value == current ? .cancelAction : .mainAction) { [env] in
          sync?.setAutoSync(value, showNotification: true)
          if !value.isEmpty, env?.backend?.account.isSignedIn == false {
            env?.backend?.presentSignIn?()
          } else {
            env?.modals.dismiss()
          }
        },
        ModalButton(title: "Cancel", style: .cancelAction) { [env] in env?.modals.dismiss() },
      ],
      style: .wide
    ) {
      AutoSyncGrid(selection: value, idPrefix: "autoSync.tile") { selection = $0 }
        .padding(.horizontal, -20)
    }
  }

  /// The main button's title.
  static func mainButtonTitle(_ value: AutoSyncOptions, current: AutoSyncOptions) -> String {
    guard value != current else { return "Click an option to edit preferences" }
    if value.isEmpty { return "Turn off auto-sync" }
    return current.isEmpty ? "Turn on auto-sync" : "Save preferences"
  }
}
