#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A touch display's finger on Dew's own views (`TouchChrome`). No Mac here has a touch display and AppKit can't make
/// direct touches, so the tests stand in for AppKit twice: stand-in touches go to the window's own touch recognizer
/// (`TouchChromeRecognizer`, where AppKit would find it), and the mouse events AppKit emulates for a finger are posted
/// at the same points just after (a tap's move, press and release; a drag's mouse drag). What they can't show: the
/// order AppKit really sends the two in (the `touch` debug log line records it on a device), that a hold claiming the
/// touch stops the emulation (the hold drops what still comes), and a list's own touch scrolling.
extension UISuites {
  func addTouchChromeTests(_ s: E2ESuite) {
    s.test("touch chrome: a finger's tap selects a page row and hovers nothing (with no emulated click, the finger's own click); the current row shows ✓ and ⋯ at rest until a real move brings hover back; a press 4 pt past ✓ marks the page done",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Touch rows", tree: [("a", []), ("b", []), ("c", [])])
      try await ctx.clickRow(d, w, ids["a"])
      let fingers = try ctx.unwrap(ChromeFingers(w), "the window's touch recognizer")
      let away = try self.awayFromSidebar(w)
      ctx.onCleanup { await E2EInput.hover(to: away, in: w) }
      @MainActor func hoveredID() -> String? { app.currentWorkspace?.liveState.hoveringTab?.id.uuidString }
      @MainActor func control(_ name: String, _ id: String) -> NSRect? { E2EViewFrames.frame("tabRow.\(name).\(id)", in: w) }

      // A tap the system sends no emulated click for (touches only): the finger's own click, once.
      let clicks = TouchChrome.fedSequences
      let cRow = try ctx.unwrap(await ctx.rowFrame(d, ids["c"]), "row c")
      await fingers.touchOnly(at: NSPoint(x: cRow.midX, y: cRow.midY))
      try await ctx.waitUntil("a tap with no emulated click makes c current", timeout: 3) {
        app.displayedPrimaryTab?.id.uuidString == ids["c"]
      }
      ctx.expectEqual(TouchChrome.fedSequences, clicks + 1, "the tap's own click stood in for the emulation's")

      // A tap the emulation clicks for: the emulation's click, and none of the tap's own.
      let b = try ctx.unwrap(await ctx.rowFrame(d, ids["b"]), "row b")
      await fingers.tap(at: NSPoint(x: b.midX, y: b.midY))
      try await ctx.waitUntil("the tap makes b current", timeout: 3) { app.displayedPrimaryTab?.id.uuidString == ids["b"] }
      await ctx.sleep(TouchChrome.tapWait + 0.1)
      ctx.expectEqual(TouchChrome.fedSequences, clicks + 1, "a tap the emulation clicked for gets none of its own")

      // With no emulation, a slow finger drag that the list scrolls along with (the row stays under the finger): it
      // clicks nothing, though the finger hardly moved on the row.
      let aRow = try ctx.unwrap(await ctx.rowFrame(d, ids["a"]), "row a")
      let from = NSPoint(x: aRow.midX, y: aRow.midY)
      let clip = try ctx.unwrap(TouchChrome.hit(from, in: w)?.enclosingScrollView?.contentView, "the page list's clip view")
      let origin = clip.bounds.origin
      ctx.onCleanup { clip.setBoundsOrigin(origin) }
      var moved: CGFloat = 0
      await fingers.dragOnly(from: from, to: NSPoint(x: from.x, y: from.y - 40), steps: 20, stepPause: 0.03) {
        // The list follows the finger down: its rows move as far as the finger did.
        moved += 2
        clip.setBoundsOrigin(NSPoint(x: origin.x, y: origin.y + (clip.isFlipped ? -moved : moved)))
      }
      clip.setBoundsOrigin(origin)
      await ctx.sleep(TouchChrome.tapWait + 0.2)
      ctx.expect(app.displayedPrimaryTab?.id.uuidString == ids["b"], "a slow finger drag on the list selects no row",
                 app.displayedPrimaryTab?.id.uuidString ?? "nil")
      ctx.expectEqual(TouchChrome.fedSequences, clicks + 1, "and stands in for no press")

      // Two quick taps with no emulation, the second landing before the first's wait is over: both click.
      let cNow = try ctx.unwrap(await ctx.rowFrame(d, ids["c"]), "row c")
      let bNow = try ctx.unwrap(await ctx.rowFrame(d, ids["b"]), "row b")
      var currents: [String] = []
      await fingers.quickTaps([NSPoint(x: cNow.midX, y: cNow.midY), NSPoint(x: bNow.midX, y: bNow.midY)]) {
        if let id = app.displayedPrimaryTab?.id.uuidString, currents.last != id { currents.append(id) }
      }
      try await ctx.waitUntil("the second quick tap makes b current", timeout: 3) {
        app.displayedPrimaryTab?.id.uuidString == ids["b"]
      }
      ctx.expectEqual(TouchChrome.fedSequences, clicks + 3, "both quick taps clicked (current in turn: \(currents))")

      ctx.expect(TouchMode.shared.fingerMode, "finger mode after a finger's tap")
      await ctx.sleep(0.5)   // ⋯ waits 0.3 s on a mouse's hover
      ctx.expect(hoveredID() == nil, "the tap hovers no row", hoveredID() ?? "nil")
      try await ctx.waitUntil("the current row shows ✓ and ⋯ at rest", timeout: 2) {
        control("done", ids["b"]) != nil && control("options", ids["b"]) != nil
      }
      ctx.capture(w, "touch-current-row-actions")
      ctx.expect(control("done", ids["a"]) == nil, "the row left shows no ✓")

      // A real move: finger mode ends, the row under the pointer hovers, the current row's actions go.
      let c = try ctx.unwrap(await ctx.rowFrame(d, ids["c"]), "row c")
      await E2EInput.hover(to: NSPoint(x: c.midX, y: c.midY), in: w)
      try await ctx.waitUntil("a real move ends finger mode and hovers the row under it", timeout: 2) {
        !TouchMode.shared.fingerMode && hoveredID() == ids["c"]
      }
      try await ctx.waitUntil("the current row's ✓ goes with finger mode", timeout: 2) { control("done", ids["b"]) == nil }
      await E2EInput.hover(to: away, in: w)

      // A finger's press just past the current row's ✓ (off the button): the page is marked done. A tap on the current
      // row first brings finger mode back.
      await fingers.tap(at: NSPoint(x: b.minX + 40, y: b.midY))
      try await ctx.waitUntil("✓ at rest again", timeout: 2) { control("done", ids["b"]) != nil }
      let done = try await ctx.waitUntilSteady("✓ settled", timeout: 3) { control("done", ids["b"]) }
      // The button's own edge, as a press finds it (its frame, not its glyph's), then 4 pt past it.
      @MainActor func onButton(_ x: CGFloat) -> Bool {
        var v = TouchChrome.hit(NSPoint(x: x, y: done.midY), in: w)
        while let at = v, !(at is TabActionButton) { v = at.superview }
        return v != nil
      }
      var edge = done.midX
      while onButton(edge + 1), edge < done.maxX + 20 { edge += 1 }
      let press = NSPoint(x: edge + 4, y: done.midY)
      ctx.expect(onButton(done.midX), "a press finds ✓ at its middle", chain(TouchChrome.hit(NSPoint(x: done.midX, y: done.midY), in: w)))
      ctx.expect(!onButton(press.x), "the press is off the button")
      await fingers.tap(at: press)
      try await ctx.waitUntil("the press 4 pt past ✓ marks b done", timeout: 3) {
        UUID(uuidString: ids["b"]).flatMap(app.findTab)?.workspace == nil
      }
      // The sequence's line is written once its lift's window has passed.
      try await ctx.waitUntil("the order line says the press was moved", timeout: 2) {
        TouchChrome.lastOrder?.contains("snapped=true") == true
      }

    }

    s.test("touch chrome: a finger's drag on a page row picks nothing up; a hold then a move carries the row to a new place; a carry whose lift never comes drops at a mouse move; a hold lifted opens the row's menu and clicks nothing; on the top strip a finger's drag opens no pill and a hold lifted opens the pill's menu without opening it",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Touch hold", tree: [("a", []), ("b", []), ("c", []), ("d", [])])
      try await ctx.clickRow(d, w, ids["d"])
      let fingers = try ctx.unwrap(ChromeFingers(w), "the window's touch recognizer")
      let away = try self.awayFromSidebar(w)
      ctx.onCleanup { await E2EInput.hover(to: away, in: w) }
      @MainActor func order() -> [String] {
        (app.currentWorkspace?.tabs ?? []).map(\.id.uuidString).filter { [ids["a"], ids["b"], ids["c"], ids["d"]].contains($0) }
      }
      let before = order()
      ctx.expectEqual(before, [ids["a"], ids["b"], ids["c"], ids["d"]], "the rows start in order")

      // A plain drag down from a (as a finger scrolling the list): nothing is picked up, the order stays.
      let a = try ctx.unwrap(await ctx.rowFrame(d, ids["a"]), "row a")
      var picked = false
      await fingers.drag(from: NSPoint(x: a.midX, y: a.midY), to: NSPoint(x: a.midX, y: a.midY - 90), steps: 12) {
        picked = picked || app.sidebar.isDragging
      }
      await ctx.sleep(0.3)
      ctx.expect(!picked, "a finger's drag picks no row up")
      ctx.expectEqual(order(), before, "and moves none")

      // Hold a, then move it below c: carried as a mouse drag carries it, dropped there.
      let c = try ctx.unwrap(await ctx.rowFrame(d, ids["c"]), "row c")
      let aNow = try ctx.unwrap(await ctx.rowFrame(d, ids["a"]), "row a")
      let to = NSPoint(x: aNow.midX, y: c.minY + 6)
      let path = (1...20).map { i in NSPoint(x: aNow.midX, y: aNow.midY + (to.y - aNow.midY) * CGFloat(i) / 20) }
      let holdAt = NSPoint(x: aNow.midX, y: aNow.midY)
      ctx.expect(TouchChrome.canHold(at: holdAt, in: w), "a row can be held", chain(TouchChrome.hit(holdAt, in: w)))
      var heldState = ""
      await fingers.hold(at: holdAt, then: path, held: {
        let r = fingers.recognizer as? TouchChromeRecognizer
        heldState = "\(fingers.recognizer.state.rawValue) fingers=\(r?.activeContacts ?? -1) keptResets=\(r?.keptResets ?? -1) timer=\(r?.holdTrace.joined(separator: ",") ?? "")"
      }) {
        picked = picked || app.sidebar.isDragging
      }
      // (Its state stays possible here: AppKit takes a state change only for touches it tracks, not these stand-ins.)
      ctx.expect(heldState.hasSuffix("armed,fired"), "the hold's timer fires with the finger still", heldState)
      do {
        try await ctx.waitUntil("the drop ends the drag", timeout: 3) { !app.sidebar.isDragging }
      } catch {
        ctx.expect(false, "the hold's own events", TouchChrome.ownTrace.joined(separator: " "))
        throw error
      }
      ctx.expect(picked, "a held row moved is picked up", TouchChrome.ownTrace.joined(separator: " "))
      try await ctx.waitUntil("the held row lands below c", timeout: 3) {
        let now = order()
        return (now.firstIndex(of: ids["a"]) ?? -1) > (now.firstIndex(of: ids["c"]) ?? 99)
      }
      try await ctx.waitUntil("the order line says the hold carried", timeout: 2) { TouchChrome.lastOrder?.contains("hold=carried") == true }

      // A carry whose lift never comes (a menu's loop or a closing window took it): the next plain mouse move drops what
      // it carried and gives the mouse back, so nothing stays picked up and a mouse drag can reorder again.
      let cNow = try ctx.unwrap(await ctx.rowFrame(d, ids["c"]), "row c")
      let cAt = NSPoint(x: cNow.midX, y: cNow.midY)
      await fingers.holdWithoutLift(at: cAt, then: (1...8).map { NSPoint(x: cAt.x, y: cAt.y - CGFloat($0) * 4) })
      ctx.expect(app.sidebar.isDragging, "the held row is carried", TouchChrome.ownTrace.joined(separator: " "))
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("a mouse move with the lift missed drops the carried row", timeout: 3) { !app.sidebar.isDragging }
      try await ctx.waitUntil("the order line says the lift was missed", timeout: 2) {
        TouchChrome.lastOrder?.contains("missed-lift") == true
      }
      ctx.expect(!TouchChrome.blocksPickUp, "the mouse picks up again")

      // Hold b and lift: its menu opens, and b isn't made current (the press let go off it).
      let menus = E2EMenuWatch()
      defer { menus.stop() }
      let bRow = try ctx.unwrap(await ctx.rowFrame(d, ids["b"]), "row b")
      let opened = menus.opened.count
      await fingers.hold(at: NSPoint(x: bRow.midX, y: bRow.midY), then: [])
      try await ctx.waitUntil("a hold lifted opens the row's menu", timeout: 3) { menus.opened.count > opened }
      let menu = try ctx.unwrap(menus.opened.last, "the row's menu")
      let titles = menu.items.map(\.title)
      ctx.expect(titles.contains("Rename"), "it's the page's menu", "\(titles)")
      menu.cancelTracking()
      await ctx.sleep(0.4)
      ctx.expect(app.displayedPrimaryTab?.id.uuidString == ids["d"], "the hold made no row current",
                 app.displayedPrimaryTab?.id.uuidString ?? "nil")

      // On the top strip: a finger's drag across b's pill scrolls the row and opens no page, and a hold on it lifted
      // opens its menu without opening b (the hold lets the press go off the pill).
      let layout = app.layout
      let (floating, shown, placement) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, app.sidebarPlacement)
      ctx.onCleanup {
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      app.setLeftPanel(showing: true, floating: false)
      app.sidebarPlacement = .top
      @MainActor func pill(_ id: String?) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id ?? "")", in: w) }
      try await ctx.waitUntil("b has its pill on the top strip", timeout: 3) { pill(ids["b"]) != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b's pill", timeout: 3) { pill(ids["b"]) }
      let bPill = try ctx.unwrap(pill(ids["b"]), "b's pill")
      picked = false
      await fingers.drag(from: NSPoint(x: bPill.midX, y: bPill.midY), to: NSPoint(x: bPill.midX - 60, y: bPill.midY), steps: 10) {
        picked = picked || app.sidebar.isDragging
      }
      await ctx.sleep(0.4)
      ctx.expect(!picked, "a finger's drag picks no pill up")
      ctx.expect(app.displayedPrimaryTab?.id.uuidString == ids["d"], "a finger's drag across a pill opens no page",
                 app.displayedPrimaryTab?.id.uuidString ?? "nil")
      try await ctx.waitUntilSteady("b's pill after the drag", timeout: 3) { pill(ids["b"]) }
      let bPillNow = try ctx.unwrap(pill(ids["b"]), "b's pill after the drag")
      let pillAt = NSPoint(x: bPillNow.midX, y: bPillNow.midY)
      ctx.expect(TouchChrome.canHold(at: pillAt, in: w), "a pill can be held", chain(TouchChrome.hit(pillAt, in: w)))
      let pillMenus = menus.opened.count
      await fingers.hold(at: pillAt, then: [])
      try await ctx.waitUntil("a hold lifted opens the pill's menu", timeout: 3) { menus.opened.count > pillMenus }
      menus.opened.last?.cancelTracking()
      await ctx.sleep(0.4)
      ctx.expect(app.displayedPrimaryTab?.id.uuidString == ids["d"], "the hold opened no pill",
                 app.displayedPrimaryTab?.id.uuidString ?? "nil")
    }

    // In front: the divider takes no press that would only bring the window forward (no first mouse), as for the mouse.
    s.test("touch chrome: a finger's drag on the sidebar's edge with no emulated mouse resizes the sidebar by the finger's own drag, and a still hold there changes nothing",
           timeout: 60, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let fingers = try ctx.unwrap(ChromeFingers(w), "the window's touch recognizer")
      let shownBefore = app.layout.showLeftPanel, floatingBefore = app.layout.leftPanelFloatingEnabled
      ctx.onCleanup { app.setLeftPanel(showing: shownBefore, floating: floatingBefore) }
      app.setLeftPanel(showing: true, floating: false)
      try await self.sidebarAtRest(ctx, in: w)
      var dragging = false
      let layout = app.layout
      let width0 = layout.leftPanelWidth
      ctx.onCleanup { layout.leftPanelWidth = width0 }
      let divider = try ctx.unwrap(E2EViewFrames.frame("sidebar.divider", in: w), "the sidebar's divider")
      // A point a press reaches the divider at (the page card can cover part of its hit area).
      @MainActor func onDivider(_ p: NSPoint) -> Bool {
        var v = TouchChrome.hit(p, in: w)
        while let at = v, !(at is SidebarDivider) { v = at.superview }
        return v != nil
      }
      let ys = stride(from: divider.midY, to: divider.minY + 20, by: -24).map { $0 }
      let grab = try ctx.unwrap(ys.lazy.compactMap { y in
        stride(from: divider.minX, through: divider.maxX, by: 1).lazy.map { NSPoint(x: $0, y: y) }.first(where: onDivider)
      }.first, "a point on the divider a press reaches (\(NSStringFromRect(divider)): \(chain(TouchChrome.hit(NSPoint(x: divider.midX, y: divider.midY), in: w))))")
      let fedBefore = TouchChrome.fedSequences
      // Outward: right for a sidebar on the left, left for one on the right.
      let outward: CGFloat = layout.sidebarOnRight ? -40 : 40
      await fingers.dragOnly(from: grab, to: NSPoint(x: grab.x + outward, y: grab.y), steps: 12) {
        dragging = dragging || app.sidebar.dividerDragging
      }
      do {
        try await ctx.waitUntil("a touch-only drag on the divider widens the sidebar", timeout: 3) {
          layout.leftPanelWidth > width0 + 20
        }
      } catch {
        ctx.expect(false, "the fed drag", "divider dragging \(dragging), fed \(TouchChrome.fedSequences - fedBefore), width \(width0) → \(layout.leftPanelWidth), "
                   + "order \(TouchChrome.lastOrder ?? "nil"), own \(TouchChrome.ownTrace.joined(separator: " "))")
        throw error
      }
      ctx.expectEqual(TouchChrome.fedSequences, fedBefore + 1, "the drag was the finger's own")
      layout.leftPanelWidth = width0
      ctx.expect(dragging, "the divider took the finger's own drag")

      // A still hold on the divider, or beside it where the press reaches it (on nothing a hold refuses), then a lift,
      // with no emulation: the divider's press lets go where it was, so the sidebar keeps its width and stays out, and
      // no menu opens. (Let go off every view, the divider reads a width under the narrowest: the sidebar hides, or
      // Focus comes on.)
      @MainActor func onTarget(_ p: NSPoint) -> Bool {
        var v = TouchChrome.hit(p, in: w)
        while let at = v, !(at is FingerTarget) { v = at.superview }
        return v != nil
      }
      let inward: CGFloat = layout.sidebarOnRight ? 1 : -1
      let beside = (1...12).lazy.map { NSPoint(x: grab.x + inward * CGFloat($0), y: grab.y) }
        .first { !onTarget($0) && TouchChrome.canHold(at: $0, in: w) }
      let focusBefore = app.focus.focusMode
      ctx.onCleanup { if app.focus.focusMode != focusBefore { _ = app.focus.setFocusMode(focusBefore) } }
      for (name, at) in [("on the divider", grab)] {
        try await ctx.waitUntil("the sidebar is back at its width", timeout: 3) { layout.leftPanelWidth == width0 }
        // The divider settles after the width comes back: wait until a press there reaches it, shown, and may hold.
        try await ctx.waitUntil("a press \(name) reaches the shown divider and may hold", timeout: 3) {
          var v = TouchChrome.hit(at, in: w)
          while let view = v, !(view is FingerTarget) { v = view.superview }
          return v is SidebarDivider && (v?.alphaValue ?? 0) > 0.01 && TouchChrome.canHold(at: at, in: w)
        }
        let menus = E2EMenuWatch()
        defer { menus.stop() }
        await fingers.holdOnly(at: at)
        await ctx.sleep(0.3)
        let opened = menus.opened.count
        menus.opened.forEach { $0.cancelTracking() }
        let detail = "shown \(layout.showLeftPanel), focus \(focusBefore) → \(app.focus.focusMode), width \(width0) → "
          + "\(layout.leftPanelWidth), menus \(opened), hold \((fingers.recognizer as? TouchChromeRecognizer)?.holdTrace.joined(separator: ",") ?? ""), "
          + "order \(TouchChrome.lastOrder ?? "nil"), own \(TouchChrome.ownTrace.joined(separator: " "))"
        ctx.log("still hold \(name): \(detail)")
        ctx.expect(layout.showLeftPanel && app.focus.focusMode == focusBefore && layout.leftPanelWidth == width0 && opened == 0,
                   "a still hold \(name) leaves the sidebar as it was and opens no menu", detail)
        if app.focus.focusMode != focusBefore { _ = app.focus.setFocusMode(focusBefore) }
        if !layout.showLeftPanel { app.setLeftPanel(showing: true, floating: false) }
        layout.leftPanelWidth = width0
      }
      // (Usually there's none: the list's scroller lies along the divider, and a hold doesn't start on a scroller.)
      ctx.log("divider: hold \(TouchChrome.canHold(at: grab, in: w)) at \(chain(TouchChrome.hit(grab, in: w))); beside: "
              + (beside.map { "\($0.x) on \(chain(TouchChrome.hit($0, in: w)))" } ?? "none"))
    }

    s.test("touch chrome: a finger swiping in from the window's left edge brings the hidden sidebar out, and a finger landing on the page puts it away",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let fingers = try ctx.unwrap(ChromeFingers(w), "the window's touch recognizer")
      let layout = app.layout
      let (floating, shown, onRight) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, layout.sidebarOnRight)
      ctx.onCleanup {
        layout.leftPanelFloatingEnabled = floating
        layout.showLeftPanel = shown
      }
      try ctx.require(!onRight && layout.sidebarPlacement != .top && layout.sidebarPlacement != .bottom, "the sidebar on the left")
      layout.leftPanelFloatingEnabled = true
      withAppAnimation(.fastSnap) { layout.showLeftPanel = false }
      try await ctx.waitUntil("the sidebar is hidden", timeout: 3) { !layout.showLeftPanel }
      let h = try ctx.unwrap(w.contentView, "content").bounds.height
      // Along the edge: nothing.
      await fingers.swipe(from: NSPoint(x: 4, y: h / 2), to: NSPoint(x: 8, y: h / 2 - 80))
      await ctx.sleep(0.3)
      ctx.expect(!layout.showLeftPanel, "a swipe along the edge brings nothing")
      await fingers.swipe(from: NSPoint(x: 4, y: h / 2), to: NSPoint(x: 70, y: h / 2 + 4))
      try await ctx.waitUntil("a swipe in from the left edge brings the sidebar out", timeout: 2) { layout.showLeftPanel }
      await ctx.sleep(0.4)
      ctx.capture(w, "touch-edge-sidebar")
      ctx.expect(layout.showLeftPanel, "it stays out with the finger lifted")
      let width = try ctx.unwrap(w.contentView, "content").bounds.width
      await fingers.touchOnly(at: NSPoint(x: width - 60, y: h / 2))
      try await ctx.waitUntil("a finger on the page puts it away", timeout: 2) { !layout.showLeftPanel }
    }

