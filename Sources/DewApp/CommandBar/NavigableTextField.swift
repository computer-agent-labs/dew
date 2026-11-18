import AppKit
import DewCore
import SwiftUI

/// Tracks the Lazy Search text field so the keyboard pipeline can recognise its field editor.
@MainActor
enum CommandBarFieldRegistry {
  static weak var field: NavigableNSTextField?
  /// The field of the presentation (`ModalCenter.modalID`) took the keyboard (`KeyboardMonitor` hands it the keys typed
  /// while the bar was opening).
  static var fieldTookKeyboard: ((_ session: UUID?) -> Void)?
  /// The presentation is still the one showing (a field kept for a dismissed or replaced bar never takes the keyboard).
  static var isCurrentSession: (_ session: UUID?) -> Bool = { _ in true }
  /// The text was first edited in the field of the presentation (`KeyboardMonitor`'s opening timings).
  static var fieldDidEdit: ((_ session: UUID?) -> Void)?

  /// Whether `responder` is the field editor currently editing the Lazy Search field.
  static func isCommandBarFieldEditor(_ responder: NSResponder) -> Bool {
    guard let field, let textView = responder as? NSTextView, textView.isFieldEditor else { return false }
    return (textView.delegate as? NSTextField) === field
  }
}

/// `NSTextField` used by every list modal and Lazy Search:
/// ↑/↓/⇥ navigate the options, ⏎ (also ⌥⏎/⌘⏎) chooses, ⎋ cancels, inline domain autocompletion with the remainder selected.
struct NavigableTextField: NSViewRepresentable {
  struct Options {
    var numberOfOptions: Int
    var wrapAround = true
    var highlightedIndex: Binding<Int>
    /// Inline completion only while the highlighted option is a "Go to" row.
    var allowComplete = true
    var autoCompleteSuggestions: [String] = []
    var choose: (Int) -> Void
    /// ↑/↓ in a grid of options (the applet picker): the option above / below `index`, instead of the previous / next.
    var verticalMove: ((_ index: Int, _ down: Bool) -> Int)?
    /// ← / → for the options instead of the caret (the Workspaces sheet's cards, while nothing is typed): true when it
    /// took the key.
    var horizontalMove: ((_ right: Bool) -> Bool)?
  }

  var isCommandBar = false
  /// The command bar's presentation (`ModalCenter.modalID`) the field belongs to.
  var commandBarSession: UUID?
  var placeholder: String
  @Binding var text: String
  var fontSize: CGFloat = 20
  var fontWeight: NSFont.Weight = .regular
  var insertionColor: Color?
  var options: Options
  /// Ghost-completion acceptance (⇥ / →) — replaces the text with the completed text.
  var replaceSearchText: (() -> Void)?
  var onEmptyDelete: (() -> Void)?
  /// Current inline suggestion (typed prefix + completed remainder), reported to the model.
  var onSuggestionChange: ((String?) -> Void)?
  var cancel: () -> Void
  /// ⌘⌫: true when it was used (History removes the highlighted or picked pages); else the field deletes the line.
  var onCommandDelete: (() -> Bool)?
  /// ⌘Z while nothing is typed and the field has nothing of its own to undo (the Workspaces sheet: the app's undo, of
  /// the page just moved there). Otherwise ⌘Z stays the field's own.
  var onUndoWhenEmpty: (() -> Void)?
  /// Tab / ⇧Tab before they move the highlight or accept the grey completion: true when it handled the key (Lazy
  /// Search: Site Search, commands only, scopes, Search ↔ Ask; `LazySearchModel.handleTab`).
  var onTab: ((_ backward: Bool) -> Bool)?
  /// Bumped by the owner when it empties or rewrites the text itself (Lazy Search's `textRevision`): the field then shows
  /// `text`, whatever it holds.
  var textRevision = 0
  var disabled = false
  var selectTextOnSubmit = false
  var autoFocus = true
  /// False while the command bar's kept card is closed (`LazySearchView.isShown`): the field is hidden (no keyboard,
  /// clicks or VoiceOver) and belongs to no presentation. Shown for a new presentation, it starts over as a new field
  /// would: its text, its completion state, and focusing itself.
  var isShown = true

