#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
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
        let expectedCaret = caret ?? (text as NSString).length
        _ = await ctx.poll(timeout: 0.3) {
          field.stringValue != text || model.searchText != text || editor.selectedRange().location != expectedCaret
        }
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

    // report: typing "notion.so" dropped the last "o"; "notion.com" put the caret back a letter with the "m"
    // selected; "notion." showed its dot only a moment later. notion.so is one of every Mac's gray completions
    // (`LazySearchRanking.defaultDomains`), so the last key of "notion.so" types the completion's last letter.
    s.test("command bar: typing a site key by key, the field shows exactly what was typed while completions and suggestions come and go",
           timeout: 300, requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let previousClient = system.suggestionsClient
      system.suggestionsClient = SiteSuggestions()
      let historyWas = system.env.syntheticHistory
      ctx.onCleanup {
        system.suggestionsClient = previousClient
        system.env.syntheticHistory = historyWas
      }
      /// Both sites in history, as people have them, one visited more than the other: "notion" completes to that one.
      @MainActor func visit(mostly site: String) async {
        let now = Date()
        let other = site == "notion.com" ? "notion.so" : "notion.com"
        system.env.syntheticHistory = [
          HistoryEntry(url: URL(string: "https://www.\(site)/")!, lastVisitTitle: "Notion", visitScore: 900, lastVisit: now.addingTimeInterval(-600)),
          HistoryEntry(url: URL(string: "https://www.\(other)/")!, lastVisitTitle: "Notion – The AI workspace", visitScore: 400,
                       lastVisit: now.addingTimeInterval(-900)),
          HistoryEntry(url: URL(string: "https://www.notion.so/Team-Home-1a2b3c")!, lastVisitTitle: "Team Home", visitScore: 700,
                       lastVisit: now.addingTimeInterval(-300)),
          // A site with no places of its own for Tab to open (Notion's Tab opens its places), for Tab on a completion.
          HistoryEntry(url: URL(string: "https://www.wrengarden.com/")!, lastVisitTitle: "Wren & Co", visitScore: 600,
                       lastVisit: now.addingTimeInterval(-1200)),
        ]
        await LazySearchSnapshot.prewarm(system.env)
      }
      let recording = E2EVideoRecorder.isRequested

      /// One key into the bar's field: a real posted key with the app in front, else what the field editor makes of a
      /// printable key (`insertText` over the selection: a selected completion is typed over), so it runs in background
      /// mode too.
      @MainActor func key(_ character: Character, editor: NSTextView) async {
        if NSApp.isActive && w.isKeyWindow, let k = E2EInput.Key.character(character) {
          await E2EInput.press(k, in: w, hold: 0.02, via: .post)
          return
        }
        editor.insertText(String(character), replacementRange: editor.selectedRange())
      }

      /// Types `text` key by key (each key's pause after it in `gaps`) into a newly opened bar, then waits for the
      /// suggestions for all of it to come. Every frame meanwhile, what the field shows as typed (its text less a selected
      /// completion at its end) and what the bar searches must be the keys typed so far. With `tabTo`, Tab after the keys
      /// takes the completion: the field and the bar then have that. Returns the problems seen.
      @MainActor func typeAndWatch(_ text: String, gaps: [TimeInterval], label: String, record: Bool,
                                   tabTo: String? = nil, forwardDelete: Bool = false) async throws -> [String] {
        system.env.presentLazySearch()
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
        let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search")
        try await ctx.waitUntil("the bar's field focused", timeout: 3) {
          w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        let field = try ctx.unwrap(CommandBarFieldRegistry.field, "the bar's field")
        // The kept field has started over for this bar and taken the keyboard (keys typed before that are held for it:
        // `KeyboardMonitor`), not still the last bar's with its text.
        try await ctx.waitUntil("the field started over for this bar", timeout: 3) {
          field.commandBarSession != nil && CommandBarFieldRegistry.isCurrentSession(field.commandBarSession) && field.tookKeyboard
            && field.stringValue.isEmpty
            && w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
        let frame = field.convert(field.bounds, to: nil)
        let region = NSRect(x: frame.minX - 12, y: frame.minY - 140, width: frame.width + 24, height: frame.height + 152)
        let recorder = recording && record ? E2EVideoRecorder(window: w, rect: region, fps: 30, seconds: 10) : nil
        let frames = ctx.artifactDirectory.appendingPathComponent("typing-\(E2EContext.slug(label))")
        ctx.onCleanup { _ = try? await recorder?.finish(to: frames) }
        if recorder != nil { await ctx.sleep(0.4) }   // intentional video recording lead-in

        let keys = NSApp.isActive && w.isKeyWindow ? "real keys, the app in front" : "into the field editor, the app behind"
        var typed = ""
        var problems: [String] = []
        var timeline: [String] = []
        let start = ProcessInfo.processInfo.systemUptime
        var lastLook = start
        @MainActor func look(_ moment: String) {
          // The main thread held a key or a frame: looks come every 8 ms, a key between two of them included.
          let now = ProcessInfo.processInfo.systemUptime
          if now - lastLook > 0.5 { problems.append("the main thread was held \(Int((now - lastLook) * 1000)) ms before +\(Int((now - start) * 1000)) ms") }
          lastLook = now
          let value = field.stringValue
          let selected = editor.selectedRange()
          let length = (value as NSString).length
          let shownTyped = selected.length > 0 && NSMaxRange(selected) == length ? (value as NSString).substring(to: selected.location) : value
          let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
          let line = "\"\(value)\" sel \(selected.location)+\(selected.length) · bar \"\(model.searchText)\" · completion \(model.currentAutocompleteSuggestion ?? "none") · Go to \(model.isGoToHighlighted)"
          if timeline.last.map({ !$0.hasSuffix(line) }) ?? true { timeline.append("+\(ms) ms \(moment): \(line)") }
          if shownTyped != typed { problems.append("+\(ms) ms \(moment): typed \"\(typed)\", the field shows \(line)") }
          else if model.searchText != typed { problems.append("+\(ms) ms \(moment): typed \"\(typed)\", the bar searches \"\(model.searchText)\"") }
        }
        for (character, gap) in zip(text, gaps) {
          await key(character, editor: editor)
          typed.append(character)
          look("after \"\(character)\"")
          // A site that starts with what's typed is offered at once, also when the key was typed over the last one's
          // completion ("notion." showing "notion.com", then "s": notion.so).
          if typed.contains("."), let site = ["notion.com", "notion.so"].first(where: { $0.hasPrefix(typed) && $0 != typed }),
             model.currentAutocompleteSuggestion?.hasPrefix(typed) != true {
            problems.append("after \"\(typed)\": no completion, though \(site) starts with it")
          }
          let until = ProcessInfo.processInfo.systemUptime + gap
          while ProcessInfo.processInfo.systemUptime < until {
            await ctx.sleep(0.008)   // intentional typing-cadence gap so SiteSuggestions races with hesitant typing
            look("")
          }
        }
        if let tabTo {
          if NSApp.isActive && w.isKeyWindow {
            await E2EInput.press(.tab, in: w, hold: 0.02, via: .post)
          } else {
            editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
          }
          typed = tabTo
          look("after ⇥")
        }
        if forwardDelete {
          // fn-⌫ over the completion's selected remainder: it goes, and doesn't come back.
          editor.doCommand(by: #selector(NSResponder.deleteForward(_:)))
          look("after fn-⌫")
          if field.stringValue != typed { problems.append("after fn-⌫ the field shows \"\(field.stringValue)\", not \"\(typed)\"") }
        }
        // The engine's suggestions for what's typed, a moment later, as the network's are.
        let settled = await ctx.poll(timeout: 3, interval: 0.008) {
          look("")
          return model.searchSuggestions == SiteSuggestions.suggestions(for: typed)
        }
        if !settled { problems.append("the suggestions for \"\(typed)\" never came (the bar asked for \"\(model.searchText)\")") }
        _ = await ctx.poll(timeout: 0.6, interval: 0.008) {
          look("")
          return false
        }
        if forwardDelete, field.stringValue != typed { problems.append("the completion came back after fn-⌫: \"\(field.stringValue)\"") }
        ctx.log("\(label) (\(keys)):\n  " + timeline.joined(separator: "\n  "))
        if let recorder { ctx.log("\(label): \(try await recorder.finish(to: frames)) frames in \(frames.lastPathComponent)") }
        system.env.modals.dismiss()
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { system.currentLazySearchModel == nil }
        return problems
      }

      for site in ["notion.com", "notion.so"] {
        await visit(mostly: site)
        for text in ["notion.so", "notion.com", "notion.", "notion ai"] {
          // Fast and steady: no suggestions come between keys (each key asks again). Hesitant: a pause before the last two
          // keys lets the suggestions for the text before them come, then those two go quickly, as a hand types a word's
          // end once it knows it.
          let count = text.count
          let paces: [(String, [TimeInterval])] = [
            ("fast", Array(repeating: 0.06, count: count)),
            ("steady", Array(repeating: 0.16, count: count)),
            ("hesitant", (0..<count).map { $0 == count - 3 ? 0.6 : $0 >= count - 2 ? 0.06 : 0.16 }),
          ]
          for (pace, gaps) in paces {
            try await ctx.step("\(site) visited most, \"\(text)\" typed \(pace)") {
              let problems = try await typeAndWatch(text, gaps: gaps, label: "\(site) most \(text) \(pace)", record: pace == "hesitant")
              ctx.expect(problems.isEmpty, "the field showed and the bar searched exactly what was typed",
                         problems.prefix(8).joined(separator: "\n"))
            }
          }
        }
        // Go to highlighted, its address completed in the field and nothing gray after it: Tab takes the completion, as
        // → does (it only moved the caret to its end, the bar still searching "wreng", and the suggestions for that
        // then put "wreng" back).
        try await ctx.step("\(site) visited most, \"wreng\" then Tab takes its completion") {
          let problems = try await typeAndWatch("wreng", gaps: Array(repeating: 0.16, count: 5), label: "\(site) most wreng tab",
                                                record: false, tabTo: "wrengarden.com")
          ctx.expect(problems.isEmpty, "Tab made the completion what's typed, and it stayed", problems.prefix(8).joined(separator: "\n"))
        }
        try await ctx.step("\(site) visited most, \"wreng\" then fn-⌫ takes its completion away") {
          let problems = try await typeAndWatch("wreng", gaps: Array(repeating: 0.16, count: 5), label: "\(site) most wreng fn-delete",
                                                record: false, forwardDelete: true)
          ctx.expect(problems.isEmpty, "fn-⌫ took the completion away, and it stayed away", problems.prefix(8).joined(separator: "\n"))
        }
      }
    }

    s.test("command bar: search suggestions list up to two rows below Search without overwriting the typed query", timeout: 60,
           requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let previousClient = system.suggestionsClient
      system.suggestionsClient = SuggestionRowsFixture()
      ctx.onCleanup {
        system.suggestionsClient = previousClient
        system.env.modals.dismiss()
      }
      system.env.presentLazySearch()
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search")
      try await ctx.waitUntil("the bar's field focused", timeout: 3) {
        w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
      let field = try ctx.unwrap(CommandBarFieldRegistry.field, "the bar's field")

      try await ctx.step("typing \"tes\" keeps Search exact and lists two suggestions below") {
        editor.selectAll(nil)
        editor.insertText("tes", replacementRange: editor.selectedRange())
        try await ctx.waitUntil("two suggestion rows", timeout: 5) {
          model.flatOptions.filter(\.isSearchSuggestion).map(\.title) == ["test", "tesla"]
        }
        ctx.expectEqual(field.stringValue, "tes", "field keeps exact typed text")
        ctx.expectEqual(model.flatOptions.first?.id, "Search|query", "Search leads")
        ctx.expectEqual(model.flatOptions.first?.title, "tes", "Search row stays \"tes\"")
        ctx.expectEqual(model.ghostText.completion, "", "no ghost completion on Search row")
        try await UISuites().windowAtRest(ctx, "suggestion rows settled", in: w)
        ctx.capture(w, "lazy-search-suggestions-tes")
      }

      try await ctx.step("highlighting a suggestion shows its ghost suffix and Tab fills the field") {
        let firstSuggestion = try ctx.unwrap(model.flatOptions.firstIndex { $0.isSearchSuggestion && $0.title == "test" }, "test row")
        model.highlightedIndex = firstSuggestion
        ctx.expectEqual(model.ghostText.completion, "t", "gray suffix for highlighted suggestion")
        try await UISuites().windowAtRest(ctx, "highlighted suggestion settled", in: w)
        ctx.capture(w, "lazy-search-suggestions-highlighted")
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        try await ctx.waitUntil("Tab filled \"test\"", timeout: 3) { model.searchText == "test" && field.stringValue == "test" }
      }

      try await ctx.step("spelling fix suggestion appears for non-prefix query") {
        editor.selectAll(nil)
        editor.insertText("reciepe", replacementRange: editor.selectedRange())
        try await ctx.waitUntil("spelling fix rows", timeout: 5) {
          model.flatOptions.filter(\.isSearchSuggestion).map(\.title) == ["recipe", "recipe finder"]
        }
        ctx.expectEqual(model.flatOptions.first?.title, "reciepe", "Search row keeps typed text")
        try await UISuites().windowAtRest(ctx, "typo suggestion rows settled", in: w)
        ctx.capture(w, "lazy-search-suggestions-typo")
      }

      system.env.modals.dismiss()
      try await ctx.waitUntil("Lazy Search closed", timeout: 3) { system.currentLazySearchModel == nil }
    }
  }
}

private struct SuggestionRowsFixture: SearchSuggestionsFetching {
  func suggestions(for query: String) async throws -> [String] {
    try await Task.sleep(nanoseconds: 100_000_000)   // simulated network latency for async suggestions
    switch query.lowercased() {
    case "tes": return ["tes", "test", "tesla", "tesla stock"]
    case "reciepe": return ["recipe", "recipe finder", "recipes"]
    default: return []
    }
  }
}

/// Search suggestions for a site's name as Google gives them (the query first, then what starts with it), a little after
/// the query as the network's come.
private struct SiteSuggestions: SearchSuggestionsFetching {
  static func suggestions(for query: String) -> [String] {
    let known = ["notion", "notion ai", "notion calendar", "notion.so", "notion.com", "notion login", "notion.site", "notion mail"]
    return [query] + known.filter { $0.hasPrefix(query.lowercased()) && $0 != query }
  }

  func suggestions(for query: String) async throws -> [String] {
    try await Task.sleep(nanoseconds: 250_000_000)   // simulated network latency for async suggestions
    return Self.suggestions(for: query)
  }
}

/// Search suggestions that come back a little after the query, as the network's do: "<query> news".
private struct SlowSuggestions: SearchSuggestionsFetching {
  static func suggestions(for query: String) -> [String] { ["\(query) news"] }

  func suggestions(for query: String) async throws -> [String] {
    try await Task.sleep(nanoseconds: 300_000_000)   // simulated network latency for async suggestions
    return Self.suggestions(for: query)
  }
}
