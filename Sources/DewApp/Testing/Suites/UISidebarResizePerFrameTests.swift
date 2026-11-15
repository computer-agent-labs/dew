import AppKit
import DewCore

/// Dragging the sidebar's divider writes its live width at most once per display
/// frame, the pointer's latest (`SidebarLiveResizeWriter`), so the root lays out at most once a frame, and the sidebar's
/// edge still follows the pointer on every frame drawn, rubber band and release included. `DEW_RESIZE_WRITE_EVERY_EVENT=1`
/// (or `DEW_ROOT_ANIMATIONS_WHOLE=1` and the switches below it, the ladder) writes on every event as before: run both
/// arms. Counters are a provisional diagnostic, never a score.
extension UISuites {
  func addSidebarResizePerFrameTests(_ s: E2ESuite) {
    s.test("sidebar resize: 40 drag steps lay out the root at most once a frame, the edge follows every frame, and the release width holds",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if !E2EViewFrames.enabled { try ctx.skip("--e2e-frames=off: the sidebar has no frame to follow") }
      let layout = app.layout
      if layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let everyEvent = AppState.resizeWritesEveryEvent
      ctx.log(everyEvent ? "DEW_RESIZE_WRITE_EVERY_EVENT=1 (or a later switch of the ladder): every drag event is written"
                         : "at most one write a display frame")
      let (floating, shown, startWidth) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, layout.savedLeftPanelWidth)
      app.setLeftPanel(showing: true, floating: false)
      ctx.onCleanup {
        app.sidebar.liveResizeWidth = nil
        app.layout.leftPanelWidth = startWidth
        app.setLeftPanel(showing: shown, floating: floating)
      }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.4)
      let sidebar0 = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the docked sidebar")
      let content = try ctx.unwrap(w.contentView, "content view")
      let start = layout.savedLeftPanelWidth

      // Out past the 350 pt limit (rubber band), then back in to the width it's left at: 20 steps each way, posted at
      // 240 Hz so a frame gets more than one event on a 60 or 120 Hz display.
      let over = LayoutState.maxLeftPanelWidth + 60
      let target = max(Metrics.sidebarMinWidth + 20, min(start - 30, LayoutState.maxLeftPanelWidth - 40))
      let hz = 240.0, steps = 20

