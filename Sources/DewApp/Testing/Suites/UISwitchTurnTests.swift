#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A workspace switch's turn keeps what is drawn. It shows and activates the new
/// page, tells the extensions, colours the window and takes the keyboard off the page left behind; hiding that page
/// (`setVisible(false)` on every hidden page) runs after the window's commit, in the same run-loop pass
/// (`AppState.syncEngineVisibility`, `finishSwitchAfterCommit`). `DEW_SWITCH_SYNC_SAME_TURN=1` (or `DEW_SIDE_PAGE_DEBOUNCE=1`, the ladder) hides in the turn
/// as before; the in-turn cost marks are logged in both arms so they can be compared.
extension UISuites {
  func addSwitchTurnTests(_ s: E2ESuite) {
    s.test("switch: after ⌘↓ the new page shows, a key typed reaches it (never the old one), the extensions hear of it once, and the old page hides by the end of the pass",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let shortcuts = try ctx.unwrap(app.commandSystem?.env.shortcuts, "shortcuts")
      let next = try ctx.unwrap(shortcuts.displayShortcut(for: .nextWorkspace), "next-workspace shortcut")
      let previous = try ctx.unwrap(shortcuts.displayShortcut(for: .previousWorkspace), "previous-workspace shortcut")
      let a = try await ctx.workspace(d, "Switch turn A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let b = try await ctx.workspace(d, "Switch turn B", tree: [("b", [])], urls: [try ctx.fixture("/nav/c.html")])
      let (aID, bID) = (a["a"], b["b"])
      let (aTab, bTab) = (try ctx.unwrap(UUID(uuidString: aID), "a id"), try ctx.unwrap(UUID(uuidString: bID), "b id"))
      // Both pages have their browsers and a field that keeps the page's focus (and takes it back when it's focused), and
      // log every key the page gets, in the field or not.
      let field = """
        (() => { const i = document.getElementById('switchkey') || document.createElement('input'); i.id = 'switchkey';
          document.body.prepend(i); i.value = ''; i.focus(); window.addEventListener('focus', () => i.focus());
          if (window.__switchKeys === undefined) {
            window.__switchKeys = []; document.addEventListener('keydown', e => window.__switchKeys.push(e.key), true)
          }
          return true })()
        """
      // `ctx.workspace` makes its pages without picking one: selecting B gives it its active page (its first).
      await d.e2eSelectWorkspace(id: b.ws)
      let bBrowser = try await ctx.readyBrowser(d, w, bID)
      _ = try await ctx.js(bBrowser, field)
      await d.e2eSelectWorkspace(id: a.ws)
      let aBrowser = try await ctx.readyBrowser(d, w, aID)
      _ = try await ctx.js(aBrowser, field)

      let sameTurn = AppState.switchSyncSameTurn
      if sameTurn { ctx.log("DEW_SWITCH_SYNC_SAME_TURN=1 (or DEW_SIDE_PAGE_DEBOUNCE=1): hides in the turn as before; the after-commit checks are skipped") }
      @MainActor func stat(_ name: String) -> SwitchCost.Stat { SwitchCost.stats[name] ?? SwitchCost.Stat() }
      @MainActor func value(_ browser: any BrowserHandle) async -> String {
        (try? await ctx.js(browser, "document.getElementById('switchkey').value"))?.string ?? ""
      }
      /// Every key the page got so far, but the modifiers pressed alone: ⌘'s own key-down of ⌘↓ reaches the page before
      /// the switch starts, as it does for a person; a character or an arrow must not.
      @MainActor func keys(_ browser: any BrowserHandle) async -> String {
        let js = "JSON.stringify(window.__switchKeys.filter(k => !['Meta', 'Shift', 'Alt', 'Control'].includes(k)))"
        return (try? await ctx.js(browser, js))?.string ?? ""
      }
      /// A field being typed in takes ⌘↓ and ⌘↑ (to its end and start): Esc leaves it first, as a person would, so the
      /// switch reaches Dew (Dew moves the page's focus off the field; the page keeps the keyboard).
      @MainActor func leaveField(_ label: String) async throws {
        guard let tab = app.focusedTab, tab.liveState.isEditableFocused else { return }
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("\(label): Esc left the field", timeout: 4) { !tab.liveState.isEditableFocused }
      }
      var inTurnMs: [Double] = [], afterCommitMs: [Double] = []

      for round in 1...3 {
        try await ctx.env.ensureForeground(w)
        if d.e2eCurrentWorkspaceID() != a.ws {
          try await leaveField("round \(round): B")
          await ctx.sleep(0.2)
          LagInput.pressNow(previous, in: w)
          try await ctx.waitUntil("round \(round): back on A", timeout: 3) { d.e2eCurrentWorkspaceID() == a.ws }
        }
        try await ctx.waitUntil("round \(round): A's field has the focus", timeout: 5) {
          app.focusedTab?.id == aTab && app.focusedTab?.liveState.isEditableFocused == true
        }
        try await leaveField("round \(round): A")
        await ctx.sleep(0.4)   // past the 0.1 s bursts and the focus pass
        let (aBefore, bBefore) = (await keys(aBrowser), await value(bBrowser))
        let (notices, finishes) = (stat("extensions.workspaceDidChange").count, stat("switch.hideAfterCommit").count)
        let (syncMs, afterMs) = (stat("engine.syncVisibility").ms, stat("engine.syncVisibility.afterCommit").ms)
        // What the engine has on screen at the end of the switch's pass (after the commit and its after-commit observers).
        let endOfPass = EndOfPassSample()
        let probe = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_001) { _, _ in
          MainActor.assumeIsolated {
            if endOfPass.visible == nil, app.currentWorkspace?.id.uuidString == b.ws { endOfPass.visible = app.runtime.visibleTabIDs }
          }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), probe, .commonModes)
        defer { CFRunLoopObserverInvalidate(probe) }
        // ⌘↓ and a key at once, back to back: the key is handled after the switch, and never by the page left behind.
        // (g and u are no single-key shortcut.)
        LagInput.pressNow(next, in: w)
        E2EInput.pressNow(.character("g")!, in: w)
        try await ctx.waitUntil("round \(round): ⌘↓ goes to B (A's next workspace)", timeout: 3) { d.e2eCurrentWorkspaceID() == b.ws }
        try await ctx.waitUntil("round \(round): the switch's pass ended", timeout: 2) { endOfPass.visible != nil }
        let shown = endOfPass.visible ?? []
        ctx.expect(shown.contains(bTab), "round \(round): B's page is on screen by the end of the switch's pass")
        ctx.expect(app.displayedPrimaryTab?.id == bTab && d.e2eBrowser(tabID: bID)?.view.window === w,
                   "round \(round): B's page is the main pane's, in the window")
        ctx.expect(!shown.contains(aTab), "round \(round): A's page is hidden by the end of the switch's pass (one frame)")
        if !sameTurn {
          ctx.expectEqual(stat("switch.hideAfterCommit").count - finishes, 1, "round \(round): one hide after the commit for the switch")
        }

        // The extensions hear of the switch once (the root's own refresh of the same switch doesn't tell them again).
        await ctx.sleep(0.3)
        ctx.expectEqual(stat("extensions.workspaceDidChange").count - notices, 1, "round \(round): one workspace-change notice")
        ctx.expectEqual(await keys(aBrowser), aBefore, "round \(round): the key typed with ⌘↓ didn't reach the page left behind")
        let hidden = await ctx.poll(timeout: 1) {
          ((try? await ctx.js(aBrowser, "document.visibilityState"))?.string ?? "") == "hidden"
        }
        ctx.expect(hidden, "round \(round): A's page says it is hidden")

        // The first key typed once B's field has the focus reaches it.
        try await ctx.waitUntil("round \(round): B's field has the focus", timeout: 5) {
          app.focusedTab?.id == bTab && app.focusedTab?.liveState.isEditableFocused == true
        }
        let bNow = await value(bBrowser)
        ctx.log("round \(round): the key typed with ⌘↓ went \(bNow == bBefore + "g" ? "to B's field" : "elsewhere (before the focus pass)")")
        E2EInput.pressNow(.character("u")!, in: w)
        let typed = await ctx.poll(timeout: 2) { await value(bBrowser) == bNow + "u" }
        ctx.expect(typed, "round \(round): the first key typed after the switch reaches B's field")
        ctx.expectEqual(await keys(aBrowser), aBefore, "round \(round): and not A's page")

        inTurnMs.append(stat("engine.syncVisibility").ms - syncMs)
        afterCommitMs.append(stat("engine.syncVisibility.afterCommit").ms - afterMs)
        if round == 1 { ctx.capture(w, "switch-turn-draws-first") }
      }
      // In-turn engine sync of a switch (both of its syncs: the switch's and the root's), and the part moved after the
      // commit: compare the two arms of DEW_SWITCH_SYNC_SAME_TURN (provisional diagnostic, never a score).
      ctx.metric("switch_turn.engine_sync_in_turn_ms", samples: inTurnMs)
      ctx.metric("switch_turn.engine_sync_after_commit_ms", samples: afterCommitMs)
      ctx.log("switch turn (\(sameTurn ? "same turn" : "after commit")): in turn \(inTurnMs.map { String(format: "%.2f", $0) }) ms, after the commit \(afterCommitMs.map { String(format: "%.2f", $0) }) ms")
    }
  }
}

/// The probe's sample (set from a run-loop observer on the main thread).
@MainActor private final class EndOfPassSample {
  var visible: Set<UUID>?
}
