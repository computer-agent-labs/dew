#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A mouse's Back and Forward side buttons (AppKit's button numbers 3 and 4) go back and forward in the page under the
/// pointer, as the top bar's Back and Forward do, and nowhere when that page has no history that way. Over Dew's own
/// chrome (the sidebar, the top bar) nothing moves, as in Chrome. A navigation swipe does the same. Each page has three
/// documents, so a press that moved a page twice (Chromium and Dew both) would show.
extension UISuites {
  func addMouseSideButtonTests(_ s: E2ESuite) {
    s.test("mouse side buttons: Back and Forward go back and forward one step in the page under the pointer (main, or a split page just shown and once clicked), nowhere past its history; over the sidebar nothing moves; a navigation swipe does the same",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let wasShowing = panel.showing
      let ids = try await ctx.workspace(d, "Side buttons", tree: [("main", []), ("other", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/tab", ["n": "other"])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      let mainID = ids["main"]
      try await ctx.clickRow(d, w, mainID)
      let main = try await ctx.readyBrowser(d, w, mainID)
      try await ctx.loadFixture(main, "/nav/b.html")
      try await ctx.loadFixture(main, "/nav/c.html")

      @MainActor func page(_ b: any BrowserHandle) -> String { b.state.url?.lastPathComponent ?? "-" }
      @MainActor func middle(of b: any BrowserHandle) -> NSPoint { b.view.convert(NSPoint(x: b.view.bounds.midX, y: b.view.bounds.midY), to: nil) }
      @MainActor func press(_ button: E2EInput.Button, at point: NSPoint) async { await E2EInput.click(at: point, in: w, button: button) }
      /// `b` settles on `name` and stays there (a second step would come within the half second).
      @MainActor func settles(_ b: any BrowserHandle, on name: String, _ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 6) { page(b) == name && !b.state.isLoading }
        await ctx.sleep(0.5)
        ctx.expectEqual(page(b), name, "\(what), one step only")
      }

      // Chromium's page in the main pane: Chromium moves it itself.
      await press(.back, at: middle(of: main))
      try await settles(main, on: "b.html", "Back over the page: on B")
      await press(.forward, at: middle(of: main))
      try await settles(main, on: "c.html", "Forward over the page: on C again")
      await press(.forward, at: middle(of: main))
      await ctx.sleep(1)
      ctx.expectEqual(page(main), "c.html", "Forward with nothing ahead: the page stays")

      // A split page just shown. In a background run (Dew's window on another desktop) Chromium counts it hidden and keeps
      // its input view hidden until its first click, so the press never reaches the page and Dew moves it; with Dew in
      // front Chromium has it. Either way one step, and the main page beside it stays.
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      ctx.onCleanup { if panel.isShowingOrOpening, !wasShowing { app.toggleSplitScreen() } }
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
      }
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString), "the side page's browser")
      try await ctx.waitForJS(sideBrowser, "window.__ready === true", timeout: 15)
      try await ctx.loadFixture(sideBrowser, "/nav/a.html")
      try await ctx.loadFixture(sideBrowser, "/nav/b.html")
      await press(.back, at: middle(of: sideBrowser))
      try await settles(sideBrowser, on: "a.html", "Back over the split page just shown: on A")
      ctx.expectEqual(page(main), "c.html", "the main page beside it stays")
      // Once clicked, Chromium has the press: still one step.
      await E2EInput.click(at: middle(of: sideBrowser), in: w)
      await ctx.sleep(0.5)
      await press(.forward, at: middle(of: sideBrowser))
      try await settles(sideBrowser, on: "b.html", "Forward over the clicked split page: on B")
      await press(.back, at: middle(of: sideBrowser))
      try await settles(sideBrowser, on: "a.html", "Back over the clicked split page: on A")
      await press(.back, at: middle(of: main))
      try await settles(main, on: "b.html", "Back over the main page: on B")
      ctx.expectEqual(page(sideBrowser), "a.html", "the split page beside it stays")

      // Over the sidebar (another page's row): nothing moves, as in Chrome, and the row under the pointer isn't opened.
      await d.e2eSelectTab(id: mainID)
      try await ctx.waitUntil("the main page is current", timeout: 4) { d.e2eActiveTabID() == mainID }
      let row = try ctx.unwrap(await ctx.rowFrame(d, ids["other"]), "the other page's row")
      @MainActor func nothingMoves(_ what: String) async {
        await ctx.sleep(1)
        ctx.expectEqual(page(main), "b.html", "\(what): the main page stays")
        ctx.expectEqual(page(sideBrowser), "a.html", "\(what): the split page stays")
        ctx.expectEqual(d.e2eActiveTabID(), mainID, "\(what): the row under the pointer isn't opened")
      }
      await press(.forward, at: NSPoint(x: row.midX, y: row.midY))
      await nothingMoves("Forward over the sidebar")

      // A navigation swipe (Logi Options+'s Back and Forward, a three-finger swipe set to swipe between pages): the same
      // pages, one step each. No engine moves a page on it in Dew's windows; Dew does.
      E2EInput.swipe(back: false, at: NSPoint(x: row.midX, y: row.midY), in: w)
      await nothingMoves("a Forward swipe over the sidebar")
      E2EInput.swipe(back: true, at: middle(of: main), in: w)
      try await settles(main, on: "a.html", "a Back swipe over the page: on A")
      E2EInput.swipe(back: false, at: middle(of: sideBrowser), in: w)
      try await settles(sideBrowser, on: "b.html", "a Forward swipe over the split page: on B")
      ctx.expectEqual(page(main), "a.html", "the main page beside it stays")
      E2EInput.swipe(back: false, at: middle(of: sideBrowser), in: w)
      await ctx.sleep(1)
      ctx.expectEqual(page(sideBrowser), "b.html", "a Forward swipe with nothing ahead: the page stays")
    }
  }
}
