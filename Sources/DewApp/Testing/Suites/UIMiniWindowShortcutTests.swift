#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found: "Mark as done" (D, ⌘W) did nothing in a mini-window. The key mini-window's page is the one the
/// mini-window mapping's commands act on: D, ⌘D and ⌘W mark it done — the window closes, the page
/// leaves the tree. Keys are real posted events delivered to the mini-window. The main window's page has a field being
/// typed in, which must not make the mini-window's keys count as typing.
extension UISuites {
  func addMiniWindowShortcutTests(_ s: E2ESuite) {
    s.test("mini-window: D and ⌘W mark the popped-out page as done (fresh window, page clicked, link from another app)",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let page = try ctx.fixture("/tab", ["n": "61"])
      let t = try await ctx.workspace(d, "Mini keys", tree: [("typing", []), ("1", []), ("2", []), ("3", []), ("4", [])],
                                      urls: [try ctx.fixture("/focus/editable.html")] + Array(repeating: page, count: 4))
      let typing = t["typing"]
      try await ctx.clickRow(d, w, typing)
      let main = try await ctx.readyBrowser(d, w, typing)

      /// Back on the main window's page with its field focused (typing there).
      @MainActor func focusMainField() async throws {
        try await ctx.clickRow(d, w, typing)
        try await ctx.waitUntil("the typing page is shown", timeout: 3) { ctx.isDisplayed(d, w, typing) }
        try await ctx.env.ensureForeground(w)
        await E2EInput.click(at: try await ctx.windowPoint(for: "#text", handle: main), in: w)
        try await ctx.waitUntil("the main page's field is focused", timeout: 4) { main.state.isEditableFocused }
      }

      @MainActor func logFocus(_ label: String, _ mini: NSWindow) {
        let snapshot = commands.resolver.snapshot(for: mini)
        ctx.log("\(label): \(snapshot); mapping \(String(describing: commands.env.strictMappingState(snapshot))); "
                + "first responder \(mini.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"); "
                + "app active \(NSApp.isActive), key window \(NSApp.keyWindow.map { $0 === mini ? "mini" : $0 === w ? "main" : "other" } ?? "none")")
      }

      /// Presses `key` in the mini-window showing `id` and waits for its page to be marked done.
      @MainActor func expectDone(_ label: String, _ id: String, _ mini: NSWindow, _ key: Character, _ modifiers: NSEvent.ModifierFlags) async throws {
        logFocus(label, mini)
        await E2EInput.press(key, modifiers: modifiers, in: mini)
        let done = await ctx.poll(timeout: 3) { d.e2eMiniWindow(tabID: id) == nil && ctx.tab(d, id) == nil }
        ctx.expect(done, "\(label): the page is marked done (its mini-window closes)")
        if !done, let tabID = UUID(uuidString: id) {
          app.effects.miniWindows.close(tabID: tabID)
          if let tab = app.findTab(tabID) { app.actions.removeTab(tab, canUndo: false) }
        }
        ctx.expect(ctx.tab(d, typing) != nil, "\(label): the main window's page stays")
      }

      // 1–2. Popped out from the sidebar: the fresh mini-window is key, nothing clicked in it.
      // 3–4. The same with its page clicked (the page holds the keyboard focus).
      for (n, name, key, modifiers, click) in [("1", "D", Character("d"), NSEvent.ModifierFlags(), false),
                                               ("2", "⌘W", Character("w"), .command, false),
                                               ("3", "D, page clicked", Character("d"), [], true),
                                               ("4", "⌘W, page clicked", Character("w"), .command, true)] {
        let id = t[n]
        let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
        try await ctx.clickRow(d, w, id)
        let b = try await ctx.readyBrowser(d, w, id)
        try await focusMainField()
        await d.e2eOpenMiniWindow(tabID: id)
        try await ctx.waitUntil("\(name): mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
        ctx.onCleanup { if d.e2eMiniWindow(tabID: id) != nil { app.effects.miniWindows.close(tabID: tabID) } }
        try await ctx.env.ensureForeground(mini)
        try await ctx.waitUntil("\(name): page shown in the mini-window", timeout: 3) { b.view.window === mini }
        // Each path is the one meant: the window itself holds the keyboard (shortcuts run at once), or the page does
        // (reserved ⌘W runs before it).
        if click {
          let card = b.view.convert(b.view.bounds, to: nil)
          await E2EInput.click(at: NSPoint(x: card.midX, y: card.midY), in: mini)
          try await ctx.waitUntil("\(name): the page holds the keyboard", timeout: 3) { commands.resolver.snapshot(for: mini).isWebContent }
        } else {
          ctx.expectEqual(commands.resolver.snapshot(for: mini).responder, .window, "\(name): the mini-window holds the keyboard")
        }
        ctx.expect(main.state.isEditableFocused, "\(name): the main page's field is still focused")
        try await expectDone(name, id, mini, key, modifiers)
      }

      // 5–6. A link from another app opens in its own mini-window.
      for (name, key, modifiers) in [("link from another app, D", Character("d"), NSEvent.ModifierFlags()),
                                     ("link from another app, ⌘W", Character("w"), .command)] {
        try await focusMainField()
        let url = try ctx.fixture("/tab", ["n": "62", "via": "external-\(UUID().uuidString.prefix(8))"])
        if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library).closePopOut {
          try ctx.skip("this profile opens links from other apps in the main window")
        }
        delegate.open(url)
        try await ctx.waitUntil("\(name): the link's mini-window is open", timeout: 3) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "the link's page")
        let id = tab.id.uuidString
        ctx.onCleanup { if ctx.tab(d, id) != nil { app.actions.removeTab(tab, canUndo: false) } }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
        try await ctx.env.ensureForeground(mini)
        try await expectDone(name, id, mini, key, modifiers)
      }
      ctx.checkTree(d, "after marking mini-windows done")
    }

    // ⇧⌘T did nothing while a link's mini-window had the keyboard. It reopens the page closed last where it was, as from
    // the browser window, which comes forward with it; the link's page stays in its mini-window. With nothing left to
    // reopen it does nothing, and the mini-window keeps the keyboard.
    s.test("mini-window: ⇧⌘T in a link's mini-window reopens the page closed last where it was",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini reopen", tree: [("closed", []), ("stays", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
      let closed = try ctx.unwrap(UUID(uuidString: t["closed"]).flatMap(app.findTab), "the page to close")
      await d.e2eSelectTab(id: t["closed"])
      app.undoStack.removeAll { _ in true }
      app.actions.removeTab(closed)
      try ctx.require(closed.liveState.pendingDeletion, "the page is marked as done")

      let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "63", "via": LinkMiniWindow.via()]))
      try await ctx.env.ensureForeground(m.mini)
      ctx.expectEqual(m.pressReopen(), .consume, "Dew takes ⇧⌘T in the mini-window")
      try await ctx.waitUntil("the closed page is back where it was, shown in the browser window", timeout: 3) {
        !closed.liveState.pendingDeletion && closed.workspace === home && app.currentWorkspace === home
          && app.displayedPrimaryTab === closed
      }
      ctx.expect(m.stillOpen, "the link's page stays in its mini-window")
      try await ctx.waitUntil("the browser window comes forward with the keyboard", timeout: 3) { NSApp.keyWindow === w }

      // Nothing left to reopen: nothing happens, and the mini-window keeps the keyboard.
      try await ctx.env.ensureForeground(m.mini)
      _ = m.pressReopen()
      await ctx.sleep(0.4)
      ctx.expect(app.undoStack.actions.isEmpty && m.stillOpen, "nothing else changed")
      ctx.expect(NSApp.keyWindow === m.mini, "the mini-window keeps the keyboard")
    }

    // ⌘T while a link's mini-window has the keyboard opens a New Page in the browser window, which comes forward with the
    // caret in the page's search, once however long it's held. From the mini-window again, that New Page is kept.
    s.test("mini-window: ⌘T in a link's mini-window opens a New Page in the browser window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini new page", tree: [("shown", []), ("other", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
      await d.e2eSelectTab(id: t["shown"])
      ctx.onCleanup { app.commandSystem?.env.modals.dismiss() }
      let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "65", "via": LinkMiniWindow.via()]))
      let address = m.link.url
      var newPage: BrowserTab?
      for round in ["the first ⌘T", "⌘T with the New Page there"] {
        try await ctx.env.ensureForeground(m.mini)
        try await ctx.waitUntil("\(round): the mini-window has the keyboard", timeout: 3) { NSApp.keyWindow === m.mini }
        ctx.expectEqual(m.pressNewPage(), .consume, "\(round): Dew takes it in the mini-window")
        try await ctx.waitUntil("\(round): the browser window comes forward, the caret in its New Page's search", timeout: 3) {
          NSApp.keyWindow === w && app.currentWorkspace === home && app.displayedPrimaryTab?.isFreshNewPage == true
            && w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        ctx.expectEqual(home.tabs.filter(\.isFreshNewPage).count, 1, "\(round): one New Page")
        ctx.expect(newPage == nil || newPage === app.displayedPrimaryTab, "\(round): the same New Page")
        newPage = app.displayedPrimaryTab
        ctx.expect(m.stillOpen && m.mini.isVisible && m.link.url == address, "\(round): the mini-window stays, its page untouched")
      }
    }

    // What's typed right behind ⌘T there, before Dew has read ⌘T: macOS addressed those keys to the mini-window too, where D
    // and B are Dew's own keys (done, Save page) and the rest the page's. All of it goes in the New Page's search, also with the browser window coming out of the
    // Dock.
    for minimized in [false, true] {
      s.test("mini-window: ⌘T in a link's mini-window\(minimized ? ", the browser window minimized," : "") has what's typed right behind it in the New Page's search",
             requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "the command environment")
        let t = try await ctx.workspace(d, "Mini new page typing", tree: [("shown", [])])
        let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
        await d.e2eSelectTab(id: t["shown"])
        let mode = env.shortcuts.mappingMode
        ctx.onCleanup { env.modals.dismiss(); env.setMappingMode(mode) }
        env.setMappingMode(.modern)
        let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "67", "via": LinkMiniWindow.via()]))
        try await ctx.waitUntil("the link's page shows in it", timeout: 10) {
          d.e2eBrowser(tabID: m.link.id.uuidString).map { $0.view.window === m.mini && !$0.state.isLoading } == true
        }
        let page = try ctx.unwrap(d.e2eBrowser(tabID: m.link.id.uuidString), "the link's page")
        try await ctx.waitForJS(page, "window.__ready === true", timeout: 10)
        // (Not ⌘ itself, pressed before T: the page's as ever.)
        _ = try await ctx.js(page, "(window.__keys = '', document.addEventListener('keydown', e => { if (e.key.length === 1) window.__keys += e.key }, true), true)")
        if minimized {
          ctx.guardWindow = m.mini
          ctx.onCleanup { if w.isMiniaturized { w.deminiaturize(nil) } }
          w.miniaturize(nil)
          try await ctx.waitUntil("the browser window is in the Dock", timeout: 5) { w.isMiniaturized }
        }
        try await ctx.env.ensureForeground(m.mini)
        try await ctx.waitUntil("the mini-window has the keyboard", timeout: 3) { NSApp.keyWindow === m.mini }

        let text = "dbxdb", saved = app.library.shelfItems.count
        let keys = CommandTrackSuites.keyEvents("t", modifiers: .command, in: m.mini)
          + text.flatMap { CommandTrackSuites.keyEvents($0, in: m.mini) }
        for key in keys { NSApp.postEvent(key, atStart: false) }
        if minimized { ctx.guardWindow = nil }
        try await ctx.waitUntil("the browser window comes forward on its New Page", timeout: 5) {
          NSApp.keyWindow === w && app.displayedPrimaryTab?.isNewPage == true
        }
        _ = await ctx.poll(timeout: 3) { env.currentLazySearchModel()?.searchText == text }
        ctx.expectEqual(env.currentLazySearchModel()?.searchText, text, "all that was typed, in order")
        ctx.expect(m.stillOpen && !m.link.liveState.pendingDeletion, "none of it ran in the mini-window: its page isn't done")
        ctx.expectEqual(app.library.shelfItems.count, saved, "nor saved")
        ctx.expectEqual(try await ctx.js(page, "window.__keys"), .string(""), "its page got none of it")
        ctx.expectEqual(home.tabs.filter(\.isNewPage).count, 1, "one New Page")
      }
    }

    // Esc on that New Page goes back to the mini-window, in front with the keyboard, as Esc on Settings opened from there
    // does; also an Esc typed right behind ⌘T, which macOS addressed to the mini-window. Not once the browser window lost
    // the keyboard meanwhile.
    s.test("mini-window: ⌘T in a link's mini-window, then Esc goes back to the mini-window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "the command environment")
      let t = try await ctx.workspace(d, "Mini new page esc", tree: [("shown", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
      await d.e2eSelectTab(id: t["shown"])
      let mode = env.shortcuts.mappingMode
      ctx.onCleanup { env.modals.dismiss(); env.setMappingMode(mode) }
      let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "68", "via": LinkMiniWindow.via()]))
      @MainActor func post(_ events: [NSEvent]) { for event in events { NSApp.postEvent(event, atStart: false) } }
      @MainActor func place(_ window: NSWindow) -> Int { NSApp.orderedWindows.firstIndex(of: window) ?? .max }
      @MainActor func miniKey() async throws {
        try await ctx.env.ensureForeground(m.mini)
        try await ctx.waitUntil("the mini-window has the keyboard", timeout: 3) { NSApp.keyWindow === m.mini }
      }
      @MainActor func newPageUp() -> Bool {
        NSApp.keyWindow === w && app.displayedPrimaryTab?.isFreshNewPage == true
          && w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      @MainActor func expectBack(_ what: String) async {
        _ = await ctx.poll(timeout: 3) { NSApp.keyWindow === m.mini && home.tabs.contains(where: \.isNewPage) == false }
        // Nothing brings the browser window forward again.
        await ctx.sleep(0.4)
        ctx.expect(NSApp.keyWindow === m.mini && place(m.mini) < place(w), "\(what): the mini-window in front with the keyboard")
        ctx.expect(!home.tabs.contains(where: \.isNewPage) && app.displayedPrimaryTab?.id.uuidString == t["shown"],
                   "\(what): the New Page given up, the page before it back")
        ctx.expect(m.stillOpen && !m.link.liveState.pendingDeletion, "\(what): the link's page untouched")
      }
      for mode in [ShortcutMappingMode.classic, .modern] {
        env.setMappingMode(mode)
        try await miniKey()
        post(CommandTrackSuites.keyEvents("t", modifiers: .command, in: m.mini))
        try await ctx.waitUntil("\(mode): the New Page's search has the caret", timeout: 3) { newPageUp() }
        await E2EInput.press(.escape, in: w)
        await expectBack("\(mode), Esc")
        env.modals.dismiss()

        try await miniKey()
        post(CommandTrackSuites.keyEvents("t", modifiers: .command, in: m.mini) + CommandTrackSuites.keyEvents(.escape, in: m.mini))
        await expectBack("\(mode), Esc typed right behind ⌘T")
        env.modals.dismiss()
      }

      try await miniKey()
      post(CommandTrackSuites.keyEvents("t", modifiers: .command, in: m.mini))
      try await ctx.waitUntil("the New Page again", timeout: 3) { newPageUp() }
      try await miniKey()
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("back in the browser window", timeout: 3) { w.isKeyWindow && env.modals.modal != nil }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc leaves the New Page", timeout: 3) { env.modals.modal == nil }
      _ = await ctx.poll(timeout: 0.4) { !w.isKeyWindow }
      ctx.expect(w.isKeyWindow && place(w) < place(m.mini), "after leaving and coming back: the browser window keeps the keyboard")
    }

    // The same right behind Command Line's key (the page has it first, then Dew's menu runs it) and Settings' key, in both
    // styles: D would close the link's page. The command bar gets the letters. Settings' search may not have the caret in
    // time for them (logged only); no page gets them either way. Esc still goes back to the mini-window.
    for mode in [ShortcutMappingMode.classic, .modern] {
      s.test("mini-window: what's typed right behind Command Line's or Settings' key in a link's mini-window goes to the browser window (\(mode))",
             requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "the command environment")
        let t = try await ctx.workspace(d, "Mini typed behind", tree: [("shown", [])])
        await d.e2eSelectTab(id: t["shown"])
        let before = env.shortcuts.mappingMode
        ctx.onCleanup { env.modals.dismiss(); env.setMappingMode(before) }
        env.setMappingMode(mode)
        // (Classic's default leaves ⌘K to the page: Command Line is on ⇧⌘K there.)
        let commandLine: NSEvent.ModifierFlags = mode == .classic ? [.command, .shift] : .command
        let noteKeys = "(window.__keys = '', document.addEventListener('keydown', e => { if (e.key.length === 1 && !e.metaKey) window.__keys += e.key }, true), true)"
        let behind = try await ctx.readyBrowser(d, w, t["shown"])
        _ = try await ctx.js(behind, noteKeys)
        for (key, name) in [("k", "Command Line"), (",", "Settings")] as [(Character, String)] {
          let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "69", "via": LinkMiniWindow.via()]))
          try await ctx.waitUntil("\(name): the link's page shows", timeout: 10) {
            d.e2eBrowser(tabID: m.link.id.uuidString).map { $0.view.window === m.mini && !$0.state.isLoading } == true
          }
          let page = try ctx.unwrap(d.e2eBrowser(tabID: m.link.id.uuidString), "\(name): the link's page")
          try await ctx.waitForJS(page, "window.__ready === true", timeout: 10)
          _ = try await ctx.js(page, noteKeys)
          try await ctx.env.ensureForeground(m.mini)
          try await ctx.waitUntil("\(name): the mini-window has the keyboard", timeout: 3) { NSApp.keyWindow === m.mini }

          let text = "dbxdb", saved = app.library.shelfItems.count
          let keys = CommandTrackSuites.keyEvents(key, modifiers: key == "k" ? commandLine : .command, in: m.mini)
            + text.flatMap { CommandTrackSuites.keyEvents($0, in: m.mini) }
          for event in keys { NSApp.postEvent(event, atStart: false) }
          @MainActor func isUp() -> Bool {
            if key == "k" { return env.modals.modal?.isLazySearch == true && !env.isEmbeddedNewPageSearch(env.modals.modal) }
            if case .accountPreferences? = env.modals.modal { return true }
            return false
          }
          _ = await ctx.poll(timeout: 4) { isUp() && w.isKeyWindow }
          ctx.expect(isUp() && w.isKeyWindow, "\(name): it opens in the browser window, in front with the keyboard")
          if key == "k" {
            _ = await ctx.poll(timeout: 3) { env.currentLazySearchModel()?.searchText == text }
            ctx.expectEqual(env.currentLazySearchModel()?.searchText, text, "\(name): all that was typed is in the bar, in order")
          } else {
            await ctx.sleep(0.6)
            ctx.log("\(name): typed there: \((w.firstResponder as? NSTextView)?.string ?? "no field")")
          }
          ctx.expect(m.stillOpen && !m.link.liveState.pendingDeletion, "\(name): the mini-window stays, its page isn't done")
          ctx.expectEqual(app.library.shelfItems.count, saved, "\(name): nor saved")
          if m.stillOpen { ctx.expectEqual(try await ctx.js(page, "window.__keys"), .string(""), "\(name): its page got none of it") }
          ctx.expectEqual(try await ctx.js(behind, "window.__keys"), .string(""), "\(name): nor did the browser window's page")
          // (A field with text may take an Esc of its own first.)
          for _ in 0..<3 where !m.mini.isKeyWindow && env.modals.modal != nil {
            await E2EInput.press(.escape, in: w)
            _ = await ctx.poll(timeout: 1) { m.mini.isKeyWindow }
          }
          ctx.expect(m.mini.isKeyWindow && env.modals.modal == nil, "\(name): Esc goes back to the mini-window")
          while env.modals.modal != nil { env.modals.dismiss() }
        }
      }
    }

    // Settings or the command bar opened from a mini-window while the browser window shows a New Page with its own search:
    // Esc gives the mini-window the keyboard and it keeps it (the New Page's search doesn't bring its window forward again).
    // The search is back once the person goes to the browser window.
    for mode in [ShortcutMappingMode.classic, .modern] {
      s.test("mini-window: Esc on what it opened over a New Page leaves it the keyboard (\(mode))",
             requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "the command environment")
        let t = try await ctx.workspace(d, "Mini over New Page", tree: [("shown", [])])
        await d.e2eSelectTab(id: t["shown"])
        let before = env.shortcuts.mappingMode
        ctx.onCleanup { env.modals.dismiss(); env.setMappingMode(before) }
        env.setMappingMode(mode)
        @MainActor func searchUp() -> Bool {
          w.isKeyWindow && env.isEmbeddedNewPageSearch(env.modals.modal)
            && w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        try await ctx.env.ensureForeground(w)
        await E2EInput.press("t", modifiers: .command, in: w)
        try await ctx.waitUntil("a New Page with its own search, the caret in it", timeout: 5) {
          app.displayedPrimaryTab?.isFreshNewPage == true && searchUp()
        }
        let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "70", "via": LinkMiniWindow.via()]))
        try await ctx.waitUntil("the link's page shows", timeout: 10) {
          d.e2eBrowser(tabID: m.link.id.uuidString).map { $0.view.window === m.mini && !$0.state.isLoading } == true
        }
        var became: [String] = []
        let token = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { note in
          let window = (note.object as AnyObject?).map(ObjectIdentifier.init)
          MainActor.assumeIsolated {
            became.append(window == ObjectIdentifier(m.mini) ? "mini-window" : window == ObjectIdentifier(w) ? "browser window" : "other")
          }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        for (key, name) in [(",", "Settings"), ("k", "Command Line")] as [(Character, String)] {
          try await ctx.env.ensureForeground(m.mini)
          try await ctx.waitUntil("\(name): the mini-window has the keyboard", timeout: 3) { NSApp.keyWindow === m.mini }
          await ctx.sleep(0.4)
          let modifiers: NSEvent.ModifierFlags = key == "k" && mode == .classic ? [.command, .shift] : .command
          for event in CommandTrackSuites.keyEvents(key, modifiers: modifiers, in: m.mini) { NSApp.postEvent(event, atStart: false) }
          try await ctx.waitUntil("\(name): it opens in the browser window, in front", timeout: 5) {
            guard w.isKeyWindow else { return false }
            if key == "k" { return env.modals.modal?.isLazySearch == true && !env.isEmbeddedNewPageSearch(env.modals.modal) }
            if case .accountPreferences? = env.modals.modal { return true }
            return false
          }
          await ctx.sleep(0.5)
          became = []
          await E2EInput.press(.escape, in: w)
          _ = await ctx.poll(timeout: 2) { became.contains("mini-window") }
          // Long enough for the New Page's search to ask for itself back.
          await ctx.sleep(1.5)
          ctx.log("\(name): after Esc, the keyboard went to \(became.joined(separator: ", then ")); modal \(env.modals.modal == nil ? "none" : searchUp() ? "the New Page's search" : "another")")
          ctx.expect(became.first == "mini-window", "\(name): Esc gives the mini-window the keyboard", became.joined(separator: ", "))
          ctx.expect(NSApp.keyWindow === m.mini && !became.contains("browser window"), "\(name): and it keeps it", became.joined(separator: ", "))
          w.makeKeyAndOrderFront(nil)
          _ = await ctx.poll(timeout: 3) { searchUp() }
          ctx.expect(searchUp() && app.displayedPrimaryTab?.isFreshNewPage == true, "\(name): back in the browser window, the New Page has its search, the caret in it")
        }
      }
    }

    // A closed Peek comes back where it was too. One over the mini-window's own page comes back there, and the
    // mini-window stays in front: the browser window doesn't come forward. One closed in the browser window comes back
    // there, and that window comes forward with it. One over another mini-window's page comes back there, and that
    // mini-window comes forward.
    s.test("mini-window: ⇧⌘T in a link's mini-window reopens a closed Peek where it was (over its page there or in the browser window)",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini reopen Peek", tree: [("source", [])], urls: [try ctx.fixture("/popup/links.html")])
      try await ctx.clickRow(d, w, t["source"])
      let b = try await ctx.readyBrowser(d, w, t["source"])
      app.undoStack.removeAll { _ in true }

      let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/popup/links.html", ["via": LinkMiniWindow.via()]))
      let lb = try ctx.unwrap(d.e2eBrowser(tabID: m.link.id.uuidString), "the link's page")
      let miniModals = try ctx.unwrap(app.effects.miniWindows.modals(for: m.link.id), "the mini-window's cards")
      @MainActor func peek(inMini: Bool) -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = inMini ? miniModals.current : app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func closeQuietly(inMini: Bool) {
        guard let handle = peek(inMini: inMini) else { return }
        app.runtime.closePopup(handle)
        if inMini { miniModals.dismissPopup(browserID: handle.id) } else { app.cards.topList.dismissPopup(browserID: handle.id) }
      }
      ctx.onCleanup {
        closeQuietly(inMini: true)
        closeQuietly(inMini: false)
      }
      /// ⌘⌥-click on the page's plain link: its Peek, loaded; then Esc closes it, which puts its step on the stack.
      @MainActor func peekThenClose(_ label: String, over page: any BrowserHandle, in window: NSWindow, inMini: Bool) async throws {
        try await ctx.env.ensureForeground(window)
        await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: page), in: window, modifiers: [.command, .option])
        try await ctx.waitUntil("\(label): Peek shows", timeout: 6) { peek(inMini: inMini) != nil }
        let p = try ctx.unwrap(peek(inMini: inMini), "\(label): Peek")
        try await ctx.waitUntil("\(label): its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
        await E2EInput.press(.escape, in: window)
        try await ctx.waitUntil("\(label): Esc closes it", timeout: 3) { peek(inMini: inMini) == nil }
        ctx.expectEqual(app.undoStack.actions.last?.title, BrowserActions.peekClosedTitle, "\(label): its step is the last")
      }

      // 1. A Peek over the mini-window's page: back there, the mini-window keeping the keyboard.
      try await ctx.waitUntil("the link's page is in its mini-window", timeout: 5) { lb.view.window === m.mini }
      try await peekThenClose("in the mini-window", over: lb, in: m.mini, inMini: true)
      ctx.expectEqual(m.pressReopen(), .consume, "in the mini-window: Dew takes ⇧⌘T")
      try await ctx.waitUntil("in the mini-window: the Peek is back over its page there", timeout: 6) {
        peek(inMini: true).map { $0.view.window === m.mini } ?? false
      }
      await ctx.sleep(0.4)
      ctx.expect(peek(inMini: false) == nil, "in the mini-window: nothing shows in the browser window")
      ctx.expect(NSApp.keyWindow === m.mini, "in the mini-window: it stays in front with the keyboard",
                 "key window: \(NSApp.keyWindow === w ? "the browser window" : NSApp.keyWindow == nil ? "none" : "another")")
      closeQuietly(inMini: true)
      app.undoStack.removeAll { _ in true }

      // 2. A Peek closed in the browser window: back there, and that window comes forward.
      try await peekThenClose("in the browser window", over: b, in: w, inMini: false)
      try await ctx.env.ensureForeground(m.mini)
      ctx.expectEqual(m.pressReopen(), .consume, "in the browser window: Dew takes ⇧⌘T in the mini-window")
      try await ctx.waitUntil("in the browser window: the Peek is back there", timeout: 6) {
        peek(inMini: false).map { $0.view.window === w } ?? false
      }
      try await ctx.waitUntil("in the browser window: it comes forward with the keyboard", timeout: 3) { NSApp.keyWindow === w }
      ctx.expect(peek(inMini: true) == nil && m.stillOpen, "in the browser window: the mini-window keeps its page, with no Peek")
      closeQuietly(inMini: false)
      app.undoStack.removeAll { _ in true }

      // 3. A Peek over the first mini-window's page, ⇧⌘T in another link's mini-window: back in the first, which comes
      // forward with the keyboard; the other stays open.
      try await peekThenClose("from another mini-window", over: lb, in: m.mini, inMini: true)
      let other = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "65", "via": LinkMiniWindow.via()]))
      try await ctx.env.ensureForeground(other.mini)
      ctx.expectEqual(other.pressReopen(), .consume, "from another mini-window: Dew takes ⇧⌘T")
      try await ctx.waitUntil("from another mini-window: the Peek is back over the first mini-window's page", timeout: 6) {
        peek(inMini: true).map { $0.view.window === m.mini } ?? false
      }
      try await ctx.waitUntil("from another mini-window: the first comes forward with the keyboard", timeout: 3) {
        NSApp.keyWindow === m.mini
      }
      ctx.expect(peek(inMini: false) == nil && other.stillOpen, "from another mini-window: nothing in the browser window, the other stays")
    }

    // `b` saves the mini-window's page (where `t` tagged it), and `b` again opens the shelf picker over
    // that page in the mini-window, not in the main window.
    s.test("mini-window: b saves the popped-out page, b again opens the shelf picker over it there",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let url = try ctx.fixture("/tab", ["n": "71"])
      let t = try await ctx.workspace(d, "Mini save", tree: [("p", [])], urls: [url])
      let id = t["p"]
      let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let address = try ctx.unwrap(b.state.url, "page address")
      ctx.onCleanup {
        commands.env.modals.dismiss()
        // Its "Saved to Unsorted" toast outlives the mini-window and shows in the next key window, over that window's
        // page, where it takes the next test's clicks.
        app.toasts.clearAll()
        app.library.removeFromShelves(url: address)
        if d.e2eMiniWindow(tabID: id) != nil { app.effects.miniWindows.close(tabID: tabID) }
      }
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }

      await E2EInput.press(Character("b"), in: mini)
      let saved = await ctx.poll(timeout: 3) { app.library.unsortedPages.contains { $0.url.map(ShelfItem.addressKey) == ShelfItem.addressKey(address) } }
      ctx.expect(saved, "b: the mini-window's page is on Unsorted")
      ctx.expect(commands.env.modals.modal == nil, "b: no picker yet")

      await E2EInput.press(Character("b"), in: mini)
      let picker = await ctx.poll(timeout: 3) {
        if case .shelfPicker = commands.env.modals.modal { return commands.env.modals.showingInMiniWindowTabID == tabID }
        return false
      }
      ctx.expect(picker, "b again: the shelf picker, in the mini-window",
                 "modal \(String(describing: commands.env.modals.modal.map(\.screenName))), in \(String(describing: commands.env.modals.showingInMiniWindowTabID))")
      ctx.capture(mini, "mini-window-shelf-picker")
    }
  }
}


