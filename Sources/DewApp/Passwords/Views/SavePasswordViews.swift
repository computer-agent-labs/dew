import DewCore
import SwiftUI

extension PasswordsSystem {
  /// The title-bar key button's popover while `pendingSave(tabID:)` is set.
  func savePopover(tabID: UUID) -> some View {
    Group {
      if let pending = controller.pendingSaves[tabID] {
        SavePasswordPopoverView(system: self, tabID: tabID, pending: pending).id("\(tabID)\(pending.host)\(pending.username)")
      }
    }
  }
}

/// `.savePassword`: "Save password?" / "Replace password?" with "Save password" / "Not now".
struct SavePasswordModalView: View {
  let system: PasswordsSystem?
  let host: String
  let username: String
  let password: String
  let editing: Bool

  var body: some View {
    ModalDialogView(
      title: "\(editing ? "Replace" : "Save") password?",
      icon: .symbol("key.fill"),
      text: "Would you like to \(editing ? "replace the saved password" : "save this password") for \(host)?",
      buttons: [
        ModalButton(title: "\(editing ? "Replace" : "Save") password", style: .mainAction) {
          system?.confirmSave(host: host, originalUsername: username, username: username, password: password)
          system?.env.modals.dismiss()
        },
        ModalButton(title: "Not now", style: .cancelAction) {
          system?.dismissSave(host: host, username: username)
          system?.env.modals.dismiss()
        },
      ])
  }
}

/// Old `TitleBar.PasswordPopoverView` (340 pt): the host, "Would you like to save / update your login details?",
/// editable username and password (eye toggle), Cancel / Save (Update).
struct SavePasswordPopoverView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: PasswordsSystem
  let tabID: UUID
  let pending: PasswordsController.PendingSave

  @State private var username: String
  @State private var password: String
  @State private var hidePassword = true
  @State private var showError = false

  init(system: PasswordsSystem, tabID: UUID, pending: PasswordsController.PendingSave) {
    self.system = system
    self.tabID = tabID
    self.pending = pending
    _username = State(initialValue: pending.username)
    _password = State(initialValue: pending.password)
  }

  private var updating: Bool {
    (try? system.controller.store.password(host: pending.host, username: username)) != nil
  }

  private func submit() {
    guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      showError = true
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(1))
        showError = false
      }
      return
    }
    system.confirmSave(host: pending.host, originalUsername: pending.username, username: username, password: password)
  }

  var body: some View {
    ZStack {
      Color.clear.popoverFill(theme.background)
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          IconGlyph(icon: .symbol("key.fill"), color: theme.accent, font: .system(size: 20), size: 18)
          Text(pending.host).font(.title2).fontWeight(.medium).lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(.bottom, 5)

        Text("Would you like to \(updating ? "update" : "save") your login details?")

        VStack(spacing: 8) {
          HStack(spacing: 0) {
            Text("Username:").frame(width: 70, alignment: .leading)
            TextField("", text: $username)
              .textFieldStyle(.plain)
              .onSubmit(submit)
              .passwordFieldChrome(theme)
          }
          .frame(height: 30)

          HStack(spacing: 0) {
            Text("Password:").frame(width: 70, alignment: .leading)
            ZStack(alignment: .trailing) {
              Group {
                if hidePassword { SecureField("", text: $password) } else { TextField("", text: $password) }
              }
              .textFieldStyle(.plain)
              .onSubmit(submit)
              .padding(.trailing, 20)
              Button { hidePassword.toggle() } label: { Image(systemName: hidePassword ? "eye.slash" : "eye") }
                .buttonStyle(.basic)
            }
            .passwordFieldChrome(theme)
          }
          .frame(height: 30)
        }

        if showError {
          Text("Username and password required").foregroundColor(.mildDanger).font(.caption)
        }

        HStack(spacing: 8) {
          Button {
            system.controller.dismissSave(tabID: tabID)
          } label: {
            Text("Cancel").frame(maxWidth: .infinity)
          }
          .buttonStyle(ActionButtonStyle(.cancelAction))

          Button(action: submit) {
            Text(updating ? "Update" : "Save").frame(maxWidth: .infinity)
          }
          .buttonStyle(ActionButtonStyle(.mainAction))
        }
      }
      .padding(.horizontal, 6)
    }
    .padding([.horizontal, .bottom], 15)
    .padding(.top, 25)
    .frame(width: 340)
  }
}

extension View {
  /// Old `spaciousTextFieldStyle(inModal: true)`: 13 pt field, padded, background highlighted, radius 7.
  func passwordFieldChrome(_ theme: CommandTheme) -> some View {
    self
      .font(.system(size: 13))
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(theme.background.highlighted(.low).opacity(0.7))
      .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
  }
}
