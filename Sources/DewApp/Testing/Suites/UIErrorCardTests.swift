import AppKit
import DewCore

/// The error card over a page whose load failed (`ErrorPageView`, from `TabLiveState.loadState`). Chromium retries an
/// error page on its own (auto-reload, +1 s, +5 s, 30 s…) only while the page is visible: in a mini-window (which shows
/// Chromium's own error page, no card) it does, and the retry that loads the page used to leave the error behind, so the
/// page came back to the main window under a card. In the main window the card covers the page, Chromium sees it hidden
/// and doesn't retry: the card stays until Try again.
extension UISuites {
  func addErrorCardTests(_ s: E2ESuite) {
    s.test("error card: a page that failed in a mini-window and loaded on Chromium's retry there comes back with no card",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
      await f.setComeback(up: false)
      ctx.onCleanup { await f.setComeback(up: false) }
      let tree = try await ctx.workspace(d, "Error card mini", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { if tab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(tab) } }
      mini.makeKeyAndOrderFront(nil)

      app.runtime.navigate(tab, to: origin.appending(path: "nav/b.html"))
      try await ctx.waitUntil("the load failed (server down)", timeout: 15) { tab.liveState.loadState.error?.code == -102 }
      let up = await f.setComeback(up: true)
      ctx.expect(up, "the server is back")
      let start = Date()
      try await ctx.waitUntil("Chromium's retry loaded the page in the mini-window", timeout: 20) {
        tab.liveState.loadState == .loaded(nil) && tab.title == "Nav B"
      }
      ctx.metric("ui.error_card.mini_window_loaded_after_server_back", Date().timeIntervalSince(start) * 1000)

      app.effects.returnFromMiniWindow(tab)
      try await ctx.waitUntil("back in the main window", timeout: 5) { tab.liveState.miniWindowID == nil && d.e2eActiveTabID() == id }
      await ctx.sleep(0.5)
      ctx.expect(tab.liveState.loadState.error == nil, "no error card over the loaded page")
      ctx.expect(app.runtime.browser(for: tab)?.state.lastError == nil, "no error behind it")
    }

    s.test("error card: in the main window the card stays while the server is down; Try again loads the page",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
      await f.setComeback(up: false)
      ctx.onCleanup { await f.setComeback(up: false) }
      let tree = try await ctx.workspace(d, "Error card", tree: [("page", [])], urls: [origin.appending(path: "nav/b.html")])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      try await ctx.waitUntil("the error card shows (server down)", timeout: 15) { tab.liveState.loadState.error?.code == -102 }
      await ctx.sleep(1.5)
      ctx.expect(tab.liveState.loadState.error?.code == -102, "the card stays while the server is down")
      let up = await f.setComeback(up: true)
      ctx.expect(up, "the server is back")
      app.runtime.reload(tab)   // the card's Try again
      try await ctx.waitUntil("Try again loaded the page and the card went", timeout: 10) {
        tab.liveState.loadState == .loaded(nil) && tab.title == "Nav B"
      }
    }
  }
}
