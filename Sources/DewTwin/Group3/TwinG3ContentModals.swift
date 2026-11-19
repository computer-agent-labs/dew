import AppKit
import DewCore

/// The page's questions group 3 builds (Content/Modals/PromptModalViews.swift's `PromptModalView` cases), each on the
/// card today's `ContentModalCard` draws (`TwinPromptCard`): sign-in pages (a site's password, another app, a
/// certificate), a device chooser, a file question, a passkey, and the agents' questions. nil for the others (`TwinPrompts`'s).
@MainActor
enum Group3Prompts {
  static func view(for modal: ModalPresenter.Modal, presenter: ModalPresenter, app: AppState) -> NSView? {
    let dismiss: () -> Void = { [weak presenter] in presenter?.remove(id: modal.id) }
    let delegate = { NSApp.delegate as? AppDelegate }
    switch modal {
    case .httpAuth(let request):
      return TwinHTTPAuthModal(app: app, request: request, onDismiss: dismiss)
    case .externalProtocol(let request):
      return TwinExternalProtocolModal(app: app, request: request, onDismiss: dismiss)
    case .certificate(let request):
      let respond = { (proceed: Bool) in
        request.respond(proceed: proceed)
        dismiss()
      }
      return TwinPromptCard(app: app, title: "This connection is not private", icon: "✋",
                            text: ErrorPageContent.certificateDescription(host: request.url?.host()),
                            buttons: [TwinPromptCard.Button(title: "Go back", role: .cancelAction) { respond(false) },
                                      TwinPromptCard.Button(title: "Continue anyway", role: .mildDanger) { respond(true) }],
                            identifier: "modal.certificate")
    case .deviceChooser(let request):
      return TwinDeviceChooserModal(app: app, request: request, onDismiss: dismiss)
    case .fileAccess(let question):
      return TwinFileAccessModal.card(app: app, question: question, onDismiss: dismiss)
    case .passkey(let request):
      return TwinPasskeyModal(app: app, request: request, onDismiss: dismiss)
    case .agentPermission(let question):
      return TwinAgentPermissionModal(app: app, question: question) { answer, everySite in
        delegate()?.agentPermissions?.answer(question, answer, everySite: everySite)
      }
    case .agentSwitch(let question):
      // `AgentSwitchModalView`: no button answers Return (it comes up on its own, maybe while typing); Esc is Not now.
      return TwinPromptCard(app: app, title: AgentSwitchQuestion.title(question.agent), icon: "terminal",
                            text: TwinAgentText.switchText,
                            buttons: [TwinPromptCard.Button(title: "Allow", role: .mainAction, shortcutEnabled: false) {
                                        delegate()?.agentPermissions?.answer(question, allow: true)
                                      },
                                      TwinPromptCard.Button(title: "Not now", role: .cancelAction) {
                                        delegate()?.agentPermissions?.answer(question, allow: false)
                                      }],
                            identifier: "modal.agentSwitch")
    case .agentFiles(let question):
      // `AgentFileModalView`.
      return TwinPromptCard(app: app, title: question.title, icon: "doc.fill", text: TwinAgentText.filesText(question),
                            buttons: [TwinPromptCard.Button(title: "Allow", role: .mainAction, shortcutEnabled: false) {
                                        delegate()?.agentPermissions?.answer(question, allow: true)
                                      },
                                      TwinPromptCard.Button(title: "Don't allow", role: .cancelAction) {
                                        delegate()?.agentPermissions?.answer(question, allow: false)
                                      }],
                            identifier: "modal.agentFiles")
    default:
      return nil
    }
  }
}

/// The agents' questions' copy (AgentSwitchModalView.swift's, AgentFileModalView.swift's and AgentPermissionModalView.swift's
/// static members, which `dew` and the specs read too).
@MainActor
enum TwinAgentText {
  static let switchText = "This turns on AI agents in Dew. Each site still asks first."

  /// The most files named; the rest are counted.
  static let filesShown = 4

