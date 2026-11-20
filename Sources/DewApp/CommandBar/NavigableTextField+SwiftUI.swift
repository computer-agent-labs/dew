import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of NavigableTextField (NavigableTextField.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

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
    /// The options' count as it is now, not as last rendered. Given (Lazy Search), keys typed while the app is behind go
    /// into the field at once and `text` catches up when they stop (`Coordinator.keyIsBehind`).
    var liveCount: (() -> Int)?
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
      // Keys typed ahead: the field already shows the rewrite (`syncModelText` put it there as the model made it, "/ "
      // mid-burst) and what was typed after it, which reaches the model when it catches up.
      if !coordinator.isComposing, !coordinator.isAheadOfModel, field.stringValue != text {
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

    // Not while keys typed ahead of `text` wait for it (`modelTextBehind`): a render of a text caught up mid-burst (a
    // space) would put back what was typed before the letters after it (a test Mac, 2026-11-20: "hello world" ended "hello").
    if modelChanged, !coordinator.isComposing, !coordinator.isAheadOfModel, field.stringValue != text && coordinator.lastEditedText != text,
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
      didSet {
        guard oldValue != currentSuggestion else { return }
        // Keys left behind (`modelTextBehind`): the model hears it with their text, not before.
        if modelTextBehind { suggestionBehind = true } else { parent.onSuggestionChange?(currentSuggestion) }
      }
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
      modelTextBehind = false
      suggestionBehind = false
      modelTextCatchUp.cancel()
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
      textUpdated(typed: true)
      if let field, CommandBarFieldRegistry.field === field { CommandBarFieldRegistry.fieldDidEdit?(field.commandBarSession) }
    }

    // MARK: Typing ahead of the options

    /// report (2026-11-19): on a big history each letter's `text` rebuilt Lazy Search's rows (~30 ms) and redrew them
    /// before the next key was read, so a burst typed behind the bar's opening came out one rebuild per letter (up to
    /// ~0.5 s late). A key read this late after it was typed goes into the field alone; `text` follows once the keys
    /// stop, or before a command key acts.
    static let behindBy: TimeInterval = 0.05
    /// How long after the last key read behind `text` catches up (E2E lengthens it, so only a command key catches up).
    static var catchUpAfter: TimeInterval = 0.06

    private var modelTextBehind = false
    /// The field holds keys `text` hasn't caught up with yet.
    var isAheadOfModel: Bool { modelTextBehind }
    private var suggestionBehind = false
    private let modelTextCatchUp = DelayedAction()

    /// The key being handled was typed `behindBy` or more before it was read: more are likely waiting behind it.
    static func keyIsBehind(_ event: NSEvent?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
      guard let event, event.type == .keyDown, event.timestamp > 0 else { return false }
      return now - event.timestamp >= behindBy
    }

    /// `text` takes what the field shows, if a key left it behind.
    func catchUpModelText() {
      modelTextCatchUp.cancel()
      guard modelTextBehind, let field else { return }
      guard !isComposing else {
        modelTextCatchUp.schedule(after: Self.catchUpAfter) { [weak self] in self?.catchUpModelText() }
        return
      }
      syncModelText(field)
      lastEditedText = field.stringValue
    }

    private func syncModelText(_ field: NavigableNSTextField) {
      modelTextBehind = false
      modelTextCatchUp.cancel()
      defer {
        if suggestionBehind { suggestionBehind = false; parent.onSuggestionChange?(currentSuggestion) }
      }
      let newText = field.stringValue == currentSuggestion ? currentPrefix : field.stringValue
      guard newText != parent.text else { return }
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

    /// `typed`: a key changed the text (not suggestions arriving), so it may be left behind (`keyIsBehind`).
    func textUpdated(typed: Bool = false) {
      guard let field else { return }
      // Not an agent's keys (whose text is marked as theirs as it arrives, `AgentInput`), nor a space (a keyword and its
      // space switch modes as they're typed: an extension's "kw ").
      let leavesBehind = typed && parent.options.liveCount != nil && !isComposing && !AgentInput.isActive
        && !field.stringValue.hasSuffix(" ") && Self.keyIsBehind(NSApp.currentEvent)
      if leavesBehind { modelTextBehind = true }
      defer {
        if leavesBehind {
          modelTextCatchUp.schedule(after: Self.catchUpAfter) { [weak self] in self?.catchUpModelText() }
        } else {
          syncModelText(field)
        }
        lastActionIsInsert = field.stringValue.count > lastEditedText.count || currentSuggestion != nil
        lastEditedText = field.stringValue
      }
      // Completion waits for the composed text.
      guard !isComposing else { return }
      let value = field.stringValue
      guard value.hasPrefix(currentPrefix) else {
        updatePrefix(value)
        textUpdated(typed: typed)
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
      // Every command key acts on what's typed: the rows catch up with keys typed ahead of them first.
      catchUpModelText()
      let options = parent.options
      let count = options.liveCount?() ?? options.numberOfOptions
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
