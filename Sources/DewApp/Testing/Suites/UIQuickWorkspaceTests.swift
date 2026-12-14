
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Quick, the one inbox Q goes to: one workspace, kept when empty, never a new one for each Q.
extension UISuites {
  func addQuickWorkspaceTests(_ s: E2ESuite) {
    // Q's New Page shows its own search, as ⌘T's: Esc gives it up and goes back; a click on its picture never does.
    s.test("Quick: canceling Q with Esc returns to the previous page and Quick stays; a click on its New Page keeps it", timeout: 60,
           requires: [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let home = try await ctx.workspace(d, "Cancel Q", tree: [("home", [])], urls: [try ctx.fixture("/nav/a.html")])
      await d.e2eSelectTab(id: home["home"])
      _ = try await ctx.readyBrowser(d, w, home["home"])
      let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick, made at launch")
      let before = Set(app.library.workspaces.map(\.id))
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      for round in 0..<2 {
        try await ctx.env.ensureForeground(w)
        await E2EInput.press("q", in: w)
        try await ctx.waitUntil("Q goes to Quick and opens Lazy Search", timeout: 3) {
          app.currentWorkspace === quick && commands.e2eIsCommandBarOpen
        }
        ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal) && !env.floatingLazySearchShown,
                   "the New Page's own search, no Lazy Search over it")
        ctx.expectEqual(Set(app.library.workspaces.map(\.id)), before, "Q makes no workspace")
        ctx.expect(d.e2eNewWorkspaceButtonFrame() != nil, "the create button stays: no tile stands for it")
        if round == 0 { ctx.capture(w, "quick-q-open") }
        try await ctx.env.ensureForeground(w)
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("cancel returns to the previous page", timeout: 4) {
          d.e2eCurrentWorkspaceID() == home.ws && ctx.isDisplayed(d, w, home["home"])
        }
        ctx.expect(!commands.e2eIsCommandBarOpen, "Lazy Search closed")
        ctx.expect(app.library.workspaces.contains(quick), "Quick stays")
        ctx.expect(!quick.tabs.contains(where: \.isFreshNewPage), "Q's unused New Page goes")
        ctx.expectEqual(Set(app.library.workspaces.map(\.id)), before, "no workspace made or deleted")
      }
      ctx.capture(w, "quick-cancel-restored")
      ctx.checkTree(d, "after canceling Q")

      // A click on Q's New Page, around its search: the New Page stays, in Quick, as ⌘T's does (Esc gives it up).
      try await ctx.env.ensureForeground(w)
      await E2EInput.press("q", in: w)
      try await ctx.waitUntil("Q again", timeout: 3) {
        app.currentWorkspace === quick && quick.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
      }
      let page = try ctx.unwrap(quick.primaryTab, "Q's New Page")
      let content = try ctx.unwrap(w.contentView, "window content")
      await E2EInput.click(at: NSPoint(x: content.bounds.maxX - 30, y: 80), in: w)
      await ctx.sleep(0.5)
      ctx.expect(app.currentWorkspace === quick && quick.primaryTab === page, "the click keeps Q's New Page")
      ctx.expect(!env.floatingLazySearchShown, "no Lazy Search over it")
      env.modals.dismiss()
      app.actions.discardNewPage(page)
      try await ctx.waitUntil("discarded: back on the previous page", timeout: 4) {
        d.e2eCurrentWorkspaceID() == home.ws && ctx.isDisplayed(d, w, home["home"])
      }
    }

