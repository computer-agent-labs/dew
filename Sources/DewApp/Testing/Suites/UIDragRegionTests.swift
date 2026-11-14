import AppKit
import DewCore

/// The window's drag regions at rest (`MainWindow.scheduleDragRegionFlush`). A workspace switch and a page
/// change rebuild them once, after the turn's frame, not
/// inside it; nothing re-arms them over an idle window; and the keyboard focus lands on the same views as when they are
/// rebuilt at once (`MainWindow.dragRegionsSyncAtRest`, in the same run). A real title-strip drag, zoom and
/// the stoplights go through WindowServer, which posted events never reach: those are a hand check.
extension UISuites {
  func addDragRegionTests(_ s: E2ESuite) {
    let req: Set<E2ERequirement> = [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]

    s.test("drag regions at rest: a switch and a page change rebuild them once after the frame, never in a loop; focus lands as before",
           timeout: 180, requires: req) { ctx in
      let (d, w) = try await ctx.shell()
      let main = try ctx.unwrap(w as? MainWindow, "main window")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let editable = try ctx.fixture("/focus/editable.html")
      let b = try await ctx.workspace(d, "Regions B", tree: [("b", [])], urls: [editable])
      try await ctx.clickRow(d, w, b["b"])
      let brB = try await ctx.readyBrowser(d, w, b["b"])
      let a = try await ctx.workspace(d, "Regions A", tree: [("a", []), ("a2", [])], urls: [editable, editable])
      let wasSync = MainWindow.dragRegionsSyncAtRest
      ctx.onCleanup {
        MainWindow.dragRegionsSyncAtRest = wasSync
        await d.e2eDeleteWorkspace(id: a.ws)
        await d.e2eDeleteWorkspace(id: b.ws)
      }
      try await ctx.clickRow(d, w, a["a2"])
      _ = try await ctx.readyBrowser(d, w, a["a2"])
      try await ctx.clickRow(d, w, a["a"])
      let brA = try await ctx.readyBrowser(d, w, a["a"])
      await ctx.sleep(1)

      /// Over the action and the 0.6 s after (every turn it brings, the page's debounced refresh included): rebuilds done
      /// at once when AppKit asked (before that turn's frame), rebuilds after the frame, and whether any is left stale.
      @MainActor func rebuilds(_ action: () async -> Void) async -> (atOnce: Int, after: Int, staleAfter: Bool) {
        let all0 = MainWindow.dragRegionRebuilds, once0 = MainWindow.dragRegionRebuildsAtOnce
        await action()
        await ctx.sleep(0.6)
        let atOnce = MainWindow.dragRegionRebuildsAtOnce - once0
        return (atOnce, MainWindow.dragRegionRebuilds - all0 - atOnce, main.dragRegionsAreStale)
      }

      for sync in [false, true] {
        MainWindow.dragRegionsSyncAtRest = sync
        let how = sync ? "rebuilt at once (before)" : "rebuilt after the frame"
        var switchesAtOnce = 0, switchesAfter = 0, pagesAtOnce = 0
        for k in 0..<4 {
          let r = await rebuilds { await d.e2eSelectWorkspace(id: k % 2 == 0 ? b.ws : a.ws) }
          ctx.log("\(how), switch #\(k): at once \(r.atOnce), after the frame \(r.after), stale after \(r.staleAfter)")
          switchesAtOnce += r.atOnce
          switchesAfter += r.after
          if !sync {
            ctx.expect(r.after <= 3 && !r.staleAfter, "switch #\(k): rebuilt after its frame, at most once per turn, none left stale",
                       "after \(r.after), stale \(r.staleAfter)")
          }
        }
        for k in 0..<4 {
          let r = await rebuilds { await d.e2eSelectTab(id: k % 2 == 0 ? a["a2"] : a["a"]) }
          ctx.log("\(how), page change #\(k): at once \(r.atOnce), after the frame \(r.after), stale after \(r.staleAfter)")
          pagesAtOnce += r.atOnce
          if !sync { ctx.expect(r.after <= 3 && !r.staleAfter, "page change #\(k): at most once per turn, none left stale") }
        }
        if sync {
          // The check can fail: the old way rebuilds inside the switch's turn.
          ctx.expect(switchesAtOnce > 0, "rebuilt at once, the switches rebuild before their frame (the check below would see it)",
                     "\(switchesAtOnce)")
        } else {
          ctx.expectEqual(switchesAtOnce + pagesAtOnce, 0, "no drag-region rebuild before a switch's or a page change's frame")
          ctx.expect(switchesAfter > 0, "the switches' regions were rebuilt after the frame", "\(switchesAfter)")
        }
      }
      MainWindow.dragRegionsSyncAtRest = false
      // Idle: nothing re-arms a rebuild every turn.
      await ctx.sleep(0.5)
      let idle0 = MainWindow.dragRegionRebuilds
      await ctx.sleep(2)
      ctx.log("idle 2 s: \(MainWindow.dragRegionRebuilds - idle0) rebuilds")
      ctx.expect(MainWindow.dragRegionRebuilds - idle0 <= 2, "an idle window doesn't rebuild its drag regions over and over",
                 "\(MainWindow.dragRegionRebuilds - idle0) in 2 s")
      // A click at rest finds them current.
      try await ctx.clickRow(d, w, a["a"])
      ctx.expect(!main.dragRegionsAreStale, "after a click, the drag regions are current")

      /// Where the keyboard is after each step: a switch away and back, ⌘L, Esc, the command bar and Esc, Tab.
      @MainActor func responder() -> String {
        guard let r = w.firstResponder else { return "nil" }
        if let text = r as? NSTextView, text.isFieldEditor { return "field editor" }
        return String(describing: type(of: r))
      }
      @MainActor func trail() async throws -> [String] {
        var steps: [String] = []
        await E2EInput.click(at: try await ctx.windowPoint(for: "#text", handle: brA), in: w)
        try await ctx.waitUntil("page A's field has the focus", timeout: 4) { brA.state.isEditableFocused }
        await d.e2eSelectWorkspace(id: b.ws)
        await ctx.sleep(0.4)
        steps.append("switch away: \(responder())")
        await d.e2eSelectWorkspace(id: a.ws)
        try await ctx.waitUntil("page A's field has the focus again", timeout: 4) { brA.state.isEditableFocused }
        steps.append("switch back: \(responder())")
        await E2EInput.press("l", modifiers: .command, in: w)
        await ctx.sleep(0.4)
        steps.append("⌘L: \(responder())")
        await E2EInput.press(.escape, in: w)
        await ctx.sleep(0.4)
        steps.append("Esc: \(responder())")
        _ = try await ctx.js(brA, "(document.activeElement && document.activeElement.blur(), true)")
        try await ctx.waitUntil("page input blurred", timeout: 4) { !brA.state.isEditableFocused }
        await E2EInput.press(.space, in: w)
        try await ctx.waitUntil("command bar open", timeout: 3) { c.e2eIsCommandBarOpen }
        await ctx.sleep(0.25)
        steps.append("command bar: \(responder())")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("command bar closed", timeout: 3) { c.e2ePresentedModalID == nil }
        await ctx.sleep(0.3)
        steps.append("command bar Esc: \(responder())")
        await E2EInput.press(.tab, in: w)
        await ctx.sleep(0.3)
        steps.append("Tab: \(responder())")
        return steps
      }
      MainWindow.dragRegionsSyncAtRest = false
      let deferred = try await trail()
      MainWindow.dragRegionsSyncAtRest = true
      let sync = try await trail()
      MainWindow.dragRegionsSyncAtRest = wasSync
      ctx.log("focus, rebuilt after the frame: \(deferred)")
      ctx.log("focus, rebuilt at once (before): \(sync)")
      ctx.expectEqual(deferred, sync, "the keyboard focus lands on the same views as when the regions were rebuilt at once")
      _ = brB
    }
  }
}
