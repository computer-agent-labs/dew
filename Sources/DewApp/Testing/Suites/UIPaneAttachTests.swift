#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page shown on a workspace switch is framed before it joins its pane (`BrowserContainerView.show`). The engine
/// syncs a page's surface as it enters the window, there and then: a page that came in at the frame its last pane gave
/// it was resized once more a turn later, and that resize held the window's frames until the page had drawn again.
/// `DEW_PANE_ATTACH_OLD=1` (the old order) fails the frame-write check on purpose. On a plain switch to a layout with
/// another page top, the page takes that top and its size at once: it was started at the old top (the probe's, not laid
/// out yet), taller than its card, and resized a turn later. `DEW_PANE_TOP_SEED_ALWAYS=1` (or `DEW_PANE_ATTACH_OLD=1`,
/// which turns it off too) fails that case on purpose.
extension UISuites {
  func addPaneAttachTests(_ s: E2ESuite) {
    s.test("switch: a page coming back is framed before it joins its pane (no frame write once it is in the window)",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      if w.styleMask.contains(.fullScreen) { try ctx.skip("the window is in full screen: it can't be resized") }
      if BrowserContainerView.attachesBeforeFraming {
        ctx.log("DEW_PANE_ATTACH_OLD=1: the page joins first and is framed after (old order); the write check fails")
      }
      // Two workspaces with the same layout: the page's top doesn't move on the switch (a plain switch).
      let a = try await ctx.workspace(d, "Attach A", tree: [("a", [])])
      let aID = try ctx.unwrap(a.byName["a"], "page a")
      try await ctx.clickRow(d, w, aID)
      let pageA = try await ctx.readyBrowser(d, w, aID)
      let b = try await ctx.workspace(d, "Attach B", tree: [("b", [])])
      let bID = try ctx.unwrap(b.byName["b"], "page b")
      try await ctx.clickRow(d, w, bID)
      _ = try await ctx.readyBrowser(d, w, bID)
      try await ctx.waitUntil("page a left the window", timeout: 3) { pageA.view.window == nil }

      // The window gets smaller while page a is away: it keeps the frame of the pane it left, a stale one to replace.
      let frame = w.frame
      ctx.onCleanup { w.setFrame(frame, display: true) }
      w.setFrame(NSRect(x: frame.minX, y: frame.minY + 80, width: frame.width - 120, height: frame.height - 80), display: true)
      await ctx.sleep(1.0)   // past the settle pass (0.4 s) of page b's pane
      let stale = pageA.view.frame

      ShellPerfCounters.enabled = true
      ShellPerfCounters.reset()
      ctx.onCleanup {
        ShellPerfCounters.enabled = false
        ShellPerfCounters.reset()
      }
      await d.e2eSelectWorkspace(id: a.ws)
      try await ctx.waitUntil("page a displayed again", timeout: 5) { ctx.isDisplayed(d, w, aID) }
      await ctx.sleep(1.0)   // past any settle pass or deferred frame write
      let writes = ShellPerfCounters.pageFrameWrites, inWindow = ShellPerfCounters.pageFrameWritesInWindow
      let attaches = ShellPerfCounters.browserAttaches, resizes = ShellPerfCounters.pageResizes
      ShellPerfCounters.enabled = false
      ctx.log("switch back: \(attaches) attach(es), \(writes) frame write(s), \(inWindow) in the window, \(resizes) resize(s)")

      let container = try ctx.unwrap(pageA.view.superview, "page a's pane")
      let placed = pageA.view.frame
      ctx.log(String(format: "page a: %.0fx%.0f before, %.0fx%.0f in a %.0fx%.0f pane", stale.width, stale.height,
                     placed.width, placed.height, container.bounds.width, container.bounds.height))
      ctx.expect(attaches >= 1, "page a joined its pane on the switch", "\(attaches)")
      ctx.expect(stale.size != placed.size, "the smaller window left page a a stale frame (the case under test)")
      ctx.expect(writes >= 1, "page a was framed on the switch", "\(writes)")
      ctx.expectEqual(inWindow, 0, "no frame write to page a once it is in the window")
      ctx.expect(container.bounds.width - placed.maxX <= 0.5 && container.bounds.height - placed.maxY <= 0.5,
                 "page a covers its pane", String(format: "%.1f / %.1f pt short", container.bounds.width - placed.maxX,
                                                  container.bounds.height - placed.maxY))
    }

    s.test("switch: a page shown at another page top takes it at once (resized at most once, at attach)",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.focus.focusMode { try ctx.skip("focus mode is on: the top bar already floats") }
      if BrowserContainerView.seedsTopAlways {
        ctx.log("DEW_PANE_TOP_SEED_ALWAYS=1 or DEW_PANE_ATTACH_OLD=1: the page starts at the old top (old way); the checks fail")
      }
      let a = try await ctx.workspace(d, "Top A", tree: [("a", [])])
      let aID = try ctx.unwrap(a.byName["a"], "page a")
      try await ctx.clickRow(d, w, aID)
      let pageA = try await ctx.readyBrowser(d, w, aID)
      let b = try await ctx.workspace(d, "Top B", tree: [("b", [])])
      let bID = try ctx.unwrap(b.byName["b"], "page b")
      try await ctx.clickRow(d, w, bID)
      _ = try await ctx.readyBrowser(d, w, bID)
      try await ctx.waitUntil("page a left the window", timeout: 3) { pageA.view.window == nil }
      let wsA = try ctx.unwrap(UUID(uuidString: a.ws), "workspace a's id")

      // The top bar always shown on B; on the way back to A it floats (hidden), so A's page top is the card's margin, not
      // the bar's height: the two workspaces' page tops differ. In one turn, without animation: a plain switch.
      let autoHide = app.layout.autoHideTopBar
      ctx.onCleanup { app.layout.autoHideTopBar = autoHide }
      if autoHide {
        app.layout.autoHideTopBar = false
        await ctx.sleep(1.0)   // the top bar docks, the page settles
      }
      ShellPerfCounters.enabled = true
      ShellPerfCounters.reset()
      ctx.onCleanup {
        ShellPerfCounters.enabled = false
        ShellPerfCounters.reset()
      }
      // A plain switch, no animation (`E2EStill.run`: `AnimationTransaction.withoutAnimations`).
      E2EStill.run {
        app.layout.autoHideTopBar = true
        app.goToWorkspace(wsA)
      }
      try await ctx.waitUntil("page a displayed again", timeout: 5) { ctx.isDisplayed(d, w, aID) }
      await ctx.sleep(1.0)   // past any settle pass (0.4 s) or deferred frame write
      let otherTop = ShellPerfCounters.attachesAtOtherTop, attaches = ShellPerfCounters.browserAttaches
      let writes = ShellPerfCounters.pageFrameWrites, inWindow = ShellPerfCounters.pageFrameWritesInWindow
      let resizes = ShellPerfCounters.pageResizes
      ShellPerfCounters.enabled = false
      ctx.log("switch to another top: \(attaches) attach(es), \(otherTop) at the probe's old top, \(writes) frame write(s), "
              + "\(inWindow) in the window, \(resizes) resize(s)")

      let container = try ctx.unwrap(pageA.view.superview, "page a's pane")
      let placed = pageA.view.frame
      ctx.log(String(format: "page a: %.1f,%.1f %.0fx%.0f in a %.0fx%.0f pane", placed.minX, placed.minY, placed.width,
                     placed.height, container.bounds.width, container.bounds.height))
      ctx.expect(attaches >= 1, "page a joined its pane on the switch", "\(attaches)")
      ctx.expect(otherTop >= 1, "page a was shown while the probe still stood at B's top (the case under test)",
                 "\(otherTop): the probe was laid out first")
      ctx.expect(resizes <= 1, "page a was resized at most once, at attach", "\(resizes)")
      ctx.expectEqual(inWindow, 0, "no frame write to page a once it is in the window (no move, no settle-pass resize)")
      ctx.expect(container.bounds.width - placed.maxX <= 0.5 && container.bounds.height - placed.maxY <= 0.5
                 && placed.maxX - container.bounds.width <= 0.5 && placed.maxY - container.bounds.height <= 0.5,
                 "page a fits its pane exactly (not taller)", String(format: "%.1f / %.1f pt off",
                                                                     container.bounds.width - placed.maxX,
                                                                     container.bounds.height - placed.maxY))
    }

    // A page sent across changes both panes in the same step: sent to the side (the side pane growing in that step, as
    // for a page's sign-in chooser), and sent to the main pane and straight back, the case the 100 ms debounce kept the
    // main pane on the page meanwhile, so its card took the page back from the side card and dropped it when it moved on.
    // The page goes from the main pane to the side pane in one step: never in no pane, never hidden from the engine on
    // the way (a split opening shows it in the side pane at its open step, not before), never back in the main pane, and
    // the main pane shows its next page by the time the side pane has it. Sent to the main pane as the split closes, it's
    // there at once too, and the side card slides out with a live mirror of it that goes with the slide.
    s.test("side: a page sent to the side, or to the main pane and straight back, goes from one pane to the other in one step, never hidden",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let t = try await ctx.workspace(d, "Side across", tree: [("site", []), ("other", [])])
      let siteID = try ctx.unwrap(t.byName["site"], "the site"), otherID = try ctx.unwrap(t.byName["other"], "the other page")
      let siteUUID = try ctx.unwrap(UUID(uuidString: siteID), "the site's id")
      try await ctx.clickRow(d, w, otherID)
      _ = try await ctx.readyBrowser(d, w, otherID)
      try await ctx.clickRow(d, w, siteID)
      let site = try await ctx.readyBrowser(d, w, siteID)
      ctx.onCleanup {
        app.rightPanel.setTemporaryWidth(nil)
        app.refreshDisplayedTabs(immediately: true)
      }
      @MainActor func place() -> String {
        site.view.superview === app.sideBrowserContainer ? "the side pane"
          : site.view.superview === app.mainBrowserContainer ? "the main pane"
          : site.view.superview == nil ? "no pane" : "another view"
      }
      let side = app.sideBrowserContainer as? BrowserContainerView
      /// Sent to the side now, the side pane growing in the same step; then where the site shows, every 5 ms for 0.4 s.
      @MainActor func sendToSide(_ what: String) async {
        env.run(.sendToSideView)
        app.rightPanel.setTemporaryWidth(app.rightPanel.width + 120)
        var seen: [String] = [], hidden = 0, mainBehind = 0
        for _ in 0..<80 {
          let now = place()
          if seen.last != now { seen.append(now) }
          if !app.runtime.visibleTabIDs.contains(siteUUID) { hidden += 1 }
          if now == "the side pane", app.displayedPrimaryTab?.id.uuidString != otherID { mainBehind += 1 }
          await ctx.sleep(0.005)
        }
        _ = ctx.capture(w, "side across \(what)")
        let inSide = await ctx.poll(timeout: 2) { site.view.window === w && site.view.superview === app.sideBrowserContainer }
        ctx.log("\(what): the site shown in \(seen.joined(separator: ", then ")), now in \(place())")
        ctx.expect(inSide && (seen == ["the side pane"] || seen == ["the main pane", "the side pane"]),
                   "\(what): the site goes from the main pane to the side pane, never in no pane or back",
                   "shown in \(seen.joined(separator: ", then ")), now in \(place())")
        ctx.expectEqual(hidden, 0, "\(what): looks with the site hidden from the engine on its way (runtime.visibleTabIDs)")
        ctx.expectEqual(mainBehind, 0, "\(what): looks with the site in the side pane and the main pane not on the next page")
        ctx.expect(side?.showsMirror == false, "\(what): no mirror left in the side card showing the page")
        app.rightPanel.setTemporaryWidth(nil)
      }
      /// Sent to the main pane, closing the split: the site in the main pane from the first look and all through the slide,
      /// the side card sliding out with a live mirror of it, gone with the slide. `afterShrink`: just after the side pane
      /// shrank with a short motion (laid out first), so the side card shows its page again at the motion's end (its
      /// shrink hold), mid-slide.
      @MainActor func sendToMain(_ what: String, afterShrink: Bool = false) async throws {
        if afterShrink {
          let before = app.sideBrowserContainer?.bounds.width ?? 0
          app.rightPanel.setTemporaryWidth(app.rightPanel.width + 120)
          try await ctx.waitUntil("\(what): the side pane grown", timeout: 3) {
            (app.sideBrowserContainer?.bounds.width ?? 0) > before + 100
          }
          withAppAnimation(.easeOut(duration: 0.12)) { app.rightPanel.setTemporaryWidth(nil) }
          await ctx.sleep(0.03)
        }
        env.run(.sendToMainView)
        await ctx.sleep(0.005)
        ctx.expect(app.displayedPrimaryTab?.id.uuidString == siteID && site.view.superview === app.mainBrowserContainer,
                   "\(what): the site in the main pane at once", place())
        var slid = false, mirrored = false, hidden = 0, away = 0
        for look in 0..<400 {
          if app.sideCardSlidingOut {
            slid = true
            if side?.showsMirror == true { mirrored = true }
          } else if slid || look >= 60 {
            break
          }
          if !app.runtime.visibleTabIDs.contains(siteUUID) { hidden += 1 }
          if site.view.superview !== app.mainBrowserContainer { away += 1 }
          await ctx.sleep(0.005)
        }
        try await ctx.waitUntil("\(what): the side card gone", timeout: 3) { !app.sideCardSlidingOut }
        ctx.log("\(what): slid \(slid), mirrored \(mirrored), \(away) looks out of the main pane, the site now in \(place())")
        ctx.expect(!slid || mirrored, "\(what): the side card slides out with a mirror of the site")
        ctx.expectEqual(hidden, 0, "\(what): looks with the site hidden from the engine as the split closes")
        ctx.expectEqual(away, 0, "\(what): looks with the site out of the main pane as the side card slides out")
        ctx.expect(side?.showsMirror == false, "\(what): the mirror gone with the slide")
        ctx.expect(site.view.superview === app.mainBrowserContainer, "\(what): the site still in the main pane", place())
      }
      for round in 1...3 {
        try await ctx.waitUntil("round \(round): the site shown in the main pane", timeout: 5) {
          ctx.tab(d, siteID)?.area == .main && app.displayedPrimaryTab?.id.uuidString == siteID
            && site.view.superview === app.mainBrowserContainer
        }
        await sendToSide("round \(round), sent to the side")
        try await ctx.waitUntil("round \(round): the pane back", timeout: 3) { app.rightPanel.temporaryWidth == nil }
        // To the main pane and, as it gets it, straight back.
        env.run(.sendToMainView)
        try await ctx.waitUntil("round \(round): the site in the main pane again", timeout: 3) {
          app.displayedPrimaryTab?.id.uuidString == siteID
        }
        await sendToSide("round \(round), to the main pane and back")
        try await ctx.waitUntil("round \(round): the pane back again", timeout: 3) { app.rightPanel.temporaryWidth == nil }
        try await sendToMain(round == 1 ? "round 1, sent to the main pane" : "round \(round), sent to the main pane after a shrink",
                             afterShrink: round > 1)
      }
    }
  }
}
