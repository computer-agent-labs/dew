#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Free (unload) by hand on the shown page (`BrowserActions.unloadByHand`, what the page menu's item and Free page's ⌃U
/// call): its browser closes, the main pane shows the empty workspace's background, and nothing loads in its place, the workspace's last
/// loaded page too. Undo (⌘Z) puts it back, loaded. Nothing selected stays so through a switch away and back, and
/// through ⌘T then Esc; a click on a row opens a page from there. ⌘W on a pinned page frees it the same way, with no
/// question, and Undo puts it back.
extension UISuites {
  func addUnloadByHandTests(_ s: E2ESuite) {
    s.test("unload by hand: the shown page unloads to no page, the last loaded one too, nothing loads back or on a switch, and a click opens a page from there",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let runtime = app.runtime
      let t = try await ctx.workspace(d, "Unload by hand", tree: [("a", []), ("b", [])])
      let a = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      let b = try ctx.unwrap(UUID(uuidString: t["b"]).flatMap(app.findTab), "page b")
      let ws = try ctx.unwrap(a.workspace, "the workspace")
      await d.e2eSelectTab(id: t["a"])
      _ = try await ctx.readyBrowser(d, w, t["a"])
      await d.e2eSelectTab(id: t["b"])
      _ = try await ctx.readyBrowser(d, w, t["b"])

      // A page not shown: it unloads, and the shown page stays.
      app.setLeftPanel(showing: false, floating: false)
      app.actions.unloadByHand([a])
      try await ctx.waitUntil("a unloaded", timeout: 3) { runtime.browser(for: a) == nil }
      ctx.expect(ws.primaryTab === b && app.displayedPrimaryTab === b, "b is still shown")
      ctx.expect(!app.layout.showLeftPanel, "unloading an unshown page leaves the sidebar closed")

      // The shown page, the workspace's last loaded one: with ⌃U (Free page), as the window's keyboard gets it.
      try await pressFreePage(ctx, app, w)
      try await ctx.waitUntil("b unloaded, no page shown", timeout: 3) {
        runtime.browser(for: b) == nil && app.displayedPrimaryTab == nil
      }
      ctx.expect(b.workspace === ws, "b stays in the list")
      ctx.expect(app.layout.showLeftPanel, "unloading the shown page opens the hidden sidebar")
      try await expectNoPageLoads(ctx, app, ws, for: 1.2, "after the unload")
      ctx.expect(app.palette.showsWallpaper, "the empty workspace's background shows")
      ctx.expect(E2EViewFrames.frame("content.newPageBackground", in: w) != nil, "the background view is in the window")

      // ⌘Z: back in its pane, loaded again. Then freed again, for the steps below.
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("b back and loaded", timeout: 10) {
        app.displayedPrimaryTab === b && runtime.browser(for: b) != nil
      }
      _ = try await ctx.readyBrowser(d, w, t["b"])
      try await pressFreePage(ctx, app, w)
      try await ctx.waitUntil("b freed again", timeout: 3) { runtime.browser(for: b) == nil && app.displayedPrimaryTab == nil }

      // Away and back: still nothing.
      _ = try await ctx.workspace(d, "Unload by hand, elsewhere", tree: [("o", [])])
      app.actions.goToWorkspace(ws)   // the app's own switch (the driver's selects a page in a workspace showing none)
      try await ctx.waitUntil("back in the workspace", timeout: 3) { app.currentWorkspace === ws }
      try await expectNoPageLoads(ctx, app, ws, for: 1.2, "after switching back")

      // ⌘T, then Esc: nothing again, not the page used last.
      let newPage = try ctx.unwrap(app.actions.newPage(openCommandBar: false), "a New Page")
      try await ctx.waitUntil("the New Page shown", timeout: 3) { app.mainPaneTab === newPage }
      app.actions.discardNewPage(newPage)
      try await expectNoPageLoads(ctx, app, ws, for: 1.2, "after the New Page went")

      // A click on a row opens its page.
      await d.e2eSelectTab(id: t["a"])
      _ = try await ctx.readyBrowser(d, w, t["a"])

      // ⌘W on it pinned: freed, not closed, with no question; it stays pinned in its place, back at its pinned address
      // from the page it had gone to. ⌘Z shows that page again.
      app.actions.togglePin(a)
      try ctx.require(a.pinned, "a is pinned")
      let home = try ctx.unwrap(a.pinnedURL, "a's pinned address")
      let homeTitle = a.titleForTabRow
      let away = try ctx.unwrap(b.url, "b's address")
      runtime.navigate(a, to: away)
      try await ctx.waitUntil("a on b's page, its title in", timeout: 10) {
        a.url == away && !a.liveState.isLoading && a.titleForTabRow == b.titleForTabRow
      }
      env.run(.doneActivePage, keyboardShortcut: true)
      try await ctx.waitUntil("a freed, no page shown", timeout: 3) { runtime.browser(for: a) == nil && app.displayedPrimaryTab == nil }
      ctx.expect(app.modals.current == nil, "no question", "\(app.modals.current.map(\.id) ?? "")")
      ctx.expect(a.workspace === ws && a.pinned && !a.liveState.pendingDeletion, "a stays, pinned")
      ctx.expect(a.url == home && a.titleForTabRow == homeTitle, "back at its pinned address, with that page's name",
                 "\(a.url?.absoluteString ?? "none") \(a.titleForTabRow)")
      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("a back and loaded, on the page it had gone to", timeout: 10) {
        app.displayedPrimaryTab === a && runtime.browser(for: a)?.state.url == away
      }
    }

    s.test("unload by hand: a hidden selected Side page still lets the sidebar open",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Unload by hand, hidden Side", tree: [("main", []), ("side", [])])
      let main = try ctx.unwrap(UUID(uuidString: t["main"]).flatMap(app.findTab), "main page")
      let side = try ctx.unwrap(UUID(uuidString: t["side"]).flatMap(app.findTab), "side page")
      let workspace = try ctx.unwrap(main.workspace, "the workspace")
      await d.e2eSelectTab(id: t["main"])
      _ = try await ctx.readyBrowser(d, w, t["main"])
      await d.e2eSelectTab(id: t["side"])
      _ = try await ctx.readyBrowser(d, w, t["side"])

      side.displayInSideView = true
      app.actions.setPrimary(main, in: workspace)
      app.actions.setSecondary(side, in: workspace)
      app.effects.setSplitScreen(open: true)
      try await ctx.waitUntil("the Side page shows", timeout: 6) { app.splitScreenShowsSideTab && app.displayedSecondaryTab === side }
      app.effects.setSplitScreen(open: false)
      app.setLeftPanel(showing: false, floating: false)
      try await ctx.waitUntil("the split screen closes", timeout: 3) { !app.splitScreenShowsSideTab }

      app.actions.unloadByHand([main])
      try await ctx.waitUntil("main unloads while Side is hidden", timeout: 3) {
        app.runtime.browser(for: main) == nil && workspace.primaryTab == nil && workspace.secondaryTab === side
      }
      ctx.expect(app.layout.showLeftPanel, "unloading the shown main page opens the hidden sidebar")
    }

    // In front: the edge follows the pointer only in the key window.
    s.test("unload by hand: the hidden sidebar the shown page's unload brings out stays until the pointer has been on it or a page shows, then hides when it leaves",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let t = try await ctx.workspace(d, "Unload by hand, floating sidebar", tree: [("a", [])])
      let a = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      await d.e2eSelectTab(id: t["a"])
      _ = try await ctx.readyBrowser(d, w, t["a"])
      try ctx.require(w.isKeyWindow, "the window is key")
      let (placement, floating, shown) = (app.sidebarPlacement, layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      ctx.onCleanup {
        if app.sidebarPlacement != placement { app.sidebarPlacement = placement }
        app.setLeftPanel(showing: shown, floating: floating)
      }
      if app.sidebarPlacement != .left { app.sidebarPlacement = .left }
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !layout.showLeftPanel }
      let size = try ctx.unwrap(w.contentView, "content view").bounds.size
      let panelEnd = ShellGeometry.floatingSidebarInset + layout.savedLeftPanelWidth
      let onPage = NSPoint(x: panelEnd + 200, y: size.height / 2)
      await E2EInput.hover(to: onPage, in: w)
      await ctx.sleep(0.3)

      // Unloaded with the pointer on the page: out as the edge brings it out, and the pointer on the page doesn't hide it.
      app.actions.unloadByHand([a])
      try await ctx.waitUntil("a unloaded, the sidebar out", timeout: 3) {
        app.runtime.browser(for: a) == nil && app.displayedPrimaryTab == nil && layout.showLeftPanel
      }
      ctx.expect(app.edgeReveal.isPeeking, "out for now, as the edge's")
      for dy in [-40.0, 40.0, 0.0] {
        await E2EInput.hover(to: NSPoint(x: onPage.x + 30, y: onPage.y + dy), in: w)
        await ctx.sleep(0.15)
      }
      await ctx.sleep(0.3)
      ctx.expect(layout.showLeftPanel, "the pointer moving on the page before it's been on the sidebar leaves it out")

      // Onto it and off again: it goes, as the edge's does.
      await E2EInput.hover(to: NSPoint(x: panelEnd / 2, y: size.height / 2), in: w)
      await ctx.sleep(0.3)
      ctx.expect(layout.showLeftPanel, "the pointer on it keeps it out")
      await E2EInput.hover(to: onPage, in: w)
      try await ctx.waitUntil("the pointer off it hides it", timeout: 2) { !layout.showLeftPanel }
      ctx.expect(layout.leftPanelFloatingEnabled, "still the floating sidebar")

      // And the edge brings it out again as before.
      for _ in 0..<3 where !layout.showLeftPanel {
        await E2EInput.hover(to: NSPoint(x: 0.5, y: size.height / 2), in: w)
        _ = await ctx.poll(timeout: 0.6) { layout.showLeftPanel }
      }
      ctx.expect(layout.showLeftPanel, "the left edge reveals it")
      await E2EInput.hover(to: onPage, in: w)
      try await ctx.waitUntil("and leaving hides it", timeout: 2) { !layout.showLeftPanel }

      // A page shown again before the pointer has been on it: the next move on the page hides it, rather than it
      // staying over that page.
      @MainActor func unloadOut(_ what: String) async throws {
        await d.e2eSelectTab(id: t["a"])
        _ = try await ctx.readyBrowser(d, w, t["a"])
        await E2EInput.hover(to: onPage, in: w)
        await ctx.sleep(0.3)
        app.actions.unloadByHand([a])
        try await ctx.waitUntil("a unloaded, the sidebar out (\(what))", timeout: 3) {
          app.runtime.browser(for: a) == nil && app.displayedPrimaryTab == nil && layout.showLeftPanel
        }
      }
      try await unloadOut("then a page shows")
      await d.e2eSelectTab(id: t["a"])
      try await ctx.waitUntil("a shows again", timeout: 3) { app.displayedPrimaryTab === a }
      ctx.expect(layout.showLeftPanel, "still out until the pointer moves")
      await E2EInput.hover(to: NSPoint(x: onPage.x + 30, y: onPage.y), in: w)
      try await ctx.waitUntil("a move on the shown page hides it", timeout: 2) { !layout.showLeftPanel }

      // Hidden another way while it waits (the CLI's sidebar hide, as focus mode's): the edge's next reveal is the edge's,
      // and leaving it hides it.
      try await unloadOut("then hidden another way")
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("hidden", timeout: 3) { !layout.showLeftPanel }
      for _ in 0..<3 where !layout.showLeftPanel {
        await E2EInput.hover(to: NSPoint(x: 0.5, y: size.height / 2), in: w)
        _ = await ctx.poll(timeout: 0.6) { layout.showLeftPanel }
      }
      ctx.expect(layout.showLeftPanel, "the left edge reveals it")
      await E2EInput.hover(to: onPage, in: w)
      try await ctx.waitUntil("leaving the edge's reveal hides it, with no wait left from the unload", timeout: 2) { !layout.showLeftPanel }
    }

    s.test("unload by hand: the favorite open in a window that isn't the active one closes onto no page there and stays unloaded",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let setup = try await openFavoriteInAnotherWindow(ctx, d, w, first, "Unload by hand, other window")
      let (second, favorite) = (setup.window, setup.favorite)
      let runtime = first.runtime

      // Its menu's Free (unload), from a right-click there: the first window stays the active one.
      second.setLeftPanel(showing: false, floating: true)
      first.actions.unloadByHand([favorite])
      try await ctx.waitUntil("the favorite unloaded, no page shown there", timeout: 3) {
        runtime.browser(for: favorite) == nil && second.activeFavorite == nil && second.displayedPrimaryTab == nil
      }
      ctx.expect(setup.workspace.primaryTab == nil, "the page under it isn't brought back")
      ctx.expect(second.layout.showLeftPanel, "unloading the favorite opens its window's hidden sidebar")
      ctx.expect(first.displayedPrimaryTab === setup.firstPage, "the active window still shows its page")
      let end = Date().addingTimeInterval(1.2)
      while Date() < end {
        if runtime.browser(for: favorite) != nil || second.displayedPrimaryTab != nil {
          throw E2EFailure(description: "the favorite or a page was made again in the other window")
        }
        await ctx.sleep(0.02)
      }

      // ⌘Z in the active window: the favorite opens again in the other window, loaded there; the active one keeps its page.
      let env = try ctx.unwrap(first.commandSystem?.env, "command environment")
      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("the favorite open and loaded there again", timeout: 10) {
        second.activeFavorite === favorite && runtime.browser(for: favorite) != nil
      }
      ctx.expect(first.activeFavorite == nil && first.displayedPrimaryTab === setup.firstPage, "the active window as it was")
    }
  }
}

