import AppKit
import DewCore

/// The sign-in modal (Account/SignInModalView.swift's `SignInModalView()`, `welcomeWindow == false`: `modalBody`, in
/// AppKit): 432 pt wide, 30 pt in, on the panel glass (r18, its rim and clip 1 pt in) with the panel outline (primary 5 %).
/// One step at a time, each a centred column 372 pt wide:
///
/// - Welcome (16 apart): the Dew mark of the picked app icon (44 pt, `DewMarkImage`), "Sign in to Dew" (title2 semibold) and the line under it (callout,
///   grey, centred), 10 apart and 4 more below; Continue with Google / Apple (secondary action, full width, their symbol
///   15 pt medium 8 pt before the title, 8 apart); "or" (callout, grey) between primary 10 % lines; the email (the
///   modal's spacious field) and Continue with email (main action, full width) 8 apart; what's under way or went wrong;
///   "© Computer Agent Labs, Inc. –" and the privacy policy (caption, 4 apart).
/// - Check your email, Sign in to Dew? (a link from a page or another app), How should we call you? and You're signed
///   in (14 apart): a 40 pt symbol, the title (title3 semibold), the text (callout, grey, centred), then the step's field,
///   buttons and status.
///
/// Esc presses "Use a different email" (code) and Cancel (link), Return presses Done (signed in), as their
/// `keyboardShortcut`s do; Return in a field submits it. The code signs in by itself at its sixth digit; "Sign in as"
/// takes a click only after a second. A sign-in link dropped on the modal signs in.
@MainActor
final class TwinSignInModal: TwinG3Modal {
  static let width: CGFloat = 432
  private static let padding: CGFloat = 30
  private var columnWidth: CGFloat { Self.width - 2 * Self.padding }
  /// `PanelGlass(cornerRadius: 18, rimInset: 1)` with its r18 `panelOverlay`, as the dialogs' (`ModalDialogView`).
  override var isR18Panel: Bool { true }

  /// A view of the column, `spacing` under the one before: full width (`.frame(maxWidth: .infinity)`, a field), else
  /// centred at its own width.
  private struct Row {
    let view: NSView
    let spacing: CGFloat
    let full: Bool
    let size: (CGFloat) -> CGSize
  }

  private let app: AppState
  private let env: CommandEnvironment
  private let glass: TwinPanelGlass
  private let outline = TwinStillShapeLayer()
  private var container: NSView?
  private var rows: [Row] = []
  /// What the column was built from (`stateKey()`), and its step ("welcome", "code", "link", "name", "in", "none").
  private var shownKey: String?
  private var shownKind = ""
  private let providers = SignInProviders()
  private var observation: TwinObservation?
  private var paletteObservation: TwinObservation?
  private var monitor: Any?
  private var wasInWindow = false
  // The fields keep what's typed across the steps (`@State email / code / name`).
  private let email: TwinG3Field
  private let code: TwinG3Field
  private let name: TwinG3Field
  /// "Sign in as" takes a click only after a moment (`confirmEnabled`).
  private var confirmEnabled = false
  private var confirmGeneration = 0
  private weak var continueButton: TwinSignInModalButton?
  private weak var codeButton: TwinSignInModalButton?
  private weak var nameButton: TwinSignInModalButton?
  private weak var confirmButton: TwinSignInModalButton?
  /// The step's `.keyboardShortcut(.cancelAction)` / `.keyboardShortcut(.defaultAction)` button, while it can be pressed.
  private var cancelShortcut: (() -> Void)?
  private var defaultShortcut: (() -> Void)?

  private var backend: DewBackend? { env.backend }
  private var account: DewAccount? { backend?.account }
  /// Shown as a sheet over Settings: what ends it (Done, Cancel, signed in), Settings staying open. Nil: the card is the
  /// modal, and those end it with `modals.dismiss()` as before.
  private let close: (@MainActor () -> Void)?

