#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Steps {
  var overTile = 0, missed = 0, missedAtOnce = 0, neverTracked = 0
  var tracked: [(point: CGPoint, target: SidebarDropTarget?)] = []
}

/// The workspace column's drop targets (tiles, "+", its visible part) follow layout
/// and scroll only during a drag that can use them, and once as it starts (`SidebarUIState.dropFramesLive`), so
/// scrolling the column runs none of their closures, and a page dragged right after a scroll still lights the tile it's
/// over. `DEW_DROP_FRAMES_ALWAYS=1` (or `DEW_ROOT_ANIMATIONS_WHOLE=1` and the switches below it, the ladder) follows
/// every layout and scroll as before: run both arms. Counters are a provisional diagnostic, never a score.
extension UISuites {
  func addSidebarDropFramesTests(_ s: E2ESuite) {
    s.test("drop frames: scrolling the workspace column 500 pt runs no frame closure, and a page dragged right after lights the tile it's over",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if !E2EViewFrames.enabled { try ctx.skip("--e2e-frames=off: the tiles have no frames to find") }
      let layout = app.layout
      if layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let always = AppState.dropFramesAlways
      ctx.log(always ? "DEW_DROP_FRAMES_ALWAYS=1 (or a later switch of the ladder): the frames follow every layout and scroll"
                     : "the frames follow layout and scroll during a drag only")
      // The workspace column (the old sidebar), docked and shown.
      let (floating, shown, rowWasOn) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, app.preferences.enableWorkspaceRow)
      app.setLeftPanel(showing: true, floating: false)
      if rowWasOn {
        app.preferences.enableWorkspaceRow = false
        app.workspaceRowSettingChanged()
      }
      ctx.onCleanup {
        if rowWasOn {
          app.preferences.enableWorkspaceRow = true
          app.workspaceRowSettingChanged()
        }
        app.setLeftPanel(showing: shown, floating: floating)
      }

      // The page to drag, then enough workspaces for the column to scroll 500 pt.
      let t = try await ctx.workspace(d, "Drop frames", tree: [("page", [])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.3)
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      @MainActor func overflow() -> CGFloat {
        let frames = app.e2eDropFrames(in: w)
        guard let viewport = frames.workspaceListViewport else { return 0 }
        let bottom = frames.scrollingWorkspaceIDs.compactMap { frames.workspaces[$0]?.maxY }.max() ?? 0
        return bottom - viewport.maxY
      }
      var made = 0
      while overflow() < 560, made < 40 {
        let id = await d.e2eCreateWorkspace(title: "E2E drop frames \(made)")
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: id) }
        made += 1
        await ctx.sleep(0.05)
      }
      await ctx.sleep(0.3)
      ctx.log("made \(made) workspaces; the column's tiles run \(Int(overflow())) pt past its visible part")
      let viewport = try ctx.unwrap(adapter.e2eWorkspaceListViewport(), "the workspace column")
      let at = NSPoint(x: viewport.midX, y: viewport.midY)
      // From the column's top.
      E2EInput.scroll(dy: 3000, at: at, in: w)
      await ctx.sleep(0.4)

      // The measured part (every E2E run has the frames as a real launch has them).
      let regular = app.drawnWorkspaces.filter { !$0.isSpecial }
      @MainActor func tileFrame(_ ws: Workspace) -> NSRect? { E2EViewFrames.visibleFrame("sidebar.workspaceTile.\(ws.id.uuidString)", in: w) }
      let probe = try ctx.unwrap(regular.first, "a tile in the column")
      let probeBefore = E2EViewFrames.frame("sidebar.workspaceTile.\(probe.id.uuidString)", in: w)
      let runs0 = SidebarDropFrameClosures.runs
      await E2EInput.smoothScroll(dy: -500, at: at, in: w, duration: 1.0)
      await ctx.sleep(0.15)
      let scrollRuns = SidebarDropFrameClosures.runs - runs0
      let probeAfter = E2EViewFrames.frame("sidebar.workspaceTile.\(probe.id.uuidString)", in: w)
      let scrolled = zip2(probeBefore, probeAfter).map { $1.minY - $0.minY } ?? 0
      ctx.metric("drop_frames.scroll_500.closure_runs", Double(scrollRuns), unit: "count")
      ctx.log("scrolled \(Int(scrolled)) pt: \(scrollRuns) drop-frame closure runs (\(always ? "always" : "drag only"))")
      try ctx.require(scrolled > 200, "the column scrolled", "\(scrolled) pt")
      if always {
        ctx.expect(scrollRuns >= 1, "with the frames always followed, the scroll runs their closures", "\(scrollRuns) runs")
      } else {
        ctx.expect(scrollRuns == 0, "scrolling the column runs no drop-frame closure", "\(scrollRuns) runs")
      }

