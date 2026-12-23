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

    /// Windows that weren't there `before` and a person sees, wide enough for DevTools (no tooltip or bubble). A page's
    /// engine ghost window isn't one: it's invisible (alpha 0, no clicks), and the page Dew shows next gets its own, a
    /// child of the main window, when the one shown closes.
    @MainActor func shownWindows(since before: Set<ObjectIdentifier>) -> [NSWindow] {
      NSApp.windows.filter {
        !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.alphaValue > 0.01 && $0.frame.width > 200
          && !DewEngineBootstrap.isGhostWindow($0)
      }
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
        ctx.expect(shownWindows(since: windowsBefore).isEmpty,
                   "\(side): no DevTools window of its own")
        if side != "bottom", let full, let now = await innerWidth(b) {
          ctx.expect(now < full - 40, "\(side): the page lays out narrower beside DevTools (\(Int(full)) → \(Int(now)) px)")
        }
        await DevToolsDockE2E.painted(ctx, "dock-\(side)", b, in: w)
        ctx.capture(w, "dock-\(side)")
        try await undock(ctx, b)
      }
      // Undocked: DevTools' own window, as before; nothing docked in the page.
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "undocked"), "the profile takes undocked")
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      b.showDevTools()
      var found: NSWindow?
      try await ctx.waitUntil("undocked DevTools opens in its own window", timeout: 10, poll: 0.1) {
        found = shownWindows(since: before).first
        return found != nil
      }
      let window = try ctx.unwrap(found, "DevTools' window")
      ctx.onCleanup { if window.isVisible { window.close() } }
      ctx.expect(DewEngineBootstrap.devToolsDockFrames(b)?.devTools == nil, "undocked, nothing is docked in the page")
      await DevToolsDockE2E.painted(ctx, "undocked DevTools window", b, in: window)
      ctx.capture(window, "undocked")
    }

    s.test("devtools dock: docked DevTools belongs to its page: another page shows without it, and it's back on return",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      try requireDock(ctx)
      let (d, w, a, b) = try await page(ctx, "Dock switch", n: "dock2")
      let docked = try await dock(ctx, b, "right")
      await DevToolsDockE2E.painted(ctx, "docked page", b, in: w)
      ctx.capture(w, "switch-1-docked")
      try await ctx.clickRow(d, w, a["other"])
      let other = try await ctx.readyBrowser(d, w, a["other"])
      ctx.expect(DewEngineBootstrap.devToolsDockFrames(other)?.devTools == nil, "the other page has no DevTools")
      ctx.expect(b.view.window == nil || !b.view.isDescendant(of: w.contentView!) || b.view.isHidden,
                 "the first page, DevTools with it, is out of the window")
      await DevToolsDockE2E.painted(ctx, "other page", other, in: w)
      ctx.capture(w, "switch-2-other-page")
      try await ctx.clickRow(d, w, a["page"])
      try await ctx.waitUntil("the first page is back with DevTools docked as it was", timeout: 8, poll: 0.1) {
        guard b.view.window === w, let f = DewEngineBootstrap.devToolsDockFrames(b), let tools = f.devTools else { return false }
        return abs(f.page.width - docked.page.width) <= 2 && abs(tools.width - docked.devTools.width) <= 2
      }
      await DevToolsDockE2E.painted(ctx, "returned docked page", b, in: w)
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
      await DevToolsDockE2E.painted(ctx, "mini-window docked", b, in: mini)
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
      await DevToolsDockE2E.painted(ctx, "link mini-window docked", lb, in: linkMini)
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
      await DevToolsDockE2E.painted(ctx, "Peek before DevTools", p, in: w)
      ctx.capture(w, "peek-1-before")
      ctx.expectEqual(press(system, "i", [.command, .option], in: w), .consume, "⌥⌘I is Dew's over the Peek")
      try await ctx.waitUntil("⌥⌘I docks DevTools in the Peek", timeout: 6, poll: 0.05) { docked(p) && p.view.window === w }
      ctx.expect(!open(b), "the page under the Peek has no DevTools")
      await DevToolsDockE2E.painted(ctx, "Peek docked DevTools", p, in: w)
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
      await DevToolsDockE2E.painted(ctx, "Peek Console", p, in: w)
      ctx.capture(w, "peek-3-console")

      // 4. Esc from its page closes the Peek and its DevTools; no window of DevTools' own shows for it.
      let windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
      try focusPage(ctx, p, in: w)
      ctx.expectEqual(press(system, "\u{1B}", in: w), .consume, "Esc closes the Peek")
      try await ctx.waitUntil("the Peek closes, its DevTools with it", timeout: 6, poll: 0.1) { peek() == nil && !docked(p) }
      // Negative-assertion soak: verify no stray DevTools window appears after closing the Peek.
      _ = await ctx.poll(timeout: 1) { !shownWindows(since: windowsBefore).isEmpty }
      ctx.expect(shownWindows(since: windowsBefore).isEmpty,
                 "no DevTools window shows for the closed Peek")
      ctx.expect(!open(b), "the page has no DevTools")

      // 5. The page itself: ⌥⌘I is its own again.
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "bottom"), "the page's side")
      try focusPage(ctx, b, in: w)
      ctx.expectEqual(press(system, "i", [.command, .option], in: w), .consume, "⌥⌘I on the page")
      try await ctx.waitUntil("⌥⌘I docks DevTools beside the page", timeout: 6, poll: 0.05) { docked(b) }
      await DevToolsDockE2E.painted(ctx, "page DevTools", b, in: w)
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
      await DevToolsDockE2E.painted(ctx, "mini-window Peek DevTools", p, in: mini)
      ctx.capture(mini, "peek-mini-1-devtools")
      try focusPage(ctx, p, in: mini)
      ctx.expectEqual(press(system, "i", [.command, .option], in: mini), .consume, "⌥⌘I again")
      try await ctx.waitUntil("and closes it", timeout: 6, poll: 0.05) { !docked(p) && !open(p) }
      ctx.expectEqual(press(system, "j", [.command, .option], in: mini), .consume, "⌥⌘J over the mini-window's Peek")
      try await ctx.waitUntil("⌥⌘J docks DevTools in it again", timeout: 6, poll: 0.05) { docked(p) }
      ctx.expect(!open(mb), "still none for the mini-window's page")
      await DevToolsDockE2E.painted(ctx, "mini-window Peek Console", p, in: mini)
      ctx.capture(mini, "peek-mini-2-console")
    }

    // A sign-in pop-up's page (the pending update of patch 0057): DevTools is a window of its own, as Chrome's for a
    // pop-up window, however it's opened (⌥⌘I, ⌥⌘J, right-click › Inspect), so the small card keeps its page and the
    // profile's Dock side stays the pages'. It closes with the pop-up, and stays with its page when the sign-in gives that
    // page to the page it started from (`moveSignInPage`), which docks from its next open. It's the person's: `dew` and
    // `dew cdp` see none of it. Without the update (the release engine until an official engine holds it) it's skipped:
    // the keys find no page there, as before (unit `KeyEventPipelineTests`).
    s.test("devtools dock: ⌥⌘I, ⌥⌘J and Inspect open a sign-in pop-up's DevTools in a window of its own, closed with it; agents don't see it",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      try requireDock(ctx)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      guard app.engine.keepsDevToolsInOwnWindow else {
        try ctx.skip("the engine has no update of patch 0057 (dew_devtools_own_window_v1): a sign-in pop-up's page isn't inspected")
      }
      let (d, w) = try await ctx.shell()
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let commands = DewCommands(appDelegate: delegate)
      let me = AgentIdentity.resolve(peer: getpid(), in: LiveProcessTable())
      let t = try await ctx.workspace(d, "Sign-in DevTools", tree: [("page", [])], urls: [try ctx.fixture("/popup/opener.html")])
      let tab = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, t["page"])
      let b = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      @MainActor func signIn() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, !app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      ctx.onCleanup {
        if let h = signIn() { DewEngineBootstrap.closeDevTools(h); app.runtime.closePopup(h); app.cards.topList.dismissPopup(browserID: h.id) }
        DewEngineBootstrap.closeDevTools(b)
        DewEngineBootstrap.setDevToolsDockSide(b, "right")
      }
      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "right"), "the profile docks DevTools on the right")
      let windowsListed = (await dewAs(me, commands, ["windows"]).json as? [Any])?.count

      // 1. A sized window.open waiting on a click (an OAuth consent page): the sign-in pop-up card.
      _ = try await ctx.js(b, "document.getElementById('open-manual').click(), 1", userGesture: true)
      try await ctx.waitUntil("the sign-in pop-up shows", timeout: 8) { signIn() != nil }
      let p = try ctx.unwrap(signIn(), "the sign-in pop-up")
      try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/provider.html" && !p.state.isLoading }
      let card = p.view.frame
      try await ctx.waitUntil("its page has the keyboard", timeout: 5, poll: 0.1) {
        try? focusPage(ctx, p, in: w)
        return system.resolver.snapshot(for: w).isWebContent && app.popupModalTabID != nil && !app.popupModalIsPeek
      }

      // 2. ⌥⌘I: DevTools for the pop-up's page, in a window of its own; the card and its page as they were.
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      @MainActor func devToolsWindows() -> [NSWindow] {
        shownWindows(since: before)
      }
      ctx.expectEqual(press(system, "i", [.command, .option], in: w), .consume, "⌥⌘I is Dew's over the sign-in pop-up")
      try await ctx.waitUntil("its DevTools opens in a window of its own", timeout: 10, poll: 0.1) { open(p) && devToolsWindows().count == 1 }
      var tools = try ctx.unwrap(devToolsWindows().first, "the DevTools window")
      ctx.expect(tools !== w, "not Dew's window")
      ctx.expect(!docked(p) && p.dockedPageRect == nil, "nothing docked in the pop-up: its page fills the card")
      ctx.expectEqual(p.view.frame, card, "the card keeps its size")
      ctx.expect(!open(b), "the page under the pop-up has no DevTools")
      await DevToolsDockE2E.painted(ctx, "sign-in DevTools window", p, in: tools)
      ctx.capture(w, "signin-1-window")
      ctx.capture(tools, "signin-2-devtools-window")

      // 3. ⌥⌘J from the pop-up's page: the same window, no second one, still nothing docked.
      try focusPage(ctx, p, in: w)
      ctx.expectEqual(press(system, "j", [.command, .option], in: w), .consume, "⌥⌘J over the sign-in pop-up")
      // Negative-assertion soak: verify ⌥⌘J neither spawns a second window nor docks DevTools.
      _ = await ctx.poll(timeout: 1) { devToolsWindows().count != 1 || docked(p) }
      ctx.expectEqual(devToolsWindows().count, 1, "one DevTools window")
      ctx.expect(!docked(p), "still not docked")

      // 3b. Closed, then right-click › Inspect in the pop-up's page (Chromium's own command, not Dew's keys): a window of
      // its own again, nothing docked in the card.
      DewEngineBootstrap.closeDevTools(p)
      try await ctx.waitUntil("its DevTools closes", timeout: 8, poll: 0.1) { !open(p) && devToolsWindows().isEmpty }
      DewEngineBootstrap.testAutoSelectNextContextMenu(p, title: "Inspect")
      ctx.onCleanup { DewEngineBootstrap.testAutoSelectNextContextMenu(p, title: nil) }
      let heading = try await ctx.windowPoint(for: "h1", handle: p)
      await E2EInput.click(at: heading, in: w, button: .right)
      try await ctx.waitUntil("Inspect opens its DevTools in a window of its own", timeout: 10, poll: 0.1) {
        open(p) && devToolsWindows().count == 1
      }
      tools = try ctx.unwrap(devToolsWindows().first, "the Inspect DevTools window")
      ctx.expect(!docked(p) && p.dockedPageRect == nil, "Inspect: nothing docked in the pop-up")
      ctx.expectEqual(p.view.frame, card, "Inspect: the card keeps its size")
      ctx.expect(!open(b), "Inspect: the page under the pop-up has no DevTools")
      await DevToolsDockE2E.painted(ctx, "Inspect DevTools window", p, in: tools)
      ctx.capture(tools, "signin-2b-inspect-devtools-window")

      // 4. Agents: `dew` lists and pictures Dew's own windows only, and its pages don't include DevTools.
      ctx.expectEqual((await dewAs(me, commands, ["windows"]).json as? [Any])?.count, windowsListed, "dew windows: the same windows")
      ctx.expect((try? commands.screenshotWindow(DewArguments())) === w, "dew screenshot pictures Dew's window, not DevTools'")
      let shown = app.allWindows.compactMap { delegate.services?.windows.controller(of: $0)?.window }
      ctx.expect(!shown.contains { $0 === tools }, "no `dew screenshot --window N` reaches it")
      let tabs = await dewAs(me, commands, ["tabs", "--all"])
      ctx.expect(!(tabs.json.map { "\($0)" } ?? "").contains("devtools://"), "dew tabs lists no DevTools page", tabs.stderr)

      // Agents' sessions: what else they reach, in a build that has them (`signInDevToolsAgentChecks`).
      try await Self.signInDevToolsAgentChecks?(ctx, commands, me, p)

      // 5. The pop-up closes itself (Authorize: window.close()); its DevTools window goes with it.
      _ = try await ctx.js(p, "document.getElementById('authorize').click(), 1", userGesture: true)
      try await ctx.waitUntil("the pop-up closes itself", timeout: 8) { signIn() == nil }
      try await ctx.waitUntil("its DevTools window closes with it", timeout: 8, poll: 0.1) { devToolsWindows().isEmpty }

      // 6. The page's own DevTools still docks on the profile's side: the pop-up's window didn't change it.
      b.toggleDevTools()
      try await ctx.waitUntil("the page's DevTools docks on the right", timeout: 10, poll: 0.1) {
        guard let f = DewEngineBootstrap.devToolsDockFrames(b), f.devTools != nil else { return false }
        return pageFits("right", f.page, in: b.view)
      }
      await DevToolsDockE2E.painted(ctx, "page DevTools right", b, in: w)
      ctx.capture(w, "signin-3-page-devtools-right")
      DewEngineBootstrap.closeDevTools(b)
      try await ctx.waitUntil("the page's DevTools closes", timeout: 6, poll: 0.1) { !open(b) }

      // 7. A locked page's sign-in link: its sign-in pop-up's DevTools window, then the sign-in sends the pop-up back to
      // the page's site and its page becomes the locked page's (`moveSignInPage`). DevTools stays with that page, still a
      // window; opened again from the page, it docks on the profile's side.
      try await ctx.loadFixture(b, "/popup/leftover.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let pinnedLinks = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      ctx.onCleanup {
        app.preferences.peekPinnedPageLinks = pinnedLinks
        tab.pinned = false
        if let moved = app.runtime.browser(for: tab) { DewEngineBootstrap.closeDevTools(moved) }
      }
      _ = try await ctx.js(b, "document.getElementById('open-sign-in').click(), true", userGesture: true)
      try await ctx.waitUntil("the sign-in pop-up shows over the locked page", timeout: 5) { signIn() != nil }
      let s7 = try ctx.unwrap(signIn(), "the link's sign-in pop-up")
      try await ctx.waitForJS(s7, "location.pathname === '/popup/signin/authorize.html' && window.__ready === true", timeout: 10)
      try await ctx.waitUntil("its page has the keyboard", timeout: 5, poll: 0.1) {
        try? focusPage(ctx, s7, in: w)
        return system.resolver.snapshot(for: w).isWebContent && app.popupModalTabID != nil && !app.popupModalIsPeek
      }
      // Windows from here on: this pop-up's page has a hidden window of its own (its ghost), made after step 2's list.
      let before7 = Set(NSApp.windows.map(ObjectIdentifier.init))
      @MainActor func windows7() -> [NSWindow] {
        shownWindows(since: before7)
      }
      ctx.expectEqual(press(system, "i", [.command, .option], in: w), .consume, "⌥⌘I over the link's sign-in pop-up")
      try await ctx.waitUntil("its DevTools opens in a window of its own", timeout: 10, poll: 0.1) { open(s7) && windows7().count == 1 }
      let tools7 = try ctx.unwrap(windows7().first, "its DevTools window")
      ctx.expect(!docked(s7), "nothing docked in the card")
      _ = try await ctx.js(s7, "document.getElementById('continue').click(), true", userGesture: true)
      try await ctx.waitUntil("signed in, the pop-up closes", timeout: LeftoverPages.signInGrace + 6) { signIn() == nil }
      ctx.expect(app.runtime.browser(for: tab) === s7, "the locked page is the sign-in's page now")
      try await ctx.waitForJS(s7, "location.pathname === '/popup/leftover.html' && window.__signedIn === true", timeout: 10)
      // Negative-assertion soak: verify DevTools window stays open and undocked after the sign-in page moves.
      _ = await ctx.poll(timeout: 1) { !open(s7) || !tools7.isVisible || windows7().count != 1 || docked(s7) }
      ctx.expect(open(s7) && tools7.isVisible && windows7().count == 1, "its DevTools window stays with the page",
                 "open \(open(s7)), visible \(tools7.isVisible), windows \(windows7().count)")
      ctx.expect(!docked(s7), "still a window, not docked")
      // Its DevTools is the moved page's own (the same web contents): open on the page the locked page shows now.
      ctx.expect(app.runtime.browser(for: tab).map(open) == true, "the DevTools window inspects the page it moved to")
      ctx.capture(tools7, "signin-4-devtools-after-move")
      // Closed, then ⌥⌘I from the page: docked beside it now, on the profile's side.
      DewEngineBootstrap.closeDevTools(s7)
      try await ctx.waitUntil("its DevTools window closes", timeout: 8, poll: 0.1) { !open(s7) && windows7().isEmpty }
      try await ctx.waitUntil("the page has the keyboard", timeout: 5, poll: 0.1) {
        try? focusPage(ctx, s7, in: w)
        return system.resolver.snapshot(for: w).isWebContent && app.popupModalTabID == nil
      }
      ctx.expectEqual(press(system, "i", [.command, .option], in: w), .consume, "⌥⌘I on the page")
      try await ctx.waitUntil("its DevTools docks on the right", timeout: 10, poll: 0.1) {
        guard let f = DewEngineBootstrap.devToolsDockFrames(s7), f.devTools != nil else { return false }
        return pageFits("right", f.page, in: s7.view)
      }
      ctx.expect(windows7().isEmpty, "no window of its own")
      await DevToolsDockE2E.painted(ctx, "moved page DevTools docked", s7, in: w)
      ctx.capture(w, "signin-5-moved-page-docked")
    }

    // Guard: a link's mini-window page lives in its workspace (the one in front, or a rule's), so keys in it are its page's, with
    // the page's own field focus, as in a page's mini-window: typing in a field types, and a single key outside one is
    // Dew's. Real keys into the page: Dew in front.
    s.test("devtools dock: in a link's mini-window, typing in a field types; outside one a single key is Dew's",
           timeout: 60, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let resolver = try ctx.unwrap(app.commandSystem?.resolver, "the key resolver")
      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/tab")
      let lb = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "the link's page")
      // The mini-window shows before its page has loaded: its body is there once the page says it's ready.
      try await ctx.waitForJS(lb, "window.__ready === true", timeout: 15)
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

    // Modern's Esc twice in docked DevTools (design rule M12): the page beside it takes the keyboard and leaves its
    // field, so Space opens Lazy Search; one Esc, and Classic's two, keep the keyboard in DevTools. Real keys, a
    // person's 0.2 s apart (two posted back to back, DevTools acts on one: its drawer doesn't toggle while it moves).
    // Then DevTools docked beside the Side Page, in a mini-window and in a Peek: each one's own page gets the keyboard
    // (the Peek stays). Dew in front.
    s.test("devtools dock: Esc twice in docked DevTools gives the page the keyboard under Modern; one Esc, and Classic, keep it in DevTools",
           timeout: 150, requires: [.shellDriver, .fixtures, .foreground, .realEngine]) { ctx in
      try requireDock(ctx)
      let (d, w, a, b) = try await page(ctx, "Dock Esc", n: "dock11")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let resolver = try ctx.unwrap(app.commandSystem?.resolver, "the key resolver")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      let savedMode = env.settings.settings.shortcutMappingMode
      ctx.onCleanup {
        if env.modals.modal != nil { env.modals.dismiss() }
        if env.settings.settings.shortcutMappingMode != savedMode { env.setMappingMode(savedMode) }
      }
      if env.settings.settings.shortcutMappingMode != .modern { env.setMappingMode(.modern) }
      try await ctx.env.ensureForeground(w)
      try ctx.require(ctx.canUseRealInput(w), "Dew in front, for real keys")
      // A field the page had focused: the page gets its caret back with the keyboard, so the leave has to take it out.
      _ = try await ctx.js(b, "document.body.insertAdjacentHTML('afterbegin', '<input id=\"dewesc\">'), document.getElementById('dewesc').focus(), 1")
      let f = try await dock(ctx, b, "right")
      await DevToolsDockE2E.painted(ctx, "docked DevTools", b, in: w)
      @MainActor func responder() -> KeyboardFocusSnapshot.Responder { resolver.snapshot(for: w).responder }
      @MainActor func intoDevTools(_ label: String) async throws {
        // The Elements tree, right of the page.
        let inPanel = NSPoint(x: (f.page.maxX + f.devTools.maxX) / 2, y: f.devTools.midY)
        let hostPoint = b.view.superview.map { b.view.convert(inPanel, to: $0) } ?? inPanel
        try await ctx.waitUntil("\(label): DevTools view ready at click point", timeout: 5, poll: 0.02) {
          b.view.hitTest(hostPoint).map { b.dockedDevToolsContains($0) } ?? false
        }
        await E2EInput.click(at: b.view.convert(inPanel, to: nil), in: w)
        try await ctx.waitUntil("\(label): DevTools has the keyboard", timeout: 5, poll: 0.05) { responder() == .devTools }
      }
      @MainActor func pageField() async -> String? { (try? await ctx.js(b, "document.activeElement && document.activeElement.id"))?.string }

      try await ctx.step("Modern: one Esc stays DevTools'") {
        try await intoDevTools("one Esc")
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        // Negative-assertion soak: verify a single Esc leaves focus in DevTools past the double-Esc window.
        _ = await ctx.poll(timeout: 1) { responder() != .devTools }
        ctx.expectEqual(responder(), .devTools, "one Esc leaves the keyboard in DevTools (its Console drawer)")
        ctx.capture(w, "esc-1-once")
      }
      try await ctx.step("Modern: Esc twice gives the page the keyboard, out of its field") {
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        await ctx.sleep(0.2)   // human double-Esc cadence (0.2 s apart)
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        try await ctx.waitUntil("the page beside DevTools has the keyboard", timeout: 3, poll: 0.05) {
          responder() == .webContent(.primary)
        }
        try await ctx.waitUntil("the page's field was left", timeout: 3, poll: 0.05) { await pageField() != "dewesc" }
        ctx.expect(DewEngineBootstrap.devToolsDockFrames(b)?.devTools != nil, "DevTools stays docked")
        try await self.windowAtRest(ctx, "after double Esc settled", in: w)
        ctx.capture(w, "esc-2-twice")
        let opened: @MainActor () -> Bool = { env.modals.modal?.isLazySearch == true }
        await KeyboardHomeKeys.press(ctx, KeyboardHomeKeys.space, until: opened)
        try await ctx.waitUntil("Space opens Lazy Search", timeout: 3) { opened() }
        env.modals.dismiss()
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { env.modals.modal == nil }
      }
      try await ctx.step("Classic: Esc twice stays DevTools'") {
        env.setMappingMode(.classic)
        try await intoDevTools("Classic")
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        await ctx.sleep(0.2)   // human double-Esc cadence (0.2 s apart)
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        // Negative-assertion soak: verify Classic double-Esc never leaves DevTools.
        _ = await ctx.poll(timeout: 1) { responder() != .devTools }
        ctx.expectEqual(responder(), .devTools, "Classic: the keyboard stays in DevTools")
        ctx.capture(w, "esc-3-classic")
      }
      env.setMappingMode(.modern)
      /// Esc twice, a person's 0.2 s apart, from a point in `h`'s docked DevTools in `window`: then `h`'s page has that
      /// window's keyboard, as `responder`.
      @MainActor func escTwice(_ label: String, _ h: any BrowserHandle, in window: NSWindow, at point: NSPoint,
                               responder expected: KeyboardFocusSnapshot.Responder) async throws {
        let hostPoint = h.view.superview.map { h.view.convert(point, to: $0) } ?? point
        try await ctx.waitUntil("\(label): DevTools view ready at click point", timeout: 5, poll: 0.02) {
          h.view.hitTest(hostPoint).map { h.dockedDevToolsContains($0) } ?? false
        }
        await E2EInput.click(at: h.view.convert(point, to: nil), in: window)
        try await ctx.waitUntil("\(label): its DevTools has the keyboard", timeout: 5, poll: 0.05) {
          resolver.snapshot(for: window).responder == .devTools && window.firstResponder.map(h.dockedDevToolsContains) == true
        }
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        await ctx.sleep(0.2)   // human double-Esc cadence (0.2 s apart)
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        @MainActor func handedOver() -> Bool {
          resolver.snapshot(for: window).responder == expected && app.browserHandle(containing: window.firstResponder ?? window) === h
        }
        if !(await ctx.poll(timeout: 3, interval: 0.05) { handedOver() }) {
          // What has the keys instead.
          let snapshot = resolver.snapshot(for: window)
          ctx.log("\(label): the keyboard is with \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing") "
                  + "(\(snapshot.responder)), focused \(app.focusedArea)")
        }
        try ctx.require(handedOver(), "\(label): its page has the keyboard")
        ctx.expect(docked(h), "\(label): DevTools stays docked")
      }
      try await ctx.step("Modern: the Side Page's DevTools, Esc twice gives the Side Page the keyboard") {
        let sideTab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: a["other"])!), "the side page")
        // A page of Side (a main page in the side pane is put back in Main when its DevTools opens: Chromium activates it).
        sideTab.displayInSideView = true
        app.actions.setSecondary(sideTab, in: try ctx.unwrap(app.currentWorkspace, "workspace"))
        app.effects.setSplitScreen(open: true)
        ctx.onCleanup { app.effects.setSplitScreen(open: false) }
        try await ctx.waitUntil("the side page shows", timeout: 8) {
          d.e2eBrowser(tabID: a["other"]).map { $0.view.window === w && !$0.state.isLoading } ?? false
        }
        let side = try ctx.unwrap(d.e2eBrowser(tabID: a["other"]), "the side page's browser")
        ctx.onCleanup { DewEngineBootstrap.closeDevTools(side) }
        let sf = try await dock(ctx, side, "right")
        await DevToolsDockE2E.painted(ctx, "Side Page DevTools", side, in: w)
        try await escTwice("Side Page", side, in: w, at: NSPoint(x: (sf.page.maxX + sf.devTools.maxX) / 2, y: sf.devTools.midY),
                           responder: .webContent(.secondary))
        ctx.expect(app.currentWorkspace?.liveState.focusedOn == .secondary, "Side Page: Dew's focused pane is the side pane")
        ctx.capture(w, "esc-side-twice")
        DewEngineBootstrap.closeDevTools(side)
        app.effects.setSplitScreen(open: false)
        try await ctx.waitUntil("the side page is put away", timeout: 6) { !app.splitScreenShowsSideTab }
      }
      try await ctx.step("Modern: a mini-window's DevTools, Esc twice gives its page the keyboard, out of its field") {
        await d.e2eOpenMiniWindow(tabID: a["page"])
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: a["page"]), "the mini-window")
        ctx.env.registerOwnWindow(mini)
        ctx.onCleanup { if let tab = app.findTab(UUID(uuidString: a["page"])!) { app.effects.closeMiniWindow(tab) } }
        try await ctx.env.ensureForeground(mini)
        try await ctx.waitUntil("the page and its DevTools are in the mini-window", timeout: 6, poll: 0.1) {
          b.view.window === mini && docked(b)
        }
        _ = try await ctx.js(b, "document.getElementById('dewesc').focus(), 1")
        try await ctx.waitUntil("mini-window page field focused", timeout: 3, poll: 0.05) { await pageField() == "dewesc" }
        let mf = try ctx.unwrap(DewEngineBootstrap.devToolsDockFrames(b), "the mini-window page's frames")
        let tools = try ctx.unwrap(mf.devTools, "DevTools' frame")
        try await escTwice("mini-window", b, in: mini, at: NSPoint(x: (mf.page.maxX + tools.maxX) / 2, y: tools.midY),
                           responder: .webContent(.primary))
        try await ctx.waitUntil("mini-window: the page's field was left", timeout: 3, poll: 0.05) { await pageField() != "dewesc" }
        ctx.capture(mini, "esc-mini-twice")
        if let tab = app.findTab(UUID(uuidString: a["page"])!) { app.effects.closeMiniWindow(tab) }
        try await ctx.env.ensureForeground(w)
      }
      try await ctx.step("Modern: in a Peek, Esc twice gives the Peek's page the keyboard; the Peek stays") {
        let t = try await ctx.workspace(d, "Peek Esc", tree: [("page", [])], urls: [try ctx.fixture("/popup/links.html")])
        let tab = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap { app.library.tab(withID: $0) }, "page")
        try await ctx.clickRow(d, w, t["page"])
        let under = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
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
          tab.pinned = false
          app.preferences.peekPinnedPageLinks = peekLinks
        }
        _ = try await ctx.js(under, "document.getElementById('blank').click(), 1", userGesture: true)
        try await ctx.waitUntil("a Peek shows", timeout: 8) { peek() != nil }
        let p = try ctx.unwrap(peek(), "the Peek")
        try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
        ctx.expect(DewEngineBootstrap.setDevToolsDockSide(p, "bottom"), "docked at the bottom")
        p.showDevTools()
        try await ctx.waitUntil("DevTools docks in the Peek", timeout: 8, poll: 0.05) { docked(p) && p.view.window === w }
        await DevToolsDockE2E.painted(ctx, "the Peek's DevTools", p, in: w)
        let pf = try ctx.unwrap(DewEngineBootstrap.devToolsDockFrames(p), "the Peek's frames")
        let tools = try ctx.unwrap(pf.devTools, "DevTools' frame")
        let below = p.view.isFlipped ? (pf.page.maxY + tools.maxY) / 2 : (pf.page.minY + tools.minY) / 2
        let hostPoint = p.view.superview.map { p.view.convert(NSPoint(x: tools.midX, y: below), to: $0) } ?? NSPoint(x: tools.midX, y: below)
        try await ctx.waitUntil("Peek DevTools view ready at click point", timeout: 5, poll: 0.02) {
          p.view.hitTest(hostPoint).map { p.dockedDevToolsContains($0) } ?? false
        }
        await E2EInput.click(at: p.view.convert(NSPoint(x: tools.midX, y: below), to: nil), in: w)
        try await ctx.waitUntil("DevTools in the Peek has the keyboard", timeout: 5, poll: 0.05) { responder() == .devTools }
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        await ctx.sleep(0.2)   // human double-Esc cadence (0.2 s apart)
        KeyboardHomeKeys.press(KeyboardHomeKeys.escape)
        try await ctx.waitUntil("the Peek's page has the keyboard", timeout: 3, poll: 0.05) {
          resolver.snapshot(for: w).isWebContent && app.browserHandle(containing: w.firstResponder ?? w) === p
        }
        ctx.expect(peek() === p && docked(p), "the Peek and its DevTools stay")
        try await self.windowAtRest(ctx, "Peek after double Esc settled", in: w)
        ctx.capture(w, "esc-peek-twice")
        if let h = peek() { DewEngineBootstrap.closeDevTools(h); app.runtime.closePopup(h); app.cards.topList.dismissPopup(browserID: h.id) }
        try await ctx.waitUntil("the Peek closed", timeout: 5) { peek() == nil }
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

    // ⌃Tab and ⌃⇧Tab step through Recent Pages from docked DevTools too, as Chrome switches tabs from it, in both styles:
    // DevTools has no use for them. Also once Dew has been behind another app (⌘Tab) and comes back: the keyboard returns
    // to DevTools, and the page switching has to work from there.
    s.test("devtools dock: ⌃Tab, ⌃⇧Tab and Classic's ⌃PgDn switch pages from docked DevTools, ⌘Q asks to hold, also after Dew comes back to the front",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground, .realEngine]) { ctx in
      try requireDock(ctx)
      let (d, w, a, b) = try await page(ctx, "Dock recent pages", n: "dock12")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let resolver = try ctx.unwrap(app.commandSystem?.resolver, "the key resolver")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      let savedMode = env.settings.settings.shortcutMappingMode
      ctx.onCleanup { if env.settings.settings.shortcutMappingMode != savedMode { env.setMappingMode(savedMode) } }
      // The other page used just before this one, so it's the one ⌃Tab goes to.
      try await ctx.clickRow(d, w, a["other"])
      try await ctx.waitUntil("on the other page", timeout: 5) { d.e2eActiveTabID() == a["other"] }
      try await ctx.clickRow(d, w, a["page"])
      try await ctx.waitUntil("back on the page", timeout: 5) { d.e2eActiveTabID() == a["page"] }
      _ = try await dock(ctx, b, "right")
      try await ctx.env.ensureForeground(w)
      try ctx.require(ctx.canUseRealInput(w), "Dew in front, for real keys")
      await DevToolsDockE2E.painted(ctx, "docked DevTools", b, in: w)
      @MainActor func intoDevTools(_ label: String) async throws {
        // The switcher a page switch showed has gone.
        try await ctx.waitUntil("\(label): no switcher over the window", timeout: 3) { !env.recentPages.isVisible }
        let now = try ctx.unwrap(DewEngineBootstrap.devToolsDockFrames(b), "\(label): DevTools' frames")
        let tools = try ctx.unwrap(now.devTools, "\(label): DevTools docked")
        // A click on the Elements tree, right of the page, as a person gives DevTools the keyboard.
        let inPanel = NSPoint(x: (now.page.maxX + tools.maxX) / 2, y: tools.midY)
        // Once its page shows again, DevTools is back at that point a moment later (about 0.1 s): a click before then
        // goes to the page.
        let hostPoint = b.view.superview.map { b.view.convert(inPanel, to: $0) } ?? inPanel
        try await ctx.waitUntil("\(label): DevTools is back at the point", timeout: 3, poll: 0.02) {
          b.view.hitTest(hostPoint).map { b.dockedDevToolsContains($0) } ?? false
        }
        await E2EInput.click(at: b.view.convert(inPanel, to: nil), in: w)
        try await ctx.waitUntil("\(label): DevTools has the keyboard", timeout: 5, poll: 0.05) {
          resolver.snapshot(for: w).responder == .devTools
        }
      }
      /// `modifiers` + Tab from docked DevTools goes to another page, and ⌃Tab from there comes back to the page.
      @MainActor func switches(_ label: String, _ modifiers: NSEvent.ModifierFlags) async throws {
        await E2EInput.press(.tab, modifiers: modifiers, in: w)
        let went = await ctx.poll(timeout: 3, interval: 0.05) { d.e2eActiveTabID() != a["page"] }
        ctx.expect(went, "\(label): another page shows",
                   "still on the page, keyboard \(resolver.snapshot(for: w).responder), switcher open \(env.recentPages.isOpen)")
        if env.recentPages.isOpen { env.recentPages.cancel() }
        guard went else { return }
        await E2EInput.press(.tab, modifiers: .control, in: w)
        try await ctx.waitUntil("\(label): ⌃Tab from that page comes back", timeout: 3) { d.e2eActiveTabID() == a["page"] }
        ctx.expect(DewEngineBootstrap.devToolsDockFrames(b)?.devTools != nil, "\(label): DevTools is still docked on the page")
      }

      for mode in [ShortcutMappingMode.modern, .classic] {
        try await ctx.step("\(mode.title): ⌃Tab and ⌃⇧Tab from docked DevTools") {
          if env.settings.settings.shortcutMappingMode != mode { env.setMappingMode(mode) }
          try await intoDevTools("\(mode.title) ⌃Tab")
          try await switches("\(mode.title) ⌃Tab", .control)
          try await intoDevTools("\(mode.title) ⌃⇧Tab")
          try await switches("\(mode.title) ⌃⇧Tab", [.control, .shift])
        }
      }
      // Classic's ⌃PgDn, Chrome's next tab: the next page in the sidebar, and ⌃PgUp from it comes back.
      try await ctx.step("Classic: ⌃PgDn from docked DevTools") {
        try await intoDevTools("Classic ⌃PgDn")
        await E2EInput.press(.pageDown, modifiers: .control, in: w)
        let went = await ctx.poll(timeout: 3, interval: 0.05) { d.e2eActiveTabID() == a["other"] }
        ctx.expect(went, "Classic ⌃PgDn: the next page shows", "keyboard \(resolver.snapshot(for: w).responder)")
        guard went else { return }
        await E2EInput.press(.pageUp, modifiers: .control, in: w)
        try await ctx.waitUntil("Classic ⌃PgUp from that page comes back", timeout: 3) { d.e2eActiveTabID() == a["page"] }
        ctx.expect(DewEngineBootstrap.devToolsDockFrames(b)?.devTools != nil, "Classic ⌃PgDn: DevTools is still docked on the page")
      }
      env.setMappingMode(savedMode)
      // ⌘Q from docked DevTools: Dew's hold-to-quit card, as from a page. A quick press doesn't quit (never here:
      // quitting is stubbed).
      try await ctx.step("⌘Q from docked DevTools") {
        let terminate = env.terminate
        var quit = false
        env.terminate = { quit = true }
        defer { env.terminate = terminate }
        try ctx.require(!env.settings.settings.blockAccidentalQuitProtection, "quit protection on")
        try await intoDevTools("⌘Q")
        await E2EInput.press("q", modifiers: .command, in: w)
        let card = await ctx.poll(timeout: 0.8, interval: 0.02) { env.modals.modal == .quitting }
        ctx.expect(card, "⌘Q: the hold-to-quit card shows", "keyboard \(resolver.snapshot(for: w).responder)")
        try await ctx.waitUntil("⌘Q: the card goes once the hold time is up", timeout: 3) { env.modals.modal != .quitting }
        ctx.expect(!quit, "⌘Q: a quick press doesn't quit")
      }
      // As ⌘Tab: another app in front, then Dew again. Wherever the keyboard comes back (DevTools, or the page Dew puts
      // it on), ⌃Tab switches.
      try await ctx.step("Dew behind another app and back: ⌃Tab switches pages") {
        try await intoDevTools("before ⌘Tab")
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        let behind = await ctx.poll(timeout: 5) { !NSApp.isActive }
        if behind { _ = await ctx.poll(timeout: 2) { !w.isKeyWindow } }
        try await ctx.env.ensureForeground(w, timeout: 5)
        ctx.log("behind another app: \(behind); back in front, the keyboard is in \(resolver.snapshot(for: w).responder)")
        ctx.capture(w, "recent-pages-back-in-front")
        try await switches("after ⌘Tab", .control)
      }
    }

    // DevTools takes the keyboard as ⌥⌘J or ⌥⌘I opens it docked, and docked or in a window of its own it has its
    // right-click menu and the Edit keys in its Console prompt, Classic and Modern: what Chrome does. The prompt's text
    // runs in the page on ⏎, so the page's title says what the prompt held. Docked needs the update of engine patch 0057.
    s.test("devtools dock: ⌥⌘J ⌥⌘I give docked DevTools the keyboard; docked and in a window, right-click and ⌘A ⌘C ⌘X ⌘V ⌘Z ⇧⌘Z ⌘F are DevTools'",
           timeout: 180, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      try requireDock(ctx)
      let (_, w, a, b) = try await page(ctx, "Dock edit keys", n: "dock10")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "commands")
      let env = system.env
      let tab = try ctx.unwrap(UUID(uuidString: a["page"]).flatMap(app.findTab), "the page's tab")
      let savedMode = env.settings.settings.shortcutMappingMode
      let savedClipboard = NSPasteboard.general.string(forType: .string)
      ctx.onCleanup {
        if env.settings.settings.shortcutMappingMode != savedMode { env.setMappingMode(savedMode) }
        tab.liveState.isFinding = false
        NSPasteboard.general.clearContents()
        if let savedClipboard { NSPasteboard.general.setString(savedClipboard, forType: .string) }
      }
      @MainActor func title() async -> String { (try? await ctx.js(b, "document.title").string) ?? "" }
      @MainActor func press(_ c: Character, _ m: NSEvent.ModifierFlags = .command, in window: NSWindow) async {
        await E2EInput.press(c, modifiers: m, in: window)
        await ctx.sleep(0.08)   // Chromium DevTools Console editor inter-keystroke pacing
      }
      @MainActor func counters() -> String {
        "menu \(system.monitor.menuKeyEquivalents) redispatch \(system.monitor.droppedRedispatches) missed \(system.monitor.missedByMonitors) "
          + "last command \(env.lastExecutedCommandID?.rawValue ?? "nil") responder \(system.resolver.snapshot(for: NSApp.keyWindow).responder)"
      }
      /// ⏎ runs the prompt's text in the page: its title is then `expected`.
      @MainActor func runs(_ description: String, _ expected: String, in window: NSWindow, required: Bool = false) async throws {
        await E2EInput.press(.returnKey, in: window)
        let ran = await ctx.poll(timeout: 4, interval: 0.05) { await title() == expected }
        let now = await title()
        if required { try ctx.require(ran, description, "title '\(now)', \(counters())") }
        else { ctx.expect(ran, description, "title '\(now)', \(counters())") }
      }
      /// A right-click at `point` (window coordinates): the titles of the menu it opens (nil: none in 2 s), closed again.
      /// `capture`: the screen with the menu open, under that name (a window's capture leaves menus out).
      @MainActor func rightClickMenu(at point: NSPoint, in window: NSWindow, capture: String? = nil) async -> [String]? {
        let seen = DevToolsMenuSeen()
        if let capture, let screen = window.screen { seen.open = { _ = ctx.captureScreen(screen, capture) } }
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
          guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
          nonisolated(unsafe) let tracked = menu
          RunLoop.main.add(Timer(timeInterval: 0.15, repeats: false) { _ in
            MainActor.assumeIsolated {
              seen.titles = tracked.items.map { $0.isSeparatorItem ? "—" : $0.title }
              seen.open?()
              tracked.cancelTracking()
            }
          }, forMode: .common)
        }
        let endObserver = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
          guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
          MainActor.assumeIsolated { seen.ended = true }
        }
        defer {
          NotificationCenter.default.removeObserver(observer)
          NotificationCenter.default.removeObserver(endObserver)
        }
        SyntheticInput.mouse(.rightMouseDown, at: point, in: window, post: true)
        SyntheticInput.mouse(.rightMouseUp, at: point, in: window, post: true)
        _ = await ctx.poll(timeout: 2) { seen.titles != nil && seen.ended }
        // The menu's window outlives its tracking while it fades (about a quarter second on macOS 26), and a click meanwhile
        // goes to it, not to DevTools: the next input waits until it's gone. Known by its level as well as its class's name.
        @MainActor func menuWindows() -> [NSWindow] {
          NSApp.windows.filter {
            $0.isVisible && ($0.level == .popUpMenu || String(describing: type(of: $0)).contains("PopupMenuWindow"))
          }
        }
        let t0 = ProcessInfo.processInfo.systemUptime
        if await ctx.poll(timeout: 2, interval: 0.02, { menuWindows().isEmpty }) {
          ctx.log(String(format: "the menu's window went %.0f ms after its tracking ended", (ProcessInfo.processInfo.systemUptime - t0) * 1000))
        } else {
          ctx.log("the menu's window was still up 2 s after its tracking ended: "
                  + menuWindows().map { "\(type(of: $0)) level \($0.level.rawValue)" }.joined(separator: ", "))
        }
        return seen.titles
      }
      /// ⌘K clears the Console, so its prompt is the line at `prompt`; text typed there and selected with ⌘A, then
      /// right-clicked: the menu is for the selection and has none of the items Dew removes from a page's (Search for…,
      /// Go to…, which open Chrome's own tabs).
      @MainActor func selectionMenus(_ label: String, prompt: NSPoint, in window: NSWindow, capture: String? = nil) async {
        await press("k", in: window)
        await ctx.sleep(0.15)   // DevTools Console clear settles inside devtools://
        for text in ["devtools selection words", "https://example.com/"] {
          await ctx.typeKeys(text, in: window)
          await press("a", in: window)
          let selected = await rightClickMenu(at: prompt, in: window, capture: text.hasPrefix("https") ? capture : nil) ?? []
          ctx.log("\(label) right-click on '\(text)' selected: \(selected.joined(separator: " | "))")
          ctx.expect(selected.contains { $0.contains(text) }, "\(label): the menu is for the selected '\(text)'",
                     selected.joined(separator: " | "))
          ctx.expect(!selected.contains { $0.hasPrefix("Search ") || $0.hasPrefix("Go to") },
                     "\(label): DevTools' menu on '\(text)' has no Search for… or Go to…", selected.joined(separator: " | "))
          await press("a", in: window)
          await E2EInput.press(.delete, in: window)
          await ctx.sleep(0.08)   // Console prompt delete pacing
        }
      }
      /// `capture`: the window as ⌘V leaves the prompt, under that name.
      @MainActor func editKeys(_ place: String, in window: NSWindow, capture: String? = nil) async throws {
        let label = "\(env.settings.settings.shortcutMappingMode.title), \(place)"
        let tag = String(place.prefix(1)) + String(env.settings.settings.shortcutMappingMode.title.prefix(1))
        // Typing reaches the prompt.
        await ctx.typeKeys("document.title='t\(tag)'", in: window)
        try await runs("\(label): typed text runs in the Console prompt", "t\(tag)", in: window, required: true)
        // ⌘A ⌘C copy the prompt's text.
        NSPasteboard.general.clearContents()
        await ctx.typeKeys("'c\(tag)'", in: window)
        await press("a", in: window)
        await press("c", in: window)
        let copied = await ctx.poll(timeout: 3, interval: 0.05) { NSPasteboard.general.string(forType: .string) == "'c\(tag)'" }
        ctx.expect(copied, "\(label): ⌘A ⌘C copy the prompt's text",
                   "clipboard '\(NSPasteboard.general.string(forType: .string) ?? "nil")', \(counters())")
        // ⌘A ⌘V replace it with the clipboard's. Chrome's Console refuses pastes on a profile that has run few commands in it
        // until "allow pasting" is typed (its self-XSS warning): typed here as a person would, harmless once it's off.
        await press("a", in: window)
        await press("v", in: window)
        await press("a", in: window)
        await ctx.typeKeys("allow pasting", in: window)
        await E2EInput.press(.returnKey, in: window)
        await ctx.sleep(0.15)   // DevTools self-XSS prompt acknowledgment inside devtools://
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("document.title='v\(tag)'", forType: .string)
        await press("a", in: window)
        await press("v", in: window)
        if let capture {
          try await self.windowAtRest(ctx, "paste capture settled", in: window)
          ctx.capture(window, capture)
        }
        try await runs("\(label): ⌘V pastes into the prompt", "v\(tag)", in: window)
        // ⌘A ⌘X cut it: on the clipboard, gone from the prompt (⏎ runs nothing, then the next line runs alone).
        await ctx.typeKeys("document.title='x\(tag)'", in: window)
        await press("a", in: window)
        await press("x", in: window)
        let cut = await ctx.poll(timeout: 3, interval: 0.05) { NSPasteboard.general.string(forType: .string) == "document.title='x\(tag)'" }
        ctx.expect(cut, "\(label): ⌘X puts the prompt's text on the clipboard",
                   "clipboard '\(NSPasteboard.general.string(forType: .string) ?? "nil")', \(counters())")
        await ctx.typeKeys("document.title='y\(tag)'", in: window)
        try await runs("\(label): ⌘X took the text out of the prompt", "y\(tag)", in: window)
        // ⌘Z brings deleted text back; ⇧⌘Z takes it out again.
        let command = env.lastExecutedCommandID
        await ctx.typeKeys("document.title='z\(tag)'", in: window)
        await press("a", in: window)
        await E2EInput.press(.delete, in: window)
        await ctx.sleep(0.06)   // CodeMirror delete before undo
        await press("z", in: window)
        try await runs("\(label): ⌘Z undoes the prompt's delete", "z\(tag)", in: window)
        await ctx.typeKeys("document.title='r\(tag)'", in: window)
        await press("a", in: window)
        await E2EInput.press(.delete, in: window)
        await ctx.sleep(0.06)   // CodeMirror delete before undo/redo
        await press("z", in: window)
        await press("z", [.command, .shift], in: window)
        await ctx.typeKeys("document.title='s\(tag)'", in: window)
        try await runs("\(label): ⇧⌘Z redoes the delete", "s\(tag)", in: window)
        ctx.expect(env.lastExecutedCommandID == command, "\(label): no Dew command ran (⌘Z isn't Dew's undo)",
                   env.lastExecutedCommandID?.rawValue ?? "nil")
        // ⌘F is DevTools' own search, not the page's find bar.
        await press("f", in: window)
        _ = await ctx.poll(timeout: 0.15) { tab.liveState.isFinding }
        ctx.expect(!tab.liveState.isFinding, "\(label): ⌘F doesn't open the page's find bar", counters())
        await E2EInput.press(.escape, in: window)
        await ctx.sleep(0.1)   // DevTools internal search bar close pacing
      }

      try await ctx.env.ensureForeground(w)
      for mode in [ShortcutMappingMode.classic, .modern] {
        if env.settings.settings.shortcutMappingMode != mode { env.setMappingMode(mode) }
        try await ctx.step("\(mode.title): docked") {
          ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "right"), "docked right")
          // From the page, as a person would: ⌥⌘J opens the Console docked and ⌥⌘I the inspector, each with the keyboard, as
          // in Chrome. ⌥⌘J's typing then runs in the Console's prompt with no click.
          for key in ["⌥⌘J", "⌥⌘I"] {
            await E2EInput.click(at: b.view.convert(NSPoint(x: b.view.bounds.midX, y: b.view.bounds.midY), to: nil), in: w)
            try await ctx.waitUntil("\(key): the page has the keyboard first", timeout: 3, poll: 0.05) {
              system.resolver.snapshot(for: w).responder == .webContent(.primary)
            }
            await E2EInput.press(key == "⌥⌘J" ? "j" : "i", modifiers: [.command, .option], in: w)
            try await ctx.waitUntil("\(key) opens DevTools docked", timeout: 8, poll: 0.05) { DewEngineBootstrap.devToolsDockFrames(b)?.devTools != nil }
            let took = await ctx.poll(timeout: 3, interval: 0.05) { system.resolver.snapshot(for: w).responder == .devTools }
            ctx.expect(took, "\(mode.title): \(key) gives docked DevTools the keyboard", counters())
            if key == "⌥⌘J" {
              await ctx.sleep(0.6)   // DevTools JS Console prompt initializes asynchronously inside devtools://
              let tag = "j" + String(mode.title.prefix(1))
              await ctx.typeKeys("document.title='\(tag)'", in: w)
              try await runs("\(mode.title): after ⌥⌘J, typing runs in the Console's prompt", tag, in: w)
              ctx.capture(w, "docked-console-\(mode.title)")
              // The rest needs the update of engine patch 0057 (pending): without it, docked DevTools' Edit keys, Dew's ⌘
              // shortcuts from it and its right-click do nothing, so they're left out and the rest of the test runs.
              if !DewEngineCore.devToolsDockedKeysAndMenu {
                ctx.log("\(mode.title): engine without the 0057 update: docked ⌘L, right-click, Edit keys and selection menus skipped")
              } else {
                // Dew's shortcuts still work from there: ⌘L opens the address bar, as Chrome's focuses its omnibox. (Without
                // ⌥⌘J's keyboard, a click into the panel puts it there, as a person would.)
                if system.resolver.snapshot(for: w).responder != .devTools, let f = DewEngineBootstrap.devToolsDockFrames(b), let tools = f.devTools {
                  let host = b.view
                  await E2EInput.click(at: host.convert(NSPoint(x: (f.page.maxX + tools.maxX) / 2, y: host.isFlipped ? tools.maxY - 40 : tools.minY + 40), to: nil), in: w)
                  _ = await ctx.poll(timeout: 2, interval: 0.05) { system.resolver.snapshot(for: w).responder == .devTools }
                }
                let before = counters()
                await press("l", in: w)
                let opened = await ctx.poll(timeout: 2, interval: 0.05) { env.modals.modal != nil }
                ctx.expect(opened, "\(mode.title): after ⌥⌘J, ⌘L opens the address bar", "before: \(before); after: \(counters())")
                if opened {
                  await E2EInput.press(.escape, in: NSApp.keyWindow ?? w)
                  _ = await ctx.poll(timeout: 2) { env.modals.modal == nil }
                }
                // Its right-click menu and the Edit keys, as in DevTools' own window (the update of engine patch 0057). DevTools' view
                // spans the whole host and draws around the page: its panel is right of the page.
                let f = try ctx.unwrap(DewEngineBootstrap.devToolsDockFrames(b), "DevTools' panel")
                let tools = try ctx.unwrap(f.devTools, "DevTools' frame")
                let inPanel = b.view.convert(NSPoint(x: (f.page.maxX + tools.maxX) / 2, y: b.view.isFlipped ? tools.maxY - 60 : tools.minY + 60), to: nil)
                let titles = await rightClickMenu(at: inPanel, in: w, capture: "docked-menu-\(mode.title)")
                ctx.log("\(mode.title) docked right-click: \(titles.map { $0.joined(separator: " | ") } ?? "no menu")")
                ctx.expect(titles?.isEmpty == false, "\(mode.title): a right-click in docked DevTools shows its menu")
                await E2EInput.click(at: inPanel, in: w)   // the keyboard back in the Console
                if !(await ctx.poll(timeout: 0.5, interval: 0.05) { system.resolver.snapshot(for: w).responder == .devTools }) {
                  await E2EInput.click(at: inPanel, in: w)
                  _ = await ctx.poll(timeout: 1, interval: 0.05) { system.resolver.snapshot(for: w).responder == .devTools }
                }
                await ctx.sleep(0.1)   // Console prompt focus settles inside devtools://
                try await editKeys("docked", in: w, capture: "docked-paste-\(mode.title)")
                await E2EInput.click(at: inPanel, in: w)
                let promptLine = b.view.convert(NSPoint(x: f.page.maxX + 60, y: b.view.isFlipped ? tools.minY + 69 : tools.maxY - 69), to: nil)
                await selectionMenus("\(mode.title), docked", prompt: promptLine, in: w, capture: "docked-selection-menu-\(mode.title)")
              }
            }
            DewEngineBootstrap.closeDevTools(b)
            _ = await ctx.poll(timeout: 5) {
              DewEngineBootstrap.diagnostics(b)["devToolsOpen"] as? Bool == false && DewEngineBootstrap.devToolsDockFrames(b)?.devTools == nil
            }
            await ctx.sleep(0.25)  // The front end can write its dock side as it goes; nothing tells when.
          }
        }
        try await ctx.step("\(mode.title): in a window") {
          ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "undocked"), "undocked")
          let before = Set(NSApp.windows.map(ObjectIdentifier.init))
          b.showDevToolsConsole()
          var window: NSWindow?
          try await ctx.waitUntil("the Console opens in a window", timeout: 8, poll: 0.1) {
            window = shownWindows(since: before).first
            return window != nil
          }
          let tools = try ctx.unwrap(window, "DevTools' window")
          ctx.onCleanup { if tools.isVisible { tools.close() } }
          try await ctx.env.ensureForeground(tools)
          await ctx.sleep(0.8)   // DevTools JS Console prompt initializes asynchronously inside devtools://
          let content = try ctx.unwrap(tools.contentView, "its view")
          await E2EInput.click(at: content.convert(NSPoint(x: content.bounds.midX, y: content.isFlipped ? content.bounds.maxY - 40 : 40), to: nil),
                               in: tools)
          await ctx.sleep(0.2)   // Console prompt focus settles inside devtools://
          ctx.capture(tools, "window-console-\(mode.title)")
          let inWindow = content.convert(NSPoint(x: content.bounds.midX, y: content.isFlipped ? content.bounds.maxY - 60 : 60), to: nil)
          let titles = await rightClickMenu(at: inWindow, in: tools)
          ctx.log("\(mode.title) window right-click: \(titles.map { $0.joined(separator: " | ") } ?? "no menu")")
          ctx.expect(titles?.isEmpty == false, "\(mode.title): a right-click in DevTools' window shows its menu")
          await E2EInput.click(at: inWindow, in: tools)
          await selectionMenus("\(mode.title), window", prompt: NSPoint(x: 60, y: tools.frame.height - 98), in: tools)
          await E2EInput.click(at: inWindow, in: tools)
          await ctx.sleep(0.15)   // Console prompt focus settles inside devtools://
          try await editKeys("window", in: tools)
          tools.performClose(nil)
          _ = await ctx.poll(timeout: 5) { DewEngineBootstrap.diagnostics(b)["devToolsOpen"] as? Bool == false && !tools.isVisible }
          await ctx.sleep(0.25)  // Its dock side written, as above.
          try await ctx.env.ensureForeground(w)
        }
      }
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
      if let w = b.view.window { await DevToolsDockE2E.painted(ctx, "docked DevTools before toggle", b, in: w) }
      env.run(.showInspectorMain)
      try await ctx.waitUntil("⌥⌘I again closes docked DevTools", timeout: 5, poll: 0.05) { !docked() && !open() }
      env.run(.showInspectorMain)
      try await ctx.waitUntil("and a third opens it again", timeout: 5, poll: 0.05) { docked() }
      DewEngineBootstrap.closeDevTools(b)
      try await ctx.waitUntil("closed", timeout: 5, poll: 0.05) { !open() }
      // The front end writes its own dock side as it goes: wait for any closing async pref write before setting undocked.
      await ctx.sleep(1)

      ctx.expect(DewEngineBootstrap.setDevToolsDockSide(b, "undocked"), "undocked")
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      @MainActor func windows() -> [NSWindow] {
        shownWindows(since: before)
      }
      env.run(.showInspectorMain)
      _ = await ctx.poll(timeout: 5, interval: 0.05) { windows().count == 1 || docked() }
      try ctx.require(windows().count == 1, "⌥⌘I opens DevTools' window", docked() ? "it docked instead" : "nothing opened")
      let window = windows()[0]
      ctx.onCleanup { if window.isVisible { window.close() } }
      await DevToolsDockE2E.painted(ctx, "undocked DevTools window", b, in: window)
      env.run(.showInspectorMain)
      // Negative-assertion soak: verify ⌥⌘I again keeps the same single window visible and open.
      _ = await ctx.poll(timeout: 1) { windows().count != 1 || !window.isVisible || !open() }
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
            window = shownWindows(since: before).first
            return DewEngineBootstrap.devToolsDockFrames(b)?.devTools != nil || window != nil
          }
          let took = ProcessInfo.processInfo.systemUptime - t0
          ctx.log("\(side) open \(open): \(Int(took * 1000)) ms")
          ctx.expect(there && took < 1, "\(side) open \(open): DevTools there in \(Int(took * 1000)) ms (under 1000)")
          if let window { window.performClose(nil) } else { DewEngineBootstrap.closeDevTools(b) }
          _ = await ctx.poll(timeout: 5) {
            DewEngineBootstrap.diagnostics(b)["devToolsOpen"] as? Bool == false
              && DewEngineBootstrap.devToolsDockFrames(b)?.devTools == nil
              && (window?.isVisible != true)
          }
          await ctx.sleep(0.5)  // Its dock side written, before the next is set.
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
        window = shownWindows(since: windows).first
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
      // Negative-assertion soak: verify no stray DevTools window appears after closing the page.
      _ = await ctx.poll(timeout: 1) { !shownWindows(since: before).isEmpty }
      let shown = shownWindows(since: before)
      for x in shown {
        ctx.log("shown after the close: \(type(of: x)) \(NSStringFromRect(x.frame)) title \"\(x.title)\" level \(x.level.rawValue)")
        ctx.capture(x, "after-close-\(type(of: x))")
      }
      ctx.expect(shown.isEmpty, "no DevTools window shows for the closed page")

      // ⋮ › undock, then ⋮ › dock right from its window.
      try await ctx.clickRow(d, w, a["other"])
      let other = try await ctx.readyBrowser(d, w, a["other"])
      ctx.onCleanup { DewEngineBootstrap.closeDevTools(other) }
      let f = try await dock(ctx, other, "right")
      await ctx.sleep(2)   // DevTools HTML toolbar inside devtools:// renders asynchronously before coordinate click
      let host = other.view
      /// A point from the docked panel's top-right corner (x left, y down), in the window.
      @MainActor func panel(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint {
        host.convert(NSPoint(x: f.devTools.maxX - dx, y: host.isFlipped ? f.devTools.minY + dy : f.devTools.maxY - dy), to: nil)
      }
      let windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
      await E2EInput.click(at: panel(46, 13), in: w)       // ⋮ (docked, a ✕ comes after it)
      await ctx.sleep(1)   // DevTools HTML ⋮ menu renders asynchronously inside devtools://
      await E2EInput.click(at: panel(121, 47), in: w)      // Dock side's first button: undock
      var window: NSWindow?
      try await ctx.waitUntil("⋮ › undock moves DevTools to a window of its own", timeout: 8, poll: 0.1) {
        window = shownWindows(since: windowsBefore).first
        return window != nil && DewEngineBootstrap.devToolsDockFrames(other)?.devTools == nil
      }
      let tools = try ctx.unwrap(window, "DevTools' window")
      ctx.onCleanup { if tools.isVisible { tools.close() } }
      try await ctx.env.ensureForeground(tools)
      await ctx.sleep(2)   // undocked DevTools HTML toolbar renders asynchronously before coordinate click
      ctx.capture(tools, "undocked-from-menu")
      let content = try ctx.unwrap(tools.contentView, "its view")
      @MainActor func inWindow(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint {
        content.convert(NSPoint(x: content.bounds.maxX - dx, y: content.isFlipped ? dy : content.bounds.maxY - dy), to: nil)
      }
      await E2EInput.click(at: inWindow(16, 13), in: tools)   // ⋮, the last button in a window of its own
      await ctx.sleep(1)   // DevTools HTML ⋮ menu renders asynchronously inside devtools://
      ctx.capture(tools, "undocked-menu")
      await E2EInput.click(at: inWindow(38, 47), in: tools)   // Dock side's last button: dock to the right
      try await ctx.waitUntil("⋮ › dock right puts it back beside the page", timeout: 8, poll: 0.1) {
        !tools.isVisible && DewEngineBootstrap.devToolsDockFrames(other)?.devTools != nil
      }
      try await ctx.env.ensureForeground(w)
      await DevToolsDockE2E.painted(ctx, "redocked DevTools", other, in: w)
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
      await ctx.sleep(2)   // DevTools HTML toolbar inside devtools:// renders asynchronously before coordinate click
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
      await ctx.sleep(1)   // DevTools HTML ⋮ menu renders asynchronously inside devtools://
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
      await DevToolsDockE2E.painted(ctx, "docked bottom", b, in: w)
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

  /// DevTools' front end is up and painted (its own process draws it, well after its frames are in place; no layer of
  /// Dew's says when): `window`'s picture holds still, with a toolbar's many colors along the top of `b`'s DevTools, or
  /// of its page when none is open. Logs a wait that runs out; what follows it checks.
  static func painted(_ ctx: E2EContext, _ what: String, _ b: any BrowserHandle, in window: NSWindow) async {
    var last: CGImage?, still = 0
    let ok = await ctx.poll(timeout: 8, interval: 0.1) {
      E2ESettledCapture.recomposite(window)
      guard let now = E2ECapture.windowImage(window), let content = window.contentView else { return false }
      still = last.map { E2ESettledCapture.same($0, now) } == true ? still + 1 : 0
      last = now
      guard still >= 2 else { return false }  // Under the half second of a caret's blink.
      let ownWindow = b.view.window !== window
      let view = ownWindow ? content : b.view
      var area = view.bounds
      if ownWindow {
        area.origin.x += 100  // Past the window's own buttons.
        area.size.width -= 100
      } else if let f = DewEngineBootstrap.devToolsDockFrames(b), let tools = f.devTools {
        area = tools
        if f.page.minX > tools.minX + 40 {
          area.size.width = f.page.minX - tools.minX
        } else if f.page.maxX < tools.maxX - 40 {
          area = NSRect(x: f.page.maxX, y: tools.minY, width: tools.maxX - f.page.maxX, height: tools.height)
        } else {
          area.size.height = tools.height - f.page.height
          if view.isFlipped { area.origin.y = f.page.maxY }
        }
      }
      var colors = Set<String>()
      for x in stride(from: area.minX + 2, to: area.maxX, by: 5) {
        for dy in stride(from: CGFloat(4), to: min(70, area.height), by: 5) {
          let y = view.isFlipped ? area.minY + dy : area.maxY - dy
          if let pixel = E2ECapture.pixel(in: view, at: NSPoint(x: x, y: y), image: now) { colors.insert("\(pixel)") }
        }
      }
      return colors.count > 8
    }
    if !ok { ctx.log("\(what): not seen painted and still in 8 s") }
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


@MainActor private final class DevToolsMenuSeen {
  var titles: [String]?
  var ended = false
  var open: (@MainActor () -> Void)?
}
