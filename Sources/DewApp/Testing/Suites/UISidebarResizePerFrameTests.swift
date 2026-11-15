import AppKit
import DewCore

/// Dragging the sidebar's divider writes its live width at most once per display
/// frame, each frame's first event (`SidebarLiveResizeWriter`), so the root lays out at most once a frame, and the
/// sidebar's edge still follows the pointer on every frame drawn, rubber band and release included. `DEW_RESIZE_WRITE_EVERY_EVENT=1`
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
      let divider0 = try ctx.unwrap(E2EViewFrames.frame("sidebar.resizeDivider", in: w), "the sidebar's divider")
      let content = try ctx.unwrap(w.contentView, "content view")
      let start = layout.savedLeftPanelWidth
      // The page's card (its browser view's container), when the shell shows a page.
      let card = app.mainPaneTab.flatMap { app.runtime.browser(for: $0)?.view.superview }.flatMap { $0.window === w ? $0 : nil }
      let card0 = card.map { $0.convert($0.bounds, to: nil) }
      if card == nil { ctx.log("no page in the main pane: the page card isn't checked") }

      // Out past the 350 pt limit (rubber band), then back in to the width it's left at: 20 steps each way, posted at
      // 250 Hz so a frame gets more than one event on a 60 or 120 Hz display, at a rate that is a multiple of neither:
      // the events land at every point of a frame, so a writer a frame late can't hide behind a lucky phase.
      let over = LayoutState.maxLeftPanelWidth + 60
      let target = max(Metrics.sidebarMinWidth + 20, min(start - 30, LayoutState.maxLeftPanelWidth - 40))
      let hz = 250.0, steps = 20

      // Every drag event's width with the time the app took it (a posted event is handled a run-loop pass later), and
      // per frame: the live width, where the sidebar's edge, the divider and the page card are (as widths), and the
      // root's layouts so far.
      struct Frame { var t: CFTimeInterval; var live: CGFloat?; var edge: CGFloat?; var divider: CGFloat?; var card: CGFloat?; var layouts: Int }
      final class Samples {
        var handled: [(t: CFTimeInterval, width: CGFloat)] = []
        var frames: [Frame] = []
      }
      let samples = Samples()
      let timer = E2EFrameTimer()
      timer.onTick = { now in
        let edge = E2EViewFrames.frame("sidebar", in: w).map { $0.maxX - sidebar0.maxX + start }
        let divider = E2EViewFrames.frame("sidebar.resizeDivider", in: w).map { $0.midX - divider0.midX + start }
        let cardX = card.flatMap { v in card0.map { v.convert(v.bounds, to: nil).minX - $0.minX + start } }
        samples.frames.append(Frame(t: now, live: app.sidebar.liveResizeWidth, edge: edge, divider: divider, card: cardX,
                                    layouts: SidebarCellCounters.rootLayouts))
      }
      let y = sidebar0.midY
      // The divider's bar fades in on hover (0.05 s wait, 0.2 s fade): over before the drag is counted.
      await E2EInput.hover(to: NSPoint(x: sidebar0.maxX, y: y), in: w)
      await ctx.sleep(0.35)
      let (events0, writes0, layouts0, layoutMs0) =
        (SidebarLiveResizeWriter.events, SidebarLiveResizeWriter.writes, SidebarCellCounters.rootLayouts, SidebarCellCounters.rootLayoutMs)
      let writesAtOnce0 = SidebarLiveResizeWriter.writesAtOnce
      // Seen as the app takes each event, before the divider's gesture does.
      let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged]) { e in
        if e.window === w {
          samples.handled.append((CACurrentMediaTime(), LayoutState.rubberBandedWidth(start + e.locationInWindow.x - sidebar0.maxX)))
        }
        return e
      }
      ctx.onCleanup { if let monitor { NSEvent.removeMonitor(monitor) } }
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: sidebar0.maxX, y: y), in: w, hold: 0.1)
      timer.start(on: content)
      let t0 = CACurrentMediaTime()
      await gesture.move(to: NSPoint(x: sidebar0.maxX + (over - start), y: y), duration: Double(steps) / hz, hz: hz)
      await ctx.sleep(0.05)   // a frame or more: the last width of the way out is drawn
      let rubber = app.sidebar.liveResizeWidth
      await gesture.move(to: NSPoint(x: sidebar0.maxX + (target - start), y: y), duration: Double(steps) / hz, hz: hz)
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

      // Root layouts in each frame of the drag (from one frame's sample to the next), the release spring left out.
      let layoutsPerFrame = zip(frames, frames.dropFirst()).map { $1.layouts - $0.layouts }
      let framesOverOne = layoutsPerFrame.filter { $0 > 1 }.count
      ctx.metric("sidebar_resize.frames_over_one_root_layout", Double(framesOverOne), unit: "count")
      ctx.expect(events >= 2 * steps, "the drag's events reached the divider", "\(events) events")
      ctx.expect(frames.count >= 2 * steps / 4, "the drag's frames were sampled", "\(frames.count) frames")
      if !everyEvent {
        // The drag's frames, plus the first write before the first frame.
        ctx.expect(writes <= frames.count + 1, "at most one live width written a frame", "\(writes) writes, \(frames.count) frames")
        // The count is every layout of the root's hosting view, whatever asked for it (another animation, AppKit laying
        // out twice in a pass): two frames may go over. The every-event arm goes over on most frames at 250 Hz.
        ctx.log("root layouts per drag frame: \(layoutsPerFrame)")
        ctx.expect(framesOverOne <= 2, "the root lays out at most once in each frame of the drag",
                   "\(framesOverOne) of \(layoutsPerFrame.count) frames over one, most \(layoutsPerFrame.max() ?? 0)")
      }

      // Rubber band: past 350 the width is the limit plus the overshoot's square root, as before.
      let rubberWant = LayoutState.rubberBandedWidth(over)
      ctx.expect(rubber.map { abs($0 - rubberWant) < 0.5 } == true, "the rubber band holds past the limit",
                 "live \(String(describing: rubber)), want \(rubberWant)")
      ctx.expect(beforeRelease.map { abs($0 - target) < 0.5 } == true, "the live width is the pointer's before the release",
                 "live \(String(describing: beforeRelease)), want \(target)")

      // What the person sees against what they did. While the pointer moves, each frame drawn shows the sidebar's edge
      // at a width taken since the previous frame: each frame's first event is written at once and laid out before the
      // next frame. A writer one frame late (an event waits for the next frame's tick) shows a width from before the
      // previous frame, and fails. `slack` covers the two display callbacks of one vsync (this sampler's and the
      // writer's) firing in either order, and an event too close to this frame to be laid out by it. A frame with no
      // such event (the pause at the far end) may be a frame later: the width left waiting is written a whole frame
      // after it.
      // The divider and the page card are where the edge is, in the same frame. Both arms are held to it.
      let slack: CFTimeInterval = 0.002
      @MainActor func widths(since t: CFTimeInterval, to end: CFTimeInterval) -> [CGFloat] {
        samples.handled.filter { $0.t >= t - slack && $0.t <= end }.map(\.width)
      }
      var behind = 0, missing = 0, dividerOff = 0, cardOff = 0, movingFrames = 0
      for (i, frame) in frames.enumerated() where i >= 2 {
        guard let edge = frame.edge, let divider = frame.divider else { missing += 1; continue }
        let moving = samples.handled.contains { $0.t >= frames[i - 1].t && $0.t < frame.t - slack }
        if moving { movingFrames += 1 }
        let allowed = moving ? widths(since: frames[i - 1].t, to: frame.t)
          : widths(since: frames[i - 2].t, to: frame.t) + (samples.handled.last { $0.t < frames[i - 2].t - slack }.map { [$0.width] } ?? [])
        // Before the drag's first event there is nothing to follow.
        if !allowed.isEmpty, !allowed.contains(where: { abs($0 - edge) < 1 }) { behind += 1 }
        if abs(divider - edge) >= 1 { dividerOff += 1 }
        if card != nil, frame.card.map({ abs($0 - edge) >= 1 }) ?? true { cardOff += 1 }
      }
      // Whichever display callback runs first: while the pointer moves, a frame's first event is written as it comes
      // in, not held for a display frame (a writer that writes only at frames has none of these).
      if !everyEvent {
        let atOnce = SidebarLiveResizeWriter.writesAtOnce - writesAtOnce0
        ctx.metric("sidebar_resize.writes_at_once", Double(atOnce), unit: "count")
        ctx.expect(atOnce >= movingFrames - 3, "a moving frame's first event is written as it comes in",
                   "\(atOnce) at once, \(movingFrames) moving frames")
      }
      ctx.metric("sidebar_resize.frames_edge_behind_pointer", Double(behind), unit: "count")
      ctx.expect(missing == 0, "the sidebar and its divider are on screen in every frame", "\(missing) of \(frames.count) frames without")
      ctx.expect(behind == 0, "the sidebar's edge shows the pointer's latest frame in every frame", "\(behind) of \(frames.count) frames behind")
      ctx.expect(dividerOff == 0, "the divider is at the sidebar's edge in every frame", "\(dividerOff) of \(frames.count) frames off")
      ctx.expect(cardOff == 0, "the page card is at the sidebar's edge in every frame", "\(cardOff) of \(frames.count) frames off")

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
