
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Quick, the one inbox Q goes to: one workspace, kept when empty, never a new one for each Q.
extension UISuites {
  func addQuickWorkspaceTests(_ s: E2ESuite) {
    s.test("Quick: cancelling Q with Esc or click-out returns to the previous page and Quick stays", timeout: 60,
           requires: [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let home = try await ctx.workspace(d, "Cancel Q", tree: [("home", [])], urls: [try ctx.fixture("/nav/a.html")])
      await d.e2eSelectTab(id: home["home"])
      _ = try await ctx.readyBrowser(d, w, home["home"])
      let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick, made at launch")
      let before = Set(app.library.workspaces.map(\.id))
      for escape in [true, false, true, false] {
        try await ctx.env.ensureForeground(w)
        await E2EInput.press("q", in: w)
        try await ctx.waitUntil("Q goes to Quick and opens Lazy Search", timeout: 3) {
          app.currentWorkspace === quick && commands.e2eIsCommandBarOpen
        }
        ctx.expectEqual(Set(app.library.workspaces.map(\.id)), before, "Q makes no workspace")
        ctx.expect(d.e2eNewWorkspaceButtonFrame() != nil, "the create button stays: no tile stands for it")
        if escape { ctx.capture(w, "quick-q-open") }
        try await ctx.env.ensureForeground(w)
        if escape {
          await E2EInput.press(.escape, in: w)
        } else {
          let content = try ctx.unwrap(w.contentView, "window content")
          await E2EInput.click(at: NSPoint(x: content.bounds.maxX - 30, y: 80), in: w)
        }
        try await ctx.waitUntil("cancel returns to the previous page", timeout: 4) {
          d.e2eCurrentWorkspaceID() == home.ws && ctx.isDisplayed(d, w, home["home"])
        }
        ctx.expect(!commands.e2eIsCommandBarOpen, "Lazy Search closed")
        ctx.expect(app.library.workspaces.contains(quick), "Quick stays")
        ctx.expect(!quick.tabs.contains(where: \.isFreshNewPage), "Q's unused New Page goes")
        ctx.expectEqual(Set(app.library.workspaces.map(\.id)), before, "no workspace made or deleted")
      }
      ctx.capture(w, "quick-cancel-restored")
      ctx.checkTree(d, "after cancelling Q")
    }

    // Q from an applet, cancelled: back on the applet, not the page under it (as Esc on ⌘T's New Page). Runs
    // what Q and Esc run (the command, Lazy Search's click-out), not the keys, so it needs no key window.
    s.test("Quick: cancelling Q pressed on an applet returns to the applet", requires: [.shellDriver, .commandDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let before = Set(app.library.allApplets.map(\.id))
      ctx.onCleanup { Self.removeApplets(app, except: before) }
      let home = try await ctx.workspace(d, "Q from an applet", tree: [("home", [])])
      await d.e2eSelectTab(id: home["home"])
      try ctx.require(app.actions.appletPlacesLeft >= 1, "a free place in the applet set", "\(app.library.allApplets.count) applets")
      let applet = try ctx.unwrap(app.actions.addApplet(url: try ctx.fixture("/tab", ["n": "91"]), open: true), "applet")
      try ctx.require(app.library.activeApplet === applet, "the applet is open")
      env.run(.goToQuick, keyboardShortcut: true)   // Q
      try await ctx.waitUntil("Q goes to Quick and opens Lazy Search", timeout: 3) {
        app.currentWorkspace?.isQuick == true && commands.e2eIsCommandBarOpen
      }
      ctx.expect(app.library.activeApplet == nil, "the applet closes as the window leaves its workspace")
      env.modals.clickOut(keyboardShortcut: true)   // Esc
      try await ctx.waitUntil("cancel returns to the applet", timeout: 4) {
        d.e2eCurrentWorkspaceID() == home.ws && app.library.activeApplet === applet
      }
      ctx.expect(!commands.e2eIsCommandBarOpen, "Lazy Search closed")
    }

    // Picking Quick's tile is Q: it opens Lazy Search as the shortcut does. Esc: Quick empty, it closes back where the
    // window was; Quick with pages, the window stays there on the page it showed last. Runs what the tile and Esc run
    // (`pickWorkspace`, Lazy Search's click-out), not the pointer and keys, so it needs no key window.
    s.test("Quick: its tile opens Lazy Search as Q does; Esc closes an empty Quick and stays in one with pages",
           requires: [.shellDriver, .commandDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let home = try await ctx.workspace(d, "Quick's tile", tree: [("home", [])])
      await d.e2eSelectTab(id: home["home"])
      let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick")
      try ctx.require(quick.tabs.isEmpty, "Quick starts empty", "\(quick.tabs.count) pages")

      app.pickWorkspace(quick)   // the tile
      try await ctx.waitUntil("the tile goes to Quick and opens Lazy Search", timeout: 3) {
        app.currentWorkspace === quick && quick.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
      }
      env.modals.clickOut(keyboardShortcut: true)   // Esc
      try await ctx.waitUntil("Esc in an empty Quick goes back where the window was", timeout: 4) {
        d.e2eCurrentWorkspaceID() == home.ws && !commands.e2eIsCommandBarOpen
      }
      ctx.expect(quick.tabs.isEmpty && quick.isGrayedOut, "Quick is empty and grayed again")

      let kept = try ctx.unwrap(app.actions.createTab(in: quick, url: try ctx.fixture("/tab", ["n": "kept"])), "a page in Quick")
      ctx.onCleanup { app.actions.removingTab(kept, userInitiated: false, canUndo: false) }
      app.actions.goToTab(kept)
      try await ctx.waitUntil("Quick shows its page", timeout: 3) { app.currentWorkspace === quick && quick.primaryTab === kept }
      await d.e2eSelectTab(id: home["home"])
      try await ctx.waitUntil("back home", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }

      env.run(.goToQuick, keyboardShortcut: true)   // Q
      try await ctx.waitUntil("Q goes to Quick", timeout: 3) { app.currentWorkspace === quick && commands.e2eIsCommandBarOpen }
      env.modals.clickOut(keyboardShortcut: true)
      try await ctx.waitUntil("Esc stays in Quick, on its page", timeout: 4) {
        app.currentWorkspace === quick && quick.primaryTab === kept && !commands.e2eIsCommandBarOpen
      }
      ctx.expect(!quick.tabs.contains(where: \.isFreshNewPage), "the unused New Page goes")

      app.pickWorkspace(quick)   // the tile, in Quick: as Q there
      try await ctx.waitUntil("the tile in Quick opens a New Page there", timeout: 3) {
        quick.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
      }
      env.modals.clickOut(keyboardShortcut: true)
      try await ctx.waitUntil("Esc stays in Quick on the page it showed", timeout: 4) {
        app.currentWorkspace === quick && quick.primaryTab === kept && !commands.e2eIsCommandBarOpen
      }
    }

    // A page copied into Side from the bar of Q's New Page (⌘⇧⏎: the side chip, the row's Duplicate) leaves no blank New Page in
    // Main: Main goes back to the Quick page it showed, the keyboard stays on the copy. The same from
    // ⌘T's New Page in another workspace. Runs what Q, ⌘T and the pick run (the commands, the bar's model), not the keys.
    s.test("Quick: a page copied into Side from Q's or ⌘T's bar leaves no New Page in Main",
           requires: [.shellDriver, .commandDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let env = system.env
      let home = try await ctx.workspace(d, "Side copy from Q", tree: [("home", [])])
      await d.e2eSelectTab(id: home["home"])
      let homeWS = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == home.ws }, "the test workspace")
      let homePage = try ctx.unwrap(homeWS.primaryTab, "its page")
      let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick")
      let quickBefore = Set(quick.tabs.map(\.id))
      let kept = try ctx.unwrap(app.actions.createTab(in: quick, url: try ctx.fixture("/tab", ["n": "kept"])), "a page in Quick")
      ctx.onCleanup {
        for page in quick.tabs where !quickBefore.contains(page.id) { app.actions.removingTab(page, userInitiated: false, canUndo: false) }
      }
      app.actions.goToTab(kept)
      try await ctx.waitUntil("Quick shows its page", timeout: 3) { app.currentWorkspace === quick && quick.primaryTab === kept }
      await d.e2eSelectTab(id: home["home"])
      try await ctx.waitUntil("back in the test workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }

      // Copies `page` into Side from the open bar (⌘⇧⏎): the side chip locked, the row's Duplicate picked.
      @MainActor func copyIntoSide(_ page: BrowserTab, _ label: String) throws {
        let model = try ctx.unwrap(system.currentLazySearchModel, "\(label): the bar's model")
        model.toggleLock(.side)
        guard let index = model.flatOptions.firstIndex(where: { $0.action == .tab(id: page.id, pendingDeletion: false) }) else {
          try ctx.fail("\(label): the page's row in \(model.flatOptions.map(\.title))")
        }
        model.highlightedIndex = index
        ctx.expect(model.activeModifiers.contains(.side), "\(label): the side chip")
        model.chooseSecondary(model.flatOptions[index])
      }

      env.run(.goToQuick, keyboardShortcut: true)   // Q
      try await ctx.waitUntil("Q goes to Quick and opens Lazy Search on a New Page", timeout: 3) {
        app.currentWorkspace === quick && quick.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
      }
      try copyIntoSide(kept, "Q")
      try await ctx.waitUntil("Main back on Quick's page, the copy in Side", timeout: 4) {
        !commands.e2eIsCommandBarOpen && quick.primaryTab === kept && quick.secondaryTab.map { $0 !== kept && $0.url == kept.url } == true
      }
      ctx.expect(!quick.tabs.contains(where: \.isFreshNewPage), "Q's New Page went")
      ctx.expectEqual(quick.liveState.focusedOn, .secondary, "the keyboard on the copy")
      ctx.expect(app.currentWorkspace === quick, "still in Quick")

      await d.e2eSelectTab(id: home["home"])
      try await ctx.waitUntil("back in the test workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }
      env.run(.newPage, keyboardShortcut: true)   // ⌘T
      try await ctx.waitUntil("⌘T opens Lazy Search on a New Page", timeout: 3) {
        homeWS.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
      }
      try copyIntoSide(homePage, "⌘T")
      try await ctx.waitUntil("Main back on the workspace's page, the copy in Side", timeout: 4) {
        !commands.e2eIsCommandBarOpen && homeWS.primaryTab === homePage
          && homeWS.secondaryTab.map { $0 !== homePage && $0.url == homePage.url } == true
      }
      ctx.expect(!homeWS.tabs.contains(where: \.isFreshNewPage), "⌘T's New Page went")
      ctx.expectEqual(homeWS.liveState.focusedOn, .secondary, "the keyboard on the copy")
    }

    // ⌘↓ / ⌘↑ and the row's swipes follow each other and stop on Quick, empty or not, like any workspace with a tile,
    // without Lazy Search. Runs the commands and the swipe's
    // own callback path, not the keys and fingers, so it needs no key window.
    s.test("Quick: ⌘↓ / ⌘↑ and swipes land on it, empty or with pages, without Lazy Search",
           requires: [.shellDriver, .commandDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let home = try await ctx.workspace(d, "Steps onto Quick", tree: [("home", [])])
      await d.e2eSelectTab(id: home["home"])
      let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick")
      try ctx.require(quick.tabs.isEmpty, "Quick starts empty", "\(quick.tabs.count) pages")
      let steps = 2 * app.library.workspaces.count

      for command in [CommandID.nextWorkspace, .previousWorkspace] {
        var landed = 0
        for _ in 0..<steps {
          env.run(command)
          if app.currentWorkspace === quick { landed += 1 }
        }
        ctx.expect(landed >= 1, "\(command) lands on an empty Quick (\(landed) times)")
      }
      ctx.expect(quick.tabs.isEmpty && !commands.e2eIsCommandBarOpen, "landing makes no page and opens no Lazy Search")

      @MainActor func swipeNeighbours() throws -> [Workspace?] {
        let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe")
        let both = [row.swipe.previous, row.swipe.next]
        row.debugSwipe(token, amount: 0, complete: true)   // let go where it began
        return both
      }
      var offered = 0
      for workspace in app.library.visibleWorkspacesInThisWindow where workspace !== quick {
        app.actions.goToWorkspace(workspace)
        if try swipeNeighbours().contains(where: { $0 === quick }) { offered += 1 }
        try await ctx.waitUntil("the swipe lets go", timeout: 3) { !row.swipe.isActive }
      }
      ctx.expect(offered >= 1, "a swipe has the empty Quick beside it, as ⌘↓ / ⌘↑ do (\(offered) neighbours)")

      app.actions.goToWorkspace(quick)
      env.run(.nextWorkspace)
      ctx.expect(app.currentWorkspace !== quick, "and steps away from it")

      let kept = try ctx.unwrap(app.actions.createTab(in: quick, url: try ctx.fixture("/tab", ["n": "stepped"])), "a page in Quick")
      ctx.onCleanup { app.actions.removingTab(kept, userInitiated: false, canUndo: false) }
      await d.e2eSelectTab(id: home["home"])
      try await ctx.waitUntil("back home", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }
      for _ in 0..<steps where app.currentWorkspace !== quick { env.run(.nextWorkspace) }
      ctx.expect(app.currentWorkspace === quick, "⌘↓ lands on Quick with pages")
      ctx.expect(quick.primaryTab === kept && !commands.e2eIsCommandBarOpen, "on its page, with no Lazy Search")
    }

    s.test("browser host: queued creation cannot replace a newer page or a dismantled pane", requires: [.shellDriver]) { ctx in
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let library = BrowserLibrary()
      let workspace = Workspace(title: "Host race")
      library.addToWorkspaces(workspace)
      library.currentWorkspace = workspace
      let actions = BrowserActions(library: library, preferences: app.preferences)
      let runtime = TabRuntime(engine: MockBrowserEngine(), library: library, actions: actions, preferences: app.preferences, history: nil)
      let old = BrowserTab(url: URL(string: "https://old.test/"))
      let current = BrowserTab(url: URL(string: "https://current.test/"))
      workspace.addToTabs(old)
      workspace.addToTabs(current)
      defer { runtime.unload(old); runtime.unload(current) }
      let browser = try ctx.unwrap(runtime.ensureBrowser(for: current), "current browser")
      let frame = CGRect(x: 0, y: 0, width: 600, height: 400)
      let host = self.pageHostRace(runtime: runtime, frame: frame)
      let view = host.view

      // The container is reused for B before A's deferred browser creation runs.
      host.update(old)
      host.update(current)
      await ctx.sleep(0.05)
      ctx.expect(runtime.browser(for: old) == nil, "superseded request never creates its browser")
      ctx.expect(view.subviews.first === browser.view, "the newer page stays in the pane")

      host.update(old)
      host.dismantle()
      await ctx.sleep(0.05)
      ctx.expect(runtime.browser(for: old) == nil && view.subviews.isEmpty, "dismantle invalidates queued creation")

      host.update(old)
      old.liveState.pendingDeletion = true
      await ctx.sleep(0.05)
      ctx.expect(runtime.browser(for: old) == nil && view.subviews.isEmpty, "Done invalidates queued creation")

      old.liveState.pendingDeletion = false
      host.update(old)
      old.liveState.miniWindowID = UUID()
      await ctx.sleep(0.05)
      ctx.expect(runtime.browser(for: old) == nil && view.subviews.isEmpty, "a popped-out page is not created by the main pane")

      old.liveState.miniWindowID = nil
      host.update(old)
      await ctx.sleep(0.05)
      let created = try ctx.unwrap(runtime.browser(for: old), "browser from the current request")
      ctx.expect(created.view === view.subviews.first, "the current request still creates and hosts its page")
      host.dismantle()
    }

    s.test("Quick: marking its last page done closes Quick back to where you were, and the previous page comes back whole", timeout: 90,
           requires: [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let shared = try ctx.unwrap(app.library.workspaces.first(where: \.isSharedWithMe), "Shared with me workspace")
      let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick")
      let previous = app.currentWorkspace
      let home = try ctx.unwrap(app.actions.createTab(in: shared, url: try ctx.fixture("/nav/a.html"), switchToTab: true), "return page")
      // Its page goes, so Shared with me hides again, and the window goes back: left there, it stayed in the workspace
      // column and was the workspace every later test's deleted one went back to.
      ctx.onCleanup {
        app.actions.removeTab(home, userInitiated: false, canUndo: false)
        if let previous, app.library.workspaces.contains(previous) { app.actions.goToWorkspace(previous, userInitiated: false) }
      }
      let homeID = home.id.uuidString
      _ = try await ctx.readyBrowser(d, w, homeID)
      for iteration in 0..<5 {
        try await ctx.env.ensureForeground(w)
        await E2EInput.press("q", in: w)
        try await ctx.waitUntil("Q goes to Quick", timeout: 3) { app.currentWorkspace === quick }
        try await ctx.waitUntil("Q opens the command bar", timeout: 3) { commands.e2eIsCommandBarOpen }
        await E2EInput.type(try ctx.fixture("/nav/b.html").absoluteString, in: w)
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("the page opens in Quick", timeout: 5) { quick.primaryTab?.isNewPage == false }
        let page = try ctx.unwrap(quick.primaryTab, "page in Quick")
        let browser = try await ctx.readyBrowser(d, w, page.id.uuidString)
        ctx.expect(browser.view.window === w, "the page is on screen")
        ctx.expect(d.e2eNewWorkspaceButtonFrame() != nil, "the create button is there")
        try await ctx.env.ensureForeground(w)
        await E2EInput.press("d", in: w)
        try await ctx.waitUntil("its last page closes and the window goes back where Q was pressed", timeout: 5) {
          page.workspace == nil && quick.tabs.isEmpty && app.currentWorkspace === shared
        }
        ctx.expect(app.library.workspaces.contains(quick), "Quick isn't deleted when emptied")
        await ctx.sleep(0.3)
        ctx.expect(app.runtime.browser(for: page) == nil, "closed page stays unloaded")
        ctx.expect(browser.view.window == nil, "closed browser stays detached")
        try await ctx.waitUntil("the previous page is displayed again", timeout: 5) {
          app.displayedPrimaryTab === home && ctx.isDisplayed(d, w, homeID)
        }
        let restored = try ctx.unwrap(d.e2eBrowser(tabID: homeID), "restored browser")
        ctx.expect(restored.view.superview?.subviews.count == 1, "only the restored browser occupies its pane")
        try await ctx.waitForJS(restored, "location.pathname === '/nav/a.html'", timeout: 5)
        ctx.capture(w, "quick-done-restored-\(iteration)")
      }
      ctx.checkTree(d, "after emptying Quick")
    }
  }
}

/// A pane's page host driven by hand ("browser host: queued creation…"): `update(tab)` is a host's update for `tab`
/// into the one container (`view`), as a pane's host is reused for another page; `dismantle()` the container going. It
/// drives the page hosts' `PageAttach`.
struct E2EPageHostRace {
  let view: BrowserContainerView
  let update: @MainActor (BrowserTab) -> Void
  let dismantle: @MainActor () -> Void
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  /// The app's pane host (`E2EPageHostRace`): the page cards' and window hosts' `PageAttach`, in a pane's role, on
  /// one container for every page. Each update is told whether the page shows here from the tab's state then, as a
  /// card has it stored from its last read.
  @MainActor func pageHostRace(runtime: TabRuntime, frame: CGRect) -> E2EPageHostRace {
    let view = BrowserContainerView(frame: frame)
    let attach = PageAttach(container: view, role: .pane)
    return E2EPageHostRace(view: view, update: { tab in
      attach.update(tab, runtime: runtime, owned: attach.shows(tab), frame: frame)
    }, dismantle: {
      attach.dismantle()
    })
  }
}