    s.test("touch chrome pixel: the current page row at rest, finger mode, light and dark",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await PixelExtra.rig(ctx)
      let (_, tabs) = try await PixelShell.workspace(r, "Touch", [try PixelShell.tabPage(r, 1), try PixelShell.tabPage(r, 2),
                                                                  try PixelShell.tabPage(r, 3), try PixelShell.tabPage(r, 4)])
      try await PixelShell.show(r, tabs[1])
      await ctx.sleep(0.5)
      let f = try ctx.unwrap(await ctx.rowFrame(r.d, tabs[1]), "current row frame")
      let fingers = try ctx.unwrap(ChromeFingers(r.w), "the window's touch recognizer")
      ctx.onCleanup { r.app.colorScheme = r.savedScheme }
      for look in [PixelShell.Look.light, .dark] {
        r.app.colorScheme = look == .light ? .light : .dark
        await PixelShell.park(r, in: r.w)
        await ctx.sleep(0.4)
        ctx.capture(r.w, "pixel/extra/touch-row/rest/\(look.rawValue)")
        await fingers.tap(at: NSPoint(x: f.midX, y: f.midY))
        await ctx.sleep(0.9)
        ctx.capture(r.w, "pixel/extra/touch-row/finger/\(look.rawValue)")
      }
    }
  }

  /// A point over the page, off the sidebar, in `w`.
  @MainActor fileprivate func awayFromSidebar(_ w: NSWindow) throws -> NSPoint {
    guard let content = w.contentView else { throw E2EFailure(description: "no content view") }
    return NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY)
  }
}