  init(app: AppState, env: CommandEnvironment, close: (@MainActor () -> Void)? = nil) {
    self.app = app
    self.env = env
    self.close = close
    glass = TwinPanelGlass(app: app)
    email = TwinG3Field(app: app, placeholder: "Email")
    code = TwinG3Field(app: app, placeholder: "6-digit code", font: .monospacedSystemFont(ofSize: 15, weight: .medium))
    name = TwinG3Field(app: app, placeholder: "Name")
    super.init(frame: .zero)
    wantsLayer = true
    // `panelOverlay`'s `smoothCornerRadius(18, insetBy: 1)` clips the glass 1 pt in (r17); its rim is on that edge.
    glass.cornerRadius = 17
    glass.rimInset = 0
    addSubview(glass)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    layer?.addSublayer(outline)
    E2EViewFramesTwin.tag(self, "signin.modal")

    TwinAccessibility.setIdentifier("signin.email", on: email.field)
    E2EViewFramesTwin.tag(email, "signin.email")
    email.onSubmit = { [weak self] in self?.continueWithEmail() }
    email.onEdit = { [weak self] in self?.updateEnabled() }
    // `codeField`'s `.e2eFrame` is inside its `contentSpaciousTextField`: the field itself, not its plate.
    TwinAccessibility.setIdentifier("signin.code", on: code.field)
    E2EViewFramesTwin.tag(code.field, "signin.code")
    code.onSubmit = { [weak self] in self?.submitCode() }
    code.onEdit = { [weak self] in self?.codeEdited() }
    TwinAccessibility.setIdentifier("signin.name", on: name.field)
    E2EViewFramesTwin.tag(name, "signin.name")
    name.onSubmit = { [weak self] in self?.submitName() }
    name.onEdit = { [weak self] in self?.updateEnabled() }

    // Pointer action: sign-in-drop
    registerForDraggedTypes([.URL, .string])
    // `onAppear`.
    if case .failed = account?.signInStep { account?.resetSignIn() }
    observation = TwinObservation(read: { [weak self] in _ = self?.stateKey() }, changed: { [weak self] _ in self?.rebuild() })
    colors = TwinSettingsChoiceColors(app: app)
    paletteObservation = TwinObservation(value: { [weak self] in TwinSettingsChoiceColors(app: self?.app) }, changed: { [weak self] _ in
      guard let self else { return }
      self.colors = TwinSettingsChoiceColors(app: self.app)
      TwinSignInModal.relayout(self, colors: self.colors)
    })
    rebuild()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The palette as last read (the buttons and the accent icons draw in it; layout reads no `@Observable` palette).
  private(set) var colors = TwinSettingsChoiceColors()

  private static func relayout(_ view: NSView, colors: TwinSettingsChoiceColors) {
    (view as? TwinSignInModalButton)?.colors = colors
    view.needsLayout = true
    for sub in view.subviews { relayout(sub, colors: colors) }
  }

  // MARK: In a window

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard window != nil else {
      if wasInWindow { disappeared() }
      wasInWindow = false
      return
    }
    wasInWindow = true
    focusForStep()
    // Esc / Return press the step's cancel / default button (`keyboardShortcut`), while the modal is in a window.
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.window, event.significantModifiers.isEmpty else { return event }
      if event.isEscapeKey, let cancel = self.cancelShortcut {
        cancel()
        return nil
      }
      if event.isReturnKey, let press = self.defaultShortcut {
        press()
        return nil
      }
      return event
    }
  }

  /// `onDisappear`: the provider's window or session goes, and a failure or a link's question with it.
  private func disappeared() {
    providers.cancel()
    if case .failed = account?.signInStep { account?.resetSignIn() }
    if case .confirmLink = account?.signInStep { account?.resetSignIn() }
  }

  // MARK: The step

  private var working: Bool { account?.signInStep == .working || providers.isWorking }
  private var codeComplete: Bool { code.value.filter(\.isNumber).count == 6 }

  /// What the column shows (everything `content(_:)` reads); the column is built again when it changes.
  private func stateKey() -> String {
    guard let account else { return "none" }
    switch account.signInStep {
    case .waitingForCode(let address):
      return "code|\(address)|\(account.isSubmittingCode)|\(account.codeError ?? "")|\(account.codeResent)"
    case .confirmLink(let address, _):
      return "link|\(address)|\(account.isSignedIn)|\(account.profile?.email ?? "")|\(downloadsStop(for: address) ?? "")"
    case .askForName:
      return "name|\(account.isSavingName)|\(account.nameError ?? "")"
    default:
      if account.isSignedIn, let profile = account.profile { return "in|\(profile.email)" }
      return "welcome|\(String(describing: account.signInStep))|\(providers.isWorking)|\(providers.isWaitingForSafari)|"
        + "\(providers.appleWebView != nil)|\(account.signedOutReason ?? "")"
    }
  }

  private func rebuild() {
    let key = stateKey()
    guard key != shownKey else { return }
    shownKey = key
    // The field being typed in keeps the keyboard and its caret (it moves to the new column).
    var editing: (field: NSTextField, selection: NSRange)?
    if let editor = window?.firstResponder as? NSText, let owner = editor.delegate as? NSTextField {
      editing = (owner, editor.selectedRange)
    }
    cancelShortcut = nil
    defaultShortcut = nil
    rows = makeRows()
    let next = TwinSignInModalColumn()
    for r in rows { next.addSubview(r.view) }
    container?.removeFromSuperview()
    addSubview(next, positioned: .above, relativeTo: glass)
    container = next
    let kind = String(key.prefix { $0 != "|" })
    if kind != shownKind {
      shownKind = kind
      appeared(kind)
    }
    updateEnabled()
    sizeChanged()
    if let editing, editing.field.window != nil, editing.field.currentEditor() == nil {
      window?.makeFirstResponder(editing.field)
      if let editor = editing.field.currentEditor() {
        let length = (editor.string as NSString).length
        editor.selectedRange = NSRange(location: min(editing.selection.location, length),
                                       length: min(editing.selection.length, max(0, length - min(editing.selection.location, length))))
      }
    }
  }

  /// A step comes in: its field takes the keyboard (`onAppear { focusedField = … }`); "Sign in as" waits a second
  /// (its `.task`).
  private func appeared(_ kind: String) {
    if kind == "link" {
      confirmEnabled = false
      confirmGeneration += 1
      let generation = confirmGeneration
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
        guard let self, self.confirmGeneration == generation else { return }
        self.confirmEnabled = true
        self.updateEnabled()
      }
    }
    focusForStep()
  }

  private func focusForStep() {
    switch shownKind {
    case "welcome": focusSoon(email)
    case "code": focusSoon(code)
    case "name": focusSoon(name)
    default: break
    }
  }

  private func focusSoon(_ field: TwinG3Field) {
    DispatchQueue.main.async { [weak self, weak field] in
      guard let self, let field, self.window != nil, field.window === self.window else { return }
      self.focus(field)
    }
  }

  private func focus(_ field: TwinG3Field) {
    guard let window = field.window else { return }
    if field.field.currentEditor() == nil || window.firstResponder !== field.field.currentEditor() { window.makeFirstResponder(field.field) }
  }

  /// The buttons that follow what's typed (and the link's wait), without building the column again.
  private func updateEnabled() {
    guard let account else { return }
    continueButton?.isEnabledButton = !working && DewAccount.isValidEmail(email.value.trimmingCharacters(in: .whitespaces))
    codeButton?.isEnabledButton = codeComplete && !account.isSubmittingCode
    nameButton?.isEnabledButton = !name.value.trimmingCharacters(in: .whitespaces).isEmpty && !account.isSavingName
    confirmButton?.isEnabledButton = confirmEnabled
  }

  // MARK: The column

  private func row(_ piece: any TwinSignInModalPiece, _ spacing: CGFloat, full: Bool = false) -> Row {
    Row(view: piece, spacing: spacing, full: full) { piece.size(for: $0) }
  }

  private func fieldRow(_ field: TwinG3Field, _ spacing: CGFloat) -> Row {
    Row(view: field, spacing: spacing, full: true) { CGSize(width: $0, height: field.height) }
  }

  private func makeRows() -> [Row] {
    continueButton = nil
    codeButton = nil
    nameButton = nil
    confirmButton = nil
    guard let account else {
      return [row(TwinSignInModalText("Dew isn't available in this build.", font: Fonts.body, color: .secondaryLabelColor, mode: .centred), 0,
                  full: true)]
    }
    switch account.signInStep {
    case .waitingForCode(let address): return waiting(account, email: address)
    case .confirmLink(let address, _): return confirmLink(account, email: address)
    case .askForName: return askForName(account)
    default:
      if account.isSignedIn, let profile = account.profile { return signedIn(profile) }
      return welcome(account)
    }
  }

  private func icon(_ symbol: String, size: CGFloat, color: @escaping @MainActor () -> NSColor) -> TwinSignInModalIcon {
    TwinSignInModalIcon(symbol: symbol, pointSize: size, color: color)
  }

  private var accent: @MainActor () -> NSColor { { [weak self] in self?.colors.accent ?? .controlAccentColor } }

  // MARK: Welcome

  private func welcome(_ account: DewAccount) -> [Row] {
    let working = self.working
    var rows: [Row] = [
      row(TwinSignInModalMark(size: 44), 0),
      row(TwinSignInModalText("Sign in to Dew", font: Fonts.title2, color: .labelColor, mode: .line), 10),
      row(TwinSignInModalText("Sync your workspaces and pages across your Macs, and use Dew Agent.", font: Fonts.callout, color: .secondaryLabelColor,
                              mode: .centred), 10, full: true),
    ]
    let google = TwinSignInModalButton(app: app, role: .secondaryAction, title: "Continue with Google", symbol: "g.circle.fill") { [weak self] in
      self?.signInWithGoogle()
    }
    google.isEnabledButton = !working
    google.tag("signin.google")
    // The header's `.padding(.bottom, 4)` over the stack's 16.
    rows.append(row(google, 16 + 4, full: true))
    let apple = TwinSignInModalButton(app: app, role: .secondaryAction, title: "Continue with Apple", symbol: "apple.logo") { [weak self] in
      self?.signInWithApple()
    }
    apple.isEnabledButton = !working
    apple.tag("signin.apple")
    rows.append(row(apple, 8, full: true))
    rows.append(row(TwinSignInModalOr(font: Fonts.callout), 16, full: true))
    email.field.isEnabled = !working
    rows.append(fieldRow(email, 16))
    let go = TwinSignInModalButton(app: app, role: .mainAction, title: "Continue with email") { [weak self] in self?.continueWithEmail() }
    go.tag("signin.continueEmail")
    // `.disabled(working || !isValidEmail(email))` from the start: an empty field's button is greyed before any typing.
    go.isEnabledButton = !working && DewAccount.isValidEmail(email.value.trimmingCharacters(in: .whitespaces))
    continueButton = go
    rows.append(row(go, 8, full: true))
    for piece in status(account) { rows.append(row(piece, 16)) }
    let mark = TwinSignInModalText("© Computer Agent Labs, Inc. –", font: Fonts.caption, color: NSColor.secondaryLabelColor.opacity(0.6), mode: .line)
    let policy = TwinSignInModalLink(title: "Privacy Policy", font: Fonts.caption, color: .secondaryLabelColor, underline: true) { [weak self] in
      guard let self else { return }
      self.env.context.createTab(url: DewURLs.privacyPolicy, options: TabOpenOptions())
      self.env.modals.dismiss()
    }
    rows.append(row(TwinSignInModalHStack([mark, policy], spacing: 4), 16))
    return rows
  }

  /// What's under way (a provider), what went wrong, or why the account was signed out: each its own row of the stack.
  private func status(_ account: DewAccount) -> [any TwinSignInModalPiece] {
    var out: [any TwinSignInModalPiece] = []
    if providers.isWorking && providers.appleWebView == nil {
      let loading = TwinSignInModalLoading(text: providers.isWaitingForSafari ? "Finish signing in with Apple in Safari" : "Loading", font: Fonts.callout)
      // `Button("Cancel").buttonStyle(.basic)`: the body font, primary at 70 % (90 % hovered, all of it pressed).
      let cancel = TwinSignInModalLink(title: "Cancel", font: Fonts.body, color: .labelColor, basic: true) { [weak self] in self?.providers.cancel() }
      out.append(TwinSignInModalHStack([loading, cancel], spacing: 8))
    }
    switch account.signInStep {
    case .working:
      out.append(TwinSignInModalLoading(text: "Loading", font: Fonts.callout))
    case .failed(let message):
      let label = TwinSignInModalLabel(message, font: Fonts.callout, color: .alert)
      E2EViewFramesTwin.tag(label, "signin.error")
      out.append(label)
    default:
      if let reason = account.signedOutReason {
        let text = TwinSignInModalText(reason, font: Fonts.callout, color: .secondaryLabelColor, mode: .block)
        E2EViewFramesTwin.tag(text, "signin.reason")
        out.append(text)
      }
    }
    return out
  }

  // MARK: Waiting for the code

  private func waiting(_ account: DewAccount, email address: String) -> [Row] {
    var rows: [Row] = [
      row(icon("envelope.fill", size: 40, color: accent), 0),
      row(TwinSignInModalText("Check your email", font: Fonts.title3, color: .labelColor, mode: .line), 14),
      row(TwinSignInModalText("We sent a 6-digit code to \(address). Type it here, or open the email's link in Dew.", font: Fonts.callout,
                              color: .secondaryLabelColor, mode: .centred), 14, full: true),
      fieldRow(code, 14),
    ]
    let submit = TwinSignInModalButton(app: app, role: .mainAction, title: "Sign in") { [weak self] in self?.submitCode() }
    submit.tag("signin.codeSubmit")
    codeButton = submit
    rows.append(row(submit, 14, full: true))
    if account.isSubmittingCode {
      rows.append(row(TwinSignInModalLoading(text: "Signing in", font: Fonts.callout), 14))
    } else if let error = account.codeError {
      let label = TwinSignInModalLabel(error, font: Fonts.callout, color: .alert)
      E2EViewFramesTwin.tag(label, "signin.error")
      rows.append(row(label, 14))
    } else if account.codeResent {
      let text = TwinSignInModalText("We sent a new code.", font: Fonts.callout, color: .secondaryLabelColor, mode: .block)
      E2EViewFramesTwin.tag(text, "signin.codeResent")
      rows.append(row(text, 14))
    }
    let enabled = !account.isSubmittingCode
    let mail = TwinSignInModalLink(title: "Open Mail", font: Fonts.callout, color: .secondaryLabelColor) { [weak self] in self?.openMail() }
    mail.tag("signin.openMail")
    let resend = TwinSignInModalLink(title: "Send a new code", font: Fonts.callout, color: .secondaryLabelColor) { [weak self] in
      self?.code.value = ""
      self?.updateEnabled()
      Task { await account.resendCode() }
    }
    resend.tag("signin.resend")
    let useOther: () -> Void = { [weak self] in
      self?.code.value = ""
      self?.updateEnabled()
      account.resetSignIn()
    }
    let back = TwinSignInModalLink(title: "Use a different email", font: Fonts.callout, color: .secondaryLabelColor, action: useOther)
    back.tag("signin.back")
    for link in [mail, resend, back] { link.isEnabledLink = enabled }
    if enabled { cancelShortcut = useOther }
    rows.append(row(TwinSignInModalHStack([mail, resend, back], spacing: 14), 14))
    return rows
  }

  // MARK: A link from a page or another app

  /// Continuing as `email` opens another account's data in place, which stops the downloads in progress: the line that
  /// says so, nil when it doesn't switch or nothing downloads.
  private func downloadsStop(for email: String) -> String? {
    guard app.accountData?.signInOpensOtherData(email: email) == true else { return nil }
    return AlertCatalogue.downloadsStop(app.activeDownloadCount)
  }

  private func confirmLink(_ account: DewAccount, email address: String) -> [Row] {
    let text: [(String, Bool)]
    if account.isSignedIn, let current = account.profile?.email, current.lowercased() != address.lowercased() {
      text = [("A sign-in link for ", false), (address, true), (" was opened. You're signed in as \(current); continuing switches accounts.", false)]
    } else {
      text = [("A sign-in link for ", false), (address, true), (" was opened. Only continue if you asked for this link.", false)]
    }
    var rows: [Row] = [
      row(icon("person.crop.circle.badge.questionmark", size: 40, color: accent), 0),
      row(TwinSignInModalText("Sign in to Dew?", font: Fonts.title3, color: .labelColor, mode: .line), 14),
      row(TwinSignInModalText(TwinSignInModalText.rich(text, font: Fonts.callout, color: .secondaryLabelColor, centred: true), mode: .centred),
          14, full: true),
    ]
    if let line = downloadsStop(for: address) {
      let stop = TwinSignInModalText(line, font: Fonts.callout, color: .secondaryLabelColor, mode: .centred)
      E2EViewFramesTwin.tag(stop, "signin.downloadsStop")
      rows.append(row(stop, 14, full: true))
    }
    // A click, never ⏎, and only after a moment: the page that opened the link can't have it accepted for the user.
    let confirm = TwinSignInModalButton(app: app, role: .mainAction, title: "Sign in as \(address)") { [weak self] in
      guard let self, self.confirmEnabled else { return }
      Task { if await account.confirmPendingLink() { self.finishSignIn() } }
    }
    confirm.tag("signin.confirmLink")
    confirmButton = confirm
    rows.append(row(confirm, 14, full: true))
    let dismissLink: () -> Void = { [weak self] in
      account.resetSignIn()
      guard let self else { return }
      if let close = self.close { close() } else if !account.isSignedIn || self.env.modals.modal == .signIn { self.env.modals.dismissCancelled() }
    }
    let cancel = TwinSignInModalButton(app: app, role: .cancelAction, title: "Cancel", action: dismissLink)
    cancel.tag("signin.cancelLink")
    cancelShortcut = dismissLink
    rows.append(row(cancel, 14))
    return rows
  }

  // MARK: New account

  private func askForName(_ account: DewAccount) -> [Row] {
    var rows: [Row] = [
      row(icon("hand.wave.fill", size: 40, color: accent), 0),
      row(TwinSignInModalText("How should we call you?", font: Fonts.title3, color: .labelColor, mode: .line), 14),
      row(TwinSignInModalText("You're in. This name goes on your Dew account.", font: Fonts.callout, color: .secondaryLabelColor, mode: .block), 14),
      fieldRow(name, 14),
    ]
    let enter = TwinSignInModalButton(app: app, role: .mainAction, title: "Enter") { [weak self] in self?.submitName() }
    enter.tag("signin.nameSubmit")
    nameButton = enter
    rows.append(row(enter, 14, full: true))
    if account.isSavingName {
      rows.append(row(TwinSignInModalLoading(text: "Saving", font: Fonts.callout), 14))
    } else if let error = account.nameError {
      let label = TwinSignInModalLabel(error, font: Fonts.callout, color: .alert)
      E2EViewFramesTwin.tag(label, "signin.error")
      rows.append(row(label, 14))
    }
    // No shortcut here (the welcome window's Skip has Esc; the modal's doesn't).
    let skip = TwinSignInModalButton(app: app, role: .cancelAction, title: "Skip") { [weak self] in self?.skipName() }
    skip.tag("signin.skipName")
    rows.append(row(skip, 14))
    return rows
  }

  // MARK: Signed in

  private func signedIn(_ profile: DewAccount.Profile) -> [Row] {
    let done: () -> Void = { [weak self] in
      guard let self else { return }
      if let close = self.close { close() } else { self.env.modals.dismiss() }
    }
    defaultShortcut = done
    return [
      row(icon("checkmark.circle.fill", size: 40, color: { .success }), 0),
      row(TwinSignInModalText("You're signed in", font: Fonts.title3, color: .labelColor, mode: .line), 14),
      row(TwinSignInModalText(profile.email, font: Fonts.body, color: .secondaryLabelColor, mode: .centred), 14, full: true),
      row(TwinSignInModalButton(app: app, role: .mainAction, title: "Done", action: done), 14, full: true),
    ]
  }

  // MARK: Actions (`SignInModalView`'s)

  /// Mails the code and link. An address that isn't one says so; an empty field takes the focus instead.
  private func continueWithEmail() {
    guard let account else { return }
    let trimmed = email.value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard account.signInStep != .working, !providers.isWorking else { return }
    guard !trimmed.isEmpty else { return focus(email) }
    Task { await account.signIn(email: trimmed.lowercased()) }
  }

  private func submitName() {
    guard let account else { return }
    let trimmed = name.value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    Task { [weak self] in
      await account.continueSignIn(name: trimmed)
      if account.signInStep == .idle { self?.finishSignIn() }
    }
  }

  private func skipName() {
    guard let account else { return }
    account.skipName()
    finishSignIn()
  }

  /// Six digits; the sixth signs in by itself (`codeField`'s `onChange`).
  private func codeEdited() {
    let digits = String(code.value.filter(\.isNumber).prefix(6))
    if digits != code.value { code.value = digits }
    updateEnabled()
    if digits.count == 6 { submitCode() }
  }

  private func submitCode() {
    guard let account, codeComplete, !account.isSubmittingCode else { return }
    let typed = code.value
    Task { [weak self] in
      await account.submitCode(typed)
      if account.codeError != nil {
        self?.code.value = ""
        self?.updateEnabled()
      }
      self?.finishIfSignedIn(account)
    }
  }

  /// Signed in: done, unless a new account is asked for its name first.
  private func finishIfSignedIn(_ account: DewAccount) {
    if account.isSignedIn, account.signInStep != .askForName, account.signInStep != .working { finishSignIn() }
  }

  private func signInWithApple() {
    guard let backend, let account else { return }
    providers.apple(config: backend.config, over: NSApp.keyWindow, embedded: false) { [weak self] result in
      switch result {
      case .success(let identity):
        Task {
          guard let nonce = identity.nonce else { return }
          await account.signInWithApple(idToken: identity.idToken, nonce: nonce, name: identity.name)
          self?.finishIfSignedIn(account)
        }
      case .failure(let error):
        account.reportSignInFailure(error)
      }
    }
  }

  private func signInWithGoogle() {
    guard let backend, let account else { return }
    Task { [weak self] in
      guard let self else { return }
      do {
        // Through Dew's server (it holds Dew's own Google web client and its secret, SignInModalView's).
        let grant = try await self.providers.google(config: backend.config, over: NSApp.keyWindow)
        await account.signInWithGoogle(grant)
        self.finishIfSignedIn(account)
      } catch {
        account.reportSignInFailure(error)
      }
    }
  }

  /// Signed in: a toast says so, unless setup follows in the card (on a Mac that hasn't been set up: an account the
  /// server routes through setup, whole or short, or a new one where it doesn't say): its first page says it, and the
  /// toast landed across the card's bottom edge.
  private func finishSignIn() {
    guard let backend else { return }
    if Self.postsSignedInToast(account: backend.account, app: app) {
      backend.toast?("Signed in to Dew", backend.account.profile?.email, "person.crop.circle.badge.checkmark", false)
    }
    if env.modals.modal == .signIn { env.modals.dismiss() }
    close?()  // over Settings: the card ends, Settings stays, and Account shows the signed-in account
  }

  /// Whether a sign-in says so with a toast (`SignInModalView.postsSignedInToast`): not when setup follows in the card
  /// (an account the server routes through setup, whole or short, or a new one where it doesn't say).
  static func postsSignedInToast(account: DewAccount, app: AppState?) -> Bool {
    let routed = account.setupRoute.map { $0 != .serverWithoutFlag } ?? false
    return !(app?.onboarding != nil && (routed || account.isNewAccount))
  }

  private func openMail() {
    guard let mailApp = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "mailto:")!) else { return }
    NSWorkspace.shared.openApplication(at: mailApp, configuration: NSWorkspace.OpenConfiguration())
  }

  // MARK: A dropped link (`handleDrop`)

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

  // Pointer action: sign-in-drop
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let backend, let account else { return false }
    let board = sender.draggingPasteboard
    guard let text = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first?.absoluteString ?? board.string(forType: .string) else {
      return false
    }
    // Taken whatever it is, as today's `onDrop` takes it; only a sign-in link does anything.
    guard let link = DewMagicLink.parse(text: text, apiBase: backend.config.apiBase) else { return true }
    Task { [weak self] in
      guard await account.completeMagicLink(link), account.signInStep != .askForName else { return }
      self?.finishSignIn()
    }
    return true
  }

  // MARK: Layout

  private func contentHeight() -> CGFloat {
    var h: CGFloat = 0
    for (k, r) in rows.enumerated() { h += (k > 0 ? r.spacing : 0) + r.size(columnWidth).height }
    return h
  }

  /// The room under the card's top in its window (`CommandModalLayer`'s `.padding(.top, …)` leaves the window's height
  /// less that to the card), nil for none. A taller card has its wrapping texts on one line, cut with an ellipsis, as
  /// SwiftUI's VStack compresses a `Text` it can't give its height (the welcome card in a 680 pt window: today's
  /// "Sync your workspaces and pages across your Macs, …" on one line; the twin's two lines put every row under
  /// them 14 px lower).
  var maxHeight: CGFloat? { didSet { if maxHeight != oldValue { needsLayout = true } } }

  private func fitTexts() {
    let texts = rows.compactMap { $0.view as? TwinSignInModalText }
    for text in texts { text.compressed = false }
    guard let maxHeight, contentHeight() + 2 * Self.padding > maxHeight else { return }
    for text in texts { text.compressed = true }
  }

  override var fittingSize: NSSize {
    fitTexts()
    return NSSize(width: Self.width, height: ceil(contentHeight() + 2 * Self.padding))
  }

  override func layout() {
    super.layout()
    fitTexts()
    glass.frame = bounds.insetBy(dx: 1, dy: 1)
    outline.frame = bounds
    outline.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 17.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: effectiveAppearance)
    container?.frame = bounds
    var y = Self.padding
    let scale = window?.backingScaleFactor ?? 2
    for (k, r) in rows.enumerated() {
      if k > 0 { y += r.spacing }
      let s = r.size(columnWidth)
      let w = r.full ? columnWidth : min(columnWidth, s.width)
      let x = Self.padding + (r.full ? 0 : ((columnWidth - w) / 2).rounded())
      // Each row on a whole pixel, a half going down, as SwiftUI places a VStack's children (the stack's running total
      // kept exact): the 40 pt symbol's fractional height left every row under it off the grid, and the button and the
      // links drew a pixel lower than today's (check email, wrong code).
      r.view.frame = CGRect(x: x, y: TwinPixel.round(y, scale: scale), width: w, height: s.height)
      y += s.height
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    TwinSignInModal.relayout(self, colors: colors)
  }

  /// SwiftUI's text styles on macOS (title2 17, title3 15, body 13, callout 12, caption 10).
  private enum Fonts {
    static var title2: NSFont { .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .semibold) }
    static var title3: NSFont { .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .semibold) }
    static var body: NSFont { .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize) }
    static var callout: NSFont { .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize) }
    static var caption: NSFont { .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize) }
  }
}

