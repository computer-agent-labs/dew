#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page dragged out of the window with ⌥ held as it's let go opens in a new window, on a new workspace with its
/// subpages, the same live page (`BrowserActions.openInNewWindow`), and one Undo puts it back and closes that window. Let
/// go over another browser window, it moves into the workspace that window shows; over a private one it opens in a
/// mini-window as before (`TabDropResolver.dropOutsideWindow`). The command bar's "Open page in new window" and the page
/// menu's ⌥ alternate open the same window. Page drags from the strip (the sidebar at the top or bottom) do the same.
extension E2EContext {
  /// `window` opened where a page was let go at `point` (screen): its title bar there (14 pt under its top edge), centered
  /// across, moved only as far as it takes to be whole on that screen.
  func expectOpened(_ window: NSWindow, at point: NSPoint, _ what: String) {
    guard let visible = (NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main)?.visibleFrame else {
      expect(false, "\(what): a screen at \(point)")
      return
    }
    let frame = window.frame
    let x = min(max(point.x, visible.minX + frame.width / 2), visible.maxX - frame.width / 2)
    let top = min(max(point.y + 14, visible.minY + frame.height), visible.maxY)
    expect(abs(frame.midX - x) <= 1 && abs(frame.maxY - top) <= 1, "\(what) has its title bar where the page was let go, kept on screen",
           "let go at \(point), frame \(frame), expected middle \(x) and top \(top), screen \(visible)")
    log("\(what): let go at \(point), frame \(frame), screen \(visible)")
  }
}

