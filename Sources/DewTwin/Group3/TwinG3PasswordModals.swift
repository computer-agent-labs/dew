import AppKit
import DewCore
import UniformTypeIdentifiers

/// The command modals group 3 builds (Modals/CommandModalLayer.swift's `CommandModalContent` cases for passwords, cards,
/// addresses and extensions); nil for the others.
@MainActor
enum PasswordCommandModals {
  static func view(for modal: Modal, system: CommandSystem, app: AppState) -> NSView? {
    let env = system.env
    switch modal {
    case .importView(.passwords):
      guard let passwords = system.passwords else { return nil }
      return TwinImportPasswordsModal(app: app, system: passwords)
    case let .viewCredentials(host, username, action):
      guard let passwords = system.passwords else { return nil }
      return TwinCredentialLists.credentials(env: env, app: app, system: passwords, host: host, username: username, action: action)
    case .viewCardCredentials(let action):
      guard let autofill = system.passwords?.autofill else { return nil }
      return TwinCredentialLists.cards(env: env, app: app, system: autofill, action: action)
    case let .savePassword(host, username, password, editing):
      return TwinSavePasswordModal.card(app: app, system: system.passwords, host: host, username: username, password: password, editing: editing)
    case .saveCardDetails(let tabID):
      return TwinSaveCardModal(app: app, system: system.passwords?.autofill, tabID: tabID)
    case .saveAddress(let tabID):
      return TwinSaveAddressModal(app: app, system: system.passwords?.autofill, tabID: tabID)
    case .addNewCreditCard:
      return TwinAddCardModal(app: app, system: system.passwords?.autofill)
    default:
      return Group3ExtensionModals.view(for: modal, system: system, app: app)
    }
  }
}

// MARK: - Passwords

/// `SavePasswordModalView`: "Save password?" / "Replace password?" with "Save password" / "Not now".
@MainActor
enum TwinSavePasswordModal {
  static func card(app: AppState, system: PasswordsSystem?, host: String, username: String, password: String, editing: Bool) -> NSView {
    let verb = editing ? "Replace" : "Save"
    return TwinPromptCard(app: app, title: "\(verb) password?", iconSpec: .symbol("key.fill"),
                          text: "Would you like to \(editing ? "replace the saved password" : "save this password") for \(host)?",
                          buttons: [
                            TwinPromptCard.Button(title: "\(verb) password", role: .mainAction) { [weak system] in
                              system?.confirmSave(host: host, originalUsername: username, username: username, password: password)
                              system?.env.modals.dismiss()
                            },
                            TwinPromptCard.Button(title: "Not now", role: .cancelAction) { [weak system] in
                              system?.dismissSave(host: host, username: username)
                              system?.env.modals.dismiss()
                            },
                          ], keyRowAlways: false, identifier: "modal.dialog")
  }
}

/// `ViewCredentialsModalView` and `ViewCardsModalView`: "Search credentials" / "Search cards" (`TwinModalSearchList`).
@MainActor
enum TwinCredentialLists {
  /// Every saved login, "host (label)" / username with the site's icon, typed-username matches first; copies the password
  /// (after authentication) or fills the main / side page. Pre-filtered by the page's host when filling.
  static func credentials(env: CommandEnvironment, app: AppState, system: PasswordsSystem, host: String, username: String?,
                          action: CredentialsAction) -> NSView {
    let list = TwinModalSearchList(env: env, app: app, placeholder: "Search credentials", initialText: action == .copy || host.isEmpty ? nil : host,
                                   iconName: "magnifyingglass", celebratingCompletion: true, primary: action != .fillSecondary,
                                   options: credentialOptions(system: system, username: username, action: action))
    // Today's `options` is computed and read again as `controller.revision` moves (a login saved, edited or deleted while
    // it's open): the rows follow, what's typed stays.
    follow(list, revision: { system.controller.revision }) { credentialOptions(system: system, username: username, action: action) }
    return list
  }

