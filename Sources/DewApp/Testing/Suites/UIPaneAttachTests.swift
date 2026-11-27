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
      // A plain switch, no animation (`E2EStill.run`: SwiftUI's `withTransaction` with `disablesAnimations` in today's
      // app, the twin's `TwinMotion.withoutAnimations`), so the suite builds in both.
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
  }
}