/// Two windows: the first on a loaded page, a second on its own workspace with a page under a favorite opened there, then
/// the first made the active one again (a right-click on the second doesn't make it key).
@MainActor
private func openFavoriteInAnotherWindow(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ first: AppState,
                                         _ name: String) async throws
  -> (window: AppState, w2: NSWindow, favorite: BrowserTab, workspace: Workspace, firstPage: BrowserTab) {
  let windows = try ctx.unwrap(first.services.windows, "windows")
  UISuites.isolatePrivateFavoriteFixtures(ctx, first)
  let before = Set(first.library.allFavorites.map(\.id))
  ctx.onCleanup { UISuites.removeFavorites(first, except: before) }
  let made = try await ctx.workspace(d, "\(name) B", tree: [("under", [])])
  let other = try ctx.unwrap(first.library.workspace(withID: try ctx.unwrap(UUID(uuidString: made.ws), "id")), "workspace B")
  let t = try await ctx.workspace(d, "\(name) A", tree: [("a", [])])
  await d.e2eSelectTab(id: t["a"])
  _ = try await ctx.readyBrowser(d, w, t["a"])
  let firstPage = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(first.findTab), "page a")
  try ctx.require(first.currentWorkspace !== other, "the first window isn't on B")
  let second = windows.openWindow(showing: other, frame: NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 900, height: 640))
  let w2 = try ctx.unwrap(second.window, "second window")
  ctx.onCleanup { if !second.isClosed { w2.close() } }
  try await ctx.env.ensureForeground(w2)
  try await ctx.waitUntil("the second window is the active one", timeout: 3) { windows.active === second }
  await d.e2eSelectTab(id: made["under"])
  _ = try await ctx.readyBrowser(d, w2, made["under"])
  try ctx.require(second.actions.favoritePlacesLeft >= 1, "a free favorite place")
  let favorite = try ctx.unwrap(second.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "92"])), "favorite")
  try await ctx.waitUntil("the favorite opens in the second window", timeout: 10) {
    second.activeFavorite === favorite && ctx.isDisplayed(d, w2, favorite.id.uuidString)
  }
  try await ctx.env.ensureForeground(w)
  try await ctx.waitUntil("the first window is the active one", timeout: 3) { windows.active === first }
  try ctx.require(second.activeFavorite === favorite && first.activeFavorite == nil, "the favorite is open in the second window only")
  return (second, w2, favorite, other, firstPage)
}