  private static func credentialOptions(system: PasswordsSystem, username: String?, action: CredentialsAction) -> [TwinModalOption] {
    let typed = (username ?? "").lowercased()
    return system.controller.allCredentials()
      .sorted { lhs, rhs in
        func key(_ c: SavedCredential) -> (Int, String, String) {
          (!typed.isEmpty && c.username.lowercased().hasPrefix(typed) ? 0 : 1, c.prettyHostWithLabel, c.username)
        }
        return key(lhs) < key(rhs)
      }
      .map { credential in
        TwinModalOption(title: credential.prettyHostWithLabel, subtitle: credential.username,
                        icon: URL(string: "https://\(credential.host)").map { .favicon(page: $0, fallback: "key.fill") } ?? .symbol("key.fill")) {
          switch action {
          case .copy:
            system.copyPassword(credential)
          case .fillPrimary, .fillSecondary:
            let tabID = action == .fillPrimary ? system.context.primaryTabID : system.context.secondaryTabID
            guard let tabID else { return }
            system.fill(credential, tabID: tabID)
          }
        }
      }
  }

  /// The saved cards (brand •••• last four, nickname, expiry); a choice copies the number or fills the main / side page's
  /// card form, after Touch ID; "Add a card…" last.
  static func cards(env: CommandEnvironment, app: AppState, system: AutofillSystem, action: CredentialsAction) -> NSView {
    let list = TwinModalSearchList(env: env, app: app, placeholder: "Search cards", initialText: nil, iconName: "magnifyingglass",
                                   celebratingCompletion: false, primary: action != .fillSecondary, options: cardOptions(system: system, action: action))
    // `let _ = system.controller.revision` in today's body: a card added (Add a card…) or removed while it's open shows.
    follow(list, revision: { system.controller.revision }) { cardOptions(system: system, action: action) }
    return list
  }

  private static func cardOptions(system: AutofillSystem, action: CredentialsAction) -> [TwinModalOption] {
    var options = system.controller.allCards().map { card in
      TwinModalOption(title: card.displayName, subtitle: card.summary.isEmpty ? action.rawValue : "\(card.summary) · \(action.rawValue)",
                      icon: .symbol("creditcard.fill")) {
        switch action {
        case .copy:
          system.copyNumber(card)
        case .fillPrimary, .fillSecondary:
          guard let passwords = system.passwords else { return }
          let tabID = action == .fillPrimary ? passwords.context.primaryTabID : passwords.context.secondaryTabID
          guard let tabID else { return }
          system.fill(card, tabID: tabID)
        }
      }
    }
    options.append(TwinModalOption(title: "Add a card…", subtitle: "Saved on this Mac, filled after Touch ID", icon: .symbol("plus.circle.fill")) {
      Task { @MainActor in system.env?.modals.present(.addNewCreditCard, keyboardShortcut: false) }
    })
    return options
  }

  /// The list's options again whenever `revision` moves, for as long as the list lives (value-compared).
  private static func follow(_ list: TwinModalSearchList, revision: @escaping @MainActor () -> Int,
                             options: @escaping @MainActor () -> [TwinModalOption]) {
    let observation = TwinObservation(value: revision, changed: { [weak list] _ in list?.replaceOptions(options()) })
    objc_setAssociatedObject(list, &observationKey, observation, .OBJC_ASSOCIATION_RETAIN)
  }

  private nonisolated(unsafe) static var observationKey: UInt8 = 0
}

/// `ImportPasswordsView`: "Import your passwords into Dew!" with the export steps for Chrome, Safari (the Passwords app,
/// which also holds SigmaOS's logins) or another file; "Select file" opens a panel, then "Importing N passwords to
/// Dew", then "Passwords imported" and an offer to put the file in the Bin. A file it can't use says so on the button for
/// 2 s.
@MainActor
final class TwinImportPasswordsModal: TwinG3Modal {
  enum Source: String, CaseIterable { case chrome, safari, other }