  /// "report.pdf in ~/Documents" a line, then "and 3 more", then what Allow covers.
  static func filesText(_ question: AgentFileQuestion) -> String {
    var lines = question.files.prefix(filesShown).map { path -> String in
      let name = (path as NSString).lastPathComponent
      let folder = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
      return folder.isEmpty ? name : "\(name) in \(folder)"
    }
    if question.files.count > filesShown { lines.append("and \(question.files.count - filesShown) more") }
    return lines.joined(separator: "\n") + "\n\nAllow covers this time only."
  }

  static func title(_ question: AgentQuestion, everySite: Bool = false) -> String {
    "\(question.agent.name) wants to \(everySite && question.allowsEverySite ? "control every site" : question.wants)"
  }

  /// What "this session" is for this caller (`AgentIdentity.SessionKind`).
  static func sessionText(_ agent: AgentIdentity) -> String {
    // What `signerText` says first: until it's reopened it can only be allowed once.
    if agent.isUpdatedApp { return "Until then Dew can only allow it once." }
    if agent.sessionIsShortcutRun && agent.sessionKind != .none { return "A session lasts for this run of the shortcut." }
    switch (agent.sessionKind, agent.kind) {
    case (.own, _): return "A session lasts until \(agent.name) quits."
    case (.started, .app): return "A session lasts until that \(agent.name) window or tab closes."
    case (.started, _): return "A session lasts until the \(agent.name) tab or connection that asked closes."
    case (.none, _): return "Dew can't tell this program apart from others, so it can only allow it once."
    }
  }

  /// For an app that isn't signed, or only ad hoc, whose name is only what its Info.plist says: that it isn't signed.
  /// For an updated app: why it's allowed only once, and where it is. Nil for a developer's app, macOS's own and agents.
  static func signerText(_ agent: AgentIdentity) -> String? {
    if agent.isUpdatedApp, let place = agent.place {
      return "\(agent.name) was updated since it opened, so Dew can't check who made it: \(place). Reopen it to allow it for longer."
    }
    return agent.isUnsignedApp ? "Not signed." : nil
  }

  /// The card's text: what `signerText` says first, on a line of its own, then what the answer allows.
  static func text(_ question: AgentQuestion, everySite: Bool = false) -> String {
    let allows = allowsText(question, everySite: everySite)
    guard let signer = signerText(question.agent) else { return allows }
    // The card's text is markdown (`TwinPromptCard.markdown`): a path's `_` or `*` is shown as typed.
    let plain = signer.reduce(into: "") { text, character in
      if "\\`*_[]<>#~".contains(character) { text.append("\\") }
      text.append(character)
    }
    return plain + "\n\n" + allows
  }

  static func allowsText(_ question: AgentQuestion, everySite: Bool) -> String {
    if question.kind == .workspace {
      return "It could open **any site** in this workspace, signed in as you, and read and change those pages. "
        + "Your other workspaces stay out of its reach. " + sessionText(question.agent)
    }
    if question.kind == .tools {
      let unknown = question.site == AgentSite.unloadedPage
      return "\(unknown ? "The page" : question.site) describes its tools and runs them itself, as you. "
        + (unknown ? "Dew can't tell which site it's from, so it can only allow it once." : sessionText(question.agent))
    }
    if question.site == AgentSite.unloadedPage {
      return "It could read the page and click, type and run scripts in it, as you. Dew can't tell which site it's from, so it can only allow it once."
    }
    if everySite && question.allowsEverySite {
      return "It could read and control **every site** you're signed in to, your mail and bank included: click, type and run scripts in them, as you. "
        + sessionText(question.agent)
    }
    return "It could read your \(question.site) pages and click, type and run scripts in them, as you. " + sessionText(question.agent)
  }

  /// "Only github.com" for the site itself.
  static func onlyLabel(_ site: String) -> String { site == "files" ? "Only files" : "Only \(site)" }
}

// MARK: - Sign-in pages

/// `HTTPAuthModalView`: "Sign in", the site, username and password fields (spacious, 5 pt apart), Log In / Cancel. The
/// username field takes the keys when it comes.
@MainActor
final class TwinHTTPAuthModal: TwinG3Modal {
  private let card: TwinPromptCard
  private let username: TwinG3Field
  private let password: TwinG3Field