      // Right after the scroll: a page dragged onto a tile in sight lights that tile, from the first event over it.
      let page = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(app.findTab), "the page")
      let candidates = regular.filter { $0.id.uuidString != t.ws && (tileFrame($0)?.height ?? 0) >= Metrics.workspaceTileSize - 1 }
      let target = try ctx.unwrap(candidates[safeIndex: candidates.count / 2], "a whole tile in sight")
      let tile = try ctx.unwrap(tileFrame(target), "the target tile")
      let src = try ctx.unwrap(await ctx.rowFrame(d, t["page"]), "the page's row")
      let runsBeforeDrag = SidebarDropFrameClosures.runs
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.06)
      try await ctx.waitUntil("the drag started", timeout: 3) { app.sidebar.tabDrag != nil }
      // Each event is posted (`WindowInput.dispatch`) and handled on a later run-loop pass: read at once, the target is
      // the one the event before it found (two or more back when the main thread was busy for a frame), which can be off
      // the tile. So each step waits for the drag controller to have tracked its own event and reads what that event found
      // then (`onDragEventTracked`), before anything tracks again. The at-once read is kept as a log line only.
      let steps = Steps()
      let inside = tile.insetBy(dx: 6, dy: 6)
      let dragController: DragController = app.dragController
      let contentHeight = w.contentView?.bounds.height ?? 0
      dragController.onDragEventTracked = { point in steps.tracked.append((point, app.sidebar.tabDrag?.hoveredTarget)) }
      ctx.onCleanup { dragController.onDragEventTracked = nil }
      /// What the event posted at `p` (window) found, once it's tracked.
      @MainActor func found(_ p: NSPoint) -> SidebarDropTarget?? {
        steps.tracked.last { abs($0.point.x - p.x) < 0.01 && abs($0.point.y - (contentHeight - p.y)) < 0.01 }.map(\.target)
      }
      await g.move(to: NSPoint(x: tile.midX, y: tile.midY), duration: 0.3) { p in
        let atOnce = app.sidebar.tabDrag?.hoveredTarget
        let deadline = E2EInput.now + 0.5
        while found(p) == nil, E2EInput.now < deadline { await E2EInput.settle(0.002) }
        guard inside.contains(p) else { return }
        steps.overTile += 1
        if atOnce != .workspace(target.id) { steps.missedAtOnce += 1 }
        guard let result = found(p) else {
          steps.neverTracked += 1
          return
        }
        guard result != .workspace(target.id) else { return }
        steps.missed += 1
        let frames = app.sidebar.dropFrames
        let at = "missed at (\(Int(p.x)), \(Int(contentHeight - p.y))) top-left: found \(result.map { "\($0)" } ?? "nil")"
        let drop = "the tile's drop frame \(frames.workspaces[target.id].map { "\($0)" } ?? "nil")"
        let visible = "visible \(frames.visibleWorkspaceFrame(target.id).map { "\($0)" } ?? "nil")"
        let probe = "probe \(tileFrame(target).map { "\($0)" } ?? "nil") (window)"
        let viewport = "viewport \(frames.workspaceListViewport.map { "\($0)" } ?? "nil")"
        ctx.log("\(at); \(drop), \(visible), \(probe), \(viewport) (frames as of the read)")
      }
      dragController.onDragEventTracked = nil
      let (overTile, missed) = (steps.overTile, steps.missed)
      ctx.log("read at once (before the app handled the event): \(steps.missedAtOnce) of \(overTile) missed; "
              + "as each event was tracked: \(missed) missed (\(steps.neverTracked) never tracked within 0.5 s)")
      ctx.expect(steps.neverTracked == 0, "each event over the tile is tracked before it's read", "\(steps.neverTracked) of \(overTile)")
      await g.hover(0.1)
      let lit = target.liveState.isTabDropTarget
      let hovered = app.sidebar.tabDrag?.hoveredTarget == .workspace(target.id)
      let dragRuns = SidebarDropFrameClosures.runs - runsBeforeDrag
      ctx.metric("drop_frames.drag.closure_runs", Double(dragRuns), unit: "count")
      ctx.log("drag: \(overTile) events over the tile, \(missed) missed it; \(dragRuns) closure runs during the drag")
      ctx.expect(overTile >= 1, "the drag's events reached the tile")
      ctx.expect(missed == 0, "every event over the tile finds it, from the first", "\(missed) of \(overTile)")
      ctx.expect(hovered, "the tile is the drag's target")
      ctx.expect(lit, "the tile lights up")
      if !always { ctx.expect(dragRuns >= 1, "the frames are written as the drag starts", "\(dragRuns) runs") }

      // Back to its row and let go: nothing moves.
      await g.move(to: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), duration: 0.3)
      await g.hover(0.15)
      await g.release()
      try await ctx.waitUntil("the drag ended", timeout: 3) { app.sidebar.tabDrag == nil }
      ctx.expect(page.workspace?.id.uuidString == t.ws, "the page stayed in its workspace")
      ctx.expect(!target.liveState.isTabDropTarget, "the tile is no longer lit")

      // A tile picked up right after another scroll: its first event finds the tile it's on, not the one the old frames
      // put under the pointer (`SidebarDropFrames.realignScrolling`), so nothing is reordered yet.
      await E2EInput.smoothScroll(dy: 300, at: at, in: w, duration: 0.6)
      await ctx.sleep(0.15)
      let pickable = regular.filter { (tileFrame($0)?.height ?? 0) >= Metrics.workspaceTileSize - 1 }
      let picked = try ctx.unwrap(pickable[safeIndex: pickable.count / 2], "a whole tile in sight to pick up")
      let pickedFrame = try ctx.unwrap(tileFrame(picked), "the tile to pick up")
      let order = app.library.workspaces.map(\.id)
      let shownBefore = app.currentWorkspace?.id
      let tg = await E2EDragGesture.begin(at: NSPoint(x: pickedFrame.midX, y: pickedFrame.midY), in: w)
      // One event 12 pt down, past the tile's 10 pt drag distance and still on it.
      await tg.move(to: NSPoint(x: pickedFrame.midX, y: pickedFrame.midY - 12), duration: 0.001)
      try await ctx.waitUntil("the tile drag started", timeout: 3) { app.sidebar.workspaceDrag != nil }
      // The drag starts at the tile's own place (`WorkspaceDragSession.init`): the order the column draws is the same.
      let firstOrder = app.sidebar.workspaceDrag?.projected(regular).map(\.id)
      ctx.expectEqual(firstOrder, regular.map(\.id), "the first event is over the picked tile itself: nothing reordered")
      await tg.move(to: NSPoint(x: pickedFrame.midX, y: pickedFrame.midY), duration: 0.05)
      await tg.release()
      try await ctx.waitUntil("the tile drag ended", timeout: 3) { app.sidebar.workspaceDrag == nil }
      ctx.expectEqual(app.library.workspaces.map(\.id), order, "the workspaces' order is unchanged")
      // Let go on its own tile, the drag is the press: no click there, so no switch to the picked workspace (the app's
      // release went to it).
      await ctx.sleep(0.2)
      ctx.expectEqual(app.currentWorkspace?.id, shownBefore, "the open workspace is unchanged after the tile is put back")
    }
  }
}

private func zip2<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
  guard let a, let b else { return nil }
  return (a, b)
}