  private let app: AppState
  private let system: PasswordsSystem
  private var source: Source = .safari
  private var errorMessage: String?
  private var host: TwinG3CardHost!
  private let content: Content
  override var promptCard: TwinPromptCard? { host?.card }

  init(app: AppState, system: PasswordsSystem) {
    self.app = app
    self.system = system
    content = Content(app: app)
    super.init(frame: .zero)
    content.pick = { [weak self] source in
      guard let self else { return }
      self.source = source
      self.content.show(source)
      self.sizeChanged()
    }
    content.show(source)
    host = TwinG3CardHost(app: app, identifier: "modal.dialog", content: content) { [weak self] in
      TwinG3CardHost.Spec(title: "Import your passwords into Dew!", icon: .symbol("key.fill"),
                          buttons: [TwinPromptCard.Button(title: self?.errorMessage ?? "Select file", role: .mainAction) { self?.chooseFile() }],
                          keyRowAlways: false)
    }
    addSubview(host)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  static func instructions(_ source: Source) -> String {
    switch source {
    case .chrome:
      return "Open Chrome and go to **Settings > Autofill and passwords > Google Password Manager > Settings > Export passwords**.\nReturn to Dew and select the file for import."
    case .safari:
      return "Open the **Passwords** app and in the menu bar choose **File > Export All Passwords to File…**\nReturn to Dew and select the file for import."
    case .other:
      return "If you have an **existing .csv** file containing your passwords, you can select it for import."
    }
  }

  static func note(_ source: Source) -> String? {
    switch source {
    case .safari: return "*Passwords saved by Dew are in the Passwords app too.*"
    case .other: return "For all Chromium based browsers (e.g. Brave, Vivaldi, Opera, Arc, Edge), see the Chrome instructions."
    case .chrome: return nil
    }
  }

  static func passwordCount(_ count: Int) -> String { "\(count) password\(count == 1 ? "" : "s")" }

  override var fittingSize: NSSize { host.fittingSize }

  override func layout() {
    super.layout()
    host.frame = bounds
  }

  private func flash(_ text: String) {
    errorMessage = text
    host.rebuild()
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(2))
      guard let self else { return }
      self.errorMessage = nil
      self.host.rebuild()
    }
  }

  private func chooseFile() {
    let panel = NSOpenPanel()
    panel.title = "Choose your passwords .csv file"
    panel.message = "Please choose exported passwords file"
    panel.prompt = "Select file"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    panel.isFloatingPanel = true
    panel.begin { [weak self] response in
      MainActor.assumeIsolated {
        guard response == .OK, let url = panel.url else { return }
        self?.load(url)
      }
    }
  }

  private func load(_ url: URL) {
    guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
      flash("Could not read file. Try again?")
      return
    }
    let parsed: PasswordCSV.Parsed
    do {
      parsed = try PasswordCSV.credentials(fromCSV: text)
    } catch {
      flash("File is invalid. Try again?")
      return
    }
    let rows = parsed.rows
    guard !rows.isEmpty else {
      flash("No passwords found in this file")
      return
    }
    let system = system
    let env = system.env
    env.modals.present(.sensitiveOperation(SensitiveOperation(
      title: nil, message: "Importing \(Self.passwordCount(rows.count)) to Dew", icon: nil,
      buttons: [ModalButton(title: "Continue?", style: .mainAction) {
        system.context.showToast(ToastRequest(title: "Importing credentials…", icon: "seal.fill", importance: .critical))
        Task { @MainActor in
          let result = await system.importLogins(rows)
          guard result.failed == 0 else {
            // Some didn't save: the file may be the only copy of those, so it stays.
            env.modals.present(.sensitiveOperation(SensitiveOperation(
              title: result.saved == 0 ? "Couldn't import passwords" : "Imported \(result.saved) of \(Self.passwordCount(rows.count))",
              message: result.firstFailure ?? "Keychain error",
              icon: .symbol("exclamationmark.triangle.fill"),
              buttons: [ModalButton(title: "OK", style: .mainAction) {}])))
            return
          }
          env.modals.present(.sensitiveOperation(SensitiveOperation(
            title: "Passwords imported",
            message: "Imported \(Self.passwordCount(result.saved)).\n\nWould you like to remove this file [\(url.lastPathComponent)]?",
            icon: .symbol("key.icloud"),
            buttons: [
              ModalButton(title: "Yes, please!", style: .mainAction) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) },
              ModalButton(title: "Keep it for now", style: .cancelAction) {},
            ])))
        }
      }])))
  }

  /// "Instructions for:" (secondary, 2 pt before) and the three sources (35 pt, r7; chosen: the accent at 30 %, hovered:
  /// at 10 %, easing 0.1 s), 3 pt apart and centred, 8 pt down; then the steps and the note (secondary, 7 pt apart).
  final class Content: NSView {
    private let app: AppState
    var pick: ((Source) -> Void)?
    private let lead = twinG3Label("Instructions for:", color: .secondaryLabelColor, lines: 1)
    private var buttons: [SourceButton] = []
    private let steps = twinG3Label("")
    private let note = twinG3Label("")
    /// The theme's accent for the sources' plates (the port rule: their `layout()` reads no palette).
    private var paletteObservation: TwinObservation?

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      addSubview(lead)
      for (source, icon) in [(Source.chrome, ImportBrowser.chrome.iconFallback), (.safari, "key.fill"), (.other, "ellipsis")] {
        let button = SourceButton(app: app, source: source, icon: icon, accent: app.palette.accent)
        button.tap = { [weak self] in self?.pick?(source) }
        addSubview(button)
        buttons.append(button)
      }
      addSubview(steps)
      addSubview(note)
      paletteObservation = TwinObservation(value: { [weak app] in app?.palette.accent }, changed: { [weak self] _ in
        guard let self else { return }
        for button in self.buttons { button.accent = self.app.palette.accent }
      })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ source: Source) {
      for button in buttons { button.chosen = button.source == source }
      steps.attributedStringValue = twinG3Markdown(TwinImportPasswordsModal.instructions(source))
      let text = TwinImportPasswordsModal.note(source)
      note.isHidden = text == nil
      note.attributedStringValue = twinG3Markdown(text ?? "")
      needsLayout = true
    }

    private func heights(_ width: CGFloat) -> (steps: CGFloat, note: CGFloat) {
      steps.preferredMaxLayoutWidth = width
      note.preferredMaxLayoutWidth = width
      return (ceil(steps.intrinsicContentSize.height), note.isHidden ? 0 : ceil(note.intrinsicContentSize.height))
    }

    override var fittingSize: NSSize {
      let width = TwinPromptCard.width - 40
      let h = heights(width)
      return NSSize(width: width, height: 35 + 8 + 3 + h.steps + (h.note > 0 ? 7 + h.note : 0))
    }

    override func layout() {
      super.layout()
      let l = lead.intrinsicContentSize
      let rowWidth = l.width - 4 + 2 + 3 + CGFloat(buttons.count) * 35 + CGFloat(buttons.count - 1) * 3
      var x = ((bounds.width - rowWidth) / 2).rounded()
      lead.frame = CGRect(x: x - 2, y: (35 - l.height) / 2, width: l.width, height: l.height)
      x += l.width - 4 + 2 + 3
      for button in buttons {
        button.frame = CGRect(x: x, y: 0, width: 35, height: 35)
        x += 35 + 3
      }
      let h = heights(bounds.width)
      steps.frame = CGRect(x: -2, y: 35 + 8 + 3, width: bounds.width + 4, height: h.steps)
      note.frame = CGRect(x: -2, y: steps.frame.maxY + 7, width: bounds.width + 4, height: h.note)
    }
  }

  /// A source: its icon (20 pt in a 23 pt box) on its plate; its name in a tooltip and for VoiceOver.
  final class SourceButton: NSView {
    let source: Source
    private let app: AppState
    private let icon: String
    private let glyph = TwinStillLayer()
    var tap: (() -> Void)?
    var chosen = false { didSet { if chosen != oldValue { needsLayout = true } } }
    /// The theme's accent, set by the row (the port rule: `layout()` reads no palette).
    var accent: NSColor { didSet { if accent != oldValue { needsLayout = true } } }
    private var hovered = false
    /// Chosen and hovered as last laid out: only a change of them eases the plate, as today's
    /// `.animationWrapper(.easeInOut(duration: 0.1), value: hovered)` and `value: source` on the row.
    private var shownState: (chosen: Bool, hovered: Bool)?
    private var tooltip: TwinToolTip?
    private var tracking: NSTrackingArea?

    init(app: AppState, source: Source, icon: String, accent: NSColor) {
      self.source = source
      self.app = app
      self.icon = icon
      self.accent = accent
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 7
      layer?.cornerCurve = .continuous
      layer?.addSublayer(glyph)
      let name = source == .safari ? "Safari & Passwords app" : source.rawValue.capitalized
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(name)
      tooltip = TwinToolTip(on: self, app: app, text: { name })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { hovered = true; needsLayout = true }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovered = false; needsLayout = true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { tap?() }
    }
    override func accessibilityPerformPress() -> Bool { tap?(); return true }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let fill = chosen ? accent.opacity(0.3) : hovered ? accent.opacity(0.1) : NSColor.clear
      // Only when the choice or the hover changed: a theme switch, a new accent or any other layout gives the new colour
      // at once, as does the first layout.
      let changed = shownState.map { $0.chosen != chosen || $0.hovered != hovered } ?? false
      shownState = (chosen, hovered)
      TwinLayerMotion.replace(layer!, "backgroundColor", to: fill.cgColor(in: appearance),
                              animation: changed ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil)
      if let drawn = TwinIconGlyph.draw(.symbol(icon), .init(color: nil, fontSize: 20, size: 23, height: 23), cache: nil, offline: true,
                                        appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
        drawn.apply(to: glyph)
        glyph.contentsScale = window?.backingScaleFactor ?? 2
        glyph.frame = drawn.frame.offsetBy(dx: (bounds.width - 23) / 2, dy: (bounds.height - 23) / 2)
      }
    }
  }
}

