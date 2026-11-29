#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Lazy Search's ⌘⌫ with real keys (found 2026-11-13): on an open page's row (the one offering ⌘ Duplicate) it deletes
/// the typed line, as in any field, and leaves the page's history alone; two quick ⌥⌫ don't lock ⌥ Replace; with the
/// text selected, ⌘⌫ deletes the text, not the highlighted page from history. ⌘⌫ on a saved row in Bookmarks
/// and the toast's Undo with the bar open. And Tab with real keys.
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

    // ★ Bookmarks: ⌘⌫ takes a saved row off Shelves; the toast's Undo, clicked, leaves the bar open and the row comes
    // back in it at once (the app's Undo tells the bar it put the page back).
    s.test("lazy search: ⌘⌫ on a saved row in Bookmarks, then the toast's Undo brings it back in the open bar",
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
      try await ctx.waitUntil("the saved row", timeout: 3) { listed() }
      model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex { $0.url == saved && $0.shelfItemID != nil }, "its row")
      await ctx.sleep(0.2)
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try await ctx.waitUntil("⌘⌫: the row leaves, and Shelves", timeout: 3) { !listed() && !app.library.isShelved(saved) }
      try await ctx.waitUntil("the Undo pill", timeout: 3) { E2EViewFrames.frame("toast.action", in: w) != nil }
      var pill = try ctx.unwrap(E2EViewFrames.frame("toast.action", in: w), "the Undo pill")
      await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: w)
      await ctx.sleep(0.4)   // the fan-out settles (the toast's own auto-dismiss is 1.5 s)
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

      // 1. The site's address shows grey after what's typed; Tab fills it in, and no Site Search opens.
      var model = try await open(typing: tag)
      // Its page's row from history is picked. Not Go to: on a short history (a fresh launch) the site is
      // offered inline and Go to leads with its address already in the field, so nothing is left to show grey.
      @MainActor func isPageRow(_ option: LazySearchOption) -> Bool {
        guard case .historyItem(let url, _, _) = option.action else { return false }
        return url.host() == "\(tag).com"
      }
      try await ctx.waitUntil("its page's row", timeout: 5) { model.flatOptions.contains(where: isPageRow) }
      model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex(where: isPageRow), "its row")
      try await ctx.waitUntil("its address completes in grey", timeout: 5) { !model.ghostText.completion.isEmpty }
      ctx.expect(model.tabTarget == nil, "no tab key on a site with no search of its own")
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
  }
}