  /// The presentation this field is the command bar's field for, if any.
  private var session: UUID? { isCommandBar && isShown ? commandBarSession : nil }

  func makeNSView(context: Context) -> NavigableNSTextField {
    let field = NavigableNSTextField()
    field.font = .systemFont(ofSize: fontSize, weight: fontWeight)
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.backgroundColor = .clear
    field.focusRingType = .none
    field.allowsEditingTextAttributes = false
    field.usesSingleLineMode = true
    field.lineBreakMode = .byTruncatingHead
    field.cell?.wraps = false
    field.cell?.isScrollable = true
    field.delegate = context.coordinator
    field.stringValue = text
    field.placeholderString = placeholder
    field.autoFocus = autoFocus
    field.commandBarSession = session
    field.isHidden = !isShown
    field.insertionColor = insertionColor.map { NSColor($0) }
    field.undoWhenEmpty = onUndoWhenEmpty
    context.coordinator.field = field
    if isCommandBar, isShown { CommandBarFieldRegistry.field = field }
    return field
  }

  func updateNSView(_ field: NavigableNSTextField, context: Context) {
    let coordinator = context.coordinator
    // The command bar's kept card closed, or opened for another presentation.
    if isCommandBar, field.commandBarSession != session || field.isHidden == isShown {
      field.commandBarSession = session
      if isShown {
        field.isHidden = false
        coordinator.startOver(with: self)
        CommandBarFieldRegistry.field = field
        field.startOver(autoFocus: autoFocus)
      } else {
        field.leave()
        field.isHidden = true
        if CommandBarFieldRegistry.field === field { CommandBarFieldRegistry.field = nil }
      }
    }
    guard !disabled else { return }
    coordinator.parent = self
    // A render queued before textDidChange can still carry the previous binding value. Compare model revisions,
    // not the live editor, so that stale render cannot erase freshly typed text and reinsert it selected.
    let modelChanged = coordinator.lastRenderedText != text
    coordinator.lastRenderedText = text
    if coordinator.lastTextRevision != textRevision {
      coordinator.lastTextRevision = textRevision
      if !coordinator.isComposing, field.stringValue != text {
        field.stringValue = text
        coordinator.lastEditedText = text
        coordinator.currentPrefix = text
        coordinator.currentSuggestion = nil
      }
    }
    field.insertionColor = insertionColor.map { NSColor($0) }
    field.undoWhenEmpty = onUndoWhenEmpty
    field.applyInsertionColor()
    if field.placeholderString != placeholder { field.placeholderString = placeholder }

    let index = options.highlightedIndex.wrappedValue
    if index >= options.numberOfOptions && options.numberOfOptions > 0 {
      DispatchQueue.main.async { options.highlightedIndex.wrappedValue = options.numberOfOptions - 1 }
    }
    coordinator.updateSuggestionsIfNeeded(options.autoCompleteSuggestions, allowComplete: options.allowComplete)

    if modelChanged, !coordinator.isComposing, field.stringValue != text && coordinator.lastEditedText != text,
       field.stringValue != coordinator.currentSuggestion || coordinator.currentPrefix != text {
      field.stringValue = text
      coordinator.lastEditedText = text
      coordinator.currentPrefix = text
    }
  }

  static func dismantleNSView(_ field: NavigableNSTextField, coordinator: Coordinator) {
    if CommandBarFieldRegistry.field === field { CommandBarFieldRegistry.field = nil }
  }

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: NavigableTextField
    weak var field: NavigableNSTextField?
    var lastEditedText: String
    var lastRenderedText: String
    var lastTextRevision = 0
    var lastActionIsInsert = false
    var freezeAutoComplete = false
    var currentPrefix: String
    var currentSuggestion: String? {
      didSet { if oldValue != currentSuggestion { parent.onSuggestionChange?(currentSuggestion) } }
    }
    private var allSuggestions: [String]
    private var candidateSuggestions: [String]
    private var allowComplete: Bool

