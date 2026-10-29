import AppKit
import Observation
import WebKit
import DewCore
import SwiftUI
import UniformTypeIdentifiers

/// `.signIn` — the sign-in view as a modal: "Continue with Google", "Continue with Apple", "or",
/// email → "Continue with email"; then "A login link has been sent to …" (Open mail, and — new — paste the link, since
/// the email may open in another browser), or "How should we call you?" for a new account. The link also works dropped
/// on the modal or opened in any page.
struct SignInModalView: View {
  /// Full-window welcome sign-in; the existing account modal shares the transport and link handling.
  var welcomeWindow = false
  var startedLoggedIn = false
  @State private var welcomeMode: WelcomeMode = .welcome
  @State private var openEmailFields = false
  @State private var completedTypingAnimation = false
  @State private var startTyping = false
  @State private var messageSize: CGSize = .zero
  private enum WelcomeMode {
    case welcome, signingUp, loggingIn
    var actionText: String { self == .signingUp ? "Sign up" : "Continue" }
  }
  init(welcomeWindow: Bool = false, startedLoggedIn: Bool = false) {
    self.welcomeWindow = welcomeWindow
    self.startedLoggedIn = startedLoggedIn
    _completedTypingAnimation = State(initialValue: startedLoggedIn)
    _startTyping = State(initialValue: startedLoggedIn)
  }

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
    Group {
      if welcomeWindow {
        originalWelcomeWindow
      } else {
        modalBody
      }
    }
    .onDrop(of: [.url, .plainText], isTargeted: nil) { items in handleDrop(items) }
    .onAppear {
      if case .failed = account?.signInStep { account?.resetSignIn() }
    }
    .onDisappear {
      providers.cancel()
      if case .failed = account?.signInStep { account?.resetSignIn() }
      if case .confirmLink = account?.signInStep { account?.resetSignIn() }
    }
  }

  private var modalBody: some View {
    VStack(spacing: 0) {
      if let account {
        content(account)
      } else {
        Text("Dew isn't available in this build.").foregroundColor(.secondary).padding(30)
      }
    }
    .frame(width: 432)
    .background {  // the Lazy Search glass from macOS 26, like the dialogs (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: 1) } else { theme.background }
    }
    .panelOverlay(showOverlay: true, cornerRadius: 18)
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

  // MARK: Full-window sign-in
  // The sign-in view, not the onboarding glass panel. Keep its logo, 55 pt typing
  // treatment, 250 pt stacked actions, provider order, deferred email fields, embedded Apple page and footer.

  private var originalWelcomeWindow: some View {
    GeometryReader { geometry in
      ZStack(alignment: completedTypingAnimation ? .center : .leading) {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(Color.staticBackground)
          .frame(maxWidth: completedTypingAnimation ? .infinity : messageSize.width + (messageSize.width < 10 ? 80 : 60),
                 maxHeight: completedTypingAnimation ? .infinity : messageSize.height + 35)
          .padding(.leading, completedTypingAnimation ? 0 : max(0, (geometry.size.width - 435) / 2))
          .padding(.bottom, completedTypingAnimation ? 0 : 120)
          .opacity(startTyping ? 1 : 0)
        VStack(spacing: 0) {
          Spacer(minLength: 10)
          if let account {
            switch account.signInStep {
            case .waitingForCode(let email): waiting(account, email: email).frame(width: 432)
            case .confirmLink(let email, _): confirmLink(account, email: email).frame(width: 432)
            case .askForName: askForName(account).frame(width: 360)
            default: originalWelcomeActions(account)
            }
          }
          Spacer(minLength: 10)
          Button { NSWorkspace.shared.open(DewURLs.privacyPolicy) } label: {
            (Text("© Computer Agent Labs, Inc. 2024 – ") + Text("Privacy Policy").underline())
              .foregroundColor(.secondary.opacity(0.5)).font(.caption)
          }
          .buttonStyle(.borderless)
          .padding(.bottom, 10)
          .opacity(completedTypingAnimation ? 1 : 0)
        }
        .frame(maxWidth: .infinity)
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
    .background(Color.staticBackground.opacity(completedTypingAnimation ? 1 : 0))
    .animationWrapper(.easeInOut(duration: 1), value: completedTypingAnimation)
    .animationWrapper(.easeInOut(duration: 0.1), value: welcomeMode)
    .overlay {
      if completedTypingAnimation { Color.clear.e2eFrame("signin.welcomeReady").allowsHitTesting(false) }
    }
    .e2eFrame("signin.welcomeWindow")
  }

  private func originalWelcomeActions(_ account: DewAccount) -> some View {
    let working = account.signInStep == .working || providers.isWorking
    let showingWebView = providers.appleWebView != nil
    let validEmail = DewAccount.isValidEmail(email.trimmingCharacters(in: .whitespacesAndNewlines))
    let validName = welcomeMode != .signingUp || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return VStack(spacing: 20) {
      HStack(spacing: 6) {
        DewImage.logoIcon.resizable().scaledToFit().frame(width: 39)
        DewImage.symbol(.dewWatermarkFill).resizable().scaledToFit().frame(height: 26)
        if showingWebView { Spacer() }
      }
      .foregroundColor(.primary)
      .opacity(completedTypingAnimation ? 1 : 0)
      .frame(width: 500)

      if !showingWebView {
        WelcomeToAppTypingView(completed: $completedTypingAnimation, welcomeMessageSize: $messageSize,
                               startTyping: $startTyping, fullWelcomeMessage: "welcome home")
          .padding(.trailing, 7)
          .padding(.bottom, 25)
      }

      VStack(spacing: 10) {
        if welcomeMode == .welcome {
          Button { welcomeMode = .signingUp } label: { Text("I'm new!").frame(maxWidth: .infinity) }
            .buttonStyle(WelcomeSignInButtonStyle(.signup)).e2eFrame("signin.new")
          Button { welcomeMode = .loggingIn } label: { Text("Login").frame(maxWidth: .infinity) }
            .buttonStyle(WelcomeSignInButtonStyle(.login)).e2eFrame("signin.login")
        } else {
          if let webView = providers.appleWebView {
            WelcomeAppleWebView(webView: webView)
              .frame(width: 500, height: 600)
              .smoothCornerRadius(8)
              .e2eFrame("signin.appleEmbedded")
          } else {
            Button { signInWithGoogle(account) } label: {
              HStack {
                Image("google").resizable().scaledToFit().frame(width: 13, height: 13)
                Text("\(welcomeMode.actionText) with Google")
              }.frame(maxWidth: .infinity)
            }
            .buttonStyle(WelcomeSignInButtonStyle(.google)).disabled(working).e2eFrame("signin.google")
            Button { signInWithApple(account) } label: {
              HStack {
                Image(systemName: "applelogo").font(.system(size: 14)).frame(width: 13)
                Text("\(welcomeMode.actionText) with Apple")
              }.frame(maxWidth: .infinity)
            }
            .buttonStyle(WelcomeSignInButtonStyle(.apple)).disabled(working).e2eFrame("signin.apple")
          }
          HStack {
            Rectangle().fill(Color.secondary.opacity(0.2)).frame(maxWidth: .infinity, maxHeight: 1)
            Text("or").font(.callout).foregroundColor(.secondary)
            Rectangle().fill(Color.secondary.opacity(0.2)).frame(maxWidth: .infinity, maxHeight: 1)
          }.opacity(0.5)
          if openEmailFields {
            if welcomeMode == .signingUp {
              TextField("Name", text: $name).contentSpaciousTextField(inModal: true)
                .focused($focusedField, equals: .name).disabled(working).e2eFrame("signin.signupName")
            }
            TextField("Email", text: $email).contentSpaciousTextField(inModal: true)
              .focused($focusedField, equals: .email).onSubmit { continueWithEmail(account) }
              .disabled(working).e2eFrame("signin.email")
          }
          status(account)
          Button {
            guard openEmailFields && validEmail else {
              openEmailFields = true
              focusedField = welcomeMode == .signingUp ? .name : .email
              return
            }
            continueWithEmail(account)
          } label: {
            HStack {
              Image(systemName: "envelope.fill").font(.system(size: 14)).frame(width: 13)
              Text("\(welcomeMode.actionText) with email")
            }.frame(maxWidth: .infinity)
          }
          .buttonStyle(WelcomeSignInButtonStyle(.email(disabled: !(validEmail && validName))))
          .disabled(working).e2eFrame("signin.continueEmail")
          Button("← Back") {
            providers.cancel()
            account.resetSignIn()
            if !showingWebView { welcomeMode = .welcome }
            name = ""; email = ""; openEmailFields = false
          }
          .buttonStyle(.basic).opacity(0.51).disabled(account.signInStep == .working)
          .e2eFrame("signin.back")
        }
      }
      .frame(width: 250)
      .opacity(completedTypingAnimation ? 1 : 0)
    }
    .onAppear { focusedField = .code }
  }

  // MARK: Welcome

  private func welcome(_ account: DewAccount) -> some View {
    let working = account.signInStep == .working || providers.isWorking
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
    if providers.isWorking && providers.appleWebView == nil {
      HStack {
        LoadingEllipsisText(text: "Loading").font(.callout)
        Button("Cancel") { providers.cancel() }.buttonStyle(.basic)
      }
    }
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
      .padding(.top, 6)
      Button("Go back") {
        account.resetSignIn()
        if welcomeWindow { welcomeMode = .welcome; openEmailFields = false }
      }
        .buttonStyle(ActionButtonStyle(.cancelAction))
        .keyboardShortcut(.cancelAction)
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
      Button("Go back") {
        account.resetSignIn()
        if welcomeWindow { welcomeMode = .welcome; openEmailFields = false }
      }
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
    guard DewAccount.isValidEmail(trimmed), account.signInStep != .working, !providers.isWorking else { return }
    let signUpName = welcomeWindow && welcomeMode == .signingUp ? name.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    guard signUpName != "" else { return }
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
    providers.apple(config: backend.config, over: NSApp.keyWindow, embedded: welcomeWindow) { result in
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
@Observable
final class SignInProviders {
  private(set) var isWorking = false
  private(set) var appleWebView: WKWebView?
  private var appleWindow: AppleSignInWindow?
  private var googleSession: GoogleSignInSession?

  func apple(config: DewBackendConfig, over window: NSWindow?, embedded: Bool = false,
             completion: @escaping @MainActor (Result<AppleSignInResponse.Identity, any Error>) -> Void) {
    guard !isWorking else { return }
    isWorking = true
    let flow = AppleSignInWindow(config: config)
    appleWindow = flow
    flow.start(over: window, embedded: embedded) { [weak self] result in
      self?.appleWindow = nil
      self?.appleWebView = nil
      self?.isWorking = false
      completion(result)
    }
    if embedded { appleWebView = flow.embeddedWebView }
  }

  func google(config: DewBackendConfig, over window: NSWindow?) async throws -> String {
    guard !isWorking else { throw DewAPIError.invalidInput("A sign-in is already in progress.") }
    isWorking = true
    let session = GoogleSignInSession(config: config)
    googleSession = session
    defer { googleSession = nil; isWorking = false }
    return try await session.start(over: window)
  }

  func cancel() {
    appleWindow?.cancel()
    googleSession?.cancel()
  }
}
