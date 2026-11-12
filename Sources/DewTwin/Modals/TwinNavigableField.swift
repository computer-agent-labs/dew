import AppKit
import DewCore

/// The list modals' and Lazy Search's field (NavigableTextField+SwiftUI.swift's `NavigableTextField` and its coordinator,
/// without SwiftUI): the same `NavigableNSTextField`, and the same delegate, line for line, with closures where today's
/// has bindings. ↑/↓/⇥ move the highlight, ⏎ (also ⌥⏎ / ⌘⏎) chooses, ⎋ cancels, a domain completes inline with the
/// rest selected.
@MainActor
final class TwinNavigableField: NSObject, NSTextFieldDelegate {
  /// What today's `NavigableTextField` is given (its properties and `Options`), read again at every update.
  struct Config {
    var isCommandBar = false
    var commandBarSession: UUID?
    var placeholder: String
    var text: () -> String
    var setText: (String) -> Void
    var fontSize: CGFloat = 20
    var fontWeight: NSFont.Weight = .regular
    var insertionColor: NSColor?
    var numberOfOptions: Int
    var wrapAround = true
    var highlightedIndex: () -> Int
    var setHighlightedIndex: (Int) -> Void
    var allowComplete = true
    var autoCompleteSuggestions: [String] = []
    var choose: (Int) -> Void
    var verticalMove: ((_ index: Int, _ down: Bool) -> Int)?
    var replaceSearchText: (() -> Void)?
    var onEmptyDelete: (() -> Void)?
    var onSuggestionChange: ((String?) -> Void)?
    var cancel: () -> Void
    var onCommandDelete: (() -> Bool)?
    var disabled = false
    var selectTextOnSubmit = false
    var autoFocus = true
  }

  let field = NavigableNSTextField()
  private var parent: Config
  private var lastEditedText: String
  private var lastRenderedText: String
  private var lastActionIsInsert = false
  private var freezeAutoComplete = false
  private var currentPrefix: String
  private var currentSuggestion: String? {
    didSet { if oldValue != currentSuggestion { parent.onSuggestionChange?(currentSuggestion) } }
  }
  private var allSuggestions: [String]
  private var candidateSuggestions: [String]
  private var allowComplete: Bool

  /// `makeNSView` + the coordinator's `init`.
  init(_ config: Config) {
    parent = config
    let text = config.text()
    lastEditedText = text
    lastRenderedText = text
    currentPrefix = text
    allSuggestions = config.autoCompleteSuggestions
    candidateSuggestions = config.autoCompleteSuggestions
    allowComplete = config.allowComplete
    super.init()
    field.font = .systemFont(ofSize: config.fontSize, weight: config.fontWeight)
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
    field.delegate = self
    field.stringValue = text
    field.placeholderString = config.placeholder
    field.autoFocus = config.autoFocus
    field.commandBarSession = config.isCommandBar ? config.commandBarSession : nil
    field.insertionColor = config.insertionColor
    if config.isCommandBar { CommandBarFieldRegistry.field = field }
  }

  /// `dismantleNSView`.
  func dismantle() {
    if CommandBarFieldRegistry.field === field { CommandBarFieldRegistry.field = nil }
  }

  /// `updateNSView`.
  func update(_ config: Config) {
    guard !config.disabled else { return }
    parent = config
    let text = config.text()
    let modelChanged = lastRenderedText != text
    lastRenderedText = text
    field.insertionColor = config.insertionColor
    field.applyInsertionColor()
    if field.placeholderString != config.placeholder { field.placeholderString = config.placeholder }

    let index = config.highlightedIndex()
    if index >= config.numberOfOptions && config.numberOfOptions > 0 {
      let last = config.numberOfOptions - 1
      DispatchQueue.main.async { config.setHighlightedIndex(last) }
    }
    updateSuggestionsIfNeeded(config.autoCompleteSuggestions, allowComplete: config.allowComplete)

    if modelChanged, !isComposing, field.stringValue != text && lastEditedText != text,
       field.stringValue != currentSuggestion || currentPrefix != text {
      field.stringValue = text
      lastEditedText = text
      currentPrefix = text
    }
  }

