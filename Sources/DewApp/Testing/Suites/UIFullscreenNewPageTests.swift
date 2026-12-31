#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// ⌘T in a page's own full screen, as in Chrome: the page has it first; when it passes on it, the page leaves full screen
/// and a New Page opens in its browser window, with what's typed right behind ⌘T in its search. (On a WebKit page:
/// `webkit-routing/fullscreen on a WebKit page: ⌘T*`; a playing video left that way: `ui/now playing: ⌘T*`.)
extension UISuites {
  func addFullscreenNewPageTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine, .foreground]

    s.test("html fullscreen: ⌘T is the page's first; passed on, it leaves full screen for a New Page with what's typed right after",
           timeout: 120, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Fullscreen new page", tree: [("A", [])])
      let id = t.order[0]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "the page")
      ctx.onCleanup {
        app.commandSystem?.env.modals.dismiss()
        if b.state.isFullscreen { b.exitFullscreen(); await ctx.sleep(1) }
      }
      let video = try await ctx.enterHTMLFullscreen(d, w, id, b)

      // The page uses ⌘T: nothing of Dew's happens, and what's typed goes to the page.
      _ = try await ctx.js(b, FullscreenNewPage.takesNewPageKey)
      await FullscreenNewPage.typed("abc", after: "t", in: video)
      try await ctx.waitUntil("the page has ⌘T and what's typed after it", timeout: 5) {
        try await ctx.js(b, "window.__typed") == .string("abc")
      }
      ctx.expect(try await ctx.js(b, "window.__newPageKeys === 1") == .bool(true), "the page saw ⌘T once")
      ctx.expect(b.state.isFullscreen && b.view.window === video, "it stays in full screen")
      ctx.expect(app.currentWorkspace?.tabs.contains(where: \.isFreshNewPage) == false, "no New Page")

      // It passes on ⌘T: out of full screen, one New Page however long it's held, all that's typed in its search.
      _ = try await ctx.js(b, "(window.__takes = false, true)")
      try await FullscreenNewPage.expectNewPage(ctx, app, w, leaving: tab, from: video)
      try await ctx.waitUntil("the page is back in the browser window's hands, in no window of its own", timeout: 5) {
        d.e2eHTMLFullscreenWindow(tabID: id) == nil && !b.state.isFullscreen
      }
      await d.e2eSelectTab(id: id)
      try await ctx.waitUntil("and shows there when picked", timeout: 5) { b.view.window === w && app.displayedPrimaryTab === tab }
    }

    s.test("html fullscreen: ⌘T in a mini-window's page in full screen opens the New Page in the browser window", timeout: 120, requires: web) { ctx in
      try await FullscreenNewPage.fromMiniWindow(ctx, browserWindow: .shown)
    }
    // (With every browser window closed: `ui-closed-windows/⌘T in a mini-window's page in full screen*`.)
    s.test("html fullscreen: ⌘T in a mini-window's page in full screen, the browser window minimized, brings it back with the New Page",
           timeout: 120, requires: web) { ctx in
      try await FullscreenNewPage.fromMiniWindow(ctx, browserWindow: .minimized)
    }
  }
}

/// What the ⌘T-in-full-screen specs share (`UISuites.addFullscreenNewPageTests`, `webkit-routing`).
@MainActor enum FullscreenNewPage {
  /// The page takes ⌘T while `__takes`, and notes what's typed.
  static let takesNewPageKey = """
    (() => { window.__takes = true; window.__newPageKeys = 0; window.__typed = '';
      document.addEventListener('keydown', e => {
        if (e.metaKey) { if (e.key === 't') { window.__newPageKeys++; if (window.__takes) e.preventDefault(); } }
        else if (e.key.length === 1) window.__typed += e.key;
      }, true); return true })()
    """

  /// ⌘ and `key`, then `text` at a fast typist's pace, each to the window with the keyboard by then, as a person's keys
  /// go: from the moment the page has ⌘T, through the way out of full screen, until the New Page has the caret.
  static func typed(_ text: String, after key: Character, holding repeats: Int = 0, in window: NSWindow) async {
    func post(_ events: [NSEvent]) { for event in events { NSApp.postEvent(event, atStart: false) } }
    var opener = CommandTrackSuites.keyEvents(key, modifiers: .command, in: window)
    if repeats > 0, let down = opener.first(where: { $0.type == .keyDown }) {
      let held = (0..<repeats).compactMap { n in
        NSEvent.keyEvent(with: .keyDown, location: down.locationInWindow, modifierFlags: down.modifierFlags,
                         timestamp: down.timestamp + Double(n + 1) * 0.03, windowNumber: down.windowNumber, context: nil,
                         characters: down.characters ?? "", charactersIgnoringModifiers: down.charactersIgnoringModifiers ?? "",
                         isARepeat: true, keyCode: down.keyCode)
      }
      opener.insert(contentsOf: held, at: opener.firstIndex { $0.type == .keyUp } ?? opener.count)
    }
    post(opener)
    for character in text {
      try? await Task.sleep(for: .milliseconds(70))
      post(CommandTrackSuites.keyEvents(character, in: NSApp.keyWindow ?? window))
    }
  }

  /// The browser window as ⌘T is pressed in a mini-window's page in full screen.
  enum BrowserWindowState { case shown, minimized, closed }

