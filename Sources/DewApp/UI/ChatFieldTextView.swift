import AppKit
import DewCore

/// The chat's field's text view (`DewAgentChatTextView.FieldTextView`), in Ask Dew's box (`ChatFieldBox`) and the
/// composers: Enter asks, Shift+Enter (or ⌥ Enter) adds a line, Esc
/// gives up the keyboard; Enter while an input method composes confirms it. A click elsewhere in its window gives up
/// the keyboard too, as Esc does (`clickRegion`).
@MainActor
class DewAgentFieldTextView: NSTextView, NSTextViewDelegate {
  static var font: NSFont { DewType.font(NSFont.systemFontSize) }
  /// One line's height in the field (`DewAgentChatTextView.lineHeight`), at the person's Text size.
  static var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }
  /// The words' size at Default (13; a composer's 14): drawn at the person's Text size, and again at each change, in
  /// place (what's written, the selection, undo and the typing state stay).
  var baseSize: CGFloat = NSFont.systemFontSize {
    didSet { if baseSize != oldValue { applyTextSize() } }
  }

  /// The words and what's typed next at `baseSize` at the person's Text size.
  private func applyTextSize() {
    let font = DewType.font(baseSize)
    // An input method composing keeps its marked text; what's typed next takes the size, and the rest once it's done
    // (`unmarkText`, `didChangeText`).
    if hasMarkedText() { sizePending = true } else { self.font = font }
    typingAttributes[.font] = font
    agentTextSizeRelayout()
    onTextSize?()
  }

  /// A Text size change came while an input method was composing: the words take it once the composing ends.
  private var sizePending = false

  private func applyPendingSize() {
    guard sizePending, !hasMarkedText() else { return }
    sizePending = false
    font = DewType.font(baseSize)
    agentTextSizeRelayout()
    onTextSize?()
  }

  override func unmarkText() {
    super.unmarkText()
    applyPendingSize()
  }

  override func didChangeText() {
    super.didChangeText()
    applyPendingSize()
  }

  /// Its words took a new Text size (the owner measures the field again).
  var onTextSize: (() -> Void)?
  static let lineSpacing: CGFloat = 3

  var onSubmit: (() -> Void)?
  var onFocus: ((Bool) -> Void)?
  var onEdit: ((Bool) -> Void)?
  /// ↑ with nothing written: true when the owner took it (the chat's Edit on its last question).
  var onUpWhenEmpty: (() -> Bool)?
  /// Esc: true when the owner handled it (Edit's cancel); else the field gives up the keyboard.
  var onEscape: (() -> Bool)?
  /// A paste or a drop that may hold pictures: true when the owner took it as pictures (`DewAgentInputBox.takePictures`);
  /// else it goes on as text.
  var onPictures: ((NSPasteboard) -> Bool)?
  /// Whether the owner takes pictures now (a drag over the words shows it would).
  var takesPictures: (() -> Bool)?

  func configure() {
    delegate = self
    drawsBackground = false
    isRichText = false
    importsGraphics = false
    allowsUndo = true
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    font = DewType.font(baseSize)
    textColor = .labelColor
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = Self.lineSpacing
    defaultParagraphStyle = paragraph
    typingAttributes = [.font: DewType.font(baseSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    DewType.observe(self) { [weak self] in self?.applyTextSize() }
    textContainerInset = .zero
    textContainer?.lineFragmentPadding = 0
    textContainer?.widthTracksTextView = true
    isHorizontallyResizable = false
    isVerticallyResizable = true
    autoresizingMask = [.width]
    maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    setAccessibilityIdentifier("dewAgent.chat.input")
    // Pointer action: dew-agent-attach-drop
    registerForDraggedTypes(acceptableDragTypes)
  }

  /// A plain-text field's drag types, and pictures (`ChatFieldExtras.pictureDragTypes`): a picture dropped on the words is
  /// taken as one, not as its file's path.
  override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
    Array(Set(super.acceptableDragTypes + (AppExtras.chatField?.pictureDragTypes ?? [])))
  }

  override func updateDragTypeRegistration() {
    super.updateDragTypeRegistration()
    // Pointer action: dew-agent-attach-drop
    registerForDraggedTypes(acceptableDragTypes)
  }

  /// A drag's answer, worked out as it comes in and kept for its moves: the drag it was for, and whether it holds
  /// pictures (`ChatFieldExtras.holdsPictures`).
  private var dropLook: (sequence: Int, pictures: Bool)?

  private func dropsPictures(_ sender: NSDraggingInfo, entering: Bool = false) -> Bool {
    guard takesPictures?() == true else { return false }
    if entering || dropLook?.sequence != sender.draggingSequenceNumber {
      dropLook = (sender.draggingSequenceNumber, AppExtras.chatField?.holdsPictures(sender.draggingPasteboard) == true)
    }
    return dropLook?.pictures == true
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    dropsPictures(sender, entering: true) ? .copy : super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    dropsPictures(sender) ? .copy : super.draggingUpdated(sender)
  }

  // Pointer action: dew-agent-attach-drop
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    if dropsPictures(sender), onPictures?(sender.draggingPasteboard) == true { return true }
    return super.performDragOperation(sender)
  }

  /// ⌘V with pictures on the pasteboard: they're taken as pictures (`onPictures`); words paste as words.
  override func paste(_ sender: Any?) {
    if onPictures?(NSPasteboard.general) == true { return }
    super.paste(sender)
  }

  func textDidChange(_ notification: Notification) { onEdit?(AgentInput.isActive) }

  override func keyDown(with event: NSEvent) {
    let isReturn = event.keyCode == 36 || event.keyCode == 76
    let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
    if isReturn, flags.isEmpty, !hasMarkedText() {
      onSubmit?()
      return
    }
    if isReturn, flags == .shift || flags == .option {
      insertNewlineIgnoringFieldEditor(nil)
      return
    }
    if event.keyCode == 126, flags.isEmpty, string.isEmpty, !hasMarkedText(), onUpWhenEmpty?() == true { return }
    super.keyDown(with: event)
  }

  override func insertNewline(_ sender: Any?) {
    if hasMarkedText() { return super.insertNewline(sender) }
    onSubmit?()
  }

  override func cancelOperation(_ sender: Any?) {
    if hasMarkedText() { return super.cancelOperation(sender) }
    if onEscape?() == true { return }
    window?.makeFirstResponder(nil)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    // Leaving its window with the keyboard (the panel closed by `rightPanel.showing`, not `closePanel`):
    // AppKit gives the keyboard to the window without a `resignFirstResponder`, so the field says it let go itself, or
    // `DewAgentFieldFocus.focused` stays true with nothing focused. The input box usually gives it up first (its own
    // `viewWillMove`); this covers the field leaving on its own.
    if newWindow == nil, window?.firstResponder === self { onFocus?(false) }
    if newWindow == nil {
      letGoForClick = false
      stopWatchingClicks()
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became {
      letGoForClick = false
      watchClicksAway()
      onFocus?(true)
    }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned {
      // Given up for a click: watching on until the next mouse-down, which ends `letGoForClick`.
      if !letGoForClick { stopWatchingClicks() }
      onFocus?(false)
    }
    return resigned
  }

  /// Where a click keeps the keyboard in the field (the box around it, its chip and Send too: `DewAgentInputBox`); a click
  /// anywhere else in its window gives it up. Nil: no click-away.
  weak var clickRegion: NSView?
  /// True when the field gave up the keyboard for a mouse-down, false at the next mouse-down (or once it has the
  /// keyboard again, or leaves the window): that click's own action can still see it as focused
  /// (`DewAgentFieldFocus.letGoForClick`).
  var onLetGoForClick: ((Bool) -> Void)?
  private var clickAwayMonitor: Any?
  /// Gave up the keyboard for the mouse-down being handled, until the next mouse-down (`onLetGoForClick`).
  private var letGoForClick = false {
    didSet { if letGoForClick != oldValue { onLetGoForClick?(letGoForClick) } }
  }

  /// While the field has the keyboard, a mouse-down in its window outside `clickRegion` (the page, the sidebar, the
  /// panel around it, the window's empty background) gives it up first, as Esc does; the click itself goes on as usual,
  /// so a page or a field it lands on takes the keyboard next, and what's written stays (`DewAgentChatTextView
  /// .FieldTextView.watchClicksAway`). Clicks in other windows leave it, and so do another agent's
  /// (`dew ui click`, `WindowInput.isAgents`). The click's own action still sees the field as focused (`letGoForClick`):
  /// the top bar's Dew Agent button closes the panel as before (`DewAgentFieldFocus.focusedForCommand`). Lives only
  /// while the field has the keyboard (or until the next mouse-down after a click gave it up); per event it compares a
  /// responder and a window and converts one point: no layout, nothing observed.
  private func watchClicksAway() {
    guard clickAwayMonitor == nil, clickRegion != nil else { return }
    // Pointer action: none — a click outside Dew Agent's field ends typing there
    clickAwayMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated {
        guard let self, let window = self.window else { self?.stopWatchingClicks(); return }
        guard window.firstResponder === self else {
          // A new click after the one the field gave the keyboard up for.
          self.letGoForClick = false
          self.stopWatchingClicks()
          return
        }
        guard e.window === window, !WindowInput.isAgents(e) else { return }
        let area: NSView = self.clickRegion.flatMap { $0.window === window ? $0 : nil } ?? self.enclosingScrollView ?? self
        guard !area.bounds.contains(area.convert(e.locationInWindow, from: nil)) else { return }
        self.letGoForClick = true
        if !window.makeFirstResponder(nil) { self.letGoForClick = false }
      }
      return event
    }
  }

  private func stopWatchingClicks() {
    if let monitor = clickAwayMonitor { NSEvent.removeMonitor(monitor) }
    clickAwayMonitor = nil
  }
}
