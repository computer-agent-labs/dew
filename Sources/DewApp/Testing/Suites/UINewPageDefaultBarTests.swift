#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The New Page's offer to make Dew the default browser (`NewPageDefaultBar`, `DefaultBrowserNudge`), with the default
/// browser, the clock and macOS's answer stood in for: when it shows, that its ✕ holds on the next New Pages, and what
/// each answer does.
extension UISuites {
  func addNewPageDefaultBarTests(_ s: E2ESuite) {
    s.test("new page: the default browser offer stays until its ✕, comes back in hours, then the next day, and goes with a yes",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let nudge = app.services.defaultBrowserNudge
      let start = try ctx.unwrap(app.currentWorkspace, "the current workspace")
      let saved = (scene: NewPageLook.pinnedScene, scheme: app.colorScheme, now: nudge.now, ask: nudge.ask)
      var clock = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600)
      ctx.onCleanup {
        DefaultBrowser.statusOverride = nil
        nudge.runsInTests = false
        nudge.browserInTests = nil
        nudge.now = saved.now
        nudge.ask = saved.ask
        nudge.e2eReset()
        NewPageLook.pinnedScene = saved.scene
        app.colorScheme = saved.scheme
        env.modals.dismiss()
        app.actions.goToWorkspace(start)
      }
      @MainActor func bar() -> CGRect? { nudge.phase == .hidden ? nil : E2EViewFrames.frame("newPageDefault", in: w) }
      @MainActor func said() -> String? {
        var views = [w.contentView].compactMap { $0 }
        while let view = views.popLast() {
          if let bar = view as? NewPageDefaultBar, !bar.isHiddenOrHasHiddenAncestor { return bar.said }
          views += view.subviews
        }
        return nil
      }
      @MainActor func click(_ id: String) async throws {
        let r = try ctx.unwrap(E2EViewFrames.frame(id, in: w), id)
        await E2EInput.click(at: NSPoint(x: r.midX, y: r.midY), in: w)
      }

      NewPageLook.pinnedScene = "calm-clouds"
      nudge.e2eReset()
      nudge.runsInTests = true
      nudge.browserInTests = "Google Chrome"
      nudge.now = { clock }
      DefaultBrowser.statusOverride = .other
      let ws = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
      ctx.onCleanup { if app.library.workspaces.contains(ws) { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) } }
      await ctx.sleep(0.3)
      app.actions.editWorkspace(ws, title: "Offer", icon: "🧹")
      ws.liveState.editingAttribute = nil
      try await ctx.waitUntil("its New Page", timeout: 3) { ws.tabs.count == 1 }

      /// The page shown gets an address, and a New Page opens beside it.
      @MainActor func nextNewPage() async throws {
        env.modals.dismiss()
        let shown = try ctx.unwrap(app.focusedTab, "the page shown")
        app.navigate(tabID: shown.id, to: try ctx.fixture("/theme/red.html"))
        try await ctx.waitUntil("the page has an address", timeout: 5) { !shown.isNewPage }
        env.newPageCommand(inSide: false)
        try await ctx.waitUntil("another New Page", timeout: 3) { app.focusedTab?.isNewPage == true && app.focusedTab !== shown }
        await ctx.sleep(0.4)
      }