  init(app: AppState, request: any HTTPAuthRequest, onDismiss: @escaping () -> Void) {
    username = TwinG3Field(app: app, placeholder: "username")
    password = TwinG3Field(app: app, placeholder: "password", secure: true)
    let fields = TwinG3Stack([username, password], spacing: 5)
    var respond: (Bool) -> Void = { _ in }
    card = TwinPromptCard(app: app, title: "Sign in", icon: "lock.fill", text: SiteName.origin(of: request.origin) ?? request.realm,
                          buttons: [TwinPromptCard.Button(title: "Log In", role: .mainAction) { respond(true) },
                                    TwinPromptCard.Button(title: "Cancel", role: .cancelAction) { respond(false) }],
                          content: fields, identifier: "modal.httpAuth")
    super.init(frame: .zero)
    respond = { [weak self] login in
      guard let self else { return }
      request.respond(username: login ? self.username.value : nil, password: login ? self.password.value : nil)
      onDismiss()
    }
    addSubview(card)
    // Tab goes from the username to the password and back, as today's form.
    username.field.nextKeyView = password.field
    password.field.nextKeyView = username.field
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var fittingSize: NSSize { card.fittingSize }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // `.onAppear { usernameFocused = true }`: the keys go to the card, not the page under it.
    if window != nil { DispatchQueue.main.async { [weak self] in self?.username.focus() } }
  }

  override func layout() {
    super.layout()
    card.frame = bounds
  }
}

/// `ExternalProtocolModalView`: "Open <app>?" with the app the link opens in, and "Always allow opening <app>" (a check
/// box 10 pt down, centred); Go! / Cancel.
@MainActor
final class TwinExternalProtocolModal: TwinG3Modal {
  private let card: TwinPromptCard
  private let toggle: NSButton

  init(app: AppState, request: any ExternalProtocolRequest, onDismiss: @escaping () -> Void) {
    let appName = PromptCopy.appName(at: NSWorkspace.shared.urlForApplication(toOpen: request.url)) ?? "another app"
    let toggle = NSButton(checkboxWithTitle: "Always allow opening \(appName)", target: nil, action: nil)
    toggle.font = .systemFont(ofSize: 13)
    self.toggle = toggle
    let padded = TwinG3Padded(toggle, top: 10)
    let respond = { (open: Bool) in
      request.respond(open: open, remember: toggle.state == .on)
      onDismiss()
    }
    card = TwinPromptCard(app: app, title: "Open \(appName)?", icon: "arrow.up.forward.app.fill",
                          text: "Do you want to allow this page to open “\(appName)”?",
                          buttons: [TwinPromptCard.Button(title: "Go!", role: .mainAction) { respond(true) },
                                    TwinPromptCard.Button(title: "Cancel", role: .cancelAction) { respond(false) }],
                          content: padded, identifier: "modal.externalProtocol")
    super.init(frame: .zero)
    addSubview(card)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var fittingSize: NSSize { card.fittingSize }

  override func layout() {
    super.layout()
    card.frame = bounds
  }
}

/// A view centred at its own size, `top` points down (SwiftUI's `.padding(.top, _)` in a centring stack).
@MainActor
final class TwinG3Padded: NSView {
  private let inner: NSView
  private let top: CGFloat

