#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Lazy Search's ⌘⌫ with real keys (it's also a text field shortcut): with text
/// before the caret or selected it deletes as in any field, on any row; only an empty field, or the caret at the very
/// start, gives it to the highlighted row (a page from history leaves it, a saved page leaves Shelves). ⌥⌘⌫
/// is always the row's and keeps the text; ⇧⌘⌫ removes nothing. Two quick ⌥⌫ don't lock ⌥ Replace. The toast's Undo
/// with the bar open. And Tab with real keys.
extension UISuites {
  func addLazySearchKeysTests(_ s: E2ESuite) {
    s.test("lazy search: ⌘⌫ deletes the line on an open page's row, two quick ⌥⌫ lock nothing, selected text goes first",
           timeout: 90, requires: [.shellDriver, .foreground, .commandDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      // Its own page in front (the one an earlier test showed is gone with its workspace).
      let ids = try await ctx.workspace(d, "Lazy keys", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["t"], "tab"))
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.waitUntil("its page in front", timeout: 3) { app.mainPaneTab?.id != nil }
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let stamp = Int(Date().timeIntervalSince1970)
      let openTag = "keysmith\(stamp)"
      let visitTag = "quillon\(stamp)"
      let visit = URL(string: "https://\(visitTag).example/page")!
      let otherTag = "mantlet\(stamp)"
      let other = URL(string: "https://\(otherTag).example/page")!
      // A real top-level domain, so typing its name completes the address inline (".example" isn't one).
      let siteTag = "inkwell\(stamp)"
      let site = URL(string: "https://\(siteTag).com/")!

      // An open page named for the tag, not the one in front (Enter there would go nowhere, so it never leads).
      let front = try ctx.unwrap(app.mainPaneTab?.id, "the page in front")
      let page = try await AccountDataSuites.openPage(ctx, app, URL(string: "data:text/html,<title>\(openTag)</title><p>\(openTag)</p>")!)
      _ = page
      let opened = app.mainPaneTab?.id
      ctx.onCleanup {
        system.env.modals.dismiss()
        if let opened { system.env.context.closeTab(opened, source: .app, stackUndo: false, userInitiated: false, canUndo: false) }
        _ = try? await app.history.remove(urls: [visit, other, site])
      }
      app.goToTab(front)
      // A page from history only: ⌘⌫ removes rows like it.
      try await app.history.recordVisit(.init(url: visit, title: "\(visitTag) page", visitTime: Date()))
      try await app.history.recordVisit(.init(url: other, title: "\(otherTag) page", visitTime: Date()))
      try await app.history.recordVisit(.init(url: site, title: "Ink notes", visitTime: Date()))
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

      // 1b. ⌥⌘⌫ on that row: nothing of the row's to remove, and the typed text stays (⌥⌘⌫ never edits it).
      model = try await open(typing: openTag)
      try await highlightOpenPage(model)
      await E2EInput.press(.delete, modifiers: [.command, .option], in: w)
      await ctx.sleep(0.3)
      ctx.expectEqual(model.searchText, openTag, "⌥⌘⌫ keeps the typed text")
      ctx.expect(opened.flatMap { app.findTab($0) } != nil, "and the open page stays open")
      ctx.expectEqual(removedToasts(), toastsBefore, "and its history stays")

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
      model.togglePin(.here)
      await ctx.sleep(0.5)   // past ⌥'s double-tap window (KeyboardModeState.doubleTapInterval), so the next ⌥ is one tap
      await E2EInput.press(.delete, modifiers: .option, in: w, hold: 0.01, via: .post)
      await E2EInput.press(.delete, modifiers: .option, in: w, hold: 0.01, via: .post)
      try await ctx.waitUntil("the word is gone", timeout: 3) { model.searchText.isEmpty }
      let locked = await ctx.poll(timeout: 0.4) { !model.lockedModifiers.isEmpty }
      ctx.expect(!locked && model.lockedModifiers.isEmpty, "nothing locked (was ⌥ Replace): \(model.lockedModifiers.rawValue)")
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

      @MainActor func highlight(_ url: URL, _ model: LazySearchModel) async throws {
        try await ctx.waitUntil("the page from history", timeout: 5) { model.flatOptions.contains { $0.url == url && $0.isRemovablePage } }
        model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex { $0.url == url && $0.isRemovablePage }, "its row")
        await ctx.sleep(0.2)
      }

      // 4. The caret after the typed text, nothing selected: ⌘⌫ deletes the line, and the page stays in history.
      model = try await open(typing: visitTag)
      try await highlight(visit, model)
      ctx.capture(w, "lazy-search-keys-history-row-typed")
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try? await ctx.waitUntil("⌘⌫ after typed text: the line is gone", timeout: 3) { model.searchText.isEmpty }
      ctx.expectEqual(model.searchText, "", "⌘⌫ after typed text: the line is gone")
      await ctx.sleep(0.3)
      ctx.expect((try? await app.history.item(for: visit)) != nil, "and the page is still in history")

      // 5. The caret at the very start of the typed text: ⌘⌫ removes the highlighted page from history.
      model = try await open(typing: visitTag)
      try await highlight(visit, model)
      let start = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
      start.setSelectedRange(NSRange(location: 0, length: 0))
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try await ctx.waitUntil("⌘⌫ at the start: the row leaves", timeout: 3) { !model.flatOptions.contains { $0.url == visit } }
      ctx.expectEqual(model.searchText, visitTag, "the typed text stays")
      try await ctx.waitUntil("and history", timeout: 3) { (try? await app.history.item(for: visit)) == nil }

      // 6. ⇧⌘⌫ is no row key: the page from history stays, in the bar and in history.
      model = try await open(typing: otherTag)
      try await highlight(other, model)
      let toastsBeforeShift = removedToasts()
      await E2EInput.press(.delete, modifiers: [.command, .shift], in: w)
      await ctx.sleep(0.4)
      // (An earlier toast may have timed out meanwhile: no new one is the check.)
      ctx.expect(removedToasts() <= toastsBeforeShift, "⇧⌘⌫: no Removed from history")
      ctx.expect((try? await app.history.item(for: other)) != nil, "⇧⌘⌫: the page is still in history")

      // 6b. ⌥⌘⌫ with the caret after the typed text: the row's, and the text stays.
      model = try await open(typing: otherTag)
      try await highlight(other, model)
      await E2EInput.press(.delete, modifiers: [.command, .option], in: w)
      try await ctx.waitUntil("⌥⌘⌫: the row leaves", timeout: 3) { !model.flatOptions.contains { $0.url == other } }
      ctx.expectEqual(model.searchText, otherTag, "⌥⌘⌫ keeps the typed text")
      try await ctx.waitUntil("and history", timeout: 3) { (try? await app.history.item(for: other)) == nil }

      // 7. A site's address written in after what's typed, its rest selected (Go to's completion): ⌘⌫ deletes the whole
      // line, what was typed and the completion, and the site stays in history.
      model = try await open(typing: siteTag)
      let field = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
      let typed = (siteTag as NSString).length
      try await ctx.waitUntil("the address written in after what's typed, its rest selected", timeout: 5) {
        field.string.hasPrefix(siteTag) && (field.string as NSString).length > typed
          && field.selectedRange() == NSRange(location: typed, length: (field.string as NSString).length - typed)
      }
      ctx.capture(w, "lazy-search-keys-written-in-completion")
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try? await ctx.waitUntil("⌘⌫ over the completion: the whole line is gone", timeout: 3) { field.string.isEmpty && model.searchText.isEmpty }
      ctx.expectEqual(field.string, "", "⌘⌫ over the completion: the field is empty")
      ctx.expectEqual(model.searchText, "", "and so is the search")
      ctx.expect((try? await app.history.item(for: site)) != nil, "and the site is still in history")
    }