// MARK: - The column's pieces

/// A view of the modal's column that knows its size at a width (at most that width).
@MainActor
protocol TwinSignInModalPiece: NSView {
  func size(for width: CGFloat) -> CGSize
}

/// The step's views, made afresh with it.
@MainActor
private final class TwinSignInModalColumn: NSView {
  override var isFlipped: Bool { true }
}

/// `Text`: one line at its own width (`.line`), centred lines across the column (`.multilineTextAlignment(.center)`), or
/// leading lines at their own width (`.block`).
@MainActor
private final class TwinSignInModalText: NSView, TwinSignInModalPiece {
  enum Mode { case line, centred, block }

  private let label: NSTextField
  private let mode: Mode
  private let text: NSAttributedString

  /// On one line, cut with an ellipsis (`TwinSignInModal.maxHeight`): a wrapping text's only.
  var compressed = false {
    didSet {
      guard compressed != oldValue, mode != .line else { return }
      // The break mode in the string's paragraph style: set on the label, an attributed string drops it.
      let string = NSMutableAttributedString(attributedString: text)
      string.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: string.length)) { value, range, _ in
        let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.lineBreakMode = compressed ? .byTruncatingTail : .byWordWrapping
        // Cut at the text's own spacing, as SwiftUI's `Text` cuts it (no `.allowsTightening`). Left unset, the cell still
        // tightened the line to fit: a line it should cut drew squeezed in whole (macOS 26.6.2).
        style.tighteningFactorForTruncation = 0
        string.addAttribute(.paragraphStyle, value: style, range: range)
      }
      label.maximumNumberOfLines = compressed ? 1 : 0
      label.lineBreakMode = compressed ? .byTruncatingTail : .byWordWrapping
      label.attributedStringValue = string
      needsLayout = true
    }
  }

  init(_ text: NSAttributedString, mode: Mode) {
    self.mode = mode
    self.text = text
    label = mode == .line ? TwinLabel(labelWithString: "") : TwinWrapLabel(wrappingLabelWithString: "")
    super.init(frame: .zero)
    label.isSelectable = false
    label.alignment = mode == .centred ? .center : .left
    if mode == .line {
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
    }
    label.attributedStringValue = text
    addSubview(label)
  }

  convenience init(_ string: String, font: NSFont, color: NSColor, mode: Mode) {
    self.init(TwinSignInModalText.rich([(string, false)], font: font, color: color, centred: mode == .centred), mode: mode)
  }

  /// Runs of text, the bold ones in the bold face (`**…**` in a `LocalizedStringKey`).
  static func rich(_ runs: [(String, Bool)], font: NSFont, color: NSColor, centred: Bool) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = centred ? .center : .left
    paragraph.lineBreakMode = .byWordWrapping
    let out = NSMutableAttributedString()
    for (text, bold) in runs {
      out.append(NSAttributedString(string: text, attributes: [
        .font: bold ? NSFont.systemFont(ofSize: font.pointSize, weight: .bold) : font, .foregroundColor: color, .paragraphStyle: paragraph,
      ]))
    }
    return out
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func size(for width: CGFloat) -> CGSize {
    switch mode {
    case .line:
      let s = label.intrinsicContentSize
      // SwiftUI's `Text` takes the font's whole line, rounded up; the cell rounds it down (title2 semibold: 20.02 pt, 21 in
      // today's, 20 in the cell's, which put every row under the welcome card's title a pixel high).
      let font = (text.length > 0 ? text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil) ?? label.font ?? .systemFont(ofSize: 13)
      return CGSize(width: min(width, s.width - 4), height: max(ceil(s.height), ceil(font.ascender - font.descender + font.leading)))
    case .centred:
      label.preferredMaxLayoutWidth = width
      return CGSize(width: width, height: ceil(label.intrinsicContentSize.height))
    case .block where compressed:
      label.preferredMaxLayoutWidth = width
      return CGSize(width: min(width, ceil(label.attributedStringValue.size().width) + 1), height: ceil(label.intrinsicContentSize.height))
    case .block:
      let w = min(width, ceil(label.attributedStringValue.size().width) + 1)
      label.preferredMaxLayoutWidth = w
      return CGSize(width: w, height: ceil(label.intrinsicContentSize.height))
    }
  }

  override func layout() {
    super.layout()
    if mode != .line { label.preferredMaxLayoutWidth = bounds.width }
    // The cell draws its text 2 pt in; SwiftUI's Text doesn't.
    label.frame = CGRect(x: -2, y: 0, width: bounds.width + 4, height: bounds.height)
    // Cut to one line, the cell lays its text out 4 pt in on each side, not 2: framed 4 pt wider still, so it cuts at the
    // column's width as SwiftUI does (at 372 pt, a frame only 4 pt wider cut one letter sooner).
    if compressed { label.frame = CGRect(x: -4, y: 0, width: bounds.width + 8, height: bounds.height) }
    // Centred lines: framed as SwiftUI frames the `Text` (as wide as its widest line, centred, on the pixel grid), else
    // every line sat half a pixel left of today's whenever that width counts up to an odd number.
    if mode == .centred, !compressed {
      label.frame = TwinPromptCard.centredTextFrame(label.attributedStringValue, column: bounds.width, centre: bounds.width / 2, y: 0,
                                                    height: bounds.height)
    }
  }
}

