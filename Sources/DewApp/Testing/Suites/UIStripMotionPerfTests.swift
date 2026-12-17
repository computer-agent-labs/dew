#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore

/// The cost of the shell's motion with the pointer on the top strip, where a motion's held drag regions are rebuilt
/// under the pointer (`MainWindow.flushDragRegionsUnderPointer`): the split screen opens and closes 20 times with a
/// page in Side, each sliding the shell, the real pointer resting on a pill, or moving along the strip (`moving`). It
/// records the frame intervals inside each motion, their debt past the screen's interval, hitches (a gap past 1.5 × the
/// interval), the worst frame and the drag regions' rebuilds per motion. A reading, not a check: it runs only when
/// named (`uiperf-strip-motion`), in an exclusive run. (A page moved to Side alone slides nothing: the split screen
/// opening does.)
final class UIStripMotionPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiperf-strip-motion", explicitOnly: true) { s in
      s.summary = "The shell sliding with the pointer on the top strip: frame debt, hitches and drag-region rebuilds (comparisons)."
      UISuites().addStripMotionPerfTests(s)
    }]
  }
}

extension UISuites {
  func addStripMotionPerfTests(_ s: E2ESuite) {
    for moving in [false, true] {
      s.test("strip motion perf: the split screen opened and closed 20 times, the pointer \(moving ? "moving along" : "resting on") a top strip pill", timeout: 240,
             requires: [.shellDriver, .fixtures, .foreground]) { ctx in
        let name = moving ? "stripmotion.moving" : "stripmotion"
        let t = try await self.topStrip(ctx, tree: (1...40).map { ("p\($0)", []) }, folder: [])
        let (app, w) = (t.app, t.w)
        let main = try ctx.unwrap(w as? MainWindow, "the main window")
        app.actions.removeFolder(t.folder)
        app.actions.toggleTabInSideView(try t.page("p6"))
        if app.rightPanel.isShowingOrOpening { app.effects.setSplitScreen(open: false) }
        try await ctx.waitUntil("the split screen closed", timeout: 5) { !app.rightPanel.isShowingOrOpening && !main.isShellMoving }
        await ctx.sleep(0.5)
        let rest = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(try t.page("p2").id.uuidString)", in: w), "a pill to rest on")
        await E2EInput.hover(to: NSPoint(x: rest.midX, y: rest.midY), in: w)
        await ctx.sleep(0.5)
        let pointer = w.mouseLocationOutsideOfEventStream
        ctx.log("pointer \(NSStringFromPoint(pointer)) in a window \(Int(w.frame.height)) high, its layout top \(Int(w.contentLayoutRect.maxY))")
        try ctx.require(rest.insetBy(dx: -2, dy: -2).contains(pointer), "the real pointer rests on the pill")

        let timer = E2EFrameTimer()
        timer.start(on: try ctx.unwrap(w.contentView, "window content"), capacity: 8192)
        var frames: [Double] = []
        var worst: [Double] = []
        var rebuilds: [Double] = []
        var settled = true
        var motions = 0
        for _ in 0..<40 {
          let before = MainWindow.dragRegionRebuilds
          let from = CACurrentMediaTime()
          app.effects.setSplitScreen(open: !app.rightPanel.isShowingOrOpening)
          // Moving: the real pointer goes along the strip and back, 4 pt every 8 ms, until the shell settles.
          let sweep = moving ? Task { @MainActor in
            var step = 0
            while !Task.isCancelled {
              let x = rest.midX + CGFloat(abs((step % 60) - 30)) * 4
              RealMouse.post(.mouseMoved, RealMouse.screen(NSPoint(x: x, y: rest.midY), in: w))
              step += 1
              try? await Task.sleep(nanoseconds: 8_000_000)
            }
          } : nil
          var moved = false
          while CACurrentMediaTime() - from < 1, !moved {
            moved = main.isShellMoving
            await ctx.sleep(0.01)
          }
          if moved { motions += 1 }
          try await ctx.waitUntil("the shell settles", timeout: 5) { !main.isShellMoving }
          sweep?.cancel()
          let to = max(CACurrentMediaTime(), from + 0.8)
          while CACurrentMediaTime() < to { await ctx.sleep(0.02) }
          let motion = timer.intervals(from: from, to: to)
          frames += motion
          worst.append(motion.max() ?? 0)
          rebuilds.append(Double(MainWindow.dragRegionRebuilds - before))
          settled = settled && !main.dragRegionsAreStale
          await ctx.sleep(0.3)
        }
        _ = timer.stop()
        let refresh = timer.refreshMs
        ctx.metric("\(name).frame_ms", samples: frames, keepSamples: false)
        ctx.metric("\(name).debt_ms_per_motion", timer.debt(frames) / 40)
        ctx.metric("\(name).hitches_per_motion", Double(frames.filter { $0 > refresh * 1.5 }.count) / 40, unit: "count")
        ctx.metric("\(name).worst_frame_ms", samples: worst)
        ctx.metric("\(name).rebuilds_per_motion", samples: rebuilds, unit: "count")
        ctx.metric("\(name).motions", Double(motions), unit: "count")
        ctx.log("\(motions) of 40 toggles slid the shell (animations \(AnimationPolicy.app.enabled ? "on" : "off")); \(frames.count) frames in 40 motions, refresh \(refresh) ms, rebuilds \(rebuilds.map { Int($0) })")
        ctx.expect(motions == 40, "every toggle slid the shell", "\(motions) of 40")
        ctx.expect(settled, "the drag regions are rebuilt once each motion settles")
      }
    }
  }
}
