#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Dew's tooltips: a bubble of their own (`ToolTipWindow`) in the page rows' glass emboss, with no pointer, a little
/// off the control on the side its call site names, centered on it, slid to stay on the screen, and out past the whole
/// row for a control in a row.
extension UISuites {
  func addToolTipTests(_ s: E2ESuite) {
    // In front: Dew's tooltips show only while it is the active app.
    s.test("tooltips: own bubble with no tip, below, above and beside its control; on screen at the screen's edge; past the row for a row's button",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let t = try await ctx.workspace(d, "Tips", tree: [("a", []), ("b", [])])
      try await ctx.clickRow(d, w, t["a"])
      try await ctx.env.ensureForeground(w)
      let restored = w.frame
      ctx.onCleanup { w.setFrame(restored, display: true) }
      await UISuites.keepOffScreenEdges(w, ctx)
      let startFrame = w.frame
      let gap = DewToolTipMetrics.gap

      @MainActor func shown() -> ToolTipWindow? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      /// Moves the pointer off every control, over the page (no tooltips there).
      @MainActor func away(_ label: String) async throws {
        await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
        try await ctx.waitUntil("\(label): no tooltip before", timeout: 3) { shown() == nil }
        // Past the half second in which the next tooltip shows at once.
        await ctx.sleep(0.6)
      }
      /// Waits for the tooltip of `control` (window points) under the pointer and saves the screen around both.
      @MainActor func tooltip(_ label: String, _ control: NSRect) async throws -> (DewToolTipLayout, NSRect) {
        do {
          try await ctx.waitUntil("\(label): its tooltip shows", timeout: 3) { shown()?.layout != nil }
        } catch {
          // A tooltip shows only while Dew is the active app: say whether it was.
          ctx.log("no tooltip: app active \(NSApp.isActive), window key \(w.isKeyWindow), front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"); last refusal: \(DewToolTipCenter.shared.lastRefusal)")
          if let other = UISuites.otherWindowTakingPointer(w, control) { throw E2EEnvBlocked(description: "\(label): \(other)") }
          throw error
        }
        await ctx.sleep(0.2)
        let tip = try ctx.unwrap(shown(), "\(label) tooltip")
        let layout = try ctx.unwrap(tip.layout, "\(label) layout")
        // The bubble is the frame's color, so its text follows the frame's scheme (the top bar turns light under a
        // light page; its tooltip's text was dark on the dark bubble).
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        ctx.expect(tip.effectiveAppearance.isDark == (app.palette.resolvedColorScheme == .dark),
                   "\(label): the text follows the frame's scheme", "\(tip.effectiveAppearance.name.rawValue), frame \(app.palette.resolvedColorScheme)")
        // The emboss's shadow is the bubble's own: the window casts none, and leaves room for it all around.
        ctx.expect(!tip.hasShadow, "\(label): the window casts no shadow")
        ctx.expect(tip.frame == layout.window && layout.window == layout.bubble.insetBy(dx: -DewToolTipMetrics.pad, dy: -DewToolTipMetrics.pad),
                   "\(label): the window is the bubble and the room for its shadow", "\(tip.frame) \(layout)")
        let onScreen = w.convertToScreen(control)
        ctx.expect(!layout.bubble.intersects(onScreen), "\(label): the bubble is off its control", "\(layout.bubble) control \(onScreen)")
        ctx.log("\(label): control \(onScreen), bubble \(layout.bubble), side \(layout.side)")
        // The tooltip's own window as AppKit draws it, in-process (`E2ECapture.drawnWindowImage`): no window server, so no
        // macOS 27 Screen Recording prompt (a screen-region capture raised it and sealed the run INVALID). It misses the
        // bubble's live glass backdrop; nothing below reads its pixels.
        ctx.capture(tip, "tooltip-\(label)", drawn: true)
        return (layout, onScreen)
      }
      /// Hovers `control` afresh and returns its tooltip.
      @MainActor func hover(_ label: String, _ control: NSRect) async throws -> (DewToolTipLayout, NSRect) {
        try await away(label)
        await E2EInput.hover(to: NSPoint(x: control.midX, y: control.midY), in: w)
        return try await tooltip(label, control)
      }

      // Below a top bar button, centered under it.
      let split = try await ctx.visibleControl("topbar.splitScreen", in: w, "split screen button")
      var (layout, control) = try await hover("top bar", split)
      ctx.expect(layout.side == .below && abs(control.minY - layout.bubble.maxY - gap) < 1, "the top bar's tooltip is just below its button",
                 "\(layout)")
      // Centered under it, or slid left where the window is by the screen's right edge.
      let visible = try ctx.unwrap(w.screen ?? NSScreen.main, "screen").visibleFrame
      ctx.expect(abs(layout.bubble.midX - control.midX) < 1 || abs(layout.bubble.maxX - (visible.maxX - DewToolTipMetrics.screenMargin)) < 1,
                 "centered under the button", "\(layout) screen \(visible)")

      // Along a row of buttons the next tooltip shows at once (as macOS's do), with no wait in between.
      let toggle = try await ctx.visibleControl("topbar.sidebarToggle", in: w, "sidebar button")
      let appState = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let toggleTitle = TopBar.sidebarToggleTitle(appState)
      let moved = CACurrentMediaTime()
      await E2EInput.hover(to: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
      try await ctx.waitUntil("the next button's tooltip shows", timeout: 3) { shown()?.rows.first?.title == toggleTitle }
      let swap = (CACurrentMediaTime() - moved) * 1000
      ctx.log("next tooltip after \(Int(swap)) ms")
      ctx.expect(swap < 250, "the next button's tooltip shows at once", "\(Int(swap)) ms")
      ctx.expect(w.childWindows?.filter { $0 is ToolTipWindow && $0.isVisible }.count == 1, "one tooltip at a time")

      // With the pointer resting on the button it goes by itself after a few seconds, and stays away until the pointer
      // has left and come back.
      try await ctx.waitUntil("the tooltip goes by itself under a resting pointer", timeout: DewToolTipTiming.lifetime(for: .hint) + 2) {
        shown() == nil
      }
      let stayed = (CACurrentMediaTime() - moved) * 1000
      ctx.expect(stayed > 4000, "after a few seconds, not sooner", "\(Int(stayed)) ms")
      await ctx.sleep(0.8)
      ctx.expect(shown() == nil, "it stays away while the pointer rests on the button")

      // The same button against the screen's right edge: still below it, slid left to stay on the screen.
      let screen = visible
      try await away("before the screen's edge")
      w.setFrameOrigin(NSPoint(x: w.frame.minX + (screen.maxX - 14) - control.midX, y: w.frame.minY))
      await ctx.sleep(0.3)
      let pushed = try await ctx.visibleControl("topbar.splitScreen", in: w, "split screen button at the screen's edge")
      (layout, control) = try await hover("top bar at the screen's edge", pushed)
      ctx.expect(layout.side == .below && abs(control.minY - layout.bubble.maxY - gap) < 1, "at the screen's edge the tooltip is still below",
                 "\(layout)")
      ctx.expect(abs(layout.bubble.maxX - (screen.maxX - DewToolTipMetrics.screenMargin)) < 1, "the bubble stops at the screen's edge",
                 "\(layout.bubble) screen \(screen)")
      // The window moves its button away from under the pointer, with no hover change: the tooltip goes. (Well away:
      // back to where the window started can be a few points, the button still under the pointer.)
      w.setFrameOrigin(NSPoint(x: w.frame.minX, y: w.frame.minY - 120))
      try await ctx.waitUntil("the tooltip goes when its button moves away with the window", timeout: 2) { shown() == nil }
      w.setFrame(startFrame, display: true)
      await ctx.sleep(0.3)
      // The same while it still waits: it never shows beside a button the pointer is no longer on.
      try await away("before a move while it waits")
      let waiting = try await ctx.visibleControl("topbar.splitScreen", in: w, "split screen button, back")
      await E2EInput.hover(to: NSPoint(x: waiting.midX, y: waiting.midY), in: w)
      w.setFrameOrigin(NSPoint(x: w.frame.minX, y: w.frame.minY - 120))
      await ctx.sleep(0.8)
      ctx.expect(shown() == nil, "no tooltip beside a button that moved away while its tooltip waited")
      w.setFrame(startFrame, display: true)
      await ctx.sleep(0.3)

      // Beside a workspace tile of Classic sidebar's column: on the tile's right, level with it. (The workspace row's tiles
      // have theirs below them, and a click there closes the row: the row's tests.) Classic sidebar for this part only.
      await ctx.classicSidebarOn()
      let tile = try await ctx.visibleWorkspaceTile(d, w, try ctx.unwrap(d.e2eCurrentWorkspaceID(), "workspace"))
      (layout, control) = try await hover("workspace tile", tile)
      // What the cursor reads over a button known to show the hand (`dewPointerStyle(.link)` on the tile itself).
      @MainActor func handShown() -> Bool {
        let hand = NSCursor.pointingHand.image.tiffRepresentation
        return [NSCursor.current, NSCursor.currentSystem].contains { $0 === NSCursor.pointingHand || $0?.image.tiffRepresentation == hand }
      }
      await ctx.sleep(0.3)
      let tileHand = handShown()
      ctx.expect(layout.side == .trailing && abs(layout.bubble.minX - control.maxX - gap) < 4, "the tile's tooltip is right by its right side",
                 "\(layout)")
      ctx.expect(abs(layout.bubble.midY - control.midY) < 1, "level with the tile", "\(layout)")
      // The window moves a little, the tile still under the pointer (a mini-window settling as it opens): the bubble
      // stays by its tile.
      let rested = layout.bubble
      w.setFrameOrigin(NSPoint(x: startFrame.minX + 3, y: startFrame.minY - 3))
      try await ctx.waitUntil("the bubble follows its tile as the window moves", timeout: 2) {
        guard let bubble = shown()?.layout?.bubble else { return false }
        return abs(bubble.minX - rested.minX - 3) < 1 && abs(bubble.minY - rested.minY + 3) < 1
      }
      w.setFrame(startFrame, display: true)
      try await ctx.waitUntil("and back", timeout: 2) { shown()?.layout?.bubble == rested }
      // A click takes it away (the person is acting, not asking), until the pointer leaves the tile and comes back.
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      try await ctx.waitUntil("the tooltip goes with the click", timeout: 2) { shown() == nil }
      await ctx.sleep(0.8)
      ctx.expect(shown() == nil, "it stays away while the pointer rests on the tile")
      (layout, control) = try await hover("workspace tile again", tile)
      // Dragging the tile, pointer still over it: no hover change comes, and the tooltip rode along beside the ghost.
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      var duringDrag: (dragging: Bool, tip: Bool)?
      await E2EInput.drag(from: NSPoint(x: tile.midX, y: tile.midY), to: NSPoint(x: tile.midX, y: tile.midY - 14), in: w,
                          duration: 0.2) { step, _ in
        guard step == 24 else { return }
        await ctx.sleep(0.3)
        duringDrag = (app.sidebar.workspaceDrag != nil, shown() != nil)
      }
      ctx.expect(duringDrag?.dragging == true, "the tile is being dragged", "\(String(describing: duringDrag))")
      ctx.expect(duringDrag?.tip == false, "no tooltip while a tile is dragged", "\(String(describing: duringDrag))")
      await ctx.sleep(0.3)
      app.setBoolPreference(.classicSidebar, false)
      await E2EInput.settle(0.3)

      // A page row's lock: out past the whole row, level with the lock, so it never covers the row's ✓.
      let rowID = try ctx.unwrap(t["b"], "row")
      let row = try ctx.unwrap(await ctx.rowFrame(d, rowID), "page row")
      try await away("page row")
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("the hovered row shows its lock", timeout: 3) { E2EViewFrames.visibleFrame("tabRow.lock.\(rowID)", in: w) != nil }
      await ctx.sleep(0.3)
      let lock = try ctx.unwrap(E2EViewFrames.visibleFrame("tabRow.lock.\(rowID)", in: w), "the row's lock")
      await E2EInput.hover(to: NSPoint(x: lock.midX, y: lock.midY), in: w)
      (layout, control) = try await tooltip("page row lock", lock)
      let rowOnScreen = w.convertToScreen(row)
      ctx.expect(layout.side == .trailing && layout.bubble.minX >= rowOnScreen.maxX + gap - 1, "the lock's tooltip is out past its row",
                 "\(layout.bubble) row \(rowOnScreen)")
      ctx.expect(abs(layout.bubble.midY - control.midY) < 1, "level with the lock", "\(layout)")

      // Classic sidebar, the pointer on a pinned page's pin with its tooltip up, and a switch to a workspace with no
      // pinned pages: the row under the pointer shows another page, its pin gone at once. The bubble goes (that row's
      // page isn't hovered), and the pointer coming back onto that row's ✓, where the pin was, keeps the page's card away.
      await ctx.classicSidebarOn()
      let tips = try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "Tips")
      let pinnedTab = try ctx.unwrap(UUID(uuidString: rowID).flatMap(app.findTab), "b")
      app.actions.togglePin(pinnedTab, notify: false)
      ctx.onCleanup { if pinnedTab.pinned { app.actions.togglePin(pinnedTab, notify: false) } }
      let plain = try await ctx.workspace(d, "Tips N", tree: [("n1", []), ("n2", [])])
      let plainWorkspace = try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: plain.ws)!), "Tips N")
      app.actions.goToWorkspace(tips)
      try await ctx.waitUntil("Tips is in front", timeout: 3) { app.currentWorkspace === tips }
      try await away("pinned page's pin")
      let pinnedRow = try ctx.unwrap(await ctx.rowFrame(d, rowID), "b's row, pinned")
      await E2EInput.hover(to: NSPoint(x: pinnedRow.midX, y: pinnedRow.midY), in: w)
      try await ctx.waitUntil("b's pin shows", timeout: 3) { E2EViewFrames.visibleFrame("tabRow.lock.\(rowID)", in: w) != nil }
      await ctx.sleep(0.3)
      let pin = try ctx.unwrap(E2EViewFrames.visibleFrame("tabRow.lock.\(rowID)", in: w), "b's pin")
      await E2EInput.hover(to: NSPoint(x: pin.midX, y: pin.midY), in: w)
      _ = try await tooltip("pinned page's pin", pin)
      let spot = NSPoint(x: pin.midX, y: pin.midY)
      app.actions.goToWorkspace(plainWorkspace)
      do {
        try await ctx.waitUntil("the pin's tooltip goes with the pin a switch took away", timeout: 1) { shown() == nil }
      } catch {
        ctx.capture(w, "pin-tooltip-after-switch")
        throw error
      }
      var under: String?
      for id in plain.order {
        if let row = await ctx.rowFrame(d, id), row.contains(NSPoint(x: row.midX, y: pin.midY)) { under = id }
      }
      let nID = try ctx.unwrap(under, "N's row where b's pin was")
      // Off the row, back onto its title (its ✓ comes with its hover), and onto the ✓ where the pin was, before the row's
      // long hover shows its own pin elsewhere.
      let nRow = try ctx.unwrap(await ctx.rowFrame(d, nID), "N's row")
      await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
      await ctx.sleep(0.6)
      await E2EInput.hover(to: NSPoint(x: nRow.minX + nRow.width * 0.3, y: nRow.midY), in: w)
      await ctx.sleep(0.1)
      await E2EInput.hover(to: spot, in: w)
      await ctx.sleep(0.6)
      let done = E2EViewFrames.visibleFrame("tabRow.done.\(nID)", in: w)
      ctx.log("b's pin was at \(pin); N's ✓ is at \(String(describing: done))")
      ctx.expect(done?.contains(spot) == true, "that row's ✓ is where the pin was", "\(String(describing: done))")
      ctx.expect(app.sidebar.pageButtonHoverID == UUID(uuidString: nID), "the pointer on N's ✓, where the pin was, keeps the page's card away",
                 "\(String(describing: app.sidebar.pageButtonHoverID)) for \(nID)")
      app.actions.togglePin(pinnedTab, notify: false)
      app.actions.goToWorkspace(tips)
      app.setBoolPreference(.classicSidebar, false)
      await E2EInput.settle(0.3)

      // Above the update card's Restart now, at the sidebar's bottom.
      // The crash note would take the card's place.
      let previousUpdate = app.readyUpdateVersion, previousNote = app.crashNote
      ctx.onCleanup {
        app.readyUpdateVersion = previousUpdate
        app.crashNote = previousNote
      }
      app.crashNote = nil
      app.readyUpdateVersion = "9.9.9"
      // It slides in from the bottom edge: in sight once it's in.
      try await ctx.waitUntil("the update card is in", timeout: 3) { E2EViewFrames.visibleFrame("sidebar.updateReady.restart", in: w) != nil }
      await ctx.sleep(0.3)
      let restart = try await ctx.visibleControl("sidebar.updateReady.restart", in: w, "Restart now")
      (layout, control) = try await hover("update card", restart)
      let card = w.convertToScreen(try ctx.unwrap(E2EViewFrames.visibleFrame("sidebar.updateReady", in: w), "the update card"))
      ctx.expect(layout.side == .above && abs(layout.bubble.minY - card.maxY - gap) < 1, "the card's tooltip is just above the card",
                 "\(layout) card \(card)")
      ctx.expect(abs(layout.bubble.midX - control.midX) < 1 || layout.bubble.minX <= visible.minX + DewToolTipMetrics.screenMargin + 1,
                 "centered over the button", "\(layout)")
      // The pointing hand over it, like over every button.
      await ctx.sleep(0.3)
      let atFirst = handShown()
      // A person's pointer keeps moving: one more move within the button (the card's views change as the pointer
      // comes in, which can reset the cursor until the next move).
      await E2EInput.hover(to: NSPoint(x: restart.midX + 1, y: restart.midY + 1), in: w)
      await ctx.sleep(0.3)
      let onButton = handShown()
      ctx.log("pointer over the update card's button: hand \(atFirst) at first, \(onButton) after a move (over the workspace tile: \(tileHand)); key \(w.isKeyWindow), active \(NSApp.isActive)")
      if tileHand {
        ctx.expect(onButton, "the pointing hand over the update card's button")
      } else {
        ctx.log("no hand over the workspace tile either: the cursor can't be read here, not checked")
      }

      // The pointer goes from under the button with no exit (what a missed one looks like: the last page's title
      // tooltip stayed up beside this card's): the bubble goes by itself. And over the page, where the pointer now is,
      // the button's tooltip doesn't come back, though the button never saw the pointer leave.
      _ = try await hover("update card again", restart)
      try await ctx.waitUntil("the update card's tooltip is up", timeout: 3) { shown() != nil }
      /// Moves the pointer over the page with no event: no hover change reaches the button.
      @MainActor func leaveWithNoExit() {
        let off = w.convertPoint(toScreen: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5))
        if let primary = NSScreen.screens.first {
          E2ERealInput.warp(CGPoint(x: off.x, y: primary.frame.maxY - off.y))
        }
      }
      leaveWithNoExit()
      try await ctx.waitUntil("the bubble goes when the pointer leaves with no exit", timeout: 2) { shown() == nil }
      await ctx.sleep(1)
      ctx.expect(shown() == nil, "no tooltip for a button the pointer has left, with no exit")

      // The same while it still waits (New Page's tooltip as the pointer went down onto this card): it never shows.
      try await away("update card, left while waiting")
      try await ctx.waitUntil("no bubble fading out either", timeout: 2) {
        w.childWindows?.contains(where: { $0 is ToolTipWindow && $0.isVisible }) != true
      }
      await E2EInput.hover(to: NSPoint(x: restart.midX, y: restart.midY), in: w)
      leaveWithNoExit()
      // Not even for a moment (the watch while shown would take one away within 0.2 s).
      var flashed = false
      for _ in 0..<40 {
        if w.childWindows?.contains(where: { $0 is ToolTipWindow && $0.isVisible }) == true { flashed = true }
        await ctx.sleep(0.03)
      }
      ctx.expect(!flashed && shown() == nil, "no tooltip for a button the pointer left while its tooltip waited, with no exit")
    }

    // A page's title in its row (it was macOS's tooltip on every row): the whole title, only while the row cuts it off.
    // With page previews on (the default) the page's card shows the whole title instead (`UIPageHoverCardTests`): this
    // is what turning them off gives back.
    // In front: Dew's tooltips show only while it is the active app.
    s.test("tooltips: with page previews off, a page's whole title shows beside its row only while the row cuts it off",
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let previewsOn = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state").preferences.pagePreviews
      try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state").preferences.pagePreviews = false
      ctx.onCleanup { (NSApp.delegate as? AppDelegate)?.appState?.preferences.pagePreviews = previewsOn }
      let long = "A page whose title goes on and on, well past the width of the sidebar's row, so the row cuts it off"
      let t = try await ctx.workspace(d, "Titles", tree: [("short", []), ("long", []), ("other", [])],
                                      urls: [try ctx.fixture("/theme", ["title": "Short title"]), try ctx.fixture("/theme", ["title": long]),
                                             try ctx.fixture("/theme", ["title": "Other"])])
      let short = try ctx.unwrap(t["short"], "short row"), cut = try ctx.unwrap(t["long"], "long row")
      // Loaded, so each has its title; then on a third page: the active row has its rename nudge instead.
      for (id, title) in [(short, "Short title"), (cut, long)] {
        try await ctx.clickRow(d, w, id)
        try await ctx.waitUntil("the page has its title", timeout: 10) { ctx.tab(d, id)?.title == title }
      }
      try await ctx.clickRow(d, w, t["other"])
      try await ctx.env.ensureForeground(w)

      @MainActor func shown() -> ToolTipWindow? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      /// Rests the pointer on a row's title.
      @MainActor func rest(on id: String) async throws -> NSRect {
        await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
        try await ctx.waitUntil("no tooltip before", timeout: 3) { shown() == nil }
        let row = try ctx.unwrap(await ctx.rowFrame(d, id), "row")
        await E2EInput.hover(to: NSPoint(x: row.minX + min(70, row.width / 3), y: row.midY), in: w)
        return row
      }

      // Cut off: its whole title, after the longer wait of a text (0.8 s), out past the row.
      var row = try await rest(on: cut)
      await ctx.sleep(0.5)
      ctx.expect(shown() == nil, "a cut-off title waits longer than a button's hint")
      do {
        try await ctx.waitUntil("the cut-off title's tooltip shows", timeout: 3) { shown()?.layout != nil }
      } catch {
        ctx.log("no tooltip; last refusal: \(DewToolTipCenter.shared.lastRefusal)")
        throw error
      }
      let tip = try ctx.unwrap(shown(), "tooltip")
      ctx.expect(tip.rows.first?.title == long, "it is the page's whole title", E2EPrivacy.enabled ? "a title" : tip.rows.first?.title)
      let bubble = try ctx.unwrap(tip.layout?.bubble, "layout")
      let onScreen = w.convertToScreen(row)
      ctx.expect(tip.layout?.side == .trailing && bubble.minX >= onScreen.maxX + DewToolTipMetrics.gap - 1, "out past the row", "\(bubble) row \(onScreen)")
      ctx.expect(bubble.height > 35, "wrapped: it is wider than a tooltip's text gets", "\(bubble)")
      // The tooltip's own window, drawn in-process: no Screen Recording prompt (see `tooltip(_:_:)` in the spec above).
      ctx.capture(tip, "tooltip-cut-off-title", drawn: true)

      // The list takes the hover off the row with no exit event (what a missed exit looks like: the pointer went down
      // from the last page onto the Update card and the page's title tooltip stayed up beside the card's): the title's
      // tooltip goes with the row's hover.
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      app.sidebar.hover.clear()
      try await ctx.waitUntil("the title's tooltip goes with its row's hover", timeout: 2) { shown() == nil }
      // The row has the hover again with the pointer still on the title (no enter event comes): its tooltip is back.
      app.dragController.tabList?.reconcileHover()
      try await ctx.waitUntil("the title's tooltip is back with its row's hover", timeout: 3) { shown()?.rows.first?.title == long }

      // Shown whole in its row: no tooltip.
      row = try await rest(on: short)
      await ctx.sleep(1.6)
      ctx.expect(shown() == nil, "a title its row shows whole has no tooltip", shown().map { "\($0.rows.count) row(s)" })

      // On the cut-off title a second time (a text's anchor is made anew on each hover), the window moves the row
      // from under the pointer while its tooltip waits: no tooltip beside a title the pointer is no longer on.
      // Down by one row, so the row above (its title shown whole: no tooltip of its own) comes under the pointer: the
      // window stays on its screen. Moved sideways past its screen's edge, onto another display, a window can be put
      // back where it was, and the title comes back under the pointer.
      let startFrame = w.frame
      let above = try ctx.unwrap(await ctx.rowFrame(d, short), "short row")
      row = try await rest(on: cut)
      w.setFrameOrigin(NSPoint(x: w.frame.minX, y: w.frame.minY - abs(above.midY - row.midY)))
      await ctx.sleep(1.6)
      ctx.expect(shown() == nil, "no tooltip beside a cut-off title that moved away while its tooltip waited",
                 "window \(w.frame), from \(startFrame)")
      w.setFrame(startFrame, display: true)
    }

    // The bubble's look in each theme, on the glass frame and on a solid one (full screen, before macOS 26), and a long
    // name wrapped next to its key caps.
    // In front: Dew's tooltips show only while it is the active app.
    s.test("tooltips: the bubble follows the theme, on glass and on a solid frame; a long name wraps beside its keys",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme, previousSolid = app.forcesSolidFrame
      ctx.onCleanup {
        app.forcesSolidFrame = previousSolid
        app.colorScheme = previousScheme
      }
      // The workspace row as a grid: its list shows each name on its line, with no tooltip.
      workspaceRowGrid(ctx, try ctx.unwrap(app.workspaceRow, "the workspace row"))
      let long = "Tips for a workspace whose name goes on and on, well past the width a tooltip's text gets on one line"
      let t = try await ctx.workspace(d, long, tree: [("a", [])])
      try await ctx.clickRow(d, w, t["a"])
      try await ctx.env.ensureForeground(w)
      let restored = w.frame
      ctx.onCleanup { w.setFrame(restored, display: true) }
      await UISuites.keepOffScreenEdges(w, ctx)

      @MainActor func shown() -> ToolTipWindow? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      /// `control`'s tooltip, the pointer away first; `openRow` opens the workspace row after that and returns the
      /// control's frame there (its tile).
      @MainActor func hover(_ label: String, _ control: NSRect, openRow: (() async throws -> NSRect)? = nil) async throws -> ToolTipWindow {
        await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
        try await ctx.waitUntil("\(label): no tooltip before", timeout: 3) { shown() == nil }
        await ctx.sleep(0.6)
        let control = try await openRow?() ?? control
        await E2EInput.hover(to: NSPoint(x: control.midX, y: control.midY), in: w)
        do {
          try await ctx.waitUntil("\(label): its tooltip shows", timeout: 3) { shown()?.layout != nil }
        } catch {
          // A tooltip shows only while Dew is the active app: say whether it was.
          ctx.log("no tooltip: app active \(NSApp.isActive), window key \(w.isKeyWindow), front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"); last refusal: \(DewToolTipCenter.shared.lastRefusal)")
          if let other = UISuites.otherWindowTakingPointer(w, control) { throw E2EEnvBlocked(description: "\(label): \(other)") }
          throw error
        }
        await ctx.sleep(0.3)
        let tip = try ctx.unwrap(shown(), "\(label) tooltip")
        // The tooltip's own window, drawn in-process: no Screen Recording prompt; the bubble's look is read from the
        // window's appearance and layout below, not from these pixels.
        ctx.capture(tip, "tooltip-look-\(label)", drawn: true)
        return tip
      }

      for (scheme, name) in [(ColorSchemeSetting.light, "light"), (.dark, "dark")] {
        for solid in [false, true] {
          app.forcesSolidFrame = solid
          app.colorScheme = scheme
          await ctx.sleep(0.5)
          let label = "\(name) \(solid ? "solid" : "glass")"
          let split = try await ctx.visibleControl("topbar.splitScreen", in: w, "split screen button")
          var tip = try await hover("\(label) top bar", split)
          ctx.expect(tip.effectiveAppearance.isDark == (scheme == .dark), "\(label): the bubble's text follows the theme",
                     tip.effectiveAppearance.name.rawValue)
          ctx.expect(!tip.hasShadow, "\(label): the window casts no shadow")
          ctx.expect(tip.layout?.bubble.height == 35, "\(label): one row is 35 pt tall", "\(String(describing: tip.layout))")

          // The workspace's long name wraps at the text's widest, its key caps beside it: its tile in the workspace row,
          // opened once the pointer is away.
          let current = try ctx.unwrap(d.e2eCurrentWorkspaceID(), "workspace")
          tip = try await hover("\(label) long name", .zero) { try await ctx.workspaceRowTile(d, w, current, app: app) }
          let bubble = try ctx.unwrap(tip.layout?.bubble, "\(label) long name layout")
          ctx.expect(bubble.height > 50 && bubble.height < 110, "\(label): the long name wraps (up to 3 lines)", "\(bubble)")
          ctx.expect(bubble.width >= DewToolTipMetrics.maxTextWidth && bubble.width < DewToolTipMetrics.maxTextWidth + 140,
                     "\(label): no wider than the text's widest and its key caps", "\(bubble)")
          ctx.expect(tip.rows.first?.title.contains(long) == true, "\(label): the whole name is the tooltip's text",
                     tip.rows.first?.title ?? "none")
        }
      }
    }

    // Found: with Classic shortcuts the tooltips still showed Modern's keys (a fixed table of
    // Modern's defaults). They show the command's hint shortcut now (`ShortcutStore.displayShortcut`): the mapping in
    // use, the user's remaps, none for an unbound command; and follow a change without a relaunch.
    // Foreground: in background mode Go back's tooltip never showed (a test Mac, 2026-11-12, on main's build too).
    s.test("tooltips: Go back shows [ in Modern, ⌘[ in Classic, a rebound key, and none when unbound",
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let savedMode = env.settings.settings.shortcutMappingMode
      let savedSingleKeys = env.settings.settings.enableSingleKeyShortcuts
      let savedRemap = env.settings.settings.remappedCommands[CommandID.goBack.rawValue]
      ctx.onCleanup {
        env.settings.settings.remappedCommands[CommandID.goBack.rawValue] = savedRemap
        env.setMappingMode(savedMode)
        env.settings.settings.enableSingleKeyShortcuts = savedSingleKeys
      }
      let ids = try await ctx.workspace(d, "Hints", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      try await ctx.loadFixture(browser, "/theme/blue.html")
      try await ctx.waitUntil("the page has back", timeout: 5) { E2EViewFrames.frame("topbar.back", in: w) != nil }
      await ctx.sleep(0.4)  // the button scales in

      @MainActor func shown() -> ToolTipWindow? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      /// Hovers Go back afresh and returns its tooltip's keycaps.
      @MainActor func backKeys(_ label: String) async throws -> [String] {
        await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
        try await ctx.waitUntil("\(label): no tooltip before", timeout: 3) { shown() == nil }
        let back = try ctx.unwrap(E2EViewFrames.frame("topbar.back", in: w), "\(label): back button")
        await E2EInput.hover(to: NSPoint(x: back.midX, y: back.midY), in: w)
        try await ctx.waitUntil("\(label): Go back's tooltip shows", timeout: 3) { shown()?.rows.first?.title == "Go back" }
        let keys = try ctx.unwrap(shown(), "\(label) tooltip").rows.first?.shortcut ?? []
        ctx.log("\(label): \(keys)")
        return keys
      }

      env.setMappingMode(.modern)
      env.shortcuts.resetToDefault(.goBack)
      ctx.expectEqual(try await backKeys("Modern"), ["["], "Modern: Dew's own key")
      env.setMappingMode(.classic)
      ctx.expectEqual(try await backKeys("Classic"), ["command", "["], "Classic: the browser's key")
      env.shortcuts.setShortcuts([Shortcut("b", [.command, .option])], for: .goBack)
      ctx.expectEqual(try await backKeys("rebound"), ["command", "option", "b"], "a rebound key")

      // A change while the tooltip is up redraws it.
      env.setMappingMode(.modern)
      env.shortcuts.resetToDefault(.goBack)
      try await ctx.waitUntil("the shown tooltip follows the switch", timeout: 3) { shown()?.rows.first?.shortcut == ["["] }

      env.shortcuts.setShortcuts([], for: .goBack)
      ctx.expectEqual(try await backKeys("unbound"), [], "an unbound command shows no keys")
    }
  }
}

extension UISuites {
  /// On a real screen, another process's window takes the pointer over `control` (window points): the hover never
  /// reaches Dew, so a tooltip that didn't show says nothing about Dew. A test Mac, 2026-11-16: a Notification Center
  /// banner 344 × 248 pt in the screen's top-right corner took it over the top bar's split screen button. Nil when the
  /// pointer reaches Dew. (The tooltip tests that call it run in front, never in background mode.)
  @MainActor static func otherWindowTakingPointer(_ w: NSWindow, _ control: NSRect) -> String? {
    let point = w.convertPoint(toScreen: NSPoint(x: control.midX, y: control.midY))
    let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
    guard number > 0, NSApp.window(withWindowNumber: number) == nil else { return nil }
    let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(number)) as? [[String: Any]])?.first
    let owner = info?[kCGWindowOwnerName as String] as? String ?? "another app"
    return "\(owner)'s window (#\(number)) takes the pointer at \(point), over the control: the Mac's screen, not Dew"
  }
}
