import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import DewCore

/// The `PasskeyModalView` statics that shared code names (`ModalPresenter.present`: how long "Signed in" stays).
enum PasskeyModalView {
  /// How long "Signed in" / "Passkey saved" stays.
  static let doneDuration: Duration = .milliseconds(800)
}

/// `PasskeyModalView`: a site's passkey request with a phone (QR code) or a security key, shown as Dew's card over its
/// page instead of Chromium's dialog (Chromium patch 0029, in docs/engine-cef-patches). The card follows the request's
/// steps (`PasskeyCard`: each step's icon, title, line, content and buttons); Chromium closing the request takes it
/// down, after "Signed in" / "Passkey saved" for a moment when the page got its passkey (`ModalPresenter.present`).
/// Under the text, 8 pt apart: the step's content (the QR code, a spinner, the PIN fields, the accounts or ways), then
/// a PIN error in mild danger. ↑ / ↓ pick a row, Return takes it.
@MainActor
final class PasskeyModal: SizedModal {
  private let app: AppState
  private let request: any PasskeyRequest
  private let onDismiss: () -> Void
  private var state: PasskeyState
  private var succeeded: Bool
  private var localError: String?
  private var selected = 0
  private var host: ModalCardHost!
  private let content: Content
  private var monitor: Any?