    // Q from a favorite, canceled: back on the favorite, not the page under it (as Esc on ⌘T's New Page). Runs
    // what Q and Esc run (the command, Lazy Search's click-out), not the keys, so it needs no key window.
    s.test("Quick: canceling Q pressed on an applet returns to the applet", requires: [.shellDriver, .commandDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: before) }
      let home = try await ctx.workspace(d, "Q from an applet", tree: [("home", [])])
      await d.e2eSelectTab(id: home["home"])
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free place in the applet set", "\(app.library.allFavorites.count) applets")
      let favorite = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "91"]), open: true), "applet")
      try ctx.require(app.library.activeFavorite === favorite, "the applet is open")
      env.run(.goToQuick, keyboardShortcut: true)   // Q
      try await ctx.waitUntil("Q goes to Quick and opens Lazy Search", timeout: 3) {
        app.currentWorkspace?.isQuick == true && commands.e2eIsCommandBarOpen
      }
      ctx.expect(app.library.activeFavorite == nil, "the applet closes as the window leaves its workspace")
      env.modals.clickOut(keyboardShortcut: true)   // Esc
      try await ctx.waitUntil("cancel returns to the applet", timeout: 4) {
        d.e2eCurrentWorkspaceID() == home.ws && app.library.activeFavorite === favorite
      }
      ctx.expect(!commands.e2eIsCommandBarOpen, "Lazy Search closed")
    }

    // Picking Quick's tile is Q: its New Page with the page's own search, as ⌘T's, never a Lazy Search over the New Page.
    // Esc: Quick empty, it closes back where the window was; Quick with pages, the window stays there on the page it
    // showed last. Runs what the tile and Esc run (`pickWorkspace`, Lazy Search's click-out), not the pointer and keys,
    // so it needs no key window.
    s.test("Quick: its tile opens its New Page's own search as Q does; Esc closes an empty Quick and stays in one with pages",
           requires: [.shellDriver, .commandDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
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
      ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal), "the New Page's own search")
      ctx.expect(!env.floatingLazySearchShown, "no Lazy Search over the New Page")
      await ctx.sleep(0.4)
      _ = ctx.capture(w, "quick-tile-open")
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
      ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal) && !env.floatingLazySearchShown,
                 "Q in a Quick with pages: its New Page's own search, no bar over it")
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

      // Copies `page` into Side from the open bar (⌘⇧⏎): the side chip pinned, the row's Duplicate picked.
      @MainActor func copyIntoSide(_ page: BrowserTab, _ label: String) throws {
        let model = try ctx.unwrap(system.currentLazySearchModel, "\(label): the bar's model")
        model.togglePin(.side)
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

      @MainActor func swipeNeighbors() throws -> [Workspace?] {
        let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe")
        let both = [row.swipe.previous, row.swipe.next]
        row.debugSwipe(token, amount: 0, complete: true)   // let go where it began
        return both
      }
      var offered = 0
      for workspace in app.library.visibleWorkspacesInThisWindow where workspace !== quick {
        app.actions.goToWorkspace(workspace)
        if try swipeNeighbors().contains(where: { $0 === quick }) { offered += 1 }
        try await ctx.waitUntil("the swipe lets go", timeout: 3) { !row.swipe.isActive }
      }
      ctx.expect(offered >= 1, "a swipe has the empty Quick beside it, as ⌘↓ / ⌘↑ do (\(offered) neighbors)")

      app.actions.goToWorkspace(quick)
      env.run(.nextWorkspace)
      ctx.expect(app.currentWorkspace !== quick, "and steps away from it")

      let kept = try ctx.unwrap(app.actions.createTab(in: quick, url: try ctx.fixture("/tab", ["n": "stepped"])), "a page in Quick")
      ctx.onCleanup { app.actions.removingTab(kept, userInitiated: false, canUndo: false) }
      // Selected, as a page opened there is: a switch keeps a workspace's selection and selects nothing by itself.
      app.actions.setPrimary(kept, in: quick)
      await d.e2eSelectTab(id: home["home"])
      try await ctx.waitUntil("back home", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }
      for _ in 0..<steps where app.currentWorkspace !== quick { env.run(.nextWorkspace) }
      ctx.expect(app.currentWorkspace === quick, "⌘↓ lands on Quick with pages")
      ctx.expect(quick.primaryTab === kept && !commands.e2eIsCommandBarOpen, "on its page, with no Lazy Search")
    }

    // The swipe's previews (`WorkspaceColumnPreview`): an empty Quick's drop area, which says what it's for, is in its
    // preview as in its list, so nothing comes in as the list takes over; and Quick's column, left with its unused New
    // Page (Q's, the tile's), keeps that page's row while it slides away, though the switch has taken the page (a swipe
    // caught on its way switches with the column on screen).
    s.test("Quick: a swipe's preview of an empty Quick has its drop area, and Quick left mid-swipe keeps its New Page",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let home = try await ctx.workspace(d, "Beside Quick", tree: [("home", [])])
      await d.e2eSelectTab(id: home["home"])
      let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick")
      for page in quick.tabs { app.actions.removingTab(page, userInitiated: false, canUndo: false) }
      try ctx.require(quick.tabs.isEmpty, "Quick starts empty", "\(quick.tabs.count) pages")
      let list = app.library.visibleWorkspacesInThisWindow
      let q = try ctx.unwrap(list.firstIndex(of: quick), "Quick in the row")
      let beside = try ctx.unwrap(q > 0 ? list[q - 1] : list.indices.contains(q + 1) ? list[q + 1] : nil, "a workspace beside Quick")
      // + is toward the previous workspace, − the next.
      let toQuick: CGFloat = list.firstIndex(of: beside)! < q ? -1 : 1
      @MainActor func settled(_ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 5) {
          !row.swipe.isActive && row.swipe.view?.isCovered == false && row.swipe.view?.previewsSettledForTesting == true
        }
      }
      @MainActor func hasEmptyArea(_ rows: [SidebarRow]) -> Bool {
        rows.contains { if case .emptyDropArea = $0.kind { return true } else { return false } }
      }

      // An empty Quick, swiped onto: its preview shows the drop area its list shows, at the list's height.
      app.actions.goToWorkspace(beside)
      try await settled("beside Quick, its previews built")
      let toward = try ctx.unwrap(row.debugBeginSwipe(), "a swipe toward Quick")
      for (i, amount) in ([0.25, 0.5, 0.75] as [CGFloat]).enumerated() {
        row.debugSwipe(toward, amount: toQuick * amount)
        await ctx.sleep(0.3)
        ctx.capture(w, "into-empty-quick-f\(i).png")
      }
      let arriving = try ctx.unwrap(row.swipe.view?.debugPreviewRows(of: quick.id), "Quick's preview")
      ctx.expect(hasEmptyArea(arriving.rows) && arriving.drawsEmptyArea, "the preview draws empty Quick's drop area")
      row.debugSwipe(toward, amount: toQuick, complete: true)
      try await settled("landed on Quick")
      ctx.capture(w, "into-empty-quick-f3-landed.png")
      await ctx.sleep(0.6)
      ctx.capture(w, "into-empty-quick-f4-later.png")
      ctx.expect(app.currentWorkspace === quick && quick.tabs.isEmpty, "on an empty Quick, with no page made")
      let mismatch = try ctx.unwrap(row.swipe.view?.debugPreviewMismatch(height: 300), "Quick's parked preview against its list")
      ctx.log("empty Quick: preview vs list \(String(format: "%.2f", mismatch * 100)) % of pixels differ")
      ctx.expect(mismatch < 0.02, "the preview looks like the list (\(String(format: "%.2f", mismatch * 100)) % differ)")

      // Quick with its unused New Page (Q's), left by a swipe caught on its way: the switch takes the page, and the column
      // sliding out keeps its row, no drop area.
      let page = try ctx.unwrap(app.actions.openQuick(), "Q's New Page")
      ctx.onCleanup { if !page.liveState.pendingDeletion { app.actions.removingTab(page, userInitiated: false, canUndo: false) } }
      try await settled("Quick's New Page in its parked preview")
      await ctx.sleep(0.6)
      let parked = try ctx.unwrap(row.swipe.view?.debugPreviewRows(of: quick.id), "Quick's parked preview")
      ctx.expect(!hasEmptyArea(parked.rows), "Quick with its New Page: no drop area in its preview")
      ctx.capture(w, "leaving-quick-f0.png")
      let away = try ctx.unwrap(row.debugBeginSwipe(), "a swipe away from Quick")
      for step in 1...4 {
        row.debugSwipe(away, amount: -toQuick * CGFloat(step) / 10)
        await ctx.sleep(0.012)
      }
      row.debugSwipe(away, amount: -toQuick * 0.4, ended: true)
      await ctx.sleep(0.06)
      let caught = try ctx.unwrap(row.debugBeginSwipe(), "a swipe catching it on its way")
      ctx.expect(app.currentWorkspace === beside, "caught on its way, it switched to the workspace beside Quick")
      ctx.expect(quick.tabs.isEmpty, "the switch took Quick's unused New Page")
      // Held with Quick's column part way in view, as it slides away.
      for (i, shown) in ([0.7, 0.5, 0.3] as [CGFloat]).enumerated() {
        row.debugSwipe(caught, amount: toQuick * shown)
        await ctx.sleep(0.3)
        ctx.capture(w, "leaving-quick-f\(i + 1).png")
        let leaving = try ctx.unwrap(row.swipe.view?.debugPreviewRows(of: quick.id), "Quick's column sliding away")
        ctx.expect(!hasEmptyArea(leaving.rows), "step \(i + 1): Quick's column sliding away shows no drop area")
      }
      row.debugSwipe(caught, amount: 0, complete: true)
      try await settled("the caught swipe landed beside Quick")
      ctx.capture(w, "leaving-quick-f4-landed.png")
      let after = try ctx.unwrap(row.swipe.view?.debugPreviewRows(of: quick.id), "Quick's preview, off screen")
      ctx.expect(hasEmptyArea(after.rows), "off screen again, Quick's preview shows it empty")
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
      let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick")
      let previous = app.currentWorkspace
      let homeWS = try await ctx.workspace(d, "Quick return", tree: [("home", [])], urls: [try ctx.fixture("/nav/a.html")])
      let origin = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == homeWS.ws }, "origin workspace")
      let homeID = homeWS["home"]
      let home = try ctx.unwrap(origin.tabs.first { $0.id.uuidString == homeID }, "return page")
      await d.e2eSelectTab(id: homeID)
      ctx.onCleanup {
        if let previous, app.library.workspaces.contains(previous) { app.actions.goToWorkspace(previous, userInitiated: false) }
      }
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
          page.workspace == nil && quick.tabs.isEmpty && app.currentWorkspace === origin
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

    // Empty Quick's drop area says what Quick is for. Q's New Page takes its place: the line goes with its row, as it
    // was, and the list never shows the generic "Drop a page here …" line in between (its row read whether Quick was
    // empty live, so Q's page turned it generic a turn before the list took its row away: that turn's frame, and the
    // row's fade-out drawn from it, had the generic line). Watched from before Q: the areas on screen after every
    // turn's commit, then captures through the change. Q in Quick, then Q from another workspace into an empty Quick.
    // Runs Q's command, not the key.
    s.test("Quick: Q in an empty Quick, or into one, goes from Quick's own line straight to its New Page, never the generic drop line",
           requires: [.shellDriver, .commandDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let home = try await ctx.workspace(d, "Q over empty Quick", tree: [("home", [])])
      await d.e2eSelectTab(id: home["home"])
      let quick = app.actions.ensureQuick()
      for tab in quick.tabs { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
      let generic = EmptyAreaCopy.text(for: .main)
      let probe = QuickEmptyLineProbe(window: w)
      ctx.onCleanup { probe.stop() }

      for from in ["in Quick", "from another workspace"] {
        await d.e2eSelectTab(id: home["home"])
        try await ctx.waitUntil("\(from): home", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }
        if from == "in Quick" {
          app.actions.goToWorkspace(quick)   // as ⌘↓ or a swipe land on it: no New Page
          app.refreshDisplayedTabs(immediately: true)
          try await ctx.waitUntil("\(from): empty Quick shows its own line", timeout: 3) {
            app.currentWorkspace === quick && probe.areas().contains { $0.line != generic && !$0.line.isEmpty }
          }
          await ctx.sleep(0.4)
        }
        let shownBefore = probe.areas().map(\.view)
        probe.start()
        env.run(.goToQuick, keyboardShortcut: true)   // Q
        // The area as this turn would draw it, before the list takes its row away (a turn later or in this one, by the
        // machine's timing): the turn's updates, then its layout. Its fade-out is drawn from that.
        UpdateCycle.shared.flush()
        let drawn = shownBefore.filter { $0.window != nil }.map { area in
          area.layoutSubtreeIfNeeded()
          return QuickEmptyLineProbe.line(of: area)
        }
        ctx.log("\(from): \(drawn.count) areas still in the list after Q's turn: \(drawn.map { $0.prefix(24) })")
        if from == "in Quick" { ctx.expect(!drawn.isEmpty, "in Quick: its area is still in the list right after Q") }
        ctx.expect(!drawn.contains(generic), "\(from): the leaving area keeps Quick's line", drawn.joined(separator: " | "))
        for i in 0..<8 { ctx.capture(w, "quick-q-\(from == "in Quick" ? "in" : "into")-\(i)"); await ctx.sleep(1.0 / 60) }
        try await ctx.waitUntil("\(from): Q's New Page in Quick, Lazy Search open", timeout: 3) {
          app.currentWorkspace === quick && quick.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
        }
        await ctx.sleep(0.4)
        let turns = probe.stop()
        let shown = turns.filter { !$0.isEmpty }.count, generics = turns.filter { $0.contains(generic) }.count
        ctx.log("\(from): \(turns.count) turns, a drop area on screen after \(shown), the generic line after \(generics)")
        ctx.expect(generics == 0, "\(from): no turn draws the generic line", "\(generics) of \(turns.count) turns")
        ctx.expect(probe.areas().isEmpty, "\(from): the drop area has gone, the New Page in its place")
        env.modals.clickOut(keyboardShortcut: true)   // Esc: Quick is empty again, back home
        try await ctx.waitUntil("\(from): Esc goes back home", timeout: 4) {
          d.e2eCurrentWorkspaceID() == home.ws && !commands.e2eIsCommandBarOpen && quick.tabs.isEmpty
        }
      }
    }
  }
}

