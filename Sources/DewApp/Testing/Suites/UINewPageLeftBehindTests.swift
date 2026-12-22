#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An unused New Page the person leaves goes without a trace: picked over by a page copied into Side from its search, and
/// left with its workspace mid-swipe, where the column sliding away keeps its row till it's off screen. And a pane given
/// another page before the first one's browser was made never gets the first one's.
extension UISuites {
  func addNewPageLeftBehindTests(_ s: E2ESuite) {
    // A page copied into Side from the bar of ⌘T's New Page (⌘⇧⏎: the side chip, the row's Duplicate) leaves no blank New
    // Page in Main: Main goes back to the page it showed, the keyboard stays on the copy. Runs what ⌘T and the pick run
    // (the commands, the bar's model), not the keys.
    s.test("new page left behind: a page copied into Side from ⌘T's bar leaves no New Page in Main",
           requires: [.shellDriver, .commandDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let env = system.env
      let home = try await ctx.workspace(d, "Side copy", tree: [("home", [])])
      await d.e2eSelectTab(id: home["home"])
      let homeWS = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == home.ws }, "the test workspace")
      let homePage = try ctx.unwrap(homeWS.primaryTab, "its page")
      try await ctx.waitUntil("its page has its name", timeout: 10) { homePage.title?.isEmpty == false }
      env.run(.newPage, keyboardShortcut: true)   // ⌘T
      try await ctx.waitUntil("⌘T opens Lazy Search on a New Page", timeout: 3) {
        homeWS.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
      }
      // Copied into Side from the open bar (⌘⇧⏎): the side chip pinned, the row's Duplicate picked.
      let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      model.togglePin(.side)
      @MainActor func row() -> Int? {
        model.flatOptions.firstIndex {
          // Its open page, or the history's row for it (typed, it's a page visited too).
          if case .historyItem(_, let open, _) = $0.action { return open == homePage.id }
          return $0.action == .tab(id: homePage.id, pendingDeletion: false)
        }
      }
      // A New Page's search lists nothing until something is typed: the page's name.
      model.setSearchText(try ctx.unwrap(homePage.title, "its name"), autocompleteSuggestion: nil)
      _ = await ctx.poll(timeout: 3) { row() != nil }
      let index = try ctx.unwrap(row(), "the page's row in \(model.flatOptions.map(\.title))")
      model.highlightedIndex = index
      ctx.expect(model.activeModifiers.contains(.side), "the side chip")
      model.chooseSecondary(model.flatOptions[index])
      try await ctx.waitUntil("Main back on the workspace's page, the copy in Side", timeout: 4) {
        !commands.e2eIsCommandBarOpen && homeWS.primaryTab === homePage
          && homeWS.secondaryTab.map { $0 !== homePage && $0.url == homePage.url } == true
      }
      ctx.expect(!homeWS.tabs.contains(where: \.isFreshNewPage), "⌘T's New Page went")
      ctx.expectEqual(homeWS.liveState.focusedOn, .secondary, "the keyboard on the copy")
    }

    // The swipe's previews (`WorkspaceColumnPreview`): a workspace's column, left with its unused New Page, keeps that
    // page's row while it slides away, though the switch has taken the page (a swipe caught on its way switches with the
    // column on screen).
    s.test("new page left behind: a workspace left mid-swipe keeps its New Page's row until its column is off screen",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let left = try await ctx.workspace(d, "Left mid-swipe", tree: [("kept", [])])
      let next = try await ctx.workspace(d, "Beside it", tree: [("beside", [])])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == left.ws }, "the workspace")
      let beside = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == next.ws }, "the one after it")
      @MainActor func settled(_ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 5) {
          !row.swipe.isActive && row.swipe.view?.isCovered == false && row.swipe.view?.previewsSettledForTesting == true
        }
      }
      await d.e2eSelectWorkspace(id: left.ws)
      try await ctx.waitUntil("on the workspace", timeout: 3) { app.currentWorkspace === ws }
      try ctx.require(WorkspaceRing.around(ws, in: app.library)[1] === beside, "the other is the next one")
      let page = try ctx.unwrap(app.actions.newPage(inSide: false, openCommandBar: false), "a New Page")
      ctx.onCleanup { if !page.liveState.pendingDeletion { app.actions.removingTab(page, userInitiated: false, canUndo: false) } }
      @MainActor func shows(_ rows: [SidebarRow]) -> Bool {
        rows.contains { if case .tab(let tab, _) = $0.kind { return tab === page } else { return false } }
      }
      try await settled("the New Page in its parked preview")
      await ctx.sleep(0.6)
      let parked = try ctx.unwrap(row.swipe.view?.debugPreviewRows(of: ws.id), "its parked preview")
      ctx.expect(shows(parked.rows), "the preview has the New Page's row")
      ctx.capture(w, "leaving-f0.png")

      // − is toward the next workspace.
      let away = try ctx.unwrap(row.debugBeginSwipe(), "a swipe to the next one")
      for step in 1...4 {
        row.debugSwipe(away, amount: -CGFloat(step) / 10)
        await ctx.sleep(0.012)
      }
      row.debugSwipe(away, amount: -0.4, ended: true)
      await ctx.sleep(0.06)
      let caught = try ctx.unwrap(row.debugBeginSwipe(), "a swipe catching it on its way")
      ctx.expect(app.currentWorkspace === beside, "caught on its way, it switched to the next one")
      ctx.expect(!ws.tabs.contains(where: \.isFreshNewPage), "the switch took the unused New Page")
      // Held with the left column part way in view, as it slides away.
      for (i, shown) in ([0.7, 0.5, 0.3] as [CGFloat]).enumerated() {
        row.debugSwipe(caught, amount: shown)
        await ctx.sleep(0.3)
        ctx.capture(w, "leaving-f\(i + 1).png")
        let leaving = try ctx.unwrap(row.swipe.view?.debugPreviewRows(of: ws.id), "the column sliding away")
        ctx.expect(shows(leaving.rows), "step \(i + 1): the column sliding away keeps the New Page's row")
      }
      row.debugSwipe(caught, amount: 0, complete: true)
      try await settled("the caught swipe landed on the next one")
      ctx.capture(w, "leaving-f4-landed.png")
      let after = try ctx.unwrap(row.swipe.view?.debugPreviewRows(of: ws.id), "its preview, off screen")
      ctx.expect(!shows(after.rows), "off screen again, its preview is without it")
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
