import AppKit
import Observation
import WebKit
import DewCore
import SwiftUI
import UniformTypeIdentifiers

/// `.signIn` — "Continue with Google", "Continue with Apple", "or", email → "Continue with email"; then "Check your
/// email": the email's 6-digit code (typed here), or its link (opened in any page in Dew, or dropped on the window). A new
/// account without a name is asked "How should we call you?" once signed in.
///
/// `welcomeWindow`: the signed-out window's sign-in card instead (`SignInCard`), with the
/// same flows and steps in its left column.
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
            : providers.appleWebView != nil ? "Finish signing in with Apple" : "Waiting for Google")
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
      Text("A sign-in link for **\(email)** was opened. Only continue if you asked for this link.")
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
      Button("Cancel") { account.resetSignIn() }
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
        .buttonStyle(.dewPlain)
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
        LoadingEllipsisText(text: providers.isWaitingForSafari ? "Finish signing in with Apple in Safari" : "Loading").font(.callout)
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
        Text(reason).font(.callout).foregroundColor(.secondary).e2eFrame("signin.reason")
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
        .disabled(!codeComplete || account.isSubmittingCode)
        .e2eFrame("signin.codeSubmit")
      codeStatus(account)
        .font(.callout)
      HStack(spacing: 14) {
        Button("Open Mail") { openMail() }.e2eFrame("signin.openMail")
        Button("Send a new code") { code = ""; Task { await account.resendCode() } }.e2eFrame("signin.resend")
        Button("Use a different email") { code = ""; account.resetSignIn() }
          .keyboardShortcut(.cancelAction)
          .e2eFrame("signin.back")
      }
      .disabled(account.isSubmittingCode)
      .buttonStyle(.dewPlain)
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
      if let line = downloadsStop(for: email) {
        Text(line)
          .font(.callout).foregroundColor(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
          .e2eFrame("signin.downloadsStop")
      }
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
        if let close { close() } else if !account.isSignedIn || env?.modals.modal == .signIn { env?.modals.dismiss() }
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
        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || account.isSavingName)
        .e2eFrame("signin.nameSubmit")
      nameStatus(account)
        .font(.callout)
      Button("Skip") { skipName(account) }
        .buttonStyle(ActionButtonStyle(.cancelAction))
        .e2eFrame("signin.skipName")
    }
    .padding(30)
    .onAppear { focusedField = .name }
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

  // MARK: Signed in

  private func signedIn(_ profile: DewAccount.Profile) -> some View {
    VStack(spacing: 14) {
      Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundColor(.success)
      Text("You're signed in").font(.title3).fontWeight(.semibold)
      Text(profile.email).foregroundColor(.secondary)
      Button { if let close { close() } else { env?.modals.dismiss() } } label: { Text("Done").frame(maxWidth: .infinity) }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .keyboardShortcut(.defaultAction)
    }
    .padding(30)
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
    guard backend.config.googleClientSecret != nil || !backend.config.isProduction else {
      account.reportSignInFailure(DewAPIError.invalidInput(
        "Google sign-in isn't set up in this build (no client secret). Continue with Apple or email."))
      return
    }
    Task {
      do {
        let google = try await providers.google(config: backend.config, over: NSApp.keyWindow)
        await account.signInWithGoogle(idToken: google.idToken, nonce: google.nonce)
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

/// Keeps the Apple window / Google session alive while the modal shows.
@MainActor
@Observable
final class SignInProviders {
  private(set) var isWorking = false
  private(set) var appleWebView: WKWebView?
  private(set) var isWaitingForSafari = false
  private var appleWindow: AppleSignInWindow?
  private var appleInSafari: AppleBrowserSignIn?
  private var googleSession: GoogleSignInSession?

  func apple(config: DewBackendConfig, over window: NSWindow?, embedded: Bool = false,
             completion: @escaping @MainActor (Result<AppleSignInResponse.Identity, any Error>) -> Void) {
    guard !isWorking else { return }
    isWorking = true
    if config.appleBrowserReturnURL != nil { return appleThroughSafari(config: config, completion: completion) }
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

  /// Safari by name, not the default browser: Dew is often the default, and Safari is where Apple offers Touch ID.
  private func appleThroughSafari(config: DewBackendConfig, completion: @escaping @MainActor (Result<AppleSignInResponse.Identity, any Error>) -> Void) {
    let flow = AppleBrowserSignIn(config: config)
    appleInSafari = flow
    isWaitingForSafari = true
    flow.start(open: { url in
      guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
        return flow.fail("Couldn't open Safari. Continue with email instead.")
      }
      NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration()) { _, error in
        guard error != nil else { return }
        Task { @MainActor in flow.fail("Couldn't open Safari. Continue with email instead.") }
      }
    }, returned: {
      // Safari is in front and the rest happens here. `NSApp.activate()` is refused from behind (`requestActivation`).
      AppActivation.activate(ignoringOtherApps: true)
    }, completion: { [weak self] result in
      self?.appleInSafari = nil
      self?.isWaitingForSafari = false
      self?.isWorking = false
      completion(result)
    })
  }

  func google(config: DewBackendConfig, over window: NSWindow?) async throws -> (idToken: String, nonce: String) {
    guard !isWorking else { throw DewAPIError.invalidInput("A sign-in is already in progress.") }
    isWorking = true
    let session = GoogleSignInSession(config: config)
    googleSession = session
    defer { googleSession = nil; isWorking = false }
    return try await session.start(over: window)
  }

  func cancel() {
    appleWindow?.cancel()
    appleInSafari?.cancel()
    googleSession?.cancel()
  }
}