// MARK: - Cards and addresses

/// A card as Dew shows it without its number (`CardFace`): the card symbol (20 pt, accent), 10 pt, its name (semibold) and
/// "name · Expires MM/YY" (caption, secondary) 2 pt under it; 10 pt in, on the panel colour a step up at 70 % (r8).
@MainActor
final class TwinCardFace: NSView {
  private let app: AppState
  private let symbol = TwinStillLayer()
  private let name = twinG3Label("", lines: 1)
  private let details = twinG3Label("", font: .systemFont(ofSize: 10), color: .secondaryLabelColor, lines: 1)
  /// The theme's colours, read by `paletteObservation` (the port rule: not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?

  init(app: AppState, card: SavedCard, nameOnCard: String) {
    self.app = app
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.cornerCurve = .continuous
    layer?.addSublayer(symbol)
    name.stringValue = card.displayName
    name.font = .systemFont(ofSize: 13, weight: .semibold)
    details.stringValue = [nameOnCard, card.expiry.isEmpty ? "" : "Expires \(card.expiry)"].filter { !$0.isEmpty }.joined(separator: " · ")
    details.isHidden = details.stringValue.isEmpty
    addSubview(name)
    addSubview(details)
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var textHeight: CGFloat {
    ceil(name.intrinsicContentSize.height) + (details.isHidden ? 0 : 2 + ceil(details.intrinsicContentSize.height))
  }

  override var fittingSize: NSSize { NSSize(width: TwinPromptCard.width - 40, height: 20 + max(textHeight, 24)) }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    layer?.backgroundColor = colors.background.highlighted(.low).opacity(0.7).cgColor(in: appearance)
    var x: CGFloat = 10
    if let image = TwinSymbols.image("creditcard.fill", pointSize: 20, color: colors.accent, appearance: appearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      image.apply(to: symbol)
      symbol.frame = CGRect(x: x, y: (bounds.height - image.size.height) / 2, width: image.size.width, height: image.size.height)
      x += image.size.width + 10
    }
    var y = (bounds.height - textHeight) / 2
    let n = name.intrinsicContentSize
    name.frame = CGRect(x: x - 2, y: y, width: min(n.width, bounds.width - x - 10 + 4), height: ceil(n.height))
    y += ceil(n.height) + 2
    let d = details.intrinsicContentSize
    details.frame = CGRect(x: x - 2, y: y, width: min(d.width, bounds.width - x - 10 + 4), height: ceil(d.height))
  }
}