extension UISuites {
  func addDragNewWindowTests(_ s: E2ESuite) {
    let req: Set<E2ERequirement> = [.shellDriver, .commandDriver, .foreground]

    s.test("drag: ⌥ as a page is let go outside the window opens it and its subpages in a new window, live; Undo puts them back and closes it",
           timeout: 90, requires: req) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let priorScheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = priorScheme }
      let t = try await ctx.workspace(d, "TearOff", tree: [("A", ["A1"]), ("B", [])])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let a = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t["A"] }, "A")
      let a1 = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t["A1"] }, "A1")
      ctx.onCleanup {
        if let made = a.workspace, made !== ws {
          windows.window(showing: made)?.window?.close()
          for tab in [a, a1] where tab.workspace !== ws { app.actions.moveTab(tab, to: ws) }
          app.actions.deleteWorkspace(made, undoable: false)
        }
      }
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("A displayed", timeout: 3) { ctx.isDisplayed(d, w, t["A"]) }
      let browserID = d.e2eBrowser(tabID: t["A"])?.id

      // A window narrower than the screen, so the new one (its size, where the page is let go) shows beside it. In a 2x
      // run (`DEW_E2E_PIXEL_2X=1`) on the Retina screen, so the card's captures are at 2x.
      let priorFrame = w.frame
      try await PixelScreen.moveToTwoX(w, ctx)
      if let visible = w.screen?.visibleFrame {
        w.setFrame(NSRect(x: visible.minX + 20, y: visible.minY + 40, width: visible.width * 0.6, height: visible.height * 0.8), display: true)
      }
      let priorPlacement = app.sidebarPlacement
      let (priorFloating, priorShown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      ctx.onCleanup {
        w.setFrame(priorFrame, display: true)
        app.setLeftPanel(showing: priorShown, floating: priorFloating)
        app.sidebarPlacement = priorPlacement
      }
      // Its sidebar open beside the page at that width, where the drag starts.
      app.sidebarPlacement = .left
      app.setLeftPanel(showing: true, floating: false)
      await ctx.sleep(0.5)
      var laidOut: NSRect?
      for _ in 0..<30 where laidOut == nil {
        laidOut = await ctx.rowFrame(d, t["A"])
        if laidOut == nil { await ctx.sleep(0.1) }
      }
      let src = try ctx.unwrap(laidOut, "row A at the narrower width")
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 14, y: g.position.y - 14), duration: 0.08)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      await g.move(to: NSPoint(x: w.contentView!.bounds.maxX + 180, y: w.contentView!.bounds.maxY - 20), duration: 0.35)
      await g.hover(0.3)
      ctx.expect(d.e2eDragProjection()?.outsideWindow == true, "drag knows it left the window")
      ctx.expect(app.sidebar.tabDrag?.opensNewWindow == false, "no ⌥ yet: mini-window")
      if let panel = app.dragController.panel { ctx.capture(panel, "drag-card-outside") }
      g.modifiers = [.option]
      await g.hover(0.4)
      ctx.expect(app.sidebar.tabDrag?.opensNewWindow == true, "⌥ held: a new window")
      if let panel = app.dragController.panel { ctx.capture(panel, "drag-card-option") }
      if let screen = w.screen { _ = ctx.captureScreen(screen, "drag-card-option-desktop") }
      let letGo = w.convertPoint(toScreen: g.position)
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }

      try await ctx.waitUntil("a new window shows A's new workspace", timeout: 4) {
        guard let made = a.workspace, made !== ws, let shown = windows.window(showing: made) else { return false }
        return shown !== app
      }
      let made = try ctx.unwrap(a.workspace, "new workspace")
      let second = try ctx.unwrap(windows.window(showing: made), "new window's state")
      let w2 = try ctx.unwrap(second.window, "new window")
      ctx.env.registerOwnWindow(w2)
      ctx.expectEqual(made.tabs.map(\.id.uuidString), [t["A"], t["A1"]], "the page and its subpage, nothing else")
      ctx.expect(ws.tabs.contains { $0.id.uuidString == t["B"] }, "B stays")
      ctx.expect(d.e2eMiniWindow(tabID: t["A"]) == nil, "no mini-window")
      try await ctx.waitUntil("the new window shows A", timeout: 5) { ctx.isDisplayed(d, w2, t["A"]) }
      ctx.expectEqual(d.e2eBrowser(tabID: t["A"])?.id, browserID, "same live browser (no recreation or reload)")
      ctx.log("new window frame \(w2.frame), first window \(w.frame)")
      ctx.expectOpened(w2, at: letGo, "the new window")
      await ctx.sleep(0.8)
      ctx.capture(w2, "new-window")
      if let screen = w2.screen { _ = ctx.captureScreen(screen, "new-window-desktop") }

      app.commandSystem?.env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("one Undo puts A and A1 back", timeout: 4) { a.workspace === ws && a1.workspace === ws }
      try await ctx.waitUntil("and closes the window, its workspace with it", timeout: 4) {
        second.isClosed && !app.library.workspaces.contains { $0 === made }
      }
      ctx.expectEqual(ws.tabs.map(\.id.uuidString), [t["A"], t["A1"], t["B"]], "back where it was")
    }

    s.test("drag: a page let go over another Dew window moves into its workspace; over a private one, a mini-window",
           timeout: 120, requires: req) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let priorScheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = priorScheme }
      let t = try await ctx.workspace(d, "Across", tree: [("A", []), ("B", []), ("C", [])])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let b = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t["B"] }, "B")
      let c = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t["C"] }, "C")
      let reading = app.actions.createWorkspace(title: "Reading", icon: "book", goTo: false)
      var opened: [AppState] = []
      var secret: Workspace?
      ctx.onCleanup {
        for o in opened where !o.isClosed { o.window?.close() }
        if c.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(c) }
        if b.workspace !== ws { app.actions.moveTab(b, to: ws) }
        app.actions.deleteWorkspace(reading, undoable: false)
        if let secret { app.actions.deleteWorkspace(secret, undoable: false) }
      }
      app.actions.goToWorkspace(ws)
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("A displayed", timeout: 3) { ctx.isDisplayed(d, w, t["A"]) }
      // Over the first window's right side, clear of its sidebar, in front of it.
      let over = NSRect(x: w.frame.minX + w.frame.width * 0.45, y: w.frame.minY + 60,
                        width: min(560, w.frame.width * 0.5), height: max(360, w.frame.height - 160))

      /// Drags `page`'s row from the first window to the middle of `target`, and lets go there.
      @MainActor func drag(_ id: String, over target: NSWindow, capture: String?) async throws -> TabDragSession? {
        let src = try ctx.unwrap(await ctx.rowFrame(d, id), "row")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 14, y: g.position.y - 14), duration: 0.08)
        try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
        target.orderFront(nil)
        await ctx.sleep(0.1)
        await g.move(to: w.convertPoint(fromScreen: NSPoint(x: target.frame.midX, y: target.frame.midY)), duration: 0.4)
        await g.hover(0.4)
        let session = app.sidebar.tabDrag
        ctx.expect(d.e2eDragProjection()?.outsideWindow == true, "over another window counts as outside this one")
        if let capture, let screen = w.screen { _ = ctx.captureScreen(screen, capture) }
        await g.release()
        try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
        return session
      }

      let second = windows.openWindow(showing: reading, frame: over, makeKey: false)
      opened.append(second)
      let w2 = try ctx.unwrap(second.window, "Reading window")
      ctx.env.registerOwnWindow(w2)
      try await ctx.waitUntil("Reading shows", timeout: 5) { second.currentWorkspace === reading }
      w.makeKey()
      await ctx.sleep(0.6)
      let session = try await drag(t["B"], over: w2, capture: "over-another-window")
      ctx.expect(session?.otherWindowWorkspace === reading || session == nil, "the drag knew the window under it")
      try await ctx.waitUntil("B moved into Reading", timeout: 3) { b.workspace === reading }
      ctx.expect(d.e2eMiniWindow(tabID: t["B"]) == nil, "no mini-window")
      // Past the switch's flash in that window (its sidebar is hidden), with the move's toast up.
      await ctx.sleep(1.5)
      ctx.capture(w2, "after-drop-in-other-window")
      if let screen = w.screen { _ = ctx.captureScreen(screen, "after-drop-in-other-window-desktop") }
      w2.close()
      await ctx.sleep(0.4)

      // A private workspace takes no normal page: a mini-window, as before.
      let hidden = app.actions.createPrivateWorkspace(goTo: false)
      secret = hidden
      let third = windows.openWindow(showing: hidden, frame: over, makeKey: false)
      opened.append(third)
      let w3 = try ctx.unwrap(third.window, "private window")
      ctx.env.registerOwnWindow(w3)
      w.makeKey()
      await ctx.sleep(0.6)
      let refused = try await drag(t["C"], over: w3, capture: nil)
      ctx.expect(refused == nil || (refused?.otherWindowWorkspace == nil && refused?.isOverOtherWindow == false),
                 "over a window that can't take it, the drag shows no move there (the card a mini-window)")
      try await ctx.waitUntil("C opened in a mini-window", timeout: 3) { d.e2eMiniWindow(tabID: t["C"]) != nil }
      if let mini = d.e2eMiniWindow(tabID: t["C"]) { ctx.env.registerOwnWindow(mini) }
      ctx.expect(c.workspace === ws, "C stays in its workspace")
    }

    s.test("drag from the strip: with the sidebar at the top, ⌥ as a page is let go outside opens a new window and one Undo closes it; let go over another Dew window, it moves into its workspace",
           timeout: 120, requires: req.union([.fixtures])) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", [])], folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let priorScheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = priorScheme }
      let (a, b, c) = (try t.page("a"), try t.page("b"), try t.page("c"))
      let reading = app.actions.createWorkspace(title: "Reading", icon: "book", goTo: false)
      var opened: [AppState] = []
      ctx.onCleanup {
        for o in opened where !o.isClosed { o.window?.close() }
        if let made = a.workspace, made !== ws {
          windows.window(showing: made)?.window?.close()
          app.actions.moveTab(a, to: ws)
          app.actions.deleteWorkspace(made, undoable: false)
        }
        for page in [b, c] where page.workspace !== ws { app.actions.moveTab(page, to: ws) }
        for page in [a, b, c] where page.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(page) }
        app.actions.deleteWorkspace(reading, undoable: false)
      }
      // A window narrower than the screen, so the new window and the other one show beside it.
      let priorFrame = w.frame
      ctx.onCleanup { w.setFrame(priorFrame, display: true) }
      if let visible = w.screen?.visibleFrame {
        w.setFrame(NSRect(x: visible.minX + 20, y: visible.minY + 40, width: visible.width * 0.55, height: visible.height * 0.8), display: true)
      }
      await ctx.sleep(0.8)
      let content = try ctx.unwrap(w.contentView, "content view")
      @MainActor func pill(_ page: BrowserTab) throws -> NSRect {
        try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(page.id.uuidString)", in: w), "pill \(page.id.uuidString)")
      }

      // ⌥ as it's let go outside the window: a new window, the card drawn as one while ⌥ is held.
      let aPill = try pill(a)
      let g = await E2EDragGesture.begin(at: NSPoint(x: aPill.midX, y: aPill.midY), in: w)
      await g.move(to: NSPoint(x: aPill.midX + 14, y: aPill.midY), duration: 0.08)
      await g.move(to: NSPoint(x: content.bounds.maxX + 180, y: content.bounds.maxY - 20), duration: 0.35)
      await g.hover(0.3)
      try await ctx.waitUntil("handed off, outside the window", timeout: 3) { app.sidebar.tabDrag?.isOutsideWindow == true }
      ctx.expect(app.sidebar.tabDrag?.opensNewWindow == false, "no ⌥ yet: mini-window")
      if let panel = app.dragController.panel { ctx.capture(panel, "strip-drag-card-outside") }
      g.modifiers = [.option]
      await g.hover(0.4)
      ctx.expect(app.sidebar.tabDrag?.opensNewWindow == true, "⌥ held: a new window")
      if let panel = app.dragController.panel { ctx.capture(panel, "strip-drag-card-option") }
      if let screen = w.screen { _ = ctx.captureScreen(screen, "strip-drag-card-option-desktop") }
      let letGo = w.convertPoint(toScreen: g.position)
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { !app.sidebar.isDragging }
      try await ctx.waitUntil("a new window shows a's new workspace", timeout: 4) {
        guard let made = a.workspace, made !== ws, let shown = windows.window(showing: made) else { return false }
        return shown !== app
      }
      let made = try ctx.unwrap(a.workspace, "a's new workspace")
      let second = try ctx.unwrap(windows.window(showing: made), "the new window")
      if let w2 = second.window {
        ctx.env.registerOwnWindow(w2)
        ctx.expectOpened(w2, at: letGo, "the new window")
      }
      ctx.expectEqual(made.tabs.map(\.id), [a.id], "the page alone")
      ctx.expect(a.liveState.miniWindowID == nil, "no mini-window")
      app.commandSystem?.env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("one Undo puts a back", timeout: 4) { a.workspace === ws }
      try await ctx.waitUntil("and closes the window, its workspace with it", timeout: 4) {
        second.isClosed && !app.library.workspaces.contains { $0 === made }
      }
      w.makeKeyAndOrderFront(nil)
      await ctx.sleep(0.5)

      // Let go outside before the pointer was seen there (a quick flick: the mouse-up is the first event out of the
      // strip): its mini-window opens where that was too.
      let flicked = try pill(b)
      let from = NSPoint(x: flicked.midX, y: flicked.midY)
      let out = NSPoint(x: content.bounds.maxX + 120, y: content.bounds.maxY - 20)
      if let down = E2EInput.mouseEvent(.leftMouseDown, at: from, in: w, pressure: 1) { E2EInput.dispatch(down) }
      await ctx.sleep(0.1)
      if let lift = E2EInput.mouseEvent(.leftMouseDragged, at: NSPoint(x: from.x + 14, y: from.y), in: w, pressure: 1) { E2EInput.dispatch(lift) }
      await ctx.sleep(0.1)
      if let up = E2EInput.mouseEvent(.leftMouseUp, at: out, in: w, pressure: 0) { E2EInput.dispatch(up) }
      try await ctx.waitUntil("b opened in a mini-window", timeout: 4) { b.liveState.miniWindowID != nil && !app.sidebar.isDragging }
      let flickedMini = try ctx.unwrap(app.effects.miniWindows.window(for: b.id), "b's mini-window")
      ctx.env.registerOwnWindow(flickedMini)
      ctx.expectOpened(flickedMini, at: w.convertPoint(toScreen: out), "b's mini-window")
      app.effects.returnFromMiniWindow(b)
      try await ctx.waitUntil("b back from its mini-window", timeout: 4) { b.liveState.miniWindowID == nil }
      app.actions.goToTab(a)
      w.makeKeyAndOrderFront(nil)
      await ctx.sleep(0.8)

      // Let go over another Dew window: into the workspace it shows.
      let other = windows.openWindow(showing: reading, frame: NSRect(x: w.frame.maxX + 40, y: w.frame.minY + 40, width: 560, height: 460),
                                     makeKey: false)
      opened.append(other)
      let w3 = try ctx.unwrap(other.window, "Reading window")
      ctx.env.registerOwnWindow(w3)
      try await ctx.waitUntil("Reading shows", timeout: 5) { other.currentWorkspace === reading }
      w.makeKeyAndOrderFront(nil)
      await ctx.sleep(0.5)
      let bPill = try pill(b)
      let h = await E2EDragGesture.begin(at: NSPoint(x: bPill.midX, y: bPill.midY), in: w)
      await h.move(to: NSPoint(x: bPill.midX + 14, y: bPill.midY), duration: 0.08)
      await h.move(to: w.convertPoint(fromScreen: NSPoint(x: w3.frame.midX, y: w3.frame.midY)), duration: 0.4)
      await h.hover(0.4)
      ctx.expect(app.sidebar.tabDrag?.otherWindowWorkspace === reading, "the drag knows the window under it")
      await h.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { !app.sidebar.isDragging }
      try await ctx.waitUntil("b moved into Reading", timeout: 3) { b.workspace === reading }
      ctx.expect(b.liveState.miniWindowID == nil, "no mini-window")

      // The other window in front of this one's strip: let go over it there, the page still goes into its workspace,
      // not into the strip it hides.
      let cPill = try pill(c)
      let coverLeft = w.frame.minX + cPill.maxX + 24
      w3.setFrame(NSRect(x: coverLeft, y: w.frame.maxY - 320, width: w.frame.maxX + 200 - coverLeft, height: 300), display: true)
      w3.orderFront(nil)
      await ctx.sleep(0.5)
      let overStrip = NSPoint(x: cPill.maxX + 60, y: cPill.midY)
      let below = NSPoint(x: overStrip.x, y: cPill.midY - 160)
      ctx.expect(w3.frame.contains(w.convertPoint(toScreen: overStrip)) && w3.frame.contains(w.convertPoint(toScreen: below)),
                 "the other window covers the strip there and the page below it")
      let k = await E2EDragGesture.begin(at: NSPoint(x: cPill.midX, y: cPill.midY), in: w)
      await k.move(to: NSPoint(x: cPill.midX, y: cPill.midY - 14), duration: 0.08)
      await k.move(to: NSPoint(x: cPill.midX, y: cPill.midY - 160), duration: 0.3)
      await k.hover(0.3)
      try await ctx.waitUntil("handed off, into the page", timeout: 3) { app.sidebar.tabDrag != nil }
      // Kept in front of this window's strip while the page is carried.
      let overStripScreen = w.convertPoint(toScreen: overStrip)
      w3.orderFront(nil)
      await ctx.sleep(0.3)
      ctx.expect(NSWindow.windowNumber(at: overStripScreen, belowWindowWithWindowNumber: 0) == w3.windowNumber, "the other window in front of the strip")
      // Across onto the other window first, then up over the strip: the way there stays over it.
      await k.move(to: below, duration: 0.25)
      await k.move(to: overStrip, duration: 0.3)
      await k.hover(0.4)
      ctx.expect(app.sidebar.tabDrag?.isOutsideWindow == true, "over the other window: outside this one")
      ctx.expect(app.sidebar.tabDrag?.otherWindowWorkspace === reading, "the drag knows the window over the strip")
      await k.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { !app.sidebar.isDragging }
      try await ctx.waitUntil("c moved into Reading", timeout: 3) { c.workspace === reading }
      ctx.expect(c.liveState.miniWindowID == nil, "no mini-window")
    }

    s.test("open page in new window: the command opens the page in a new window; the page menu has it as ⌥'s alternate",
           timeout: 90, requires: req) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let priorScheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = priorScheme }
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let t = try await ctx.workspace(d, "Command", tree: [("A", []), ("B", [])])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let a = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t["A"] }, "A")
      let b = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t["B"] }, "B")
      ctx.onCleanup {
        for page in [a, b] {
          if let made = page.workspace, made !== ws {
            windows.window(showing: made)?.window?.close()
            app.actions.moveTab(page, to: ws)
            app.actions.deleteWorkspace(made, undoable: false)
          }
        }
      }
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("A displayed", timeout: 3) { ctx.isDisplayed(d, w, t["A"]) }

      // The page menu: AppKit shows "Open in new window" in place of "Open in mini-window" while ⌥ is held; Dew's
      // own drawn list (the row's ⋯ button) has no held keys and leaves it out.
      let items = TabRowMenu.items(for: a, app: app)
      let menu = Menus.menu(items)
      let mini = try ctx.unwrap(menu.items.firstIndex { $0.title == "Open in mini-window" }, "Open in mini-window")
      let alt = try ctx.unwrap(menu.items.indices.contains(mini + 1) ? menu.items[mini + 1] : nil, "the item after it")
      ctx.expectEqual(alt.title, "Open in new window", "the item after Open in mini-window")
      ctx.expect(alt.isAlternate && alt.keyEquivalentModifierMask == [.option] && menu.items[mini].keyEquivalentModifierMask.isEmpty,
                 "⌥'s alternate of Open in mini-window")
      let drawn = DewMenuListRows.rows(items).compactMap { row -> String? in
        if case .action(let item, _) = row { return item.title } else { return nil }
      }
      ctx.expect(drawn.contains("Open in mini-window") && !drawn.contains("Open in new window"), "the drawn list leaves it out")
      ctx.expect(alt.isEnabled, "on for a workspace's page")
      // A tour's practice page stays in the Playground: the alternate is there, but off.
      let practiceID = try ctx.unwrap(await d.e2eCreateTabs(urls: [PlaygroundPages.url(for: PlaygroundPages.pageOne)], parents: [nil],
                                                             workspaceID: t.ws).first, "a practice page")
      let practice = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == practiceID }, "the practice page")
      let practiceMenu = Menus.menu(TabRowMenu.items(for: practice, app: app))
      ctx.expect(practiceMenu.items.first { $0.title == "Open in new window" }?.isEnabled == false, "off for a practice page")
      await d.e2eCloseTab(id: practiceID)
      // As the menu shows with ⌥ held (a posted ⌥ doesn't reach a menu's tracking): the alternate in its place.
      let held = Menus.menu(items)
      held.removeItem(at: mini)
      held.item(at: mini)?.isAlternate = false
      for (name, shown) in [("page-menu", Menus.menu(items)), ("page-menu-option", held)] {
        let row = try ctx.unwrap(await ctx.rowFrame(d, t["A"]), "row A")
        let shot = NewWindowMenuShot()
        shot.read = {
          shot.opened = true
          if let screen = w.screen { _ = ctx.captureScreen(screen, name) }
          shown.cancelTracking()
        }
        let read = Timer(timeInterval: 0.8, repeats: false) { _ in MainActor.assumeIsolated { shot.read?() } }
        shot.close = { shown.cancelTracking() }
        let safety = Timer(timeInterval: 5, repeats: false) { _ in MainActor.assumeIsolated { shot.close?() } }
        RunLoop.main.add(read, forMode: .common)
        RunLoop.main.add(safety, forMode: .common)
        _ = shown.popUp(positioning: nil, at: w.convertPoint(toScreen: NSPoint(x: row.midX, y: row.midY)), in: nil)
        read.invalidate()
        safety.invalidate()
        ctx.expect(shot.opened, "\(name) showed")
        await ctx.sleep(0.4)
      }

      // The command bar's row.
      system.env.presentLazySearch()
      try await ctx.waitUntil("command bar open", timeout: 3) { c.e2eIsCommandBarOpen }
      await ctx.sleep(0.4)
      await E2EInput.type("new window", in: w)
      await ctx.sleep(1.0)
      ctx.expect(c.e2eCommandBarResults().contains { $0.title == "Open page in new window" }, "the command bar lists it",
                 "\(c.e2eCommandBarResults().prefix(6).map(\.title))")
      ctx.capture(w, "command-bar")
      system.env.modals.dismiss()
      await ctx.sleep(0.5)

      system.env.run(.openMainPageInNewWindow)
      try await ctx.waitUntil("A opens in a new window", timeout: 4) {
        guard let made = a.workspace, made !== ws, let shown = windows.window(showing: made) else { return false }
        return shown !== app
      }
      if let w2 = a.workspace.flatMap({ windows.window(showing: $0) })?.window { ctx.env.registerOwnWindow(w2) }
      ctx.expectEqual(a.workspace?.tabs.map(\.id.uuidString), [t["A"]], "the page alone")

      /// ⌘Z in the new window: the page goes back and that window closes.
      @MainActor func undoInNewWindow(_ page: BrowserTab, _ label: String) async throws {
        let made = try ctx.unwrap(page.workspace, "\(label)'s new workspace")
        let opened = try ctx.unwrap(windows.window(showing: made), "\(label)'s new window")
        let window = try ctx.unwrap(opened.window, "\(label)'s new window's NSWindow")
        window.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(label)'s new window is key", timeout: 3) { NSApp.keyWindow === window }
        app.commandSystem?.env.run(.undoLastAction, keyboardShortcut: true)
        try await ctx.waitUntil("\(label) back in its workspace", timeout: 4) { page.workspace === ws }
        try await ctx.waitUntil("\(label)'s new window closed", timeout: 4) { opened.isClosed && !window.isVisible }
        ctx.expect(!app.library.workspaces.contains(made), "\(label)'s emptied workspace went with it")
      }
      try await undoInNewWindow(a, "A")

      // A mini-window's page whose workspace no window shows (as a link from another app's): run from the mini-window,
      // then ⌘Z in the new window. Going back, the page switches that window to its workspace; the window still closes.
      _ = try await ctx.workspace(d, "Elsewhere", tree: [("X", [])])
      try await ctx.waitUntil("the main window shows another workspace", timeout: 3) { app.currentWorkspace !== ws }
      app.effects.openMiniWindows(for: [b])
      try await ctx.waitUntil("B in a mini-window", timeout: 4) { d.e2eMiniWindow(tabID: t["B"]) != nil }
      let bMini = try ctx.unwrap(d.e2eMiniWindow(tabID: t["B"]), "B's mini-window")
      ctx.env.registerOwnWindow(bMini)
      bMini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("B's mini-window is key", timeout: 3) { NSApp.keyWindow === bMini }
      system.env.run(.openMainPageInNewWindow)
      try await ctx.waitUntil("B opens in a new window", timeout: 4) {
        guard let made = b.workspace, made !== ws, let shown = windows.window(showing: made) else { return false }
        return shown !== app
      }
      if let w3 = b.workspace.flatMap({ windows.window(showing: $0) })?.window { ctx.env.registerOwnWindow(w3) }
      ctx.expect(d.e2eMiniWindow(tabID: t["B"]) == nil, "B came into the new window from its mini-window")
      try await undoInNewWindow(b, "B")

      // The new window closed by hand: the first ⌘Z brings it back (the close's own step), the second puts the page back
      // and closes that window, not a ⌘N window opened in between.
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.waitUntil("the main window shows the workspace again", timeout: 3) { app.currentWorkspace === ws }
      w.makeKeyAndOrderFront(nil)
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("A displayed again", timeout: 3) { ctx.isDisplayed(d, w, t["A"]) }
      system.env.run(.openMainPageInNewWindow)
      try await ctx.waitUntil("A opens in a new window again", timeout: 4) {
        guard let made = a.workspace, made !== ws, let shown = windows.window(showing: made) else { return false }
        return shown !== app
      }
      let tornOff = try ctx.unwrap(a.workspace, "A's new workspace")
      let first = try ctx.unwrap(windows.window(showing: tornOff)?.window, "A's new window")
      ctx.env.registerOwnWindow(first)
      first.performClose(nil)
      try await ctx.waitUntil("A's new window closed by hand", timeout: 3) { windows.window(showing: tornOff) == nil }
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the main window is key", timeout: 3) { NSApp.keyWindow === w }
      app.commandSystem?.env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("the first ⌘Z brings A's window back", timeout: 4) { windows.window(showing: tornOff) != nil }
      let back = try ctx.unwrap(windows.window(showing: tornOff), "A's window, back")
      if let window = back.window { ctx.env.registerOwnWindow(window) }
      let before = Set(app.library.workspaces.map(\.id))
      let other = try ctx.unwrap(windows.openNewWindow(presentsSearch: false), "a ⌘N window")
      if let window = other.window { ctx.env.registerOwnWindow(window) }
      ctx.onCleanup {
        let made = other.currentWorkspace
        other.window?.close()
        if let made, !before.contains(made.id), made.tabs.isEmpty { app.actions.deleteWorkspace(made, undoable: false) }
      }
      try await ctx.waitUntil("the ⌘N window shows another workspace", timeout: 3) {
        other.currentWorkspace != nil && other.currentWorkspace !== tornOff
      }
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the main window is key again", timeout: 3) { NSApp.keyWindow === w }
      app.commandSystem?.env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("the second ⌘Z puts A back", timeout: 4) { a.workspace === ws }
      try await ctx.waitUntil("and closes A's window", timeout: 4) { back.isClosed }
      ctx.expect(!app.library.workspaces.contains(tornOff), "A's emptied workspace went")
      ctx.expect(!other.isClosed && other.window?.isVisible == true, "the ⌘N window stays open")
    }
  }
}

private final class NewWindowMenuShot: @unchecked Sendable {
  var opened = false
  var read: (@MainActor () -> Void)?
  var close: (@MainActor () -> Void)?
}