    init(parent: NavigableTextField) {
      self.parent = parent
      self.lastEditedText = parent.text
      self.lastRenderedText = parent.text
      self.currentPrefix = parent.text
      self.allSuggestions = parent.options.autoCompleteSuggestions
      self.candidateSuggestions = parent.options.autoCompleteSuggestions
      self.allowComplete = parent.options.allowComplete
    }

    /// A kept command bar's field shown for a new presentation: everything `init` sets, from the new one, and the
    /// field shows its text (`isShown`). The last presentation's completion is dropped without telling the new model
    /// (it has none).
    func startOver(with parent: NavigableTextField) {
      let previous = self.parent.onSuggestionChange
      self.parent.onSuggestionChange = nil
      currentSuggestion = nil
      self.parent.onSuggestionChange = previous
      self.parent = parent
      lastEditedText = parent.text
      lastRenderedText = parent.text
      lastTextRevision = parent.textRevision
      lastActionIsInsert = false
      freezeAutoComplete = false
      currentPrefix = parent.text
      allSuggestions = parent.options.autoCompleteSuggestions
      candidateSuggestions = parent.options.autoCompleteSuggestions
      allowComplete = parent.options.allowComplete
      field?.stringValue = parent.text
    }

    private var editor: NSTextView? { field?.currentEditor() as? NSTextView }
    /// An input method is composing (marked text): writing the text or the selection now would end the composition.
    var isComposing: Bool { editor?.hasMarkedText() ?? false }

    func updateSuggestionsIfNeeded(_ suggestions: [String], allowComplete newAllow: Bool) {
      guard let field, !isComposing else { return }
      if newAllow != allowComplete, let suggestion = currentSuggestion {
        allowComplete = newAllow
        if newAllow {
          if suggestion.hasPrefix(field.stringValue), caretIsAtEnd {
            let position = editor?.selectedRange().location ?? 0
            field.stringValue = suggestion
            editor?.selectedRange = NSRange(location: position, length: Self.length(suggestion) - position)
          }
        } else if field.stringValue == suggestion {
          field.stringValue = currentPrefix
          editor?.selectedRange = NSRange(location: Self.length(currentPrefix), length: 0)
        }
      }
      allowComplete = newAllow
      if suggestions != allSuggestions {
        allSuggestions = suggestions
        candidateSuggestions = suggestions
        resetAndUpdateText(clearAutocomplete: true)
      }
    }

    func resetAndUpdateText(clearAutocomplete: Bool) {
      guard !freezeAutoComplete, let field, !isComposing else { return }
      // Only an inline completion the field shows (the typed text and its selected remainder) comes out, and the caret
      // goes back to the end of what was typed. Cutting the field at the caret took away everything after it when
      // suggestions arrived just after the caret was moved back into the text (to fix a typo, say).
      let showsCompletion = currentSuggestion.map { !currentPrefix.isEmpty && field.stringValue == $0 && $0 != currentPrefix } ?? false
      if clearAutocomplete, showsCompletion {
        field.stringValue = currentPrefix
      }
      currentSuggestion = nil
      currentPrefix = ""
      if lastActionIsInsert { lastEditedText = "" }
      if showsCompletion || !clearAutocomplete { editor?.selectedRange = NSRange(location: Self.length(field.stringValue), length: 0) }
      textUpdated()
    }

    /// Text lengths as the field editor counts them (UTF-16): an emoji or a Devanagari syllable is one Character but
    /// several UTF-16 units, and a selection in Characters put the caret before the end.
    static func length(_ string: String) -> Int { (string as NSString).length }

    /// The caret is after the last character with nothing selected (or the field isn't being edited): inline completion
    /// only completes there, never in the middle of the text.
    private var caretIsAtEnd: Bool {
      guard let editor, let field else { return true }
      let range = editor.selectedRange()
      return range.length == 0 && range.location == Self.length(field.stringValue)
    }

