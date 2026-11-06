import DewCore
import SwiftUI

/// Clearly-labelled stand-ins for the modals that need the Dew backend (account, sync, sharing, credentials,
/// upgrade…) or the extension runtime — none of which exist in this build. Each shows the modal's real title and
/// icon (where available) with a single "Got it!" dismiss button, using the
/// same skinny `ModalDialogView` template as every other alert. `CommandModalLayer` wires each `Modal` case to one of
/// these below.
struct BackendStubModalView: View {
  @Environment(\.commandEnvironment) private var env
  var title: String
  var icon: IconSpec
  var iconColor: Color?
  var reason: Reason = .backend

  enum Reason {
    case backend, extensionRuntime, notPorted
    var text: String {
      switch self {
      case .backend: return "This needs the Dew backend and isn't in this build."
      case .extensionRuntime: return "This needs the extension runtime and isn't in this build."
      case .notPorted: return "This isn't in this build."
      }
    }
  }

  var body: some View {
    ModalDialogView(
      title: title, icon: icon, iconColor: iconColor,
      text: reason.text,
      buttons: [ModalButton(title: "Got it!", style: .mainAction) { [env] in env?.modals.dismiss() }])
  }
}
