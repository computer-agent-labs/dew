import AppKit
import DewCore

/// The command bar's field end to end (part of the `cmd` suite): what's typed survives the search suggestions arriving
/// behind it. Typed through the field editor (`insertText`, as a key press inserts), so it runs in background mode too.
extension CommandTrackSuites {
  static func commandBarFieldTests(_ s: E2ESuite) {
    s.test("command bar: suggestions arriving keep what's after the caret, and the caret, also after an emoji", timeout: 60,
           requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let previousClient = system.suggestionsClient
      system.suggestionsClient = SlowSuggestions()
      defer { system.suggestionsClient = previousClient }
      system.env.presentLazySearch()
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search")
      try await ctx.waitUntil("the bar's field focused", timeout: 3) {
        w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
      let field = try ctx.unwrap(CommandBarFieldRegistry.field, "the bar's field")

      @MainActor func type(_ text: String, caretAt caret: Int?) async throws {
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        // Moved back into the text (to fix a typo) before the suggestions for it come.
        if let caret { editor.setSelectedRange(NSRange(location: caret, length: 0)) }
        let expected = SlowSuggestions.suggestions(for: text)
        try await ctx.waitUntil("suggestions for \"\(text)\"", timeout: 5) { model.searchSuggestions == expected }
        await ctx.sleep(0.3)
      }

      try await ctx.step("caret moved back: the text after it stays") {
        try await type("hello wrold", caretAt: 5)
        ctx.expectEqual(field.stringValue, "hello wrold", "the field keeps the whole text")
        ctx.expectEqual(model.searchText, "hello wrold", "the bar searches the whole text")
        ctx.expectEqual(editor.selectedRange().location, 5, "the caret stays where it was put")
      }

      try await ctx.step("an emoji: the caret stays at the end") {
        let text = "I ❤️ NY"
        try await type(text, caretAt: nil)
        ctx.expectEqual(field.stringValue, text, "the field keeps the text")
        ctx.expectEqual(editor.selectedRange(), NSRange(location: (text as NSString).length, length: 0), "the caret is after the last letter")
      }

      try await ctx.step("typed in front of an inline completion: the completion goes, Go to is what's typed") {
        // Cleared first: typed over a longer text, "goo" reads as a deletion, which offers no completion.
        editor.selectAll(nil)
        editor.insertText("", replacementRange: editor.selectedRange())
        editor.insertText("goo", replacementRange: editor.selectedRange())
        try await ctx.waitUntil("suggestions for \"goo\"", timeout: 5) { model.searchSuggestions == SlowSuggestions.suggestions(for: "goo") }
        try await ctx.waitUntil("an inline completion of \"goo\"", timeout: 5) {
          model.currentAutocompleteSuggestion.map { $0.hasPrefix("goo") && $0 != "goo" } == true
        }
        let completed = try ctx.unwrap(model.currentAutocompleteSuggestion, "the completion")
        editor.moveToBeginningOfLine(nil)
        editor.insertText("mail.", replacementRange: editor.selectedRange())
        // Checked at once: suggestions for the new text, a moment later, would reset the stale one anyway.
        let goTo = model.flatOptions.compactMap { option -> String? in
          if case .goTo(let text) = option.action { return text }
          return nil
        }
        ctx.log("completed \(completed); field \(field.stringValue); Go to \(goTo); suggestion \(model.currentAutocompleteSuggestion ?? "none")")
        ctx.expect(model.currentAutocompleteSuggestion != completed, "the completion typed in front of is gone", completed)
        ctx.expect(!goTo.contains(completed), "Go to isn't the completion's address", "\(goTo)")
        ctx.expectEqual(model.searchText, field.stringValue, "the bar searches what the field shows")
      }

      system.env.modals.dismiss()
      try await ctx.waitUntil("Lazy Search closed", timeout: 3) { system.currentLazySearchModel == nil }
    }
  }
}

/// Search suggestions that come back a little after the query, as the network's do: "<query> news".
private struct SlowSuggestions: SearchSuggestionsFetching {
  static func suggestions(for query: String) -> [String] { ["\(query) news"] }

  func suggestions(for query: String) async throws -> [String] {
    try await Task.sleep(nanoseconds: 300_000_000)
    return Self.suggestions(for: query)
  }
}
