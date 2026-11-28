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
        // (layer-behind ⌘W runs once the page hands it back).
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

    // `b` saves the mini-window's page (where `t` tagged it), and `b` again opens the shelf picker over
    // that page in the mini-window, not in the main window.
    s.test("mini-window: b saves the popped-out page, b again opens the shelf picker over it there",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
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
