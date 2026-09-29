import AppKit
import DewCore
import SwiftUI
import UniformTypeIdentifiers

/// `.signIn` — the sign-in view as a modal: "Continue with Google", "Continue with Apple", "or",
/// email → "Continue with email"; then "A login link has been sent to …" (Open mail, and — new — paste the link, since
/// the email may open in another browser), or "How should we call you?" for a new account. The link also works dropped
/// on the modal or opened in any page.
struct SignInModalView: View {
  @Environment(\.commandEnvironment) private var env
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  @State private var email = ""
  @State private var name = ""
  @State private var code = ""
  @State private var confirmEnabled = false
  @State private var providers = SignInProviders()
  @FocusState private var focusedField: Field?

  enum Field { case email, name, code }

  private var backend: DewBackend? { env?.backend }
  private var account: DewAccount? { backend?.account }

  var body: some View {
    VStack(spacing: 0) {
      if let account {
        content(account)
      } else {
        Text("Dew isn't available in this build.").foregroundColor(.secondary).padding(30)
      }
    }
    .frame(width: 432)
    .background(theme.background)
    .panelOverlay(showOverlay: true, cornerRadius: 18)
    .onDrop(of: [.url, .plainText], isTargeted: nil) { items in handleDrop(items) }
    .onAppear {
      // A failure from an earlier attempt (e.g. a stale link opened in a page) isn't this attempt's.
      if case .failed = account?.signInStep { account?.resetSignIn() }
    }
    .onDisappear {
      providers.cancel()
      if case .failed = account?.signInStep { account?.resetSignIn() }
      if case .confirmLink = account?.signInStep { account?.resetSignIn() }
    }
    .e2eFrame("signin.modal")
  }

  @ViewBuilder
  private func content(_ account: DewAccount) -> some View {
    switch account.signInStep {
    case .waitingForCode(let email): waiting(account, email: email)
    case .confirmLink(let email, _): confirmLink(account, email: email)
    case .askForName: askForName(account)
    default:
      if account.isSignedIn, let profile = account.profile { signedIn(profile) } else { welcome(account) }
    }
  }

  // MARK: Welcome

  private func welcome(_ account: DewAccount) -> some View {
    let working = account.signInStep == .working
    return VStack(spacing: 16) {
      VStack(spacing: 10) {
        Image(decorative: "dew_mark", bundle: Bundle(for: Palette.self)).resizable().interpolation(.high).aspectRatio(1, contentMode: .fit)
          .frame(width: 44, height: 44)
        Text("Sign in to Dew").font(.title2).fontWeight(.semibold)
        Text("Sync your workspaces and pages across your Macs, and use Dew Agent.")
          .font(.callout).foregroundColor(.secondary).multilineTextAlignment(.center)
      }
      .padding(.bottom, 4)

      VStack(spacing: 8) {
        providerButton("Continue with Google", icon: "g.circle.fill", id: "signin.google", disabled: working) { signInWithGoogle(account) }
        providerButton("Continue with Apple", icon: "apple.logo", id: "signin.apple", disabled: working) { signInWithApple(account) }
      }

      HStack(spacing: 8) {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
        Text("or").font(.callout).foregroundColor(.secondary)
        Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
      }

      VStack(spacing: 8) {
        TextField("Email", text: $email)
          .contentSpaciousTextField(inModal: true)
          .focused($focusedField, equals: .email)
          .onSubmit { continueWithEmail(account) }
          .disabled(working)
          .e2eFrame("signin.email")
        Button { continueWithEmail(account) } label: {
          Text("Continue with email").frame(maxWidth: .infinity)
        }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .disabled(working || !DewAccount.isValidEmail(email.trimmingCharacters(in: .whitespaces)))
        .e2eFrame("signin.continueEmail")
      }

      status(account)

      HStack(spacing: 4) {
        Text("© Computer Agent Labs, Inc. –").foregroundColor(.secondary.opacity(0.6))
        Button("Privacy Policy") {
          env?.context.createTab(url: DewURLs.privacyPolicy, options: TabOpenOptions())
          env?.modals.dismiss()
        }
        .buttonStyle(.plain)
        .foregroundColor(.secondary)
        .underline()
      }
      .font(.caption)
    }
    .padding(30)
    .onAppear { focusedField = .email }
  }

  @ViewBuilder
  private func status(_ account: DewAccount) -> some View {
    switch account.signInStep {
    case .working:
      LoadingEllipsisText(text: "Loading").font(.callout)
    case .failed(let message):
      Label(message, systemImage: "exclamationmark.triangle.fill")
        .font(.callout)
        .foregroundColor(.alert)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .e2eFrame("signin.error")
    default:
      if let reason = account.signedOutReason {
        Text(reason).font(.callout).foregroundColor(.secondary)
      }
    }
  }