/// `Label(message, systemImage: "exclamationmark.triangle.fill")` in one colour: the symbol at the font's size, 5 pt
/// before the text, which wraps leading. The sign-in card's error lines too.
@MainActor
final class TwinSignInModalLabel: NSView, TwinSignInModalPiece {
  private static let gap: CGFloat = 5
  private let icon = TwinStillLayer()
  private let text = TwinWrapLabel(wrappingLabelWithString: "")
  private let font: NSFont
  private let color: NSColor

  init(_ message: String, font: NSFont, color: NSColor) {
    self.font = font
    self.color = color
    super.init(frame: .zero)
    wantsLayer = true
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(icon)
    text.isSelectable = false
    text.attributedStringValue = TwinSignInModalText.rich([(message, false)], font: font, color: color, centred: false)
    addSubview(text)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func glyph() -> TwinSymbols.Rendered? {
    TwinSymbols.image("exclamationmark.triangle.fill", pointSize: font.pointSize, color: color, appearance: effectiveAppearance,
                      scale: window?.backingScaleFactor ?? 2)
  }

  private func measure(_ width: CGFloat) -> (glyph: CGSize, text: CGSize) {
    let g = glyph()?.size ?? .zero
    let room = max(0, width - g.width - Self.gap)
    let tw = min(room, ceil(text.attributedStringValue.size().width) + 1)
    text.preferredMaxLayoutWidth = tw
    return (g, CGSize(width: tw, height: ceil(text.intrinsicContentSize.height)))
  }

  func size(for width: CGFloat) -> CGSize {
    let m = measure(width)
    return CGSize(width: m.glyph.width + Self.gap + m.text.width, height: max(m.glyph.height, m.text.height))
  }

  override func layout() {
    super.layout()
    let m = measure(bounds.width)
    if let g = glyph() {
      icon.contents = g.image
      icon.contentsScale = g.scale
    }
    // On one line, both centred; on more, the symbol on the first line.
    let line = ceil(font.ascender - font.descender + font.leading)
    let iconY = m.text.height > line * 1.5 ? max(0, (line - m.glyph.height) / 2) : (bounds.height - m.glyph.height) / 2
    icon.frame = CGRect(x: 0, y: iconY, width: m.glyph.width, height: m.glyph.height)
    text.frame = CGRect(x: m.glyph.width + Self.gap - 2, y: m.text.height > line * 1.5 ? 0 : (bounds.height - m.text.height) / 2,
                        width: m.text.width + 4, height: m.text.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// `LoadingEllipsisText` in a font: the words in grey with one to three dots, a dot more every 0.4 s (its width follows
/// the dots, as today's does).
@MainActor
final class TwinSignInModalLoading: NSView, TwinSignInModalPiece {
  private let label = TwinLabel(labelWithString: "")
  private let text: String
  private var timer: Timer?
  /// How far up a new dot lays the rows out again: to the modal by default; the card's loading line only itself.
  var relayoutsUpTo: (NSView) -> Bool = { $0 is TwinSignInModal }

  init(text: String, font: NSFont) {
    self.text = text
    super.init(frame: .zero)
    label.font = font
    label.textColor = .secondaryLabelColor
    addSubview(label)
    tick()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func size(for width: CGFloat) -> CGSize {
    let s = label.intrinsicContentSize
    return CGSize(width: min(width, s.width - 4), height: ceil(s.height))
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    timer?.invalidate()
    timer = nil
    guard window != nil else { return }
    tick()
    timer = Timer.scheduledTimer(timeInterval: 0.4, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
  }

  @objc private func tick() {
    let count = Int(Date().timeIntervalSinceReferenceDate / 0.4) % 4
    let next = text + String(repeating: ".", count: count)
    guard next != label.stringValue else { return }
    label.stringValue = next
    // The rows around it place it again (up to the modal, not past it).
    var view: NSView? = self
    while let v = view {
      v.needsLayout = true
      if relayoutsUpTo(v) { break }
      view = v.superview
    }
  }

  override func layout() {
    super.layout()
    let s = label.intrinsicContentSize
    label.frame = CGRect(x: -2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }
}

/// A plain button's title (`.buttonStyle(.plain)`, underlined or not), or `.buttonStyle(.basic)`'s (70 %, 90 % hovered,
/// 100 % pressed); 50 % while it can't be pressed.
@MainActor
private final class TwinSignInModalLink: NSView, TwinSignInModalPiece {
  private let label = TwinLabel(labelWithString: "")
  private let action: () -> Void
  private let basic: Bool
  private var hovering = false
  private var pressed = false
  private var tracking: NSTrackingArea?
  var isEnabledLink = true { didSet { updateAlpha(); if isEnabledLink != oldValue { TwinPointer.refresh(self) } } }

  init(title: String, font: NSFont, color: NSColor, underline: Bool = false, basic: Bool = false, action: @escaping () -> Void) {
    self.action = action
    self.basic = basic
    super.init(frame: .zero)
    var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    if underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
    label.attributedStringValue = NSAttributedString(string: title, attributes: attributes)
    addSubview(label)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityLabel(title)
    updateAlpha()
    TwinPointer.button(self) { [weak self] in self?.isEnabledLink ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func tag(_ id: String) {
    setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(self, id)
  }

  func size(for width: CGFloat) -> CGSize {
    let s = label.intrinsicContentSize
    return CGSize(width: min(width, s.width - 4), height: ceil(s.height))
  }

  override func layout() {
    super.layout()
    let s = label.intrinsicContentSize
    label.frame = CGRect(x: -2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }

  private func updateAlpha() {
    guard isEnabledLink else { alphaValue = 0.5; return }
    alphaValue = basic ? (hovering ? (pressed ? 1 : 0.9) : 0.7) : 1
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    tracking = nil
    guard basic else { return }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; updateAlpha() }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; updateAlpha() }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    guard isEnabledLink else { return }
    pressed = true
    updateAlpha()
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard pressed else { return }
    pressed = false
    updateAlpha()
    if isEnabledLink, bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
  }
}

/// `ActionButtonStyle(role)` (`TwinPromptCard.ActionButton`'s look: 13 pt semibold, 15 × 12 pt in, r8, the role's
/// colours, lighter hovered, 98 % pressed) with an optional symbol 8 pt before the title (15 pt medium: the providers'),
/// and `.disabled`: 50 %, no hover, no press.
@MainActor
private final class TwinSignInModalButton: NSView, TwinSignInModalPiece {
  private static let gap: CGFloat = 8
  private let app: AppState
  private let role: ActionButtonRole
  private let symbol: String?
  private let action: () -> Void
  private let label = TwinLabel(labelWithString: "")
  private let glyph = TwinStillLayer()
  private var hovering = false
  private var pressed = false
  /// Hovered (and enabled) and pressed as last laid out: only a change of them eases the fill, as today's
  /// `.animationWrapper(.interactiveSpring(), value: hovered)` and the press's `value: animatableIsPressed`.
  private var shownHovered: Bool?
  private var shownPressed: Bool?
  private var tracking: NSTrackingArea?
  var isEnabledButton = true {
    didSet {
      guard isEnabledButton != oldValue else { return }
      if !isEnabledButton && pressed { setPressed(false) }
      needsLayout = true
      TwinPointer.refresh(self)
    }
  }

  /// The palette its colours come from, as the modal last read it.
  var colors: TwinSettingsChoiceColors

  init(app: AppState, role: ActionButtonRole, title: String, symbol: String? = nil, action: @escaping () -> Void) {
    self.app = app
    self.role = role
    self.symbol = symbol
    self.action = action
    colors = TwinSettingsChoiceColors(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.cornerCurve = .continuous
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.lineBreakMode = .byTruncatingTail
    label.stringValue = title
    addSubview(label)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityLabel(title)
    TwinPointer.button(self) { [weak self] in self?.isEnabledButton ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func tag(_ id: String) {
    setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(self, id)
  }

  private func glyphImage(_ color: NSColor) -> TwinSymbols.Rendered? {
    guard let symbol else { return nil }
    return TwinSymbols.image(symbol, pointSize: 15, weight: .medium, color: color, appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
  }

  func size(for width: CGFloat) -> CGSize {
    let ls = label.intrinsicContentSize
    let g = glyphImage(.labelColor)?.size ?? .zero
    let content = (ls.width - 4) + (g.width > 0 ? g.width + Self.gap : 0)
    return CGSize(width: min(width, content + 30), height: max(ceil(ls.height), ceil(g.height)) + 24)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let c = TwinActionColors.colors(for: role, background: colors.background, accent: colors.accent)
    let hovered = hovering && isEnabledButton
    // `currentColor(pressed:hovered:)`.
    let fill = pressed ? c.hovered.highlighted(.low) : hovered ? c.hovered : c.fill
    // Only when the hover or the press changed: a theme switch, a new accent or any other layout gives the new colour at
    // once (today's eases are tied to those two alone), as does the first layout.
    let hoverChanged = shownHovered.map { $0 != hovered } ?? false
    let pressChanged = shownPressed.map { $0 != pressed } ?? false
    shownHovered = hovered
    shownPressed = pressed
    let fillMotion: Animation? = hoverChanged ? .interactiveSpring()
      : pressChanged ? (pressed ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3)) : nil
    // `StandardButtonStyle.disabledOpacity` as SwiftUI's `.opacity` draws it: on the fill and on the title each (not the
    // button as one group: the cream title then stayed whiter than today's, which shows the orange through it).
    let dim: CGFloat = isEnabledButton ? 1 : 0.5
    TwinLayerMotion.replace(layer!, "backgroundColor", to: fill.opacity(dim).cgColor(in: appearance), animation: AnimationPolicy.app(fillMotion))
    let ink = hovered ? c.hoveredInk : c.ink
    label.textColor = ink.opacity(dim)
    let ls = label.intrinsicContentSize
    let g = glyphImage(ink)
    let glyphWidth = g.map { $0.size.width + Self.gap } ?? 0
    let textWidth = max(0, min(ls.width - 4, bounds.width - 30 - glyphWidth))
    var x = (bounds.width - glyphWidth - textWidth) / 2
    if let g {
      glyph.contents = g.image
      glyph.contentsScale = g.scale
      glyph.frame = CGRect(x: x, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
      x += glyphWidth
    }
    label.frame = CGRect(x: x - 2, y: (bounds.height - ls.height) / 2, width: textWidth + 4, height: ls.height)
    glyph.opacity = Float(dim)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private func setPressed(_ on: Bool) {
    pressed = on
    let scale: CGFloat = on ? 0.98 : 1
    let transform = PeekSpring.transform(scale: CGSize(width: scale, height: scale), of: layer!, size: bounds.size)
    TwinLayerMotion.replace(layer!, "transform", to: NSValue(caTransform3D: transform),
                            animation: AnimationPolicy.app(on ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3)))
    needsLayout = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    guard isEnabledButton else { return }
    setPressed(true)
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard pressed else { return }
    setPressed(false)
    if isEnabledButton, bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
  }
}

/// A symbol at a point size in a colour (`Image(systemName:).font(.system(size:)).foregroundColor(_)`; Dew's own
/// symbols too: the logo).
@MainActor
private final class TwinSignInModalIcon: NSView, TwinSignInModalPiece {
  private let glyph = TwinStillLayer()
  private let symbol: String
  private let pointSize: CGFloat
  private let color: @MainActor () -> NSColor

  init(symbol: String, pointSize: CGFloat, color: @escaping @MainActor () -> NSColor) {
    self.symbol = symbol
    self.pointSize = pointSize
    self.color = color
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func rendered() -> TwinSymbols.Rendered? {
    TwinSymbols.image(symbol, pointSize: pointSize, color: color(), appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
  }

  func size(for width: CGFloat) -> CGSize {
    rendered()?.size ?? CGSize(width: pointSize, height: pointSize)
  }

  override func layout() {
    super.layout()
    guard let g = rendered() else { return }
    glyph.contents = g.image
    glyph.contentsScale = g.scale
    glyph.frame = CGRect(x: (bounds.width - g.size.width) / 2, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// The Dew mark of the picked app icon (`DewMarkImage(size:)`), `size` points square, in the card's Light or Dark; it
/// follows a new pick at once.
@MainActor
private final class TwinSignInModalMark: NSView, TwinSignInModalPiece {
  private let mark = TwinStillLayer()
  private let side: CGFloat
  private var pick: TwinObservation?

  init(size: CGFloat) {
    side = size
    super.init(frame: .zero)
    wantsLayer = true
    mark.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    mark.contentsGravity = .resize
    layer?.addSublayer(mark)
    pick = TwinObservation(value: { TwinDewMark.pick }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func size(for width: CGFloat) -> CGSize { CGSize(width: side, height: side) }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    mark.contents = TwinDewMark.image(points: side, appearance: effectiveAppearance, scale: scale)
    mark.contentsScale = scale
    mark.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// "or" (grey) between two primary 10 % lines, 8 pt apart, across the column.
@MainActor
private final class TwinSignInModalOr: NSView, TwinSignInModalPiece {
  private let label = TwinLabel(labelWithString: "or")
  private let left = TwinStillLayer()
  private let right = TwinStillLayer()

  init(font: NSFont) {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(left)
    layer?.addSublayer(right)
    label.font = font
    label.textColor = .secondaryLabelColor
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func size(for width: CGFloat) -> CGSize { CGSize(width: width, height: ceil(label.intrinsicContentSize.height)) }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let ls = label.intrinsicContentSize
    let textWidth = ls.width - 4
    label.frame = CGRect(x: (bounds.width - textWidth) / 2 - 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
    let lw = max(0, (bounds.width - textWidth - 16) / 2)
    for (k, line) in [left, right].enumerated() {
      line.frame = CGRect(x: k == 0 ? 0 : bounds.width - lw, y: (bounds.height - 1) / 2, width: lw, height: 1)
      line.backgroundColor = NSColor.labelColor.opacity(0.1).cgColor(in: appearance)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// `HStack(spacing:)` of pieces at their own widths, centred on each other.
@MainActor
private final class TwinSignInModalHStack: NSView, TwinSignInModalPiece {
  private let items: [any TwinSignInModalPiece]
  private let spacing: CGFloat

  init(_ items: [any TwinSignInModalPiece], spacing: CGFloat) {
    self.items = items
    self.spacing = spacing
    super.init(frame: .zero)
    for item in items { addSubview(item) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func size(for width: CGFloat) -> CGSize {
    let sizes = items.map { $0.size(for: width) }
    let w = sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, items.count - 1)) * spacing
    return CGSize(width: min(width, w), height: sizes.map(\.height).max() ?? 0)
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 0
    for item in items {
      let s = item.size(for: max(0, bounds.width - x))
      item.frame = CGRect(x: x, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
      x += s.width + spacing
    }
  }
}