/// ⌃U (Free page), a key-down and key-up through the window's key pipeline in Modern, which runs ⌃ keys before the
/// page: Dew takes it.
@MainActor
private func pressFreePage(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow) async throws {
  let system = try ctx.unwrap(app.commandSystem, "command system")
  let mode = system.env.shortcuts.mappingMode
  ctx.onCleanup { system.env.setMappingMode(mode) }
  system.env.setMappingMode(.modern)
  let code = try ctx.unwrap(USKeyLayout.keyCode(for: "u"), "U's key code")
  let now = ProcessInfo.processInfo.systemUptime
  let snapshot = system.resolver.snapshot(for: w)
  let down = KeyEvent(keyCode: code, modifiers: .control, characters: "\u{15}", charactersIgnoringModifiers: "u", timestamp: now)
  ctx.expectEqual(system.pipeline.handleKeyDown(down, snapshot: snapshot), .consume, "Dew takes ⌃U")
  var up = down
  up.timestamp = now + 0.05
  _ = system.pipeline.handleKeyUp(up, snapshot: snapshot)
}

/// For `seconds`, every 20 ms: the main pane shows no page, and no page of `ws` gets a browser it didn't have.
@MainActor
private func expectNoPageLoads(_ ctx: E2EContext, _ app: AppState, _ ws: Workspace, for seconds: TimeInterval,
                               _ when: String) async throws {
  let loadedBefore = Set(ws.tabs.filter { app.runtime.browser(for: $0) != nil }.map(\.id))
  let end = Date().addingTimeInterval(seconds)
  while Date() < end {
    if app.mainPaneTab != nil || app.displayedPrimaryTab != nil {
      throw E2EFailure(description: "a page was shown \(when): \(app.mainPaneTab?.title ?? "?")")
    }
    if let made = ws.tabs.first(where: { app.runtime.browser(for: $0) != nil && !loadedBefore.contains($0.id) }) {
      throw E2EFailure(description: "\(made.title ?? "a page") loaded \(when)")
    }
    await ctx.sleep(0.02)
  }
}

