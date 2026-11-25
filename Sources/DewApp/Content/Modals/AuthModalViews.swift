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
    .onAppear { usernameFocused = true }
    .accessibilityIdentifier("modal.httpAuth")
  }
}

/// A page wants to open a non-http(s) URL in another app: "Open <app>?", resolved
/// via `NSWorkspace.shared.urlForApplication(toOpen:)`, with an "always allow" toggle.
struct ExternalProtocolModalView: View {
  let request: any ExternalProtocolRequest
  let onDismiss: () -> Void

  @State private var remember = false

  private var resolvedAppURL: URL? { NSWorkspace.shared.urlForApplication(toOpen: request.url) }

  private var appName: String {
    PromptCopy.appName(at: resolvedAppURL) ?? "another app"
  }

  private func respond(open: Bool) {
    request.respond(open: open, remember: remember)
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: "Go!", role: .mainAction) { respond(open: true) },
     ContentModalButton(title: "Cancel", role: .cancelAction) { respond(open: false) }]
  }

  var body: some View {
    ContentModalCard(title: "Open \(appName)?", icon: .icon("arrow.up.forward.app.fill"),
                     text: "Do you want to allow this page to open “\(appName)”?", buttons: buttons) {
      Toggle("Always allow opening \(appName)", isOn: $remember)
        .padding(.top, 10)
    }
    .modalKeyHandling(buttons)
    .accessibilityIdentifier("modal.externalProtocol")
  }
}

/// Certificate error (old ERR_CERT_* interstitial copy, shared with `ErrorPageContent.certificateDescription`):
/// Go back / Continue anyway; Go back only on a host that only allows secure connections (HSTS, `canProceed`), as in
/// Chrome. Go back leaves the failed load and goes back (`returnsToPage`); on a first load it says Cancel.
struct CertificateModalView: View {
  let request: any CertificateErrorRequest
  let onDismiss: () -> Void

  private func respond(proceed: Bool) {
    request.respond(proceed: proceed)
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    // Back from the failed load; on a first load there's nowhere to go, and the error card shows.
    let back = ContentModalButton(title: request.returnsToPage ? "Go back" : "Cancel", role: .cancelAction) { respond(proceed: false) }
    guard request.canProceed else { return [back] }
    return [back, ContentModalButton(title: "Continue anyway", role: .mildDanger) { respond(proceed: true) }]
  }

  var body: some View {
    ContentModalCard(title: "This connection is not private", icon: .icon("✋"),
                     text: ErrorPageContent.certificateDescription(host: request.url?.host(), noWayPast: !request.canProceed),
                     buttons: buttons)
      .modalKeyHandling(buttons)
      .accessibilityIdentifier("modal.certificate")
  }
}
