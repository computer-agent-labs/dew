import AppKit
import DewCore

/// Lazy Search's ⌘⌫ with real keys (found 2026-11-13): on an open page's row (the one offering ⌘ Duplicate) it deletes
/// the typed line, as in any field, and leaves the page's history alone; two quick ⌥⌫ don't lock ⌥ Replace; with the
/// text selected, ⌘⌫ deletes the text, not the highlighted page from history.
extension UISuites {
  func addLazySearchKeysTests(_ s: E2ESuite) {
    s.test("lazy search: ⌘⌫ deletes the line on an open page's row, two quick ⌥⌫ lock nothing, selected text goes first",
           timeout: 90, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let stamp = Int(Date().timeIntervalSince1970)
      let openTag = "keysmith\(stamp)"
      let visitTag = "quillon\(stamp)"
      let visit = URL(string: "https://\(visitTag).example/page")!

      // An open page named for the tag, not the one in front (Enter there would go nowhere, so it never leads).
      let front = try ctx.unwrap(app.mainPaneTab?.id, "the page in front")
      let page = try await AccountDataSuites.openPage(ctx, app, URL(string: "data:text/html,<title>\(openTag)</title><p>\(openTag)</p>")!)
      _ = page
      let opened = app.mainPaneTab?.id
      ctx.onCleanup {
        system.env.modals.dismiss()
        if let opened { system.env.context.closeTab(opened, source: .app, stackUndo: false, userInitiated: false, canUndo: false) }
        _ = try? await app.history.remove(urls: [visit])
      }
      app.goToTab(front)
      // A page from history only: ⌘⌫ removes rows like it.
      try await app.history.recordVisit(.init(url: visit, title: "\(visitTag) page", visitTime: Date()))
      await app.historyIndex.reload(from: app.history)

      @MainActor func open(typing text: String) async throws -> LazySearchModel {
        system.env.modals.dismiss()
        try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
        system.env.presentLazySearch()
        try await ctx.waitUntil("command bar open", timeout: 3) { system.currentLazySearchModel != nil }
        try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
        let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
        await E2EInput.type(text, in: w)
        try await ctx.waitUntil("typed \(text)", timeout: 3) { model.searchText == text }
        return model
      }
      @MainActor func highlightOpenPage(_ model: LazySearchModel) async throws {
        try await ctx.waitUntil("the open page's row, with ⌘ Duplicate", timeout: 5) {
          model.flatOptions.contains { $0.title.contains(openTag) && $0.secondaryAction == .duplicate }
        }
        model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex { $0.title.contains(openTag) && $0.secondaryAction == .duplicate },
                                                "the open page's row")
        await ctx.sleep(0.2)
      }
      @MainActor func removedToasts() -> Int { app.toasts.toasts.filter { $0.title == "Removed from history" }.count }
      let toastsBefore = removedToasts()

      // 1. ⌘⌫ on the open page's row deletes what was typed, in one go.
      var model = try await open(typing: openTag)
      try await highlightOpenPage(model)
      ctx.capture(w, "lazy-search-keys-open-page-row")
      await E2EInput.press(.delete, modifiers: .command, in: w)
      // (Not fatal: the steps below report too.)
      try? await ctx.waitUntil("⌘⌫: the line is gone", timeout: 3) { model.searchText.isEmpty }
      ctx.expectEqual(model.searchText, "", "⌘⌫: the line is gone")
      await ctx.sleep(0.3)
      ctx.expectEqual(removedToasts(), toastsBefore, "the open page's history stays: no Removed from history")

      // 2. Two quick ⌥⌫, a word each (⌥ let go and pressed again at once): ⌥ Replace doesn't lock.
      model = try await open(typing: openTag)
      try await highlightOpenPage(model)
      // The control: the same ⌥ events with no key between, a double-tap, do lock it (so this step can fail). Posted, as
      // a keyboard's: the keyboard monitor only sees events from the queue (sent ones go straight to the window).
      let option = E2EInput.modifierKeyCodes.first { $0.0 == .option }!.1
      for flags: NSEvent.ModifierFlags in [.option, [], .option, []] {
        if let e = E2EInput.flagsChanged(flags, keyCode: option, in: w) { E2EInput.dispatch(e, via: .post) }
      }
      try await ctx.waitUntil("a ⌥ double-tap locks ⌥ Replace", timeout: 3) { model.lockedModifiers.contains(.here) }
      model.toggleLock(.here)
      await ctx.sleep(0.5)
      await E2EInput.press(.delete, modifiers: .option, in: w, hold: 0.01, via: .post)
      await E2EInput.press(.delete, modifiers: .option, in: w, hold: 0.01, via: .post)
      await ctx.sleep(0.4)
      ctx.expectEqual(model.searchText, "", "the word is gone")
      ctx.expect(model.lockedModifiers.isEmpty, "nothing locked (was ⌥ Replace): \(model.lockedModifiers.rawValue)")
      ctx.capture(w, "lazy-search-keys-two-quick")

      // 3. With the text selected, ⌘⌫ deletes it, even on a page from history (whose row ⌘⌫ removes otherwise).
      model = try await open(typing: visitTag)
      try await ctx.waitUntil("the page from history", timeout: 5) { model.flatOptions.contains { $0.url == visit && $0.isRemovablePage } }
      model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex { $0.url == visit && $0.isRemovablePage }, "its row")
      await ctx.sleep(0.2)
      let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
      editor.selectAll(nil)
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try await ctx.waitUntil("⌘⌫ with the text selected: the text is gone", timeout: 3) { model.searchText.isEmpty }
      ctx.expect((try? await app.history.item(for: visit)) != nil, "and the page is still in history")

      // 4. With nothing selected, ⌘⌫ on that row removes it from history, as before.
      model = try await open(typing: visitTag)
      try await ctx.waitUntil("the page from history again", timeout: 5) { model.flatOptions.contains { $0.url == visit && $0.isRemovablePage } }
      model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex { $0.url == visit && $0.isRemovablePage }, "its row")
      await ctx.sleep(0.2)
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try await ctx.waitUntil("⌘⌫: the row leaves", timeout: 3) { !model.flatOptions.contains { $0.url == visit } }
      ctx.expectEqual(model.searchText, visitTag, "the typed text stays")
      try await ctx.waitUntil("and history", timeout: 3) { (try? await app.history.item(for: visit)) == nil }
    }
  }
}