  init(_ inner: NSView, top: CGFloat) {
    self.inner = inner
    self.top = top
    super.init(frame: .zero)
    addSubview(inner)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override var fittingSize: NSSize {
    let s = inner.fittingSize
    return NSSize(width: s.width, height: top + s.height)
  }

  override func layout() {
    super.layout()
    let s = inner.fittingSize
    inner.frame = CGRect(x: ((bounds.width - s.width) / 2).rounded(), y: top, width: min(s.width, bounds.width), height: s.height)
  }
}

// MARK: - Files

/// `FileAccessModalView`: a site's question about files on the Mac (File System Access).
@MainActor
enum TwinFileAccessModal {
  static func card(app: AppState, question: any FileAccessQuestion, onDismiss: @escaping () -> Void) -> NSView {
    let site = PromptCopy.host(question.origin)
    let name = question.files.first?.name ?? "this file"
    let isFolder = question.files.first?.isDirectory ?? question.isDirectory
    let wantsWrite = question.files.contains { $0.access != .read }
    let respond = { (answer: FileAccessAnswer) in
      question.respond(answer)
      onDismiss()
    }
    let title: String
    let text: String
    let buttons: [TwinPromptCard.Button]
    switch question.kind {
    case .access:
      title = wantsWrite ? "Let \(site) edit \(isFolder ? "files" : "“\(name)”")?" : "Let \(site) view files?"
      if isFolder && wantsWrite { text = "It can make changes to files in “\(name)” until you close its pages." }
      else if isFolder { text = "It can see files in “\(name)” until you close its pages." }
      else { text = "It can save changes to “\(name)” until you close its pages." }
      buttons = [TwinPromptCard.Button(title: wantsWrite ? "Allow edits" : "Allow", role: .mainAction) { respond(.allow) },
                 TwinPromptCard.Button(title: "Don't allow", role: .cancelAction) { respond(.deny) }]
    case .restore:
      title = "Let \(site) open its files again?"
      text = "You allowed it before: \(question.files.map { "“\($0.name)”" }.joined(separator: ", "))."
      buttons = [TwinPromptCard.Button(title: "Allow on every visit", role: .mainAction) { respond(.allowEveryVisit) },
                 TwinPromptCard.Button(title: "Allow this time", role: .secondaryAction) { respond(.allow) },
                 TwinPromptCard.Button(title: "Don't allow", role: .cancelAction) { respond(.deny) }]
    case .restrictedFolder:
      title = "\(site) can't open this \(question.isDirectory ? "folder" : "file")"
      text = "It has system files. Choose another \(question.isDirectory ? "folder" : "file")."
      buttons = [TwinPromptCard.Button(title: "Choose another", role: .mainAction) { respond(.allow) },
                 TwinPromptCard.Button(title: "Cancel", role: .cancelAction) { respond(.deny) }]
    case .dangerousFile:
      title = "Save “\(name)”?"
      text = "This type of file can harm your Mac. \(site) wants to save it."
      buttons = [TwinPromptCard.Button(title: "Cancel", role: .mainAction) { respond(.deny) },
                 TwinPromptCard.Button(title: "Save anyway", role: .mildDanger) { respond(.allow) }]
    }
    let icon: String
    switch question.kind {
    case .dangerousFile, .restrictedFolder: icon = "exclamationmark.triangle.fill"
    default: icon = isFolder ? "folder.fill" : "doc.fill"
    }
    // `ContentModalCard { EmptyView() }`: an empty content adds no room (SwiftUI's stack skips it).
    return TwinPromptCard(app: app, title: title, icon: icon, text: text, buttons: buttons, identifier: "modal.fileAccess")
  }
}

// MARK: - Agents

/// `AgentPermissionModalView`: "Claude Code wants to control github.com" with what an allow covers (only this site, or
/// every site), and its answers. No button answers Return; Esc is Don't allow. Choosing "Every site" changes the title,
/// the text and the answers, at once (no animation, as today).
@MainActor
final class TwinAgentPermissionModal: TwinG3Modal {
  private var host: TwinG3CardHost!
  private var everySite = false

