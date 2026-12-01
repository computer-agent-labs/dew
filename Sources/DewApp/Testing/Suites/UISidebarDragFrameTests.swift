#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Commits { var times: [CFTimeInterval] = [] }

/// A page drag makes the list's rows at most once a display frame (`DragFrameGate`): a pointer faster than the display
/// crosses several slots a frame, and only the last slot's rows are seen. The
/// drop's rows don't wait for a frame (`TabListController.dragEnded`): they come before the release's first commit, in
/// the order the list showed. Then the rows still take a click, as after `sidebar-abuse`'s presses.
extension UISuites {
  func addDragFrameTests(_ s: E2ESuite) {
    s.test("drag: a page dragged 10 slots down a 50-page list makes the list's rows at most once a display frame, the drop's rows come before the release's first commit in the order shown, and a row clicked after opens its page",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let content = try ctx.unwrap(w.contentView, "content view")

      let tree = try await ctx.workspace(d, "DragFrames", tree: (1...50).map { ("\($0)", []) })
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        tree.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      @MainActor func mainOrder() -> [String] { ctx.order(d, tree.ws).filter { ctx.tab(d, $0)?.area == .main } }
      /// The pages Main's rows show, top to bottom.
      @MainActor func mainRows() -> [String] {
        list.rows.prefix(list.sideStart).compactMap { $0.tab.map(\.id.uuidString) }.filter { ctx.tab(d, $0)?.area == .main }
      }
      // The list at its top, the second page the active one.
      let order = mainOrder()
      try ctx.require(order.count == 50, "50 pages in Main", "\(order.count)")
      try await ctx.clickRow(d, w, order[1])
      await ctx.sleep(0.35)
      // The first page down to the 11th, or the lowest page above it whose row is wholly in view once the drag's rows are
      // in: while a page is dragged "Drop here to lock" and the Side drop area show too, and in an 892 pt window a lower
      // target is out of view (the 13th page's row was with the workspace column; the sidebar people have, with its
      // Locked section and New Page rows over Main's pages, has the 11th's out too).
      let picked = order[0]

      // Picked up, and held while the drag's rows come in and settle.
      try await ctx.env.ensureForeground(w)
      let src = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: picked), "the picked page's row")
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.08)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      // (The frame count starts here, so the move's first frame counts.)
      let timer = E2EPhaseFrameTimer()
      timer.start(on: content)
      ctx.onCleanup { timer.stop(); list.recordTimings = false }
      timer.phase = "hold"
      await g.hover(0.4)

      // Wholly in view: the row under it shows too.
      let target = try ctx.unwrap(order[6...10].last { id in
        guard let i = order.firstIndex(of: id) else { return false }
        return d.e2eSidebarRowFrame(tabID: id) != nil && d.e2eSidebarRowFrame(tabID: order[i + 1]) != nil
      }, "a target page 6 to 10 slots down in view")
      ctx.log("target: \((order.firstIndex(of: target) ?? 0)) slots down")
      // Up to 10 slots down in a few frames, the pointer posting far faster than the display draws.
      let dst = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: target), "the target page's row in view")
      list.recordTimings = true
      list.resetTimings()
      let held = list.dragFrames.heldPasses
      timer.phase = "move"
      // Near the row's foot, below the middle band where a held page pairs with the row (30–70 % of its height,
      // `TabDragSession`): the slot under the target.
      await g.move(to: NSPoint(x: dst.minX + dst.width * 0.25, y: dst.minY + 2), duration: 0.06, hz: 500)
      await E2EInput.settle(0.05)
      timer.phase = "idle"
      let passes = list.rebuildDurations.count
      let frames = timer.samples.filter { $0.phase == "move" }.count
      timer.stop()
      list.recordTimings = false
      ctx.log("move: \(g.events) drag events, \(passes) row passes over \(frames) frames, \(list.dragFrames.heldPasses - held) held for the next frame")
      ctx.metric("dragframes.move.passes", Double(passes), unit: "count")
      ctx.metric("dragframes.move.frames", Double(frames), unit: "count")
      // (One more than the frames counted: the first tick only starts the count.)
      ctx.expect(passes <= frames + 1, "at most one row pass a display frame", "\(passes) passes, \(frames) frames")
      ctx.expect(passes > 0, "the rows followed the page", "\(passes)")

      // Held there, the slot is below the target; released, the page lands there, and the rows show it in that turn.
      await g.hover(0.2)
      let slot = try ctx.unwrap(d.e2eDragProjection(), "projection")
      ctx.expectEqual(slot.anchorTabID, target, "the slot at the target page")
      ctx.expectEqual(slot.above, false, "below it")
      // Each time the main run loop goes to sleep (or leaves a mode) Core Animation commits what changed: a frame. None
      // may come between the release and the drop's row pass, or a frame showed the drag's rows after the release. (Not
      // a clock: the drop's own work takes tens of ms in a Debug build, with or without the frame gate.)
      let commits = Commits()
      let commitPoints = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      // Ahead of Core Animation's own commit observer (order 2000000).
      let observer = try ctx.unwrap(CFRunLoopObserverCreateWithHandler(nil, commitPoints, true, 1_999_000) { _, _ in
        MainActor.assumeIsolated { commits.times.append(CACurrentMediaTime()) }
      }, "a run loop observer")
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      ctx.onCleanup { CFRunLoopObserverInvalidate(observer) }
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      CFRunLoopObserverInvalidate(observer)
      let after = mainOrder()
      let i = try ctx.unwrap(after.firstIndex(of: picked), "the page in Main")
      ctx.expectEqual(after[safe: i - 1], target, "dropped right below the target")
      ctx.expectEqual(mainRows(), after, "the rows show Main's order")
      let delay = try ctx.unwrap(list.dropPassAfterRelease, "the drop's row pass")
      let released = app.dragController.releaseTime
      let before = commits.times.filter { $0 > released && $0 < released + delay }.count
      ctx.log("drop's rows \(String(format: "%.1f", delay * 1000)) ms after the release, \(before) commits between")
      ctx.metric("dragframes.drop.ms", delay * 1000, unit: "ms")
      ctx.expect(before == 0, "no frame of the drag's rows after the release: the drop's rows came before the next commit",
                 "\(before) commits in the \(String(format: "%.1f", delay * 1000)) ms between")
      ctx.expect(!list.hasPendingRebuild, "no row pass left waiting")
      ctx.checkTree(d, "after the drop")

      // The rows still take the pointer: a click on one opens its page.
      let other = after[6]
      try await ctx.clickRow(d, w, other)
      try await ctx.waitUntil("the clicked page is open", timeout: 2) { d.e2eActiveTabID() == other }
    }
  }
}
