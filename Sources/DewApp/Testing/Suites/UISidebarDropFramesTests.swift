import AppKit
import DewCore

/// The workspace column's drop targets (tiles, "+", its visible part) follow layout
/// and scroll only during a drag that can use them, and once as it starts (`SidebarUIState.dropFramesLive`), so
/// scrolling the column runs none of their closures, and a page dragged right after a scroll still lights the tile it's
/// over. `DEW_DROP_FRAMES_ALWAYS=1` (or `DEW_RESIZE_WRITE_EVERY_EVENT=1` and the switches below it, the ladder) follows
/// every layout and scroll as before: run both arms. Counters are a provisional diagnostic, never a score.
extension UISuites {
  func addSidebarDropFramesTests(_ s: E2ESuite) {
    s.test("drop frames: scrolling the workspace column 500 pt runs no frame closure, and a page dragged right after lights the tile it's over",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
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
        app.sidebar.dropFramesKeptLive = E2EViewFrames.enabled
        if rowWasOn {
          app.preferences.enableWorkspaceRow = true
          app.workspaceRowSettingChanged()
        }
        app.setLeftPanel(showing: shown, floating: floating)
      }

      // The page to drag, then enough workspaces for the column to scroll 500 pt (the frames are live for the tests'
      // helpers until the measured part).
      let t = try await ctx.workspace(d, "Drop frames", tree: [("page", [])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.3)
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      @MainActor func overflow() -> CGFloat {
        guard let viewport = app.sidebar.dropFrames.workspaceListViewport else { return 0 }
        let bottom = app.sidebar.dropFrames.scrollingWorkspaceIDs.compactMap { app.sidebar.dropFrames.workspaces[$0]?.maxY }.max() ?? 0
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

      // The measured part: the frames as a real launch has them.
      app.sidebar.dropFramesKeptLive = false
      await ctx.sleep(0.2)   // the closures that ran as the frames stopped being followed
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
      final class Steps { var overTile = 0, missed = 0 }
      let steps = Steps()
      let inside = tile.insetBy(dx: 6, dy: 6)
      await g.move(to: NSPoint(x: tile.midX, y: tile.midY), duration: 0.3) { p in
        guard inside.contains(p) else { return }
        steps.overTile += 1
        if app.sidebar.tabDrag?.hoveredTarget != .workspace(target.id) { steps.missed += 1 }
      }
      let (overTile, missed) = (steps.overTile, steps.missed)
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
    }
  }
}

private func zip2<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
  guard let a, let b else { return nil }
  return (a, b)
}