/// Stand-in touches for a window's touch recognizer (`TouchChromeRecognizer`), each followed by the mouse events AppKit
/// emulates for it, at the same points, as AppKit sends them to a view that isn't touch-aware.
@MainActor
struct ChromeFingers {
  let window: NSWindow
  let recognizer: NSGestureRecognizer

  init?(_ window: NSWindow) {
    guard let r = TouchChrome.recognizer(in: window) else { return nil }
    self.window = window
    recognizer = r
  }

  private func touch(_ p: NSPoint, _ phase: NSTouch.Phase) {
    // A sequence after one that ended or failed: AppKit resets a recognizer once it's done, outside the touch calls
    // these stand-ins make.
    if phase == .began, (recognizer as? TouchChromeRecognizer)?.activeContacts == 0, recognizer.state != .possible {
      recognizer.reset()
      if recognizer.state != .possible { recognizer.state = .possible }
    }
    let event = FakeTouchEvent(touches: [FakeTouch(E2ETouch.Finger(id: 7, at: p), phase: phase)])
    switch phase {
    case .began: recognizer.touchesBegan(with: event)
    case .moved: recognizer.touchesMoved(with: event)
    case .ended: recognizer.touchesEnded(with: event)
    default: recognizer.touchesCancelled(with: event)
    }
  }

