import AppKit
import DewCore

/// Mini windows need a ⌘F as well, and Peek. ⌘F (a real posted key, the page holding the keyboard) opens the
/// find bar over the top of the mini-window's page and of a Peek's page, its field typed into, and finds on that page
/// only (not the main window's page, nor the page under the Peek). Esc closes the bar; in a Peek a second Esc closes
/// the Peek. Edit › Find… finds in the key mini-window's page too.
extension UISuites {
  func addFindBarElsewhereTests(_ s: E2ESuite) {
    s.test("find bar: ⌘F in a mini-window and in a Peek finds on that page; Esc closes the bar, then the Peek",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Find elsewhere", tree: [("main", []), ("mini", [])],
                                      urls: [try ctx.fixture("/popup/links.html"), try ctx.fixture("/popup/child.html")])
      let (mainID, miniID) = (t["main"], t["mini"])
      @MainActor func tab(_ id: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "tab \(id)")
      }
      let mainTab = try tab(mainID), miniTab = try tab(miniID)
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        for tab in [mainTab, miniTab] { tab.liveState.isFinding = false; tab.liveState.findQuery = "" }
        mainTab.locked = false
        if case .popup(let handle, _)? = app.modals.current { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
        app.effects.miniWindows.close(tabID: miniTab.id)
      }
      system.env.setMappingMode(.modern)
      // Each bar opens on the system-wide Find pasteboard's words and searches them, and the engine doesn't answer the
      // same search again: the mini-window's words left there by an earlier run (one that stopped before the Peek's)
      // would make its typed search go unanswered. Words on neither page to start from; the user's back after.
      let findPasteboard = NSPasteboard(name: .find)
      let savedFind = findPasteboard.string(forType: .string)
      ctx.log("the Find pasteboard held \(savedFind == nil ? "nothing" : savedFind == "child page" ? "the mini-window's words" : savedFind == "child" ? "the Peek's words" : "other words")")
      findPasteboard.clearContents()
      findPasteboard.setString("dew e2e words on neither page", forType: .string)
      ctx.onCleanup {
        findPasteboard.clearContents()
        if let savedFind { findPasteboard.setString(savedFind, forType: .string) }
      }

      @MainActor func fieldFocused(in window: NSWindow) -> Bool {
        (window.firstResponder as? NSTextView).map { ($0.delegate as? NSTextField) != nil } ?? false
      }
      /// The bar spans the top of `page` (window coordinates).
      @MainActor func expectBarOnTop(of page: NSRect, in window: NSWindow, _ label: String) throws {
        let bar = try ctx.unwrap(E2EViewFrames.frame("findBar", in: window), "\(label): the find bar's frame")
        ctx.expect(abs(bar.maxY - page.maxY) < 2 && abs(bar.minX - page.minX) < 2 && abs(bar.width - page.width) < 2,
                   "\(label): the bar is across the top of the page", "bar \(bar) page \(page)")
      }