/// Every empty drop area in `window`'s sidebar while armed (`EmptyDropArea`): the lines on screen after each run-loop
/// turn's Core Animation commit, so every turn's drawn state, even one the list takes away the next turn (its row's
/// fade-out is drawn from that state, `startFadeOutGhosts`), before any display-link tick would see it.
@MainActor
final class QuickEmptyLineProbe {
  struct Area { let view: EmptyDropArea; let line: String }
  private weak var window: NSWindow?
  private var observer: CFRunLoopObserver?
  private var turns: [[String]] = []

  init(window: NSWindow) { self.window = window }

  static func line(of area: EmptyDropArea) -> String { area.subviews.compactMap { $0 as? NSTextField }.first?.stringValue ?? "" }

  func areas() -> [Area] {
    var found: [Area] = []
    func walk(_ view: NSView) {
      if let area = view as? EmptyDropArea, area.window != nil, !area.isHiddenOrHasHiddenAncestor {
        found.append(Area(view: area, line: Self.line(of: area)))
      }
      view.subviews.forEach(walk)
    }
    if let content = window?.contentView { walk(content) }
    return found
  }

  func start() {
    turns = []
    guard observer == nil else { return }
    // After AppKit's display cycle and CA's commit (beforeWaiting at ~1,999,000 / 2,000,000).
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_000) { [weak self] _, _ in
      MainActor.assumeIsolated { guard let self else { return }; self.turns.append(self.areas().map(\.line)) }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    self.observer = observer
  }

  /// The lines on screen after each turn since `start`.
  @discardableResult
  func stop() -> [[String]] {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observer = nil
    return turns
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
