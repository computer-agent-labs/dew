import AppKit
import Observation
import WebKit
import DewCore
import SwiftUI
import UniformTypeIdentifiers

/// `.signIn`: "Continue with Google", "Continue with Apple", "or", the email and its arrow; then "Check your email": the
/// email's 6-digit code (typed here), or its link (opened in any page in Dew, or dropped on the window). A new account
/// without a name is asked "What should we call you?" once signed in.
///
/// `welcomeWindow`: the signed-out window's sign-in card (`SignInCard`). The modal in the
/// app is that card's column on its own (2026-11-27), with the same pieces, flows and steps.
struct SignInModalView: View {
  var welcomeWindow = false
  /// The window's corners, for the card (the card is the window).
  var windowCornerRadius: CGFloat = 16
  /// Shown as a sheet over Settings: what ends it (Done, Cancel, signed in), Settings staying open. Nil: the card is the
  /// modal (or the welcome window), and those end it with `modals.dismiss()` as before.
  var close: (@MainActor () -> Void)?

  @Environment(\.commandEnvironment) private var env
  /// The window's: its first-launch intro (`SignInIntro`), if one plays.
  @Environment(AppState.self) private var appState: AppState?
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
        welcomeCard
      } else {
        modalBody
      }
    }
    // Pointer action: sign-in-drop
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

  // MARK: The modal
  // In the app, the card's column on its own: the logo at the top, the ways to sign in or the email's step in the
  // middle, the footer at the bottom, in the card's pieces, on the dialogs' panel glass with the sign-in's neutral
  // frost over it (design rule C8).

  /// A window too short for the whole card (Dew's go down to 380 pt) has the step on its own, without the logo and the
  /// footer (design rule S2: the lesser parts hidden cleanly).
  private var modalBody: some View {
    ViewThatFits(in: .vertical) {
      modalCard(compact: false)
      modalCard(compact: true)
    }
  }

  private func modalCard(compact: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if !compact {
        SignInLogo()
        Spacer(minLength: 24)
      }
      if let account {
        modalColumn(account)
      } else {
        Text("Dew isn't available in this build.").font(.system(size: 14)).foregroundStyle(.secondary)
      }
      if !compact {
        Spacer(minLength: 24)
        SignInFooter(open: openPrivacyPolicy)
      }
    }
    .frame(width: SignInCardMetrics.columnWidth, alignment: .leading)
    .padding(.horizontal, SignInModalMetrics.inset)
    .padding(.vertical, compact ? SignInModalMetrics.compactInset : SignInModalMetrics.verticalInset)
    .frame(height: compact ? nil : SignInModalMetrics.height)
    .background {  // the dialogs' panel glass (K8), the sign-in's neutral frost over it (C8, as the card's)
      if LiquidGlass.isAvailable {
        ZStack {
          PanelGlass(cornerRadius: SignInModalMetrics.cornerRadius, rimInset: 1)
          if SetupGlassLook.neutral { SetupNeutralFrost(cornerRadius: SignInModalMetrics.cornerRadius) }
        }
      } else {
        theme.background
      }
    }
    .panelOverlay(showOverlay: true, cornerRadius: SignInModalMetrics.cornerRadius)
    .e2eFrame("signin.modal")
  }

  @ViewBuilder
  private func modalColumn(_ account: DewAccount) -> some View {
    switch account.signInStep {
    case .waitingForCode(let email): cardWaiting(account, email: email)
    case .confirmLink(let email, _): cardConfirmLink(account, email: email)
    case .askForName: cardAskForName(account)
    default:
      if account.isSignedIn, let profile = account.profile {
        modalSignedIn(profile)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          SignInStepTitle(text: "Sign in to Dew").padding(.bottom, 10)
          SignInStepText(text: "Sync your workspaces and pages across your Macs, and use Dew Agent.").padding(.bottom, 20)
          cardActions(account)
        }
        .onAppear { focusedField = .email }
      }
    }
  }

  /// Opened while signed in: who, and Done.
  private func modalSignedIn(_ profile: DewAccount.Profile) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      SignInStepTitle(text: "You're signed in").padding(.bottom, 10)
      SignInStepText(text: profile.email).padding(.bottom, 20)
      Button("Done") { if let close { close() } else { env?.modals.dismiss() } }
        .buttonStyle(SignInCardButtonStyle(.primary))
        .keyboardShortcut(.defaultAction)
        .e2eFrame("signin.done")
    }
  }

  /// In the app, the policy opens in a page of its own (signed out on first launch, the default browser), with the modal
  /// and Settings under it out of its way.
  private func openPrivacyPolicy() {
    env?.context.createTab(url: DewURLs.privacyPolicy, options: TabOpenOptions())
    close?()
    env?.modals.dismiss()
  }

  // MARK: The signed-out window's card
  // The column shows the ways to sign in, or the email flow's step in their place; Apple's page takes the preview's
  // place on the right.

  private var welcomeCard: some View {
    SignInIntroScope(model: appState?.signInIntro) {
      card
    }
    .e2eFrame("signin.welcomeWindow")
  }

  private var card: some View {
    SignInCard(cornerRadius: windowCornerRadius) {
      if let account {
        cardColumn(account)
      } else {
        Text("Dew isn't available in this build.").font(.system(size: 14)).foregroundStyle(.secondary)
      }
    } slot: {
      if let webView = providers.appleWebView {
        WelcomeAppleWebView(webView: webView)
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
          .e2eFrame("signin.appleEmbedded")
      } else {
        SignInAppPreview()
      }
    }
    .overlay { SignInWelcomeReady() }
  }

  @ViewBuilder
  private func cardColumn(_ account: DewAccount) -> some View {
    switch account.signInStep {
    case .waitingForCode(let email): cardWaiting(account, email: email)
    case .confirmLink(let email, _): cardConfirmLink(account, email: email)
    case .askForName: cardAskForName(account)
    default:
      VStack(alignment: .leading, spacing: 0) {
        SignInWelcomeTitle().signInIntroInkShadow().signInIntroGlide(.title).padding(.bottom, 26)
        cardActions(account)
      }
    }
  }

  /// Google, Apple, "or", the email and its arrow; what's under way or went wrong just under them (laid over the space
  /// below, so nothing above moves).
  private func cardActions(_ account: DewAccount) -> some View {
    let working = account.signInStep == .working || providers.isWorking
    return VStack(spacing: 9) {
      Button { signInWithGoogle(account) } label: {
        HStack(spacing: 8) {
          Image("google").resizable().interpolation(.high).frame(width: 14, height: 14)
          Text("Continue with Google")
        }
      }
      .buttonStyle(SignInCardButtonStyle(.google))
      .disabled(working)
      .e2eFrame("signin.google")
      .signInReveal(.button(0, filled: false))
      Button { signInWithApple(account) } label: {
        HStack(spacing: 8) {
          Image(systemName: "applelogo").font(.system(size: 14))
          Text("Continue with Apple")
        }
      }
      .buttonStyle(SignInCardButtonStyle(.apple))
      .disabled(working)
      .e2eFrame("signin.apple")
      .signInReveal(.button(1, filled: true))
      SignInOrDivider().padding(.vertical, 2).signInReveal(.button(2, filled: false))
      SignInFieldRow(fieldID: "signin.email", buttonID: "signin.continueEmail", disabled: working, focus: { focusedField = .email },
                     submit: { continueWithEmail(account) }) {
        TextField(text: $email, prompt: Text("Email")) { EmptyView() }
          .focused($focusedField, equals: .email)
          .onSubmit { continueWithEmail(account) }
          .disabled(working)
      }
      // A filled control (the arrow): never blurred.
      .signInReveal(.button(3, filled: true))
    }
    .overlay(alignment: .bottomLeading) {
      cardStatus(account)
        .alignmentGuide(.bottom) { $0[.top] - 14 }
    }
  }

  /// What's under way (a provider's page, the backend), what went wrong, or why the account was signed out.
  @ViewBuilder
  private func cardStatus(_ account: DewAccount) -> some View {
    Group {
      if providers.isWorking {
        HStack(spacing: 10) {
          LoadingEllipsisText(text: providers.isWaitingForSafari ? "Finish signing in with Apple in Safari"
            : providers.isSigningInWithApple ? "Finish signing in with Apple" : "Waiting for Google")
          Button("Cancel") { providers.cancel() }
            .buttonStyle(.dewPlain)
            .foregroundStyle(.secondary)
            .underline()
            .e2eFrame("signin.cancelProvider")
        }
        .foregroundStyle(.secondary)
      } else {
        switch account.signInStep {
        case .working:
          LoadingEllipsisText(text: "Signing in").foregroundStyle(.secondary)
        case .failed(let message):
          Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundColor(.alert)
            .e2eFrame("signin.error")
        default:
          if let reason = account.signedOutReason { Text(reason).foregroundStyle(.secondary).e2eFrame("signin.reason") }
        }
      }
    }
    .font(.system(size: 12.5))
    .multilineTextAlignment(.leading)
    .fixedSize(horizontal: false, vertical: true)
    .frame(width: SignInCardMetrics.columnWidth, alignment: .leading)
  }

  /// The email is on its way: type its code (it signs in by itself at the sixth digit), or open its link.
  private func cardWaiting(_ account: DewAccount, email: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      SignInStepTitle(text: "Check your email").padding(.bottom, 10)
      Text("We sent a 6-digit code to **\(email)**. Type it here, or open the email's link in Dew. If it isn't in your inbox, look in spam.")
        .font(.system(size: 14))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 20)
      SignInFieldRow(fieldID: "signin.code", buttonID: "signin.codeSubmit", disabled: !codeComplete, focus: { focusedField = .code },
                     submit: { submitCode(account) }) {
        codeField(account)
      }
      codeStatus(account)
        .font(.system(size: 12.5))
        .padding(.top, 8)
      Button { openMail() } label: {
        HStack(spacing: 8) {
          Image(systemName: "envelope.fill").font(.system(size: 13))
          Text("Open Mail")
        }
      }
      .buttonStyle(SignInCardButtonStyle(.secondary))
      .padding(.top, 12)
      .e2eFrame("signin.openMail")
      HStack(spacing: 14) {
        Button("Send a new code") { code = ""; Task { await account.resendCode() } }
          .e2eFrame("signin.resend")
        Button("Use a different email") { code = ""; account.resetSignIn() }
          .keyboardShortcut(.cancelAction)
          .e2eFrame("signin.back")
      }
      .disabled(account.isSubmittingCode)
      .buttonStyle(.dewPlain)
      .font(.system(size: 12.5))
      .foregroundStyle(.secondary)
      .underline()
      .padding(.top, 16)
    }
    .onAppear { focusedField = .code }
  }

  /// A sign-in link from a page or another app: only on a click, and only after a moment.
  private func cardConfirmLink(_ account: DewAccount, email: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      SignInStepTitle(text: "Sign in to Dew?").padding(.bottom, 10)
      Group {
        if account.isSignedIn, let current = account.profile?.email, current.lowercased() != email.lowercased() {
          Text("A sign-in link for **\(email)** was opened. You're signed in as \(current); continuing switches accounts.")
        } else {
          Text("A sign-in link for **\(email)** was opened. Only continue if you asked for this link.")
        }
      }
        .font(.system(size: 14))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, downloadsStop(for: email) == nil ? 20 : 8)
      if let line = downloadsStop(for: email) {
        Text(line)
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, 20)
          .e2eFrame("signin.downloadsStop")
      }
      Button {
        Task { if await account.confirmPendingLink() { finishSignIn() } }
      } label: {
        Text("Sign in as \(email)").truncationMode(.middle)
      }
      .buttonStyle(SignInCardButtonStyle(.primary))
      .disabled(!confirmEnabled)
      .task {
        confirmEnabled = false
        try? await Task.sleep(for: .seconds(1))
        confirmEnabled = true
      }
      .e2eFrame("signin.confirmLink")
      Button("Cancel") {
        account.resetSignIn()
        // In the app the modal ends with it (on the signed-out window the card stays).
        guard !welcomeWindow else { return }
        if let close { close() } else if !account.isSignedIn || env?.modals.modal == .signIn { env?.modals.dismissCancelled() }
      }
        .buttonStyle(SignInCardButtonStyle(.secondary))
        .keyboardShortcut(.cancelAction)
        .padding(.top, 9)
        .e2eFrame("signin.cancelLink")
    }
  }

  /// A new account, signed in: its name.
  private func cardAskForName(_ account: DewAccount) -> some View {
    let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return VStack(alignment: .leading, spacing: 0) {
      SignInStepTitle(text: "What should we call you?").padding(.bottom, 10)
      Text("You're in. This name goes on your Dew account.")
        .font(.system(size: 14))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 20)
      SignInFieldRow(fieldID: "signin.name", buttonID: "signin.nameSubmit", disabled: !hasName || account.isSavingName,
                     focus: { focusedField = .name }, submit: { submitName(account) }) {
        TextField(text: $name, prompt: Text("Your name")) { EmptyView() }
          .focused($focusedField, equals: .name)
          .onSubmit { submitName(account) }
      }
      nameStatus(account)
        .font(.system(size: 12.5))
        .padding(.top, 8)
      Button("Skip") { skipName(account) }
        .buttonStyle(.dewPlain)
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
        .underline()
        .keyboardShortcut(.cancelAction)
        .padding(.top, 16)
        .e2eFrame("signin.skipName")
    }
    .onAppear { focusedField = .name }
    // The code's last digit signs in, and the card is rebuilt under this step as it appears: the focus onAppear gives
    // can be lost, leaving nothing with the keyboard (dogfood, 2026-11-06). Again, once it's in the window.
    .task {
      try? await Task.sleep(for: .milliseconds(150))
      if focusedField != .name { focusedField = .name }
    }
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

  /// Checking the code, why it didn't work, or that a new one went out.
  @ViewBuilder
  private func codeStatus(_ account: DewAccount) -> some View {
    if account.isSubmittingCode {
      LoadingEllipsisText(text: "Signing in").foregroundStyle(.secondary)
    } else if let error = account.codeError {
      Label(error, systemImage: "exclamationmark.triangle.fill")
        .foregroundColor(.alert)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .e2eFrame("signin.error")
    } else if account.codeResent {
      Text("We sent a new code.").foregroundStyle(.secondary).e2eFrame("signin.codeResent")
    }
  }

  // MARK: A link from a page or another app

  /// Continuing as `email` opens another account's data (or this account's own, elsewhere) in place, which stops the
  /// downloads in progress: the line that says so, nil when it doesn't switch or nothing downloads (2026-11-03).
  private func downloadsStop(for email: String) -> String? {
    guard let app = appState, app.accountData?.signInOpensOtherData(email: email) == true else { return nil }
    return AlertCatalogue.downloadsStop(app.activeDownloadCount)
  }

  /// Saving the name, or why it couldn't be saved.
  @ViewBuilder
  private func nameStatus(_ account: DewAccount) -> some View {
    if account.isSavingName {
      LoadingEllipsisText(text: "Saving").foregroundStyle(.secondary)
    } else if let error = account.nameError {
      Label(error, systemImage: "exclamationmark.triangle.fill")
        .foregroundColor(.alert)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .e2eFrame("signin.error")
    }
  }

  // MARK: Actions

  /// Mails the code and link. An address that isn't one says so; an empty field takes the focus instead.
  private func continueWithEmail(_ account: DewAccount) {
    let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
    guard account.signInStep != .working, !providers.isWorking else { return }
    guard !trimmed.isEmpty else {
      focusedField = .email
      return
    }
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
    guard codeComplete, !account.isSubmittingCode else { return }
    let typed = code
    Task {
      await account.submitCode(typed)
      if account.codeError != nil { code = "" }
      finishIfSignedIn(account)
    }
  }

  private static func complete(_ link: DewMagicLink, account: DewAccount, backend: DewBackend?, env: CommandEnvironment?,
                               app: AppState?, close: (@MainActor () -> Void)?) async {
    guard await account.completeMagicLink(link), account.signInStep != .askForName else { return }
    finish(backend: backend, env: env, app: app)
    close?()  // over Settings: the card ends, Settings stays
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
    let app = appState
    let close = self.close
    let accept: @Sendable (String) -> Void = { text in
      Task { @MainActor in
        guard let link = DewMagicLink.parse(text: text, apiBase: apiBase) else { return }
        await Self.complete(link, account: account, backend: backend, env: env, app: app, close: close)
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
          guard let nonce = identity.nonce else { return }
          await account.signInWithApple(idToken: identity.idToken, nonce: nonce, name: identity.name)
          finishIfSignedIn(account)
        }
      case .failure(let error):
        account.reportSignInFailure(error)
      }
    }
  }

  private func signInWithGoogle(_ account: DewAccount) {
    guard let backend else { return }
    Task {
      do {
        let grant = try await providers.google(config: backend.config, over: NSApp.keyWindow)
        await account.signInWithGoogle(grant)
        finishIfSignedIn(account)
      } catch {
        account.reportSignInFailure(error)
      }
    }
  }

  private func finishSignIn() {
    Self.finish(backend: backend, env: env, app: appState)
    close?()  // over Settings: Account shows the signed-in account
  }

  /// Signed in: a toast says so, unless setup follows in the card (on a Mac that hasn't been set up: an account the
  /// server routes through setup, whole or short, or a new one where it doesn't say): its first page says it, and the
  /// toast landed across the card's bottom edge.
  private static func finish(backend: DewBackend?, env: CommandEnvironment?, app: AppState?) {
    guard let backend else { return }
    if postsSignedInToast(account: backend.account, app: app) {
      backend.toast?("Signed in to Dew", backend.account.profile?.email, "person.crop.circle.badge.checkmark", false)
    }
    if env?.modals.modal == .signIn { env?.modals.dismiss() }
  }

  /// Whether a sign-in says so with a toast: not when setup follows in the card (an account the server routes through
  /// setup, whole or short, or a new one where it doesn't say).
  static func postsSignedInToast(account: DewAccount, app: AppState?) -> Bool {
    let routed = account.setupRoute.map { $0 != .serverWithoutFlag } ?? false
    return !(app?.onboarding != nil && (routed || account.isNewAccount))
  }

  private func openMail() {
    guard let mailApp = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "mailto:")!) else { return }
    NSWorkspace.shared.openApplication(at: mailApp, configuration: NSWorkspace.OpenConfiguration())
  }
}