  init(app: AppState, question: AgentQuestion, answer: @escaping (AgentAnswer, Bool) -> Void) {
    super.init(frame: .zero)
    var chooser: TwinAgentScopeChooser?
    if question.allowsEverySite {
      chooser = TwinAgentScopeChooser(app: app, only: TwinAgentText.onlyLabel(question.site)) { [weak self] every in
        guard let self, self.everySite != every else { return }
        self.everySite = every
        self.host.rebuild()
      }
    }
    host = TwinG3CardHost(app: app, identifier: "modal.agentPermission", content: chooser) { [weak self] in
      let everySite = self?.everySite ?? false
      return TwinG3CardHost.Spec(title: TwinAgentText.title(question, everySite: everySite), icon: .symbol("terminal"),
                                 text: TwinAgentText.text(question, everySite: everySite),
                                 buttons: Self.buttons(question, everySite: everySite, answer: answer))
    }
    addSubview(host)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  static func buttons(_ question: AgentQuestion, everySite: Bool, answer: @escaping (AgentAnswer, Bool) -> Void) -> [TwinPromptCard.Button] {
    let deny = TwinPromptCard.Button(title: "Don't allow", role: .cancelAction) { answer(.deny, false) }
    let once = TwinPromptCard.Button(title: "Allow once", role: .secondaryAction) { answer(.once, false) }
    // Nothing lasting to tie an answer to: once, or not.
    guard question.allowsLastingAnswers else {
      return [TwinPromptCard.Button(title: "Allow once", role: .mainAction, shortcutEnabled: false) { answer(.once, false) }, deny]
    }
    // A workspace's endpoint lasts as long as the agent runs: no answer for one command.
    if question.kind == .workspace {
      return [TwinPromptCard.Button(title: "Allow for this session", role: .mainAction, shortcutEnabled: false) { answer(.session, false) },
              TwinPromptCard.Button(title: "Always allow", role: .secondaryAction) { answer(.always, false) }, deny]
    }
    return [TwinPromptCard.Button(title: "Allow for this session", role: .mainAction, shortcutEnabled: false) { answer(.session, everySite) },
            TwinPromptCard.Button(title: "Always allow", role: .secondaryAction) { answer(.always, everySite) }]
      + (everySite ? [] : [once]) + [deny]
  }

  override var fittingSize: NSSize { host.fittingSize }

  override func layout() {
    super.layout()
    host.frame = bounds
  }
}

/// `AgentScopeChooser`: only this site, or every site, side by side 2 pt apart in a 2 pt well (r8, primary at 6 %); the
/// chosen one filled with the accent (r6), its callout title semibold and white; the other's regular in primary.
@MainActor
final class TwinAgentScopeChooser: NSView {
  private let app: AppState
  private let choose: (Bool) -> Void
  private var everySite = false
  private let options: [Option]

  init(app: AppState, only: String, choose: @escaping (Bool) -> Void) {
    self.app = app
    self.choose = choose
    options = [Option(title: only, id: "site"), Option(title: "Every site", id: "everySite")]
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.cornerCurve = .continuous
    for (index, option) in options.enumerated() {
      option.tap = { [weak self] in self?.pick(index == 1) }
      addSubview(option)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Allow on")
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func pick(_ every: Bool) {
    everySite = every
    update()
    choose(every)
  }

  private func update() {
    for (index, option) in options.enumerated() {
      option.selected = (index == 1) == everySite
      option.accent = app.palette.accent
    }
    needsLayout = true
  }

  override var fittingSize: NSSize { NSSize(width: TwinPromptCard.width - 40, height: 24 + 4) }

  override func layout() {
    super.layout()
    layer?.backgroundColor = NSColor.labelColor.opacity(0.06).cgColor(in: effectiveAppearance)
    let w = (bounds.width - 4 - 2) / 2
    for (index, option) in options.enumerated() {
      option.frame = CGRect(x: 2 + CGFloat(index) * (w + 2), y: 2, width: w, height: bounds.height - 4)
      option.needsLayout = true
    }
  }

  final class Option: NSView {
    private let label = NSTextField(labelWithString: "")
    var tap: (() -> Void)?
    var selected = false { didSet { setAccessibilitySelected(selected); needsLayout = true } }
    var accent: NSColor = .controlAccentColor

    init(title: String, id: String) {
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 6
      layer?.cornerCurve = .continuous
      label.stringValue = title
      label.lineBreakMode = .byTruncatingMiddle
      label.maximumNumberOfLines = 1
      addSubview(label)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(title)
      setAccessibilityIdentifier("agentPermission.scope.\(id)")
      E2EViewFramesTwin.tag(self, "agentPermission.scope.\(id)")
      TwinPointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      layer?.backgroundColor = selected ? accent.cgColor(in: appearance) : nil
      label.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
      label.textColor = selected ? .white : .labelColor
      let s = label.intrinsicContentSize
      let w = min(s.width, bounds.width - 12 + 4)
      label.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - s.height) / 2).rounded(), width: w, height: s.height)
    }

    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { tap?() }
    }
    override func accessibilityPerformPress() -> Bool { tap?(); return true }
  }
}

// MARK: - Devices

/// `DeviceChooserModalView`: a site's device chooser (WebUSB, WebHID, Web Serial, Web Bluetooth), following the engine's
/// list as devices come and go. The site by its origin without the scheme; Connect once there is a device to pick (a
/// prompt's Allow always); with nothing to list, the card's text says why (Bluetooth off, scanning, none found). The list:
/// its rows' height up to 180 pt (`.frame(maxHeight: 180)` on the `ScrollView`), scrolling past it, each device a row (a circle, filled when picked, its name, "Connected" / "Paired"); ↑ / ↓ pick.
@MainActor
final class TwinDeviceChooserModal: TwinG3Modal {
  private let app: AppState
  private let request: any DeviceChooserRequest
  private let onDismiss: () -> Void
  private var state: DeviceChooserState
  private var selected: Set<Int> = []
  private var host: TwinG3CardHost!
  private let content: DeviceContent
  private var monitor: Any?