  private func providerButton(_ title: String, icon: String, id: String, disabled: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: icon).font(.system(size: 15, weight: .medium))
        Text(title)
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(ActionButtonStyle(.secondaryAction))
    .disabled(disabled)
    .e2eFrame(id)
  }

  // MARK: Waiting for the code

  private func waiting(_ account: DewAccount, email: String) -> some View {
    VStack(spacing: 14) {
      Image(systemName: "envelope.fill").font(.system(size: 40)).foregroundColor(theme.accent)
      Text("Check your email").font(.title3).fontWeight(.semibold)
      Text("We sent a 6-digit code to \(email). Type it here, or open the email's link in Dew.")
        .font(.callout).foregroundColor(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      codeField(account)
        .contentSpaciousTextField(inModal: true)
      Button { submitCode(account) } label: { Text("Sign in").frame(maxWidth: .infinity) }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .disabled(!codeComplete || account.signInStep == .working)
        .e2eFrame("signin.codeSubmit")
      status(account)
      HStack(spacing: 14) {
        Button("Open Mail") { openMail() }.e2eFrame("signin.openMail")
        Button("Send a new code") { code = ""; Task { await account.resendCode() } }.e2eFrame("signin.resend")
        Button("Use a different email") { code = ""; account.resetSignIn() }
          .keyboardShortcut(.cancelAction)
          .e2eFrame("signin.back")
      }
      .buttonStyle(.plain)
      .font(.callout)
      .foregroundColor(.secondary)
    }
    .padding(30)
    .onAppear { focusedField = .code }
  }

  /// Six digits; the sixth signs in by itself.
  private func codeField(_ account: DewAccount) -> some View {
    TextField(text: $code, prompt: Text("6-digit code")) { EmptyView() }
      .font(.system(size: 15, weight: .medium, design: .monospaced))
      .focused($focusedField, equals: .code)
      .onChange(of: code) { _, new in
        let digits = String(new.filter(\.isNumber).prefix(6))
        if digits != new { code = digits }
        if digits.count == 6 { submitCode(account) }
      }
      .onSubmit { submitCode(account) }
      .e2eFrame("signin.code")
  }

  private var codeComplete: Bool { code.filter(\.isNumber).count == 6 }

  // MARK: A link from a page or another app

  private func confirmLink(_ account: DewAccount, email: String) -> some View {
    VStack(spacing: 14) {
      Image(systemName: "person.crop.circle.badge.questionmark").font(.system(size: 40)).foregroundColor(theme.accent)
      Text("Sign in to Dew?").font(.title3).fontWeight(.semibold)
      Group {
        if account.isSignedIn, let current = account.profile?.email, current.lowercased() != email.lowercased() {
          Text("A sign-in link for **\(email)** was opened. You're signed in as \(current); continuing switches accounts.")
        } else {
          Text("A sign-in link for **\(email)** was opened. Only continue if you asked for this link.")
        }
      }
      .font(.callout).foregroundColor(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      // A click, never ⏎, and only after a moment: the page that opened the link can't have it accepted for the user.
      Button {
        Task { if await account.confirmPendingLink() { finishSignIn() } }
      } label: {
        Text("Sign in as \(email)").lineLimit(1).frame(maxWidth: .infinity)
      }
      .buttonStyle(ActionButtonStyle(.mainAction))
      .disabled(!confirmEnabled)
      .task {
        confirmEnabled = false
        try? await Task.sleep(for: .seconds(1))
        confirmEnabled = true
      }
      .e2eFrame("signin.confirmLink")
      Button("Cancel") {
        account.resetSignIn()
        if !account.isSignedIn || env?.modals.modal == .signIn { env?.modals.dismiss() }
      }
      .buttonStyle(ActionButtonStyle(.cancelAction))
      .keyboardShortcut(.cancelAction)
      .e2eFrame("signin.cancelLink")
    }
    .padding(30)
  }

  // MARK: New account

  private func askForName(_ account: DewAccount) -> some View {
    VStack(spacing: 14) {
      Image(systemName: "hand.wave.fill").font(.system(size: 40)).foregroundColor(theme.accent)
      Text("How should we call you?").font(.title3).fontWeight(.semibold)
      Text("You're in. This name goes on your Dew account.").font(.callout).foregroundColor(.secondary)
      TextField("Name", text: $name)
        .contentSpaciousTextField(inModal: true)
        .focused($focusedField, equals: .name)
        .onSubmit { submitName(account) }
        .e2eFrame("signin.name")
      Button { submitName(account) } label: { Text("Enter").frame(maxWidth: .infinity) }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        .e2eFrame("signin.nameSubmit")
      Button("Go back") { account.resetSignIn() }
        .buttonStyle(ActionButtonStyle(.cancelAction))
        .e2eFrame("signin.skipName")
    }
    .padding(30)
    .onAppear { focusedField = .name }
  }

  // MARK: Signed in

  private func signedIn(_ profile: DewAccount.Profile) -> some View {
    VStack(spacing: 14) {
      Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundColor(.success)
      Text("You're signed in").font(.title3).fontWeight(.semibold)
      Text(profile.email).foregroundColor(.secondary)
      Button { env?.modals.dismiss() } label: { Text("Done").frame(maxWidth: .infinity) }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .keyboardShortcut(.defaultAction)
    }
    .padding(30)
  }

  // MARK: Actions

  private func continueWithEmail(_ account: DewAccount) {
    let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
    guard DewAccount.isValidEmail(trimmed), account.signInStep != .working else { return }
    Task { await account.signIn(email: trimmed.lowercased()) }
  }

  private func submitName(_ account: DewAccount) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    Task {
      await account.continueSignIn(name: trimmed)
      if account.signInStep == .idle { finishSignIn() }
    }
  }

  private func skipName(_ account: DewAccount) {
    account.skipName()
    finishSignIn()
  }

  private func submitCode(_ account: DewAccount) {
    guard codeComplete, account.signInStep != .working else { return }
    let typed = code
    Task {
      await account.submitCode(typed)
      if case .failed = account.signInStep { code = "" }
      finishIfSignedIn(account)
    }
  }

  private static func complete(_ link: DewMagicLink, account: DewAccount, backend: DewBackend?, env: CommandEnvironment?) async {
    guard await account.completeMagicLink(link), account.signInStep != .askForName else { return }
    finish(backend: backend, env: env)
  }

  /// Signed in: done, unless a new account is asked for its name first.
  private func finishIfSignedIn(_ account: DewAccount) {
    if account.isSignedIn, account.signInStep != .askForName, account.signInStep != .working { finishSignIn() }
  }

  /// A dropped link (text or URL).
  private func handleDrop(_ items: [NSItemProvider]) -> Bool {
    guard let backend, let account, let item = items.first else { return false }
    let apiBase = backend.config.apiBase
    let env = self.env
    let accept: @Sendable (String) -> Void = { text in
      Task { @MainActor in
        guard let link = DewMagicLink.parse(text: text, apiBase: apiBase) else { return }
        await Self.complete(link, account: account, backend: backend, env: env)
      }
    }
    if item.canLoadObject(ofClass: NSURL.self) {
      _ = item.loadObject(ofClass: NSURL.self) { object, _ in if let url = object as? NSURL, let s = url.absoluteString { accept(s) } }
    } else {
      _ = item.loadObject(ofClass: NSString.self) { object, _ in if let text = object as? NSString { accept(text as String) } }
    }
    return true
  }

  private func signInWithApple(_ account: DewAccount) {
    guard let backend else { return }
    providers.apple(config: backend.config, over: NSApp.keyWindow) { result in
      switch result {
      case .success(let identity):
        Task {
          await account.signInWithApple(idToken: identity.idToken, nonce: identity.nonce ?? "", name: identity.name)
          finishIfSignedIn(account)
        }
      case .failure(let error):
        account.reportSignInFailure(error)
      }
    }
  }

  private func signInWithGoogle(_ account: DewAccount) {
    guard let backend else { return }
    guard backend.config.googleClientSecret != nil || !backend.config.isProduction else {
      account.reportSignInFailure(DewAPIError.invalidInput(
        "Google sign-in isn't set up in this build (no client secret). Continue with Apple or email."))
      return
    }
    Task {
      do {
        let idToken = try await providers.google(config: backend.config, over: NSApp.keyWindow)
        await account.signInWithGoogle(idToken: idToken)
        finishIfSignedIn(account)
      } catch {
        account.reportSignInFailure(error)
      }
    }
  }

  private func finishSignIn() { Self.finish(backend: backend, env: env) }

  private static func finish(backend: DewBackend?, env: CommandEnvironment?) {
    guard let backend else { return }
    backend.toast?("Signed in to Dew", backend.account.profile?.email, "person.crop.circle.badge.checkmark", false)
    if env?.modals.modal == .signIn { env?.modals.dismiss() }
  }

  private func openMail() {
    guard let mailApp = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "mailto:")!) else { return }
    NSWorkspace.shared.openApplication(at: mailApp, configuration: NSWorkspace.OpenConfiguration())
  }
}

/// Keeps the Apple window / Google session alive while the modal shows.
@MainActor
final class SignInProviders {
  private var appleWindow: AppleSignInWindow?
  private var googleSession: GoogleSignInSession?

  func apple(config: DewBackendConfig, over window: NSWindow?,
             completion: @escaping @MainActor (Result<AppleSignInResponse.Identity, any Error>) -> Void) {
    appleWindow?.cancel()
    let flow = AppleSignInWindow(config: config)
    appleWindow = flow
    flow.start(over: window) { [weak self] result in
      self?.appleWindow = nil
      completion(result)
    }
  }

  func google(config: DewBackendConfig, over window: NSWindow?) async throws -> String {
    googleSession?.cancel()
    let session = GoogleSignInSession(config: config)
    googleSession = session
    defer { googleSession = nil }
    return try await session.start(over: window)
  }

  func cancel() {
    appleWindow?.cancel()
    googleSession?.cancel()
  }
}
