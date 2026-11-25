import AppKit
import DewCore
import SwiftUI

extension PasswordsSystem {
  /// Settings › Passwords & AutoFill: the saved passwords, and the
  /// saved addresses beside them.
  func managerView() -> some View { AutofillManagerTabs(system: self) }
}

/// Old `PasswordManagerView` (380 pt high; now the rest of Settings › Passwords): locked until Touch ID / the device password, then a searchable list of saved
/// logins ("Saved credentials") with a detail card — website, username, password (copy, generator), label — Edit /
/// Save / Cancel / Delete (confirm), "+" for a new login, plus CSV import / export.
struct PasswordManagerView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: PasswordsSystem

  @State private var locked = true
  @State private var authenticating = false
  @State private var searchText = ""
  @State private var selection: SavedCredential?
  @State private var creating = false
  @State private var detailID = UUID()

  private var all: [SavedCredential] {
    _ = system.controller.revision
    return system.controller.allCredentials().sorted { ($0.prettyHostWithLabel, $0.username) < ($1.prettyHostWithLabel, $1.username) }
  }

  private var visible: [SavedCredential] {
    let terms = searchText.lowercased().replacingOccurrences(of: ".", with: " ").split(separator: " ").map(String.init)
    guard !terms.isEmpty else { return all }
    return all.filter { credential in
      let keywords = "\(credential.label) \(credential.prettyHost) \(credential.username)".lowercased()
      return terms.allSatisfy(keywords.contains)
    }
  }

  var body: some View {
    VStack {
      if locked { lockView } else { manager }
    }
    // Fills what Settings › Passwords leaves under its password-manager rows.
    .frame(minHeight: 300, maxHeight: .infinity)
    .task { if locked { await unlock() } }
  }

  private func unlock() async {
    guard !authenticating else { return }
    authenticating = true
    defer { authenticating = false }
    if await system.authenticator.authenticate(reason: "access your saved passwords") {
      // Read the logins afresh: an earlier refused read (a locked keychain) is retried now, not after its delay.
      system.controller.storeDidChange()
      locked = false
    }
  }

  // MARK: Locked

  private var lockView: some View {
    VStack(spacing: 25) {
      IconGlyph(icon: .symbol("key.fill"), color: theme.background, font: .system(size: 30), size: 48)
        .frame(width: 48, height: 48)
        .background(theme.accent)
        .smoothCornerRadius(8)
        .frame(width: 80)

      VStack(spacing: 7) {
        Text("Passwords are locked").fontWeight(.medium)
        Text("Authorize access with Touch ID or your password to manage passwords saved in Dew.")
          .foregroundColor(.secondary)
          .multilineTextAlignment(.center)
      }

      Button("Unlock") { Task { await unlock() } }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .disabled(authenticating)
        .frame(height: 55)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.background)
    // A Settings card, like the "Password manager" card above it.
    .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous))
  }

  // MARK: Unlocked

  private var manager: some View {
    VStack(spacing: 6) {
      HStack(spacing: 6) {
        PrefSearchField(placeholder: "Search credentials by website, username, label…", text: $searchText)
        toolbarButton("plus", help: "New credential") {
          creating = true
          selection = nil
          detailID = UUID()
        }
        toolbarButton("square.and.arrow.down", help: "Import passwords from a CSV file") {
          system.env.modals.present(.importView(.passwords), keyboardShortcut: false)
        }
        toolbarButton("square.and.arrow.up", help: "Export passwords to a CSV file") { system.exportPasswords() }
      }

      HStack(alignment: .top, spacing: 0) {
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .leading, spacing: 3, pinnedViews: .sectionHeaders) {
            Section {
              if visible.isEmpty {
                Text(all.isEmpty ? "No saved passwords yet. Sign in to websites, or import passwords from another browser." : "No matches")
                  .foregroundColor(.secondary)
                  .padding(10)
              }
              ForEach(visible) { credential in
                CredentialRow(credential: credential, isSelected: selection == credential && !creating)
                  .e2eFrame("passwords.row")
                  .onTapGesture {
                    creating = false
                    selection = selection == credential ? nil : credential
                    detailID = UUID()
                  }
              }
            } header: {
              Text("Saved credentials")
                .font(.title3.weight(.semibold))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.background.highlighted(.low).smoothCornerRadius(8))
                .padding(.top, 10)
            }
          }
          .frame(maxWidth: .infinity)
        }

        if creating || selection != nil {
          CredentialDetailView(system: system, original: creating ? nil : selection) { saved in
            creating = false
            selection = saved
            detailID = UUID()
          }
          .id(detailID)
          .frame(width: 460)
          .padding(.leading, 10)
          .padding(.vertical, 10)
          .transition(.move(edge: .trailing).combined(with: .opacity))
        }
      }
      .padding(.horizontal, 10)
      .background(theme.background.highlighted(.low).opacity(0.5))
      .smoothCornerRadius(SettingsMetrics.cardRadius)  // a Settings card, like the locked view
      .animationWrapper(.slowSmooth, value: selection == nil && !creating)
      // The list changed under the card (another account's logins now, or deleted elsewhere): a login that's gone
      // closes its card, and its password with it.
      .onChange(of: system.controller.revision) { _, _ in
        if let selected = selection, !all.contains(where: { $0.id == selected.id }) { selection = nil }
      }
    }
  }

  private func toolbarButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).frame(width: 32, height: 32).contentShape(Rectangle())
    }
    .buttonStyle(.standard(color: theme.background.highlighted(.low), foregroundColor: .secondary, horizontalPadding: 0, verticalPadding: 0, fillContainer: true))
    .frame(width: 32, height: 32)
    .smoothCornerRadius(5)
    .dewToolTip(help)
  }
}

