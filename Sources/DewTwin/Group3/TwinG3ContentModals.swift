import AppKit
import DewCore

/// The page's questions group 3 builds (Content/Modals/PromptModalViews.swift's `PromptModalView` cases), each on the
/// card today's `ContentModalCard` draws (`TwinPromptCard`): sign-in pages (a site's password, another app), a device
/// chooser, a file question, a passkey, and the agents' questions. nil for the others (`TwinPrompts`'s).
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
    case .deviceChooser(let request):
      return TwinDeviceChooserModal(app: app, request: request, onDismiss: dismiss)
    case .fileAccess(let question):
      return TwinFileAccessModal.card(app: app, question: question, onDismiss: dismiss)
    case .passkey(let request):
      return TwinPasskeyModal(app: app, request: request, onDismiss: dismiss)
    case .agentPermission(let question):
      // `AgentPermissionModalView` on `AgentDialogCard`: each question starts on this site, this session (`.id(question.id)`:
      // a new card per question).
      return TwinAgentDialogs.permission(app: app, question: question) { answer, everySite in
        delegate()?.agentPermissions?.answer(question, answer, everySite: everySite)
      }
    case .agentSwitch(let question):
      // `AgentSwitchModalView`: no button answers Return (it comes up on its own, maybe while typing); Esc is Not now.
      return TwinAgentDialogs.turnOn(app: app, question: question) { allow in
        delegate()?.agentPermissions?.answer(question, allow: allow)
      }
    case .agentFiles(let question):
      // `AgentFileModalView`.
      return TwinAgentDialogs.files(app: app, question: question) { allow in
        delegate()?.agentPermissions?.answer(question, allow: allow)
      }
    default:
      return nil
    }
  }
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
    card.handsIdentifier = true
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
    // Only a card that takes the keys (`PageCardsLayerView.takesKeys`): a split view's other pane's card leaves the
    // keyboard in the page being typed in; a click into the field still gives it the keyboard.
    if window != nil {
      DispatchQueue.main.async { [weak self] in
        guard let self, PageCardsLayerView.takesKeys(self) else { return }
        self.username.focus()
      }
    }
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
    let toggle = TwinCheckbox(title: "Always allow opening \(appName)")
    toggle.font = .systemFont(ofSize: 13)
    E2EViewFramesTwin.tag(toggle, "modal.externalProtocol.remember")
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
    card.handsIdentifier = true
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

/// `FileAccessModalView`: a site's question about files on the Mac (File System Access). Its words and answers are its
/// own statics (`title`, `text`, `buttons`), which a corner card at the window's top right reads too.
@MainActor
enum TwinFileAccessModal {
  static func card(app: AppState, question: any FileAccessQuestion, onDismiss: @escaping () -> Void) -> NSView {
    let respond = { (answer: FileAccessAnswer) in
      question.respond(answer)
      onDismiss()
    }
    // `ContentModalCard { EmptyView() }`: an empty content adds no room (SwiftUI's stack skips it).
    let card = TwinPromptCard(app: app, title: title(question), icon: icon(question), text: text(question),
                              buttons: buttons(question, respond: respond), identifier: "modal.fileAccess")
    card.handsIdentifier = true
    return card
  }

  static func site(_ question: any FileAccessQuestion) -> String { PromptCopy.host(question.origin) }
  static func name(_ question: any FileAccessQuestion) -> String { question.files.first?.name ?? "this file" }
  static func isFolder(_ question: any FileAccessQuestion) -> Bool { question.files.first?.isDirectory ?? question.isDirectory }
  static func wantsWrite(_ question: any FileAccessQuestion) -> Bool { question.files.contains { $0.access != .read } }

  static func title(_ question: any FileAccessQuestion) -> String {
    let site = site(question), name = name(question)
    switch question.kind {
    case .access: return wantsWrite(question) ? "Let \(site) edit \(isFolder(question) ? "files" : "“\(name)”")?" : "Let \(site) view files?"
    case .restore: return "Let \(site) open its files again?"
    case .restrictedFolder: return "\(site) can't open this \(question.isDirectory ? "folder" : "file")"
    case .dangerousFile: return "Save “\(name)”?"
    }
  }