  init(app: AppState, request: any DeviceChooserRequest, onDismiss: @escaping () -> Void) {
    self.app = app
    self.request = request
    self.onDismiss = onDismiss
    state = request.state
    content = DeviceContent(app: app)
    super.init(frame: .zero)
    content.toggle = { [weak self] index in self?.toggle(index) }
    content.rescan = { [weak request] in request?.rescan() }
    host = TwinG3CardHost(app: app, identifier: "modal.deviceChooser", content: content) { [weak self] in
      guard let self else { return TwinG3CardHost.Spec(buttons: []) }
      return TwinG3CardHost.Spec(title: self.title, icon: .symbol("cable.connector"), text: self.message, buttons: self.buttons,
                                 contentSpacing: self.message == nil ? 12 : nil)
    }
    addSubview(host)
    syncContent()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var canConnect: Bool { state.isPrompt || !selected.isEmpty }

  private func connect() {
    guard canConnect else { return }
    request.select(state.isPrompt ? [] : selected.sorted())
    onDismiss()
  }

  private func cancel() {
    request.cancel()
    onDismiss()
  }

  private var buttons: [TwinPromptCard.Button] {
    let cancelButton = TwinPromptCard.Button(title: state.cancelLabel, role: .cancelAction) { [weak self] in self?.cancel() }
    guard state.isPrompt || !state.options.isEmpty else { return [cancelButton] }
    return [TwinPromptCard.Button(title: state.okLabel, role: .mainAction, shortcutEnabled: canConnect) { [weak self] in self?.connect() },
            cancelButton]
  }

  /// Chromium names the site by its origin ("http://127.0.0.1:8080 wants to connect"): without the scheme.
  private var title: String {
    for scheme in ["https://", "http://"] where state.title.hasPrefix(scheme) { return String(state.title.dropFirst(scheme.count)) }
    return state.title
  }

  private var note: String? {
    if state.notAllowed { return "Bluetooth is off for Dew in System Settings › Privacy & Security › Bluetooth." }
    if state.adapterOff { return "Bluetooth is off on this Mac." }
    return nil
  }

  private var message: String? {
    if let note { return note }
    guard state.options.isEmpty else { return nil }
    return state.isScanning ? state.scanningLabel : state.noOptionsText
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard window != nil else { return }
    request.onChange = { [weak self] in self?.refresh() }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.window else { return event }
      return self.moveSelection(event) ? nil : event
    }
  }

  private func refresh() {
    let previous = state.options
    state = request.state
    // A choice stays on its device when the list changes around it, or the device's signal or pairing does.
    selected = Set(selected.compactMap { index in
      guard index < previous.count else { return nil }
      return state.options.firstIndex { $0.name == previous[index].name }
    })
    syncContent()
    host.rebuild()
  }

  private func toggle(_ index: Int) {
    guard !state.isPrompt else { return }
    if state.allowsMultiple {
      if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
    } else {
      selected = [index]
    }
    syncContent()
    host.rebuild()
  }