    func controlTextDidChange(_ obj: Notification) {
      textUpdated()
      if let field, CommandBarFieldRegistry.field === field { CommandBarFieldRegistry.fieldDidEdit?(field.commandBarSession) }
    }

    func textUpdated() {
      guard let field else { return }
      defer {
        let newText = field.stringValue == currentSuggestion ? currentPrefix : field.stringValue
        if newText != parent.text {
          parent.text = newText
          // The model rewrote what was typed ("/ " lists the commands and empties the field; an extension's keyword and
          // a space switch to it): show that now. A render may never see the change: "/" and the space typed before
          // one rendered "/" left the model at "" both times, and the field kept "/ ".
          let kept = parent.text
          if kept != newText, !isComposing {
            field.stringValue = kept
            currentPrefix = kept
            currentSuggestion = nil
            lastRenderedText = kept
          }
        }
        lastActionIsInsert = field.stringValue.count > lastEditedText.count || currentSuggestion != nil
        lastEditedText = field.stringValue
      }
      // Completion waits for the composed text.
      guard !isComposing else { return }
      let value = field.stringValue
      guard value.hasPrefix(currentPrefix) else {
        updatePrefix(value)
        textUpdated()
        return
      }
      // A suggestion the text has left (typed in front of it, or past what it completes) goes before any early return:
      // the Go to row, the highlighted Search row and the ghost text read it ("goo", Home, "mail." opened google.com).
      if let suggestion = currentSuggestion, value != suggestion, value.isEmpty || !caretIsAtEnd || !suggestion.hasPrefix(value) {
        currentSuggestion = nil
      }
      guard !value.isEmpty, value != currentSuggestion, !candidateSuggestions.isEmpty, caretIsAtEnd,
            lastEditedText.count < value.count || currentSuggestion != nil else { return }
      guard let suggestion = candidateSuggestions.first(where: { $0.hasPrefix(value) }) else {
        currentPrefix = value
        candidateSuggestions = []
        currentSuggestion = nil
        return
      }
      updatePrefix(value)
      currentSuggestion = suggestion
      // Written into the field (remainder selected) only while a "Go to" row is highlighted; otherwise it only feeds
      // the ghost text and the Search row.
      guard allowComplete else { return }
      let position = editor?.selectedRange().location ?? 0
      field.stringValue = suggestion
      editor?.selectedRange = NSRange(location: position, length: Self.length(suggestion) - position)
    }

    private func updatePrefix(_ prefix: String) {
      if !prefix.hasPrefix(currentPrefix) { candidateSuggestions = allSuggestions }
      currentPrefix = prefix
      candidateSuggestions = candidateSuggestions.filter { $0.hasPrefix(prefix) }
    }

