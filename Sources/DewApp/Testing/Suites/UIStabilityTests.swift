#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Stability: a page's dialog goes by itself once the page stops waiting for it, and a
/// page whose renderer crashed while hidden reloads when it's shown, once (no crash loops; the crash card then,
/// `UIPageTroubleTests`).
extension UISuites {
  func addStabilityTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]

    s.test("stability: a page's dialog goes by itself when the page goes to another site", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Dialog reset", tree: [("page", [])], urls: [try ctx.fixture("/dialogs/")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      try await ctx.clickRow(d, w, tree["page"])
      let b = try await ctx.readyBrowser(d, w, tree["page"])
      let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap(app.findTab), "page")
      _ = try await ctx.js(b, "(setTimeout(function () { document.getElementById('confirm').click(); }, 0), true)")
      try await ctx.waitUntil("the dialog shows", timeout: 5) {
        if case .jsDialog? = app.cards.top { return true } else { return false }
      }
      var other = try ctx.unwrap(URLComponents(url: try ctx.fixture("/nav/b.html"), resolvingAgainstBaseURL: false), "fixture URL")
      other.host = "localhost"
      app.runtime.navigate(tab, to: try ctx.unwrap(other.url, "the other site"))
      try await ctx.waitUntil("the dialog went with the page", timeout: 10) {
        !app.cards.shownInWindow.contains { if case .jsDialog = $0 { return true } else { return false } }
      }
      try await ctx.waitUntil("the other site loaded", timeout: 15) {
        guard let state = d.e2eBrowser(tabID: tree["page"])?.state else { return false }
        return state.url?.host() == "localhost" && !state.isLoading
      }
      await ctx.sleep(0.3)
      ctx.capture(w, "dialog-gone-with-its-page")
    }

    s.test("stability: a page whose renderer crashed while hidden reloads in place when shown; crashing again within 30 s of that it's left crashed with the card, on screen or hidden",
           timeout: 120, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Crash reload", tree: [("shown", []), ("crashes", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let crashStart = Date().addingTimeInterval(-1)
      // The renderer crashes are intended: their reports (written up to ~20 s later) aren't findings. Nothing is deleted.
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      let tab = try ctx.unwrap(UUID(uuidString: tree["crashes"]).flatMap(app.findTab), "page")
      @MainActor func crash(_ handle: any BrowserHandle) {
        // Not awaited: the renderer may never answer.
        Task { @MainActor in _ = await DewEngineBootstrap.devTools(handle, method: "Page.crash", params: nil) }
      }
      try await ctx.clickRow(d, w, tree["crashes"])
      let first = try await ctx.readyBrowser(d, w, tree["crashes"])
      try await ctx.clickRow(d, w, tree["shown"])
      _ = try await ctx.readyBrowser(d, w, tree["shown"])

      crash(first)
      try await ctx.waitUntil("the hidden page's renderer crashed", timeout: 10) { tab.liveState.isCrashed }
      await ctx.sleep(0.5)
      ctx.expect(d.e2eBrowser(tabID: tree["crashes"]) === first && first.state.isCrashed, "hidden: not reloaded yet")

      try await ctx.clickRow(d, w, tree["crashes"])
      try await ctx.waitUntil("reloaded in place as it was shown", timeout: 15) {
        !tab.liveState.isCrashed && !first.state.isLoading && first.state.title == "Nav B" && tab.liveState.trouble == nil
      }
      ctx.expect(d.e2eBrowser(tabID: tree["crashes"]) === first, "the same browser: its history stays")
      ctx.capture(w, "crashed-while-hidden-reloaded")

      // On screen, soon after that reload: the card says it crashed again, and it isn't reloaded by itself.
      crash(first)
      try await ctx.waitUntil("the card says it crashed again", timeout: 10) { tab.liveState.trouble == .crashed(again: true) }
      await ctx.sleep(1.5)
      ctx.expect(d.e2eBrowser(tabID: tree["crashes"]) === first && tab.liveState.isCrashed, "left crashed: no crash loop")
      ctx.capture(w, "crashed-again-on-screen")

      // Reloaded by hand, then hidden and crashing again within 30 s of that: left crashed, the card shows when shown.
      app.runtime.reload(tab)
      try await ctx.waitUntil("reloaded", timeout: 15) {
        !tab.liveState.isCrashed && !first.state.isLoading && tab.liveState.trouble == nil
      }
      try await ctx.clickRow(d, w, tree["shown"])
      _ = try await ctx.readyBrowser(d, w, tree["shown"])
      crash(first)
      try await ctx.waitUntil("crashed again while hidden", timeout: 10) { tab.liveState.isCrashed }
      try await ctx.clickRow(d, w, tree["crashes"])
      await ctx.sleep(1.5)
      ctx.expect(d.e2eBrowser(tabID: tree["crashes"]) === first && tab.liveState.isCrashed
                 && tab.liveState.trouble == .crashed(again: true), "left crashed with the card: no crash loop")
      ctx.capture(w, "crashed-again-left-crashed")

      app.runtime.reload(tab)
      try await ctx.waitUntil("a reload by hand recovers it", timeout: 15) {
        guard let state = d.e2eBrowser(tabID: tree["crashes"])?.state else { return false }
        return !tab.liveState.isCrashed && !state.isLoading && tab.liveState.trouble == nil
      }
    }

    s.test("stability: a crash reload stopped before its page loads is forgotten (the engine's cancel reaches the crash tracker)",
           timeout: 120, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Crash reload cancel", tree: [("shown", []), ("slow", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/slow", ["ms": "6000", "title": "Slow"])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let crashStart = Date().addingTimeInterval(-1)
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      let tab = try ctx.unwrap(UUID(uuidString: tree["slow"]).flatMap(app.findTab), "page")
      try await ctx.clickRow(d, w, tree["slow"])
      let first = try await ctx.readyBrowser(d, w, tree["slow"], fixtureReady: false, timeout: 30)
      try await ctx.clickRow(d, w, tree["shown"])
      _ = try await ctx.readyBrowser(d, w, tree["shown"])

      Task { @MainActor in _ = await DewEngineBootstrap.devTools(first, method: "Page.crash", params: nil) }
      try await ctx.waitUntil("the hidden page's renderer crashed", timeout: 10) { tab.liveState.isCrashed }
      try await ctx.clickRow(d, w, tree["slow"])
      try await ctx.waitUntil("its crash reload started in place (the page answers in 6 s)", timeout: 5) {
        app.runtime.isFollowingCrashReload(of: tab) && d.e2eBrowser(tabID: tree["slow"]) === first && first.state.isLoading
      }
      // Stopped before the page answers: CEF reports ERR_ABORTED, which the bridge passes on without an error for the page.
      app.runtime.stop(tab)
      try await ctx.waitUntil("the cancel reached the crash tracker", timeout: 5) { !app.runtime.isFollowingCrashReload(of: tab) }
      ctx.expect(tab.liveState.loadState.error == nil, "no error shown for the page")
      try await ctx.waitUntil("the frost over the reloading page goes once its load stopped", timeout: 5) { tab.liveState.trouble == nil }
    }
  }
}
