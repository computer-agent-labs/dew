#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found in a bug sweep: a click on the split screen's divider, with no drag, took the width the window had fitted the
/// panel to (`RightPanelState.fitToWindow`) as the width chosen, so widening the window no longer gave the chosen width
/// back. The divider's drag starts at a press (`minimumDistance: 0`); it changes the width only once the pointer has moved
/// past a few points (a click that drifts is still a click).
extension UISuites {
  func addSplitDividerTests(_ s: E2ESuite) {
    s.test("split: a click on the divider keeps the width chosen for a wider window", timeout: 60,
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      guard let screen = w.screen?.visibleFrame, screen.width >= 1500 else { try ctx.skip("needs a display 1500 pt wide") }
      let frame = w.frame
      let (wasWidth, wasShowing) = (panel.savedWidth, panel.showing)
      let ids = try await ctx.workspace(d, "Split divider", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let main = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["main"], "main page"))
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      ctx.onCleanup {
        w.setFrame(frame, display: true)
        if panel.isShowingOrOpening { app.toggleSplitScreen() }
        panel.width = wasWidth
        if !wasShowing { panel.showing = false }
      }
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
      }
      let sideView = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString)?.view, "side page view")
      let height = min(900, screen.height)
      w.setFrame(NSRect(x: screen.minX, y: screen.maxY - height, width: 1500, height: height), display: true)
      panel.width = 600
      ctx.expectEqual(panel.savedWidth, 600, "the chosen width")

      // Narrower: the panel is fitted to the window's share (1000 × 0.45), the chosen width kept.
      w.setFrame(NSRect(x: screen.minX, y: screen.maxY - height, width: 1000, height: height), display: true)
      try await ctx.waitUntil("fitted to the narrower window", timeout: 3) { panel.width < 600 }
      await ctx.sleep(0.3)
      let fitted = panel.width
      let mainCard = try ctx.unwrap(main.view.superview, "main card").convert(main.view.superview!.bounds, to: nil)
      let sideCard = try ctx.unwrap(sideView.superview, "side card").convert(sideView.superview!.bounds, to: nil)
      let handle = NSPoint(x: (mainCard.maxX + sideCard.minX) / 2, y: sideCard.midY)
      await E2EInput.click(at: handle, in: w)
      await ctx.sleep(0.3)
      ctx.expectEqual(panel.width, fitted, "the click leaves the split as it is")
      ctx.expectEqual(panel.savedWidth, 600, "a click isn't a width chosen")
      // A trackpad click can drift a point or two between press and release: still a click.
      let drift = await E2EDragGesture.begin(at: handle, in: w)
      await drift.move(to: NSPoint(x: handle.x - 2, y: handle.y), duration: 0.05)
      await drift.release()
      await ctx.sleep(0.3)
      ctx.expectEqual(panel.width, fitted, "a click that drifts 2 pt leaves the split as it is")
      ctx.expectEqual(panel.savedWidth, 600, "a click that drifts 2 pt isn't a width chosen")

      w.setFrame(NSRect(x: screen.minX, y: screen.maxY - height, width: 1500, height: height), display: true)
      let back = await ctx.poll(timeout: 3) { panel.width == 600 }
      ctx.expect(back, "widening gives the chosen width back", "\(panel.width)")
    }
  }
}