    func controlTextDidEndEditing(_ obj: Notification) {}

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      let options = parent.options
      let count = options.numberOfOptions
      func setIndex(_ index: Int) { options.highlightedIndex.wrappedValue = min(max(index, 0), max(count - 1, 0)) }
      switch selector {
      case #selector(NSResponder.moveUp(_:)):
        let index = options.highlightedIndex.wrappedValue
        if let move = options.verticalMove { setIndex(move(index, false)); NSCursor.setHiddenUntilMouseMoves(true); return true }
        setIndex(index > 0 ? index - 1 : (options.wrapAround ? count - 1 : index))
        NSCursor.setHiddenUntilMouseMoves(true)
      case #selector(NSResponder.moveDown(_:)):
        let index = options.highlightedIndex.wrappedValue
        if let move = options.verticalMove { setIndex(move(index, true)); NSCursor.setHiddenUntilMouseMoves(true); return true }
        setIndex(index < count - 1 ? index + 1 : (options.wrapAround ? 0 : index))
        NSCursor.setHiddenUntilMouseMoves(true)
      case #selector(NSResponder.moveLeft(_:)):
        guard let move = options.horizontalMove, move(false) else { return false }
        NSCursor.setHiddenUntilMouseMoves(true)
      case #selector(NSResponder.moveRight(_:)):
        if let move = options.horizontalMove, move(true) { NSCursor.setHiddenUntilMouseMoves(true); return true }
        guard let suggestion = currentSuggestion, field?.stringValue == suggestion else { return false }
        parent.text = suggestion
        resetAndUpdateText(clearAutocomplete: false)
      case #selector(NSResponder.complete(_:)), #selector(NSResponder.cancelOperation(_:)):
        parent.cancel()
      case #selector(NSResponder.insertNewline(_:)):
        guard count != 0 else { return true }
        if parent.selectTextOnSubmit, let field {
          field.currentEditor()?.selectedRange = NSRange(location: 0, length: Self.length(field.stringValue))
          freezeAutoComplete = true
        }
        options.choose(options.highlightedIndex.wrappedValue)
      case #selector(NSResponder.insertBacktab(_:)):
        if parent.onTab?(true) == true { return true }
        // The previous row, also while a grey completion shows (only ⇥ accepts it): ⇧⇥ did nothing at all then.
        var index = options.highlightedIndex.wrappedValue
        if index == 0 { index = count }
        if index > 0 { index -= 1 }
        options.highlightedIndex.wrappedValue = index
      case #selector(NSResponder.insertTab(_:)):
        if parent.onTab?(false) == true { return true }
        if let replace = parent.replaceSearchText {
          replace()
        } else if textView.selectedRange().length > 0, let field {
          textView.selectedRange = NSRange(location: Self.length(field.stringValue), length: 0)
        } else {
          var index = options.highlightedIndex.wrappedValue + 1
          if index == count { index = 0 }
          options.highlightedIndex.wrappedValue = index
        }
      case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:)),
           #selector(NSResponder.deleteWordBackward(_:)):
        // ⌘⌫, and Arc's ⌘⌥⌫ (which arrives as either selector), remove the highlighted page from history. Not while
        // text is selected (all of it, as the bar opens on a page's address): ⌘⌫ then deletes it, as in any field. The
        // grey completion's selected remainder doesn't count.
        let selected = textView.selectedRange()
        let completionRemainder = currentSuggestion.map { suggestion -> Bool in
          let typed = Self.length(currentPrefix), whole = Self.length(suggestion)
          return field?.stringValue == suggestion && whole > typed && selected == NSRange(location: typed, length: whole - typed)
        } ?? false
        // Pointer action: none — keys, not a click
        if selector != #selector(NSResponder.deleteBackward(_:)), NSApp.currentEvent?.modifierFlags.contains(.command) == true,
           selected.length == 0 || completionRemainder, parent.onCommandDelete?() == true {
          return true
        }
        if currentSuggestion != nil { currentSuggestion = nil }
        if parent.text.isEmpty { parent.onEmptyDelete?() }
        return false
      default:
        // ⌥⏎ / ⌘⏎ also choose.
        guard let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command), count != 0 else { return false }
        options.choose(options.highlightedIndex.wrappedValue)
      }
      return true
    }
  }
}