      try await ctx.waitUntil("the offer, on the first New Page", timeout: 3) { bar() != nil }
      ctx.expectEqual(said(), DefaultBrowserNudgeWords.line(browser: "Google Chrome"), "it names the default browser")
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.6)
        ctx.capture(w, "new-page-default-\(scheme == .dark ? "dark" : "light")")
      }
      app.colorScheme = saved.scheme

      // Another browser took over while the page is up: the next look brings the line and its bar along.
      let chrome = try ctx.unwrap(bar(), "the bar, naming Chrome")
      nudge.browserInTests = "A Browser With Quite a Long Name"
      nudge.refresh()
      try await ctx.waitUntil("the longer name, whole", timeout: 3) {
        said() == DefaultBrowserNudgeWords.line(browser: nudge.browserInTests) && (bar()?.width ?? 0) > chrome.width + 60
      }
      nudge.browserInTests = "Safari"
      try await nextNewPage()
      ctx.expectEqual(said(), DefaultBrowserNudgeWords.line(browser: "Safari"), "the next New Page names Safari")
      ctx.capture(w, "new-page-default-safari")

      // Left alone it stays; words in the search have the page to themselves. The words go in where the field's own typing
      // puts them (the search's model; Ask's text view, as its keys do), so this runs with Dew in the background too.
      try await nextNewPage()
      ctx.expect(bar() != nil, "left alone, it's on the next New Page too")
      let search = try ctx.unwrap(env.currentLazySearchModel(), "the New Page's search")
      search.searchText = "dew"
      try await ctx.waitUntil("words in the search: it's out of the way", timeout: 3) { E2EViewFrames.frame("newPageDefault", in: w) == nil }
      search.searchText = ""
      try await ctx.waitUntil("nothing in the search: back", timeout: 3) { bar() != nil }
      // A question in Ask too, where the build has it: ⇥'s switch, then Ask's own field.
      if AppExtras.newPageAsk != nil {
        search.setNewPageMode(.ask)
        try await ctx.waitUntil("Ask, nothing written: it stays", timeout: 3) { search.newPageMode == .ask && bar() != nil }
        @MainActor func askField(_ view: NSView?) -> NSTextView? {
          guard let view else { return nil }
          if let ask = view as? any NewPageAskField, !ask.isHiddenOrHasHiddenAncestor { return ask.textView }
          return view.subviews.lazy.compactMap { askField($0) }.first
        }
        let ask = try ctx.unwrap(askField(w.contentView), "Ask's field")
        ask.insertText("dew", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await ctx.waitUntil("a question written: it's out of the way", timeout: 3) { E2EViewFrames.frame("newPageDefault", in: w) == nil }
        ask.selectAll(nil)
        ask.doCommand(by: #selector(NSText.deleteBackward(_:)))
        try await ctx.waitUntil("Ask, its words gone: back", timeout: 3) { search.newPageMode == .ask && bar() != nil }
        // ⌫ with nothing written goes back to Search.
        ask.doCommand(by: #selector(NSText.deleteBackward(_:)))
        try await ctx.waitUntil("Search again: back", timeout: 3) { search.newPageMode == .search && bar() != nil }
      }

      try await click("newPageDefault.close")
      try await ctx.waitUntil("✕: gone", timeout: 3) { E2EViewFrames.frame("newPageDefault", in: w) == nil }
      try await nextNewPage()
      ctx.expect(bar() == nil, "not on the next New Page")
      clock += 2 * 3600
      try await nextNewPage()
      ctx.expect(bar() != nil, "back after two hours")
      try await click("newPageDefault.close")
      clock += 3 * 3600
      try await nextNewPage()
      ctx.expect(bar() == nil, "✕ again: not after three")
      clock += 1 * 3600
      try await nextNewPage()
      ctx.expect(bar() != nil, "back after four")

      // Keep, at macOS's prompt, is a no too.
      nudge.ask = { false }
      try await click("newPageDefault.set")
      try await ctx.waitUntil("a no to macOS: gone", timeout: 3) { nudge.phase == .hidden }
      clock += 17 * 3600
      try await nextNewPage()
      ctx.expect(bar() == nil, "the third no: not again that day")

      clock += 1 * 3600
      try await nextNewPage()
      ctx.expect(bar() != nil, "back the next day")
      nudge.ask = {
        DefaultBrowser.statusOverride = .dew
        return true
      }
      try await click("newPageDefault.set")
      try await ctx.waitUntil("a yes: it says so", timeout: 3) { nudge.phase == .done }
      await ctx.sleep(0.3)
      ctx.capture(w, "new-page-default-done")
      try await ctx.waitUntil("then it goes", timeout: 5) { nudge.phase == .hidden }
      clock += 48 * 3600
      try await nextNewPage()
      ctx.expect(bar() == nil, "Dew is the default: no offer")
      DefaultBrowser.statusOverride = .linkRouter
      try await nextNewPage()
      ctx.expect(bar() == nil, "a link router opens links: no offer")
    }
  }
}