  static func text(_ question: any FileAccessQuestion) -> String {
    let site = site(question), name = name(question)
    switch question.kind {
    case .access:
      if isFolder(question) && wantsWrite(question) { return "It can make changes to files in “\(name)” until you close its pages." }
      if isFolder(question) { return "It can see files in “\(name)” until you close its pages." }
      return "It can save changes to “\(name)” until you close its pages."
    case .restore: return "You allowed it before: \(question.files.map { "“\($0.name)”" }.joined(separator: ", "))."
    case .restrictedFolder: return "It has system files. Choose another \(question.isDirectory ? "folder" : "file")."
    case .dangerousFile: return "This type of file can harm your Mac. \(site) wants to save it."
    }
  }

  /// Its answers, each calling `respond` with its answer.
  static func buttons(_ question: any FileAccessQuestion, respond: @escaping (FileAccessAnswer) -> Void) -> [TwinPromptCard.Button] {
    switch question.kind {
    case .access:
      return [TwinPromptCard.Button(title: wantsWrite(question) ? "Allow edits" : "Allow", role: .mainAction) { respond(.allow) },
              TwinPromptCard.Button(title: "Don't allow", role: .cancelAction) { respond(.deny) }]
    case .restore:
      return [TwinPromptCard.Button(title: "Allow on every visit", role: .mainAction) { respond(.allowEveryVisit) },
              TwinPromptCard.Button(title: "Allow this time", role: .secondaryAction) { respond(.allow) },
              TwinPromptCard.Button(title: "Don't allow", role: .cancelAction) { respond(.deny) }]
    case .restrictedFolder:
      return [TwinPromptCard.Button(title: "Choose another", role: .mainAction) { respond(.allow) },
              TwinPromptCard.Button(title: "Cancel", role: .cancelAction) { respond(.deny) }]
    case .dangerousFile:
      return [TwinPromptCard.Button(title: "Cancel", role: .mainAction) { respond(.deny) },
              TwinPromptCard.Button(title: "Save anyway", role: .mildDanger) { respond(.allow) }]
    }
  }

  static func icon(_ question: any FileAccessQuestion) -> String {
    switch question.kind {
    case .dangerousFile, .restrictedFolder: return "exclamationmark.triangle.fill"
    default: return isFolder(question) ? "folder.fill" : "doc.fill"
    }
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

  private var title: String { Self.title(state) }
  private var note: String? { Self.note(state) }
  private var message: String? { Self.message(state) }

  /// Chromium names the site by its origin ("http://127.0.0.1:8080 wants to connect"): without the scheme.
  static func title(_ state: DeviceChooserState) -> String {
    for scheme in ["https://", "http://"] where state.title.hasPrefix(scheme) { return String(state.title.dropFirst(scheme.count)) }
    return state.title
  }

  static func note(_ state: DeviceChooserState) -> String? {
    if state.notAllowed { return "Bluetooth is off for Dew in System Settings › Privacy & Security › Bluetooth." }
    if state.adapterOff { return "Bluetooth is off on this Mac." }
    return nil
  }

  /// What it says when it has no list to show (Bluetooth off, nothing found yet).
  static func message(_ state: DeviceChooserState) -> String? {
    if let note = note(state) { return note }
    guard state.options.isEmpty else { return nil }
    return state.isScanning ? state.scanningLabel : state.noOptionsText
  }

  /// A choice stays on its device when the list changes around it, or the device's signal or pairing does (Chromium
  /// names repeated devices apart).
  static func keep(_ selected: Set<Int>, from previous: [DeviceChooserState.Option], in state: DeviceChooserState) -> Set<Int> {
    Set(selected.compactMap { index in
      guard index < previous.count else { return nil }
      return state.options.firstIndex { $0.name == previous[index].name }
    })
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard window != nil else { return }
    request.onChange = { [weak self] in self?.refresh() }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.window, PageCardsLayerView.takesKeys(self) else { return event }
      return self.moveSelection(event) ? nil : event
    }
  }

  private func refresh() {
    let previous = state.options
    state = request.state
    selected = Self.keep(selected, from: previous, in: state)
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
      TwinAccessibility.setIdentifier("modal.deviceChooser.rescan", on: again)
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
      /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
      override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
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
          image.apply(to: circle)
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
