#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A link that wants a new tab from a page popped out in the key mini-window
/// asks "Open subpage?" inside the mini-window. Esc and a click on the dimmed page cancel
/// (no tab, the engine's child is closed); Return returns the mini-window and opens the subpage as the page's
/// switched-to child in the main window, keeping Chromium's child browser (its `window.opener` is the page).
extension UISuites {
  func addMiniWindowSubpageTests(_ s: E2ESuite) {
    s.test("mini-window: a link asks \"Open subpage?\" there; Esc / a click outside cancel; Return opens it in the main window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Subpage", tree: [("page", [])])
      let (ws, page) = (t.ws, t["page"])
      let pageID = try ctx.unwrap(UUID(uuidString: page), "page id")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      if !ctx.runner.engineIsMock { try await ctx.loadFixture(b, "/popup/links.html") }

      await d.e2eOpenMiniWindow(tabID: page)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: page) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: page), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { if d.e2eMiniWindow(tabID: page) != nil { app.effects.miniWindows.close(tabID: pageID) } }
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("mini-window is key", timeout: 3) { mini.isKeyWindow }
      if !ctx.runner.engineIsMock { try await ctx.waitForJS(b, "document.visibilityState === 'visible'", timeout: 5) }

      @MainActor func prompt() -> ConfirmationRequest? { app.effects.miniWindows.prompt(for: pageID)?.request }
      @MainActor func openLink(_ selector: String, disposition: OpenDisposition, modifiers: NSEvent.ModifierFlags) async throws {
        if let mock = b as? MockBrowserHandle {
          mock.simulateWindowOpen(url: URL(string: "https://example.com/child?via=\(selector.dropFirst())"), disposition: disposition)
        } else {
          await E2EInput.click(at: try await ctx.windowPoint(for: selector, handle: b), in: mini, modifiers: modifiers)
        }
        try await ctx.waitUntil("\"Open subpage?\" shown in the mini-window (\(selector))", timeout: 4) { prompt()?.title == "Open subpage?" }
        ctx.expectEqual(prompt()?.message, "Minimize this mini-window to open link", "prompt text")
        ctx.expectEqual(prompt()?.buttons.map(\.title) ?? [], ["Close popout & open subpage", "Cancel"], "prompt buttons")
        ctx.expect(ctx.children(d, ws, of: page).isEmpty, "no tab before the answer")
        ctx.expectEqual(app.runtime.pendingSubpageCount, 1, "the engine's child browser waits for the answer")
        ctx.expect(app.effects.miniWindows.window(for: pageID) === mini, "still popped out")
      }

      // A point on the page right of the dialog (blank in the fixture): dimmed by the scrim while the question shows.
      let card = b.view.convert(b.view.bounds, to: nil)
      let outside = NSPoint(x: card.maxX - 20, y: card.midY)
      @MainActor func pixelOutside() -> E2ECapture.Pixel? {
        guard let image = E2ECapture.windowImage(mini) else { return nil }
        return E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: outside.x, y: mini.frame.height - outside.y), scale: CGFloat(image.width) / mini.frame.width)
      }
      let undimmed = pixelOutside()

      // 1. ⌘-click, Esc: nothing opens, the child browser is closed.
      try await openLink("#plain", disposition: .newBackgroundTab, modifiers: .command)
      await ctx.sleep(0.4)   // the 0.2 s fade-in
      ctx.capture(mini, "open-subpage-prompt")
      if let undimmed, let dimmed = pixelOutside() {
        ctx.expect(dimmed.r < undimmed.r - 10 && dimmed.g < undimmed.g - 10 && dimmed.b < undimmed.b - 10,
                   "on screen: the page is dimmed under the question (the overlay is above the page view)", "\(undimmed) → \(dimmed)")
      } else {
        ctx.log("mini-window capture unavailable: dimming not checked")
      }
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("Esc cancels", timeout: 3) { prompt() == nil }
      ctx.expect(ctx.children(d, ws, of: page).isEmpty, "Esc: no sub-page")
      try await ctx.waitUntil("Esc: the child browser is dropped", timeout: 3) { app.runtime.pendingSubpageCount == 0 }
      ctx.expect(d.e2eMiniWindow(tabID: page) != nil, "Esc: the page stays popped out")

      // 2. ⌘-click, click on the dimmed page outside the dialog.
      try await openLink("#plain", disposition: .newBackgroundTab, modifiers: .command)
      await E2EInput.click(at: outside, in: mini)
      try await ctx.waitUntil("a click on the dimmed page cancels", timeout: 3) { prompt() == nil }
      ctx.expect(ctx.children(d, ws, of: page).isEmpty, "click outside: no sub-page")
      ctx.expectEqual(app.runtime.pendingSubpageCount, 0, "click outside: the child browser is dropped")

      // 3. target=_blank (rel=opener), Return: the mini-window returns, the child opens in the main window.
      try await openLink("#blank-opener", disposition: .newForegroundTab, modifiers: [])
      await E2EInput.press(.returnKey, in: mini)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: page) == nil }
      try await ctx.waitUntil("the sub-page opens under the page", timeout: 4) { ctx.children(d, ws, of: page).count == 1 }
      let child = ctx.children(d, ws, of: page)[0]
      try await ctx.waitUntil("switched to the sub-page", timeout: 3) { d.e2eActiveTabID() == child }
      try await ctx.waitUntil("main window key again", timeout: 3) { w.isKeyWindow }
      ctx.expectEqual(app.runtime.pendingSubpageCount, 0, "no child left waiting")
      ctx.expect(ctx.tab(d, page) != nil, "the popped-out page is back in the sidebar")
      if !ctx.runner.engineIsMock {
        let childBrowser = try ctx.unwrap(d.e2eBrowser(tabID: child), "sub-page browser")
        ctx.expect(childBrowser.state.url?.query()?.contains("via=blank-opener") == true, "the sub-page is the link's page", childBrowser.state.url?.absoluteString)
        _ = try await ctx.waitForJS(childBrowser, "window.opener !== null", timeout: 5)
      }
      ctx.capture(w, "open-subpage-opened")
      ctx.checkTree(d, "after Open subpage")
    }
  }
}