  /// ↑ / ↓ pick the device above / below (the first or last when none is picked); plain arrows only, and not while a
  /// text field elsewhere in the window has the keyboard.
  private func moveSelection(_ event: NSEvent) -> Bool {
    guard !state.isPrompt, !state.options.isEmpty, event.keyCode == 125 || event.keyCode == 126 else { return false }
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
          !(event.window?.firstResponder is NSText) else { return false }
    let down = event.keyCode == 125
    let current = down ? selected.max() : selected.min()
    let next = current.map { min(max($0 + (down ? 1 : -1), 0), state.options.count - 1) } ?? (down ? 0 : state.options.count - 1)
    selected = [next]
    syncContent()
    host.rebuild()
    return true
  }

  private func syncContent() {
    content.show(state: state, selected: selected, message: message, note: note)
    sizeChanged()
  }

  override var fittingSize: NSSize { host.fittingSize }

  override func layout() {
    super.layout()
    host.frame = bounds
  }

  /// The chooser's content: nothing under a lone message; a small spinner under a scanning one; else the list and, while
  /// scanning, a spinner and its label; then "Look again" (a link) when it can look again.
  final class DeviceContent: NSView {
    private let app: AppState
    var toggle: ((Int) -> Void)?
    var rescan: (() -> Void)?
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private var rows: [Row] = []
    private let spinner = NSProgressIndicator()
    private let scanning = twinG3Label("", font: .systemFont(ofSize: 12), color: .tertiaryLabelColor, lines: 1)
    private let again = NSButton(title: "Look again", target: nil, action: nil)
    private var mode: (list: Bool, spinner: Bool, scanningRow: Bool, again: Bool, empty: Bool) = (false, false, false, false, true)

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = list
      addSubview(scroll)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isIndeterminate = true
      addSubview(spinner)
      addSubview(scanning)
      again.isBordered = false
      again.font = .systemFont(ofSize: 13)
      again.contentTintColor = .linkColor
      again.setAccessibilityIdentifier("modal.deviceChooser.rescan")
      TwinG3Action.attach(again) { [weak self] in self?.rescan?() }
      // `.link` with `dewButtonPointer`: the pointing hand.
      TwinPointer.button(again) { [weak self] in self?.again.isEnabled ?? false }
      addSubview(again)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(state: DeviceChooserState, selected: Set<Int>, message: String?, note: String?) {
      let hasContent = message == nil || state.isScanning || state.canRescan
      mode = (message == nil, message != nil && state.isScanning && note == nil, message == nil && state.isScanning,
              hasContent && state.canRescan && !state.isScanning, !hasContent)
      while rows.count < state.options.count {
        let index = rows.count
        let row = Row(app: app, index: index)
        row.tap = { [weak self] in self?.toggle?(index) }
        list.addSubview(row)
        rows.append(row)
      }
      while rows.count > state.options.count { rows.removeLast().removeFromSuperview() }
      for (index, option) in state.options.enumerated() {
        rows[index].show(option, selected: selected.contains(index), prompt: state.isPrompt)
      }
      scanning.stringValue = state.scanningLabel
      scroll.isHidden = !mode.list
      spinner.isHidden = !(mode.spinner || mode.scanningRow)
      if spinner.isHidden { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
      scanning.isHidden = !mode.scanningRow
      again.isHidden = !mode.again
      needsLayout = true
    }

    /// The rows stacked 2 pt apart.
    private var rowsHeight: CGFloat { rows.isEmpty ? 0 : CGFloat(rows.count) * (Row.height + 2) - 2 }
    /// The list's: its rows' up to 180 pt (`.frame(maxHeight: 180)`), then it scrolls.
    private var listHeight: CGFloat { min(rowsHeight, 180) }

    private var parts: [CGFloat] {
      var heights: [CGFloat] = []
      if mode.list { heights.append(listHeight) }
      if mode.spinner || mode.scanningRow { heights.append(16) }
      if mode.again { heights.append(ceil(again.intrinsicContentSize.height)) }
      return heights
    }

    override var fittingSize: NSSize {
      let heights = parts
      // An empty `VStack` still takes its place (0 pt), as SwiftUI's `if` around the stack doesn't: nothing at all.
      guard !mode.empty else { return NSSize(width: TwinPromptCard.width - 40, height: 0) }
      return NSSize(width: TwinPromptCard.width - 40, height: heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * 8)
    }

    override func layout() {
      super.layout()
      var y: CGFloat = 0
      if mode.list {
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: listHeight)
        var ry: CGFloat = 0
        for row in rows {
          row.frame = CGRect(x: 0, y: ry, width: bounds.width, height: Row.height)
          ry += Row.height + 2
        }
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, ry - 2))
        y = listHeight + 8
      }
      if mode.spinner {
        spinner.frame = CGRect(x: (bounds.width - 16) / 2, y: y, width: 16, height: 16)
        y += 16 + 8
      } else if mode.scanningRow {
        // `HStack(spacing: 6) { ProgressView; Text }`, leading.
        spinner.frame = CGRect(x: 0, y: y, width: 16, height: 16)
        let s = scanning.intrinsicContentSize
        scanning.frame = CGRect(x: 16 + 6 - 2, y: y + (16 - s.height) / 2, width: min(s.width, bounds.width - 22), height: s.height)
        y += 16 + 8
      }
      if mode.again {
        let s = again.intrinsicContentSize
        let x = mode.list ? 0 : ((bounds.width - s.width) / 2).rounded()
        again.frame = CGRect(x: x, y: y, width: s.width, height: s.height)
      }
    }

