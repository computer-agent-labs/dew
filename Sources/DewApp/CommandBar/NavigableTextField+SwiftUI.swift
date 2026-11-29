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
  /// The row's ⌘⌫ (only with nothing typed before the caret and nothing selected) and ⌥⌘⌫ (always),
  /// `LazySearchDeleteKey`: true when it was used (History removes the highlighted or picked pages); else ⌘⌫ is the
  /// field's.
  var onCommandDelete: (() -> Bool)?
  /// ⌘Z while nothing is typed and the field has nothing of its own to undo (the Workspaces sheet: the app's undo, of
  /// the page just moved there). Otherwise ⌘Z stays the field's own.
  var onUndoWhenEmpty: (() -> Void)?
  /// ⌘C while nothing is selected in the field (only the caret): true when it copied something of its own (Lazy Search:
  /// the answer over the bar). Otherwise ⌘C stays the field's own.
  var onCopyWhenNothingSelected: (() -> Bool)?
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
    field.copyWhenNothingSelected = onCopyWhenNothingSelected
    field.rowDelete = onCommandDelete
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
    field.copyWhenNothingSelected = onCopyWhenNothingSelected
    field.rowDelete = onCommandDelete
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
    /// What was typed at the last edit (the field's text less a completion shown after it).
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
      // Typed up to the completion's last letter (the key replaced its selected remainder with that letter): it's all
      // typed now, nothing of it completed. Read as the completion still, the last letter wasn't the bar's text
      // ("notion.s" searched while the field showed "notion.so"), and the suggestions for that older text, a moment
      // later, took the letter out of the field again or selected it as a completion ("notion.so" and "notion.com").
      if let suggestion = currentSuggestion, field.stringValue == suggestion, currentPrefix != suggestion, caretIsAtEnd {
        currentPrefix = suggestion
      }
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
        // What's typed, less a completion shown after it: a key typed over the completion's selected remainder is
        // typing, not deleting, though the field gets shorter ("notion.so" with "so" selected, then "c": no completion
        // for "notion.c" until the next key).
        let typed = field.stringValue == currentSuggestion ? currentPrefix : field.stringValue
        lastActionIsInsert = typed.count > lastEditedText.count || currentSuggestion != nil
        lastEditedText = typed
      }
      // Completion waits for the composed text.
      guard !isComposing else { return }
      let value = field.stringValue
      if !value.hasPrefix(currentPrefix) { updatePrefix(value) }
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

    /// The inline completion the field shows (written in, its remainder selected) becomes what's typed: the bar searches
    /// it and the caret goes to its end. False when the field shows none.
    private func acceptCompletion() -> Bool {
      guard let suggestion = currentSuggestion, field?.stringValue == suggestion, currentPrefix != suggestion else { return false }
      parent.text = suggestion
      resetAndUpdateText(clearAutocomplete: false)
      return true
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
        guard acceptCompletion() else { return false }
      case #selector(NSResponder.moveToEndOfLine(_:)), #selector(NSResponder.moveToRightEndOfLine(_:)),
           #selector(NSResponder.moveToEndOfParagraph(_:)), #selector(NSResponder.moveToEndOfDocument(_:)):
        // ⌘→ over a completion takes it, as → does; otherwise the caret goes to the end as usual.
        guard acceptCompletion() else { return false }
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
        } else if acceptCompletion() {
          // An inline completion with nothing grey after it (Go to's own address): Tab takes it, as → does. Moving the
          // caret to its end only left the bar searching what was typed, and the next suggestions put that back.
        } else if textView.selectedRange().length > 0, let field {
          textView.selectedRange = NSRange(location: Self.length(field.stringValue), length: 0)
        } else {
          var index = options.highlightedIndex.wrappedValue + 1
          if index == count { index = 0 }
          options.highlightedIndex.wrappedValue = index
        }
      case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:)),
           #selector(NSResponder.deleteWordBackward(_:)):
        // ⌘⌫ acts on the highlighted row (a page from history leaves it, a saved page leaves Shelves) only with nothing
        // typed before the caret and nothing selected; otherwise it deletes as in any field (`LazySearchDeleteKey`).
        // The grey completion's selected remainder isn't a selection: the line goes with it. ⌥⌘⌫, Arc's key, is always
        // the row's (`NavigableNSTextField.rowDelete` takes it first); ⇧⌘⌫ never is.
        let selected = textView.selectedRange()
        let completionRemainder = currentSuggestion.map { suggestion -> Bool in
          let typed = Self.length(currentPrefix), whole = Self.length(suggestion)
          return field?.stringValue == suggestion && whole > typed && selected == NSRange(location: typed, length: whole - typed)
        } ?? false
        // Pointer action: none — keys, not a click
        if selector != #selector(NSResponder.deleteBackward(_:)), let flags = NSApp.currentEvent?.modifierFlags, flags.contains(.command),
           let onCommandDelete = parent.onCommandDelete {
          let target = LazySearchDeleteKey.target(option: flags.contains(.option), shift: flags.contains(.shift),
                                                  caret: selected.location, selectionLength: selected.length,
                                                  completionRemainderSelected: completionRemainder)
          if target == .row, !textView.hasMarkedText(), onCommandDelete() || flags.contains(.option) { return true }
          // Typed text and its grey rest: all of it goes, as the line before the caret and the completion after it.
          if target == .field, completionRemainder { textView.selectedRange = NSRange(location: 0, length: Self.length(field?.stringValue ?? "")) }
        }
        if currentSuggestion != nil { currentSuggestion = nil }
        if parent.text.isEmpty { parent.onEmptyDelete?() }
        return false
      case #selector(NSResponder.deleteForward(_:)), #selector(NSResponder.deleteWordForward(_:)),
           #selector(NSResponder.deleteToEndOfLine(_:)), #selector(NSResponder.deleteToEndOfParagraph(_:)):
        // fn-⌫ over a completion's selected remainder takes it away, as ⌫ does: it came straight back.
        if currentSuggestion != nil { currentSuggestion = nil }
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
