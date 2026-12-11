#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Free (unload) by hand on the shown page (`BrowserActions.unloadByHand`, what the page menu's item calls): its browser
/// closes, the main pane shows the empty workspace's background, and nothing loads in its place, the workspace's last
/// loaded page too. Nothing selected stays so through a switch away and back, and through ⌘T then Esc; a click on a row
/// opens a page from there.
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
      app.actions.unloadByHand([a])
      try await ctx.waitUntil("a unloaded", timeout: 3) { runtime.browser(for: a) == nil }
      ctx.expect(ws.primaryTab === b && app.displayedPrimaryTab === b, "b is still shown")

      // The shown page, the workspace's last loaded one.
      app.actions.unloadByHand([b])
      try await ctx.waitUntil("b unloaded, no page shown", timeout: 3) {
        runtime.browser(for: b) == nil && app.displayedPrimaryTab == nil
      }
      ctx.expect(b.workspace === ws, "b stays in the list")
      try await expectNoPageLoads(ctx, app, ws, for: 1.2, "after the unload")
      ctx.expect(app.palette.showsWallpaper, "the empty workspace's background shows")
      ctx.expect(E2EViewFrames.frame("content.newPageBackground", in: w) != nil, "the background view is in the window")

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
    }
  }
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
    }]
  }
}