/// Old `KeychainOptionRowView`.
struct CredentialRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let credential: SavedCredential
  let isSelected: Bool
  @State private var hovered = false

  var body: some View {
    HStack(spacing: 10) {
      IconGlyph(icon: URL(string: "https://\(credential.host)").map { .favicon(page: $0, fallback: "key.fill") } ?? .symbol("key.fill"), size: 20)
        .frame(width: 20, height: 20)
      VStack(alignment: .leading, spacing: 0) {
        Text(credential.prettyHostWithLabel).font(.body.weight(.medium)).lineLimit(1)
        Text(credential.username).font(.caption).foregroundColor(.secondary).lineLimit(1)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.accent.opacity((isSelected ? 1 : hovered ? 0.6 : 0) * 0.4))
    .contentShape(Rectangle())
    .smoothCornerRadius(6)
    .cmdHover { hovered = $0 }
  }
}

/// Old `CredentialsView`: header (favicon, "site (label or username)"), Website / Username / Password (+ generator) /
/// Label rows, the status line, Delete (→ "Delete permanently") / Cancel / Edit | Save. The one-time code row: the
/// login's current code (and the seconds it has left) while viewing; while editing, a setup key or `otpauth://` link
/// pasted in adds or replaces it, and the minus button takes it away.
struct CredentialDetailView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: PasswordsSystem
  let original: SavedCredential?
  let onSaved: (SavedCredential?) -> Void

  @State private var editing: Bool
  @State private var host: String
  @State private var username: String
  @State private var label: String
  @State private var password: String
  @State private var status: String?
  @State private var deleteIntention = false
  @State private var showGenerator = false
  /// The login's one-time code seed, read with its password; and, while editing, a new one pasted in or a removal.
  @State private var seed: OneTimeCodeSeed?
  @State private var codeInput = ""
  @State private var removingCode = false

  init(system: PasswordsSystem, original: SavedCredential?, onSaved: @escaping (SavedCredential?) -> Void) {
    self.system = system
    self.original = original
    self.onSaved = onSaved
    _editing = State(initialValue: original == nil)
    _host = State(initialValue: original?.host ?? "")
    _username = State(initialValue: original?.username ?? "")
    _label = State(initialValue: original?.label ?? "")
    _password = State(initialValue: original.flatMap { try? system.controller.store.password(host: $0.host, username: $0.username) } ?? "")
    _seed = State(initialValue: original.flatMap { try? system.controller.store.oneTimeCode(host: $0.host, username: $0.username) })
  }

  private func save() {
    guard editing else { editing = true; return }
    let pasted = codeInput.trimmingCharacters(in: .whitespacesAndNewlines)
    let newSeed = pasted.isEmpty ? nil : OneTimeCodeSeed.parse(pasted)
    if !pasted.isEmpty, newSeed == nil {
      flash("That isn't a setup key or an otpauth:// link")
      return
    }
    do {
      let store = system.controller.store
      try store.replace(original, host: host, username: username, password: password, label: label)
      let normalized = SiteMatching.normalizedHost(host) ?? host
      if let newSeed {
        try store.saveOneTimeCode(newSeed, host: normalized, username: username)
        seed = newSeed
      } else if removingCode {
        try store.saveOneTimeCode(nil, host: normalized, username: username)
        seed = nil
      }
      codeInput = ""
      removingCode = false
      system.controller.storeDidChange()
      editing = false
      let saved = SavedCredential(host: normalized, username: username, label: label)
      if let original { system.loginChanged(from: original, to: saved) }
      onSaved(saved)
    } catch {
      flash(String(describing: error))
    }
  }

  private func flash(_ text: String) {
    status = text
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      if status == text { status = nil }
    }
  }

  private func copy(_ value: String, _ what: String, secret: Bool) {
    if secret { system.context.copySecretToPasteboard(value) } else { system.context.copyToPasteboard(value) }
    system.context.showToast(ToastRequest(title: "\(what) copied!", icon: "clipboard.fill", importance: .critical))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        IconGlyph(icon: URL(string: "https://\(host.isEmpty ? "example.com" : host)").map { .favicon(page: $0, fallback: "key.fill") } ?? .symbol("key.fill"), size: 30)
          .frame(width: 30, height: 30)
        Text(host.isEmpty ? "New credential" : "\(SavedCredential(host: host, username: username).prettyHost) (\(label.isEmpty ? username : label))")
          .font(.headline)
          .lineLimit(1)
      }
      .frame(height: 32)
      .padding(.bottom, 7)

      VStack(alignment: .leading, spacing: 6) {
        field("Website", icon: "globe", placeholder: "website", text: $host)
        field("Username", icon: "person.fill", placeholder: "username", text: $username)
        HStack(spacing: 6) {
          field("Password", icon: "key.horizontal.fill", placeholder: "password", text: $password, secure: true)
          if editing {
            Button { showGenerator.toggle() } label: {
              Image(systemName: "slider.horizontal.3")
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .background(theme.background.highlighted(.low).opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.basic)
            .dewToolTip("Generate secure password")
            .dewPopover(isPresented: $showGenerator, arrowEdge: .trailing) {
              PasswordGeneratorView(showing: $showGenerator, password: $password)
            }
          }
        }
        if editing {
          field("Label", icon: "tag.fill", placeholder: "label (optional)", text: $label)
        }
        oneTimeCodeRow
      }


      if let status {
        Text(status).foregroundColor(.mildDanger)
      }

      Spacer(minLength: 0)

      VStack(alignment: .leading, spacing: 3) {
        Text("⚠️ Deleting credentials can not be reverted.")
          .foregroundColor(.secondary.opacity(0.7))
          .font(.caption)
          .opacity(deleteIntention ? 1 : 0)

        HStack {
          if editing {
            if let original {
              Button(deleteIntention ? "Delete permanently" : "Delete") {
                if deleteIntention {
                  try? system.controller.store.delete(host: original.host, username: original.username)
                  system.loginChanged(from: original, to: nil)
                  system.controller.storeDidChange()
                  onSaved(nil)
                } else {
                  deleteIntention = true
                }
              }
              .buttonStyle(.simple(.mildDanger))
            }
            Spacer()
            Button("Cancel") {
              deleteIntention = false
              if original == nil { onSaved(nil) } else {
                editing = false
                host = original?.host ?? ""
                username = original?.username ?? ""
                label = original?.label ?? ""
                password = original.flatMap { try? system.controller.store.password(host: $0.host, username: $0.username) } ?? ""
                codeInput = ""
                removingCode = false
              }
            }
            .buttonStyle(.simple(Color.secondary))
            .e2eFrame("passwords.detail.cancel")
          }
          Button(editing ? "Save" : "Edit", action: save)
            .buttonStyle(.simple(theme.accent))
            .e2eFrame("passwords.detail.edit")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .padding(20)
    .background(theme.background)
    .panelOverlay(showShadow: true, showOverlay: true)
    .e2eFrame("passwords.detail")
    .animationWrapper(.fastSnap, value: status)
    .animationWrapper(.fastSnap, value: editing)
  }

  /// The one-time code: its current code, ticking, while viewing (none saved: no row); while editing, the field a setup
  /// key or `otpauth://` link is pasted into, and minus to take a saved one away.
  @ViewBuilder private var oneTimeCodeRow: some View {
    let saved = seed != nil && !removingCode
    if editing {
      HStack(spacing: 6) {
        HStack {
          Image(systemName: "lock.rotation")
            .foregroundColor(.secondary.opacity(0.7))
            .frame(width: 20)
            .dewToolTip("One-time code", side: .leading)
          // Secure, as the password is: a setup key is as good as the code.
          SecureField(saved ? "paste a new setup key to replace it" : "setup key or otpauth:// link (optional)", text: $codeInput)
            .textFieldStyle(.plain)
            .passwordFieldChrome(theme)
        }
        if saved {
          Button { removingCode = true; codeInput = "" } label: {
            Image(systemName: "minus.circle")
              .padding(.vertical, 6)
              .padding(.horizontal, 8)
              .background(theme.background.highlighted(.low).opacity(0.7))
              .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
              .contentShape(Rectangle())
          }
          .buttonStyle(.basic)
          .dewToolTip("Remove the one-time code")
        }
      }
    } else if let seed {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        let code = seed.code(at: context.date)
        HStack {
          Image(systemName: "lock.rotation")
            .foregroundColor(.secondary.opacity(0.7))
            .frame(width: 20)
            .dewToolTip("One-time code", side: .leading)
          HStack(spacing: 4) {
            Text(OneTimeCodeSeed.spaced(code))
              .font(.body.monospacedDigit())
              .frame(maxWidth: .infinity, alignment: .leading)
              .accessibilityIdentifier("passwords.detail.code")
            Text("\(seed.secondsLeft(at: context.date))s")
              .font(.caption.monospacedDigit())
              .foregroundColor(.secondary)
            Button { copy(code, "One-time code", secret: true) } label: { Image(systemName: "doc.on.doc") }
              .buttonStyle(.basic)
              .dewToolTip("Copy one-time code")
          }
          .passwordFieldChrome(theme)
        }
      }
    }
  }

  /// Old `KeychainTextFieldView` + `TextFieldCopyButton`: icon, field (read-only until Edit), copy button.
  private func field(_ title: String, icon: String, placeholder: String, text: Binding<String>, secure: Bool = false) -> some View {
    HStack {
      Image(systemName: icon)
        .foregroundColor(.secondary.opacity(0.7))
        .frame(width: 20)
        .dewToolTip(title, side: .leading)
      HStack(spacing: 4) {
        Group {
          if secure && !editing {
            Text(text.wrappedValue.isEmpty ? "" : String(repeating: "•", count: min(text.wrappedValue.count, 16)))
              .frame(maxWidth: .infinity, alignment: .leading)
          } else if secure {
            SecureField(placeholder, text: text)
          } else if editing {
            TextField(placeholder, text: text)
          } else {
            Text(text.wrappedValue).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
          }
        }
        .textFieldStyle(.plain)
        if !text.wrappedValue.isEmpty {
          Button { copy(text.wrappedValue, title, secret: secure) } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.basic)
            .dewToolTip("Copy \(title.lowercased())")
        }
      }
      .passwordFieldChrome(theme)
    }
  }
}