      // 1. Mini-window: its page clicked (the page has the keyboard and ⌘F first), ⌘F, type.
      try await ctx.clickRow(d, w, miniID)
      let miniBrowser = try await ctx.readyBrowser(d, w, miniID)
      await d.e2eOpenMiniWindow(tabID: miniID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: miniID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: miniID), "mini-window")
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("its page is in the mini-window", timeout: 3) { miniBrowser.view.window === mini }
      let miniPage = miniBrowser.view.convert(miniBrowser.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: miniPage.midX, y: miniPage.midY - 60), in: mini)
      try await ctx.waitUntil("the mini-window's page has the keyboard", timeout: 3) { system.resolver.snapshot(for: mini).isWebContent }
      await E2EInput.press("f", modifiers: .command, in: mini)
      try await ctx.waitUntil("⌘F: the mini-window's page is finding", timeout: 3) { miniTab.liveState.isFinding }
      try await ctx.waitUntil("⌘F: its field has the keyboard", timeout: 3) { fieldFocused(in: mini) }
      await ctx.sleep(0.4)
      try expectBarOnTop(of: miniPage, in: mini, "mini-window")
      ctx.expect(!mainTab.liveState.isFinding, "mini-window: not the main window's page")
      // The bar opened on the Find pasteboard's query and searched it: start from an empty field and no count.
      miniTab.liveState.findQuery = ""
      miniTab.liveState.findResult = nil
      await E2EInput.type("child page", in: mini)
      try await ctx.waitUntil("mini-window: found on its page", timeout: 4) { (miniTab.liveState.findResult?.matchCount ?? 0) >= 1 }
      ctx.capture(mini, "find-mini-window")
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("Esc: the mini-window's bar closes", timeout: 3) { !miniTab.liveState.isFinding }
      ctx.expect(d.e2eMiniWindow(tabID: miniID) != nil, "Esc: the mini-window stays")
      // Edit › Find… with the mini-window key: its page's bar again.
      delegate.findInPage(nil)
      ctx.expect(miniTab.liveState.isFinding && !mainTab.liveState.isFinding, "Edit › Find…: the key mini-window's page")
      miniTab.liveState.isFinding = false
      app.effects.miniWindows.close(tabID: miniTab.id)
      try await ctx.waitUntil("mini-window closed", timeout: 3) { d.e2eMiniWindow(tabID: miniID) == nil }

      // 2. Peek: a locked page's target=_blank link.
      try await ctx.env.ensureForeground(w)
      try await ctx.clickRow(d, w, mainID)
      let b = try await ctx.readyBrowser(d, w, mainID)
      mainTab.locked = true
      mainTab.lockedURL = mainTab.url
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
      try await ctx.waitUntil("Peek shows", timeout: 6) { peek() != nil }
      let p = try ctx.unwrap(peek(), "peek")
      try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
      try await ctx.waitUntil("it opened like an eye", timeout: 3) { p.view.superview?.layer?.mask == nil }
      let find = try ctx.unwrap(app.runtime.peekFind(for: p), "the Peek's find")
      let card = p.view.convert(p.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: card.midX, y: card.midY - 60), in: w)
      // As in the mini-window: ⌘F once the click has given the page the keyboard. A page taking it after the bar opened
      // (a busy Mac) took it from the bar's field.
      try await ctx.waitUntil("the Peek's page has the keyboard", timeout: 3) {
        (w.firstResponder as? NSView)?.isDescendant(of: p.view) == true
      }
      ctx.expect(peek() != nil, "a click in the Peek's page keeps it")
      await E2EInput.press("f", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘F: the Peek is finding", timeout: 3) { find.isFinding }
      let focused = await ctx.poll(timeout: 3) { fieldFocused(in: w) }
      let holder = (w.firstResponder as? NSView).map { "\(type(of: $0))\($0.isDescendant(of: p.view) ? " in the Peek's page" : "")" }
      try ctx.require(focused, "⌘F: its field has the keyboard", "the keyboard is with \(holder ?? "no view"), window key \(w.isKeyWindow)")
      await ctx.sleep(0.4)
      try expectBarOnTop(of: card, in: w, "Peek")
      ctx.expect(!mainTab.liveState.isFinding, "Peek: not the page under it")
      // Not the mini-window's words: the bar opened on them (the Find pasteboard's) and searched them, and the engine
      // doesn't answer the same search again.
      find.findQuery = ""
      find.findResult = nil
      await E2EInput.type("child", in: w)
      try await ctx.waitUntil("Peek: found on its page", timeout: 4) { (find.findResult?.matchCount ?? 0) >= 1 }
      ctx.expect(mainTab.liveState.findResult == nil, "Peek: the page under it has no results (it has no “Child page”)")
      ctx.capture(w, "find-peek")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc: the Peek's bar closes", timeout: 3) { !find.isFinding }
      await ctx.sleep(0.3)
      ctx.expect(peek() != nil, "Esc in the find field: the Peek stays")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("a second Esc closes the Peek", timeout: 3) { peek() == nil }
      ctx.expect(app.runtime.peekFind(for: p) == nil, "a closed Peek's find is gone")
    }
  }
}