  private func mouse(_ type: NSEvent.EventType, _ p: NSPoint) {
    let up = type == .mouseMoved || type == .leftMouseUp
    if let e = E2EInput.mouseEvent(type, at: p, in: window, clickCount: type == .mouseMoved ? 0 : 1, pressure: up ? 0 : 1) {
      E2EInput.dispatch(e)
    }
  }

  private func pause(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

  /// A tap: the touch, then the emulation's move, press and release.
  func tap(at p: NSPoint) async {
    touch(p, .began)
    mouse(.mouseMoved, p)
    mouse(.leftMouseDown, p)
    await pause(0.08)
    touch(p, .ended)
    mouse(.leftMouseUp, p)
    await pause(0.15)
  }

  /// A one-finger drag: the touch's moves, each with the emulation's mouse drag. `step` runs after each move.
  func drag(from a: NSPoint, to b: NSPoint, steps: Int, step: @MainActor () -> Void = {}) async {
    touch(a, .began)
    mouse(.mouseMoved, a)
    mouse(.leftMouseDown, a)
    await pause(0.05)
    var last = a
    for i in 1...steps {
      let t = CGFloat(i) / CGFloat(steps)
      last = NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
      touch(last, .moved)
      mouse(.leftMouseDragged, last)
      await pause(0.016)
      step()
    }
    touch(last, .ended)
    mouse(.leftMouseUp, last)
    await pause(0.15)
  }

  /// A hold: still for 0.65 s, then along `path` and lifted. The emulation's release after the lift still comes, as it
  /// may on a device (the hold drops it).
  func hold(at a: NSPoint, then path: [NSPoint], held: @MainActor () -> Void = {}, step: @MainActor () -> Void = {}) async {
    touch(a, .began)
    mouse(.mouseMoved, a)
    mouse(.leftMouseDown, a)
    await pause(0.65)
    held()
    var last = a
    for p in path {
      touch(p, .moved)
      last = p
      await pause(0.016)
      step()
    }
    await pause(0.1)
    touch(last, .ended)
    mouse(.leftMouseUp, last)
    await pause(0.2)
  }

  /// A hold moved along `path` whose lift never comes, as when a modal loop swallows it.
  func holdWithoutLift(at a: NSPoint, then path: [NSPoint]) async {
    touch(a, .began)
    mouse(.mouseMoved, a)
    mouse(.leftMouseDown, a)
    await pause(0.65)
    for p in path {
      touch(p, .moved)
      await pause(0.016)
    }
    await pause(0.2)
  }

  /// A swipe the page's own recognizer has: touches only, no emulation.
  func swipe(from a: NSPoint, to b: NSPoint, steps: Int = 10) async {
    touch(a, .began)
    var last = a
    for i in 1...steps {
      let t = CGFloat(i) / CGFloat(steps)
      last = NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
      touch(last, .moved)
      await pause(0.016)
    }
    touch(last, .ended)
    await pause(0.1)
  }

  /// A one-finger drag with touches only, still for a moment first (the emulation would have pressed by then): what
  /// the system sends when it emulates no mouse.
  func dragOnly(from a: NSPoint, to b: NSPoint, steps: Int, stepPause: TimeInterval = 0.016, step: @MainActor () -> Void = {}) async {
    touch(a, .began)
    await pause(TouchChrome.feedWait + 0.05)
    var last = a
    for i in 1...steps {
      let t = CGFloat(i) / CGFloat(steps)
      last = NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
      touch(last, .moved)
      step()
      await pause(stepPause)
    }
    touch(last, .ended)
    await pause(0.15)
  }

  /// Taps with touches only, each landing 30 ms after the last lifted (inside a tap's wait for the emulation). `step`
  /// runs every 10 ms until 0.4 s after the last.
  func quickTaps(_ points: [NSPoint], step: @MainActor () -> Void = {}) async {
    for p in points {
      touch(p, .began)
      await pause(0.03)
      step()
      touch(p, .ended)
      await pause(0.03)
      step()
    }
    for _ in 0..<40 {
      await pause(0.01)
      step()
    }
  }

  /// A finger down and up with touches only: on a page (its own recognizer has it), or a tap the system sends no
  /// emulated click for.
  /// A finger held still past a hold's wait, then lifted, with touches only.
  func holdOnly(at p: NSPoint) async {
    touch(p, .began)
    await pause(0.65)
    touch(p, .ended)
    await pause(0.15)
  }

  func touchOnly(at p: NSPoint) async {
    touch(p, .began)
    await pause(0.06)
    touch(p, .ended)
    await pause(0.1)
  }
}

/// A view and the classes above it, for a failure's detail.
@MainActor
private func chain(_ view: NSView?) -> String {
  var names: [String] = []
  var v = view
  while let at = v, names.count < 8 {
    names.append(String(describing: type(of: at)))
    v = at.superview
  }
  return names.isEmpty ? "nothing" : names.joined(separator: " < ")
}
