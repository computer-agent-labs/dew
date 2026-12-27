#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The strip at the top's folders and drag (docs/sidebar-placement.md): a dragged pill shows the sidebar's dashed slot
/// where it lands and lands there; over a folder's middle it goes in, held there the folder's drawer opens; held over a
/// page's middle the two make a folder (main's rule since 1 Dec: pairing is the page's "Attach to"). The drawer stays open
/// as pages are picked in it; a click outside it closes it. Its menus are the sidebar's own, and revealed
/// from the top edge it looks as it does docked.
extension UISuites {
  func addTopStripFolderTests(_ s: E2ESuite) {
    addTopStripPlacementTests(s)
    addTopStripMotionPressTests(s)
    addTopStripDragStillTests(s)
    // A HID fling under a still pointer: only the pill under it lights throughout the scroll and momentum.
    s.test("sidebar at the top scroll hover follows the pill under a stationary pointer",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: (1...42).map { ("p\($0)", []) }, folder: [])
      let (app, w) = (t.app, t.w)
      try await ctx.env.ensureForeground(w)
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("Mac cannot post HID events") }
      try workspaceRowOn(ctx, app)
      app.sidebarPlacement = .top
      app.setLeftPanel(showing: true, floating: false)
      let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
      let source = CGEventSource(stateID: .hidSystemState)

      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func quartzPoint(_ point: NSPoint, in window: NSWindow) -> CGPoint {
        let screen = window.convertPoint(toScreen: point)
        return CGPoint(x: screen.x, y: screenTop - screen.y)
      }
      @MainActor func mouse(_ type: CGEventType, at point: NSPoint, in window: NSWindow) {
        E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: quartzPoint(point, in: window), mouseButton: .left))
      }
      @MainActor func wheel(dx: Int32, dy: Int32, at point: NSPoint, in window: NSWindow, phase: NSEvent.Phase = [], momentum: Int64 = 0) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        event.location = quartzPoint(point, in: window)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        E2ERealInput.post(event)
      }
      @MainActor func fling(dx: Int32, dy: Int32, at point: NSPoint, in window: NSWindow, step: @MainActor () -> Void) async {
        wheel(dx: dx, dy: dy, at: point, in: window, phase: .began)
        await ctx.sleep(0.035)
        for _ in 0..<6 {
          wheel(dx: dx, dy: dy, at: point, in: window, phase: .changed)
          await ctx.sleep(0.035)
          step()
        }
        wheel(dx: 0, dy: 0, at: point, in: window, phase: .ended)
        await ctx.sleep(0.035)
        for phase in [Int64(1), 2, 2, 2, 3] {
          wheel(dx: phase == 3 ? 0 : dx, dy: phase == 3 ? 0 : dy, at: point, in: window, momentum: phase)
          await ctx.sleep(0.035)
          step()
        }
        await ctx.sleep(0.2)
        step()
      }

      let root = try ctx.unwrap(w.contentView, "window content")
      let strip = try ctx.unwrap(views(StripPills.self, in: root).first, "pill row")
      let scroll = try ctx.unwrap(views(NSScrollView.self, in: strip).first, "pill scroll")
      let clip = scroll.contentView
      let stripDocument = try ctx.unwrap(scroll.documentView, "pill document")
      clip.scroll(to: .zero)
      scroll.reflectScrolledClipView(clip)
      let frame = scroll.convert(scroll.bounds, to: nil)
      let point = NSPoint(x: frame.minX + 150, y: frame.maxY - 16)
      mouse(.mouseMoved, at: NSPoint(x: frame.midX, y: frame.midY - 100), in: w)
      await ctx.sleep(0.15)
      mouse(.mouseMoved, at: point, in: w)
      await ctx.sleep(0.2)
      var wrongPills = 0
      var pillSamples = 0
      @MainActor func samplePills() {
        let pills = views(StripPill.self, in: strip)
        let actual = pills.filter(\.hovering).compactMap { $0.entry?.id }
        let live = w.mouseLocationOutsideOfEventStream
        let local = stripDocument.convert(live, from: nil)
        let expected = pills.filter { $0.frame.contains(local) }.compactMap { $0.entry?.id }
        pillSamples += 1
        if actual != expected { wrongPills += 1 }
        ctx.log("pill sample \(pillSamples), live \(live), requested \(point), document \(local), actual \(actual.map { $0.uuidString.prefix(4) }), expected \(expected.map { $0.uuidString.prefix(4) })")
      }
      samplePills()
      await fling(dx: -48, dy: 0, at: point, in: w, step: samplePills)
      try await ctx.waitUntil("HID moves the horizontal viewport", timeout: 2) { clip.bounds.minX > 40 }
      ctx.log("pill offset \(clip.bounds.minX), wrong hover \(wrongPills)/\(pillSamples)")
      ctx.expect(wrongPills == 0, "the only lit pill is under the stationary pointer", "\(wrongPills)/\(pillSamples)")

    }

    s.test("sidebar at the top and bottom, pinned pills: a real pointer's drag (HID events) reorders them, docked and floating", timeout: 90, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", [])], folder: ["d"])
      let (app, w) = (t.app, t.w)
      // Pinned pills had no gaps, so they couldn't be picked up (2026-12-04); a real pointer's
      // events, through the window server as a person's are, not the app's own queue (`E2EDragGesture`).
      let (a, b) = (try t.page("a"), try t.page("b"))
      try await ctx.env.ensureForeground(w)
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("Mac cannot post HID events") }
      app.actions.togglePin(a, notify: false)
      app.actions.togglePin(b, notify: false)
      @MainActor func pinnedOrder() -> [UUID] {
        SidebarStripItems.items(for: t.workspace).compactMap { if case .pinned = $0 { return $0.id }; return nil }
      }
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
      let source = CGEventSource(stateID: .hidSystemState)
      @MainActor func post(_ type: CGEventType, _ p: NSPoint) {
        let real = w.convertPoint(toScreen: p)
        E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: real.x, y: screenTop - real.y),
                mouseButton: .left))
      }
      @MainActor func move(_ start: NSPoint, to end: NSPoint) async {
        for step in 1...10 {
          let t = CGFloat(step) / 10
          post(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * t, y: end.y))
          await ctx.sleep(0.016)
        }
      }
      for placement in [SidebarPlacement.top, .bottom] {
        for floating in [false, true] {
          app.sidebarPlacement = placement
          app.setLeftPanel(showing: true, floating: floating)
          try await ctx.waitUntil("strip at \(placement), floating \(floating)", timeout: 3) {
            guard let f = E2EViewFrames.frame("sidebar", in: w) else { return false }
            return abs(f.height - ShellGeometry.stripHeight) < 1
              && (placement == .top ? f.maxY > w.frame.height / 2 : f.minY < w.frame.height / 2)
          }
          try await self.sidebarAtRest(ctx, in: w)
          try await ctx.waitUntilSteady("pinned pill frame", timeout: 3) { pinnedOrder().first.flatMap { pill($0) } }
          let initial = pinnedOrder()
          let first = try ctx.unwrap(initial.first, "first pinned pill")
          let second = try ctx.unwrap(initial.dropFirst().first, "second pinned pill")
          let frame = try ctx.unwrap(pill(first), "first pill's frame")
          let start = NSPoint(x: frame.midX.rounded(), y: frame.midY.rounded())
          // The column's pickup (`TabRow.mouseDragged`): 10 pt from where it went down. 6 pt (the strip's old distance)
          // and 9 pt lift nothing; 10 pt does.
          let (six, nine) = (NSPoint(x: start.x + 6, y: start.y), NSPoint(x: start.x + 9, y: start.y))
          let nudge = NSPoint(x: start.x + StripPickup.distance, y: start.y)
          StripPillDragProbe.changes = 0
          StripPillDragProbe.ends = []
          post(.mouseMoved, start)
          await ctx.sleep(0.18)
          post(.leftMouseDown, start)
          await ctx.sleep(0.08)
          await move(start, to: six)
          await ctx.sleep(0.08)
          ctx.expect(StripPillDragProbe.changes == 0 && E2EViewFrames.frame("strip.draggedPill", in: w) == nil,
                     "\(placement), floating \(floating): 6 pt lifts nothing")
          await move(six, to: nine)
          await ctx.sleep(0.08)
          ctx.expect(StripPillDragProbe.changes == 0 && E2EViewFrames.frame("strip.draggedPill", in: w) == nil,
                     "\(placement), floating \(floating): 9 pt lifts nothing")
          await move(nine, to: nudge)
          let lifted = await ctx.poll(timeout: 1) { StripPillDragProbe.changes > 0 }
          let closedHand = await ctx.poll(timeout: 1) { StripFeedbackProbe.closedHand }
          // The closed hand for the whole of the drag, as the column's drags hold it.
          ctx.expect(closedHand, "\(placement), floating \(floating): the closed hand while it's carried")
          var targetFrame = try ctx.unwrap(pill(second), "second pill's live frame")
          var target = NSPoint(x: targetFrame.maxX - 4, y: targetFrame.midY)
          await move(nudge, to: target)
          // The lifted pill's place closes as it goes, moving the next one along: aim at where it is now.
          for _ in 0..<3 {
            targetFrame = try ctx.unwrap(pill(second), "second pill's live frame")
            let now = NSPoint(x: targetFrame.maxX - 4, y: targetFrame.midY)
            await move(target, to: now)
            target = now
          }
          await ctx.sleep(0.08)
          ctx.log("\(placement) floating \(floating): start \(NSStringFromPoint(start)), target \(NSStringFromPoint(target)) in \(NSStringFromRect(targetFrame)), second now \(pill(second).map(NSStringFromRect) ?? "none"), slot \(E2EViewFrames.frame("strip.dropSlot", in: w).map(NSStringFromRect) ?? "none"), trace \(StripPillDragProbe.trace.suffix(4))")
          post(.leftMouseUp, target)
          let reordered = await ctx.poll(timeout: 2) { pinnedOrder() == [second, first] }
          ctx.log("\(placement) floating \(floating): lifted \(lifted), reordered \(reordered), \(StripPillDragProbe.ends.last ?? "no end")")
          ctx.expect(lifted && reordered, "\(placement), floating \(floating): a pinned pill lifts at 10 pt and lands after the next")
          let handBack = await ctx.poll(timeout: 1) { !StripFeedbackProbe.closedHand }
          ctx.expect(handBack, "\(placement), floating \(floating): the pointer is its own again after the drop")
          // An ordinary pill carried with a hand's drift 28 pt off the strip (toward the page) and back along it: still the
          // strip's drag, landing in a gap (the page drag took it at 16 pt, and it never came back).
          let c = try t.page("c")
          let cFrame = try ctx.unwrap(pill(c.id), "c's pill")
          let strip = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true), "the strip")
          let cStart = NSPoint(x: cFrame.midX, y: cFrame.midY)
          // Window coordinates (y up): the page is below a top strip, above a bottom one.
          let driftY = placement == .top ? strip.minY - 28 : strip.maxY + 28
          StripPillDragProbe.ends = []
          StripPillDragProbe.changes = 0
          post(.mouseMoved, cStart)
          await ctx.sleep(0.18)
          post(.leftMouseDown, cStart)
          await ctx.sleep(0.08)
          let from = NSPoint(x: cStart.x + 12, y: cStart.y)
          await move(cStart, to: from)
          try await ctx.waitUntil("c lifted", timeout: 2) { StripPillDragProbe.changes > 0 && pill(t.folder.id) != nil }
          try await ctx.waitUntilSteady("folder pill mid-drag", timeout: 2) { pill(t.folder.id) }
          // The drop areas the lift opens move the pills along: back onto the folder's pill where it is now, its leading edge.
          let fPill = try ctx.unwrap(pill(t.folder.id), "the folder's pill, as it is mid-drag")
          let back = NSPoint(x: fPill.minX + 6, y: cStart.y)
          let drifted = NSPoint(x: (from.x + back.x) / 2, y: driftY)
          for step in 1...8 {
            let k = CGFloat(step) / 8
            post(.leftMouseDragged, NSPoint(x: from.x + (drifted.x - from.x) * k, y: from.y + (driftY - from.y) * k))
            await ctx.sleep(0.016)
          }
          for step in 1...8 {
            let k = CGFloat(step) / 8
            post(.leftMouseDragged, NSPoint(x: drifted.x + (back.x - drifted.x) * k, y: driftY + (back.y - driftY) * k))
            await ctx.sleep(0.016)
          }
          await ctx.sleep(0.1)
          post(.leftMouseUp, back)
          _ = await ctx.poll(timeout: 2) { !StripPillDragProbe.ends.isEmpty }
          let end = StripPillDragProbe.ends.last ?? "none"
          ctx.log("\(placement) floating \(floating), drift: \(end)")
          ctx.expect(end.contains("handed off false") && !end.contains("target none"),
                     "\(placement), floating \(floating): a drift off the strip and back still lands in the strip", end)
        }
      }
    }

    // A page picked in a folder's drawer opens and the drawer stays, so several can be opened from it; a click outside it
    // (the page, another page's pill, the strip's empty span) closes it; a pill dragged into the open drawer's folder keeps
    // it open (2026-12-12).
    for placement in [SidebarPlacement.top, .bottom] {
      let edge = placement == .top ? "top" : "bottom"
      s.test("sidebar at the top drawer closes at the \(edge): a page picked in a folder's drawer opens and keeps it open; a click on the page, another pill or the strip's empty span closes it; a pill dragged into its folder keeps it open",
             timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
        let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])], folder: ["c", "d"])
        let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
        let (a, b, c, d) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"))
        @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
        @MainActor func drawer() -> NSRect? { E2EViewFrames.frame("strip.drawer", in: w) }
        @MainActor func closed() -> Bool { app.sidebar.stripDropDown == nil && drawer() == nil }
        @MainActor func isOpen() -> Bool { app.sidebar.stripDropDown == folder.id && drawer() != nil }
        @MainActor func open() async throws {
          app.sidebar.stripDropDown = folder.id
          try await ctx.waitUntil("the folder's drawer with c and d in it", timeout: 3) {
            guard let box = drawer(), let c = pill(c.id), let d = pill(d.id) else { return false }
            return box.contains(NSPoint(x: c.midX, y: c.midY)) && box.contains(NSPoint(x: d.midX, y: d.midY))
          }
          try await self.taggedAtRest(ctx, "strip.drawer", in: w)
          try await ctx.waitUntilSteady("drawer rows", timeout: 3) { [pill(c.id), pill(d.id)] }
        }
        app.sidebarPlacement = placement
        try await ctx.waitUntil("the strip is docked at the \(edge)", timeout: 3) {
          guard let f = E2EViewFrames.frame("sidebar", in: w) else { return false }
          return abs(f.height - ShellGeometry.stripHeight) < 1 && (placement == .top ? f.maxY > w.frame.height / 2 : f.minY < w.frame.height / 2)
        }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("strip frame (\(edge))", timeout: 3) { E2EViewFrames.frame("sidebar", in: w) }

        // 1. c picked in the drawer, then d: each shows, and the drawer stays open.
        try await open()
        let cRow = try ctx.unwrap(pill(c.id), "c's row in the drawer")
        await E2EInput.click(at: NSPoint(x: cRow.midX, y: cRow.midY), in: w)
        try await ctx.waitUntil("c is shown", timeout: 5) { workspace.primaryTab === c }
        try await self.sidebarAtRest(ctx, in: w)
        if E2EViewFrames.tagged("strip.drawer", in: w) != nil {
          try await self.taggedAtRest(ctx, "strip.drawer", in: w)
        }
        ctx.capture(w, "after-pick-\(edge)")
        ctx.expect(isOpen(), "the drawer stays open after a page picked in it")
        let dRow = try ctx.unwrap(pill(d.id), "d's row in the drawer")
        await E2EInput.click(at: NSPoint(x: dRow.midX, y: dRow.midY), in: w)
        try await ctx.waitUntil("d is shown", timeout: 5) { workspace.primaryTab === d }
        if E2EViewFrames.tagged("strip.drawer", in: w) != nil {
          try await self.taggedAtRest(ctx, "strip.drawer", in: w)
        }
        ctx.expect(isOpen(), "and after another: several pages open from it in a row")

        // 2. A click on the page, away from the drawer: it closes, and the page shown stays d.
        let onPage = NSPoint(x: w.frame.width - 60, y: w.frame.height / 2)
        ctx.expect(!(drawer()?.contains(onPage) ?? true), "the click's point is off the drawer")
        await E2EInput.click(at: onPage, in: w)
        try await ctx.waitUntil("a click on the page closes it", timeout: 3) { closed() }
        try await self.sidebarAtRest(ctx, in: w)
        ctx.capture(w, "after-outside-click-\(edge)")
        ctx.expect(workspace.primaryTab === d, "the page shown is still d")

        // 3. A click on another page's pill: that page shows, and the drawer closes.
        try await open()
        let aPill = try ctx.unwrap(pill(a.id), "a's pill")
        await E2EInput.click(at: NSPoint(x: aPill.midX, y: aPill.midY), in: w)
        try await ctx.waitUntil("a is shown", timeout: 5) { workspace.primaryTab === a }
        try await ctx.waitUntil("a click on another pill closes it", timeout: 3) { closed() }

        // 4. A click on the strip's empty span (its window-drag surface, which moves the window in the window server's
        // own loop, so its release never comes back): the drawer closes, and the window stays where it was.
        try await open()
        let frameView = try ctx.unwrap(w.contentView?.superview, "the window's frame")
        let strip = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the strip")
        let box = drawer() ?? .zero
        let spots = stride(from: strip.minX + 8, to: strip.maxX - 8, by: 4).flatMap { x in
          [strip.midY, strip.maxY - 3, strip.minY + 3].map { NSPoint(x: x, y: $0) }
        }
        let empty = try ctx.unwrap(spots.first { !box.contains($0) && frameView.hitTest($0) is TopBarChromeNSView },
                                   "an empty stretch of the strip")
        let home = w.frame
        await E2EInput.click(at: empty, in: w)
        try await ctx.waitUntil("a click on the strip's empty span closes it", timeout: 3) { closed() }
        ctx.expect(w.frame == home, "the click moved nothing", "\(home) → \(w.frame)")

        // 5. b's pill carried onto the open drawer's folder: b goes in, and the drawer stays open (the press lifted it).
        try await open()
        let bPill = try ctx.unwrap(pill(b.id), "b's pill")
        let carry = await E2EDragGesture.begin(at: NSPoint(x: bPill.minX + 20, y: bPill.midY), in: w)
        await carry.move(to: NSPoint(x: bPill.minX + 34, y: bPill.midY), duration: 0.1)
        try await ctx.waitUntil("b is lifted", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
        let fNow = try ctx.unwrap(pill(folder.id), "the folder's pill")
        await carry.move(to: NSPoint(x: fNow.midX, y: fNow.midY), duration: 0.3)
        try await ctx.waitUntil("the folder takes it", timeout: 3) { StripPillDragProbe.target.hasPrefix("folder") }
        await carry.release()
        try await ctx.waitUntil("b is in the folder", timeout: 3) { FolderLayout.folder(of: b) === folder }
        try await self.sidebarAtRest(ctx, in: w)
        if E2EViewFrames.tagged("strip.drawer", in: w) != nil {
          try await self.taggedAtRest(ctx, "strip.drawer", in: w)
        }
        ctx.expect(isOpen(), "the drawer is still open after the drag into its folder")
        ctx.capture(w, "after-drag-in-\(edge)")
      }
    }

    s.test("sidebar at the top, drag: the slot shows where a pill lands, a folder's middle takes it in and opens its drawer, a hold over a page makes a folder of the two, a click outside the drawer closes it",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])], folder: ["c"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, b, c, d, e) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"), try t.page("e"))
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil }.map(\.id) }
      // The slot's own view (its tag is a probe in it), and a pill's.
      @MainActor func slotView() -> StripDropSlot? { E2EViewFrames.taggedView("strip.dropSlot", in: w)?.superview as? StripDropSlot }
      @MainActor func pillView(_ id: UUID) -> StripPill? {
        E2EViewFrames.taggedView("strip.pill.\(id.uuidString)", in: w)?.superview as? StripPill
      }

      // 1. a's pill picked up and taken past b: the slot opens after b (where a lands), and a lands there. The slot is
      // lit, as the column's (the place a release drops at); each new place ticks once, and a move inside one gap doesn't.
      let aPill = try ctx.unwrap(pill(a.id), "a's pill")
      let move = await E2EDragGesture.begin(at: NSPoint(x: aPill.minX + 20, y: aPill.midY), in: w)
      await move.move(to: NSPoint(x: aPill.minX + 34, y: aPill.midY), duration: 0.1)
      try await ctx.waitUntil("the slot shows while a's pill is dragged", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      ctx.expect(slotView()?.lit == true && slotView()?.alphaValue == 1, "the slot is lit while it stands for a place")
      ctx.expect(StripFeedbackProbe.closedHand, "the closed hand while a pill is carried")
      await ctx.sleep(0.1)
      let ticksAtHome = StripFeedbackProbe.haptics
      let bNow = try ctx.unwrap(pill(b.id), "b's pill while a is lifted")
      await move.move(to: NSPoint(x: bNow.maxX + 1, y: bNow.midY), duration: 0.025, hz: 20)
      try await ctx.waitUntil("a new place ticks", timeout: 3) { StripFeedbackProbe.haptics > ticksAtHome }
      try await ctx.waitUntil("the slot right after b, before the pill after it", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.dropSlot", in: w), let b = pill(b.id) else { return false }
        let next = [d.id, e.id, folder.id].compactMap { pill($0) }.filter { $0.minX > b.maxX - 1 }.min { $0.minX < $1.minX }
        return slot.minX >= b.maxX - 1 && slot.maxX <= (next?.minX ?? .infinity) + 1
      }
      let ticksAfterB = StripFeedbackProbe.haptics
      let afterB = try ctx.unwrap(E2EViewFrames.frame("strip.dropSlot", in: w), "the gap after b")
      await move.move(to: NSPoint(x: afterB.midX, y: afterB.midY + 2), duration: 0.1)
      ctx.expectEqual(StripFeedbackProbe.haptics, ticksAfterB, "no tick for a move inside one gap")
      ctx.capture(w, "drag-slot")
      await move.release()
      try await ctx.waitUntil("a lands right after b", timeout: 3) {
        let o = roots(); guard let i = o.firstIndex(of: b.id) else { return false }
        return o.indices.contains(i + 1) && o[i + 1] == a.id
      }
      ctx.expect(E2EViewFrames.frame("strip.dropSlot", in: w) == nil, "no slot after the drop")
      ctx.expect(!StripFeedbackProbe.closedHand, "the pointer is its own again after the drop")

      // 2. d's pill over the folder's middle: it goes in. The folder's pill is the one lit place then (the slot keeps its
      // room, undrawn, so nothing moves under the pointer), and says no "+1" before anything has landed. Held there, the
      // folder's drawer opens; let go, d is in it, with no landing into the icon (the open drawer shows it arrive).
      let dPill = try ctx.unwrap(pill(d.id), "d's pill")
      let file = await E2EDragGesture.begin(at: NSPoint(x: dPill.minX + 20, y: dPill.midY), in: w)
      await file.move(to: NSPoint(x: dPill.minX + 34, y: dPill.midY), duration: 0.1)
      try await ctx.waitUntil("d is lifted", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      let fNow = try ctx.unwrap(pill(folder.id), "the folder's pill")
      let ticksBeforeFolder = StripFeedbackProbe.haptics
      await file.move(to: NSPoint(x: fNow.midX, y: fNow.midY), duration: 0.3)
      try await ctx.waitUntil("the folder takes it", timeout: 3) { StripPillDragProbe.target.hasPrefix("folder") }
      try await ctx.waitUntil("the slot is undrawn while the folder is lit", timeout: 3) { slotView()?.alphaValue == 0 }
      ctx.expect(StripFeedbackProbe.haptics > ticksBeforeFolder, "the folder lighting ticks")
      ctx.expectEqual(pillView(folder.id)?.countText, "1", "the folder's count is what it has, not a guess of what a drop adds")
      // Stepped off the lit pill, as the column's carried row steps off a held row (kept inside the strip).
      try await ctx.waitUntil("the hold on the folder settles", timeout: 3) { StripPillDragProbe.holdReady }
      try await self.taggedAtRest(ctx, "strip.draggedPill", in: w)
      if let carried = E2EViewFrames.frame("strip.draggedPill", in: w) {
        ctx.expect(carried.midX > file.position.x + 14, "the carried pill steps aside from the lit folder",
                   "carried \(NSStringFromRect(carried)), pointer \(NSStringFromPoint(file.position))")
      }
      try await ctx.waitUntil("held, its drawer opens", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) != nil }
      ctx.capture(w, "drag-into-folder-drawer")
      let landingsBefore = StripFeedbackProbe.landings.count
      await file.release()
      try await ctx.waitUntil("d is in the folder", timeout: 3) { FolderLayout.folder(of: d) === folder }
      await ctx.sleep(0.2)
      ctx.expectEqual(StripFeedbackProbe.landings.count, landingsBefore, "no landing into the icon with the folder's drawer open")

      // 3. The drawer hangs from its pill over the page (the strip keeps its height). A page picked in it opens and the
      // drawer stays; a click on another pill, outside it, closes it (2026-12-12). Esc closes it, and its pill.
      ctx.expectEqual(app.sidebar.stripDropDown, folder.id, "the folder's drawer is open")
      try await ctx.waitUntil("under its pill", timeout: 3) {
        guard let drawer = E2EViewFrames.frame("strip.drawer", in: w), let f = pill(folder.id) else { return false }
        return drawer.maxY <= f.minY + 0.5 && abs(drawer.minX - f.minX) <= 1
      }
      ctx.expect(abs((E2EViewFrames.frame("sidebar", in: w)?.height ?? 0) - ShellGeometry.stripHeight) < 0.5,
                 "the strip keeps its height: the drawer is over the page")
      try await ctx.waitUntil("c's pill in the drawer", timeout: 3) {
        guard let p = pill(c.id), let drawer = E2EViewFrames.frame("strip.drawer", in: w) else { return false }
        return drawer.contains(NSPoint(x: p.midX, y: p.midY))
      }
      let cPill = try ctx.unwrap(pill(c.id), "c's pill")
      let drawerBefore = try ctx.unwrap(E2EViewFrames.frame("strip.drawer", in: w), "the drawer")
      // Down from where the drop left the pointer onto c's row, as a hand moves (at most 3 pt a step): through the
      // strip's bottom and the few points between it and the drawer's top, which a jump straight onto the row skips.
      // Held pills keep their width all the way, so the drawer stays where it hangs.
      let from = file.position, to = NSPoint(x: cPill.midX, y: cPill.midY)
      ctx.log("coming down from \(NSStringFromPoint(from)) to \(NSStringFromPoint(to)), the drawer \(E2EViewFrames.frame("strip.drawer", in: w).map(NSStringFromRect) ?? "none")")
      let steps = max(1, Int((hypot(to.x - from.x, to.y - from.y) / 3).rounded(.up)))
      for i in 1...steps {
        let f = CGFloat(i) / CGFloat(steps)
        await E2EInput.hover(to: NSPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f), in: w)
        await ctx.sleep(1.0 / 120)
      }
      await ctx.sleep(0.2)
      ctx.expectEqual(pill(c.id).map(NSStringFromRect), NSStringFromRect(cPill), "c's row stays under the pointer coming down")
      ctx.expectEqual(E2EViewFrames.frame("strip.drawer", in: w), drawerBefore, "the drawer stays put as the pointer goes into it")
      await E2EInput.click(at: to, in: w)
      try await ctx.waitUntil("c is shown", timeout: 5) { workspace.primaryTab === c }
      if E2EViewFrames.tagged("strip.drawer", in: w) != nil {
        try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      }
      ctx.expect(app.sidebar.stripDropDown == folder.id && E2EViewFrames.frame("strip.drawer", in: w) != nil,
                 "the drawer is still open after a page picked in it")
      // Off the drawer onto the page: the held pills take the room d left, and the drawer follows its pill.
      let heldFolder = try ctx.unwrap(pill(folder.id), "the folder's pill")
      await E2EInput.move(to: NSPoint(x: drawerBefore.maxX + 80, y: drawerBefore.midY), in: w)
      try await ctx.waitUntil("off the drawer, the pills take the room", timeout: 3) {
        guard let f = pill(folder.id), let drawer = E2EViewFrames.frame("strip.drawer", in: w) else { return false }
        return f.width > heldFolder.width + 4 && abs(drawer.minX - f.minX) <= 1
      }
      ctx.capture(w, "drawer-pointer-off")
      let ePill = try ctx.unwrap(pill(e.id), "e's pill")
      await E2EInput.click(at: NSPoint(x: ePill.midX, y: ePill.midY), in: w)
      try await ctx.waitUntil("e is shown", timeout: 5) { workspace.primaryTab === e }
      try await ctx.waitUntil("a click on another pill closes it", timeout: 3) {
        app.sidebar.stripDropDown == nil && E2EViewFrames.frame("strip.drawer", in: w) == nil
      }
      let shut = try ctx.unwrap(pill(folder.id), "the folder's pill")
      await E2EInput.click(at: NSPoint(x: shut.midX, y: shut.midY), in: w)
      try await ctx.waitUntil("its pill opens it", timeout: 3) {
        app.sidebar.stripDropDown == folder.id && E2EViewFrames.frame("strip.drawer", in: w) != nil
      }
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      try await ctx.waitUntilSteady("drawer frame", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) }
      ctx.capture(w, "drawer-open")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes it", timeout: 3) { app.sidebar.stripDropDown == nil && E2EViewFrames.frame("strip.drawer", in: w) == nil }
      let fPill = try ctx.unwrap(pill(folder.id), "the folder's pill")
      await E2EInput.click(at: NSPoint(x: fPill.midX, y: fPill.midY), in: w)
      try await ctx.waitUntil("its pill opens it again", timeout: 3) {
        app.sidebar.stripDropDown == folder.id && E2EViewFrames.frame("strip.drawer", in: w) != nil
      }
      // (No ✕ in the drawer since 2026-12-07: its rows have the column's ✓ instead; its pill closes it, as Esc does.)
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      try await ctx.waitUntilSteady("folder pill", timeout: 3) { pill(folder.id) }
      let again = try ctx.unwrap(pill(folder.id), "the folder's pill, its drawer open")
      await E2EInput.click(at: NSPoint(x: again.midX, y: again.midY), in: w)
      try await ctx.waitUntil("its pill closes it", timeout: 3) { app.sidebar.stripDropDown == nil && E2EViewFrames.frame("strip.drawer", in: w) == nil }

      // 4. b's pill held over e: choose Folder, and the two make a folder where e was, its name ready to type.
      ctx.onCleanup { app.sidebar.renamingFolderItemID = nil }
      let bPill = try ctx.unwrap(pill(b.id), "b's pill")
      let hold = await E2EDragGesture.begin(at: NSPoint(x: bPill.minX + 20, y: bPill.midY), in: w)
      await hold.move(to: NSPoint(x: bPill.minX + 34, y: bPill.midY), duration: 0.1)
      try await ctx.waitUntil("b is lifted", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      let eNow = try ctx.unwrap(pill(e.id), "e's pill")
      await hold.move(to: NSPoint(x: eNow.midX, y: eNow.midY), duration: 0.3)
      try await ctx.waitUntil("held, Folder and Subpage are offered", timeout: 3) {
        E2EViewFrames.frame("strip.dropChoice.folder", in: w) != nil && E2EViewFrames.frame("strip.dropChoice.subpage", in: w) != nil
      }
      let slotOpacity = slotView()?.alphaValue
      let choice = try ctx.unwrap(E2EViewFrames.frame("strip.dropChoice.folder", in: w), "Folder")
      await hold.move(to: NSPoint(x: choice.midX, y: choice.midY), duration: 0.12)
      try await ctx.waitUntil("Folder is lit", timeout: 3) { StripPillDragProbe.target.hasPrefix("folderWith") }
      ctx.expectEqual(slotView()?.alphaValue, slotOpacity, "lighting Folder keeps the slot's outline as it was")
      ctx.capture(w, "drag-hold-folder")
      await hold.release()
      try await ctx.waitUntil("b and e in one new folder", timeout: 3) { b.folderID != nil && b.folderID == e.folderID }
      ctx.expect(workspace.attachedSide(of: e) == nil, "no pair")
      ctx.expect(app.sidebar.renamingFolderItemID == b.folderID, "its name ready to type")
      ctx.capture(w, "folder-made")

      // 5. a let go on the first folder's pill, its drawer closed, before the drawer springs open: a goes into the
      // folder's icon (the column's closed folder row's landing): the pill keeps its count until a is in, then it goes up
      // by what really landed. With animations off only the count changes.
      app.sidebar.renamingFolderItemID = nil
      let animations = app.preferences.enableAnimations
      ctx.onCleanup { app.preferences.enableAnimations = animations }
      for (page, animated) in [(a, true), (b, false)] {
        app.preferences.enableAnimations = animated ? animations : false
        try await self.sidebarAtRest(ctx, in: w)
        let before = FolderLayout.pages(in: folder).count
        let landed = StripFeedbackProbe.landings.count
        let from = try ctx.unwrap(pill(page.id) ?? page.folderID.flatMap { pill($0) }, "the pill to drop")
        // (b is in the folder step 4 made: its folder's pill is dragged, and merges into the first as a divider.)
        let drop = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
        await drop.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
        try await ctx.waitUntil("lifted", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
        let target = try ctx.unwrap(pill(folder.id), "the folder's pill")
        await drop.move(to: NSPoint(x: target.midX, y: target.midY), duration: 0.2)
        try await ctx.waitUntil("the folder takes it", timeout: 3) { StripPillDragProbe.target.hasPrefix("folder") }
        await drop.release(hold: 0.05)
        try await ctx.waitUntil("its pages are in the folder", timeout: 3) { FolderLayout.pages(in: folder).count > before }
        let after = FolderLayout.pages(in: folder).count
        if animated, FolderDropIn.plays(app) {
          ctx.expectEqual(StripFeedbackProbe.landings.count, landed + 1, "the drop into the closed folder's pill plays its landing")
          // (Read only while the page is still on its way in: a slow turn may find it landed already.)
          if app.sidebar.dropIn?.itemID == folder.id {
            ctx.expectEqual(pillView(folder.id)?.countText, "\(before)", "the pill keeps its count until the page is in")
          }
          ctx.capture(w, "folder-landing")
          try await ctx.waitUntil("landed: the count goes up by what went in", timeout: 3) {
            app.sidebar.dropIn == nil && pillView(folder.id)?.countText == "\(after)"
          }
        } else {
          ctx.expectEqual(StripFeedbackProbe.landings.count, landed, "no landing with animations off")
          try await ctx.waitUntil("the count is what the folder has", timeout: 3) { pillView(folder.id)?.countText == "\(after)" }
        }
        ctx.expect(app.sidebar.stripDropDown != folder.id, "the folder's drawer stayed closed")
      }
    }

    s.test("sidebar at the top, drawer: it moves with its pill as the strip scrolls sideways",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let names = (1...40).map { "p\($0)" }
      // The folder made of the 5th and 6th pages in the list's order, near the row's start whichever end new pages go
      // to: its drawer has room to move with it both ways, clear of the window's right edge (where a drawer stays
      // inside the window).
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [], inPlace: true, folderAt: [4, 5])
      let (app, w, folder) = (t.app, t.w, t.folder)
      @MainActor func folderPill() -> NSRect? { E2EViewFrames.frame("strip.pill.\(folder.id.uuidString)", in: w) }
      // The page before the folder shown: the row scrolls to the shown pill, and 40 pages overflow it.
      let neighbor = try ctx.unwrap(t.workspace.primaryTabs.filter { $0.parent == nil && FolderLayout.folder(of: $0) == nil }.dropFirst(3).first,
                                     "the page before the folder")
      app.actions.goToTab(neighbor)
      try await ctx.waitUntil("the folder's pill in view", timeout: 3) { folderPill() != nil }
      // The strip's row (its scroll view), and the folder's pill scrolled to its middle: at the row's end it sits under the
      // top bar's buttons.
      let content = try ctx.unwrap(w.contentView, "content")
      let start = try ctx.unwrap(folderPill(), "the folder's pill")
      // The strip's row: the pills' scroll view whose frame (in the window) holds the folder's pill's line.
      @MainActor func rows(in view: NSView) -> [NSScrollView] {
        let mine = (view as? NSScrollView).flatMap { $0.superview is StripPills ? [$0] : nil } ?? []
        return mine + view.subviews.flatMap { rows(in: $0) }
      }
      let scroll = try ctx.unwrap(rows(in: content).first { row in
        let f = row.convert(row.bounds, to: nil)
        return f.minY <= start.midY && f.maxY >= start.midY && !row.isHiddenOrHasHiddenAncestor
      }, "the strip's scroll view")
      let clip = scroll.contentView
      let pillInClip = clip.convert(start, from: nil)
      let maxX = max(0, (scroll.documentView?.frame.width ?? 0) - clip.bounds.width)
      clip.setBoundsOrigin(NSPoint(x: min(maxX, max(0, pillInClip.midX - clip.bounds.width / 2)), y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntilSteady("folder pill after scroll", timeout: 3) { folderPill() }
      let f = try ctx.unwrap(folderPill(), "the folder's pill")
      await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      _ = await ctx.poll(timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) != nil }
      if E2EViewFrames.tagged("strip.drawer", in: w) != nil {
        try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      }
      ctx.capture(w, "drawer-opened")
      ctx.log("folder pill \(NSStringFromRect(f)), now \(folderPill().map(NSStringFromRect) ?? "none"), drawer \(E2EViewFrames.frame("strip.drawer", in: w).map(NSStringFromRect) ?? "none"), open \(app.sidebar.stripDropDown?.uuidString.prefix(4) ?? "nil"), command bar \(app.commandSystem?.currentLazySearchModel != nil)")
      try await ctx.waitUntil("its drawer under it", timeout: 3) {
        guard let drawer = E2EViewFrames.frame("strip.drawer", in: w), let pill = folderPill() else { return false }
        return abs(drawer.minX - pill.minX) <= 1
      }
      let before = try ctx.unwrap(folderPill(), "the pill before the scroll")
      // The strip's row scrolled sideways (its scroll view, as a wheel or a trackpad moves it): on, or back if it's at its end.
      let room = maxX - clip.bounds.minX
      let by = room > 20 ? min(120, room) : -min(120, clip.bounds.minX)
      ctx.expect(abs(by) > 20, "the row has room to scroll", "\(by)")
      clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX + by, y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntil("the pill moved", timeout: 3) { abs((folderPill()?.minX ?? before.minX) - before.minX) > 10 }
      try await ctx.waitUntil("the drawer moved with it", timeout: 3) {
        guard let drawer = E2EViewFrames.frame("strip.drawer", in: w), let pill = folderPill() else { return false }
        return abs(drawer.minX - pill.minX) <= 1
      }
      ctx.capture(w, "drawer-scrolled")

      // The strip gone (the sidebar back on the left) with the pointer on its drawer: no exit comes, and its shield goes
      // with it, so the window's pages get the pointer's moves again.
      app.pointerOnStripDrawer = true
      app.updateMouseShield()
      app.sidebarPlacement = .left
      try await ctx.waitUntil("the strip gone, its drawer's shield with it", timeout: 3) {
        E2EViewFrames.frame("strip.drawer", in: w) == nil && !app.pointerOnStripDrawer
      }
      app.sidebar.stripDropDown = nil
    }

    // Drags in and out of the drawer: a row reordered in it lands there, never on the Side label the drawer hangs across
    // (the label shows at the strip's end while a pill is dragged); a row taken up onto the strip leaves the folder at its
    // slot, a pill's size there; a pill brought down into the drawer goes in.
    s.test("sidebar at the top, drawer drags: a row reorders in its drawer (not onto the Side label under it), goes up onto the strip, and a pill comes down into it",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])], folder: ["c", "d", "e"])
      let (w, workspace, folder) = (t.w, t.workspace, t.folder)
      let (a, b) = (try t.page("a"), try t.page("b"))
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func drawer() -> NSRect? { E2EViewFrames.frame("strip.drawer", in: w) }
      @MainActor func inFolder() -> [UUID] { FolderLayout.pages(in: folder).map(\.id) }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil && FolderLayout.folder(of: $0) == nil }.map(\.id) }
      /// The strip's pills and the drawer's rows landed: no motion running on either.
      @MainActor func landed(_ step: String) async throws {
        try await self.waitViewAtRest(ctx, "\(step): the strip's pills landed", timeout: 3) {
          E2EViewFrames.tagged("strip.pill.\(a.id.uuidString)", in: w).flatMap { sequence(first: $0.view, next: \.superview).first { $0 is StripPills } }
        }
        try await self.waitViewAtRest(ctx, "\(step): the drawer's rows landed", timeout: 3) { E2EViewFrames.tagged("strip.drawer", in: w)?.view }
        try await ctx.waitUntilSteady("\(step): the drawer and the pills at rest", timeout: 3) {
          [E2EViewFrames.frame("strip.drawer", in: w), pill(a.id), inFolder().first.flatMap { pill($0) }]
        }
      }
      let f = try ctx.unwrap(pill(folder.id), "the folder's pill")
      await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      let start = inFolder()
      try await ctx.waitUntil("its rows in the drawer", timeout: 3) {
        guard let d = drawer() else { return false }
        return start.allSatisfy { id in pill(id).map { d.contains(NSPoint(x: $0.midX, y: $0.midY)) } ?? false }
      }
      try await landed("the drawer open")

      // 1. The last row up above the first: it lands first in the folder, in Main (not sent across by the label).
      let (first, last) = (try ctx.unwrap(start.first, "first"), try ctx.unwrap(start.last, "last"))
      let lastRow = try ctx.unwrap(pill(last), "the last row"), firstRow = try ctx.unwrap(pill(first), "the first row")
      let reorder = await E2EDragGesture.begin(at: NSPoint(x: lastRow.minX + 40, y: lastRow.midY), in: w)
      await reorder.move(to: NSPoint(x: lastRow.minX + 40, y: lastRow.midY + 12), duration: 0.1)
      try await ctx.waitUntil("the row is lifted, its slot in the drawer", timeout: 3) { E2EViewFrames.frame("strip.drawerSlot", in: w) != nil }
      await reorder.move(to: NSPoint(x: firstRow.minX + 40, y: firstRow.maxY - 4), duration: 0.3)
      try await ctx.waitUntil("the slot above the first row", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.drawerSlot", in: w), let row = pill(first) else { return false }
        return slot.minY >= row.maxY - 1
      }
      let label = E2EViewFrames.frame("strip.sideLabel", in: w)
      ctx.log("drawer \(drawer().map(NSStringFromRect) ?? "none"), Side label \(label.map(NSStringFromRect) ?? "none")")
      ctx.capture(w, "drawer-row-reorder")
      await reorder.release()
      let lastPage = try ctx.unwrap(workspace.tabs.first { $0.id == last }, "the last page")
      try await ctx.waitUntil("it leads the folder", timeout: 3) { inFolder() == [last] + start.dropLast() }
      ctx.expect(!lastPage.displayInSideView, "still in Main")

      // 2. That row up onto the strip, at b's leading edge: out of the folder, right before b; its slot an icon's size.
      try await landed("step 1 done")
      let row = try ctx.unwrap(pill(last), "the row, now first")
      let up = await E2EDragGesture.begin(at: NSPoint(x: row.minX + 40, y: row.midY), in: w)
      await up.move(to: NSPoint(x: row.minX + 40, y: row.midY + 12), duration: 0.1)
      try await ctx.waitUntil("lifted", timeout: 3) { E2EViewFrames.frame("strip.drawerSlot", in: w) != nil }
      let bPill = try ctx.unwrap(pill(b.id), "b's pill")
      // The gap beside a pill opens the slot across the strip's whole height (2026-12-08).
      await up.move(to: NSPoint(x: bPill.minX - 1, y: bPill.maxY - 6), duration: 0.4)
      try await ctx.waitUntil("the slot on the strip before b, an icon's size", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.dropSlot", in: w), let b = pill(b.id) else { return false }
        return slot.maxX <= b.minX + 1 && slot.width <= StripDrag.carriedWidth + 1
      }
      ctx.log("row up at b: target \(StripPillDragProbe.target), slot \(E2EViewFrames.frame("strip.dropSlot", in: w).map(NSStringFromRect) ?? "none"), b \(pill(b.id).map(NSStringFromRect) ?? "none"), drawer slot \(E2EViewFrames.frame("strip.drawerSlot", in: w).map(NSStringFromRect) ?? "none"), handed off \(StripPillDragProbe.handOffs)")
      ctx.capture(w, "drawer-row-to-strip")
      await up.release()
      ctx.log("row released: \(StripPillDragProbe.ends.suffix(1).joined()), root \(lastPage.parent == nil), filed \(lastPage.folderID != nil)")
      try await ctx.waitUntil("out of the folder, right before b", timeout: 3) {
        let o = roots(); guard let i = o.firstIndex(of: b.id) else { return false }
        return i > 0 && o[i - 1] == last && !inFolder().contains(last)
      }

      // 3. a's pill down into the drawer, above its first row: a goes into the folder.
      try await landed("step 2 done")
      let aPill = try ctx.unwrap(pill(a.id), "a's pill")
      let down = await E2EDragGesture.begin(at: NSPoint(x: aPill.minX + 20, y: aPill.midY), in: w)
      await down.move(to: NSPoint(x: aPill.minX + 34, y: aPill.midY), duration: 0.1)
      try await ctx.waitUntil("a is lifted", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      var top = try ctx.unwrap(inFolder().first.flatMap { pill($0) }, "the drawer's first row")
      // Along the strip to above the drawer, then down into it. The drawer follows its pill along the strip, which the
      // lifted pill's slot moves: aim at the row where it is once the pointer is above it.
      await down.move(to: NSPoint(x: top.minX + 40, y: aPill.midY), duration: 0.3)
      for _ in 0..<3 {
        top = try ctx.unwrap(inFolder().first.flatMap { pill($0) }, "the drawer's first row")
        await down.move(to: NSPoint(x: top.minX + 40, y: aPill.midY), duration: 0.08)
      }
      await down.move(to: NSPoint(x: top.minX + 40, y: top.maxY - 4), duration: 0.3)
      // Leaving the strip closes the slot the pill had there and the drawer follows its pill again: aim at the row where
      // it is now.
      for _ in 0..<3 {
        top = try ctx.unwrap(inFolder().first.flatMap { pill($0) }, "the drawer's first row")
        await down.move(to: NSPoint(x: top.minX + 40, y: top.maxY - 4), duration: 0.08)
      }
      try await ctx.waitUntil("the slot in the drawer, above its first row", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.drawerSlot", in: w), let row = inFolder().first.flatMap({ pill($0) }) else { return false }
        return slot.minY >= row.maxY - 1
      }
      await down.release()
      try await ctx.waitUntil("a in the folder, first", timeout: 3) { inFolder().first == a.id }
      t.app.sidebar.stripDropDown = nil
    }

    // A dragged pill held still on the open drawer's edge, where the drawer would no longer be had the pill's slot on the
    // strip closed: the pills would close up, the drawer hung from its folder's pill would move out from under the still
    // pointer, and the drop would miss. On the drawer, the strip keeps the pill's room, undrawn, so nothing there moves.
    s.test("sidebar at the top, drawer drags: a pill held still on the drawer's edge keeps the drawer under it and drops there",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])], folder: ["c", "d", "e"])
      let (w, folder) = (t.w, t.folder)
      let (a, b) = (try t.page("a"), try t.page("b"))
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func inFolder() -> [UUID] { FolderLayout.pages(in: folder).map(\.id) }
      @MainActor func drawer() -> NSRect? { E2EViewFrames.frame("strip.drawer", in: w) }
      let f = try ctx.unwrap(pill(folder.id), "the folder's pill")
      await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      try await ctx.waitUntil("the drawer is open", timeout: 3) { drawer() != nil && inFolder().first.flatMap { pill($0) } != nil }
      await ctx.sleep(0.3)

      let aPill = try ctx.unwrap(pill(a.id), "a's pill")
      let down = await E2EDragGesture.begin(at: NSPoint(x: aPill.minX + 20, y: aPill.midY), in: w)
      await down.move(to: NSPoint(x: aPill.minX + 34, y: aPill.midY), duration: 0.1)
      try await ctx.waitUntil("a is lifted", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      // The drawer's place, its folder's pill and a's room on the strip, before the pointer goes onto the drawer.
      let open = try ctx.unwrap(drawer(), "the drawer with a's slot open")
      let folderOpen = try ctx.unwrap(pill(folder.id), "the folder's pill with a's slot open")
      let room = try ctx.unwrap(E2EViewFrames.frame("strip.dropSlot", in: w), "a's slot on the strip").width
      let firstRow = try ctx.unwrap(inFolder().first.flatMap { pill($0) }, "the drawer's first row")
      // Drawn: the slot, and every view it's in, not faded out (the anchor is a probe inside the slot, never faded itself).
      @MainActor func stripSlotDrawn() -> Bool {
        var view = E2EViewFrames.tagged("strip.dropSlot", in: w)?.view
        if view == nil { return false }
        while let v = view {
          if v.alphaValue == 0 { return false }
          view = v.superview
        }
        return true
      }
      // Down from the folder's pill into its drawer, on the pill's leading side: off the pill, its trailing half is the
      // place after the folder, where the slot may go on the strip's last move and move the folder along.
      let down1 = folderOpen.minX + folderOpen.width * 0.35
      await down.move(to: NSPoint(x: down1, y: aPill.midY), duration: 0.2)
      await down.move(to: NSPoint(x: down1, y: firstRow.midY), duration: 0.2)
      try await ctx.waitUntil("a's slot in the drawer, none drawn on the strip", timeout: 3) {
        E2EViewFrames.frame("strip.drawerSlot", in: w) != nil && !stripSlotDrawn()
      }
      await ctx.sleep(0.4)
      let folderOnDrawer = try ctx.unwrap(pill(folder.id), "the folder's pill with the pointer on the drawer")
      ctx.log("drawer \(NSStringFromRect(open)), its pill \(NSStringFromRect(folderOpen)) -> \(NSStringFromRect(folderOnDrawer)), a's room \(room)")
      ctx.expect(abs(folderOnDrawer.minX - folderOpen.minX) < 2, "the folder's pill stays put with the pointer on the drawer",
                 "\(folderOpen.minX) -> \(folderOnDrawer.minX)")
      ctx.expect(E2EViewFrames.frame("strip.dropSlot", in: w).map { abs($0.width - room) < 2 } == true,
                 "the strip keeps a's room", "\(E2EViewFrames.frame("strip.dropSlot", in: w).map(NSStringFromRect) ?? "none")")
      // Closing a's room would slide the folder's pill, and the drawer with it, left by that much: its second place.
      let closed = open.offsetBy(dx: -room, dy: 0)
      // Back up onto the strip, at b's trailing edge: the slot shows there, before the folder's pill, and the drawer is
      // where it was.
      let bPill = try ctx.unwrap(pill(b.id), "b's pill")
      await down.move(to: NSPoint(x: open.midX, y: bPill.midY), duration: 0.2)
      await down.move(to: NSPoint(x: bPill.minX + bPill.width * 0.85, y: bPill.midY), duration: 0.3)
      try await ctx.waitUntil("a's slot on the strip again", timeout: 3) { stripSlotDrawn() }
      await ctx.sleep(0.3)
      ctx.expect(drawer().map { abs($0.minX - open.minX) < 2 } == true, "the drawer back at its first place",
                 "\(drawer().map(NSStringFromRect) ?? "none") against \(NSStringFromRect(open))")
      // Where the drawer is at its first place and not at its second: the pointer goes there and stays.
      let x = closed.minX < open.minX ? (closed.maxX + open.maxX) / 2 : (open.minX + closed.minX) / 2
      let row = try ctx.unwrap(inFolder().first.flatMap { pill($0) }, "the drawer's first row")
      let spot = NSPoint(x: x, y: row.midY)
      await down.move(to: spot, duration: 0.2)
      await ctx.sleep(0.3)
      var targets: [String] = [], places: [String] = []
      for _ in 0..<50 {
        let target = StripPillDragProbe.target, place = drawer().map { "\(Int($0.minX))" } ?? "-"
        if targets.last != target { targets.append(target) }
        if places.last != place { places.append(place) }
        await ctx.sleep(0.02)
      }
      ctx.log("held at \(NSStringFromPoint(spot)): targets \(targets), drawer at \(places)")
      ctx.expect(targets.count == 1 && places.count == 1, "one target and one drawer place under the still pointer",
                 "targets \(targets), drawer at \(places)")
      ctx.expect(E2EViewFrames.frame("strip.drawerSlot", in: w) != nil, "the slot shows in the drawer")
      await down.release()
      try await ctx.waitUntil("a in the folder, first", timeout: 3) { inFolder().first == a.id }
      t.app.sidebar.stripDropDown = nil
    }

    // With a folder's drawer open and the strip's + over the drawer's width (the folder last in a full row), a page
    // carried onto + shows its slot where the page will be, drawn, as with no drawer: + is a place, not the way down to
    // the drawer, where the strip keeps the room undrawn (`StripDrag.keepsStripRoom`).
    s.test("sidebar at the top, drawer drags: with the drawer open, a page carried onto + over the drawer's width shows its slot where the page will be",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      // Enough pages that the folder's pill is narrow, and + (past the drop areas a lift brings) within the drawer's reach.
      let names = (1...18).map { "p\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) } + [("c", []), ("d", [])], folder: ["c", "d"])
      let (w, folder, workspace) = (t.w, t.folder, t.workspace)
      let (p1, p2) = (try t.page("p1"), try t.page("p2"))
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func drawer() -> NSRect? { E2EViewFrames.frame("strip.drawer", in: w) }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil }.map(\.id) }
      // Drawn: the slot, and every view it's in, not faded out.
      @MainActor func stripSlotDrawn() -> Bool {
        var view = E2EViewFrames.tagged("strip.dropSlot", in: w)?.view
        if view == nil { return false }
        while let v = view {
          if v.alphaValue == 0 { return false }
          view = v.superview
        }
        return true
      }
      let f = try ctx.unwrap(pill(folder.id), "the folder's pill")
      await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      try await ctx.waitUntil("the drawer is open", timeout: 3) { drawer() != nil }
      await ctx.sleep(0.3)
      let from = try ctx.unwrap(pill(p1.id), "p1's pill")
      let drag = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
      await drag.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("p1 is lifted", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      try await self.windowAtRest(ctx, "strip after lift", in: w)
      let open = try ctx.unwrap(drawer(), "the drawer, p1 lifted")
      // The row lays itself out again as the page crosses it: + is aimed at where it is, as a hand follows it.
      var plus = try ctx.unwrap(E2EViewFrames.frame("strip.newPage", in: w), "the strip's +")
      try ctx.require(plus.midX >= open.minX - StripDrag.drawerSlack && plus.midX <= open.maxX + StripDrag.drawerSlack,
                      "+ over the drawer's width", "+ \(NSStringFromRect(plus)), drawer \(NSStringFromRect(open))")
      for _ in 0..<4 where !StripFeedbackProbe.createLit {
        plus = try ctx.unwrap(E2EViewFrames.frame("strip.newPage", in: w), "the strip's +")
        await drag.move(to: NSPoint(x: plus.midX, y: plus.midY), duration: 0.3)
        _ = await ctx.poll(timeout: 0.4) { StripFeedbackProbe.createLit }
      }
      try await ctx.waitUntil("+ lit under the carried page", timeout: 1) { StripFeedbackProbe.createLit }
      try await ctx.waitUntil("p1's slot drawn first in Main, before p2", timeout: 3) {
        guard stripSlotDrawn(), let slot = E2EViewFrames.frame("strip.dropSlot", in: w), let p2Now = pill(p2.id) else { return false }
        return slot.maxX <= p2Now.minX + 1
      }
      ctx.expect(drawer().map { abs($0.minX - open.minX) < 2 } == true, "the drawer stays put with the pointer on +",
                 "\(drawer().map(NSStringFromRect) ?? "none") against \(NSStringFromRect(open))")
      await drag.release()
      try await ctx.waitUntil("p1 is Main's first page", timeout: 3) { roots().first == p1.id }
      t.app.sidebar.stripDropDown = nil
    }

    // A pair's side half pulled out leaves its pill (the main page) where it is; with the row scrolled, a pill lands where
    // its slot shows among the pills in view.
    s.test("sidebar at the top, pairs and a scrolled row: a pair's side half leaves its pill where it is; with the row scrolled a pill lands where its slot shows",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let names = (1...60).map { "p\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (p2, p3) = (try t.page("p2"), try t.page("p3"))
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil }.map(\.id) }
      try ctx.require(app.actions.attach(p3, to: p2), "p3 paired with p2")
      // Shown, the pair's pill is wide, its two halves side by side.
      app.actions.goToTab(p2)
      try await ctx.waitUntil("one wide pill for the pair", timeout: 3) { pill(p3.id) == nil && (pill(p2.id)?.width ?? 0) > 100 }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("pair pill", timeout: 3) { pill(p2.id) }

      // 1. The pair's pill pulled by its side half: p2's pill stays; let go further along, p3 leaves the pair.
      let pair = try ctx.unwrap(pill(p2.id), "the pair's pill")
      let side = await E2EDragGesture.begin(at: NSPoint(x: pair.maxX - 12, y: pair.midY), in: w)
      await side.move(to: NSPoint(x: pair.maxX + 2, y: pair.midY), duration: 0.1)
      try await ctx.waitUntil("the side half lifted", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      ctx.expect((pill(p2.id)?.width ?? 0) > 30, "p2's pill stays in the row", pill(p2.id).map(NSStringFromRect) ?? "none")
      ctx.capture(w, "pair-side-half")
      await side.move(to: NSPoint(x: pair.maxX + 200, y: pair.midY), duration: 0.3)
      try await self.sidebarAtRest(ctx, in: w)
      await side.release()
      try await ctx.waitUntil("p3 out of the pair", timeout: 3) { workspace.attachedSide(of: p2) == nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("p2 pill after unpair", timeout: 3) { pill(p2.id) }

      // 2. The row scrolled to its middle: a pill dragged to the leading edge of the pill two along lands right before it.
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func rows(in view: NSView) -> [NSScrollView] {
        let mine = (view as? NSScrollView).flatMap { $0.superview is StripPills ? [$0] : nil } ?? []
        return mine + view.subviews.flatMap { rows(in: $0) }
      }
      let anyPill = try ctx.unwrap(pill(p2.id), "a pill")
      let scroll = try ctx.unwrap(rows(in: content).first { row in
        let f = row.convert(row.bounds, to: nil)
        return f.minY <= anyPill.midY && f.maxY >= anyPill.midY && !row.isHiddenOrHasHiddenAncestor
      }, "the strip's scroll view")
      let clip = scroll.contentView
      let maxX = max(0, (scroll.documentView?.frame.width ?? 0) - clip.bounds.width)
      ctx.expect(maxX > 100, "the row scrolls", "\(maxX)")
      clip.setBoundsOrigin(NSPoint(x: (maxX / 2).rounded(), y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await self.sidebarAtRest(ctx, "scrolled strip", in: w)
      let shown = scroll.convert(scroll.bounds, to: nil)
      let inView = roots().filter { id in pill(id).map { shown.insetBy(dx: 40, dy: 0).contains(NSPoint(x: $0.midX, y: $0.midY)) } ?? false }
      try ctx.require(inView.count >= 4, "pills in view", "\(inView.count)")
      let (mover, target) = (inView[0], inView[2])
      let from = try ctx.unwrap(pill(mover), "the moved pill")
      let move = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 16, y: from.midY), in: w)
      await move.move(to: NSPoint(x: from.minX + 30, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("lifted", timeout: 3) { E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      let to = try await ctx.waitUntilSteady("the pill two along", timeout: 3) { pill(target) }
      await move.move(to: NSPoint(x: to.minX + 6, y: to.midY), duration: 0.3)
      try await ctx.waitUntil("the slot right before it", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.dropSlot", in: w), let t = pill(target) else { return false }
        return slot.maxX <= t.minX + 1 && slot.minX >= shown.minX - 1
      }
      ctx.capture(w, "scrolled-row-drag")
      await move.release()
      try await ctx.waitUntil("it lands right before that pill", timeout: 3) {
        let o = roots(); guard let i = o.firstIndex(of: target) else { return false }
        return i > 0 && o[i - 1] == mover
      }
    }

    // The column's edge scroll for the strip's own rows (`DragEdgeScroll.Tracker`): a pill held at the row's end, or a row
    // at its drawer's bottom, scrolls it once the pointer has stayed there a moment; a pointer the zone came under
    // without moving waits for a move first; nothing is held lit while it scrolls; a release lands among what came
    // into view.
    s.test("sidebar at the top, edge scroll: a pill held at the row's end scrolls it after the column's wait (a still pointer the zone came under waits for a move), lights no hold meanwhile, and lands among the pills that came into view; a drawer's rows scroll the same way",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      let names = (1...60).map { "p\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [], inPlace: true, folderAt: Array(0..<16))
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil && FolderLayout.folder(of: $0) == nil }.map(\.id) }
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func rows(in view: NSView) -> [NSScrollView] {
        let mine = (view as? NSScrollView).flatMap { $0.superview is StripPills ? [$0] : nil } ?? []
        return mine + view.subviews.flatMap { rows(in: $0) }
      }
      let scroll = try ctx.unwrap(rows(in: content).first { !$0.isHiddenOrHasHiddenAncestor }, "the strip's scroll view")
      let clip = scroll.contentView
      clip.setBoundsOrigin(NSPoint(x: 0, y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await self.sidebarAtRest(ctx, "scroll at origin", in: w)
      let shown = scroll.convert(scroll.bounds, to: nil)
      try ctx.require((scroll.documentView?.frame.width ?? 0) - clip.bounds.width > 600, "the row overflows")

      // 1. The pill that lies across the row's end zone, picked up there: the zone came under a pointer that hasn't
      // moved in it, so nothing scrolls however long it's held.
      var pressX = shown.maxX - 14
      var edgePill: (id: UUID, frame: NSRect)?
      for _ in 0..<6 where edgePill == nil {
        let x = pressX
        edgePill = roots().compactMap { id in pill(id).map { (id: id, frame: $0) } }.first { $0.frame.minX + 2 < x && x < $0.frame.maxX - 2 }
        if edgePill == nil { pressX -= 4 }
      }
      let mover = try ctx.unwrap(edgePill, "a pill across the row's end")
      let before = roots()
      let oldIndex = try ctx.unwrap(before.firstIndex(of: mover.id), "its place")
      StripFeedbackProbe.edgeScrolled = 0
      let held = await E2EDragGesture.begin(at: NSPoint(x: pressX, y: mover.frame.midY), in: w)
      await held.move(to: NSPoint(x: pressX + 12, y: mover.frame.midY), duration: 0.1)
      try await ctx.waitUntil("lifted in the row's end zone", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
      await held.hover(0.6)
      ctx.expect(StripFeedbackProbe.edgeScrolled == 0 && clip.bounds.minX < 0.5, "a still pointer the zone came under scrolls nothing",
                 "scrolled \(StripFeedbackProbe.edgeScrolled)")
      // 2. Moved in the zone, past the column's 3 pt from where it was when the zone came under it: the wait starts;
      // nothing scrolls before it's over, then the row scrolls under the still pointer.
      await held.move(to: NSPoint(x: pressX + 4, y: mover.frame.midY), duration: 0.03)
      await held.hover(0.1)
      ctx.expect(StripFeedbackProbe.edgeScrolled == 0, "no scroll before the wait is over", "scrolled \(StripFeedbackProbe.edgeScrolled)")
      try await ctx.waitUntil("the row scrolls under the held pill", timeout: 3) { StripFeedbackProbe.edgeScrolled > 0 && clip.bounds.minX > 1 }
      // 3. While it scrolls, pills' middles go by under the pointer: none is held lit.
      var litWhileScrolling = false
      for _ in 0..<16 {
        await held.hover(0.05)
        if StripPillDragProbe.holdReady { litWhileScrolling = true }
      }
      ctx.expect(!litWhileScrolling, "no pill is held lit while the row scrolls")
      // (The lift's drop areas pushed the pills along by their width: scrolled past that, and a few pills more, the
      // pointer is over pills that lay past the row's end.)
      try await ctx.waitUntil("pills past the end came into view", timeout: 8) { clip.bounds.minX > 320 }
      ctx.capture(w, "edge-scroll-row")
      await held.release()
      try await ctx.waitUntil("it lands among the pills that came into view", timeout: 3) {
        (roots().firstIndex(of: mover.id) ?? 0) > oldIndex
      }
      ctx.log("row: scrolled \(Int(StripFeedbackProbe.edgeScrolled)) pt, \(oldIndex) -> \(roots().firstIndex(of: mover.id) ?? -1)")

      // 4. The folder's drawer, its rows running past its bottom: a row held on its bottom edge scrolls them after the
      // same wait, and lands among the rows that came into view.
      clip.setBoundsOrigin(NSPoint(x: 0, y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await self.sidebarAtRest(ctx, "scroll at origin", in: w)
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("the folder's drawer", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) != nil }
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      try await ctx.waitUntilSteady("drawer frame", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) }
      let drawer = try ctx.unwrap(E2EViewFrames.frame("strip.drawer", in: w), "the drawer")
      let inFolder = FolderLayout.pages(in: folder)
      let second = try ctx.unwrap(inFolder.dropFirst().first, "the folder's second page")
      let secondRow = try ctx.unwrap(pill(second.id), "its row")
      let visibleRows = inFolder.filter { page in pill(page.id).map { drawer.contains(NSPoint(x: $0.midX, y: $0.midY)) } ?? false }.count
      try ctx.require(visibleRows < inFolder.count, "the drawer's rows run past its bottom", "\(visibleRows) of \(inFolder.count)")
      StripFeedbackProbe.edgeScrolled = 0
      let rowDrag = await E2EDragGesture.begin(at: NSPoint(x: secondRow.minX + 40, y: secondRow.midY), in: w)
      await rowDrag.move(to: NSPoint(x: secondRow.minX + 40, y: secondRow.midY - 12), duration: 0.1)
      try await ctx.waitUntil("the row is lifted", timeout: 3) { E2EViewFrames.frame("strip.drawerSlot", in: w) != nil }
      await rowDrag.move(to: NSPoint(x: secondRow.minX + 40, y: drawer.minY + 8), duration: 0.3)
      await rowDrag.hover(0.1)
      ctx.expect(StripFeedbackProbe.edgeScrolled == 0, "the drawer scrolls nothing before the wait is over", "scrolled \(StripFeedbackProbe.edgeScrolled)")
      try await ctx.waitUntil("the drawer's rows scroll under the held row", timeout: 3) { StripFeedbackProbe.edgeScrolled > 60 }
      ctx.capture(w, "edge-scroll-drawer")
      await rowDrag.release()
      try await ctx.waitUntil("it lands among the rows that came into view", timeout: 3) {
        (FolderLayout.pages(in: folder).firstIndex { $0 === second } ?? 0) >= visibleRows - 1
      }
      ctx.log("drawer: scrolled \(Int(StripFeedbackProbe.edgeScrolled)) pt, second page now at \(FolderLayout.pages(in: folder).firstIndex { $0 === second } ?? -1) of \(visibleRows) rows in view")
      app.sidebar.stripDropDown = nil
    }

    // A divider by its heading, as the column's divider row drags (`DividerRow`): in its folder, into another folder,
    // out to Main and to the Pinned section (where it becomes a folder), each one Undo; one without pages is no drag.
    s.test("sidebar at the top, dividers: a divider drags by its heading at 10 pt with its pages, within its folder, into another folder and out to Main and the Pinned section as a folder, each undone in one step; an empty divider lifts nothing",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e", "f", "g"].map { ($0, []) }, folder: ["c", "d", "e", "f"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, c, e, f, g) = (try t.page("a"), try t.page("c"), try t.page("e"), try t.page("f"), try t.page("g"))
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func undo() { app.commandSystem?.env.run(.undoLastAction, keyboardShortcut: true) }
      let notes = try ctx.unwrap(app.actions.createDivider(with: [e, f], in: folder), "a divider of e and f")
      app.actions.renameDivider(notes, as: "Notes")
      let empty = app.actions.createDivider(in: folder)
      let other = try ctx.unwrap(app.actions.createFolder(in: workspace), "a second folder")
      other.name = "Other"
      app.actions.move([g], into: other)
      app.sidebar.renamingFolderItemID = nil
      let content = try ctx.unwrap(w.contentView, "content")
      /// The heading of `divider` in the open drawer or ☰'s list, in the window.
      @MainActor func heading(_ divider: PageDivider) -> NSRect? {
        views(StripPagesList.DividerHeader.self, in: content).first { $0.divider === divider && $0.alphaValue > 0 && !$0.isHiddenOrHasHiddenAncestor }
          .map { $0.convert($0.bounds, to: nil) }.flatMap { $0.height > 1 ? $0 : nil }
      }
      @MainActor func openDrawer() async throws {
        app.sidebar.stripDropDown = folder.id
        try await ctx.waitUntil("the folder's drawer with the divider's heading", timeout: 3) {
          E2EViewFrames.frame("strip.drawer", in: w) != nil && heading(notes) != nil
        }
        try await self.taggedAtRest(ctx, "strip.drawer", in: w)
        try await ctx.waitUntilSteady("divider heading", timeout: 3) { heading(notes) }
      }
      @MainActor func liftHeading() async throws -> E2EDragGesture {
        let h = try ctx.unwrap(heading(notes), "the divider's heading")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: h.minX + 30, y: h.midY), in: w)
        await gesture.move(to: NSPoint(x: h.minX + 30, y: h.midY + 12), duration: 0.1)
        try await ctx.waitUntil("the divider is lifted", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
        return gesture
      }
      let start = FolderLayout.pages(in: folder).map(\.id)
      try ctx.require(FolderLayout.pages(under: notes).map(\.id) == [e.id, f.id], "e and f under the divider")
      try await openDrawer()

      // 1. 6 pt and 9 pt lift nothing; 10 pt lifts the divider with its pages: their rows leave the drawer, one slot
      // standing for them, and the carried icon counts them. Let go above the folder's first row, the divider leads the
      // folder, the same divider with the same pages; one Undo puts it back.
      let h = try ctx.unwrap(heading(notes), "the divider's heading")
      let within = await E2EDragGesture.begin(at: NSPoint(x: h.minX + 30, y: h.midY), in: w)
      await within.move(to: NSPoint(x: h.minX + 30, y: h.midY + 6), duration: 0.08)
      await ctx.sleep(0.1)
      ctx.expect(E2EViewFrames.frame("strip.draggedPill", in: w) == nil, "6 pt lifts nothing")
      await within.move(to: NSPoint(x: h.minX + 30, y: h.midY + 9), duration: 0.05)
      await ctx.sleep(0.1)
      ctx.expect(E2EViewFrames.frame("strip.draggedPill", in: w) == nil, "9 pt lifts nothing")
      await within.move(to: NSPoint(x: h.minX + 30, y: h.midY + 10), duration: 0.03)
      try await ctx.waitUntil("10 pt lifts the divider", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
      try await ctx.waitUntil("its pages' rows and its heading leave the drawer", timeout: 3) {
        pill(e.id) == nil && pill(f.id) == nil && heading(notes) == nil
      }
      ctx.expectEqual(E2EViewFrames.frame("strip.draggedCount", in: w) == nil ? 0 : StripFeedbackProbe.carriedCount, 2,
                      "the carried divider counts its two pages")
      let cRow = try ctx.unwrap(pill(c.id), "the folder's first row")
      await within.move(to: NSPoint(x: cRow.minX + 40, y: cRow.maxY - 4), duration: 0.3)
      try await ctx.waitUntil("the slot above the first row", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.drawerSlot", in: w), let row = pill(c.id) else { return false }
        return slot.minY >= row.maxY - 1
      }
      ctx.capture(w, "divider-in-folder")
      await within.release()
      try await ctx.waitUntil("the divider leads its folder", timeout: 3) { FolderLayout.pages(in: folder).first?.id == e.id }
      ctx.expect(folder.divider(withID: notes.id) === notes && FolderLayout.pages(under: notes).map(\.id) == [e.id, f.id],
                 "the same divider, with its pages")
      undo()
      try await ctx.waitUntil("one Undo puts it back", timeout: 3) { FolderLayout.pages(in: folder).map(\.id) == start }

      // 2. Onto the other folder's pill: the divider is that folder's, with its pages; one Undo brings it back.
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      try await ctx.waitUntilSteady("divider heading for step 2", timeout: 3) { heading(notes) }
      let across = try await liftHeading()
      let otherPill = try ctx.unwrap(pill(other.id), "the other folder's pill")
      await across.move(to: NSPoint(x: otherPill.midX, y: otherPill.midY), duration: 0.4)
      try await ctx.waitUntil("the other folder takes it", timeout: 3) { StripPillDragProbe.target.hasPrefix("folder") }
      await across.release(hold: 0.05)
      try await ctx.waitUntil("the divider is the other folder's", timeout: 3) { notes.folder === other }
      ctx.expect(FolderLayout.pages(under: notes).map(\.id) == [e.id, f.id] && FolderLayout.folder(of: e) === other,
                 "its pages went with it")
      undo()
      try await ctx.waitUntil("one Undo brings it back", timeout: 3) { notes.folder === folder && FolderLayout.pages(in: folder).map(\.id) == start }

      // 3. Out to Main, at a's leading edge: it becomes a folder there, with its name and pages, not pinned; one Undo.
      app.sidebar.stripDropDown = nil
      try await ctx.waitUntil("drawer closed", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) == nil }
      try await openDrawer()
      let out = try await liftHeading()
      let aPill = try ctx.unwrap(pill(a.id), "a's pill")
      await out.move(to: NSPoint(x: aPill.minX + 6, y: aPill.midY), duration: 0.4)
      try await ctx.waitUntil("a slot on the strip", timeout: 3) { StripPillDragProbe.target.hasPrefix("gap") && E2EViewFrames.frame("strip.dropSlot", in: w) != nil }
      ctx.capture(w, "divider-to-main")
      await out.release()
      try await ctx.waitUntil("a folder of its pages in Main", timeout: 3) {
        guard let made = FolderLayout.folder(of: e) else { return false }
        return made !== folder && FolderLayout.folder(of: f) === made
      }
      let made = try ctx.unwrap(FolderLayout.folder(of: e), "the folder it became")
      ctx.expect(made.name == "Notes" && !PinnedSection.isPinned(made) && folder.divider(withID: notes.id) == nil,
                 "with the divider's name, not pinned, and gone from its old folder", "name \(made.name), pinned \(PinnedSection.isPinned(made))")
      undo()
      try await ctx.waitUntil("one Undo makes it a divider again", timeout: 3) {
        FolderLayout.folder(of: e) === folder && FolderLayout.pages(in: folder).map(\.id) == start
      }

      // 4. Out to the Pinned section, at a's pinned icon: a pinned folder.
      let again = try ctx.unwrap(FolderLayout.divider(of: e), "the divider, back")
      app.actions.togglePin(a, notify: false)
      app.sidebar.stripDropDown = nil
      try await ctx.waitUntil("drawer closed before step 4", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) == nil }
      try await self.sidebarAtRest(ctx, in: w)
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("the drawer again", timeout: 3) {
        E2EViewFrames.frame("strip.drawer", in: w) != nil && heading(again) != nil
      }
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      try await ctx.waitUntilSteady("divider heading for step 4", timeout: 3) { heading(again) }
      let h4 = try ctx.unwrap(heading(again), "the divider's heading")
      let pinOut = await E2EDragGesture.begin(at: NSPoint(x: h4.minX + 30, y: h4.midY), in: w)
      await pinOut.move(to: NSPoint(x: h4.minX + 30, y: h4.midY + 12), duration: 0.1)
      try await ctx.waitUntil("lifted", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
      let aIcon = try ctx.unwrap(pill(a.id), "a's pinned icon")
      await pinOut.move(to: NSPoint(x: aIcon.minX + 4, y: aIcon.midY), duration: 0.4)
      try await ctx.waitUntil("a slot in the Pinned section", timeout: 3) { StripPillDragProbe.slotInPinned }
      await pinOut.release()
      try await ctx.waitUntil("a pinned folder of its pages", timeout: 3) {
        guard let made = FolderLayout.folder(of: e) else { return false }
        return made !== folder && PinnedSection.isPinned(made)
      }
      undo()
      try await ctx.waitUntil("undone", timeout: 3) { FolderLayout.folder(of: e) === folder }

      // 5. ☰'s list: a divider without pages lifts nothing (the column picks up none); a folder's heading lifts the
      // folder, which lands among the pills where its slot shows, and the list closes.
      ctx.expect(!StripPickup.lifts(.divider(empty)) && (FolderLayout.divider(of: e).map { StripPickup.lifts(.divider($0)) } ?? false),
                 "only a divider with pages is picked up")
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { E2EViewFrames.frame("strip.allPages.list", in: w) != nil }
      try await self.taggedAtRest(ctx, "strip.allPages.list", in: w)
      try await ctx.waitUntilSteady("all-pages list", timeout: 3) { E2EViewFrames.frame("strip.allPages.list", in: w) }
      if let emptyHeading = heading(empty) {
        let nothing = await E2EDragGesture.begin(at: NSPoint(x: emptyHeading.minX + 30, y: emptyHeading.midY), in: w)
        await nothing.move(to: NSPoint(x: emptyHeading.minX + 60, y: emptyHeading.midY + 24), duration: 0.15)
        await ctx.sleep(0.2)
        ctx.expect(E2EViewFrames.frame("strip.draggedPill", in: w) == nil, "an empty divider's heading lifts nothing")
        await nothing.release()
        try await ctx.waitUntil("☰'s list still open", timeout: 3) { E2EViewFrames.frame("strip.allPages.list", in: w) != nil }
      } else {
        ctx.log("☰'s list shows no heading for the empty divider")
      }
      let folderHeading = try ctx.unwrap(views(StripPagesList.FolderHeader.self, in: content).first { $0.folder === other }
        .map { $0.convert($0.bounds, to: nil) }, "the other folder's heading in ☰'s list")
      let lift = await E2EDragGesture.begin(at: NSPoint(x: folderHeading.minX + 40, y: folderHeading.midY), in: w)
      await lift.move(to: NSPoint(x: folderHeading.minX + 26, y: folderHeading.midY), duration: 0.1)
      try await ctx.waitUntil("the folder is lifted by its heading", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
      let bPill = try ctx.unwrap(pill(try t.page("b").id), "b's pill")
      await lift.move(to: NSPoint(x: bPill.minX + 6, y: bPill.midY), duration: 0.4)
      try await ctx.waitUntil("a slot among the pills", timeout: 3) { StripPillDragProbe.target.hasPrefix("gap") }
      await lift.release()
      try await ctx.waitUntil("the list closed", timeout: 3) { E2EViewFrames.frame("strip.allPages.list", in: w) == nil && app.sidebar.stripDropDown == nil }
      let order = SidebarStripItems.items(for: workspace).map(\.id)
      let bAt = order.firstIndex(of: try t.page("b").id), otherAt = order.firstIndex(of: other.id)
      ctx.expect(bAt != nil && otherAt.map { $0 + 1 == bAt! } ?? false, "the folder lands right before b", "\(order.map { $0.uuidString.prefix(4) })")
      ctx.expect(FolderLayout.pages(in: other).map(\.id) == [g.id], "with its page")
    }

    // What the drag carries and where it shows, as the column's: the selection travels as one, a pair's side half comes
    // out of a drawer's row, and a folder without pages says "Drop pages here".
    s.test("sidebar at the top, carried pages: the selected pages leave the row and travel with the lifted one, its pill counting them; a pair's side half drags out of a drawer's row; an empty folder's drawer shows its drop area, lit under a dragged pill; a subpage's slot shows one indent in",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e", "f", "g"].map { ($0, []) } + [("h", ["h1", "h2"])], folder: ["e", "f"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, b, c, d, e, g) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"), try t.page("e"), try t.page("g"))
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil && FolderLayout.folder(of: $0) == nil }.map(\.id) }
      ctx.onCleanup { workspace.liveState.selection = [] }

      // 1. b and c selected, b lifted: c's pill leaves the row too (one slot for both), the carried pill counts two, and
      // let go after d both land there in their order, still selected.
      workspace.liveState.selection = [b, c]
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b pill", timeout: 3) { pill(b.id) }
      let bPill = try ctx.unwrap(pill(b.id), "b's pill")
      let both = await E2EDragGesture.begin(at: NSPoint(x: bPill.minX + 20, y: bPill.midY), in: w)
      await both.move(to: NSPoint(x: bPill.minX + 34, y: bPill.midY), duration: 0.1)
      try await ctx.waitUntil("b is lifted", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
      // (b's own id is the carried pill's now; c's has no pill while it's carried.)
      try await ctx.waitUntil("c's pill leaves the row with it", timeout: 3) { pill(c.id) == nil }
      ctx.expectEqual(E2EViewFrames.frame("strip.draggedCount", in: w) == nil ? 0 : StripFeedbackProbe.carriedCount, 2,
                      "the carried pill counts the two pages")
      ctx.capture(w, "carried-selection")
      let dPill = try ctx.unwrap(pill(d.id), "d's pill")
      await both.move(to: NSPoint(x: dPill.maxX + 1, y: dPill.midY), duration: 0.025, hz: 20)
      try await ctx.waitUntil("the slot after d", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.dropSlot", in: w), let d = pill(d.id) else { return false }
        return slot.minX >= d.maxX - 1
      }
      await both.release()
      try await ctx.waitUntil("b then c right after d", timeout: 3) {
        let o = roots(); guard let i = o.firstIndex(of: d.id) else { return false }
        return o.indices.contains(i + 2) && o[i + 1] == b.id && o[i + 2] == c.id
      }
      ctx.expect(workspace.liveState.selection.map(\.id) == [b.id, c.id], "the selection stays as it was")
      ctx.expect(E2EViewFrames.frame("strip.draggedCount", in: w) == nil, "no count after the drop")
      workspace.liveState.selection = []

      // 2. g paired beside e, a page in the folder: e's row in the drawer shows both halves; pulled by its right half the
      // side page comes out (e's row stays), and let go on the strip it's out of the pair.
      try ctx.require(app.actions.attach(g, to: e), "g paired with e")
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("e's row in the drawer", timeout: 3) {
        guard let row = pill(e.id), let drawer = E2EViewFrames.frame("strip.drawer", in: w) else { return false }
        return drawer.contains(NSPoint(x: row.midX, y: row.midY))
      }
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      try await ctx.waitUntilSteady("e row", timeout: 3) { pill(e.id) }
      let eRow = try ctx.unwrap(pill(e.id), "e's row")
      let side = await E2EDragGesture.begin(at: NSPoint(x: eRow.maxX - 30, y: eRow.midY), in: w)
      await side.move(to: NSPoint(x: eRow.maxX - 30, y: eRow.midY + 12), duration: 0.1)
      try await ctx.waitUntil("the side half is lifted", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
      let carriedSide = (E2EViewFrames.taggedView("strip.draggedPill", in: w)?.superview as? StripPill)?.entry?.id
      ctx.expectEqual(carriedSide, g.id, "the right half carries the side page")
      ctx.expect(pill(e.id) != nil, "e's row stays in the drawer")
      let aPill = try ctx.unwrap(pill(a.id), "a's pill")
      await side.move(to: NSPoint(x: aPill.minX + 6, y: aPill.midY), duration: 0.4)
      try await ctx.waitUntil("a slot on the strip", timeout: 3) { StripPillDragProbe.target.hasPrefix("gap") }
      ctx.capture(w, "drawer-pair-side-half")
      await side.release()
      try await ctx.waitUntil("g is out of the pair", timeout: 3) { workspace.attachedSide(of: e) == nil }
      ctx.expect(FolderLayout.folder(of: e) === folder, "e stays in its folder")
      app.sidebar.stripDropDown = nil

      // 3. A folder without pages, its drawer open: at rest "No pages yet"; with a pill lifted, "Drop pages here" in the
      // dashed outline, lit once the pill is over the drawer; let go, the page is in the folder.
      let hollow = try ctx.unwrap(app.actions.createFolder(in: workspace), "a folder without pages")
      hollow.name = "Hollow"
      app.sidebar.renamingFolderItemID = nil
      try await self.sidebarAtRest(ctx, in: w)
      app.sidebar.stripDropDown = hollow.id
      try await ctx.waitUntil("its drawer", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) != nil }
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      ctx.expect(E2EViewFrames.frame("strip.drawer.dropArea", in: w) == nil, "no drop area at rest")
      let aNow = try ctx.unwrap(pill(a.id), "a's pill")
      let fill = await E2EDragGesture.begin(at: NSPoint(x: aNow.minX + 20, y: aNow.midY), in: w)
      await fill.move(to: NSPoint(x: aNow.minX + 34, y: aNow.midY), duration: 0.1)
      try await ctx.waitUntil("Drop pages here shows while a pill is dragged", timeout: 3) { E2EViewFrames.frame("strip.drawer.dropArea", in: w) != nil }
      let area = try ctx.unwrap(E2EViewFrames.frame("strip.drawer.dropArea", in: w), "the drop area")
      let areaView = E2EViewFrames.taggedView("strip.drawer.dropArea", in: w)?.superview as? StripFolderDropArea
      ctx.expect(areaView?.isLit == false, "not lit until the pill is over the drawer")
      // Along the strip to above the drawer, then into it.
      await fill.move(to: NSPoint(x: area.midX, y: aNow.midY), duration: 0.3)
      await fill.move(to: NSPoint(x: area.midX, y: area.midY), duration: 0.3)
      try await ctx.waitUntil("lit under the pill", timeout: 3) { areaView?.isLit == true }
      ctx.expect(E2EViewFrames.frame("strip.drawerSlot", in: w) == nil, "the drop area is the one place shown: no slot beside it")
      ctx.capture(w, "empty-folder-drop-area")
      await fill.release()
      try await ctx.waitUntil("a is in the folder", timeout: 3) { FolderLayout.folder(of: a) === hollow }
      app.sidebar.stripDropDown = nil

      // 4. h's drawer (h and its two subpages): its second subpage dragged above the first shows its slot one indent in,
      // as the column's slot shows a subpage's depth, and lands there, still h's subpage.
      let (h, h1, h2) = (try t.page("h"), try t.page("h1"), try t.page("h2"))
      try await self.sidebarAtRest(ctx, in: w)
      app.sidebar.stripDropDown = h.id
      try await ctx.waitUntil("h's drawer with its subpages", timeout: 3) {
        guard let drawer = E2EViewFrames.frame("strip.drawer", in: w), let row = pill(h2.id) else { return false }
        return drawer.contains(NSPoint(x: row.midX, y: row.midY))
      }
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      try await ctx.waitUntilSteady("h drawer rows", timeout: 3) { [pill(h.id), pill(h1.id), pill(h2.id)] }
      let (rootRow, firstSub, secondSub) = (try ctx.unwrap(pill(h.id), "h's row"), try ctx.unwrap(pill(h1.id), "h1's row"),
                                            try ctx.unwrap(pill(h2.id), "h2's row"))
      let sub = await E2EDragGesture.begin(at: NSPoint(x: secondSub.minX + 40, y: secondSub.midY), in: w)
      await sub.move(to: NSPoint(x: secondSub.minX + 40, y: secondSub.midY + 12), duration: 0.1)
      try await ctx.waitUntil("h2 is lifted", timeout: 3) { E2EViewFrames.frame("strip.drawerSlot", in: w) != nil }
      // (Past 55 % across the row is a subpage's place, as the column's rows read the pointer.)
      await sub.move(to: NSPoint(x: firstSub.minX + firstSub.width * 0.7, y: firstSub.maxY - 4), duration: 0.3)
      try await ctx.waitUntil("the slot above h1, one indent in", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.drawerSlot", in: w), let row = pill(h1.id) else { return false }
        return slot.minY >= row.maxY - 1 && slot.minX >= rootRow.minX + StripDrawer.subIndent - 1
      }
      ctx.capture(w, "drawer-subpage-slot")
      await sub.release()
      try await ctx.waitUntil("h2 leads h's subpages", timeout: 3) {
        workspace.primaryTabs.filter { $0.parent === h }.map(\.id) == [h2.id, h1.id]
      }
      app.sidebar.stripDropDown = nil
    }

    s.test("sidebar at the top, menus: a pill's right-click menu is its row's in the sidebar, a folder's its row's, the empty space's the list's",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", [])], folder: ["b"])
      let (w, folder) = (t.w, t.folder)
      let a = try t.page("a")
      let aPill = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(a.id.uuidString)", in: w), "a's pill")
      let pageMenu = try ctx.unwrap(Self.contextMenu(at: NSPoint(x: aPill.midX, y: aPill.midY), in: w), "a's pill menu")
      let pageTitles = pageMenu.items.map(\.title)
      for title in ["Mark as done", "Rename", "Pin"] {
        ctx.expect(pageTitles.contains(title), "a page pill's menu has \(title), as its row's", "\(pageTitles)")
      }
      let fPill = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(folder.id.uuidString)", in: w), "the folder's pill")
      let folderTitles = try ctx.unwrap(Self.contextMenu(at: NSPoint(x: fPill.midX, y: fPill.midY), in: w), "the folder's menu").items.map(\.title)
      for title in ["New Page in Folder", "Rename", "Change Icon"] {
        ctx.expect(folderTitles.contains(title), "the folder pill's menu has \(title), as its row's", "\(folderTitles)")
      }
      // The strip's empty space, past its pills and before its buttons.
      let strip = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the strip")
      let newPage = try ctx.unwrap(E2EViewFrames.frame("strip.newPage", in: w), "the strip's +")
      let empty = NSPoint(x: newPage.minX - 30, y: strip.maxY - 4)
      let emptyTitles = Self.contextMenu(at: empty, in: w)?.items.map(\.title) ?? []
      ctx.expect(emptyTitles.prefix(2) == ["New Page", "New Folder"], "the empty space's menu is the list's", "\(emptyTitles)")
      if let workspaceChip = E2EViewFrames.frame("strip.workspace", in: w) {
        let chipTitles = Self.contextMenu(at: NSPoint(x: workspaceChip.midX, y: workspaceChip.midY), in: w)?.items.map(\.title) ?? []
        ctx.expect(!chipTitles.isEmpty, "the workspace's chip has the workspace's menu", "\(chipTitles)")
      }
    }

    // The strip's looks, top and bottom, light and dark, for review and the hill climb: favorites in their well, pages,
    // a folder (its drawer open too), + after the last pill, the sidebar's buttons and ☰ at the end. At the bottom the
    // strip lies on the window's bottom edge and its drawer opens above it.
    // Pinned, favorites and side pages take the same drop areas and drags as the default sidebar.
    // The column shows them in their own places in a drag: no favorite yet, "Drop here to add a
    // favorite" where the favorites are; "Drop here to pin" at the Pinned section's place while nothing is pinned
    // (with pins, the section's own icons take the page, 2026-12-06); an empty Side section's label and its drop area.
    s.test("sidebar at the top, drop areas: a lifted pill shows the favorites', the Pinned section's and Side's drop areas in their places, as the column does, and each takes the page",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])], folder: [])
      let (app, w) = (t.app, t.w)
      let (a, b, c) = (try t.page("a"), try t.page("b"), try t.page("c"))
      var made: [BrowserTab] = []
      ctx.onCleanup { for tab in made where tab.isFavorite { app.library.removeFavorite(tab) } }
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func strip() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      let splitWasOpen = app.rightPanel.showing
      t.app.actions.removeFolder(t.folder)
      try await self.sidebarAtRest(ctx, in: w)
      // The favorites' place is in the row after the workspace's chip (the workspace row); with the workspace column on,
      // the rail down the left holds them, and its favorites are the drop area.
      let railMode = !app.workspaceRow.isOn
      let chip = railMode ? nil : frame("strip.workspace")
      let favID = railMode ? "rail.favorites.drop" : "strip.favorites.cell"

      // 1. Lifted: the drop areas in their places, Pin none at the strip's end; the split screen's over the page.
      let aBefore = try ctx.unwrap(pill(a.id), "a's pill")
      let bPill = try ctx.unwrap(pill(b.id), "b's pill")
      let lift = await E2EDragGesture.begin(at: NSPoint(x: bPill.minX + 20, y: bPill.midY), in: w)
      await lift.move(to: NSPoint(x: bPill.minX + 34, y: bPill.midY), duration: 0.1)
      try await ctx.waitUntil("the favorites', Pinned's and Side's drop areas show", timeout: 3) {
        frame(favID) != nil && frame("strip.pin.cell") != nil && frame("strip.side.cell") != nil
      }
      let panel = try ctx.unwrap(strip(), "the strip")
      let fav = try ctx.unwrap(frame(favID), "the favorites' drop area")
      let cell = try ctx.unwrap(frame("strip.pin.cell"), "Drop here to pin")
      let side = try ctx.unwrap(frame("strip.side.cell"), "Side's drop area")
      let label = try ctx.unwrap(frame("strip.sideLabel"), "the Side label")
      ctx.expect(frame("strip.favorites.drop") == nil && frame("strip.pin.drop") == nil, "no Favorite or Pin at the strip's end")
      ctx.expect([cell, side].allSatisfy { panel.contains($0) } && panel.contains(fav) != railMode,
                 "Pinned's and Side's in the strip, the favorites' in the strip or the rail",
                 "\(NSStringFromRect(fav)) \(NSStringFromRect(cell)) \(NSStringFromRect(side)) in \(NSStringFromRect(panel))")
      if let chip {
        ctx.expect(fav.minX > chip.maxX && fav.maxX < cell.minX, "the favorites' area right after the chip, before the Pinned section's",
                   "chip \(NSStringFromRect(chip)) fav \(NSStringFromRect(fav)) pin \(NSStringFromRect(cell))")
      }
      if let aNow = pill(a.id) {
        ctx.expect(aNow.minX > aBefore.minX + cell.width && cell.maxX < aNow.minX, "nothing pinned: the Pinned section's area at the pills' start",
                   "\(aBefore.minX) → \(aNow.minX)")
      }
      ctx.expect(side.minX >= label.maxX - 0.5, "Side's drop area after its label at the end", "\(NSStringFromRect(label)) \(NSStringFromRect(side))")
      if !splitWasOpen { ctx.expect(app.rightPanel.showHover, "the split screen's drop area shows over the page, as from the column") }
      ctx.capture(w, "drop-areas")
      await lift.move(to: NSPoint(x: cell.midX, y: cell.midY), duration: 0.3)
      try await ctx.waitUntil("over Drop here to pin", timeout: 3) { StripPillDragProbe.overPin }
      ctx.capture(w, "drop-areas-pin-cell-lit")
      await lift.release()
      try await ctx.waitUntil("b is pinned", timeout: 3) { b.pinned }
      try await ctx.waitUntil("the drop areas go", timeout: 3) {
        frame(favID) == nil && frame("strip.pin.cell") == nil && frame("strip.side.cell") == nil
      }
      if !splitWasOpen { ctx.expect(!app.rightPanel.showHover && !app.rightPanel.showing, "the split screen's drop area closed with the drag") }

      // 2. c onto "Drop here to add a favorite": it's a favorite.
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("c pill", timeout: 3) { pill(c.id) }
      let cPill = try ctx.unwrap(pill(c.id), "c's pill")
      let second = await E2EDragGesture.begin(at: NSPoint(x: cPill.minX + 20, y: cPill.midY), in: w)
      await second.move(to: NSPoint(x: cPill.minX + 34, y: cPill.midY), duration: 0.1)
      try await ctx.waitUntil("the favorites' area shows", timeout: 3) { frame(favID) != nil }
      let favNow = try ctx.unwrap(frame(favID), "the favorites' drop area")
      // Into the rail it's the sidebar's page drag (pulled off the strip), whose target the rail's favorites are.
      await second.move(to: NSPoint(x: favNow.midX, y: favNow.midY), duration: 0.4)
      try await ctx.waitUntil("over the favorites' area", timeout: 3) {
        railMode ? app.sidebar.tabDrag?.hoveredTarget == .favorites : StripPillDragProbe.overFavorites
      }
      ctx.capture(w, "drop-areas-favorites-lit")
      await second.release()
      made.append(c)
      try await ctx.waitUntil("c is a favorite", timeout: 3) { c.isFavorite }

      // 3. With b pinned there's no "Drop here to pin" (2026-12-06): the Pinned section takes the page itself. d by b's
      // pinned icon's right edge, in the gap before the line: the slot stands in the section and d is pinned there.
      try await self.sidebarAtRest(ctx, in: w)
      let d = try t.page("d")
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }
      let dPill = try ctx.unwrap(pill(d.id), "d's pill")
      let third = await E2EDragGesture.begin(at: NSPoint(x: dPill.minX + 20, y: dPill.midY), in: w)
      await third.move(to: NSPoint(x: dPill.minX + 34, y: dPill.midY), duration: 0.1)
      try await ctx.waitUntil("d lifted", timeout: 3) { frame("strip.dropSlot") != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b pinned pill", timeout: 3) { pill(b.id) }
      ctx.expect(frame("strip.pin.cell") == nil, "no Drop here to pin with a page pinned")
      let bPinned = try ctx.unwrap(pill(b.id), "b's pinned pill")
      await third.move(to: NSPoint(x: bPinned.maxX + 1, y: bPinned.midY), duration: 0.025, hz: 20)
      try await ctx.waitUntil("the slot stands in the Pinned section", timeout: 3) { StripPillDragProbe.slotInPinned }
      try await ctx.waitUntilSteady("pin slot", timeout: 3) { frame("strip.dropSlot") }
      let pinSlot = try ctx.unwrap(frame("strip.dropSlot"), "the slot in the Pinned section")
      await third.move(to: NSPoint(x: pinSlot.midX, y: pinSlot.midY), duration: 0.025, hz: 20)
      ctx.capture(w, "drop-areas-pinned-section")
      await third.release()
      try await ctx.waitUntil("d is pinned", timeout: 3) { d.pinned }

      // 3b. e held on b's pinned icon: a pinned folder of the two, as on the column's pinned rows.
      try await self.sidebarAtRest(ctx, in: w)
      let e = try t.page("e")
      try await ctx.waitUntilSteady("e pill", timeout: 3) { pill(e.id) }
      let ePill = try ctx.unwrap(pill(e.id), "e's pill")
      let fifth = await E2EDragGesture.begin(at: NSPoint(x: ePill.minX + 20, y: ePill.midY), in: w)
      await fifth.move(to: NSPoint(x: ePill.minX + 34, y: ePill.midY), duration: 0.1)
      try await ctx.waitUntil("e lifted", timeout: 3) { frame("strip.dropSlot") != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b pinned icon", timeout: 3) { pill(b.id) }
      let bIcon = try ctx.unwrap(pill(b.id), "b's pinned icon")
      await fifth.move(to: NSPoint(x: bIcon.midX, y: bIcon.midY), duration: 0.4)
      try await ctx.waitUntil("held on b's icon, Folder is offered", timeout: 3) { frame("strip.dropChoice.folder") != nil }
      let folderChoice = try ctx.unwrap(frame("strip.dropChoice.folder"), "Folder on the compact pin")
      await fifth.move(to: NSPoint(x: folderChoice.midX, y: folderChoice.midY), duration: 0.12)
      try await ctx.waitUntil("Folder is lit on the compact pin", timeout: 3) {
        StripPillDragProbe.target.hasPrefix("folderWith")
      }
      ctx.capture(w, "drop-areas-pinned-folder")
      await fifth.release()
      try await ctx.waitUntil("a pinned folder of b and e", timeout: 3) {
        guard let id = b.folderID, e.folderID == id else { return false }
        return t.workspace.folders.first { $0.id == id }?.isPinned == true
      }
      app.sidebar.renamingFolderItemID = nil

      // 4. a onto Side's drop area: a is a Side page.
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("a pill", timeout: 3) { pill(a.id) }
      let aPill = try ctx.unwrap(pill(a.id), "a's pill")
      let fourth = await E2EDragGesture.begin(at: NSPoint(x: aPill.minX + 20, y: aPill.midY), in: w)
      await fourth.move(to: NSPoint(x: aPill.minX + 34, y: aPill.midY), duration: 0.1)
      try await ctx.waitUntil("Side's drop area shows", timeout: 3) { frame("strip.side.cell") != nil }
      let sideNow = try ctx.unwrap(frame("strip.side.cell"), "Side's drop area")
      await fourth.move(to: NSPoint(x: sideNow.midX, y: sideNow.midY), duration: 0.35)
      try await self.sidebarAtRest(ctx, in: w)
      ctx.capture(w, "drop-areas-side-lit")
      await fourth.release()
      try await ctx.waitUntil("a is a Side page", timeout: 3) { a.displayInSideView }

      // 5. Nothing of Main's under the hairline now (b, d and e pinned, c a favorite): a's Side pill lifted shows Main's drop
      // area after the line, as the column's empty Main section does; let go on it, a is a Main page again, unpinned.
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("a side pill", timeout: 3) { pill(a.id) }
      let aSide = try ctx.unwrap(pill(a.id), "a's Side pill")
      let sixth = await E2EDragGesture.begin(at: NSPoint(x: aSide.minX + 20, y: aSide.midY), in: w)
      await sixth.move(to: NSPoint(x: aSide.minX + 34, y: aSide.midY), duration: 0.1)
      try await ctx.waitUntil("Main's drop area shows", timeout: 3) { frame("strip.main.cell") != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("Main's drop area", timeout: 3) { frame("strip.main.cell") }
      let mainCell = try ctx.unwrap(frame("strip.main.cell"), "Main's drop area")
      // It opens where a's pill was, under the hand that picked it up: a hand going on into it (past a short lift's wobble).
      StripPillDragProbe.trace = []
      await sixth.move(to: NSPoint(x: mainCell.minX + 24, y: mainCell.midY), duration: 0.35)
      try await self.sidebarAtRest(ctx, in: w)
      ctx.capture(w, "drop-areas-main-lit")
      await sixth.release()
      ctx.log("main cell drop: \(StripPillDragProbe.ends.suffix(1).joined()) cell \(NSStringFromRect(mainCell)) trace: \(StripPillDragProbe.trace.joined(separator: " | "))")
      try await ctx.waitUntil("a is a Main page, not pinned", timeout: 3) { !a.displayInSideView && !a.pinned }

      // 6. Every Main page pinned again, a Side page after them (the reported case): d, a pin among pins,
      // lifted shows Main's drop area; let go on it, d is a Main page, unpinned, as on the column's empty Main area (it
      // went back to its pinned place: the drop kept the pinned slot a new drag starts with).
      app.actions.toggleTabInSideView(a)
      try await ctx.waitUntil("a is a Side page again", timeout: 3) { a.displayInSideView && pill(a.id) != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("d pinned icon", timeout: 3) { pill(d.id) }
      let dIcon = try ctx.unwrap(pill(d.id), "d's pinned icon")
      let seventh = await E2EDragGesture.begin(at: NSPoint(x: dIcon.midX, y: dIcon.midY), in: w)
      await seventh.move(to: NSPoint(x: dIcon.midX + 14, y: dIcon.midY), duration: 0.1)
      try await ctx.waitUntil("Main's drop area shows for a pin", timeout: 3) { frame("strip.main.cell") != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("Main's drop area for pin", timeout: 3) { frame("strip.main.cell") }
      let pinToMain = try ctx.unwrap(frame("strip.main.cell"), "Main's drop area")
      await seventh.move(to: NSPoint(x: pinToMain.midX, y: pinToMain.midY), duration: 0.35)
      try await ctx.waitUntil("Main's empty area lights", timeout: 3) { StripPillDragProbe.overMain }
      ctx.capture(w, "drop-areas-pin-to-main")
      await seventh.release()
      try await ctx.waitUntil("d is a Main page, not pinned", timeout: 3) { !d.pinned && !d.displayInSideView && !PinnedSection.contains(d) }
      if app.rightPanel.showing, !splitWasOpen { app.rightPanel.showing = false }
    }

    s.test("sidebar at the top and bottom, drop areas: empty Main takes a pin with a second pin and Side still visible",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("p1", []), ("p2", []), ("s1", [])], folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (p1, p2, s1) = (try t.page("p1"), try t.page("p2"), try t.page("s1"))
      app.actions.removeFolder(t.folder)
      app.actions.togglePin(p1)
      app.actions.togglePin(p2)
      app.actions.toggleTabInSideView(s1)
      app.actions.goToTab(p1)
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ page: BrowserTab) -> NSRect? { frame("strip.pill.\(page.id.uuidString)") }
      let rootOrder = workspace.tabs.filter { $0.parent == nil }.map(\.id)
      let primary = workspace.primaryTab?.id
      let secondary = workspace.secondaryTab?.id
      let selection = workspace.liveState.selection.map(\.id)
      let pinnedURL = p1.pinnedURL
      for placement in [SidebarPlacement.top, .bottom] {
        app.sidebarPlacement = placement
        for useCell in [true, false] {
          try await ctx.waitUntil("both pins and Side show", timeout: 3) { pill(p1) != nil && pill(p2) != nil && pill(s1) != nil }
          try await self.sidebarAtRest(ctx, in: w)
          try await ctx.waitUntilSteady("p1 pill", timeout: 3) { pill(p1) }
          let source = try ctx.unwrap(pill(p1), "p1 pill")
          let drag = await E2EDragGesture.begin(at: NSPoint(x: source.midX, y: source.midY), in: w)
          await drag.move(to: NSPoint(x: source.midX + 12, y: source.midY), duration: 0.1)
          try await ctx.waitUntil("Main's cell and Side label show", timeout: 3) {
            frame("strip.main.cell") != nil && frame("strip.sideLabel") != nil
          }
          let cell = try ctx.unwrap(frame("strip.main.cell"), "empty Main")
          let drop = NSPoint(x: useCell ? cell.midX : cell.minX - 4, y: cell.midY)
          await drag.move(to: drop, duration: 0.35)
          if useCell {
            try await ctx.waitUntil("the empty Main cell lights", timeout: 3) { StripPillDragProbe.overMain }
          } else {
            for _ in 0..<3 {
              let current = try ctx.unwrap(frame("strip.main.cell"), "Main's live cell")
              await drag.move(to: NSPoint(x: current.minX - 4, y: current.midY), duration: 0.08)
              await ctx.sleep(0.08)
            }
            let current = try ctx.unwrap(frame("strip.main.cell"), "Main's release frame")
            let rule = try ctx.unwrap(frame("strip.pinnedRule"), "the visible hairline")
            ctx.expect(drag.position.x > rule.maxX && drag.position.x < current.minX - 2,
                       "the pointer is between the measured hairline and Main cell")
            ctx.expect(!StripPillDragProbe.overMain && !StripPillDragProbe.slotInPinned,
                       "the point outside the cell and pin hit areas belongs to Main")
          }
          ctx.capture(w, "empty-main-\(placement.rawValue)-\(useCell ? "cell" : "gap")")
          await drag.release()
          try await ctx.waitUntil("p1 is a loose Main page", timeout: 3) {
            !p1.pinned && p1.pinnedURL == nil && !p1.displayInSideView && p1.parent == nil && p1.folderID == nil
          }
          ctx.expect(p2.pinned && s1.displayInSideView, "p2 and s1 stay in their sections")
          ctx.expect(workspace.primaryTabs.filter { $0.parent == nil }.map(\.id) == [p2.id, p1.id],
                     "the displayed Main order is the remaining pin, then p1")
          ctx.expect(workspace.primaryTab?.id == primary && workspace.secondaryTab?.id == secondary
                     && workspace.liveState.selection.map(\.id) == selection, "pane picks and selection stay in place")
          app.undo()
          try await ctx.waitUntil("one Undo restores p1", timeout: 3) {
            p1.pinned && p1.pinnedURL == pinnedURL && workspace.tabs.filter { $0.parent == nil }.map(\.id) == rootOrder
          }
          ctx.expect(workspace.primaryTab?.id == primary && workspace.secondaryTab?.id == secondary
                     && workspace.liveState.selection.map(\.id) == selection, "Undo restores both pane picks and selection")
        }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("p1 restored pill", timeout: 3) { E2EViewFrames.visibleFrame("strip.pill.\(p1.id.uuidString)", in: w) }
        let source = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pill.\(p1.id.uuidString)", in: w), "p1 restored to Pinned")
        let control = await E2EDragGesture.begin(at: NSPoint(x: source.midX, y: source.midY), in: w)
        await control.move(to: NSPoint(x: source.midX + 12, y: source.midY), duration: 0.1)
        try await ctx.waitUntil("Main's cell shows during the Side control", timeout: 3) { frame("strip.main.cell") != nil }
        let sidePill = try ctx.unwrap(pill(s1), "Side's first pill")
        await control.move(to: NSPoint(x: sidePill.minX + 8, y: sidePill.midY), duration: 0.45)
        await control.release()
        try await ctx.waitUntil("a deliberate Side drop still moves p1 into Side", timeout: 3) {
          p1.displayInSideView && !p1.pinned && workspace.secondaryTabs.first === p1
        }
        app.undo()
        try await ctx.waitUntil("Undo restores p1 from Side", timeout: 3) { p1.pinned && !p1.displayInSideView }
      }
    }

    s.test("sidebar at the top and bottom, drop areas: empty Main still takes a pin after the hairline scrolls away",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: ["p1", "p2"].map { ($0, []) } + (1...34).map { ("s\($0)", []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (p1, p2, s1) = (try t.page("p1"), try t.page("p2"), try t.page("s1"))
      app.actions.removeFolder(t.folder)
      app.actions.togglePin(p1)
      app.actions.togglePin(p2)
      for i in 1...34 { app.actions.toggleTabInSideView(try t.page("s\(i)")) }
      app.actions.goToTab(p1)
      let id = "strip.pill.\(p1.id.uuidString)"
      for placement in [SidebarPlacement.top, .bottom] {
        app.sidebarPlacement = placement
        try await ctx.waitUntil("strip at \(placement)", timeout: 3) {
          guard let f = E2EViewFrames.frame("sidebar", in: w) else { return false }
          return abs(f.height - ShellGeometry.stripHeight) < 1
            && (placement == .top ? f.maxY > w.frame.height / 2 : f.minY < w.frame.height / 2)
        }
        try await self.sidebarAtRest(ctx, in: w)
        let view = try ctx.unwrap(E2EViewFrames.taggedView(id, in: w), "p1 pill view")
        let scroll = try ctx.unwrap(view.enclosingScrollView, "pill scroll view")
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        let source = try await ctx.waitUntilSteady("visible p1 pill", timeout: 3) { E2EViewFrames.visibleFrame(id, in: w) }
        let drag = await E2EDragGesture.begin(at: NSPoint(x: source.midX, y: source.midY), in: w)
        await drag.move(to: NSPoint(x: source.midX + 12, y: source.midY), duration: 0.1)
        try await ctx.waitUntil("empty Main's cell shows", timeout: 3) { E2EViewFrames.visibleFrame("strip.main.cell", in: w) != nil }
        let line = try ctx.unwrap(E2EViewFrames.frame("strip.pinnedRule", in: w), "pin hairline")
        let offset = clip.convert(NSPoint(x: line.maxX, y: line.midY), from: nil).x + 2
        clip.scroll(to: NSPoint(x: offset, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        try await ctx.waitUntil("the hairline clips out before Main and Side", timeout: 3) {
          E2EViewFrames.visibleFrame("strip.pinnedRule", in: w) == nil
            && E2EViewFrames.visibleFrame("strip.main.cell", in: w) != nil
            && E2EViewFrames.visibleFrame("strip.sideLabel", in: w) != nil
        }
        let cell = try ctx.unwrap(E2EViewFrames.frame("strip.main.cell", in: w), "Main cell after scrolling")
        let label = try ctx.unwrap(E2EViewFrames.frame("strip.sideLabel", in: w), "Side label after scrolling")
        let point = NSPoint(x: cell.maxX + 4, y: cell.midY)
        ctx.expect(point.x < label.minX, "the measured point is between Main's cell and the Side label")
        await drag.move(to: point, duration: 0.35)
        for _ in 0..<3 {
          let current = try ctx.unwrap(E2EViewFrames.frame("strip.main.cell", in: w), "Main's live scrolled cell")
          await drag.move(to: NSPoint(x: current.maxX + 4, y: current.midY), duration: 0.08)
          await ctx.sleep(0.08)
        }
        let releaseFrame = try ctx.unwrap(E2EViewFrames.frame("strip.main.cell", in: w), "Main's scrolled release frame")
        ctx.expect(drag.position.x > releaseFrame.maxX + 2, "the release is beyond the cell's hit area")
        ctx.expect(!StripPillDragProbe.overMain && !StripPillDragProbe.slotInPinned, "the point is outside the named cell and the pin hit areas")
        ctx.capture(w, "empty-main-\(placement.rawValue)-scrolled")
        await drag.release()
        try await ctx.waitUntil("p1 lands loose in Main after scrolling", timeout: 3) {
          !p1.pinned && p1.pinnedURL == nil && !p1.displayInSideView && p1.parent == nil && p1.folderID == nil
        }
        ctx.expect(p2.pinned && s1.displayInSideView && workspace.primaryTabs.map(\.id) == [p2.id, p1.id],
                   "the remaining pin is first and Side stays in place")
        app.undo()
        try await ctx.waitUntil("one Undo restores p1's pin", timeout: 3) { p1.pinned && p1.pinnedURL != nil }

        // With the real hairline still out of view, a loose Side page can use the stuck Pin box (2026-12-06).
        try await self.sidebarAtRest(ctx, in: w)
        let sideID = "strip.pill.\(s1.id.uuidString)"
        let sideLabel = try ctx.unwrap(E2EViewFrames.frame("strip.sideLabel", in: w), "the leading Side heading")
        let sideStart = clip.convert(NSPoint(x: sideLabel.minX, y: sideLabel.midY), from: nil).x
        clip.scroll(to: NSPoint(x: sideStart - 2, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        let side = try ctx.unwrap(E2EViewFrames.visibleFrame(sideID, in: w), "visible loose Side pill")
        let start = NSPoint(x: side.minX + 4, y: side.midY)
        let pin = await E2EDragGesture.begin(at: start, in: w)
        await pin.move(to: NSPoint(x: start.x + 12, y: start.y), duration: 0.12)
        try await ctx.waitUntil("the stuck Pin box appears while the rule stays out of view", timeout: 3) {
          E2EViewFrames.visibleFrame("strip.pin.stuck", in: w) != nil
            && E2EViewFrames.visibleFrame("strip.pinnedRule", in: w) == nil
        }
        let pinBox = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pin.stuck", in: w), "the stuck Pin box")
        ctx.expect(E2EViewFrames.visibleFrame("strip.mainLabel.stuck", in: w) != nil, "the Pin box belongs to sticky Main")
        await pin.move(to: NSPoint(x: pinBox.minX - 4, y: pinBox.midY), duration: 0.10)
        await pin.move(to: NSPoint(x: pinBox.midX, y: pinBox.midY), duration: 0.35)
        try await ctx.waitUntil("the stuck Pin box lights", timeout: 3) { StripPillDragProbe.overPin }
        await pin.release()
        try await ctx.waitUntil("s1 joins Main at the end of the pins", timeout: 3) {
          s1.pinned && !s1.displayInSideView && workspace.primaryTabs.map(\.id) == [p1.id, p2.id, s1.id]
        }
        app.undo()
        try await ctx.waitUntil("one Undo restores Side and the two pins", timeout: 3) {
          s1.displayInSideView && !s1.pinned && p1.pinned && p2.pinned
        }
      }
    }

    // The ☰ list's rows drag too. A row pulled out of the list is the strip's drag,
    // as a drawer's row is: the list steps aside, the page lands where the slot shows, and the list closes.
    s.test("sidebar at the top, All Pages list drag: a row pulled out lands among the pills where the slot shows, and the list closes",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", [])], folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      let (b, d) = (try t.page("b"), try t.page("d"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { frame("strip.allPages.row.\(d.id.uuidString)") != nil }
      let row = try ctx.unwrap(frame("strip.allPages.row.\(d.id.uuidString)"), "d's row")
      let move = await E2EDragGesture.begin(at: NSPoint(x: row.midX, y: row.midY), in: w)
      await move.move(to: NSPoint(x: row.midX - 14, y: row.midY), duration: 0.1)
      let bPill = try ctx.unwrap(frame("strip.pill.\(b.id.uuidString)"), "b's pill")
      await move.move(to: NSPoint(x: bPill.minX - 1, y: bPill.midY), duration: 0.025, hz: 20)
      try await ctx.waitUntil("the slot shows in the gap before b", timeout: 3) {
        guard let slot = frame("strip.dropSlot"), let next = frame("strip.pill.\(b.id.uuidString)") else { return false }
        return abs(next.minX - slot.maxX - StripPills.cellSpacing) < 1
      }
      ctx.capture(w, "allpages-row-drag")
      let slot = try ctx.unwrap(frame("strip.dropSlot"), "the slot")
      let pages = try ["a", "b", "c"].map { try t.page($0) }
      let next = pages.compactMap { p in frame("strip.pill.\(p.id.uuidString)").map { (p, $0) } }
        .filter { $0.1.minX >= slot.maxX - 1 }.min { $0.1.minX < $1.1.minX }?.0
      await move.release()
      try await ctx.waitUntil("the list closed", timeout: 3) { frame("strip.allPages.list") == nil && app.sidebar.stripDropDown == nil }
      let roots = ws.primaryTabs.filter { $0.parent == nil }
      let dAt = roots.firstIndex { $0 === d }, nextAt = next.flatMap { n in roots.firstIndex { $0 === n } }
      ctx.expect(dAt != nil && nextAt.map { dAt! + 1 == $0 } ?? false, "d lands where its slot showed",
                 "order \(roots.map { r in pages.firstIndex { $0 === r }.map(String.init) ?? (r === d ? "d" : "?") })")
    }

    // Favorites drag as the default sidebar's rows do. The column's tiles move
    // between places and, dragged onto the list, become a page there (`DragController.trackFavoriteDrag`).
    s.test("sidebar at the top and bottom, favorites drag: a tile along the well moves to another place, onto the pills it becomes a page where the slot shows",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", [])], folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      var favorites: [BrowserTab] = []
      ctx.onCleanup { for tab in favorites where tab.isFavorite { app.library.removeFavorite(tab) } }
      for (path, title) in [("/nav/a.html", "Fav X"), ("/nav/b.html", "Fav Y"), ("/nav/c.html", "Fav Z")] {
        if let tab = app.actions.addFavorite(url: try ctx.fixture(path), title: title, open: false) { favorites.append(tab) }
      }
      ctx.expect(favorites.count == 3, "three favorites", "\(favorites.count)")
      guard favorites.count == 3 else { return }
      let (x, y, z) = (favorites[0], favorites[1], favorites[2])
      @MainActor func tile(_ tab: BrowserTab) -> NSRect? { E2EViewFrames.frame("strip.favorite.\(tab.id.uuidString)", in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func order() -> [String] { app.library.favorites(for: ws).map { $0.title ?? "" } }
      @MainActor func reorder(_ placement: SidebarPlacement) async throws {
        try await ctx.waitUntil("the tiles show (\(placement))", timeout: 3) { favorites.allSatisfy { tile($0) != nil } }
        let before = order()
        let first = try ctx.unwrap(app.library.favorites(for: ws).first, "the first favorite")
        let from = try ctx.unwrap(tile(first), "its tile")
        let last = try ctx.unwrap(app.library.favorites(for: ws).last.flatMap(tile), "the last tile")
        let move = await E2EDragGesture.begin(at: NSPoint(x: from.midX, y: from.midY), in: w)
        await move.move(to: NSPoint(x: from.midX + 14, y: from.midY), duration: 0.1)
        await move.move(to: NSPoint(x: last.midX + 2, y: last.midY), duration: 0.3)
        try await self.sidebarAtRest(ctx, in: w)
        ctx.capture(w, "favorite-drag-well-\(placement)")
        await move.release()
        let after = Array(before.dropFirst()) + [before[0]]
        try await ctx.waitUntil("the first favorite is last (\(placement))", timeout: 3) { order() == after }
        ctx.expect(first.isFavorite, "still a favorite (\(placement))")
      }

      // 1. At the top: along the well, the first tile to the last place.
      try await reorder(.top)

      // 2. A tile onto the pills, at c's leading end: it leaves the favorites, before c.
      let cPill = try ctx.unwrap(pill(try t.page("c").id), "c's pill")
      let yTile = try ctx.unwrap(tile(y), "y's tile")
      let out = await E2EDragGesture.begin(at: NSPoint(x: yTile.midX, y: yTile.midY), in: w)
      await out.move(to: NSPoint(x: yTile.midX + 14, y: yTile.midY), duration: 0.1)
      await out.move(to: NSPoint(x: cPill.minX + 8, y: cPill.midY), duration: 0.4)
      try await ctx.waitUntil("a slot shows among the pills", timeout: 3) { StripPillDragProbe.target.hasPrefix("gap") }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.capture(w, "favorite-drag-onto-pills")
      // The pills part for its slot as it comes along them: it lands where the slot shows, before the pill after it.
      let slot = try ctx.unwrap(E2EViewFrames.frame("strip.dropSlot", in: w), "the slot")
      let pages = try ["a", "b", "c", "d"].map { try t.page($0) }
      let next = pages.compactMap { p in pill(p.id).map { (p, $0) } }.filter { $0.1.minX >= slot.maxX - 1 }.min { $0.1.minX < $1.1.minX }?.0
      await out.release()
      favorites.removeAll { $0 === y }
      try await ctx.waitUntil("y left the favorites", timeout: 3) { !y.isFavorite }
      let roots = ws.primaryTabs.filter { $0.parent == nil }
      let yAt = roots.firstIndex { $0 === y }
      let nextAt = next.flatMap { n in roots.firstIndex { $0 === n } }
      ctx.expect(yAt != nil && (next == nil ? yAt == roots.count - 1 : nextAt.map { yAt! + 1 == $0 } ?? false),
                 "y lands where its slot showed", "slot \(NSStringFromRect(slot)), next \(next.flatMap { n in pages.firstIndex { $0 === n } } ?? -1), order \(roots.map { r in pages.firstIndex { $0 === r }.map(String.init) ?? (r === y ? "y" : "?") })")
      app.library.removeFavorite(x)
      favorites.removeAll { $0 === x }
      if let tab = app.actions.addFavorite(url: try ctx.fixture("/nav/a.html"), title: "Fav X", open: false) { favorites.append(tab) }

      // 3. At the bottom: the same move along the well.
      app.sidebarPlacement = .bottom
      try await ctx.waitUntil("the strip on the bottom edge", timeout: 3) {
        E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true).map { $0.minY < 1 && $0.minY > -1 } ?? false
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("bottom strip", timeout: 3) { E2EViewFrames.frame("sidebar", in: w) }
      try await reorder(.bottom)
      ctx.expect(z.isFavorite, "z stays a favorite")
    }

    s.test("sidebar at the top and bottom, looks: favorites in their well, + after the pages, focus mode and the side page's button in the strip, a drawer each way, light and dark",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])],
                                      folder: ["d", "e"], inPlace: true)
      let (app, w, folder) = (t.app, t.w, t.folder)
      let previousScheme = app.preferences.colorScheme
      var favorites: [BrowserTab] = []
      ctx.onCleanup {
        app.colorScheme = previousScheme
        for tab in favorites { app.library.removeFavorite(tab) }
      }
      for (path, title) in [("/nav/a.html", "Nav A"), ("/nav/b.html", "Nav B"), ("/nav/c.html", "Nav C")] {
        if let tab = app.actions.addFavorite(url: try ctx.fixture(path), title: title, open: false) { favorites.append(tab) }
      }
      ctx.expect(favorites.count == 3, "three favorites", "\(favorites.count)")
      let height = try ctx.unwrap(w.contentView, "content").bounds.height
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func strip() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      let pills = try ["a", "b", "c"].map { try t.page($0).id } + [folder.id]
      @MainActor func checkPlus(_ what: String) {
        let last = pills.compactMap { frame("strip.pill.\($0.uuidString)")?.maxX }.max()
        guard let last, let plus = frame("strip.newPage") else {
          ctx.expect(false, "+ and the pills found (\(what))")
          return
        }
        ctx.expect(plus.minX >= last - 1 && plus.minX - last <= 12, "+ right after the last pill (\(what))",
                   "last pill ends \(Int(last)), + at \(NSStringFromRect(plus))")
      }
      // The title row's right-hand buttons are the docked strip's, at the top and the bottom alike: drawn once, in it.
      let barButtons = [ButtonLayout.BuiltIn.focusMode, .splitScreen]
        .filter { app.preferences.buttonLayout.place(of: $0) == .topBar }.map { "topbar.\($0.anchorName)" }
      @MainActor func checkBarButtons(_ what: String) {
        guard let s = strip() else { return }
        for id in barButtons {
          let all = E2EViewFrames.frames(id, in: w)
          ctx.expect(all.count == 1 && all.allSatisfy { $0.minY >= s.minY - 1 && $0.maxY <= s.maxY + 1 }, "\(id) once, in the strip (\(what))",
                     "\(all.map(NSStringFromRect)), strip \(NSStringFromRect(s))")
        }
      }
      // ☰'s list: the floating panel with no tip, its right edge on ☰'s, inside the window, under the strip (over it at
      // the bottom).
      @MainActor func allPages(_ name: String, above: Bool) async throws {
        app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        try await ctx.waitUntil("☰'s list (\(name))", timeout: 3) { frame("strip.allPages.list") != nil }
        try await self.taggedAtRest(ctx, "strip.allPages.list", in: w)
        try await ctx.waitUntilSteady("all-pages list (\(name))", timeout: 3) { frame("strip.allPages.list") }
        if let list = frame("strip.allPages.list"), let s = strip(), let menu = frame("strip.allPages") {
          let width = try ctx.unwrap(w.contentView, "content").bounds.width
          ctx.expect(above ? list.minY >= s.maxY - 1 : list.maxY <= s.minY + 1, above ? "the list opens above the strip" : "the list hangs under the strip",
                     "list \(NSStringFromRect(list)), strip \(NSStringFromRect(s))")
          ctx.expect(list.maxX <= min(menu.maxX, width - ShellGeometry.margin) + 1 && list.minX >= ShellGeometry.margin - 1,
                     "its right edge on ☰'s, inside the window", "list \(NSStringFromRect(list)), ☰ \(NSStringFromRect(menu))")
        }
        ctx.capture(w, name)
        app.sidebar.stripDropDown = nil
        try await ctx.waitUntil("closed (\(name))", timeout: 3) { frame("strip.allPages.list") == nil }
      }
      @MainActor func drawer(_ name: String, above: Bool) async throws {
        app.sidebar.stripDropDown = folder.id
        try await ctx.waitUntil("its drawer (\(name))", timeout: 3) { frame("strip.drawer") != nil }
        try await self.taggedAtRest(ctx, "strip.drawer", in: w)
        try await ctx.waitUntilSteady("drawer (\(name))", timeout: 3) { frame("strip.drawer") }
        if let d = frame("strip.drawer"), let s = strip() {
          ctx.expect(above ? d.minY >= s.maxY - 1 : d.maxY <= s.minY + 1, above ? "the drawer opens above the strip" : "the drawer hangs under the strip",
                     "drawer \(NSStringFromRect(d)), strip \(NSStringFromRect(s))")
        }
        ctx.capture(w, name)
        app.sidebar.stripDropDown = nil
        try await ctx.waitUntil("closed (\(name))", timeout: 3) { frame("strip.drawer") == nil }
      }
      // A pair, as the column pairs pages: b beside a, its pill two tiles.
      let (pa, pb) = (try t.page("a"), try t.page("b"))
      _ = app.actions.attach(pb, to: pa)
      try await ctx.waitUntil("a and b paired", timeout: 3) { pa.workspace?.attachedSide(of: pa) === pb }
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark, settle: false)
        // The same workspace in the sidebar on the left, for comparison.
        app.sidebarPlacement = .left
        try await ctx.waitUntil("the sidebar on the left (\(scheme.title))", timeout: 3) { strip().map { $0.height > 200 } ?? false }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("left sidebar (\(scheme.title))", timeout: 3) { strip() }
        ctx.capture(w, "looks-left-\(scheme.rawValue)")
        app.sidebarPlacement = .top
        try await ctx.waitUntil("the strip at the top (\(scheme.title))", timeout: 3) { strip().map { abs($0.maxY - height) < 1 } ?? false }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("top strip (\(scheme.title))", timeout: 3) { strip() }
        checkPlus("top, \(scheme.title)")
        checkBarButtons("top, \(scheme.title)")
        ctx.capture(w, "looks-top-\(scheme.rawValue)")
        try await allPages("looks-top-allpages-\(scheme.rawValue)", above: false)
        try await drawer("looks-top-drawer-\(scheme.rawValue)", above: false)
        app.sidebarPlacement = .bottom
        try await ctx.waitUntil("the strip on the bottom edge (\(scheme.title))", timeout: 3) { strip().map { $0.minY < 1 && $0.minY > -1 } ?? false }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("bottom strip (\(scheme.title))", timeout: 3) { strip() }
        checkPlus("bottom, \(scheme.title)")
        checkBarButtons("bottom, \(scheme.title)")
        ctx.capture(w, "looks-bottom-\(scheme.rawValue)")
        try await allPages("looks-bottom-allpages-\(scheme.rawValue)", above: true)
        try await drawer("looks-bottom-drawer-\(scheme.rawValue)", above: true)
      }
      app.sidebarPlacement = .top
    }

    s.test("sidebar at the top, reveal: the strip brought in from the top edge has the docked strip's background",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", [])], folder: [])
      let (app, w) = (t.app, t.w)
      try await ctx.env.ensureForeground(w)
      let height = try ctx.unwrap(w.contentView, "content").bounds.height
      let width = try ctx.unwrap(w.contentView, "content").bounds.width
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup { app.colorScheme = previousScheme }
      // Points of the strip's own background: under the pills (they're 30 tall from 7 down), across its empty middle.
      @MainActor func background(_ name: String) throws -> [NSColor] {
        let strip = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the strip")
        let image = try ctx.unwrap(ctx.capture(w, name), "capture")
        return try [0.4, 0.55, 0.7].map { f in
          try ctx.unwrap(WindowCapture.pixel(image, in: w, at: NSPoint(x: strip.minX + strip.width * f, y: strip.maxY - 41)), "pixel")
        }
      }
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark, settle: false)
        app.setLeftPanel(showing: true, floating: false)
        await E2EInput.hover(to: NSPoint(x: width / 2, y: height / 2), in: w)
        try await ctx.waitUntil("docked (\(scheme.title))", timeout: 3) {
          guard let f = E2EViewFrames.frame("sidebar", in: w) else { return false }
          return abs(f.maxY - height) < 1 && abs(f.width - width) < 1
        }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("docked strip (\(scheme.title))", timeout: 3) { E2EViewFrames.frame("sidebar", in: w) }
        let docked = try background("reveal-docked-\(scheme.rawValue)")
        app.setLeftPanel(showing: false, floating: false)
        try await ctx.waitUntil("hidden above the window", timeout: 3) { (E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true)?.minY ?? 0) >= height }
        await E2EInput.hover(to: NSPoint(x: width / 2, y: height - 1), in: w)
        try await ctx.waitUntil("revealed from the top edge", timeout: 4) {
          guard let f = E2EViewFrames.frame("sidebar", in: w) else { return false }
          return f.maxY <= height && f.maxY >= height - 8 && app.layout.leftPanelFloatingEnabled
        }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("revealed strip (\(scheme.title))", timeout: 3) { E2EViewFrames.frame("sidebar", in: w) }
        let revealed = try background("reveal-revealed-\(scheme.rawValue)")
        let diff = zip(docked, revealed).map { d, r in
          max(abs(d.redComponent - r.redComponent), abs(d.greenComponent - r.greenComponent), abs(d.blueComponent - r.blueComponent))
        }.max() ?? 1
        ctx.expect(diff <= 6.0 / 255, "the revealed strip has the docked strip's background (\(scheme.title))",
                   "docked \(docked.map(\.description)), revealed \(revealed.map(\.description)), diff \(Int(diff * 255))")
      }
    }
  }

  /// A workspace of `tree`'s pages (`folder`'s in one folder), the strip docked at the top.
  @MainActor
  /// `folderAt`: the folder's pages by their place among the list's top-level pages (instead of `names`).
  func topStrip(_ ctx: E2EContext, tree: [(String, [String])],
                folder names: [String], inPlace: Bool = false, folderAt: [Int]? = nil) async throws -> TopStripSetup {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    // A command bar a test before left open would cover the strip.
    if app.commandSystem?.currentLazySearchModel != nil {
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("no command bar", timeout: 3) { app.commandSystem?.currentLazySearchModel == nil }
    }
    let (floating, shown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
    let placement = app.sidebarPlacement
    ctx.onCleanup {
      app.sidebar.stripDropDown = nil
      app.setLeftPanel(showing: shown, floating: floating)
      app.sidebarPlacement = placement
    }
    let fixtures = [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")]
    let count = tree.reduce(0) { $0 + 1 + $1.1.count }
    let ids = try await ctx.workspace(d, "Strip folders", tree: tree, urls: (0..<count).map { fixtures[$0 % fixtures.count] })
    let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
    await d.e2eSelectWorkspace(id: ids.ws)
    let first = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == ids[tree[0].0] }, "first page")
    app.actions.goToTab(first)
    _ = try await ctx.readyBrowser(d, w, ids[tree[0].0])
    let roots = workspace.primaryTabs.filter { $0.parent == nil }
    let pages = folderAt.map { $0.compactMap { roots.indices.contains($0) ? roots[$0] : nil } }
      ?? names.compactMap { n in workspace.tabs.first { $0.id.uuidString == ids[n] } }
    let folder: PageFolder
    if inPlace, case .folder(let made)? = app.actions.group(pages) {
      // "Turn into Folder": where its first page was.
      folder = made
    } else {
      folder = try ctx.unwrap(app.actions.createFolder(in: workspace), "folder")
      if !pages.isEmpty { app.actions.move(pages, into: folder) }
    }
    folder.name = "Launch plan"
    app.setLeftPanel(showing: true, floating: false)
    app.sidebarPlacement = .top
    try await ctx.waitUntil("the strip is docked at the top", timeout: 3) {
      guard let f = E2EViewFrames.frame("sidebar", in: w) else { return false }
      return abs(f.height - ShellGeometry.stripHeight) < 1
    }
    try await self.sidebarAtRest(ctx, in: w)
    try await ctx.waitUntilSteady("the strip at rest", timeout: 3) { E2EViewFrames.frame("sidebar", in: w) }
    return TopStripSetup(app: app, w: w, workspace: workspace, folder: folder) { name in
      try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == ids[name] }, "page \(name)")
    }
  }
}

@MainActor
struct TopStripSetup {
  let app: AppState
  let w: NSWindow
  let workspace: Workspace
  let folder: PageFolder
  let page: @MainActor (String) throws -> BrowserTab
}