/// Field that focuses itself on appear (text pre-selected) and applies the highlight colour to caret and selection.
final class NavigableNSTextField: NSTextField {
  var autoFocus = true
  var insertionColor: NSColor?
  /// Set on the command bar's field: its presentation (`ModalCenter.modalID`).
  var commandBarSession: UUID?
  /// ⌘Z with an empty field (`NavigableTextField.onUndoWhenEmpty`).
  var undoWhenEmpty: (() -> Void)?
  private var didAutoFocus = false
  private(set) var tookKeyboard = false
  private var keyWindowObserver: NSObjectProtocol?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { stopWaitingForKeyWindow() }
    guard autoFocus, !didAutoFocus, !isHidden, let window else { return }
    didAutoFocus = true
    // Usually a no-op for the command bar: the key that opened it focused the field already (`KeyboardMonitor`).
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window === window else { return }
      self.takeKeyboardFocus()
    }
  }

  /// Focuses the field with its text selected (typing replaces a prefilled address), once: on appear, or sooner when the
  /// key that opened the command bar lays it out (`KeyboardMonitor`). Selecting again later would select what was typed.
  /// The command bar's field only while its presentation is the one showing. True once the field has the keyboard.
  @discardableResult
  func takeKeyboardFocus() -> Bool {
    guard !tookKeyboard else { return true }
    guard let window else { return false }
    let registered = CommandBarFieldRegistry.field === self
    // A command bar's field left from a bar that was dismissed or replaced meanwhile.
    if commandBarSession != nil, !registered || !CommandBarFieldRegistry.isCurrentSession(commandBarSession) { return false }
    guard window.makeFirstResponder(self), let editor = currentEditor(), window.firstResponder === editor else { return false }
    tookKeyboard = true
    editor.selectAll(nil)
    applyInsertionColor()
    if registered { announceKeyboard(in: window) }
    return true
  }

  /// The command bar's field has the keyboard once its window is key too: keys held for the bar would reach another
  /// window before that.
  private func announceKeyboard(in window: NSWindow) {
    if window.isKeyWindow {
      CommandBarFieldRegistry.fieldTookKeyboard?(commandBarSession)
      return
    }
    guard keyWindowObserver == nil else { return }
    keyWindowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.stopWaitingForKeyWindow()
        guard self.window === window, let editor = self.currentEditor(), window.firstResponder === editor,
              CommandBarFieldRegistry.field === self, CommandBarFieldRegistry.isCurrentSession(self.commandBarSession) else { return }
        CommandBarFieldRegistry.fieldTookKeyboard?(self.commandBarSession)
      }
    }
  }

  /// A kept command bar's field shown for a new presentation (`NavigableTextField.isShown`): it takes the keyboard
  /// again, once, as a new field does on appearing (sooner when the opening key lays it out: `KeyboardMonitor`).
  func startOver(autoFocus: Bool) {
    stopWaitingForKeyWindow()
    tookKeyboard = false
    didAutoFocus = false
    self.autoFocus = autoFocus
    guard autoFocus, let window else { return }
    didAutoFocus = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window === window, !self.isHidden else { return }
      self.takeKeyboardFocus()
    }
  }

  /// A kept command bar's field as its card closes: it lets go of the keyboard, as a field taken out of the window
  /// does. Only while it still has it: whatever the close focused (the page) keeps the keyboard.
  func leave() {
    stopWaitingForKeyWindow()
    tookKeyboard = false
    if let window, let editor = currentEditor(), window.firstResponder === editor {
      window.makeFirstResponder(nil)
    }
  }

  private func stopWaitingForKeyWindow() {
    if let keyWindowObserver { NotificationCenter.default.removeObserver(keyWindowObserver) }
    keyWindowObserver = nil
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    applyInsertionColor()
    return result
  }

  /// ⌘Z while the field is being typed in, is empty and has nothing of its own to undo (a search typed and deleted
  /// comes back first) goes to `undoWhenEmpty`.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if let undoWhenEmpty, event.type == .keyDown, let editor = currentEditor(), stringValue.isEmpty,
       editor.undoManager?.canUndo != true,
       event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command,
       event.charactersIgnoringModifiers?.lowercased() == "z" {
      undoWhenEmpty()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  // No key-view neighbours: ⇥ / ⇧⇥ are handled by the delegate (option navigation / ghost completion). Resolving the
  // window's key-view loop walks the shell's whole view tree, and AppKit's password AutoFill heuristic asks for both
  // neighbours every time the field is focused.
  override var nextValidKeyView: NSView? { nil }
  override var previousValidKeyView: NSView? { nil }

  func applyInsertionColor() {
    guard let color = insertionColor, let editor = currentEditor() as? NSTextView else { return }
    editor.insertionPointColor = color
    editor.selectedTextAttributes[.backgroundColor] = color.withAlphaComponent(0.3)
  }
}
