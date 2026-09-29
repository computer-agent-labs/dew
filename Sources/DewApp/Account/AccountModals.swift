import DewCore
import SwiftUI

/// `.profileView` — "Account information": the name as title, "Signed up on …",
/// the Email row, "Account settings". Signed out: the sign-in modal instead.
struct ProfileModalView: View {
  @Environment(\.commandEnvironment) private var env

  var body: some View {
    if let backend = env?.backend, let profile = backend.account.profile, backend.account.isSignedIn {
      ModalDialogView(title: profile.name.isEmpty ? profile.email : profile.name,
                      icon: .symbol("person.crop.square.filled.and.at.rectangle.fill"),
                      text: profile.createdAt.map { "Signed up on \($0.formatted(date: .long, time: .omitted))" },
                      buttons: [ModalButton(title: "Account settings", style: .mainAction) { [env] in
                        env?.modals.present(.accountPreferences(.account))
                      }]) {
        VStack(alignment: .leading, spacing: 10) {
          AccountInfoRow(title: "Email", text: profile.email,
                         subText: profile.signInMethod.map { "last signed in with " + $0.displayName }, copyable: true)
        }
      }
    } else {
      SignInModalView()
    }
  }
}

/// `.askForName` — "How should we call you?" for a signed-in account without a name (asked once per launch by the
/// check-in). "Done" sends `PATCH /v1/me {"name"}`.
struct AskForNameModalView: View {
  @Environment(\.commandEnvironment) private var env
  @State private var name = ""
  @State private var error: String?

  var body: some View {
    ModalDialogView(title: "How should we call you?", icon: .symbol("hand.wave.fill"),
                    text: "Your Dew account doesn’t have a name yet. It shows in Settings › Account and in Dew Agent.",
                    buttons: [ModalButton(title: "Done", style: .mainAction) { save() },
                              ModalButton(title: "Later", style: .cancelAction) { [env] in env?.modals.dismiss() }]) {
      VStack(alignment: .leading, spacing: 6) {
        TextField("Name", text: $name).contentSpaciousTextField(inModal: true).onSubmit { save() }
        if let error { Text(error).font(.callout).foregroundColor(.alert) }
      }
    }
  }

  private func save() {
    guard let backend = env?.backend, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    let env = self.env
    Task {
      do {
        try await backend.account.updateName(name)
        env?.modals.dismiss()
      } catch {
        self.error = DewAPIError.from(error).errorDescription
      }
    }
  }
}