      // Every posted width with the time it was posted, and every frame's live width and sidebar edge.
      final class Samples {
        var posted: [(t: CFTimeInterval, width: CGFloat)] = []
        var frames: [(t: CFTimeInterval, live: CGFloat?, edge: CGFloat?)] = []
      }
      let samples = Samples()
      let timer = E2EFrameTimer()
      timer.onTick = { now in
        let edge = E2EViewFrames.frame("sidebar", in: w).map { $0.maxX - sidebar0.maxX + start }
        samples.frames.append((now, app.sidebar.liveResizeWidth, edge))
      }
      let (events0, writes0, layouts0, layoutMs0) =
        (SidebarLiveResizeWriter.events, SidebarLiveResizeWriter.writes, SidebarCellCounters.rootLayouts, SidebarCellCounters.rootLayoutMs)
      let y = sidebar0.midY
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: sidebar0.maxX, y: y), in: w, hold: 0.1)
      timer.start(on: content)
      let t0 = CACurrentMediaTime()
      @MainActor func posted(_ p: NSPoint) {
        samples.posted.append((CACurrentMediaTime(), LayoutState.rubberBandedWidth(start + p.x - sidebar0.maxX)))
      }
      await gesture.move(to: NSPoint(x: sidebar0.maxX + (over - start), y: y), duration: Double(steps) / hz, hz: hz) { posted($0) }
      await ctx.sleep(0.05)   // a frame or more: the last width of the way out is drawn
      let rubber = app.sidebar.liveResizeWidth
      await gesture.move(to: NSPoint(x: sidebar0.maxX + (target - start), y: y), duration: Double(steps) / hz, hz: hz) { posted($0) }
      await ctx.sleep(0.05)
      let beforeRelease = app.sidebar.liveResizeWidth
      let t1 = CACurrentMediaTime()
      await gesture.release(hold: 0)
      await ctx.sleep(0.8)   // the release spring settles
      timer.stop()

      let events = SidebarLiveResizeWriter.events - events0
      let writes = SidebarLiveResizeWriter.writes - writes0
      let rootLayouts = SidebarCellCounters.rootLayouts - layouts0
      let frames = samples.frames.filter { $0.t >= t0 && $0.t <= t1 }
      ctx.metric("sidebar_resize.drag_events", Double(events), unit: "count")
      ctx.metric("sidebar_resize.live_writes", Double(writes), unit: "count")
      ctx.metric("sidebar_resize.frames", Double(frames.count), unit: "count")
      ctx.metric("sidebar_resize.root_layouts", Double(rootLayouts), unit: "count")
      ctx.metric("sidebar_resize.root_layout_ms", SidebarCellCounters.rootLayoutMs - layoutMs0)
      ctx.log("resize (\(everyEvent ? "every event" : "per frame")): \(events) drag events, \(writes) writes, \(frames.count) frames, "
              + "\(rootLayouts) root layouts (release spring included)")

      ctx.expect(events >= 2 * steps, "the drag's events reached the divider", "\(events) events")
      if !everyEvent {
        // The drag's frames, plus the first write before the first frame and the release spring's frames after t1.
        let springFrames = samples.frames.filter { $0.t > t1 }.count
        ctx.expect(writes <= frames.count + 1, "at most one live width written a frame", "\(writes) writes, \(frames.count) frames")
        ctx.expect(rootLayouts <= frames.count + springFrames + 2, "the root lays out at most once a frame",
                   "\(rootLayouts) root layouts, \(frames.count) drag frames + \(springFrames) after the release")
      }

      // Rubber band: past 350 the width is the limit plus the overshoot's square root, as before.
      let rubberWant = LayoutState.rubberBandedWidth(over)
      ctx.expect(rubber.map { abs($0 - rubberWant) < 0.5 } == true, "the rubber band holds past the limit",
                 "live \(String(describing: rubber)), want \(rubberWant)")
      ctx.expect(beforeRelease.map { abs($0 - target) < 0.5 } == true, "the live width is the pointer's before the release",
                 "live \(String(describing: beforeRelease)), want \(target)")

      // Every frame drawn shows a width the pointer was at during the last two frames (one frame's events wait for the
      // next, and this sampler may run before the writer in the same frame), and the sidebar's edge is at a width
      // written in the last three.
      var stale = 0, edgeBehind = 0
      for (i, frame) in frames.enumerated() where i >= 2 {
        let since = frames[i - 2].t
        let recent = samples.posted.filter { $0.t >= since && $0.t <= frame.t }.map(\.width)
          + (samples.posted.last { $0.t < since }.map { [$0.width] } ?? [])
        if let live = frame.live, !recent.contains(where: { abs($0 - live) < 0.5 }) { stale += 1 }
        if i >= 3, let edge = frame.edge {
          let written = frames[(i - 3)...i].compactMap(\.live)
          if !written.isEmpty, !written.contains(where: { abs($0 - edge) < 1 }) { edgeBehind += 1 }
        }
      }
      ctx.metric("sidebar_resize.frames_behind_pointer", Double(stale), unit: "count")
      ctx.metric("sidebar_resize.frames_edge_behind", Double(edgeBehind), unit: "count")
      ctx.expect(stale == 0, "every frame shows the pointer's width of the last two frames", "\(stale) of \(frames.count) frames behind")
      ctx.expect(edgeBehind == 0, "the sidebar's edge follows the live width on every frame", "\(edgeBehind) of \(frames.count) frames behind")

      // The release: no live width, and the sidebar stays at the width it was let go at.
      ctx.expect(app.sidebar.liveResizeWidth == nil, "no live width after the release")
      ctx.expect(abs(app.layout.leftPanelWidth - target) < 0.5, "the release width holds",
                 "\(app.layout.leftPanelWidth), want \(target)")
      if let edge = E2EViewFrames.frame("sidebar", in: w) {
        ctx.expect(abs(edge.maxX - sidebar0.maxX - (target - start)) < 1, "the sidebar's edge settles at the release width",
                   "edge moved \(edge.maxX - sidebar0.maxX), want \(target - start)")
      }
    }
  }
}