    final class FlippedView: NSView {
      override var isFlipped: Bool { true }
    }

    /// A device: the circle (filled when picked, hidden for a prompt), 8 pt, its name (middle-truncated), and on the
    /// right "Connected" / "Paired" (caption, tertiary); 4 × 6 pt in; picked: the accent at 12 % behind it (r6).
    final class Row: NSView {
      static let height: CGFloat = 16 + 8
      private let app: AppState
      private let circle = TwinStillLayer()
      private let name = twinG3Label("", lines: 1)
      private let badge = twinG3Label("", font: .systemFont(ofSize: 10), color: .tertiaryLabelColor, lines: 1)
      var tap: (() -> Void)?
      private var picked = false
      private var prompt = false

      init(app: AppState, index: Int) {
        self.app = app
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        name.lineBreakMode = .byTruncatingMiddle
        layer?.addSublayer(circle)
        addSubview(name)
        addSubview(badge)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("modal.deviceChooser.option.\(index)")
        TwinPointer.button(self)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError() }

      override var isFlipped: Bool { true }

      func show(_ option: DeviceChooserState.Option, selected: Bool, prompt: Bool) {
        name.stringValue = option.name
        badge.stringValue = option.isConnected ? "Connected" : option.isPaired ? "Paired" : ""
        picked = selected
        self.prompt = prompt
        setAccessibilityLabel(option.name)
        setAccessibilitySelected(selected)
        needsLayout = true
      }

      override func layout() {
        super.layout()
        let appearance = effectiveAppearance
        let scale = window?.backingScaleFactor ?? 2
        layer?.backgroundColor = picked ? NSColor.controlAccentColor.opacity(0.12).cgColor(in: appearance) : nil
        var x: CGFloat = 6
        if let image = TwinSymbols.image(picked ? "checkmark.circle.fill" : "circle", pointSize: 13,
                                         color: picked ? .controlAccentColor : .secondaryLabelColor, appearance: appearance, scale: scale) {
          circle.contents = image.image
          circle.contentsScale = image.scale
          circle.frame = CGRect(x: x, y: (bounds.height - image.size.height) / 2, width: image.size.width, height: image.size.height)
          circle.opacity = prompt ? 0 : 1
          x += image.size.width + 8
        }
        let b = badge.stringValue.isEmpty ? .zero : badge.intrinsicContentSize
        badge.frame = CGRect(x: bounds.width - 6 - b.width + 2, y: (bounds.height - b.height) / 2, width: b.width, height: b.height)
        let n = name.intrinsicContentSize
        let room = bounds.width - 6 - (b.width > 0 ? b.width + 4 : 0) - x
        name.frame = CGRect(x: x - 2, y: (bounds.height - n.height) / 2, width: max(0, min(n.width, room + 4)), height: n.height)
      }

      // Pointer action: none — a button
      override func mouseDown(with event: NSEvent) {}
      // Pointer action: none — a button
      override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { tap?() }
      }
      override func accessibilityPerformPress() -> Bool { tap?(); return true }
    }
  }
}
