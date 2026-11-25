import DewCore
import SwiftUI

/// `.viewCredentials`: "Search credentials" over every saved login — "host (label)" / username
/// with the site's favicon, typed-username matches first; copies the password (after authentication) or fills the
/// main / side page. Opens pre-filtered by the page's host when filling.
struct ViewCredentialsModalView: View {
  let system: PasswordsSystem
  let host: String
  let username: String?
  let action: CredentialsAction

  private var options: [ModalOption] {
    let typed = (username ?? "").lowercased()
    return system.controller.allCredentials()
      .sorted { lhs, rhs in
        func key(_ c: SavedCredential) -> (Int, String, String) {
          (!typed.isEmpty && c.username.lowercased().hasPrefix(typed) ? 0 : 1, c.prettyHostWithLabel, c.username)
        }
        return key(lhs) < key(rhs)
      }
      .map { credential in
        ModalOption(title: credential.prettyHostWithLabel, subtitle: credential.username,
                    icon: URL(string: "https://\(credential.host)").map { .favicon(page: $0, fallback: "key.fill") } ?? .symbol("key.fill")) {
          switch action {
          case .copy:
            system.copyPassword(credential)
          case .fillPrimary, .fillSecondary, .fillPopup:
            let tabID = action == .fillPopup ? system.credentialsFillPage
              : action == .fillPrimary ? system.context.primaryTabID : system.context.secondaryTabID
            guard let tabID else { return }
            system.fill(credential, tabID: tabID)
          }
        }
      }
  }

  var body: some View {
    let _ = system.controller.revision
    ModalSearchList(placeholder: "Search credentials", initialText: action == .copy || host.isEmpty ? nil : host,
                    iconName: "magnifyingglass", celebratingCompletion: true, primary: action != .fillSecondary, options: options)
  }
}
