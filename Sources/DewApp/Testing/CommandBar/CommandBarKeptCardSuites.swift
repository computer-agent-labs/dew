#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// What a new card shows as it opens.
private struct Opening: Equatable {
  var text: String
  var field: String
  var highlighted: Int
  var filter: String
}

/// The command bar's card is kept between openings (`CommandModalLayer`, `LazySearchView.isShown`) and must open as a new
/// card would (part of the `cmd` suite). For ⌘K, Space over a page and ⌘L: open, type, arrow down past the list's
/// first screen, close; open again: the field as at the first opening (empty; ⌘L's has the address, selected), the
/// first row highlighted, the list at its top, the field focused, and the first key typed lands in it, also typed with
/// the opening key in one go (not ⌘L). With `DEW_COMMAND_CARD_FRESH=1` (or `DEW_PALETTE_CACHE_OFF=1`) the card is made
/// afresh and the same must hold. VoiceOver reads the open card as a new one (⌘K: not the Replace chip, which doesn't
/// apply there) and nothing of the closed card.
extension CommandTrackSuites {
  static func commandBarKeptCardTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

    s.test("command bar: kept between openings, it opens as a new one (⌘K, Space over a page, ⌘L)", timeout: 150,
           requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      await c.e2eSeedHistory(count: 300)
      let pageID = await d.e2eCreateTab(url: try ctx.fixture("/passwords/login.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
      try await UISuites().windowAtRest(ctx, "initial page settled", in: w)
      let keeps = !CommandModalLayer.rebuildsCommandBar
      ctx.log(keeps ? "the card is kept between openings" : "the card is made afresh at each opening (switch on)")

      @MainActor func opening() throws -> Opening {
        let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
        let field = try ctx.unwrap(CommandBarFieldRegistry.field, "the bar's field")
        return Opening(text: model.searchText, field: field.stringValue, highlighted: model.highlightedIndex,
                       filter: model.filter.map { "\($0)" } ?? "none")
      }

      /// The list's scroll view in the command bar's layer: the visible one with the tallest content.
      @MainActor func listScrollView() -> NSScrollView? {
        guard let host = system.modalHostingView else { return nil }
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
          if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor { found.append(scroll) }
          view.subviews.forEach(walk)
        }
        walk(host)
        return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
      }

      @MainActor func scrollOffset() -> CGFloat? { listScrollView()?.contentView.bounds.minY }

      @MainActor func fieldFocused() -> Bool { w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true }

      @MainActor func selectPage() async throws {
        await d.e2eSelectTab(id: pageID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
        try await UISuites().windowAtRest(ctx, "selected page settled", in: w)
      }

      /// Opens the bar its way from the page; `typing` goes with the opening key, in one go.
      @MainActor func open(_ opener: String, typing: Character? = nil) async throws {
        try await selectPage()
        switch opener {
        case "⌘K", "⌘L":
          let key: Character = opener == "⌘K" ? "k" : "l"
          if let typing {
            for event in Self.keyEvents(key, modifiers: .command, in: w) + Self.keyEvents(typing, in: w) { E2EInput.dispatch(event) }
          } else {
            await E2EInput.press(key, modifiers: .command, in: w)
          }
        default:
          if let bounds = w.contentView?.bounds { await E2EInput.click(at: NSPoint(x: bounds.midX, y: bounds.height * 0.25), in: w) }
          if let typing {
            for event in Self.keyEvents(.space, in: w) + Self.keyEvents(typing, in: w) { E2EInput.dispatch(event) }
          } else {
            await E2EInput.press(.space, in: w)
          }
        }
        try await ctx.waitUntil("\(opener) opens the command bar", timeout: 3) { c.e2eIsCommandBarOpen }
        try await ctx.waitUntil("\(opener): the bar's field has the keyboard", timeout: 3) { fieldFocused() }
      }

      /// The window's accessibility elements, pages' own left out, in tree order: where each one's middle is (screen
      /// points, from the top) and its role, subrole, title, label, value, identifier. A walk cut short (over 20,000
      /// elements) fails the test: a partial read would pass the checks below without reading the card.
      @MainActor func axElements() -> [(middle: CGPoint, line: String)] {
        func string(_ e: AXUIElement, _ attribute: String) -> String {
          var v: CFTypeRef?
          guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success, let v else { return "" }
          if let s = v as? String { return s }
          if let n = v as? NSNumber { return n.stringValue }
          return ""
        }
        func frame(_ e: AXUIElement) -> CGRect? {
          var p: CFTypeRef?, s: CFTypeRef?
          guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &p) == .success,
                AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &s) == .success, let p, let s,
                CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
          var point = CGPoint.zero, size = CGSize.zero
          AXValueGetValue(p as! AXValue, .cgPoint, &point)   // swiftlint:disable:this force_cast
          AXValueGetValue(s as! AXValue, .cgSize, &size)     // swiftlint:disable:this force_cast
          return CGRect(origin: point, size: size)
        }
        var found: [(middle: CGPoint, line: String)] = []
        var visited = 0
        func walk(_ e: AXUIElement, _ depth: Int) {
          visited += 1
          // (A page's elements: the closed card lies over the page, and the page's own tree isn't the bar's.)
          guard depth < 60, visited < 20000, string(e, kAXRoleAttribute as String) != "AXWebArea" else { return }
          if let f = frame(e) {
            found.append((CGPoint(x: f.midX, y: f.midY),
                          [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
                           kAXIdentifierAttribute].map { string(e, $0 as String) }.joined(separator: " | ")))
          }
          var kids: CFTypeRef?
          guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &kids) == .success, let list = kids as? [AXUIElement] else { return }
          for k in list { walk(k, depth + 1) }
        }
        var windows: CFTypeRef?
        let appElement = AXUIElementCreateApplication(getpid())
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windows) == .success,
              let list = windows as? [AXUIElement] else { return [] }
        let top = NSScreen.screens.first?.frame.maxY ?? w.frame.maxY
        let windowArea = CGRect(x: w.frame.minX, y: top - w.frame.maxY, width: w.frame.width, height: w.frame.height)
        for window in list where frame(window).map({ abs($0.minX - windowArea.minX) < 1 && abs($0.minY - windowArea.minY) < 1 && abs($0.width - windowArea.width) < 1 }) == true {
          walk(window, 0)
        }
        if visited >= 20000 { ctx.expect(false, "the window's accessibility tree read whole", "\(visited) elements") }
        return found
      }

      /// Reads what VoiceOver reads in `rect` until `done` holds of it (some elements are made at the first read, and
      /// the tree can trail the screen), for at most 3 s; the last read.
      @MainActor func readsSettled(in rect: NSRect, until done: ([String]) -> Bool) async -> [String] {
        var lines = reads(axElements(), in: rect)
        if !done(lines) {
          _ = await ctx.poll(timeout: 3, interval: 0.05) {
            lines = reads(axElements(), in: rect)
            return done(lines)
          }
        }
        return lines
      }

      /// Of `elements`, those whose middle is in `rect` (window coordinates).
      @MainActor func reads(_ elements: [(middle: CGPoint, line: String)], in rect: NSRect) -> [String] {
        let screen = w.convertToScreen(rect)
        let top = NSScreen.screens.first?.frame.maxY ?? screen.maxY
        let area = CGRect(x: screen.minX, y: top - screen.maxY, width: screen.width, height: screen.height)
        return elements.filter { area.contains($0.middle) }.map(\.line)
      }

      /// What VoiceOver reads in the window before the bar's first opening (no card in it yet).
      var beforeAnyOpening: [(middle: CGPoint, line: String)] = []
      /// The open card's frame (the same at each opening: a closed kept card lies there).
      var cardRect: NSRect?

      /// What VoiceOver reads of the open card (`readsSettled`). ⌘K's Commands list offers Split Screen, not Replace: only
      /// the chip it offers is read.
      @MainActor func checkOpenCardReads(_ opener: String, _ when: String) async throws {
        let rect = try ctx.unwrap(UIAnchors.frame("commandBar.panel", in: w), "the card's frame")
        if cardRect == nil { cardRect = rect }
        let replace = "lazySearch.modifier.\(LazySearchModifiers.here.rawValue)"
        let split = "lazySearch.modifier.\(LazySearchModifiers.side.rawValue)"
        let lines = await readsSettled(in: rect) { lines in
          lines.contains { $0.hasPrefix("AXTextField") }
            && (opener != "⌘K" || (lines.contains { $0.hasSuffix(split) } && !lines.contains { $0.hasSuffix(replace) }))
        }
        ctx.expect(lines.contains { $0.hasPrefix("AXTextField") }, "\(opener), \(when): VoiceOver reads the card's field",
                   "\(lines.count) elements")
        guard opener == "⌘K" else { return }
        let chips = lines.filter { $0.contains("lazySearch.modifier.") }
        ctx.expect(!chips.contains { $0.hasSuffix(replace) },
                   "\(opener), \(when): VoiceOver doesn't read the Replace chip, which ⌘K doesn't offer", chips.joined(separator: "; "))
        ctx.expect(chips.contains { $0.hasSuffix(split) },
                   "\(opener), \(when): VoiceOver reads the Split Screen chip", chips.joined(separator: "; "))
      }

      /// The closed card adds nothing to what VoiceOver reads where it lies.
      @MainActor func checkClosedCardReadsNothing(_ opener: String) async throws {
        let rect = try ctx.unwrap(cardRect, "the card's frame")
        let before = reads(beforeAnyOpening, in: rect)
        ctx.expectEqual(await readsSettled(in: rect) { $0 == before }, before,
                        "\(opener): VoiceOver reads nothing of the closed card (as before the bar ever opened)")
      }

      @MainActor func close(_ opener: String) async throws {
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("\(opener): Esc closes the bar", timeout: 3) { !c.e2eIsCommandBarOpen }
        try await UISuites().windowAtRest(ctx, "\(opener): closed bar settled", in: w)
      }

      // ⌘L opens with the page's address in the field, selected: it must come back the same, and selected.
      try await selectPage()
      // The command bar's layer goes into the window at its first opening (`MainWindowController.ensureCommandLayer`):
      // put it there now, empty, so the reading before any opening has the layer's own host as the readings after it do.
      (w.windowController as? MainWindowController)?.app.ensureOverlayLayer?(.command)
      try await UISuites().windowAtRest(ctx, "command layer settled", in: w)
      _ = axElements()
      _ = try await ctx.waitUntilSteady("accessibility tree settled", timeout: 3, interval: 0.05, consecutiveReads: 2) {
        axElements().map(\.line)
      }
      beforeAnyOpening = axElements()

      // Not ⌘T: its bar is the New Page's own search, drawn in the New Page's card, not this one (its own tests).
      for (opener, query) in [("⌘K", "a"), ("Space", "github"), ("⌘L", "github")] {
        var first = Opening(text: "", field: "", highlighted: 0, filter: "none")
        var firstField: NavigableNSTextField?

        try await ctx.step("\(opener): open, type, arrow down past the first screen, close") {
          try await open(opener)
          try await checkOpenCardReads(opener, "first opening")
          first = try opening()
          firstField = CommandBarFieldRegistry.field
          ctx.log("\(opener) opens with \(first)")
          ctx.expectEqual(first.highlighted, 0, "the first row highlighted at the first opening")
          await E2EInput.type(query, in: w)
          try await ctx.waitUntil("\(opener): the query typed", timeout: 3) { c.e2eCommandBarText == query }
          // Space searches pages and history only: on a fresh test profile a query can give a dozen rows or fewer,
          // where ⌘K also lists commands. Walk down as far as the list goes (up to the 13th row) and check the scroll
          // only when the walk went past what fits, so each opener still leaves a moved highlight (and, where it can, a
          // scrolled list) for the next opening to reset.
          try await ctx.waitUntil("\(opener): rows for \"\(query)\"", timeout: 5) { c.e2eCommandBarResults().count > 1 }
          // Rows keep coming for a moment after the first ones (the engine's suggestions, Hindsight's, the answer over the
          // bar), and a new set can move the highlight: walk once the list has stayed the same for 0.4 s.
          var rows = c.e2eCommandBarResults().map(\.id), rowsSince = Date()
          _ = await ctx.poll(timeout: 3, interval: 0.05) {
            let now = c.e2eCommandBarResults().map(\.id)
            if now != rows { rows = now; rowsSince = Date() }
            return Date().timeIntervalSince(rowsSince) >= 0.4
          }
          let steps = min(12, rows.count - 1)
          for step in stride(from: 1, through: steps, by: 1) {
            await E2EInput.press(.downArrow, in: w)
            _ = await ctx.poll(timeout: 0.5) { system.currentLazySearchModel?.highlightedIndex == step }
          }
          let walked = await ctx.poll(timeout: 3) { system.currentLazySearchModel?.highlightedIndex == steps }
          let after = c.e2eCommandBarResults().map(\.id)
          try ctx.require(walked, "\(opener): row \(steps + 1) highlighted",
                          "highlighted \(system.currentLazySearchModel?.highlightedIndex ?? -1) of \(after.count) rows"
                            + (after == rows ? "" : ", the rows changed during the walk (\(rows.count) before)"))
          if steps == 12 {
            try await ctx.waitUntil("\(opener): the list scrolled", timeout: 3) { (scrollOffset() ?? 0) > 1 }
          }
          ctx.capture(w, "kept-card-\(opener)-before-close")
          try await close(opener)
          let editor = w.firstResponder as? NSTextView
          ctx.expect(editor.flatMap { $0.delegate as? NSTextField } !== firstField || firstField == nil,
                     "the closed bar's field has let go of the keyboard", w.firstResponder.map { "\(type(of: $0))" } ?? "nil")
          ctx.expect(CommandBarFieldRegistry.field == nil, "no command bar field while it's closed")
          ctx.expect(E2EViewFrames.ids(prefix: "lazySearch.", in: w).isEmpty, "nothing of the closed bar is found on screen",
                     E2EViewFrames.ids(prefix: "lazySearch.", in: w).joined(separator: ", "))
          try await checkClosedCardReadsNothing(opener)
        }

        try await ctx.step("\(opener): opened again, as a new bar: empty, first row, top of the list, field focused") {
          try await open(opener)
          let again = try opening()
          ctx.expectEqual(again, first, "the bar opens as it did the first time (text, field, highlighted row, mode)")
          ctx.expect(again.text != query && !again.field.contains(query), "nothing of the last opening's query", "\(again)")
          if keeps { ctx.expect(CommandBarFieldRegistry.field === firstField, "the card was kept: the same field") }
          _ = try ctx.unwrap(listScrollView(), "the bar's list")
          try await ctx.waitUntil("\(opener): the list at its top", timeout: 2) { (scrollOffset() ?? 0) <= 1 }
          ctx.expect(fieldFocused(), "the field has the keyboard")
          let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
          ctx.expectEqual(editor.selectedRange(), NSRange(location: 0, length: (editor.string as NSString).length),
                          "the field's text selected, as a new bar's is")
          try await checkOpenCardReads(opener, "opened again")
          ctx.capture(w, "kept-card-\(opener)-reopened")
          await E2EInput.type("q", in: w)
          try await ctx.waitUntil("\(opener): the first key typed lands", timeout: 3) { c.e2eCommandBarText == "q" }
          ctx.expectEqual(system.currentLazySearchModel?.highlightedIndex, 0, "the first row highlighted after typing")
          try await close(opener)
        }

        // (Not ⌘L's: the key typed with it would replace the address.)
        if opener != "⌘L" { try await ctx.step("\(opener): typed with the opening key, in one go: the key lands") {
          try await open(opener, typing: "w")
          try await ctx.waitUntil("\(opener): \"w\" in the bar", timeout: 3) { c.e2eCommandBarText == "w" }
          // On a fresh profile the field can complete the letter inline (a site, its remainder selected, which the next
          // key replaces): the typed part is the text before the selection.
          let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
          let typed = (editor.string as NSString).substring(to: min(editor.selectedRange().location, (editor.string as NSString).length))
          ctx.expectEqual(typed, "w", "the field shows it (what was typed, before any inline completion)")
          ctx.expect(CommandBarFieldRegistry.field?.stringValue.hasPrefix("w") == true, "the field's text starts with it",
                     CommandBarFieldRegistry.field?.stringValue ?? "nil")
          try await close(opener)
        } }
      }

      await d.e2eCloseTab(id: pageID)
    }
  }
}