/// `SaveCardModalView`: "Save card?" / "Update card?" with the card as lists show it and an optional nickname; "Save card" /
/// "Not now". It follows the page's pending card (another submit replaces it while it shows; the nickname keeps what was
/// typed); a prompt whose page is gone shows nothing and closes.
@MainActor
final class TwinSaveCardModal: TwinG3Modal {
  private var host: TwinG3CardHost?
  override var promptCard: TwinPromptCard? { host?.card }
  private var watch: TwinObservation?
  private var nickname: TwinG3Field?
  private var face: TwinG3Swap?
  /// `@State nickname`: nil until the person types (the pending card's own shows until then).
  private var typed = false

  init(app: AppState, system: AutofillSystem?, tabID: UUID) {
    super.init(frame: .zero)
    guard let system, let pending = system.controller.pendingCardSaves[tabID] else {
      DispatchQueue.main.async { system?.env?.modals.dismiss() }
      return
    }
    let nickname = TwinG3Field(app: app, placeholder: "Nickname (optional)", inset: CGSize(width: 8, height: 6))
    nickname.value = pending.card.nickname
    nickname.onEdit = { [weak self] in self?.typed = true }
    self.nickname = nickname
    let face = TwinG3Swap(TwinCardFace(app: app, card: pending.card, nameOnCard: pending.secret.nameOnCard))
    self.face = face
    let content = TwinG3Stack([face, nickname], spacing: 8)
    let host = TwinG3CardHost(app: app, identifier: "modal.dialog", content: content) {
      let pending = system.controller.pendingCardSaves[tabID]
      let update = pending?.isUpdate ?? false
      let verb = update ? "Update" : "Save"
      return TwinG3CardHost.Spec(title: "\(verb) card?", icon: .symbol("creditcard.fill"),
                                 text: update ? "Update your saved card with the new details?"
                                   : "Save this card to fill it in at checkout? Dew asks for Touch ID first. The security code is never saved.",
                                 buttons: [
                                   TwinPromptCard.Button(title: "\(verb) card", role: .mainAction) {
                                     // Then "Save address?" when the same checkout brought a new one (`answerCardPrompt`).
                                     system.answerCardPrompt(tabID: tabID, save: true, nickname: nickname.value)
                                   },
                                   TwinPromptCard.Button(title: "Not now", role: .cancelAction) {
                                     system.answerCardPrompt(tabID: tabID, save: false, nickname: nickname.value)
                                   },
                                 ], keyRowAlways: false)
    }
    addSubview(host)
    self.host = host
    watch = TwinObservation(read: { _ = system.controller.pendingCardSaves[tabID] }, changed: { [weak self] _ in
      guard let pending = system.controller.pendingCardSaves[tabID] else {
        // The page went away while it asked: nothing to save.
        system.env?.modals.dismiss()
        return
      }
      self?.show(pending, app: app)
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func show(_ pending: AutofillController.PendingCardSave, app: AppState) {
    face?.replace(with: TwinCardFace(app: app, card: pending.card, nameOnCard: pending.secret.nameOnCard))
    if let nickname, !typed { nickname.value = pending.card.nickname }
    sizeChanged()
  }

  override var fittingSize: NSSize { host?.fittingSize ?? NSSize(width: TwinPromptCard.width, height: 1) }

  override func layout() {
    super.layout()
    host?.frame = bounds
  }
}

/// `SaveAddressModalView`: "Save address?" / "Update address?" with the address the page sent (as on an envelope, callout,
/// secondary, centred, 2 pt apart, two lines each at most), and "Save address" / "Not now". It follows the page's pending
/// address; a prompt whose page is gone shows nothing and closes.
@MainActor
final class TwinSaveAddressModal: TwinG3Modal {
  private var host: TwinG3CardHost?
  override var promptCard: TwinPromptCard? { host?.card }
  private var watch: TwinObservation?
  private var lines: TwinG3Swap?

  init(app: AppState, system: AutofillSystem?, tabID: UUID) {
    super.init(frame: .zero)
    guard let system, let pending = system.controller.pendingSaves[tabID] else {
      DispatchQueue.main.async { system?.env?.modals.dismiss() }
      return
    }
    let lines = TwinG3Swap(Self.linesView(pending.address))
    self.lines = lines
    let host = TwinG3CardHost(app: app, identifier: "modal.dialog", content: lines) {
      let update = system.controller.pendingSaves[tabID]?.isUpdate ?? false
      let verb = update ? "Update" : "Save"
      return TwinG3CardHost.Spec(title: "\(verb) address?", icon: .symbol("house.fill"),
                                 text: update ? "Update your saved address with what you entered?" : "Save this address to fill it in next time?",
                                 buttons: [
                                   TwinPromptCard.Button(title: "\(verb) address", role: .mainAction) {
                                     system.answerAddressPrompt(tabID: tabID, save: true)
                                   },
                                   TwinPromptCard.Button(title: "Not now", role: .cancelAction) {
                                     system.answerAddressPrompt(tabID: tabID, save: false)
                                   },
                                 ], keyRowAlways: false)
    }
    addSubview(host)
    self.host = host
    watch = TwinObservation(read: { _ = system.controller.pendingSaves[tabID] }, changed: { [weak self] _ in
      guard let pending = system.controller.pendingSaves[tabID] else {
        system.env?.modals.dismiss()
        return
      }
      self?.lines?.replace(with: Self.linesView(pending.address))
      self?.sizeChanged()
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private static func linesView(_ address: SavedAddress) -> NSView {
    // Verbatim: an email isn't turned into a link.
    TwinG3Stack(lines(address).map { twinG3Label($0, font: .systemFont(ofSize: 12), color: .secondaryLabelColor, alignment: .center, lines: 2) },
                spacing: 2)
  }

  /// The address as it's written on an envelope (name, company, street lines, "City, Region Postcode", country), then
  /// phone and email.
  static func lines(_ address: SavedAddress) -> [String] {
    let a = address.trimmed
    let place = [[a.city, a.region].filter { !$0.isEmpty }.joined(separator: ", "), a.postcode].filter { !$0.isEmpty }.joined(separator: " ")
    return ([a.fullName, a.company] + a.streetLines + [place, a.country, a.phone, a.email]).filter { !$0.isEmpty }
  }

  override var fittingSize: NSSize { host?.fittingSize ?? NSSize(width: TwinPromptCard.width, height: 1) }

  override func layout() {
    super.layout()
    host?.frame = bounds
  }
}

/// A slot whose one view can be replaced, sized as that view (a part of a card that follows its state).
@MainActor
final class TwinG3Swap: NSView {
  private(set) var inner: NSView

  init(_ inner: NSView) {
    self.inner = inner
    super.init(frame: .zero)
    addSubview(inner)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func replace(with view: NSView) {
    inner.removeFromSuperview()
    inner = view
    addSubview(view)
    needsLayout = true
    superview?.needsLayout = true
  }

  override var fittingSize: NSSize { inner.fittingSize }

  override func layout() {
    super.layout()
    inner.frame = bounds
  }
}

/// `AddCardModalView`: number, name on card, expiry and nickname (6 pt apart, the last two side by side); a problem in
/// red (caption) under them. Saved on this Mac; the security code isn't asked.
@MainActor
final class TwinAddCardModal: TwinG3Modal {
  private let system: AutofillSystem?
  private let number: TwinG3Field
  private let name: TwinG3Field
  private let expiry: TwinG3Field
  private let nickname: TwinG3Field
  private let error = twinG3Label("", font: .systemFont(ofSize: 10), color: .mildDanger)
  private var card: TwinPromptCard!
  override var promptCard: TwinPromptCard? { card }

  init(app: AppState, system: AutofillSystem?) {
    self.system = system
    let inset = CGSize(width: 8, height: 6)
    number = TwinG3Field(app: app, placeholder: "Card number", inset: inset)
    name = TwinG3Field(app: app, placeholder: "Name on card", inset: inset)
    expiry = TwinG3Field(app: app, placeholder: "MM/YY", inset: inset)
    nickname = TwinG3Field(app: app, placeholder: "Nickname (optional)", inset: inset)
    super.init(frame: .zero)
    error.isHidden = true
    let pair = TwinG3Row([expiry, nickname], spacing: 6)
    let content = TwinG3Stack([number, name, pair, error], spacing: 6)
    for field in [number, name, expiry, nickname] { field.onSubmit = { [weak self] in self?.save() } }
    card = TwinPromptCard(app: app, title: "Add a card", iconSpec: .symbol("creditcard.fill"),
                          text: "Dew fills it in at checkout after Touch ID. It stays on this Mac, and the security code is never saved.",
                          buttons: [TwinPromptCard.Button(title: "Save card", role: .mainAction) { [weak self] in self?.save() },
                                    TwinPromptCard.Button(title: "Cancel", role: .cancelAction) { system?.env?.modals.dismiss() }],
                          content: content, keyRowAlways: false, identifier: "modal.dialog")
    addSubview(card)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func fail(_ text: String) {
    error.stringValue = text
    error.isHidden = false
    card.needsLayout = true
    sizeChanged()
  }

  private func save() {
    guard let system else { return }
    let secret = CardSecret(number: number.value, nameOnCard: name.value)
    guard CardNumber.isValid(secret.number) else { fail("Check the card number"); return }
    let parsed = expiry.value.trimmingCharacters(in: .whitespaces).isEmpty ? (month: 0, year: 0) : CardExpiry.parse(expiry.value)
    guard let parsed else { fail("Expiry as MM/YY"); return }
    let card = SavedCard(number: secret.number, nickname: nickname.value, expMonth: parsed.month, expYear: parsed.year)
    if let failure = system.save(card, secret: secret) { fail(failure); return }
    system.passwords?.context.showToast(ToastRequest(title: "Card saved", subtitle: card.displayName, icon: "creditcard.fill", sentiment: .positive))
    system.env?.modals.dismiss()
  }

  override var fittingSize: NSSize { card.fittingSize }

  override func layout() {
    super.layout()
    card.frame = bounds
  }
}

/// Views side by side at equal widths, `spacing` apart, as tall as the tallest (SwiftUI's `HStack` of flexible fields).
@MainActor
final class TwinG3Row: NSView {
  private let items: [NSView]
  private let spacing: CGFloat

  init(_ items: [NSView], spacing: CGFloat) {
    self.items = items
    self.spacing = spacing
    super.init(frame: .zero)
    for item in items { addSubview(item) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var rowHeight: CGFloat {
    items.map { ($0 as? TwinG3Field)?.height ?? $0.fittingSize.height }.max() ?? 0
  }

  override var fittingSize: NSSize { NSSize(width: TwinPromptCard.width - 40, height: rowHeight) }

  override func layout() {
    super.layout()
    let w = (bounds.width - spacing * CGFloat(max(0, items.count - 1))) / CGFloat(max(1, items.count))
    for (index, item) in items.enumerated() {
      item.frame = CGRect(x: CGFloat(index) * (w + spacing), y: 0, width: w, height: bounds.height)
    }
  }
}