  /// ⌘T in a mini-window's page in full screen: the page's first; passed on, the New Page opens in the browser window, out
  /// of the Dock or a new one when it has to be, with all that was typed, and Esc goes back to the mini-window.
  static func fromMiniWindow(_ ctx: E2EContext, browserWindow state: BrowserWindowState) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let t = try await ctx.workspace(d, "Mini fullscreen new page", tree: [("m", []), ("stays", [])])
    let id = t["m"]
    try await ctx.clickRow(d, w, id)
    let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false)
    let tab = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "the page")
    await d.e2eOpenMiniWindow(tabID: id)
    try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
    let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
    ctx.onCleanup {
      app.commandSystem?.env.modals.dismiss()
      if b.state.isFullscreen { b.exitFullscreen(); await ctx.sleep(1) }
      app.effects.miniWindows.close(tabID: tab.id)
    }
    try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
    let windows: BrowserWindows = app.services.windows
    @MainActor func anyOpen() -> Bool { windows.open.contains { !$0.isClosed } }
    switch state {
    case .shown: break
    case .minimized:
      ctx.guardWindow = mini
      ctx.onCleanup { if w.isMiniaturized { w.deminiaturize(nil) } }
      w.miniaturize(nil)
      try await ctx.waitUntil("the browser window is in the Dock", timeout: 5) { w.isMiniaturized }
    case .closed:
      ctx.guardWindow = mini
      ctx.onCleanup { if !anyOpen() { windows.showActiveWindow() } }
      for other in windows.open where !other.isClosed { windows.controller(of: other)?.window?.close() }
      try await ctx.waitUntil("every browser window is closed", timeout: 4) { !anyOpen() && !w.isVisible }
    }
    /// The browser window the New Page opens in: with every one closed, the one ⌘T opens.
    @MainActor func shownApp() -> AppState { state == .closed ? windows.active ?? app : app }
    @MainActor func shownWindow() -> NSWindow? { state == .closed ? windows.active.flatMap { windows.controller(of: $0)?.window } : w }
    try await ctx.loadFixture(b, "/media/fullscreen.html", ready: "window.__ready === true || !!document.querySelector('#enter')")
    try await ctx.env.ensureForeground(mini)
    await E2EInput.click(at: try await ctx.windowPoint(for: "#enter", handle: b), in: mini)
    try await ctx.waitUntil("the page in full screen in its mini-window", timeout: 8) {
      b.state.isFullscreen && mini.styleMask.contains(.fullScreen)
    }
    await ctx.sleep(1)

    _ = try await ctx.js(b, takesNewPageKey)
    // (Plain letters are Dew's single keys in a mini-window.)
    await typed("", after: "t", in: mini)
    try await ctx.waitUntil("the page has ⌘T", timeout: 5) { try await ctx.js(b, "window.__newPageKeys === 1") == .bool(true) }
    await ctx.sleep(0.6)
    ctx.expect(b.state.isFullscreen && NSApp.keyWindow === mini, "it stays in full screen")

    _ = try await ctx.js(b, "(window.__takes = false, true)")
    ctx.guardWindow = nil
    try await expectNewPage(ctx, shownApp(), shownWindow(), leaving: tab, from: mini)
    ctx.expect(d.e2eMiniWindow(tabID: id) === mini && b.view.window === mini, "the page stays in its mini-window")

    // Esc (in Classic the first clears the text) goes back to the mini-window.
    let classic = app.commandSystem?.env.shortcuts.mappingMode == .classic
    let window = try ctx.unwrap(shownWindow(), "the browser window")
    for _ in 0..<(classic ? 2 : 1) { await E2EInput.press(.escape, in: window) }
    _ = await ctx.poll(timeout: 3) { mini.isKeyWindow }
    ctx.expect(mini.isKeyWindow && app.commandSystem?.env.modals.modal == nil, "Esc: the mini-window has the keyboard again")
  }

  /// ⌘T held, passed on by `tab`'s page in full screen in `window`: the page leaves full screen, `browserWindow` comes
  /// forward on one New Page, and its search has all that was typed, also a key for `window` that comes only then.
  static func expectNewPage(_ ctx: E2EContext, _ app: @autoclosure @MainActor () -> AppState,
                            _ browserWindow: @autoclosure @MainActor () -> NSWindow?, leaving tab: BrowserTab,
                            from window: NSWindow) async throws {
    let text = "typed while it closes"
    let monitor = try ctx.unwrap(app().commandSystem?.monitor, "the keyboard monitor")
    let env = try ctx.unwrap(app().commandSystem?.env, "the command environment")
    let held = monitor.heldForFullscreenExit
    let late = CommandTrackSuites.keyEvents("z", in: window)
    await typed(text, after: "t", holding: 5, in: window)
    try await ctx.waitUntil("the browser window in front, the caret in its New Page's search", timeout: 10) {
      let shown = browserWindow()
      return shown != nil && NSApp.keyWindow === shown && app().displayedPrimaryTab?.isFreshNewPage == true
        && shown?.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
    }
    ctx.expect(!tab.liveState.isFullscreen && !AppState.pageIsInFullScreenWindow(tab), "the page left full screen first")
    _ = await ctx.poll(timeout: 3) { env.currentLazySearchModel()?.searchText == text }
    ctx.expectEqual(env.currentLazySearchModel()?.searchText, text, "all that was typed, in order")
    ctx.expect(monitor.heldForFullscreenExit > held, "some of it while full screen was closing",
               "\(monitor.heldForFullscreenExit - held) key events held")
    for event in late { NSApp.postEvent(event, atStart: false) }
    _ = await ctx.poll(timeout: 2) { env.currentLazySearchModel()?.searchText == text + "z" }
    ctx.expectEqual(env.currentLazySearchModel()?.searchText, text + "z", "and a key typed before, coming after")
    await ctx.sleep(0.5)
    ctx.expectEqual(app().currentWorkspace?.tabs.filter(\.isFreshNewPage).count, 1, "one New Page")
  }
}
