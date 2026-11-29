import AppKit
import DewCore
import SwiftUI

/// HTTP Basic/Digest auth prompt: "Sign in", the origin, username/password
/// fields, Log In / Cancel.
struct HTTPAuthModalView: View {
  let request: any HTTPAuthRequest
  let onDismiss: () -> Void

  @State private var username = ""
  @State private var password = ""
  /// The keys go to the card, not the page under it.
  @FocusState private var usernameFocused: Bool
  /// A page's card that isn't the focused pane's (split view) leaves the keyboard in the page being typed in: the field
  /// takes it as it appears only with the keys (`modalTakesKeys`); a click into it still does.
  @Environment(\.modalTakesKeys) private var takesKeys

  private func respond(login: Bool) {
    request.respond(username: login ? username : nil, password: login ? password : nil)
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: "Log In", role: .mainAction) { respond(login: true) },
     ContentModalButton(title: "Cancel", role: .cancelAction) { respond(login: false) }]
  }

  var body: some View {
    ContentModalCard(title: "Sign in", icon: .icon("lock.fill"),
                     text: SiteName.origin(of: request.origin) ?? request.realm, buttons: buttons) {
      VStack(spacing: 5) {
        TextField("username", text: $username).contentSpaciousTextField(inModal: true)
          .focused($usernameFocused)
        SecureField("password", text: $password).contentSpaciousTextField(inModal: true)
      }
    }
    .modalKeyHandling(buttons)
    .onAppear { if takesKeys { usernameFocused = true } }
    .accessibilityIdentifier("modal.httpAuth")
  }
}

/// A page wants to open a non-http(s) URL in another app: "Open <app>?", resolved
/// via `NSWorkspace.shared.urlForApplication(toOpen:)`, with main's answers (`PageCards.answers`): Cancel, and
/// Open <App> with Always open <App> in its ⌄.
struct ExternalProtocolModalView: View {
  let request: any ExternalProtocolRequest
  let onDismiss: () -> Void

  private var appName: String {
    PromptCopy.appName(at: NSWorkspace.shared.urlForApplication(toOpen: request.url)) ?? "another app"
  }

  private var buttons: [ContentModalButton] {
    (PageCards.answers(for: .externalProtocol(request), done: onDismiss) ?? []).map(\.button)
  }

  var body: some View {
    ContentModalCard(title: "Open \(appName)?", icon: .icon("arrow.up.forward.app.fill"),
                     text: "Do you want to allow this page to open “\(appName)”?", buttons: buttons) { EmptyView() }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.externalProtocol")
  }
}