/// Runs only when named (`ui-closed-windows/<test>`), never in `all`: each test closes every browser window, the run's own
/// included, so a test after it in the same launch would get the window it left (another frame, another workspace).
final class UIMiniWindowClosedWindowsTests: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("ui-closed-windows", explicitOnly: true) { s in
      // With every browser window closed (the mini-window keeps Dew running), ⇧⌘T opens a browser window first, and
      // the page closed last comes back where it was, shown in it, as a mini-window's page going back does.
      s.test("⇧⌘T in a link's mini-window with every browser window closed opens one with the page closed last",
             requires: [.shellDriver, .foreground, .fixtures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let windows: BrowserWindows = app.services.windows
        let t = try await ctx.workspace(d, "Mini reopen no window", tree: [("closed", []), ("stays", [])])
        let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
        let closed = try ctx.unwrap(UUID(uuidString: t["closed"]).flatMap(app.findTab), "the page to close")
        await d.e2eSelectTab(id: t["closed"])
        app.undoStack.removeAll { _ in true }
        app.actions.removeTab(closed)
        try ctx.require(closed.liveState.pendingDeletion, "the page is marked as done")

        let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "64", "via": LinkMiniWindow.via()]))
        @MainActor func anyOpen() -> Bool { windows.open.contains { !$0.isClosed } }
        ctx.onCleanup { if !anyOpen() { windows.showActiveWindow() } }
        ctx.guardWindow = m.mini
        for other in windows.open where !other.isClosed { windows.controller(of: other)?.window?.close() }
        try await ctx.waitUntil("every browser window is closed", timeout: 4) { !anyOpen() && !w.isVisible }
        try ctx.require(m.stillOpen, "the mini-window stays")

        try await ctx.env.ensureForeground(m.mini)
        ctx.expectEqual(m.pressReopen(), .consume, "Dew takes ⇧⌘T in the mini-window")
        try await ctx.waitUntil("a browser window opens, showing the closed page where it was", timeout: 5) {
          guard let shown = windows.active, !shown.isClosed, windows.controller(of: shown)?.window?.isVisible == true else { return false }
          return !closed.liveState.pendingDeletion && closed.workspace === home && shown.currentWorkspace === home
            && shown.displayedPrimaryTab === closed
        }
        ctx.expect(m.stillOpen, "the link's page stays in its mini-window")
        let opened = windows.active.flatMap { windows.controller(of: $0)?.window }
        try await ctx.waitUntil("the new browser window comes forward with the keyboard", timeout: 3) {
          opened != nil && NSApp.keyWindow === opened
        }
      }

      // ⌘T there opens a browser window first too, and its New Page in it.
      s.test("⌘T in a link's mini-window with every browser window closed opens one with a New Page",
             requires: [.shellDriver, .foreground, .fixtures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let windows: BrowserWindows = app.services.windows
        _ = try await ctx.workspace(d, "Mini new page no window", tree: [("stays", [])])
        let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
        ctx.onCleanup { app.commandSystem?.env.modals.dismiss() }

        let m = try await LinkMiniWindow.open(ctx, d, try ctx.fixture("/tab", ["n": "66", "via": LinkMiniWindow.via()]))
        @MainActor func anyOpen() -> Bool { windows.open.contains { !$0.isClosed } }
        ctx.onCleanup { if !anyOpen() { windows.showActiveWindow() } }
        ctx.guardWindow = m.mini
        for other in windows.open where !other.isClosed { windows.controller(of: other)?.window?.close() }
        try await ctx.waitUntil("every browser window is closed", timeout: 4) { !anyOpen() && !w.isVisible }
        try ctx.require(m.stillOpen, "the mini-window stays")

        try await ctx.env.ensureForeground(m.mini)
        ctx.expectEqual(m.pressNewPage(), .consume, "Dew takes ⌘T in the mini-window")
        try await ctx.waitUntil("a browser window opens with the keyboard, the caret in its New Page's search", timeout: 5) {
          guard let shown = windows.active, !shown.isClosed, let window = windows.controller(of: shown)?.window else { return false }
          return window.isVisible && NSApp.keyWindow === window && shown.currentWorkspace === home
            && shown.displayedPrimaryTab?.isFreshNewPage == true
            && window.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        ctx.expectEqual(windows.open.filter { !$0.isClosed }.count, 1, "one browser window")
        ctx.expectEqual(home.tabs.filter(\.isFreshNewPage).count, 1, "one New Page")
        ctx.expect(m.stillOpen, "the link's page stays in its mini-window")
        let opened = try ctx.unwrap(windows.active.flatMap { windows.controller(of: $0)?.window }, "the opened window")
        await E2EInput.press(.escape, in: opened)
        _ = await ctx.poll(timeout: 3) { NSApp.keyWindow === m.mini }
        ctx.expect(NSApp.keyWindow === m.mini && opened.isVisible, "Esc: back to the mini-window, the browser window left open")
      }

      // And from a mini-window's page in full screen.
      s.test("⌘T in a mini-window's page in full screen with every browser window closed opens one with a New Page",
             timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
        try await FullscreenNewPage.fromMiniWindow(ctx, browserWindow: .closed)
      }
    }]
  }
}