/// Old `PasswordGeneratorView` (300 pt popover): length 8–28, the four classes (the last one can't be turned off),
/// the generated password in monospace, Cancel / Save.
struct PasswordGeneratorView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @Binding var showing: Bool
  @Binding var password: String
  @State private var generator = PasswordGenerator()
  @State private var generated: String?

  private func regenerate() { generated = generator.generate() }

  private func toggle(_ title: String, _ keyPath: WritableKeyPath<PasswordGenerator, Bool>) -> some View {
    PrefToggleRow(title: title, isOn: Binding(
      get: { generator[keyPath: keyPath] },
      set: { on in
        guard generator.allowsToggle(to: on) else { return }
        generator[keyPath: keyPath] = on
        regenerate()
      }))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("Generate secure password")
        .font(.title2.weight(.semibold))
        .padding(.bottom, 10)
      Text("Password length: \(generator.length)").fontWeight(.medium)
      Slider(value: Binding(get: { Double(generator.length) }, set: { generator.length = Int($0); regenerate() }),
             in: Double(PasswordGenerator.lengthRange.lowerBound)...Double(PasswordGenerator.lengthRange.upperBound), step: 1) {
        EmptyView()
      } minimumValueLabel: {
        Text("\(PasswordGenerator.lengthRange.lowerBound)")
      } maximumValueLabel: {
        Text("\(PasswordGenerator.lengthRange.upperBound)")
      }
      .accentColor(theme.accent)
      .tint(theme.accent)
      .padding(.bottom, 5)

      toggle("Uppercase", \.uppercase)
      toggle("Lowercase", \.lowercase)
      toggle("Numbers", \.numbers)
      toggle("Special characters", \.special)

      Divider().opacity(0.5).padding(.top, 8)

      if let generated {
        Text(generated).font(.body.monospaced()).textSelection(.enabled)
      }

      HStack(spacing: 5) {
        Spacer()
        Button("Cancel") {
          generated = nil
          showing = false
        }
        .buttonStyle(.simple(.secondary))
        Button("Save") {
          guard let generated else { return }
          password = generated
          showing = false
        }
        .buttonStyle(.simple(theme.accent, disabled: generated == nil))
        .disabled(generated == nil)
        .saturation(generated == nil ? 0 : 1)
      }
    }
    .padding(15)
    .frame(width: 300)
    .popoverFill(theme.background)
    .onAppear(perform: regenerate)
  }
}