    // ★ Bookmarks: with text typed, ⌘⌫ deletes it and the saved row stays; ⇧⌘⌫ removes nothing; ⌥⌘⌫ takes the row off
    // Shelves and keeps the text; the toast's Undo, clicked, leaves the bar open and the row comes back in it at once (the app's Undo tells the
    // bar it put the page back); with the field empty, ⌘⌫ takes the row off Shelves.
    s.test("lazy search: ⌘⌫ / ⌥⌘⌫ on a saved row in Bookmarks, then the toast's Undo brings it back in the open bar",
           timeout: 60, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let tag = "shelfundo\(Int(Date().timeIntervalSince1970))"
      let saved = URL(string: "https://\(tag).com/")!
      _ = app.library.saveToUnsorted(url: saved, title: "Saved \(tag)")
      ctx.onCleanup {
        system.env.modals.dismiss()
        _ = app.library.removeFromShelves(url: saved)
      }
      system.env.modals.present(.lazySearch(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil))))
      try await ctx.waitUntil("Bookmarks open", timeout: 3) { system.currentLazySearchModel?.filter == .bookmarks(scopeID: nil, path: nil) }
      try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
      let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      @MainActor func listed() -> Bool { model.flatOptions.contains { $0.url == saved && $0.shelfItemID != nil } }
      @MainActor func highlightSaved() async throws {
        try await ctx.waitUntil("the saved row", timeout: 3) { listed() }
        model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex { $0.url == saved && $0.shelfItemID != nil }, "its row")
        await ctx.sleep(0.2)
      }
      // The field empty: ⌘⌫ is the row's. Undo from the toast's action puts it back for the rest.
      try await highlightSaved()
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try await ctx.waitUntil("⌘⌫ with the field empty: the row leaves, and Shelves", timeout: 3) { !listed() && !app.library.isShelved(saved) }
      try await ctx.waitUntil("its toast", timeout: 3) { app.toasts.toasts.contains { $0.title == "Removed from Shelves" } }
      let first = try ctx.unwrap(app.toasts.toasts.first { $0.title == "Removed from Shelves" }, "its toast")
      app.toasts.performAction(id: first.id)
      try await ctx.waitUntil("Undo: back on Shelves and in the bar", timeout: 3) { app.library.isShelved(saved) && listed() }
      app.toasts.dismiss(id: first.id)
      // Typed: ⌘⌫ is the field's.
      await E2EInput.type(tag, in: w)
      try await ctx.waitUntil("typed", timeout: 3) { model.searchText == tag }
      try await highlightSaved()
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try? await ctx.waitUntil("⌘⌫ after typed text: the line is gone", timeout: 3) { model.searchText.isEmpty }
      ctx.expectEqual(model.searchText, "", "⌘⌫ after typed text: the line is gone")
      ctx.expect(app.library.isShelved(saved), "and the page is still on Shelves")
      // Typed again: ⇧⌘⌫ is no row key, the page stays on Shelves.
      await E2EInput.type(tag, in: w)
      try await ctx.waitUntil("typed again", timeout: 3) { model.searchText == tag }
      try await highlightSaved()
      await E2EInput.press(.delete, modifiers: [.command, .shift], in: w)
      await ctx.sleep(0.4)
      ctx.expect(app.library.isShelved(saved), "⇧⌘⌫: the page is still on Shelves")
      // Whatever the field made of the text, the search typed once more: ⌥⌘⌫ is the row's.
      if model.searchText != tag {
        (w.firstResponder as? NSTextView)?.selectAll(nil)
        await E2EInput.type(tag, in: w)
      }
      try await ctx.waitUntil("typed for ⌥⌘⌫", timeout: 3) { model.searchText == tag }
      try await highlightSaved()
      await E2EInput.press(.delete, modifiers: [.command, .option], in: w)
      try await ctx.waitUntil("⌥⌘⌫: the row leaves, and Shelves", timeout: 3) { !listed() && !app.library.isShelved(saved) }
      ctx.expectEqual(model.searchText, tag, "⌥⌘⌫ keeps the typed text")
      try await ctx.waitUntil("the Undo pill", timeout: 3) { E2EViewFrames.frame("toast.action", in: w) != nil }
      var pill = try ctx.unwrap(E2EViewFrames.frame("toast.action", in: w), "the Undo pill")
      await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: w)
      try await ctx.waitUntilStill("the fan-out settles") { Self.toastStack(in: w) ?? w.contentView }   // its own auto-dismiss is 1.5 s
      pill = E2EViewFrames.frame("toast.action", in: w) ?? pill
      await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: w)
      try await ctx.waitUntil("Undo: back on Shelves", timeout: 3) { app.library.isShelved(saved) }
      ctx.expect(system.currentLazySearchModel === model, "clicking the toast leaves the bar open")
      try await ctx.waitUntil("Undo: back in the open bar", timeout: 3) { listed() }
      ctx.capture(w, "lazy-search-shelf-undo")
    }

    // Tab with real keys: a site with no search of its own fills in its
    // address; a site with its own search ("yt") opens that search.
    s.test("lazy search: Tab fills in an address with no search of its own, and yt then Tab searches YouTube",
           timeout: 60, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let tag = "tabfill\(Int(Date().timeIntervalSince1970))"
      // A real top-level domain, so the bar reads it as an address (".example" isn't one).
      let visit = URL(string: "https://\(tag).com/")!
      ctx.onCleanup {
        system.env.modals.dismiss()
        _ = try? await app.history.remove(urls: [visit])
      }
      try await app.history.recordVisit(.init(url: visit, title: "Field notes", visitTime: Date()))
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

      // 1. The site's address shows gray after what's typed; Tab fills it in, and no Site Search opens.
      var model = try await open(typing: tag)
      // Its page's row from history is picked. Not Go to: on a short history (a fresh launch) the site is
      // offered inline and Go to leads with its address already in the field, so nothing is left to show gray.
      @MainActor func isPageRow(_ option: LazySearchOption) -> Bool {
        guard case .historyItem(let url, _, _) = option.action else { return false }
        return url.host() == "\(tag).com"
      }
      try await ctx.waitUntil("its page's row", timeout: 5) { model.flatOptions.contains(where: isPageRow) }
      model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex(where: isPageRow), "its row")
      try await ctx.waitUntil("its address completes in gray", timeout: 5) { !model.ghostText.completion.isEmpty }
      ctx.expect(model.tabTarget == nil, "no tab key on a site with no search of its own")
      // lint: spelling-ok an E2E capture or suite name, which baselines and briefs look up
      ctx.capture(w, "lazy-search-tab-grey-address")
      await E2EInput.press(.tab, in: w)
      try? await ctx.waitUntil("Tab: the address is filled in", timeout: 3) { model.searchText.hasPrefix("\(tag).com") }
      ctx.expect(model.searchText.hasPrefix("\(tag).com"), "Tab: the address is filled in: \(model.searchText)")
      ctx.expect(model.siteSearch == nil, "and no Site Search opened: \(model.siteSearch?.name ?? "")")
      ctx.expect(model.selectedOption.map(isPageRow) == true, "and its page's row is still highlighted")
      ctx.capture(w, "lazy-search-tab-filled-in")

      // 2. "yt", Tab: YouTube's own search, whatever is highlighted.
      model = try await open(typing: "yt")
      await E2EInput.press(.tab, in: w)
      try? await ctx.waitUntil("yt, Tab: YouTube's search", timeout: 3) { model.siteSearch?.name == "YouTube" }
      ctx.expectEqual(model.siteSearch?.name, "YouTube", "yt, Tab: YouTube's search")
      ctx.capture(w, "lazy-search-tab-youtube")
    }

    // A closed page picked from Recent pages comes back where it was: its place in
    // its workspace, shown, and no copy of it opened in the workspace in front. Picks the row as Return does.
    s.test("lazy search: a closed page picked from Recent pages comes back where it was",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      ctx.onCleanup { system.env.modals.dismiss() }
      let one = try await ctx.workspace(d, "Back one", tree: [("a", []), ("b", []), ("c", [])])
      let two = try await ctx.workspace(d, "Back two", tree: [("d", [])])
      let b = try ctx.unwrap(UUID(uuidString: one["b"]), "b's id")
      await d.e2eSelectWorkspace(id: one.ws)
      await d.e2eSelectTab(id: one["b"])
      try await ctx.waitUntil("b shown", timeout: 3) { d.e2eCurrentWorkspaceID() == one.ws && d.e2eActiveTabID() == one["b"] }
      await d.e2eCloseTab(id: one["b"])   // marked as done, with its Undo
      try await ctx.waitUntil("b closed", timeout: 3) { !ctx.order(d, one.ws).contains(one["b"]) }
      await d.e2eSelectWorkspace(id: two.ws)
      await d.e2eSelectTab(id: two["d"])
      try await ctx.waitUntil("d shown, in the other workspace", timeout: 3) {
        d.e2eCurrentWorkspaceID() == two.ws && d.e2eActiveTabID() == two["d"]
      }

      system.env.modals.dismiss()
      system.env.presentLazySearch()
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      @MainActor func row() -> LazySearchOption? {
        model.flatOptions.first { if case .tab(let id, _) = $0.action { return id == b } else { return false } }
      }
      try await ctx.waitUntil("b's row under Recent pages", timeout: 5) { row() != nil }
      model.perform(try ctx.unwrap(row(), "its row"))
      try await ctx.waitUntil("b shown again, in its workspace", timeout: 3) {
        d.e2eCurrentWorkspaceID() == one.ws && d.e2eActiveTabID() == one["b"]
      }
      ctx.expectEqual(ctx.order(d, one.ws), one.order, "where it was, between a and c")
      ctx.expectEqual(ctx.order(d, two.ws), [two["d"]], "no copy of it opened in the workspace that was in front")
      try await ctx.waitUntil("the bar closed", timeout: 3) { system.currentLazySearchModel == nil }
    }

    // ⇧⌘K (Command line under "Always the website"): ⇧ is still down as the bar opens. The bar is the plain one while it's
    // held, held on past the long-press, and let go; ⇧ pressed again turns on Side Page. Modifier changes go through the
    // keyboard pipeline as a real flagsChanged does; the key itself is the command it runs.
    s.test("lazy search: ⇧ held from ⇧⌘K doesn't turn on Side Page; pressed again it does",
           timeout: 30, requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      @MainActor func flags(_ flags: ShortcutModifiers) {
        system.pipeline.handleFlagsChanged(flags, timestamp: ProcessInfo.processInfo.systemUptime)
      }
      ctx.onCleanup {
        flags([])
        system.env.modals.dismiss()
      }
      system.env.modals.dismiss()
      try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
      flags(.command)
      flags([.command, .shift])
      system.env.run(.lazySearchCommands)
      try await ctx.waitUntil("Command line open", timeout: 3) { system.currentLazySearchModel?.filter == .command }
      let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      await ctx.sleep(0.3)
      ctx.capture(w, "lazy-search-command-line-shift-held")
      ctx.expect(!model.openInSide, "⇧ held from ⇧⌘K: not Side Page")
      flags(.shift)
      await ctx.sleep(system.env.timing.modifierLongPress + 0.3)
      ctx.expect(!model.openInSide, "⌘ let go, ⇧ held on: still not Side Page")
      ctx.expect(model.lockedModifiers.isEmpty, "⇧ held past the long-press locks nothing: \(model.lockedModifiers.rawValue)")
      flags([])
      await ctx.sleep(system.env.timing.modifierDoubleTap + 0.1)
      ctx.expect(!model.openInSide, "⇧ let go: nothing changes")
      flags(.shift)
      try await ctx.waitUntil("⇧ pressed again: Side Page", timeout: 2) { model.openInSide }
      await ctx.sleep(0.2)
      ctx.capture(w, "lazy-search-command-line-shift-pressed-again")
      flags([])
      ctx.expect(model.lockedModifiers.isEmpty, "a plain press locks nothing")
    }
  }
}