  private var editor: NSTextView? { field.currentEditor() as? NSTextView }
  private var isComposing: Bool { editor?.hasMarkedText() ?? false }

  private func updateSuggestionsIfNeeded(_ suggestions: [String], allowComplete newAllow: Bool) {
    guard !isComposing else { return }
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

  private func resetAndUpdateText(clearAutocomplete: Bool) {
    guard !freezeAutoComplete, !isComposing else { return }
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

  static func length(_ string: String) -> Int { (string as NSString).length }

  private var caretIsAtEnd: Bool {
    guard let editor else { return true }
    let range = editor.selectedRange()
    return range.length == 0 && range.location == Self.length(field.stringValue)
  }

  func controlTextDidChange(_ obj: Notification) {
    textUpdated()
    if CommandBarFieldRegistry.field === field { CommandBarFieldRegistry.fieldDidEdit?(field.commandBarSession) }
  }

  private func textUpdated() {
    defer {
      let newText = field.stringValue == currentSuggestion ? currentPrefix : field.stringValue
      if newText != parent.text() { parent.setText(newText) }
      lastActionIsInsert = field.stringValue.count > lastEditedText.count || currentSuggestion != nil
      lastEditedText = field.stringValue
    }
    guard !isComposing else { return }
    let value = field.stringValue
    guard value.hasPrefix(currentPrefix) else {
      updatePrefix(value)
      textUpdated()
      return
    }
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
    let options = parent
    let count = options.numberOfOptions
    func setIndex(_ index: Int) { options.setHighlightedIndex(min(max(index, 0), max(count - 1, 0))) }
    switch selector {
    case #selector(NSResponder.moveUp(_:)):
      let index = options.highlightedIndex()
      if let move = options.verticalMove { setIndex(move(index, false)); NSCursor.setHiddenUntilMouseMoves(true); return true }
      setIndex(index > 0 ? index - 1 : (options.wrapAround ? count - 1 : index))
      NSCursor.setHiddenUntilMouseMoves(true)
    case #selector(NSResponder.moveDown(_:)):
      let index = options.highlightedIndex()
      if let move = options.verticalMove { setIndex(move(index, true)); NSCursor.setHiddenUntilMouseMoves(true); return true }
      setIndex(index < count - 1 ? index + 1 : (options.wrapAround ? 0 : index))
      NSCursor.setHiddenUntilMouseMoves(true)
    case #selector(NSResponder.moveRight(_:)):
      guard let suggestion = currentSuggestion, field.stringValue == suggestion else { return false }
      parent.setText(suggestion)
      resetAndUpdateText(clearAutocomplete: false)
    case #selector(NSResponder.complete(_:)), #selector(NSResponder.cancelOperation(_:)):
      parent.cancel()
    case #selector(NSResponder.insertNewline(_:)):
      guard count != 0 else { return true }
      if parent.selectTextOnSubmit {
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: Self.length(field.stringValue))
        freezeAutoComplete = true
      }
      options.choose(options.highlightedIndex())
    case #selector(NSResponder.insertBacktab(_:)):
      if parent.replaceSearchText == nil {
        var index = options.highlightedIndex()
        if index == 0 { index = count }
        if index > 0 { index -= 1 }
        options.setHighlightedIndex(index)
      }
    case #selector(NSResponder.insertTab(_:)):
      if let replace = parent.replaceSearchText {
        replace()
      } else if textView.selectedRange().length > 0 {
        textView.selectedRange = NSRange(location: Self.length(field.stringValue), length: 0)
      } else {
        var index = options.highlightedIndex() + 1
        if index == count { index = 0 }
        options.setHighlightedIndex(index)
      }
    case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:)):
      if selector == #selector(NSResponder.deleteToBeginningOfLine(_:)), NSApp.currentEvent?.modifierFlags.contains(.command) == true,
         parent.onCommandDelete?() == true {
        return true
      }
      if currentSuggestion != nil { currentSuggestion = nil }
      if parent.text().isEmpty { parent.onEmptyDelete?() }
      return false
    default:
      guard let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
            event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command), count != 0 else { return false }
      options.choose(options.highlightedIndex())
    }
    return true
  }
}