  init(app: AppState, request: any PasskeyRequest, onDismiss: @escaping () -> Void) {
    self.app = app
    self.request = request
    self.onDismiss = onDismiss
    state = request.state
    succeeded = request.didSucceed
    content = Content(app: app)
    super.init(frame: .zero)
    content.pick = { [weak self] index in self?.perform(rowAt: index) }
    host = ModalCardHost(app: app, identifier: "modal.passkey", content: content) { [weak self] in
      guard let self else { return ModalCardHost.Spec(buttons: []) }
      let card = self.card
      // A step with nothing under its text (Save, Touch ID canceled) keeps the card's 20 pt from the text to the
      // buttons (design rule K8), without the empty content's own gap on top.
      return ModalCardHost.Spec(title: card.title, icon: .symbol(card.icon), text: card.text, buttons: self.buttons(card),
                                 contentSpacing: card.content == .none && self.error == nil ? 0 : 12)
    }
    addSubview(host)
    syncContent(stepChanged: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var card: PasskeyCard { PasskeyCard.card(for: state, succeeded: succeeded, dew: PasskeyService.recentStatus(for: state.rpID, browser: request.browser)) }
  private var error: String? { localError ?? card.error }

  private var rows: [PasskeyCard.Row] {
    switch card.content {
    case .accounts(let rows), .mechanisms(let rows): return rows
    default: return []
    }
  }

  private func perform(_ action: PasskeyAction) {
    request.perform(action)
    // Cancel ends the request: the card goes now (Chromium's close then finds it gone).
    if action == .cancel { onDismiss() }
  }

  private func perform(rowAt index: Int) {
    guard !state.uiDisabled, rows.indices.contains(index) else { return }
    perform(rows[index].action)
  }

  /// The PIN fields' button: checked here first (a new PIN's length and confirmation), then given to the key.
  private func submitPIN() {
    guard !state.uiDisabled else { return }
    let pin = content.pin.value, confirmation = content.confirmation.value
    if card.content == .newPIN, let problem = PasskeyCard.newPINProblem(pin, confirmation: confirmation, minLength: state.pinMinLength) {
      localError = problem
      syncContent(stepChanged: false)
      return
    }
    guard !pin.isEmpty else { return }
    content.pin.value = ""
    content.confirmation.value = ""
    localError = nil
    request.enterPIN(pin)
    syncContent(stepChanged: false)
  }

  private func buttons(_ card: PasskeyCard) -> [PromptCard.Button] {
    card.buttons.map { button in
      // One filled button at most (design rule K3): a way besides the main one (Other Ways, Use a phone instead) is the
      // quiet cancel style beside Cancel, without Esc, which stays Cancel's (design rule C2: secondary buttons stay
      // neutral).
      let role: ActionButtonRole = button.role == .main ? .mainAction : .cancelAction
      return PromptCard.Button(title: button.title, role: role, keys: button.closes ? ["esc"] : [],
                               testID: "modal.passkey.button.\(button.title)", shortcutEnabled: button.role != .secondary) { [weak self] in
        if let action = button.action { self?.perform(action) } else { self?.submitPIN() }
      }
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard window != nil else { return }
    request.onChange = { [weak self] in self?.refresh() }
    refresh()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      // Not while out of sight: Return would take the picked way unseen.
      guard let self, event.window === self.window, !self.isHiddenOrHasHiddenAncestor, PageCardsLayerView.takesKeys(self) else {
        return event
      }
      return self.moveSelection(event) ? nil : event
    }
    focusPIN()
  }

  private func refresh() {
    let previous = state.step
    state = request.state
    succeeded = request.didSucceed
    let stepChanged = state.step != previous
    if stepChanged {
      content.pin.value = ""
      content.confirmation.value = ""
      localError = nil
      selected = 0
    } else if state.pinError != .none {
      // The engine said why the PIN didn't work: its message, not the card's own.
      localError = nil
    }
    syncContent(stepChanged: stepChanged)
  }

  private func syncContent(stepChanged: Bool) {
    content.show(card.content, error: error, selected: selected, disabled: state.uiDisabled)
    ViewAnchors.tag(self, succeeded ? "modal.passkey.done" : "modal.passkey.step.\(state.step.rawValue)")
    host?.rebuild()
    host?.card?.setAccessibilityValue(succeeded ? "done" : state.step.rawValue)
    sizeChanged()
    if stepChanged { focusPIN() }
  }

  /// A PIN step's first field takes the keys when it comes (`.onAppear { pinFocused = true }`).
  private func focusPIN() {
    guard card.content == .pinEntry || card.content == .newPIN else { return }
    // Only on the card that takes the keys: keys typed in the other pane's page must never become PIN attempts.
    DispatchQueue.main.async { [weak self] in
      guard let self, PageCardsLayerView.takesKeys(self) else { return }
      self.content.pin.focus()
    }
  }

  /// ↑ / ↓ pick an account or a way, Return takes it (plain keys only, not while a text field has the keyboard).
  private func moveSelection(_ event: NSEvent) -> Bool {
    let rows = rows
    guard !rows.isEmpty, !state.uiDisabled, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
          !(event.window?.firstResponder is NSText) else { return false }
    switch event.keyCode {
    case 125: selected = min(selected + 1, rows.count - 1)
    case 126: selected = max(selected - 1, 0)
    case 36, 76:
      perform(rows[min(selected, rows.count - 1)].action)
      return true
    default: return false
    }
    content.show(card.content, error: error, selected: selected, disabled: state.uiDisabled)
    return true
  }

  override var fittingSize: NSSize { host.fittingSize }

  override func layout() {
    super.layout()
    host.frame = bounds
  }

  /// The card's content (`VStack(spacing: 8) { content; error }`): nothing for a step with none and no error (the empty
  /// stack still takes its place, 0 pt).
  final class Content: NSView, WidthMeasured {
    private let app: AppState
    var pick: ((Int) -> Void)?
    let pin: ModalField
    let confirmation: ModalField
    private let qr = QRCode()
    private let keyLine = wrappingLabel("Or insert your security key", size: 12, color: .secondaryLabelColor, lines: 1)
    private let keySymbol = StillLayer()
    private let spinner = NSProgressIndicator()
    private let errorLabel = wrappingLabel("", size: 12, color: .mildDanger, alignment: .center)
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private var rowViews: [Row] = []
    private var shown: PasskeyCard.Content = .none
    private var errorText: String?

    init(app: AppState) {
      self.app = app
      pin = ModalField(app: app, placeholder: "PIN", secure: true)
      confirmation = ModalField(app: app, placeholder: "Confirm PIN", secure: true)
      super.init(frame: .zero)
      AccessibilityFixes.setIdentifier("modal.passkey.pin", on: pin.field)
      AccessibilityFixes.setIdentifier("modal.passkey.pinConfirm", on: confirmation.field)
      // Tab goes between the new PIN and its confirmation.
      pin.field.nextKeyView = confirmation.field
      confirmation.field.nextKeyView = pin.field
      for view in [qr, keyLine, spinner, pin, confirmation, errorLabel, scroll] as [NSView] { addSubview(view) }
      wantsLayer = true
      layer?.addSublayer(keySymbol)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isIndeterminate = true
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = list
      errorLabel.setAccessibilityIdentifier("modal.passkey.error")
      keyLine.setAccessibilityLabel("Or insert your security key")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ content: PasskeyCard.Content, error: String?, selected: Int, disabled: Bool) {
      shown = content
      errorText = error
      errorLabel.stringValue = error ?? ""
      var rows: [PasskeyCard.Row] = []
      var hasQR = false, hasKeyLine = false
      switch content {
      case .qr(let text, let securityKey):
        qr.text = text
        hasQR = true
        hasKeyLine = securityKey
      case .accounts(let r), .mechanisms(let r): rows = r
      default: break
      }
      qr.isHidden = !hasQR
      keyLine.isHidden = !hasKeyLine
      keySymbol.isHidden = !hasKeyLine
      let spins = content == .spinner
      spinner.isHidden = !spins
      if spins { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
      pin.isHidden = !(content == .pinEntry || content == .newPIN)
      pin.field.placeholderString = content == .newPIN ? "New PIN" : "PIN"
      confirmation.isHidden = content != .newPIN
      scroll.isHidden = rows.isEmpty
      while rowViews.count < rows.count {
        let index = rowViews.count
        let row = Row(app: app)
        row.tap = { [weak self] in self?.pick?(index) }
        list.addSubview(row)
        rowViews.append(row)
      }
      while rowViews.count > rows.count { rowViews.removeLast().removeFromSuperview() }
      for (index, row) in rows.enumerated() {
        if case .mechanism = row.action {
          rowViews[index].show(row, id: "modal.passkey.mechanism.\(index)", selected: index == selected, disabled: disabled)
        } else {
          rowViews[index].show(row, id: "modal.passkey.account.\(index)", selected: index == selected, disabled: disabled)
        }
      }
      errorLabel.isHidden = error == nil
      needsLayout = true
    }

    private var width: CGFloat { PromptCard.width - 40 }
    private var rowsHeight: CGFloat { rowViews.isEmpty ? 0 : rowViews.reduce(0) { $0 + $1.height } + CGFloat(rowViews.count - 1) * 4 }
    /// Up to 200 pt, then it scrolls (`.frame(maxHeight: 200)`; four rows or fewer at their own height).
    private var listHeight: CGFloat { min(rowsHeight, 200) }
    private var keyLineHeight: CGFloat { ceil(keyLine.intrinsicContentSize.height) }

    /// The QR code's side, its white margin in, at a width: in a narrow pane's card (`PasskeyQRCode`'s
    /// `modalCardRoom`) it shrinks to the card's inside, still square.
    private func qrSide(_ width: CGFloat) -> CGFloat { max(0, min(QRCode.side, width)) }

    /// The content's own part's height (`content(_:)`) at a width.
    private func partHeight(width: CGFloat) -> CGFloat {
      switch shown {
      case .none: return 0
      case .qr(_, let securityKey): return qrSide(width) + (securityKey ? 12 + keyLineHeight : 0)
      case .spinner: return 16
      case .pinEntry: return pin.height
      case .newPIN: return pin.height + 5 + confirmation.height
      case .accounts, .mechanisms: return listHeight
      }
    }

    private func errorHeight(width: CGFloat) -> CGFloat {
      guard errorText != nil else { return 0 }
      errorLabel.preferredMaxLayoutWidth = width
      return ceil(errorLabel.intrinsicContentSize.height)
    }

    override var fittingSize: NSSize { NSSize(width: width, height: height(width: width)) }

    func height(width: CGFloat) -> CGFloat {
      let parts = [shown == .none ? nil : partHeight(width: width), errorText == nil ? nil : errorHeight(width: width)].compactMap { $0 }
      return parts.reduce(0, +) + CGFloat(max(0, parts.count - 1)) * 8
    }

    override func layout() {
      super.layout()
      let w = bounds.width
      var y: CGFloat = 0
      switch shown {
      case .none: break
      case .qr(_, let securityKey):
        let side = qrSide(w)
        qr.frame = CGRect(x: ((w - side) / 2).rounded(), y: 0, width: side, height: side)
        y = side
        if securityKey {
          // `Label(_, systemImage: "key.horizontal")`: the symbol, 6 pt, the words; centred, callout in secondary.
          let appearance = effectiveAppearance, scale = window?.backingScaleFactor ?? 2
          let image = SymbolImages.image("key.horizontal", pointSize: 12, color: .secondaryLabelColor, appearance: appearance, scale: scale)
          let iw = image?.size.width ?? 0
          let s = keyLine.intrinsicContentSize
          let total = iw + (iw > 0 ? 6 : 0) + s.width
          let x = ((w - total) / 2).rounded()
          let ly = y + 12
          if let image {
            image.apply(to: keySymbol)
            keySymbol.frame = CGRect(x: x, y: ly + (keyLineHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
          }
          keyLine.frame = CGRect(x: x + iw + (iw > 0 ? 6 : 0) - 2, y: ly, width: min(s.width + 4, w), height: keyLineHeight)
          y = ly + keyLineHeight
        }
      case .spinner:
        spinner.frame = CGRect(x: ((w - 16) / 2).rounded(), y: 0, width: 16, height: 16)
        y = 16
      case .pinEntry:
        pin.frame = CGRect(x: 0, y: 0, width: w, height: pin.height)
        y = pin.height
      case .newPIN:
        pin.frame = CGRect(x: 0, y: 0, width: w, height: pin.height)
        confirmation.frame = CGRect(x: 0, y: pin.height + 5, width: w, height: confirmation.height)
        y = pin.height + 5 + confirmation.height
      case .accounts, .mechanisms:
        scroll.frame = CGRect(x: 0, y: 0, width: w, height: listHeight)
        var ry: CGFloat = 0
        for row in rowViews {
          row.frame = CGRect(x: 0, y: ry, width: w, height: row.height)
          ry += row.height + 4
        }
        list.frame = CGRect(x: 0, y: 0, width: w, height: max(0, ry - 4))
        y = listHeight
      }
      if errorText != nil {
        if shown != .none { y += 8 }
        errorLabel.frame = CGRect(x: 0, y: y, width: w, height: errorHeight(width: w))
      }
    }

    final class FlippedView: NSView {
      override var isFlipped: Bool { true }
    }

    /// The caBLE QR code a phone's camera scans (`FIDO:/…`), drawn sharp on white: 168 pt, 10 pt in, r12 with a 7 %
    /// black rim.
    final class QRCode: NSView {
      static let side: CGFloat = 168 + 20
      private let code = StillLayer()
      var text = "" { didSet { if text != oldValue { drawCode() } } }

      override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.white.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.black.withAlphaComponent(0.07).cgColor
        // `.interpolation(.none)`: each module stays a sharp square.
        code.magnificationFilter = .nearest
        layer?.addSublayer(code)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("QR code for your phone")
        setAccessibilityIdentifier("modal.passkey.qr")
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError() }

      private func drawCode() {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { code.contents = nil; return }
        code.contents = CIContext().createCGImage(output, from: output.extent)
      }

      override func layout() {
        super.layout()
        code.frame = bounds.insetBy(dx: 10, dy: 10)
      }
    }

    /// An account or a way: its symbol (16 pt in the accent, 22 wide), 10 pt, its title (medium, middle-truncated) over
    /// its subtitle (caption, secondary), and while picked the Return key (15 pt, the neutral text key); 6 × 8 pt in, r8, the
    /// accent at 14 % while picked, else primary at 4 %.
    final class Row: NSView {
      /// The first click into a window that isn't key (or with Dew behind) presses it.
      override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
      private let app: AppState
      private let icon = StillLayer()
      private let title = wrappingLabel("", size: 13, weight: .medium, lines: 1)
      private let subtitle = wrappingLabel("", size: 10, color: .secondaryLabelColor, lines: 1)
      private var keyLayers: [CALayer] = []
      private var symbol = ""
      private var picked = false
      private var disabled = false
      /// The press: down and springing back (design rule M2), as a list row's.
      private let press = PressBounce.tab
      private var colors = PaletteColors()
      private var paletteObservation: StateObservation?
      var tap: (() -> Void)?

      init(app: AppState) {
        self.app = app
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.addSublayer(icon)
        title.lineBreakMode = .byTruncatingMiddle
        subtitle.lineBreakMode = .byTruncatingMiddle
        addSubview(title)
        addSubview(subtitle)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        Pointer.button(self) { [weak self] in !(self?.disabled ?? true) }
        paletteObservation = PaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
          self?.colors = colors
          self?.needsLayout = true
        }
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError() }

      override var isFlipped: Bool { true }

      /// 6 pt above and below its title and subtitle (1 pt apart), or its 16 pt symbol when taller.
      var height: CGFloat {
        let t = ceil(title.intrinsicContentSize.height)
        let words = subtitle.isHidden ? t : t + 1 + ceil(subtitle.intrinsicContentSize.height)
        return 12 + max(words, 16)
      }

      func show(_ row: PasskeyCard.Row, id: String, selected: Bool, disabled: Bool) {
        symbol = row.icon
        title.stringValue = row.title
        subtitle.stringValue = row.subtitle ?? ""
        subtitle.isHidden = row.subtitle == nil
        picked = selected
        self.disabled = disabled
        setAccessibilityLabel(row.title)
        setAccessibilitySelected(selected)
        setAccessibilityEnabled(!disabled)
        setAccessibilityIdentifier(id)
        ViewAnchors.tag(self, id)
        needsLayout = true
      }

      override func layout() {
        super.layout()
        let appearance = effectiveAppearance, scale = window?.backingScaleFactor ?? 2
        layer?.backgroundColor = (picked ? colors.accent.opacity(0.14) : NSColor.labelColor.opacity(0.04)).cgColor(in: appearance)
        alphaValue = disabled ? 0.5 : 1
        if let image = SymbolImages.image(symbol, pointSize: 16, color: colors.accent, appearance: appearance, scale: scale) {
          image.apply(to: icon)
          icon.frame = CGRect(x: 8 + (22 - image.size.width) / 2, y: (bounds.height - image.size.height) / 2,
                              width: image.size.width, height: image.size.height)
        }
        for layer in keyLayers { layer.removeFromSuperlayer() }
        keyLayers = []
        var right = bounds.width - 8
        // The neutral key hint, never the accent (design rule K16), as the field's suggestions draw theirs.
        if picked, let cap = Keycap.image("return", highlighted: true, size: 15, style: .text, colors: colors, appearance: appearance,
                                          scale: scale),
           let parent = layer {
          right -= cap.layout.width
          Keycap.place([cap], in: &keyLayers, parent: parent, x: right, midY: bounds.height / 2, scale: scale)
          right -= 4
        }
        let x: CGFloat = 8 + 22 + 10
        let room = max(0, right - x)
        let t = title.intrinsicContentSize
        let s = subtitle.isHidden ? .zero : subtitle.intrinsicContentSize
        let h = t.height + (subtitle.isHidden ? 0 : 1 + s.height)
        let top = ((bounds.height - h) / 2).rounded()
        title.frame = CGRect(x: x - 2, y: top, width: min(t.width, room + 4), height: t.height)
        subtitle.frame = CGRect(x: x - 2, y: top + t.height + 1, width: min(s.width, room + 4), height: s.height)
      }

      // Pointer action: none — a button
      override func mouseDown(with event: NSEvent) { if !disabled { press.down(self) } }
      // Pointer action: none — a button
      override func mouseDragged(with event: NSEvent) { if !disabled { press.dragged(event, in: self) } }
      // Pointer action: none — a button
      override func mouseUp(with event: NSEvent) {
        press.up(self)
        if !disabled, bounds.contains(convert(event.locationInWindow, from: nil)) { tap?() }
      }
      override func accessibilityPerformPress() -> Bool {
        guard !disabled else { return false }
        tap?()
        return true
      }
    }
  }
}