/// A link from another app shown in a mini-window, and ⇧⌘T and ⌘T in it.
@MainActor private struct LinkMiniWindow {
  let ctx: E2EContext
  let d: any E2EShellDriving
  let commands: CommandSystem
  let link: BrowserTab
  let mini: NSWindow

  /// A query that makes each link's address new, so it isn't taken for a page already open.
  static func via() -> String { "external-\(UUID().uuidString.prefix(8))" }

  /// Opens `url` as a link from another app does, in a mini-window (skipped when this profile opens such links in the
  /// browser window). Cleanup closes it and its page.
  static func open(_ ctx: E2EContext, _ d: any E2EShellDriving, _ url: URL) async throws -> LinkMiniWindow {
    let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
    let app = try ctx.unwrap(delegate.appState, "app state")
    let commands = try ctx.unwrap(app.commandSystem, "command system")
    if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library).closePopOut {
      try ctx.skip("this profile opens links from other apps in the main window")
    }
    delegate.open(url)
    try await ctx.waitUntil("the link's mini-window is open", timeout: 3) { app.effects.miniWindowTabs.contains { $0.url == url } }
    let link = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "the link's page")
    ctx.onCleanup {
      app.effects.miniWindows.close(tabID: link.id)
      if link.workspace != nil { app.actions.removeTab(link, canUndo: false) }
    }
    let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: link.id.uuidString), "mini-window")
    return LinkMiniWindow(ctx: ctx, d: d, commands: commands, link: link, mini: mini)
  }

  /// The link's page is still open, in this mini-window.
  var stillOpen: Bool { link.workspace != nil && d.e2eMiniWindow(tabID: link.id.uuidString) === mini }

  /// ⇧⌘T in the mini-window.
  func pressReopen() -> KeyDispatch { press("t", [.command, .shift]) }

  /// ⌘T in the mini-window, held: the press and one repeat.
  func pressNewPage() -> KeyDispatch { press("t", .command, held: true) }

  /// A key as the mini-window's key event reaches the pipeline (`KeyboardMonitor`: its window, its focus).
  private func press(_ key: Character, _ flags: NSEvent.ModifierFlags, held: Bool = false) -> KeyDispatch {
    let outer = commands.resolver.keyEventWindow
    commands.resolver.keyEventWindow = mini
    defer { commands.resolver.keyEventWindow = outer }
    let snapshot = commands.resolver.snapshot(for: mini)
    ctx.expectEqual(snapshot.window, .miniWindow(tabID: link.id), "the key is the mini-window's")
    let code = USKeyLayout.keyCode(for: key) ?? 0
    let mods = ShortcutModifiers(rawValue: flags.rawValue)
    let characters = flags.contains(.shift) ? key.uppercased() : String(key)
    let now = ProcessInfo.processInfo.systemUptime
    let dispatch = commands.pipeline.handleKeyDown(KeyEvent(keyCode: code, modifiers: mods, characters: characters, timestamp: now), snapshot: snapshot)
    if held {
      let again = KeyEvent(keyCode: code, modifiers: mods, characters: characters, isARepeat: true, timestamp: now + 0.02)
      _ = commands.pipeline.handleKeyDown(again, snapshot: snapshot)
    }
    _ = commands.pipeline.handleKeyUp(KeyEvent(keyCode: code, modifiers: mods, characters: characters, timestamp: now + 0.05), snapshot: snapshot)
    return dispatch
  }
}
