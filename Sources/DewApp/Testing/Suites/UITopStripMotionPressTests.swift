#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore

extension UISuites {
  /// A press on a pill the strip's slide put under the pointer, with another of Dew's windows key: the pointer's moves
  /// go to that window, and the window under the pointer still rebuilds its drag regions before the press.
  func addTopStripMotionPressTests(_ s: E2ESuite) {
    s.test("sidebar at the top, the window stays put: with another Dew window in front, a press on a pill the strip's slide put under the pointer drags the pill",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: (1...4).map { ("p\($0)", []) }, folder: [])
      let (app, w) = (t.app, t.w)
      let main = try ctx.unwrap(w as? MainWindow, "the main window")
      app.actions.removeFolder(t.folder)
      let page = try t.page("p2")
      let frame = w.frame
      ctx.onCleanup { if w.frame != frame { w.setFrame(frame, display: true) } }
      @MainActor func pill() -> NSRect? { E2EViewFrames.frame("strip.pill.\(page.id.uuidString)", in: w) }
      // Where p2's pill stands at the top; then the strip hidden and settled, the pointer low in the window.
      await ctx.sleep(0.5)
      let atTop = try ctx.unwrap(pill(), "p2 at the top")
      let spot = NSPoint(x: atTop.midX, y: atTop.midY)
      app.setLeftPanel(showing: false, floating: false)
      try await ctx.waitUntil("the strip hidden, settled", timeout: 5) { !main.isShellMoving && !main.dragRegionsAreStale }
      await ctx.sleep(0.5)
      await RealMouse.move(to: RealMouse.screen(NSPoint(x: frame.width / 2, y: 120), in: w))

      // Another of Dew's windows in front, key, below the strip.
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let second = windows.openWindow(showing: t.workspace, frame: NSRect(x: w.frame.minX + 40, y: w.frame.minY + 20,
                                                                         width: 700, height: 300))
      let w2 = try ctx.unwrap(second.window, "the second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      try await ctx.waitUntil("the second window is key", timeout: 3) { w2.isKeyWindow }
      await ctx.sleep(0.4)

      // The strip slides back in. Once p2's pill has stood still under the spot, its layouts are done while the shell
      // still moves: the pointer comes onto it, then the press, as a quick hand does.
      let start = CACurrentMediaTime()
      app.setLeftPanel(showing: true, floating: false)
      var last: NSRect?, stableSince = 0.0
      while CACurrentMediaTime() - start < 3 {
        let now = pill()
        if now != last { last = now; stableSince = CACurrentMediaTime() }
        if let now, now.contains(spot), CACurrentMediaTime() - stableSince > 0.05 { break }
        await ctx.sleep(0.005)
      }
      try ctx.require(main.isShellMoving && main.dragRegionsAreStale, "the pointer comes after the slide's last layout, the shell still moving",
                      "moving \(main.isShellMoving) stale \(main.dragRegionsAreStale)")
      let at = RealMouse.screen(spot, in: w)
      RealMouse.post(.mouseMoved, at)
      await ctx.sleep(0.04)
      let origin = w.frame.origin
      RealMouse.press(.leftMouseDown, at)
      await ctx.sleep(0.08)
      for i in 1...6 {
        RealMouse.post(.leftMouseDragged, RealMouse.screen(NSPoint(x: spot.x + CGFloat(i * 8), y: spot.y + CGFloat(i * 6)), in: w))
        await ctx.sleep(0.016)
      }
      let moved = w.frame.origin
      RealMouse.post(.leftMouseUp, RealMouse.screen(NSPoint(x: spot.x + 48, y: spot.y + 36), in: w))
      await ctx.sleep(0.3)
      ctx.log("window \(NSStringFromPoint(origin)) -> \(NSStringFromPoint(moved))")
      ctx.expectEqual(NSStringFromPoint(moved), NSStringFromPoint(origin), "the window stays put")
      if !second.isClosed { w2.close() }
      let settle = CACurrentMediaTime()
      while main.isShellMoving, CACurrentMediaTime() - settle < 3 { await ctx.sleep(0.01) }
    }
  }
}
