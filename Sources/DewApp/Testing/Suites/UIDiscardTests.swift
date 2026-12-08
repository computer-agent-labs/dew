#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A hidden page freed in place by the app (`TabRuntime.discard`, Chromium patch 0009) comes back with its Magic colours
/// and its history when it's shown again. ENV-blocked on an engine without the patch.
extension UISuites {
  func addDiscardTests(_ s: E2ESuite) {
    s.test("magic: a page freed in place comes back with its Magic colours and its history; the band keeps its look meanwhile",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if !app.runtime.keepsHistoryWhenFreeing { try ctx.envBlocked("this engine can't free pages in place (no Chromium patch 0009)") }
      let previous = app.preferences.colorScheme
      app.preferences.colorScheme = .magic
      defer { app.preferences.colorScheme = previous; app.updatePalette() }
      // Freeing a page isn't a page crash (the count kept for the next launch's crash summary).
      var pageCrashes = 0
      let countCrash = app.runtime.onPageCrash
      app.runtime.onPageCrash = { reason in pageCrashes += 1; countCrash?(reason) }
      defer { app.runtime.onPageCrash = countCrash }
      let ids = try await ctx.workspace(d, "Freed", tree: [("t", []), ("o", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ids.ws) }
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["t"]), "tab id")), "page")
      try await ctx.clickRow(d, w, ids["t"])
      let browser = try await ctx.readyBrowser(d, w, ids["t"])
      let red = try ctx.fixture("/theme/red.html")
      browser.load(red)
      func isRed(_ c: RGBA?) -> Bool { c.map { $0.r > 0.85 && $0.g < 0.2 && $0.b < 0.2 } ?? false }
      @MainActor func band() -> RGBA? { if case .solid(let c)? = tab.liveState.toolbarAppearance { return c } else { return nil } }
      try await ctx.waitUntil("the band and Magic take the page's red top", timeout: 10) {
        isRed(band()) && isRed(app.palette.appliedPage?.sampledTop) && browser.state.url?.path == red.path
      }
      ctx.expect(tab.liveState.canGoBack, "the page has history")

      try await ctx.clickRow(d, w, ids["o"])
      _ = try await ctx.readyBrowser(d, w, ids["o"])
      await ctx.sleep(1)
      ctx.expect(app.runtime.discard(tab), "the hidden page is freed in place")
      ctx.expect(tab.liveState.isDiscarded && !tab.isLoaded && tab.liveState.loadState == .notLoaded, "shown as unloaded")
      ctx.expect(app.runtime.browser(for: tab) === browser, "the same browser")
      ctx.expect(tab.liveState.canGoBack, "its history stays")
      ctx.expect(isRed(band()), "its look stays")
      await ctx.sleep(1)
      ctx.expect(tab.liveState.isDiscarded && !tab.liveState.isCrashed && tab.liveState.trouble == nil, "still freed while hidden, no crash state")

      // Shown again: it loads again in the same browser; the band never shows another colour meanwhile.
      var looks: [String] = []
      try await ctx.clickRow(d, w, ids["t"])
      try await ctx.waitUntil("the page loads again", timeout: 15) {
        if let c = band() { if looks.last != c.hex { looks.append(c.hex) } } else if looks.last != "none" { looks.append("none") }
        return tab.isLoaded && tab.liveState.loadState == .loaded(nil) && browser.state.url?.path == red.path
      }
      ctx.log("band while loading again: \(looks.joined(separator: " → "))")
      ctx.expect(looks.allSatisfy { $0 == looks.first } && isRed(band()), "the band stays red while the page loads again", looks.joined(separator: " → "))
      try await ctx.waitUntil("Magic takes the reloaded page's red top again", timeout: 10) {
        isRed(app.palette.appliedPage?.sampledTop) && isRed(band()) && browser.state.topEdgeSampled
      }
      ctx.expect(app.runtime.browser(for: tab) === browser, "in the same browser")
      ctx.expectEqual(pageCrashes, 0, "no page crash counted")
      ctx.expect(!app.runtime.isFollowingCrashReload(of: tab), "its reload wasn't a crash reload")
      ctx.expectEqual(try await browser.evaluateJavaScript("document.wasDiscarded"), "true", "document.wasDiscarded")
      ctx.expect(tab.liveState.canGoBack, "Back is there")
      app.runtime.goBack(tab)
      try await ctx.waitUntil("Back goes to the page before", timeout: 10) {
        browser.state.url?.path == "/nav/a.html" && !browser.state.isLoading
      }
    }
  }
}
