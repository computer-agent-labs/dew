#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// ⌘→ opening the side page doesn't wait on the 100 ms debounced displayed-tabs refresh: the refresh is applied on the
/// next main-loop turn (`AppState.refreshSidePane`): the side page is attached to the window,
/// and takes the keyboard when it is the focused pane, well before the debounce would have run, and a key typed then
/// reaches it; also when the panel last showed another side view (Home), which ⌘→ turns back to the page first. A close
/// keeps the debounce (the page stays in the card as it slides shut). `DEW_SIDE_PAGE_DEBOUNCE=1` restores the 100 ms
/// path (the timing checks are skipped then).
extension UISuites {
  func addSidePageNextTurnTests(_ s: E2ESuite) {
    s.test("split: ⌘→ shows the side page on the next turn, not after 100 ms, and a key typed then reaches it; also from Home; ⌘→ again closes it",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let ids = try await ctx.workspace(d, "Side next turn", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = try ctx.unwrap(ids["main"], "main page")
      _ = try await ctx.readyBrowser(d, w, mainID)
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      let sideID = side.id.uuidString
      ctx.onCleanup {
        workspace.liveState.focusedOn = .primary
        if panel.showing { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: sideID)?.view.window === w
      }
      // `readyBrowser` waits for the main pane's page, which a side page never is: wait on the side page's own browser.
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: sideID), "the side page's browser")
      try await ctx.waitUntil("the side page loaded", timeout: 20) { !browser.state.isLoading && browser.state.url != nil }
      if !ctx.runner.engineIsMock { try await ctx.waitForJS(browser, "window.__ready === true", timeout: 20) }
      // A field in the side page that keeps the page's focus (and takes it back when the page is focused again).
      _ = try await ctx.js(browser, """
        (() => { const i = document.createElement('input'); i.id = 'sidekey'; document.body.prepend(i); i.focus();
          window.addEventListener('focus', () => i.focus()); return true })()
        """)
      workspace.liveState.focusedOn = .secondary
      ctx.expect(app.focusedTab === side, "the side page is the focused pane")
      try await ctx.waitUntil("the side page's field has the focus", timeout: 5) { side.liveState.isEditableFocused }

      let debounces = AppState.sidePaneDebounces
      if debounces { ctx.log("DEW_SIDE_PAGE_DEBOUNCE=1: the 100 ms path; timings logged, not checked") }
      @MainActor func attached() -> Bool { app.displayedSecondaryTab === side && d.e2eBrowser(tabID: sideID)?.view.window === w }
      @MainActor func detached() -> Bool { app.displayedSecondaryTab == nil && d.e2eBrowser(tabID: sideID)?.view.window !== w }
      /// Seconds from `t0` (the key press) to `condition`, polled every 2 ms (nil: not within 1 s).
      @MainActor func secondsUntil(since t0: CFTimeInterval, _ condition: () -> Bool) async -> Double? {
        while CACurrentMediaTime() - t0 < 1 {
          if condition() { return CACurrentMediaTime() - t0 }
          await ctx.sleep(0.002)
        }
        return nil
      }
      @MainActor func nextTurnAsks() -> Int { SwitchCost.stats["refresh.ask.nextTurn"]?.count ?? 0 }
      /// The open shows the side page at its width step (`AppState.showSidePageAtOpenStep`), an immediate refresh, unless
      /// `DEW_SPLIT_OLD=1`; then on the next turn.
      @MainActor func immediateAsks() -> Int { SwitchCost.stats["refresh.ask.immediate"]?.count ?? 0 }
      /// A click on an empty part of the side page (its bottom-left corner, below the page's text and links) leaves its
      /// field, as a person does, so ⌘ keys go to Dew, not to the field. Esc doesn't: the field kept the focus on Esc
      /// (on a test Mac). The page keeps the keyboard.
      @MainActor func leaveField(_ label: String) async throws {
        guard side.liveState.isEditableFocused else { return }
        let v = browser.view
        let corner = v.convert(NSPoint(x: 24, y: v.isFlipped ? v.bounds.height - 24 : 24), to: nil)
        await E2EInput.click(at: corner, in: w)
        try await ctx.waitUntil("\(label): a click on the side page's empty part left its field", timeout: 4) {
          !side.liveState.isEditableFocused
        }
      }

      for round in 1...3 {
        // Close with ⌘→: the side page leaves the window after the debounce, as before (it slides shut in the card).
        try await ctx.env.ensureForeground(w)
        // The side page's field has the keyboard, and a field being typed in takes ⌘→ (to the end of the line): leave it
        // first with a click on the page's empty part, as a person would, so the shortcut reaches Dew.
        try await leaveField("round \(round)")
        await ctx.sleep(0.3)   // past the 0.1 s burst window: a single press, not a burst
        var t0 = CACurrentMediaTime()
        E2EInput.pressNow(.rightArrow, modifiers: .command, in: w)
        try await ctx.waitUntil("round \(round): ⌘→ closes the panel", timeout: 2) { !panel.isShowingOrOpening }
        let closeSeconds = await secondsUntil(since: t0, detached)
        ctx.metric("side_page.close_to_detached_ms", (closeSeconds ?? 1) * 1000, unit: "ms")
        ctx.expect(closeSeconds != nil, "round \(round): the side page leaves the window")

        // Round 2 opens from Home: ⌘→ turns the side view back to the page in the same press, 10 ms before the panel
        // shows; that first change must not use up the next turn.
        if round == 2 { panel.sideViewType = .home }
        // Open with ⌘→: attached (and focused) on the next turn; a key typed then lands in its field.
        await ctx.sleep(0.3)
        // The close focused the main page (its focus pass, at the end of the refresh, made it the focused pane): pick the
        // side pane again, as a click on it would, so the reopened side page is the one that takes the keys.
        workspace.liveState.focusedOn = .secondary
        let asks = nextTurnAsks(), immediate = immediateAsks()
        let before = try await ctx.js(browser, "document.getElementById('sidekey').value").string ?? ""
        t0 = CACurrentMediaTime()
        E2EInput.pressNow(.rightArrow, modifiers: .command, in: w)
        let openSeconds = await secondsUntil(since: t0, attached)
        ctx.metric("side_page.open_to_attached_ms", (openSeconds ?? 1) * 1000, unit: "ms")
        try ctx.require(openSeconds != nil, "round \(round): the side page is attached again")
        if !debounces {
          // Front runs on a test Mac (M2, bare): 57-64 ms with the next turn, 154-179 ms with the 100 ms debounce
          // (DEW_SIDE_PAGE_DEBOUNCE=1). Under 100 ms holds only without the debounce.
          ctx.expect((openSeconds ?? 1) < 0.1, "round \(round): attached without the 100 ms debounce (\(Int((openSeconds ?? 1) * 1000)) ms from the press; with the debounce it was 154-179)")
          if AppState.splitOpensOld {
            ctx.expect(nextTurnAsks() > asks, "round \(round): the open asked for a next-turn refresh")
          } else {
            ctx.expect(immediateAsks() > immediate, "round \(round): the open showed the side page at its width step")
          }
        }
        ctx.expect(app.focusedTab === side, "round \(round): the side page is the focused pane")
        // The keyboard follows in the focus pass (at the attach's refresh): type once the side page has it.
        try await ctx.waitUntil("round \(round): the side page has the keyboard", timeout: 2) {
          (w.firstResponder as? NSView)?.isDescendant(of: browser.view) == true
        }
        // The page puts the focus back in its field when it gets the keyboard, and reports that a few ms later: a key typed
        // before the report runs Dew's single-key shortcut (`k`, Go up a page) instead.
        try await ctx.waitUntil("round \(round): the side page reported its field focused again", timeout: 2) {
          browser.state.isEditableFocused
        }
        E2EInput.pressNow(.character("k")!, in: w)
        let typed = await ctx.poll(timeout: 2) {
          ((try? await ctx.js(browser, "document.getElementById('sidekey').value"))?.string ?? "") == before + "k"
        }
        ctx.expect(typed, "round \(round): the key typed right after opening reaches the side page's field")
        if round == 1 { ctx.capture(w, "side-page-next-turn-open") }
      }

      // Two presses under 0.1 s apart are still a burst: debounced as before, and they leave the panel as it was.
      try await leaveField("the burst")
      await ctx.sleep(0.3)
      E2EInput.pressNow(.rightArrow, modifiers: .command, in: w)
      E2EInput.pressNow(.rightArrow, modifiers: .command, in: w)
      await ctx.sleep(0.6)
      ctx.expect(panel.showing && attached(), "two ⌘→ in a row leave the side page open and attached")
    }
  }
}
