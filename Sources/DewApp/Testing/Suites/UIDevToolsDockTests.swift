#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// DevTools docked beside its page. With engine patch 0057 DevTools docks in the page's own Chrome window, as in Chrome:
/// its front end lays the page out where its Dock side puts it, and the page's host view carries both. The side is
/// Chrome's own preference, set here as its ⋮ Dock side menu leaves it.
extension UISuites {
  /// The agents' checks on a sign-in pop-up's DevTools (`dew cdp` reaches none of it), given the test's commands, its
  /// agent and the pop-up's page; set by their tests' provider, nil in a build without agents' sessions.
  @MainActor static var signInDevToolsAgentChecks: (@MainActor (E2EContext, DewCommands, AgentIdentity, any BrowserHandle) async throws -> Void)?

  func addDevToolsDockTests(_ s: E2ESuite) {
    // The dock's own ways in (`DevToolsDockE2E`), under the names the tests use.
    @MainActor func requireDock(_ ctx: E2EContext) throws { try DevToolsDockE2E.requireDock(ctx) }
    @MainActor func page(_ ctx: E2EContext, _ title: String, n: String) async throws -> (any E2EShellDriving, NSWindow, E2ETree, any BrowserHandle) {
      try await DevToolsDockE2E.page(ctx, title, n: n)
    }
    @MainActor func pageFits(_ side: String, _ page: NSRect, in host: NSView) -> Bool { DevToolsDockE2E.pageFits(side, page, in: host) }
    @MainActor func dock(_ ctx: E2EContext, _ b: any BrowserHandle, _ side: String) async throws -> (page: NSRect, devTools: NSRect) {
      try await DevToolsDockE2E.dock(ctx, b, side)
    }

    @MainActor func undock(_ ctx: E2EContext, _ b: any BrowserHandle) async throws {
      DewEngineBootstrap.closeDevTools(b)
      try await ctx.waitUntil("DevTools closes and the page fills its view again", timeout: 8, poll: 0.1) {
        guard let f = DewEngineBootstrap.devToolsDockFrames(b) else { return false }
        return f.devTools == nil && pageFits("", f.page, in: b.view)
      }
    }

    /// The page's own width as it lays out (CSS px at 100%).
    @MainActor func innerWidth(_ b: any BrowserHandle) async -> Double? {
      (try? await b.evaluateJavaScript("innerWidth")).flatMap { $0.flatMap(Double.init) }
    }

    s.test("devtools dock: bottom, left and right dock DevTools beside the page in its own view; undocked is its own window",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      try requireDock(ctx)
      let (_, w, _, b) = try await page(ctx, "Dock sides", n: "dock1")
      let full = await innerWidth(b)
      for side in ["bottom", "left", "right"] {
        let windowsBefore = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        let f = try await dock(ctx, b, side)
        ctx.expect(abs(f.devTools.width - b.view.bounds.width) <= 2 && abs(f.devTools.height - b.view.bounds.height) <= 2,
                   "\(side): DevTools spans the page's view, the page over it (\(NSStringFromRect(f.devTools)))")
        ctx.expect(!NSApp.windows.contains { $0.isVisible && !windowsBefore.contains(ObjectIdentifier($0)) && $0.frame.width > 200 },
                   "\(side): no DevTools window of its own")
        if side != "bottom", let full, let now = await innerWidth(b) {
          ctx.expect(now < full - 40, "\(side): the page lays out narrower beside DevTools (\(Int(full)) → \(Int(now)) px)")
        }
        await ctx.sleep(1.5)   // its front end paints
        ctx.capture(w, "dock-\(side)")
        try await undock(ctx, b)
      }
      // Undocked: DevTools' own window, as before; nothing docked in the page.
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "undocked"), "the profile takes undocked")
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      b.showDevTools()
      var found: NSWindow?
      try await ctx.waitUntil("undocked DevTools opens in its own window", timeout: 10, poll: 0.1) {
        found = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 }
        return found != nil
      }
      let window = try ctx.unwrap(found, "DevTools' window")
      ctx.onCleanup { if window.isVisible { window.close() } }
      ctx.expect(DewEngineBootstrap.devToolsDockFrames(b)?.devTools == nil, "undocked, nothing is docked in the page")
      await ctx.sleep(1.5)
      ctx.capture(window, "undocked")
    }

    s.test("devtools dock: docked DevTools belongs to its page: another page shows without it, and it's back on return",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      try requireDock(ctx)
      let (d, w, a, b) = try await page(ctx, "Dock switch", n: "dock2")
      let docked = try await dock(ctx, b, "right")
      await ctx.sleep(1)
      ctx.capture(w, "switch-1-docked")
      try await ctx.clickRow(d, w, a["other"])
      let other = try await ctx.readyBrowser(d, w, a["other"])
      ctx.expect(DewEngineBootstrap.devToolsDockFrames(other)?.devTools == nil, "the other page has no DevTools")
      ctx.expect(b.view.window == nil || !b.view.isDescendant(of: w.contentView!) || b.view.isHidden,
                 "the first page, DevTools with it, is out of the window")
      await ctx.sleep(1)
      ctx.capture(w, "switch-2-other-page")
      try await ctx.clickRow(d, w, a["page"])
      try await ctx.waitUntil("the first page is back with DevTools docked as it was", timeout: 8, poll: 0.1) {
        guard b.view.window === w, let f = DewEngineBootstrap.devToolsDockFrames(b), let tools = f.devTools else { return false }
        return abs(f.page.width - docked.page.width) <= 2 && abs(tools.width - docked.devTools.width) <= 2
      }
      await ctx.sleep(1)
      ctx.capture(w, "switch-3-back")
    }

    // The link's mini-window must be the key window for ⌥⌘I there: Dew in front.
    s.test("devtools dock: a mini-window's page keeps its docked DevTools inside the mini-window",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      try requireDock(ctx)
      let (d, w, a, b) = try await page(ctx, "Dock mini", n: "dock3")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await dock(ctx, b, "bottom")
      await d.e2eOpenMiniWindow(tabID: a["page"])
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: a["page"]), "the mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { if let tab = app.findTab(UUID(uuidString: a["page"])!) { app.effects.closeMiniWindow(tab) } }
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("the page and its DevTools are in the mini-window", timeout: 6, poll: 0.1) {
        guard b.view.window === mini, let f = DewEngineBootstrap.devToolsDockFrames(b), f.devTools != nil else { return false }
        return pageFits("bottom", f.page, in: b.view)
      }
      await ctx.sleep(1.5)
      ctx.capture(mini, "mini-window-docked")
      try await ctx.env.ensureForeground(w)

      // A link's mini-window (its page in no workspace): ⌥⌘I there opens DevTools docked in it, and closes it again.
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      let (_, linkTab, linkMini) = try await ctx.externalMiniWindow(d, "/tab")
      let lb = try ctx.unwrap(d.e2eBrowser(tabID: linkTab.id.uuidString), "the link's page")
      try await ctx.env.ensureForeground(linkMini)
      try await ctx.waitUntil("the link's mini-window is key", timeout: 3) { linkMini.isKeyWindow }
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(lb, "bottom"), "docked at the bottom")
      env.run(.showInspectorMain)
      try await ctx.waitUntil("⌥⌘I docks DevTools in the link's mini-window", timeout: 5, poll: 0.05) {
        lb.view.window === linkMini && DewEngineBootstrap.devToolsDockFrames(lb)?.devTools != nil
      }
      await ctx.sleep(1)
      ctx.capture(linkMini, "link-mini-window-docked")
      env.run(.showInspectorMain)
      try await ctx.waitUntil("⌥⌘I again closes it", timeout: 5, poll: 0.05) {
        DewEngineBootstrap.devToolsDockFrames(lb)?.devTools == nil && DewEngineBootstrap.diagnostics(lb)["devToolsOpen"] as? Bool != true
      }
      try await ctx.env.ensureForeground(w)
    }

    // Found: ⌥⌘I and ⌥⌘J did nothing with a Peek in front (its keys had no DevTools, and the command took the page under
    // it). They're the Peek's page's now, from that page and from DevTools docked in the Peek; Esc closes the Peek, its
    // DevTools with it, and the page under it is as it was. Keys go through the pipeline with the window's own focus
    // snapshot (what a real key there gets).
    @MainActor func open(_ h: any BrowserHandle) -> Bool { DewEngineBootstrap.diagnostics(h)["devToolsOpen"] as? Bool == true }
    @MainActor func docked(_ h: any BrowserHandle) -> Bool { DewEngineBootstrap.devToolsDockFrames(h)?.devTools != nil }
    /// `key` (Esc for "\u{1B}") with `flags` as a real key-down and key-up in `window` reach the pipeline, with what has the
    /// keyboard there now.
    @MainActor func press(_ system: CommandSystem, _ key: Character, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) -> KeyDispatch {
      let code = key == "\u{1B}" ? KeyCode.escape : USKeyLayout.keyCode(for: key) ?? 0
      let now = ProcessInfo.processInfo.systemUptime
      let mods = ShortcutModifiers(rawValue: flags.rawValue)
      let snapshot = system.resolver.snapshot(for: window)
      let dispatch = system.pipeline.handleKeyDown(KeyEvent(keyCode: code, modifiers: mods, characters: String(key), timestamp: now),
                                                   snapshot: snapshot)
      _ = system.pipeline.handleKeyUp(KeyEvent(keyCode: code, modifiers: mods, characters: String(key), timestamp: now + 0.05),
                                      snapshot: snapshot)
      return dispatch
    }
    /// The keyboard in `h`'s own view at `point` (its coordinates): its page, or DevTools docked beside it.
    @MainActor func focus(_ ctx: E2EContext, _ h: any BrowserHandle, at point: NSPoint, in window: NSWindow) throws {
      let hit = try ctx.unwrap(h.view.hitTest(h.view.convert(point, to: h.view.superview)), "a view at \(point)")
      window.makeFirstResponder(hit)
    }
    @MainActor func focusPage(_ ctx: E2EContext, _ h: any BrowserHandle, in window: NSWindow) throws {
      let page = DewEngineBootstrap.devToolsDockFrames(h)?.page ?? h.view.bounds
      try focus(ctx, h, at: NSPoint(x: page.midX, y: page.midY), in: window)
    }

    s.test("devtools dock: ⌥⌘I and ⌥⌘J open DevTools for a Peek's page, docked in the Peek; Esc closes both",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      try requireDock(ctx)
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Peek DevTools", tree: [("page", [])], urls: [try ctx.fixture("/popup/links.html")])
      let tab = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, t["page"])
      let b = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      let peekLinks = app.preferences.peekPinnedPageLinks
      tab.pinned = true
      tab.pinnedURL = tab.url
      app.preferences.peekPinnedPageLinks = true
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      ctx.onCleanup {
        if let h = peek() { DewEngineBootstrap.closeDevTools(h); app.runtime.closePopup(h); app.cards.topList.dismissPopup(browserID: h.id) }
        DewEngineBootstrap.closeDevTools(b)
        tab.pinned = false
        app.preferences.peekPinnedPageLinks = peekLinks
      }

      // 1. The Peek's page holding the keyboard: ⌥⌘I docks DevTools in the Peek, beside its page.
      _ = try await ctx.js(b, "document.getElementById('blank').click(), 1", userGesture: true)
      try await ctx.waitUntil("a Peek shows", timeout: 8) { peek() != nil }
      let p = try ctx.unwrap(peek(), "the Peek")
      try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
      try await ctx.waitUntil("it opened", timeout: 3) { p.view.superview?.layer?.mask == nil }
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(p, "bottom"), "docked at the bottom")
      // A page just shown can turn down the keyboard for a moment: again until it takes it.
      try await ctx.waitUntil("the Peek's page has the keyboard", timeout: 5, poll: 0.1) {
        try? focusPage(ctx, p, in: w)
        return system.resolver.snapshot(for: w).isWebContent && app.popupModalIsPeek
      }
      await ctx.sleep(0.5)
      ctx.capture(w, "peek-1-before")
      ctx.expectEqual(press(system, "i", [.command, .option], in: w), .consume, "⌥⌘I is Dew's over the Peek")
      try await ctx.waitUntil("⌥⌘I docks DevTools in the Peek", timeout: 6, poll: 0.05) { docked(p) && p.view.window === w }
      ctx.expect(!open(b), "the page under the Peek has no DevTools")
      await ctx.sleep(1.5)
      ctx.capture(w, "peek-2-devtools-docked")

      // 2. From DevTools docked in the Peek, ⌥⌘I closes it, as in Chrome.
      let f = try ctx.unwrap(DewEngineBootstrap.devToolsDockFrames(p), "the Peek's frames")
      let tools = try ctx.unwrap(f.devTools, "DevTools' frame")
      let below = p.view.isFlipped ? (f.page.maxY + tools.maxY) / 2 : (f.page.minY + tools.minY) / 2
      try focus(ctx, p, at: NSPoint(x: tools.midX, y: below), in: w)
      ctx.expectEqual(system.resolver.snapshot(for: w).responder, .devTools, "DevTools in the Peek has the keyboard")
      ctx.expectEqual(press(system, "i", [.command, .option], in: w), .consume, "⌥⌘I in DevTools")
      try await ctx.waitUntil("⌥⌘I again closes it", timeout: 6, poll: 0.05) { !docked(p) && !open(p) }
      ctx.expect(peek() === p, "the Peek stays")
      // The keyboard goes home on its own, to the Peek's page (design rule M12), not left on the window or the page
      // under it.
      let home = await ctx.poll(timeout: 3, interval: 0.05) {
        system.resolver.snapshot(for: w).isWebContent && app.browserHandle(containing: w.firstResponder ?? w) === p
      }
      ctx.expect(home, "the keyboard is back on the Peek's page",
                 "\(system.resolver.snapshot(for: w).responder), key \(w.isKeyWindow), active \(NSApp.isActive)")

      // 3. ⌥⌘J from the Peek's page opens it again, on its Console.
      try focusPage(ctx, p, in: w)
      ctx.expectEqual(press(system, "j", [.command, .option], in: w), .consume, "⌥⌘J is Dew's over the Peek")
      try await ctx.waitUntil("⌥⌘J docks DevTools in the Peek", timeout: 6, poll: 0.05) { docked(p) }
      ctx.expect(!open(b), "still none for the page under it")
      await ctx.sleep(1.5)
      ctx.capture(w, "peek-3-console")

      // 4. Esc from its page closes the Peek and its DevTools; no window of DevTools' own shows for it.
      let windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
      try focusPage(ctx, p, in: w)
      ctx.expectEqual(press(system, "\u{1B}", in: w), .consume, "Esc closes the Peek")
      try await ctx.waitUntil("the Peek closes, its DevTools with it", timeout: 6, poll: 0.1) { peek() == nil && !docked(p) }
      await ctx.sleep(1)
      ctx.expect(!NSApp.windows.contains { !windowsBefore.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 },
                 "no DevTools window shows for the closed Peek")
      ctx.expect(!open(b), "the page has no DevTools")

      // 5. The page itself: ⌥⌘I is its own again.
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "bottom"), "the page's side")
      try focusPage(ctx, b, in: w)
      ctx.expectEqual(press(system, "i", [.command, .option], in: w), .consume, "⌥⌘I on the page")
      try await ctx.waitUntil("⌥⌘I docks DevTools beside the page", timeout: 6, poll: 0.05) { docked(b) }
      await ctx.sleep(1)
      ctx.capture(w, "peek-4-page-devtools")
    }

    // A mini-window's Peek: its keys are the key mini-window's, so Dew is in front with the mini-window key.
    s.test("devtools dock: ⌥⌘I and ⌥⌘J open DevTools for the Peek in a mini-window, docked in that Peek",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      try requireDock(ctx)
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Peek DevTools mini", tree: [("mini", [])], urls: [try ctx.fixture("/popup/links.html")])
      let miniTab = try ctx.unwrap(UUID(uuidString: t["mini"]).flatMap { app.library.tab(withID: $0) }, "mini page")
      try await ctx.clickRow(d, w, t["mini"])
      let mb = try await ctx.readyBrowser(d, w, t["mini"], fixtureReady: false)
      await d.e2eOpenMiniWindow(tabID: t["mini"])
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: t["mini"]) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: t["mini"]), "mini-window")
      ctx.env.registerOwnWindow(mini)
      let miniModals = try ctx.unwrap(app.effects.miniWindows.modals(for: miniTab.id), "the mini-window's cards")
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = miniModals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      ctx.onCleanup {
        if let h = peek() { DewEngineBootstrap.closeDevTools(h); app.runtime.closePopup(h); miniModals.dismissPopup(browserID: h.id) }
        DewEngineBootstrap.closeDevTools(mb)
        app.effects.miniWindows.close(tabID: miniTab.id)
        try? await ctx.env.ensureForeground(w)
      }
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("its page is in the mini-window, key", timeout: 3) { mb.view.window === mini && mini.isKeyWindow }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: mb), in: mini, modifiers: [.command, .option])
      try await ctx.waitUntil("Peek shows in the mini-window", timeout: 6) { peek() != nil }
      let p = try ctx.unwrap(peek(), "the mini-window's Peek")
      try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
      try await ctx.waitUntil("it opened", timeout: 3) { p.view.superview?.layer?.mask == nil && p.view.window === mini }
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(p, "bottom"), "docked at the bottom")
      try focusPage(ctx, p, in: mini)
      ctx.expectEqual(press(system, "i", [.command, .option], in: mini), .consume, "⌥⌘I over the mini-window's Peek")
      try await ctx.waitUntil("⌥⌘I docks DevTools in the mini-window's Peek", timeout: 6, poll: 0.05) { docked(p) && p.view.window === mini }
      ctx.expect(!open(mb), "the mini-window's page has no DevTools")
      await ctx.sleep(1.5)
      ctx.capture(mini, "peek-mini-1-devtools")
      try focusPage(ctx, p, in: mini)
      ctx.expectEqual(press(system, "i", [.command, .option], in: mini), .consume, "⌥⌘I again")
      try await ctx.waitUntil("and closes it", timeout: 6, poll: 0.05) { !docked(p) && !open(p) }
      ctx.expectEqual(press(system, "j", [.command, .option], in: mini), .consume, "⌥⌘J over the mini-window's Peek")
      try await ctx.waitUntil("⌥⌘J docks DevTools in it again", timeout: 6, poll: 0.05) { docked(p) }
      ctx.expect(!open(mb), "still none for the mini-window's page")
      await ctx.sleep(1.5)
      ctx.capture(mini, "peek-mini-2-console")
    }

    // Guard: a link's mini-window page lives in its workspace (Junk drawer, or a rule's), so keys in it are its page's, with
    // the page's own field focus, as in a page's mini-window: typing in a field types, and a single key outside one is
    // Dew's. Real keys into the page: Dew in front.
    s.test("devtools dock: in a link's mini-window, typing in a field types; outside one a single key is Dew's",
           timeout: 60, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let resolver = try ctx.unwrap(app.commandSystem?.resolver, "the key resolver")
      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/tab")
      let lb = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "the link's page")
      try await ctx.env.ensureForeground(mini)
      ctx.onCleanup { try? await ctx.env.ensureForeground(w) }
      _ = try await ctx.js(lb, "document.body.insertAdjacentHTML('afterbegin', '<input id=\"dewtype\" style=\"font-size:20px\">'), 1")
      await E2EInput.click(at: try await ctx.windowPoint(for: "#dewtype", handle: lb), in: mini)
      try await ctx.waitUntil("the page's field has the keyboard", timeout: 5, poll: 0.05) { lb.state.isEditableFocused }
      let snapshot = resolver.snapshot(for: mini)
      ctx.expectEqual(snapshot.responder, .webContent(.primary), "the link's page has the keyboard")
      ctx.expect(snapshot.editableFocused, "with its field focused")
      NSPasteboard.general.clearContents()
      await E2EInput.press("l", in: mini)
      await E2EInput.press("d", in: mini)
      try await ctx.waitUntil("the field gets the keys", timeout: 5, poll: 0.05) {
        (try? await ctx.js(lb, "document.getElementById('dewtype').value").string) == "ld"
      }
      ctx.expect(NSPasteboard.general.string(forType: .string) == nil, "L typed in the field copied no link")
      ctx.expect(mini.isVisible && d.e2eMiniWindow(tabID: tab.id.uuidString) != nil, "D typed in the field didn't mark the page done")
      // Outside the field, L is Dew's: it copies the page's link.
      _ = try await ctx.js(lb, "document.activeElement.blur(), 1")
      try await ctx.waitUntil("no field has the keyboard", timeout: 5, poll: 0.05) { !lb.state.isEditableFocused }
      await E2EInput.press("l", in: mini)
      try await ctx.waitUntil("L outside a field copies the page's link", timeout: 5, poll: 0.05) {
        NSPasteboard.general.string(forType: .string)?.contains("/tab") == true
      }
    }

    s.test("devtools dock: keys typed in docked DevTools are DevTools', not Dew's shortcuts",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      try requireDock(ctx)
      let (_, w, _, b) = try await page(ctx, "Dock keys", n: "dock4")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let resolver = try ctx.unwrap(app.commandSystem?.resolver, "the key resolver")
      let f = try await dock(ctx, b, "right")
      // A view of DevTools' (its render widget), under a point in its panel, right of the page.
      let inPanel = NSPoint(x: (f.page.maxX + f.devTools.maxX) / 2, y: f.devTools.midY)
      let hit = try ctx.unwrap(b.view.hitTest(b.view.convert(inPanel, to: b.view.superview)), "a view in DevTools' panel")
      ctx.expect(b.dockedDevToolsContains(hit), "the point in the panel is DevTools' (\(type(of: hit)))")
      w.makeFirstResponder(hit)
      ctx.expectEqual(resolver.snapshot(for: w).responder, .devTools, "focus in docked DevTools")
      // The page itself is still the page.
      let pagePoint = NSPoint(x: f.page.midX, y: f.page.midY)
      let pageHit = try ctx.unwrap(b.view.hitTest(b.view.convert(pagePoint, to: b.view.superview)), "a view in the page")
      ctx.expect(!b.dockedDevToolsContains(pageHit), "the page's own view isn't DevTools'")
      w.makeFirstResponder(pageHit)
      ctx.expect(resolver.snapshot(for: w).responder != .devTools, "focus in the page beside it is the page's")
    }

    // ⌥⌘I toggles. Show inspector is Chrome's ⌥⌘I (`IDC_DEV_TOOLS`): it opens DevTools, closes it when it's docked, and
    // brings an undocked window forward.
    s.test("devtools dock: ⌥⌘I closes docked DevTools and opens it again; an undocked window comes forward, as in Chrome",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      try requireDock(ctx)
      let (_, _, _, b) = try await page(ctx, "Dock toggle", n: "dock8")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      @MainActor func docked() -> Bool { DewEngineBootstrap.devToolsDockFrames(b)?.devTools != nil }
      @MainActor func open() -> Bool { DewEngineBootstrap.diagnostics(b)["devToolsOpen"] as? Bool == true }
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "right"), "docked right")
      env.run(.showInspectorMain)
      try await ctx.waitUntil("⌥⌘I opens DevTools docked", timeout: 5, poll: 0.05) { docked() }
      await ctx.sleep(0.5)
      env.run(.showInspectorMain)
      try await ctx.waitUntil("⌥⌘I again closes docked DevTools", timeout: 5, poll: 0.05) { !docked() && !open() }
      env.run(.showInspectorMain)
      try await ctx.waitUntil("and a third opens it again", timeout: 5, poll: 0.05) { docked() }
      DewEngineBootstrap.closeDevTools(b)
      try await ctx.waitUntil("closed", timeout: 5, poll: 0.05) { !open() }
      // The front end writes its own dock side as it goes: the undocked side is set once it has.
      await ctx.sleep(1)

      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "undocked"), "undocked")
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      @MainActor func windows() -> [NSWindow] {
        NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 }
      }
      env.run(.showInspectorMain)
      _ = await ctx.poll(timeout: 5, interval: 0.05) { windows().count == 1 || docked() }
      try ctx.require(windows().count == 1, "⌥⌘I opens DevTools' window", docked() ? "it docked instead" : "nothing opened")
      let window = windows()[0]
      ctx.onCleanup { if window.isVisible { window.close() } }
      await ctx.sleep(0.5)
      env.run(.showInspectorMain)
      await ctx.sleep(1)
      ctx.expect(windows().count == 1 && window.isVisible && open(), "⌥⌘I again brings the same window forward, open")
    }

    // 2026-11-30: with docking on, every ⌥⌘I took 2 s, docked or not: CEF's renderer waited out its 2 s timeout
    // for a CEF browser DevTools' front end didn't have yet (patch 0057 answers it at once). A loose bound, far from both
    // the 2.2 s it was and the ~50 ms it is.
    s.test("devtools dock: DevTools opens in under a second, docked and undocked, first and again",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      try requireDock(ctx)
      let (_, _, _, b) = try await page(ctx, "Dock speed", n: "dock7")
      for side in ["bottom", "undocked"] {
        ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, side), "side \(side) set")
        for open in 1...2 {
          let before = Set(NSApp.windows.map(ObjectIdentifier.init))
          var window: NSWindow?
          let t0 = ProcessInfo.processInfo.systemUptime
          b.showDevTools()
          let there = await ctx.poll(timeout: 5, interval: 0.005) {
            window = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 }
            return DewEngineBootstrap.devToolsDockFrames(b)?.devTools != nil || window != nil
          }
          let took = ProcessInfo.processInfo.systemUptime - t0
          ctx.log("\(side) open \(open): \(Int(took * 1000)) ms")
          ctx.expect(there && took < 1, "\(side) open \(open): DevTools there in \(Int(took * 1000)) ms (under 1000)")
          if let window { window.performClose(nil) } else { DewEngineBootstrap.closeDevTools(b) }
          _ = await ctx.poll(timeout: 5) { DewEngineBootstrap.diagnostics(b)["devToolsOpen"] as? Bool == false }
          await ctx.sleep(0.5)
        }
      }
    }

    // Picking ("Send to agent") over a page with DevTools docked: the agents' tests.
    s.addTests(at: "devtools.picker")

    // A page Chrome made itself (an extension's tabs.create) is shown in Dew from a window of Chrome's, which Dew keeps out
    // of sight: DevTools docked in it would be out of sight too. It keeps a window of its own.
    s.test("devtools dock: a page an extension opened keeps DevTools in a window of its own",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      try requireDock(ctx)
      let (d, w, _, b) = try await page(ctx, "Dock extension tab", n: "dock10")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      _ = try await ctx.probeExtension()
      b.reload(ignoringCache: false)
      _ = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
      let before = Set(app.library.workspaces.flatMap(\.tabs).map(\.id))
      let target = try ctx.fixture("/tab", ["n": "dock10ext"]).absoluteString
      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: '\(target)'}, '*'), true)")
      var opened: BrowserTab?
      try await ctx.waitUntil("the extension's tab: a new page", timeout: 15) {
        opened = app.library.workspaces.flatMap(\.tabs).first { !before.contains($0.id) }
        return opened != nil
      }
      let tab = try ctx.unwrap(opened, "the extension's page")
      await d.e2eSelectTab(id: tab.id.uuidString)
      let eb = try await ctx.readyBrowser(d, w, tab.id.uuidString)
      ctx.onCleanup { DewEngineBootstrap.closeDevTools(eb) }
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(eb, "right"), "docked right asked")
      let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
      env.run(.showInspectorMain)
      var window: NSWindow?
      _ = await ctx.poll(timeout: 8, interval: 0.05) {
        window = NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 }
        return window != nil
      }
      ctx.expect(window != nil, "DevTools opens in a window of its own")
      ctx.expect(DewEngineBootstrap.devToolsDockFrames(eb)?.devTools == nil, "nothing docked in the page")
      if let window { ctx.onCleanup { if window.isVisible { window.close() } } }

    }

    // Lifetimes: docked DevTools' web contents go with their page when it closes, and move out to a
    // window of their own and back from DevTools' own ⋮ › Dock side. Clicks in DevTools need Dew in front.
    s.test("devtools dock: closing a page takes its docked DevTools; ⋮ undocks it to a window and docks it back",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      try requireDock(ctx)
      let (d, w, a, b) = try await page(ctx, "Dock lifetimes", n: "dock9")
      try await ctx.env.ensureForeground(w)

      // Closing the page: it and its DevTools go, no window of DevTools' own shows instead, and Dew carries on.
      _ = try await dock(ctx, b, "right")
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      await d.e2eCloseTab(id: a["page"])
      try await ctx.waitUntil("the page closes, its DevTools with it", timeout: 8, poll: 0.1) {
        d.e2eBrowser(tabID: a["page"]) == nil && DewEngineBootstrap.diagnostics(b)["devToolsOpen"] as? Bool != true
      }
      await ctx.sleep(1)
      ctx.expect(!NSApp.windows.contains { !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 },
                 "no DevTools window shows for the closed page")

      // ⋮ › undock, then ⋮ › dock right from its window.
      try await ctx.clickRow(d, w, a["other"])
      let other = try await ctx.readyBrowser(d, w, a["other"])
      ctx.onCleanup { DewEngineBootstrap.closeDevTools(other) }
      let f = try await dock(ctx, other, "right")
      await ctx.sleep(2)   // its toolbar is up
      let host = other.view
      /// A point from the docked panel's top-right corner (x left, y down), in the window.
      @MainActor func panel(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint {
        host.convert(NSPoint(x: f.devTools.maxX - dx, y: host.isFlipped ? f.devTools.minY + dy : f.devTools.maxY - dy), to: nil)
      }
      let windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
      await E2EInput.click(at: panel(46, 13), in: w)       // ⋮ (docked, a ✕ comes after it)
      await ctx.sleep(1)
      await E2EInput.click(at: panel(121, 47), in: w)      // Dock side's first button: undock
      var window: NSWindow?
      try await ctx.waitUntil("⋮ › undock moves DevTools to a window of its own", timeout: 8, poll: 0.1) {
        window = NSApp.windows.first { !windowsBefore.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 }
        return window != nil && DewEngineBootstrap.devToolsDockFrames(other)?.devTools == nil
      }
      let tools = try ctx.unwrap(window, "DevTools' window")
      ctx.onCleanup { if tools.isVisible { tools.close() } }
      try await ctx.env.ensureForeground(tools)
      await ctx.sleep(2)
      ctx.capture(tools, "undocked-from-menu")
      let content = try ctx.unwrap(tools.contentView, "its view")
      @MainActor func inWindow(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint {
        content.convert(NSPoint(x: content.bounds.maxX - dx, y: content.isFlipped ? dy : content.bounds.maxY - dy), to: nil)
      }
      await E2EInput.click(at: inWindow(16, 13), in: tools)   // ⋮, the last button in a window of its own
      await ctx.sleep(1)
      ctx.capture(tools, "undocked-menu")
      await E2EInput.click(at: inWindow(38, 47), in: tools)   // Dock side's last button: dock to the right
      try await ctx.waitUntil("⋮ › dock right puts it back beside the page", timeout: 8, poll: 0.1) {
        !tools.isVisible && DewEngineBootstrap.devToolsDockFrames(other)?.devTools != nil
      }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(1.5)
      ctx.capture(w, "redocked-from-menu")
    }

    // DevTools' ⋮ menu is its own (drawn in its web contents): a click there needs Dew in front, as a click in DevTools
    // does (a view of Chromium's takes no clicks while its app is inactive).
    s.test("devtools dock: DevTools' ⋮ Dock side menu moves it from right to bottom",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      try requireDock(ctx)
      let (_, w, _, b) = try await page(ctx, "Dock menu", n: "dock5")
      try await ctx.env.ensureForeground(w)
      let f = try await dock(ctx, b, "right")
      await ctx.sleep(2)   // the front end's toolbar is up
      let host = b.view
      /// A point given from the panel's top-right corner (x left, y down), in window coordinates.
      @MainActor func fromTopRight(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint {
        let y = host.isFlipped ? f.devTools.minY + dy : f.devTools.maxY - dy
        return host.convert(NSPoint(x: f.devTools.maxX - dx, y: y), to: nil)
      }
      let region = host.convert(host.bounds, to: nil)
      let recorder = E2EVideoRecorder.isRequested ? E2EVideoRecorder(window: w, rect: region, fps: 30, seconds: 15) : nil
      ctx.onCleanup { _ = try? await recorder?.finish(to: ctx.artifactDirectory.appendingPathComponent("dock-switch-video")) }
      // DevTools' ⋮ is on its top toolbar (26 pt tall), second from the right: docked, a ✕ (close) comes after it.
      let more = fromTopRight(46, 13)
      recorder?.pointer(at: more)
      await E2EInput.click(at: more, in: w)
      await ctx.sleep(1)
      ctx.capture(w, "dock-side-menu")
      // The menu opens under ⋮, its right edge 11 pt in from the panel's: Dock side's four buttons are its first row, 47 pt
      // down the panel; "Dock to bottom" is the third, 65 pt in from the panel's right edge (Chrome 158's menu).
      let bottomButton = fromTopRight(65, 47)
      recorder?.pointer(at: bottomButton)
      await E2EInput.click(at: bottomButton, in: w)
      try await ctx.waitUntil("DevTools moves to the bottom of the page", timeout: 6, poll: 0.1) {
        guard let g = DewEngineBootstrap.devToolsDockFrames(b), g.devTools != nil else { return false }
        return pageFits("bottom", g.page, in: b.view)
      }
      await ctx.sleep(1.5)
      ctx.capture(w, "dock-side-menu-after-bottom")
    }
  }
}

/// DevTools docked beside its page: the ways in its tests share (`UISuites.addDevToolsDockTests`).
@MainActor enum DevToolsDockE2E {
  static func requireDock(_ ctx: E2EContext) throws {
    if DewEngineBootstrap.diagnostics(ctx.engine)["devToolsDock"] as? Bool != true {
      try ctx.skip("this engine has no DevTools docking (patch 0057)")
    }
  }

  /// A page of its own in a fresh workspace, shown in the main window.
  static func page(_ ctx: E2EContext, _ title: String, n: String) async throws -> (any E2EShellDriving, NSWindow, E2ETree, any BrowserHandle) {
    let (d, w) = try await ctx.shell()
    let a = try await ctx.workspace(d, title, tree: [("page", []), ("other", [])],
                                    urls: [try ctx.fixture("/tab", ["n": n]), try ctx.fixture("/tab", ["n": n + "b"])])
    await d.e2eSelectWorkspace(id: a.ws)
    try await ctx.clickRow(d, w, a["page"])
    let b = try await ctx.readyBrowser(d, w, a["page"])
    ctx.onCleanup {
      DewEngineBootstrap.closeDevTools(b)
      DewEngineBootstrap.setDevToolsDockSide(b, "right")
    }
    return (d, w, a, b)
  }

  /// Where the page sits in its host view when DevTools is docked on `side` ("": not docked, the page fills it).
  static func pageFits(_ side: String, _ page: NSRect, in host: NSView) -> Bool {
    let h = host.bounds
    let top = host.isFlipped ? page.minY : h.height - page.maxY
    let near = { (a: CGFloat, b: CGFloat) in abs(a - b) <= 2 }
    switch side {
    case "bottom": return near(page.minX, 0) && near(page.width, h.width) && near(top, 0) && page.height < h.height - 40
    case "left": return near(page.maxX, h.width) && near(page.height, h.height) && page.minX > 40
    case "right": return near(page.minX, 0) && near(page.height, h.height) && page.maxX < h.width - 40
    default: return near(page.width, h.width) && near(page.height, h.height)
    }
  }

  static func dock(_ ctx: E2EContext, _ b: any BrowserHandle, _ side: String) async throws -> (page: NSRect, devTools: NSRect) {
    ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, side), "the profile takes DevTools' \(side) side")
    b.showDevTools()
    var docked: (page: NSRect, devTools: NSRect)?
    let ok = await ctx.poll(timeout: 12) {
      guard let f = DewEngineBootstrap.devToolsDockFrames(b), let tools = f.devTools, pageFits(side, f.page, in: b.view) else { return false }
      docked = (f.page, tools)
      return true
    }
    if !ok {
      // What happened instead: DevTools open or not, its web contents view in the ghost (not moved) or the container,
      // a window of its own, and where the page is.
      let d = DewEngineBootstrap.diagnostics(b)
      let f = DewEngineBootstrap.devToolsDockFrames(b)
      let windows = NSApp.windows.filter { $0.isVisible }.map { "\(type(of: $0)) \(NSStringFromRect($0.frame))" }
      ctx.log("dock \(side): open \(d["devToolsOpen"] ?? "?") docked \(d["devToolsDocked"] ?? "?") ghost wcv \(d["webContentsViewsInGhost"] ?? "?") "
              + "container wcv \(d["webContentsViewsInContainer"] ?? "?") page \(f.map { NSStringFromRect($0.page) } ?? "-") devtools "
              + "\(f?.devTools.map(NSStringFromRect) ?? "-") host \(NSStringFromRect(b.view.bounds)) flipped \(b.view.isFlipped) "
              + "engine dock \(DewEngineBootstrap.diagnostics(ctx.engine)["devToolsDock"] ?? "?") windows \(windows)")
      if let w = b.view.window { ctx.capture(w, "dock-\(side)-timeout") }
    }
    return try ctx.unwrap(ok ? docked : nil, "DevTools docked \(side) of the page")
  }
}