/// Captures (explicit only): the window after Free (unload) on the shown page, before (the page made again at once, as
/// the menu's plain unload did) and after (no page), in light and dark.
final class UIUnloadByHandCaptures: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uicapture-unload", explicitOnly: true) { s in
      s.test("unload by hand: before and after, light and dark", timeout: 120, requires: [.shellDriver, .fixtures, .captures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let runtime = app.runtime
        let previousScheme = app.preferences.colorScheme
        ctx.onCleanup { app.preferences.colorScheme = previousScheme; app.updatePalette() }
        let content = try ctx.unwrap(w.contentView, "content view")
        await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          let t = try await ctx.workspace(d, "Unload \(scheme.rawValue)", tree: [("first", []), ("second", []), ("third", [])])
          let second = try ctx.unwrap(UUID(uuidString: t["second"]).flatMap(app.findTab), "the second page")
          await d.e2eSelectTab(id: t["second"])
          _ = try await ctx.readyBrowser(d, w, t["second"])

          // Before: the plain unload (the menu's item until now). The page stays selected, so it's made again at once.
          let old = runtime.browser(for: second)
          app.effects.unload(second)
          try await ctx.waitUntil("made again", timeout: 5) {
            runtime.browser(for: second).map { $0 !== old } == true && app.displayedPrimaryTab === second
          }
          _ = try await ctx.readyBrowser(d, w, t["second"])
          await ctx.sleep(0.5)
          _ = ctx.capture(w, "unload-before-\(scheme.rawValue)")

          // After: by hand. No page, the empty workspace's background, the row unloaded.
          app.actions.unloadByHand([second])
          try await ctx.waitUntil("no page shown", timeout: 3) { runtime.browser(for: second) == nil && app.displayedPrimaryTab == nil }
          await ctx.sleep(0.8)
          _ = ctx.capture(w, "unload-after-\(scheme.rawValue)")
        }
      }
      // In front: the edge follows the pointer only in the key window.
      s.test("unload by hand: the sidebar it brings out, after the pointer went onto it and off, before and after, light and dark",
             timeout: 120, requires: [.shellDriver, .fixtures, .captures, .foreground]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let layout = app.layout
        let previousScheme = app.preferences.colorScheme
        let (placement, floating, shown) = (app.sidebarPlacement, layout.leftPanelFloatingEnabled, layout.showLeftPanel)
        ctx.onCleanup {
          app.preferences.colorScheme = previousScheme; app.updatePalette()
          if app.sidebarPlacement != placement { app.sidebarPlacement = placement }
          app.setLeftPanel(showing: shown, floating: floating)
        }
        if app.sidebarPlacement != .left { app.sidebarPlacement = .left }
        let size = try ctx.unwrap(w.contentView, "content view").bounds.size
        let panelEnd = ShellGeometry.floatingSidebarInset + layout.savedLeftPanelWidth
        let onPage = NSPoint(x: panelEnd + 200, y: size.height / 2)
        @MainActor func inAndOut() async {
          await E2EInput.hover(to: NSPoint(x: panelEnd / 2, y: size.height / 2), in: w)
          await ctx.sleep(0.3)
          await E2EInput.hover(to: onPage, in: w)
          await ctx.sleep(0.8)
        }
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          for after in [false, true] {
            let name = "unload-sidebar-\(after ? "after" : "before")-\(scheme.rawValue)"
            let t = try await ctx.workspace(d, "Unload sidebar \(scheme.rawValue) \(after ? "after" : "before")",
                                            tree: [("first", []), ("second", [])])
            let second = try ctx.unwrap(UUID(uuidString: t["second"]).flatMap(app.findTab), "the second page")
            await d.e2eSelectTab(id: t["second"])
            _ = try await ctx.readyBrowser(d, w, t["second"])
            app.setLeftPanel(showing: false, floating: true)
            try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !layout.showLeftPanel }
            await E2EInput.hover(to: onPage, in: w)
            await ctx.sleep(0.3)
            app.actions.unloadByHand([second])
            try await ctx.waitUntil("no page shown", timeout: 3) { app.displayedPrimaryTab == nil }
            if !after {
              // Before: the sidebar set out straight on the layout, as the unload did until now; the edge doesn't own it.
              app.edgeReveal.keepOut()
              if !layout.showLeftPanel { withAppAnimation(.fastSnap) { layout.showLeftPanel = true } }
            }
            try await ctx.waitUntil("the sidebar out", timeout: 3) { layout.showLeftPanel }
            await ctx.sleep(0.8)
            _ = ctx.capture(w, "\(name)-1-out")
            await inAndOut()
            _ = ctx.capture(w, "\(name)-2-pointer-on-and-off")
            ctx.log("\(name): out after the pointer went on and off: \(layout.showLeftPanel)")
          }
        }
      }
      s.test("free page: its keys in Settings › Shortcuts and the cheat sheet, and ⌃U before and after, light and dark", timeout: 120,
             requires: [.shellDriver, .fixtures, .captures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let previousScheme = app.preferences.colorScheme
        let expertBefore = env.settings.settings.expertMode
        ctx.onCleanup {
          app.preferences.colorScheme = previousScheme; app.updatePalette()
          env.settings.settings.expertMode = expertBefore
          env.modals.dismiss()
          if app.rightPanel.isShowingOrOpening, app.rightPanel.sideViewType == .cheatSheet { app.toggleSideView(.cheatSheet) }
        }
        let content = try ctx.unwrap(w.contentView, "content view")
        await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          let t = try await ctx.workspace(d, "Free page \(scheme.rawValue)", tree: [("first", []), ("second", []), ("third", [])])
          let second = try ctx.unwrap(UUID(uuidString: t["second"]).flatMap(app.findTab), "the second page")
          await d.e2eSelectTab(id: t["second"])
          _ = try await ctx.readyBrowser(d, w, t["second"])

          // Settings › Shortcuts, searched for "free".
          env.modals.present(.accountPreferences(.shortcuts))
          await ctx.sleep(0.6)
          UIScenarios.typeText("free", intoFieldWithPlaceholder: "Search shortcuts", window: w)
          await ctx.sleep(0.6)
          _ = ctx.capture(w, "free-page-settings-\(scheme.rawValue)")
          env.modals.dismiss()
          await ctx.sleep(0.4)

          // The cheat sheet, searched for "free" (it lists ⌃ keys in Expert Mode).
          env.settings.settings.expertMode = true
          app.toggleSideView(.cheatSheet)
          await ctx.sleep(0.6)
          UIScenarios.typeText("free", intoFieldWithPlaceholder: "Search Commands", window: w)
          await ctx.sleep(0.6)
          _ = ctx.capture(w, "free-page-cheat-sheet-\(scheme.rawValue)")
          app.toggleSideView(.cheatSheet)
          env.settings.settings.expertMode = expertBefore
          await ctx.sleep(0.6)

          // ⌃U: before, the page shown; after, no page, the page still in the sidebar, unloaded.
          _ = try await ctx.readyBrowser(d, w, t["second"])
          _ = ctx.capture(w, "free-page-before-\(scheme.rawValue)")
          try await pressFreePage(ctx, app, w)
          try await ctx.waitUntil("no page shown", timeout: 3) { app.runtime.browser(for: second) == nil && app.displayedPrimaryTab == nil }
          ctx.expect(second.workspace != nil, "the page stays in the sidebar")
          await ctx.sleep(0.8)
          _ = ctx.capture(w, "free-page-after-\(scheme.rawValue)")
        }
      }
      s.test("unload by hand: the favorite open in another window, before and after", timeout: 120,
             requires: [.shellDriver, .fixtures, .captures]) { ctx in
        let (d, w) = try await ctx.shell()
        let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let windows = try ctx.unwrap(first.services.windows, "windows")
        let setup = try await openFavoriteInAnotherWindow(ctx, d, w, first, "Unload other window")
        let (second, favorite, runtime) = (setup.window, setup.favorite, first.runtime)

        // Before: the unload alone, as Free (unload) did for another window's favorite. It's made again there at once.
        let old = runtime.browser(for: favorite)
        windows.unload(favorite)
        try await ctx.waitUntil("made again", timeout: 5) {
          runtime.browser(for: favorite).map { $0 !== old } == true && second.displayedPrimaryTab === favorite
        }
        // Not the active window: its page's view, not the active page.
        try await ctx.waitUntil("shown and loaded there", timeout: 20) {
          runtime.browser(for: favorite).map { $0.view.window === setup.w2 && !$0.view.isHiddenOrHasHiddenAncestor && !$0.state.isLoading } ?? false
        }
        await ctx.sleep(0.5)
        _ = ctx.capture(setup.w2, "unload-other-window-before")

        // After: by hand. No page in that window.
        first.actions.unloadByHand([favorite])
        try await ctx.waitUntil("no page shown there", timeout: 3) {
          runtime.browser(for: favorite) == nil && second.displayedPrimaryTab == nil
        }
        await ctx.sleep(0.8)
        _ = ctx.capture(setup.w2, "unload-other-window-after")
      }
      s.test("pinned page: ⌘W before (the question it asked) and after (freed), and ⌘Z, light", timeout: 120,
             requires: [.shellDriver, .fixtures, .captures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let previousScheme = app.preferences.colorScheme
        ctx.onCleanup { app.preferences.colorScheme = previousScheme; app.updatePalette(); env.modals.dismiss() }
        app.preferences.colorScheme = .light
        app.updatePalette()
        let content = try ctx.unwrap(w.contentView, "content view")
        await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
        let t = try await ctx.workspace(d, "Pinned ⌘W", tree: [("first", []), ("second", []), ("third", [])])
        let second = try ctx.unwrap(UUID(uuidString: t["second"]).flatMap(app.findTab), "the second page")
        app.actions.togglePin(second)
        await d.e2eSelectTab(id: t["second"])
        _ = try await ctx.readyBrowser(d, w, t["second"])

        // Before: the question ⌘W asked on a pinned page until now, drawn as it was (it's gone from the app).
        env.modals.present(.sensitiveOperation(SensitiveOperation(title: "It's pinned", message: "Unpin it to mark it done.",
                                                                  icon: .symbol("dew.pin.fill"),
                                                                  buttons: [ModalButton(title: "Unpin", style: .mainAction) {}])))
        await ctx.sleep(0.8)
        _ = ctx.capture(w, "pinned-cmdw-before-light")
        env.modals.dismiss()
        await ctx.sleep(0.4)

        // After: ⌘W frees it. No page, the row still pinned and unloaded.
        env.run(.doneActivePage, keyboardShortcut: true)
        try await ctx.waitUntil("no page shown", timeout: 3) { app.runtime.browser(for: second) == nil && app.displayedPrimaryTab == nil }
        await ctx.sleep(0.8)
        _ = ctx.capture(w, "pinned-cmdw-after-light")

        // ⌘Z: back, loaded.
        env.run(.undoLastAction, keyboardShortcut: true)
        _ = try await ctx.readyBrowser(d, w, t["second"])
        await ctx.sleep(0.5)
        _ = ctx.capture(w, "pinned-cmdw-undo-light")
      }
    }]
  }
}
