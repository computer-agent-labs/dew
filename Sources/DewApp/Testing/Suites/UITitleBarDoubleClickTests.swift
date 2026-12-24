#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// macOS 27's own title-bar double-click (the window frame's double-click gesture) counts two clicks anywhere in the
/// title-bar strip by their own time and place, whichever views took them. Dew's popovers open and close in about 0.1 s
/// (Apple's took about 0.5 s each way), so a button clicked to open its popover and again to close it can land both clicks
/// within the double-click time: the main window must not zoom (or do whatever else "double-click a title bar" is set to)
/// for clicks on its top-bar and sidebar-header buttons.
extension UISuites {
  func addTitleBarDoubleClickTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    // A second click on a popover's button closes it, as Apple's popover did up to Dew 0.0.102 (from 0.0.103 Dew's own
    // closed on the press and the button's action opened it again: the translator stayed open); a third opens it again;
    // and a click while it fades in leaves it whole, open or closed, with the next click toggling from there.
    s.test("title bar double-click: a second click on a popover's button closes it, a third opens it, one while it opens leaves it whole (workspace title, its ⋯, the row ⋯, the corner +)",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarSwitchShown()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Toggle", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      // The column's title first: the workspace row off, whatever this Mac had (put back after).
      let rowWasOn = app.preferences.enableWorkspaceRow
      app.preferences.enableWorkspaceRow = false
      app.workspaceRowSettingChanged()
      ctx.onCleanup {
        app.preferences.enableWorkspaceRow = rowWasOn
        app.workspaceRowSettingChanged()
      }
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "in front, settled", in: w)

      // The control: a posted double-click as the window server sends one (the second click's count 2, as the probes'
      // second press within the double-click time carries) on the top bar's empty strip in the title-bar strip zooms the
      // window, so the probes' "the window stays as it was" can fail. (Two posted clicks of count 1, 200 ms apart, zoom
      // nothing: macOS reads the count, not the timing.) The frame is put back after, failed or not.
      do {
        let home = w.frame
        ctx.onCleanup {
          if w.isZoomed { w.zoom(nil) }
          w.setFrame(home, display: true)
        }
        let small = home.insetBy(dx: home.width / 6, dy: home.height / 6)
        w.setFrame(small, display: true)
        try await self.windowAtRest(ctx, "the smaller window settled", in: w)
        let frame = try ctx.unwrap(w.contentView?.superview, "the window's frame")
        let y = (w.contentLayoutRect.maxY + w.frame.height) / 2
        let strip = try ctx.unwrap(stride(from: w.frame.width / 2, to: w.frame.width - 20, by: 4).map { NSPoint(x: $0, y: y) }
          .first { frame.hitTest($0) is TopBarChromeNSView }, "an empty stretch of the top bar in the title-bar strip")
        await E2EInput.click(at: strip, in: w, clickCount: 2)
        ctx.expect(await ctx.poll(timeout: 3) { w.isZoomed && w.frame.width > small.width },
                   "the control: a posted double-click on the empty strip zooms the window", "\(small) → \(w.frame)")
        if w.isZoomed { w.zoom(nil) }
        w.setFrame(home, display: true)
        try await self.windowAtRest(ctx, "the window back home", in: w)
      }

      @MainActor func settingsWindow() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("workspaceSettings.name", in: $0) != nil }
      }
      @MainActor func editing() -> Bool { app.library.workspaces.contains { $0.liveState.editingAttribute != nil } }
      @MainActor func closeSettings() async {
        for workspace in app.library.workspaces where workspace.liveState.editingAttribute != nil {
          workspace.liveState.editingAttribute = nil
        }
        _ = await ctx.poll(timeout: 2) { settingsWindow() == nil }
      }
      @MainActor func title() throws -> NSPoint {
        let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "the workspace title")
        return NSPoint(x: title.midX, y: title.midY)
      }
      await PopoverToggleProbe(ctx: ctx, w: w, name: "workspace title", at: {
        let at = try title()
        await E2EInput.hover(to: at, in: w)
        return at
      }, window: settingsWindow, asked: editing, reset: closeSettings).run()

      // Its ⋯ (shown while the title is hovered or the settings are open).
      await PopoverToggleProbe(ctx: ctx, w: w, name: "workspace title ⋯", at: {
        await E2EInput.hover(to: try title(), in: w)
        _ = await ctx.poll(timeout: 2) { E2EViewFrames.frame("workspaceTitle.more", in: w) != nil }
        try await self.windowAtRest(ctx, "the ⋯ settled", in: w)
        let more = try ctx.unwrap(E2EViewFrames.frame("workspaceTitle.more", in: w), "the ⋯")
        let at = NSPoint(x: more.midX, y: more.midY)
        await E2EInput.hover(to: at, in: w)
        return at
      }, window: settingsWindow, asked: editing, reset: closeSettings).run()

      // With the workspace row on: the row title's ⋯, and the sidebar's corner + (its create menu).
      try workspaceRowOn(ctx, app)
      try await self.windowAtRest(ctx, "the workspace row settled", in: w)
      await PopoverToggleProbe(ctx: ctx, w: w, name: "workspace row ⋯", at: {
        let more = try await ctx.visibleControl("workspaceRow.settings", in: w, "the row title's ⋯")
        let at = NSPoint(x: more.midX, y: more.midY)
        await E2EInput.hover(to: at, in: w)
        return at
      }, window: settingsWindow, asked: editing, reset: closeSettings).run()
      @MainActor func menuWindow() -> NSWindow? { windowShowing("sidebar.createMenu")?.0 }
      await PopoverToggleProbe(ctx: ctx, w: w, name: "corner +", at: {
        let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
        let at = NSPoint(x: plus.midX, y: plus.midY)
        await E2EInput.hover(to: at, in: w)
        return at
      }, window: menuWindow, asked: { app.layout.showingSidebarCreateMenu }, reset: {
        if let menu = menuWindow() { await E2EInput.press(.escape, in: menu) }
        _ = await ctx.poll(timeout: 2) { menuWindow() == nil && !app.layout.showingSidebarCreateMenu }
      }).run()
    }

    // The top bar's translator (Dew Agent's translation): its tests.
    s.addTests(at: "titleBar.translator")

    // A popover fades out for 75 ms before its window goes (`DewPopover.close`). From the start of that fade it's gone
    // for the person: a click on it (here on the create menu's New Workspace row) does nothing, and the keyboard is
    // back with the window (a fading menu still key would take the click: the row would run and make a workspace).
    s.test("popover glass: while one fades out it takes no click and the keyboard is its window's again",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      _ = try await ctx.workspace(d, "Fade", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "in front, settled", in: w)
      let before = Set(app.library.workspaces.map(\.id))
      ctx.onCleanup {
        for made in app.library.workspaces where !before.contains(made.id) { app.actions.deleteWorkspace(made, undoable: false) }
      }
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
      let plusAt = NSPoint(x: plus.midX, y: plus.midY)
      await E2EInput.hover(to: plusAt, in: w)
      await E2EInput.click(at: plusAt, in: w)
      try await ctx.waitUntil("the menu opens", timeout: 3) { windowShowing("sidebar.createMenu") != nil }
      let menu = try ctx.unwrap(windowShowing("sidebar.createMenu")?.0, "the menu's window")
      try await self.windowAtRest(ctx, "the menu settled", in: menu)
      let row = try ctx.unwrap(E2EViewFrames.frame("sidebar.createMenu.workspace", in: menu), "New Workspace")
      ctx.expect(menu.isKeyWindow, "the open menu has the keyboard")

      // Esc (what it does), then at once, inside the fade: where the keyboard is, and a click on New Workspace.
      menu.cancelOperation(nil)
      // Its alpha only starts going down on the next frame: still on screen is what says the close is under way.
      let fading = menu.isVisible
      let keys = (menu: menu.isKeyWindow, window: w.isKeyWindow)
      let at = NSPoint(x: row.midX, y: row.midY)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let e = E2EInput.mouseEvent(type, at: at, in: menu, pressure: type == .leftMouseDown ? 1 : 0) { E2EInput.dispatch(e) }
        if type == .leftMouseDown { await ctx.sleep(0.01) }  // a click's press and release, 10 ms apart
      }
      let stillUp = menu.isVisible
      ctx.log("closing: on screen \(fading) (alpha \(menu.alphaValue)), menu key \(keys.menu), window key \(keys.window); still up after the click \(stillUp)")
      ctx.expect(fading && stillUp, "Esc closes it, and the click lands while it's still on screen (its fade)",
                 "on screen \(fading), after the click \(stillUp)")
      ctx.expect(!keys.menu && keys.window, "from the start of its fade the keyboard is the window's",
                 "menu key \(keys.menu), window key \(keys.window)")
      ctx.expect(await ctx.poll(timeout: 2) { windowShowing("sidebar.createMenu") == nil && !app.layout.showingSidebarCreateMenu },
                 "then it's gone")
      _ = await ctx.poll(timeout: 0.8) { Set(app.library.workspaces.map(\.id)) != before }
      ctx.expect(Set(app.library.workspaces.map(\.id)) == before, "the click on the fading menu ran nothing (no new workspace)")
    }

    // Your buttons' "…" (a list of the folded buttons in a dewPopover). Its action toggles, so a press
    // that closed the list went on to open it again; the press on its "…" now only closes it.
    s.test("title bar double-click: a second click on a \"…\" of folded buttons closes its list, a third opens it, one while it opens leaves it whole",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let saved = app.preferences.buttonLayout, frame = w.frame
      ctx.onCleanup {
        app.preferences.buttonLayout = saved
        w.setFrame(frame, display: true)
      }
      // A loaded page (its title bar's buttons show) and four of the person's own buttons in each bar, in a window
      // narrowed until some fold into a "…" (where depends on the bars' controls, as `your buttons`' width sweep finds).
      let ids = try await ctx.workspace(d, "Folded", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickSettledRow(d, w, ids["a"])
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")), "tab")
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      app.preferences.buttonLayout = .standard
      for id in [CommandID.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage] {
        app.preferences.buttonLayout.add(id, to: .topBar)
        app.preferences.buttonLayout.add(id, to: .titleBar)
      }
      try await ctx.env.ensureForeground(w)
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      @MainActor func folded() -> Bool { shown("topbar.overflow.topBar") || shown("topbar.overflow.titleBar") }
      var width = min(frame.width, 1000)
      while !folded(), width >= max(w.minSize.width, 560) {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        _ = await ctx.poll(timeout: 0.6) { folded() }
        width -= 20
      }
      ctx.log("a \"…\" at \(Int(w.frame.width)) pt: top bar \(shown("topbar.overflow.topBar")), title bar \(shown("topbar.overflow.titleBar"))")
      try await ctx.waitUntil("a \"…\" shows", timeout: 2) { folded() }
      try await self.windowAtRest(ctx, "the \"…\" settled", in: w)
      let id = shown("topbar.overflow.topBar") ? "topbar.overflow.topBar" : "topbar.overflow.titleBar"
      @MainActor func list() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("buttonOverflow.editButtons", in: $0) != nil }
      }
      await PopoverToggleProbe(ctx: ctx, w: w, name: "\"…\" (\(id))", at: {
        let more = try ctx.unwrap(E2EViewFrames.frame(id, in: w), "the \"…\"")
        let at = NSPoint(x: more.midX, y: more.midY)
        await E2EInput.hover(to: at, in: w)
        return at
      }, window: list, asked: { list() != nil }, reset: {
        list()?.cancelOperation(nil)
        _ = await ctx.poll(timeout: 2) { list() == nil }
      }).run()
    }

    s.test("title bar double-click: a second click on the mini-window's ⌄ closes its list, a third opens it, one while it opens leaves it whole",
           requires: shell.union([.foreground])) { ctx in
      let (d, _) = try await ctx.shell()
      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      let controller = mini.windowController as? MiniWindowController
      let list = try ctx.unwrap(controller?.workspaceList, "the link's ⌄ list")
      let state = try ctx.unwrap(controller?.state, "mini-window state")
      try await ctx.waitUntil("the list is built after the window opens", timeout: 5) { list.isPrepared }
      try await ctx.waitUntil("⌄ in the header", timeout: 3) { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini) != nil }
      await PopoverToggleProbe(ctx: ctx, w: mini, name: "mini-window ⌄", at: {
        let chevron = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini), "⌄")
        let at = NSPoint(x: chevron.midX, y: chevron.midY)
        await E2EInput.hover(to: at, in: mini)
        return at
      }, window: { list.window.flatMap { $0.isVisible ? $0 : nil } }, asked: { state.showWorkspaceList }, reset: {
        list.close()
        _ = await ctx.poll(timeout: 3) { list.phase == .hidden }
      }).run()
    }

    // The title-bar strip (the window's top 32 pt) was the window server's to drag, over every top-bar button: a click
    // with a normal click's small wobble ran the button and moved the window a few points with the pointer
    // (`RootHostingView.opaqueRectForWindowMoveWhenInTitlebar`). Real input: posted events never reach the window server.
    s.test("title bar drag: a click with a small wobble on a top-bar button (back, the sidebar's) runs it and leaves the window where it is; the empty strip still drags and zooms it",
           timeout: 150, requires: [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]) { ctx in
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real clicks needed") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Title bar drag", tree: [("t", []), ("s", [])],
                                        urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html")])
      try await ctx.clickRow(d, w, ids["t"])
      let browser = try await ctx.readyBrowser(d, w, ids["t"])
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["t"]), "tab id")), "tab")
      try await ctx.loadFixture(browser, "/theme/blue.html")   // a real navigation: back's own click goes back
      try await ctx.waitUntil("back shows", timeout: 5) { tab.liveState.canGoBack && E2EViewFrames.frame("topbar.back", in: w) != nil }
      // Inset from the screen's edges: a screen-sized window at the bottom of a test Mac's second display stopped 30 pt
      // into every 40 pt drag down.
      let original = w.frame, sidebar = app.layout.showLeftPanel
      let main = w as? MainWindow
      let start = original.insetBy(dx: original.width / 10, dy: original.height / 10).integral   // whole points: AppKit rounds
      w.setFrame(start, display: true)
      ctx.onCleanup {
        w.setFrame(original, display: true)
        if app.layout.showLeftPanel != sidebar { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
      }
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "back has scaled in", in: w)
      let strip = w.contentLayoutRect.maxY   // the title-bar strip is above it
      ctx.log("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), title-bar strip \(w.frame.height - strip) pt")
      @MainActor func moved() -> String { "window \(start) → \(w.frame)" }

      /// Presses `id`'s button where it's in the title-bar strip, with a 3 pt wobble before letting go: `acted` comes true
      /// and the window stays.
      @MainActor func press(_ id: String, _ what: String, acted: @MainActor () -> Bool) async throws {
        let control = try await ctx.visibleControl(id, in: w, what)
        try ctx.require(control.maxY > strip + 4, "\(what) reaches into the title-bar strip", "\(control), strip from \(strip)")
        let at = NSPoint(x: control.midX, y: (max(control.minY, strip) + control.maxY) / 2)
        let hit = w.contentView?.superview?.hitTest(at).map { "\(type(of: $0))".prefix(40) } ?? "-"
        await RealPointer.press(at: at, in: w, wobble: 3)
        let ran = await ctx.poll(timeout: 3) { acted() }
        ctx.log("\(what) at \(control), pressed at \(at) (\(hit)): ran \(ran), \(moved())")
        ctx.expect(ran, "\(what): the click runs it")
        _ = await ctx.poll(timeout: 0.3) { w.frame != start }
        ctx.expect(w.frame == start, "\(what): the window stays", moved())
        w.setFrame(start, display: true)
      }

      try await press("topbar.sidebarToggle", "the sidebar button") { app.layout.showLeftPanel != sidebar }
      app.layout.toggleLeftPanel(focusMode: app.focus.focusMode)
      try await ctx.waitUntil("the sidebar is back", timeout: 3) { app.layout.showLeftPanel == sidebar }
      try await self.windowAtRest(ctx, "the sidebar back, settled", in: w)
      // Back takes no first click (a click on it in an inactive window only brings the window forward): last, in front.
      try await ctx.env.ensureForeground(w)
      try await press("topbar.back", "back") { tab.liveState.canGoForward }

      // With the address in the docked sidebar, at Default spacing, its navigation row sits over the column's top (on the
      // gaps from the stoplights): a press on the top edge of back, reload and Ask Dew runs each as a press in its middle
      // does, and the pointer there lights back up. AppKit gives a view no click or hover outside its parent's frame.
      do {
        let (edgePlacement, edgeAddress, edgeSpacing) = (app.sidebarPlacement, app.preferences.addressBarInSidebar, app.sidebarSpacing)
        let restoreEdge: @MainActor () -> Void = {
          if app.buttonEditing.isEditing { app.buttonEditing.isEditing = false }
          if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
          app.sidebarSpacing = edgeSpacing
          app.setBoolPreference(.addressBarInSidebar, edgeAddress)
          app.sidebarPlacement = edgePlacement
        }
        ctx.onCleanup { restoreEdge() }
        app.sidebarPlacement = .left
        app.setBoolPreference(.addressBarInSidebar, true)
        app.sidebarSpacing = .default
        app.setLeftPanel(showing: true, floating: false)
        try await ctx.loadFixture(browser, "/theme/blue.html")
        try await ctx.waitUntil("the sidebar's back shows", timeout: 5) {
          guard tab.liveState.canGoBack, let back = E2EViewFrames.frame("topbar.back", in: w),
                let sidebar = E2EViewFrames.frame("sidebar", in: w) else { return false }
          return back.midX > sidebar.minX && back.midX < sidebar.maxX
        }
        await ctx.sleep(0.6)
        w.setFrame(start, display: true)
        try await ctx.env.ensureForeground(w)
        // Back lights up with the pointer on its top edge.
        let back = try ctx.unwrap(E2EViewFrames.frame("topbar.back", in: w), "the sidebar's back")
        RealPointer.move(to: NSPoint(x: back.midX, y: back.minY - 40), in: w)
        await ctx.sleep(0.4)
        RealPointer.move(to: NSPoint(x: back.midX, y: back.maxY - 0.5), in: w)
        let lit = await ctx.poll(timeout: 1.5) {
          (w.contentView?.superview?.hitTest(NSPoint(x: back.midX, y: back.midY)) as? TopBarTrackingNSView)?.isHovering == true
        }
        ctx.expect(lit, "the sidebar's back lights up with the pointer on its top edge", NSStringFromRect(back))
        // Beside the buttons, at the same height, a press is still the top bar's: a drag there moves the window.
        let reload = try ctx.unwrap(E2EViewFrames.frame("topbar.button.arrow.clockwise", in: w), "the sidebar's reload")
        let askDew = try ctx.unwrap(E2EViewFrames.frame("topbar.dewAgent", in: w), "the sidebar's Ask Dew")
        let beside = NSPoint(x: (reload.maxX + askDew.minX) / 2, y: back.maxY - 0.5)
        let besideHit = w.contentView?.superview?.hitTest(beside)
        ctx.expect(besideHit is TopBarChromeNSView, "beside the sidebar's buttons, at their top edge, a press is the top bar's",
                   "\(beside): \(besideHit.map { "\(type(of: $0))" } ?? "-")")
        @MainActor func dragged() -> Bool { abs(w.frame.minX - start.minX - 40) <= 2 && abs(w.frame.minY - start.minY + 40) <= 2 }
        for attempt in 1...2 where !dragged() {
          // Twice at most: in the macOS 26 VM a posted press can reach neither the app nor the window server.
          if attempt == 2 {
            w.setFrame(start, display: true)
            await ctx.sleep(3)
          }
          await RealPointer.press(at: beside, in: w, wobble: 40)
          await ctx.sleep(0.3)
          ctx.log("drag \(attempt) beside the sidebar's buttons from \(beside): \(moved())")
        }
        ctx.expect(dragged(), "a drag beside the sidebar's buttons, at their top edge, moves the window with the pointer", moved())
        w.setFrame(start, display: true)
        await ctx.sleep(0.4)
        @MainActor func pressTopEdge(_ id: String, _ what: String, ran: @MainActor () async -> Bool) async throws {
          let control = try await ctx.visibleControl(id, in: w, what)
          let at = NSPoint(x: control.midX, y: control.maxY - 0.5)
          let hit = w.contentView?.superview?.hitTest(at).map { "\(type(of: $0))".prefix(40) } ?? "-"
          await RealPointer.press(at: at, in: w, wobble: 0)
          let didRun = await ran()
          ctx.log("\(what) at \(control), pressed on its top edge at \(at) (\(hit)): ran \(didRun), \(moved())")
          ctx.expect(didRun, "\(what): a press on its top edge runs it", "\(control), pressed at \(at), hit \(hit)")
          ctx.expect(w.frame == start, "\(what): the window stays", moved())
          w.setFrame(start, display: true)
        }
        try await pressTopEdge("topbar.back", "the sidebar's back") { await ctx.poll(timeout: 2) { tab.liveState.canGoForward } }
        await ctx.sleep(0.4)
        _ = try await ctx.js(browser, "window.e2eReloaded = false")
        try await pressTopEdge("topbar.button.arrow.clockwise", "the sidebar's reload") {
          for _ in 0..<30 {
            if let marker = try? await ctx.js(browser, "typeof window.e2eReloaded"), "\(marker)".contains("undefined") { return true }
            await ctx.sleep(0.1)
          }
          return false
        }
        await ctx.sleep(0.4)
        @MainActor func pressAskDew(_ what: String) async throws {
          try await pressTopEdge("topbar.dewAgent", "the sidebar's Ask Dew\(what)") {
            await ctx.poll(timeout: 2) { app.rightPanel.isShowingOrOpening && app.rightPanel.sideViewType == .assistant }
          }
          if app.rightPanel.isShowingOrOpening { app.toggleSideView(.assistant) }
          _ = await ctx.poll(timeout: 3) { !app.rightPanel.isShowingOrOpening }
          await ctx.sleep(0.6)
        }
        try await pressAskDew("")
        // At Spacious the row is in the column; back at Default it reaches over again (no shell layout comes for either).
        for spacing in [SidebarSpacing.spacious, .default] {
          app.sidebarSpacing = spacing
          await ctx.sleep(0.8)
          try await pressAskDew(" at \(spacing.title)")
        }
        // A split page and Customize Buttons take the row out of the sidebar and put it back: the sidebar's frame stays,
        // so nothing it shows moves while the page or the buttons do.
        let side = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["s"]), "side page id")), "side page")
        let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
        if !side.displayInSideView { app.actions.toggleTabInSideView(side) }
        app.actions.setPrimary(tab, in: workspace)
        app.actions.setSecondary(side, in: workspace)
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        _ = await ctx.poll(timeout: 3) { !app.rightPanel.isShowingOrOpening }
        await ctx.sleep(0.8)
        let steps: [(String, @MainActor () -> Void, @MainActor () -> Bool)] = [
          ("a split page opens", { app.toggleSplitScreen() }, { app.splitScreenShowsSideTab }),
          ("Customize Buttons turns on", { app.buttonEditing.isEditing = true }, { app.buttonEditing.isEditing }),
          ("Customize Buttons turns off", { app.buttonEditing.isEditing = false }, { !app.buttonEditing.isEditing }),
          ("the split page closes", { app.toggleSplitScreen() }, { !app.rightPanel.isShowingOrOpening }),
          ("Customize Buttons turns on", { app.buttonEditing.isEditing = true }, { app.buttonEditing.isEditing }),
          ("Customize Buttons turns off", { app.buttonEditing.isEditing = false }, { !app.buttonEditing.isEditing }),
        ]
        for (what, act, done) in steps {
          let before = E2EViewFrames.frame("sidebar", in: w)
          var seen: [CGRect] = []
          act()
          for _ in 0..<100 {
            if let frame = E2EViewFrames.frame("sidebar", in: w), frame != seen.last { seen.append(frame) }
            await ctx.sleep(0.01)
          }
          ctx.expect(done(), "\(what)")
          ctx.expect(seen.allSatisfy { $0 == before }, "\(what): the sidebar's frame stays",
                     "\(before.map(NSStringFromRect) ?? "-") → \(seen.map(NSStringFromRect).joined(separator: ", "))")
        }
        restoreEdge()
        _ = await ctx.poll(timeout: 3) { !app.rightPanel.isShowingOrOpening }
        await ctx.sleep(0.8)
      }

      // The floating panel's sidebar button (its header, over the top bar), on the right and the left, at rest; then the
      // docked sidebar's own, 0.15 s after that click pinned the panel, while the sidebar still slides in under a still
      // pointer; then, pinned again, the docked one pressed where the pinning click let go, 1 s later and with no move
      // in between, once the slide has settled (or at once, with animations off): the same wobble runs each and leaves
      // the window. Both address settings: with the address in the sidebar, closing enters Focus.
      let savedLayout = E2ESidebarLayout(app.layout)
      let (placement, sidebarAddress, focus) = (app.sidebarPlacement, app.preferences.addressBarInSidebar, app.focus.focusMode)
      let animations = app.preferences.enableAnimations
      ctx.onCleanup {
        app.setBoolPreference(.enableAnimations, animations)
        app.setFocusMode(focus)
        app.setBoolPreference(.addressBarInSidebar, sidebarAddress)
        app.sidebarPlacement = placement
        savedLayout.restore(app.layout)
      }
      /// Where the last press let go: the real pointer rests there.
      var rest: NSPoint?
      /// The sidebar button there now pressed with the wobble, the pointer moved onto it first or (`still`) pressed where
      /// it rests: whether it ran; the window stays.
      @MainActor func pressToggle(_ what: String, still: Bool = false, acted: @MainActor () -> Bool) async throws {
        let control = try ctx.unwrap(E2EViewFrames.frame("topbar.sidebarToggle", in: w), "\(what) on screen")
        try ctx.require(control.maxY > strip + 4, "\(what) reaches into the title-bar strip", "\(control), strip from \(strip)")
        var at = NSPoint(x: control.midX, y: (max(control.minY, strip) + control.maxY) / 2)
        if still {
          guard let rest, control.contains(rest), rest.y > strip else {
            ctx.log("\(what): not pressed, the pointer rests off it (\(rest.map { NSStringFromPoint($0) } ?? "-"), the button \(control))")
            return
          }
          at = rest
        }
        await RealPointer.press(at: at, in: w, wobble: 3, moveFirst: !still)
        rest = NSPoint(x: at.x + 3, y: at.y - 3)
        let ran = await ctx.poll(timeout: 3) { acted() }
        ctx.log("\(what) at \(control), pressed at \(at): ran \(ran), \(moved())")
        ctx.expect(ran, "\(what): the click runs it")
        ctx.expect(w.frame == start, "\(what): the window stays", moved())
        w.setFrame(start, display: true)
      }
      /// The sidebar floating and shown, as an edge hover leaves it, settled.
      @MainActor func floatingIn(_ tag: String, inSidebar: Bool) async throws {
        app.setFocusMode(false)
        app.setLeftPanel(showing: true, floating: false)
        try await ctx.waitUntil("\(tag): docked first", timeout: 3) { app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled }
        try await self.windowAtRest(ctx, "\(tag): docked, settled", in: w)
        // In Focus with the address in the sidebar (a collapsed docked sidebar enters it).
        if inSidebar { app.setFocusMode(true) }
        app.setLeftPanel(showing: true, floating: true)
        try await ctx.waitUntil("\(tag): the floating panel is in", timeout: 3) {
          app.layout.showLeftPanel && app.layout.leftPanelFloatingEnabled && (main?.isShellMoving != true)
        }
        try await self.windowAtRest(ctx, "\(tag): the floating panel settled", in: w)
        try await ctx.env.ensureForeground(w)
      }
      let pinned: @MainActor () -> Bool = { app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled }
      for (right, inSidebar, animated) in [(true, false, true), (true, true, true), (false, false, true), (false, true, true),
                                           (true, true, false), (false, false, false)] {
        let tag = "\(right ? "right" : "left"), address \(inSidebar ? "in the sidebar" : "on top")\(animated ? "" : ", animations off")"
        app.setBoolPreference(.enableAnimations, animated)
        app.sidebarPlacement = right ? .right : .left
        app.setBoolPreference(.addressBarInSidebar, inSidebar)
        try await floatingIn(tag, inSidebar: inSidebar)
        try await pressToggle("\(tag): the floating panel's sidebar button", acted: pinned)
        await ctx.sleep(0.15)  // the press 0.15 s after it pinned
        try await pressToggle("\(tag): the docked sidebar's button 0.15 s after it pinned") { !app.layout.showLeftPanel }
        try await self.windowAtRest(ctx, "\(tag): hidden, settled", in: w)
        try await floatingIn(tag, inSidebar: inSidebar)
        try await pressToggle("\(tag): the floating panel's sidebar button, again", acted: pinned)
        await ctx.sleep(1)  // the press 1 s after it pinned
        try await pressToggle("\(tag): the docked sidebar's button 1 s after it pinned, the pointer still", still: true) {
          !app.layout.showLeftPanel
        }
        try await self.windowAtRest(ctx, "\(tag): hidden again, settled", in: w)
      }
      app.setBoolPreference(.enableAnimations, animations)
      app.setFocusMode(focus)
      app.setBoolPreference(.addressBarInSidebar, sidebarAddress)
      app.sidebarPlacement = placement
      savedLayout.restore(app.layout)
      try await self.windowAtRest(ctx, "the layout restored", in: w)

      /// A spot of the top bar's empty strip, in the title-bar strip.
      @MainActor func emptyStrip() throws -> NSPoint {
        let frame = try ctx.unwrap(w.contentView?.superview, "the window's frame")
        let y = (w.contentLayoutRect.maxY + w.frame.height) / 2
        let spot = stride(from: w.frame.width / 2, to: w.frame.width - 20, by: 4).map { NSPoint(x: $0, y: y) }
          .first { frame.hitTest($0) is TopBarChromeNSView }
        return try ctx.unwrap(spot, "an empty stretch of the top bar in the title-bar strip")
      }
      /// The window moved as the pointer did: 40 pt right and 40 pt down, within 2 pt (no second drag on top of the first).
      @MainActor func followed() -> Bool { abs(w.frame.minX - start.minX - 40) <= 2 && abs(w.frame.minY - start.minY + 40) <= 2 }
      /// Drags 40 pt from `point`. Once more only if the press never reached the app (no mouse-down in it): in the macOS 26
      /// VM the first posted press after back's click can reach neither the app nor the window server, main too. A press the
      /// app got, with the window not following, fails at once.
      @MainActor func drag(from point: NSPoint) async {
        for attempt in 1...2 {
          var downs = 0
          let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            downs += 1
            return event
          }
          await RealPointer.press(at: point, in: w, wobble: 40)
          _ = await ctx.poll(timeout: 0.3) { followed() }
          if let monitor { NSEvent.removeMonitor(monitor) }
          let under = NSWindow.windowNumber(at: w.convertPoint(toScreen: point), belowWindowWithWindowNumber: 0)
          ctx.log("drag \(attempt) from \(point): \(downs) mouse-down(s) in the app, window there \(under) (this one \(w.windowNumber)), "
                  + "moved by (\(w.frame.minX - start.minX), \(w.frame.minY - start.minY))")
          if followed() || downs > 0 || attempt == 2 { return }
          w.setFrame(start, display: true)
          await ctx.sleep(3)  // a fresh try, well past the last one's press
        }
      }
      // A drag there moves the window with the pointer.
      await drag(from: try emptyStrip())
      ctx.expect(followed(), "a drag on the empty strip moves the window with the pointer, 40 pt each way", moved())

      // A double-click there zooms it (from a frame smaller than the screen's).
      let small = start.insetBy(dx: start.width / 6, dy: start.height / 6)
      w.setFrame(small, display: true)
      try await self.windowAtRest(ctx, "the smaller window settled", in: w)
      await RealPointer.doubleClick(at: try emptyStrip(), in: w)
      ctx.expect(await ctx.poll(timeout: 3) { w.isZoomed && w.frame.width > small.width }, "a double-click on the empty strip zooms the window",
                 "window \(small) → \(w.frame)")

      // The top bar hidden (auto-hide, not revealed): the window's top margin, above the card, still drags it.
      w.setFrame(start, display: true)
      let autoHide = app.layout.autoHideTopBar
      ctx.onCleanup { app.layout.autoHideTopBar = autoHide }
      app.layout.autoHideTopBar = true
      app.layout.showTopBar = false
      try await ctx.waitUntil("the top bar hides", timeout: 3) { E2EViewFrames.frame("topbar.buttons", in: w) == nil }
      try await self.windowAtRest(ctx, "the top bar hidden, settled", in: w)
      // 6 pt down: the top 4 pt are the window frame's own edge, which drags the window whatever is under it.
      let margin = NSPoint(x: w.frame.width * 0.6, y: w.frame.height - ShellGeometry.margin * 0.75)
      ctx.log("the hidden bar's margin at \(margin): \(w.contentView?.superview?.hitTest(margin).map { "\(type(of: $0))".prefix(40) } ?? "-")")
      await drag(from: margin)
      ctx.expect(followed(), "the top bar hidden: a drag on the window's top margin moves it with the pointer, 40 pt each way", moved())

      // Revealed by the window's top edge (its top 1 pt, which resizes the window on a press): a drag from the margin
      // just under it as the bar comes in (about 0.2 s on, its motion not settled) still moves the window.
      w.setFrame(start, display: true)
      app.layout.showTopBar = false
      try await ctx.waitUntil("the top bar hidden again", timeout: 3) { E2EViewFrames.frame("topbar.buttons", in: w) == nil }
      try await self.windowAtRest(ctx, "the top bar hidden again, settled", in: w)
      let edge = NSPoint(x: margin.x, y: w.frame.height - 0.5)
      RealPointer.move(to: NSPoint(x: edge.x, y: edge.y - 40), in: w)
      await ctx.sleep(0.2)  // the pointer's pace up to the edge
      RealPointer.move(to: edge, in: w)
      try await ctx.waitUntil("the top edge reveals the top bar", timeout: 2) { app.layout.showTopBar }
      await drag(from: margin)   // its press 0.15 s after its move there
      ctx.expect(followed(), "the top bar coming in from the top edge: a drag just under it moves the window with the pointer", moved())
    }

    // The top bar's buttons act on the click that brings their window forward (back and forward don't: the test above).
    // When that click only brought the window forward, the tour's Lazy Search step (then on its own button), with Dew
    // behind, never opened Lazy Search. Posted clicks with another window key, so it runs behind as well as in front.
    // (The sidebar's New Page row, where the step points now: `UIFirstClickTests`.)
    s.test("title bar first click: with another window key, one click on the sidebar button or the pill's Copy link runs it; one on the workspace breadcrumb does nothing in the main window",
           requires: [.shellDriver, .commandDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let ids = try await ctx.workspace(d, "Title bar first click", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      try await ctx.clickRow(d, w, ids["t"])
      _ = try await ctx.readyBrowser(d, w, ids["t"])
      let tabID = try ctx.unwrap(ids["t"], "tab id")
      let sidebar = app.layout.showLeftPanel
      ctx.onCleanup { if app.layout.showLeftPanel != sidebar { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) } }
      let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      ctx.onCleanup { other.orderOut(nil) }

      /// Another window key, then one posted click at `point`: `acted` comes true.
      @MainActor func firstClick(_ what: String, at point: NSPoint, acted: @MainActor () -> Bool) async throws {
        other.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(what): the main window isn't key", timeout: 3) { !w.isKeyWindow }
        let hit = w.contentView?.superview?.hitTest(point).map { "\(type(of: $0))".prefix(40) } ?? "-"
        await E2EInput.click(at: point, in: w)
        let ran = await ctx.poll(timeout: 3) { acted() }
        ctx.log("\(what) at \(point) (\(hit)): ran \(ran), sidebar \(app.layout.showLeftPanel), command bar \(commands.e2eIsCommandBarOpen)")
        ctx.expect(ran, "\(what): the first click runs it", String(hit))
      }
      @MainActor func middle(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.midX, y: rect.midY) }

      let toggle = try ctx.unwrap(E2EViewFrames.visibleFrame("topbar.sidebarToggle", in: w), "the sidebar button")
      try await firstClick("the sidebar button", at: middle(toggle)) { app.layout.showLeftPanel != sidebar }
      app.layout.toggleLeftPanel(focusMode: app.focus.focusMode)
      try await ctx.waitUntil("the sidebar is back", timeout: 3) { app.layout.showLeftPanel == sidebar }
      try await self.windowAtRest(ctx, "the sidebar back, settled", in: w)

      let link = try ctx.unwrap(E2EViewFrames.visibleFrame("topbar.button.link", in: w), "the pill's Copy link")
      try await firstClick("the pill's Copy link", at: middle(link)) { app.toasts.toasts.contains { $0.title == "Copied link" } }

      // The sidebar hidden: the workspace leads the title, its "/" just before the favicon (5 pt apart). The title's click
      // area lies over it (a click there edits the address), and in the main window that takes no first click, as the
      // title doesn't: the click only brings the window forward.
      if app.layout.showLeftPanel { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
      try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !app.layout.showLeftPanel }
      try await self.windowAtRest(ctx, "the sidebar hidden, settled", in: w)
      let title = try ctx.unwrap(E2EViewFrames.visibleFrame("topbar.title.\(tabID)", in: w), "the page's title")
      let crumb = NSPoint(x: title.minX - 9, y: title.midY)
      other.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the main window isn't key", timeout: 3) { !w.isKeyWindow }
      let hit = w.contentView?.superview?.hitTest(crumb).map { "\(type(of: $0))".prefix(40) } ?? "-"
      await E2EInput.click(at: crumb, in: w)
      _ = await ctx.poll(timeout: 1) { app.layout.showLeftPanel || commands.e2eIsCommandBarOpen }
      ctx.log("the workspace breadcrumb at \(crumb) (\(hit)): sidebar \(app.layout.showLeftPanel), command bar \(commands.e2eIsCommandBarOpen)")
      ctx.expect(!app.layout.showLeftPanel && !commands.e2eIsCommandBarOpen, "the workspace breadcrumb takes no first click in the main window",
                 String(hit))
      if commands.e2eIsCommandBarOpen { E2ECommandDriver.system?.env.modals.dismiss() }
    }

    // The same for a mini-window's header: its title-bar strip was the window server's to drag (`MiniWindowHostingView`).
    s.test("title bar drag: a click with a small wobble on a mini-window header button (⌄, back) or the title runs it and leaves the window where it is; the header's empty strip and the title still drag it (the title an inactive one's too), the strip zooms it",
           requires: [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]) { ctx in
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real clicks needed") }
      let (d, main) = try await ctx.shell()
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      let controller = try ctx.unwrap(mini.windowController as? MiniWindowController, "mini-window controller")
      let list = try ctx.unwrap(controller.workspaceList, "the link's ⌄ list")
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: id), "page browser")
      try await ctx.loadFixture(browser, "/theme/blue.html")   // a real navigation: back's own click goes back
      try await ctx.waitUntil("back shows", timeout: 5) { tab.liveState.canGoBack && E2EViewFrames.frame("miniWindow.back", in: mini) != nil }
      try await ctx.waitUntil("the list is built after the window opens", timeout: 5) { list.isPrepared }
      let start = mini.frame
      ctx.onCleanup { mini.setFrame(start, display: true) }
      try await ctx.env.ensureForeground(mini)
      mini.makeKeyAndOrderFront(nil)
      try await self.windowAtRest(ctx, "back has scaled in", in: mini)
      let strip = mini.contentLayoutRect.maxY   // the title-bar strip is above it
      ctx.log("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), title-bar strip \(mini.frame.height - strip) pt")
      @MainActor func moved() -> String { "window \(start) → \(mini.frame)" }
      @MainActor func hit(_ at: NSPoint) -> String { mini.contentView?.superview?.hitTest(at).map { "\(type(of: $0))".prefix(40) }.map(String.init) ?? "-" }

      /// Presses `id`'s button where it's in the title-bar strip, with a 3 pt wobble before letting go: `acted` comes true
      /// and the window stays.
      @MainActor func press(_ id: String, _ what: String, acted: @MainActor () -> Bool) async throws {
        let control = try await ctx.visibleControl(id, in: mini, what)
        try ctx.require(control.maxY > strip + 4, "\(what) reaches into the title-bar strip", "\(control), strip from \(strip)")
        let at = NSPoint(x: control.midX, y: (max(control.minY, strip) + control.maxY) / 2)
        let under = hit(at)
        await RealPointer.press(at: at, in: mini, wobble: 3)
        let ran = await ctx.poll(timeout: 3) { acted() }
        ctx.log("\(what) at \(control), pressed at \(at) (\(under)): ran \(ran), \(moved())")
        ctx.expect(ran, "\(what): the click runs it")
        _ = await ctx.poll(timeout: 0.3) { mini.frame != start }
        ctx.expect(mini.frame == start, "\(what): the window stays", moved())
        mini.setFrame(start, display: true)
      }
      try await press("miniWindow.openIn.list.\(id)", "⌄") { controller.state.showWorkspaceList }
      list.close()
      try await ctx.waitUntil("the list closed", timeout: 3) { list.phase == .hidden }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window is key", timeout: 3) { mini.isKeyWindow }
      try await self.windowAtRest(ctx, "the mini-window settled", in: mini)
      try await press("miniWindow.back", "back") { tab.liveState.canGoForward }
      // The title, with the same wobble: it edits the address (a mini-window's title drags from 6 pt).
      mini.makeKeyAndOrderFront(nil)
      try await press("miniWindow.titleArea", "the title") { commands.e2eIsCommandBarOpen }
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("the address editing closed", timeout: 3) { !commands.e2eIsCommandBarOpen }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window is key again", timeout: 3) { mini.isKeyWindow }
      try await self.windowAtRest(ctx, "the mini-window settled again", in: mini)

      /// The window moved as the pointer did: 40 pt right and 40 pt down, within 2 pt (no second drag on top of the first).
      @MainActor func followed() -> Bool { abs(mini.frame.minX - start.minX - 40) <= 2 && abs(mini.frame.minY - start.minY + 40) <= 2 }
      @MainActor func drag(_ what: String, from point: NSPoint) async {
        mini.setFrame(start, display: true)
        _ = await ctx.poll(timeout: 2) { mini.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
        let under = hit(point)
        await RealPointer.press(at: point, in: mini, wobble: 40)
        _ = await ctx.poll(timeout: 0.3) { followed() }
        ctx.log("drag on \(what) from \(point) (\(under)): moved by (\(mini.frame.minX - start.minX), \(mini.frame.minY - start.minY))")
        ctx.expect(followed(), "a drag on \(what) moves the window with the pointer, 40 pt each way", moved())
      }
      // The header's empty strip, in the title-bar strip and below it.
      let frame = try ctx.unwrap(mini.contentView?.superview, "the window's frame")
      @MainActor func emptyHeader(y: CGFloat) throws -> NSPoint {
        let spot = stride(from: 70, to: mini.frame.width - 20, by: 2).map { NSPoint(x: $0, y: y) }.first { frame.hitTest($0) is TopBarChromeNSView }
        return try ctx.unwrap(spot, "an empty stretch of the header at \(y)")
      }
      await drag("the header's empty strip", from: try emptyHeader(y: (strip + mini.frame.height) / 2 - 2))
      // Just below the title pill: the header's band under it (the pill sits 5 pt above the header's bottom).
      let pill = try ctx.unwrap(E2EViewFrames.frame("miniWindow.titleBar.\(id)", in: mini), "the title pill")
      await drag("the header below the title-bar strip", from: try emptyHeader(y: pill.minY - 2))
      // The title (`PageAddressHandleNSView`, carrying no page in a mini-window): it moves the window and edits nothing.
      let title = try ctx.unwrap(E2EViewFrames.frame("miniWindow.titleArea", in: mini), "the title")
      let titleAt = NSPoint(x: title.minX + title.width * 0.3, y: title.midY)
      await drag("the title", from: titleAt)
      ctx.expect(!commands.e2eIsCommandBarOpen, "a drag on the title doesn't edit the address")

      // Another window key (as for a link's mini-window opened behind): the title drags it all the same; a plain first
      // click makes it key and edits its address, as ⌄ acts on its first click.
      @MainActor func inactive() async throws {
        mini.setFrame(start, display: true)
        main.makeKey()   // Key: a browser window, not a keyboard-taking panel
        try await ctx.waitUntil("the mini-window isn't key", timeout: 3) { !mini.isKeyWindow }
        try await self.windowAtRest(ctx, "the inactive mini-window settled", in: mini)
      }
      try await inactive()
      await drag("an inactive mini-window's title", from: titleAt)
      try await inactive()
      await RealPointer.press(at: titleAt, in: mini, wobble: 0)
      try await ctx.waitUntil("a first click makes the mini-window key", timeout: 3) { mini.isKeyWindow }
      ctx.expect(await ctx.poll(timeout: 3) { commands.e2eIsCommandBarOpen }, "a first click on an inactive mini-window's title edits its address")
      ctx.log("first click on an inactive mini-window's title: key \(mini.isKeyWindow), address editing \(commands.e2eIsCommandBarOpen), \(moved())")
      ctx.expect(mini.frame == start, "a first click on an inactive mini-window's title leaves it where it is", moved())
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("the address editing closed", timeout: 3) { !commands.e2eIsCommandBarOpen }

      // A double-click on the header's empty strip zooms it (from a frame smaller than the screen's).
      mini.setFrame(start, display: true)
      try await self.windowAtRest(ctx, "the mini-window back at its frame", in: mini)
      await RealPointer.doubleClick(at: try emptyHeader(y: (strip + mini.frame.height) / 2 - 2), in: mini)
      ctx.expect(await ctx.poll(timeout: 3) { mini.isZoomed && mini.frame.width > start.width }, "a double-click on the header's empty strip zooms the window",
                 "window \(start) → \(mini.frame)")
    }
  }
}

/// The real pointer (HID-level events, which the window server sees, and moves windows for).
@MainActor
enum RealPointer {
  static let source = CGEventSource(stateID: .hidSystemState)

  private static func post(_ type: CGEventType, _ p: NSPoint, clicks: Int64 = 1) {
    let y = (NSScreen.screens.first?.frame.maxY ?? 0) - p.y
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: p.x, y: y), mouseButton: .left)
    event?.setIntegerValueField(.mouseEventClickState, value: clicks)
    E2ERealInput.post(event)
  }

  /// Presses at `point` (window coordinates), moves `wobble` points right and down in four steps, and lets go there.
  /// `moveFirst` false: no move to `point` before the press, for a pointer already resting there.
  static func press(at point: NSPoint, in window: NSWindow, wobble: CGFloat, moveFirst: Bool = true) async {
    let p = window.convertPoint(toScreen: point)
    if moveFirst {
      post(.mouseMoved, p)
      try? await Task.sleep(for: .milliseconds(150))
    }
    post(.leftMouseDown, p)
    try? await Task.sleep(for: .milliseconds(60))
    for step in 1...4 {
      let d = wobble * CGFloat(step) / 4
      post(.leftMouseDragged, NSPoint(x: p.x + d, y: p.y - d))
      try? await Task.sleep(for: .milliseconds(20))
    }
    post(.leftMouseUp, NSPoint(x: p.x + wobble, y: p.y - wobble))
    try? await Task.sleep(for: .milliseconds(150))
  }

  /// The pointer moved to `point` (window coordinates), nothing pressed.
  static func move(to point: NSPoint, in window: NSWindow) {
    post(.mouseMoved, window.convertPoint(toScreen: point))
  }

  /// One click at `point` (window coordinates): pressed and let go there.
  static func click(at point: NSPoint, in window: NSWindow) async {
    let p = window.convertPoint(toScreen: point)
    post(.mouseMoved, p)
    try? await Task.sleep(for: .milliseconds(150))
    post(.leftMouseDown, p)
    try? await Task.sleep(for: .milliseconds(60))
    post(.leftMouseUp, p)
    try? await Task.sleep(for: .milliseconds(150))
  }

  /// Two clicks at `point` (window coordinates), within the double-click time.
  static func doubleClick(at point: NSPoint, in window: NSWindow) async {
    let p = window.convertPoint(toScreen: point)
    post(.mouseMoved, p)
    try? await Task.sleep(for: .milliseconds(150))
    for clicks in [Int64(1), 2] {
      post(.leftMouseDown, p, clicks: clicks)
      try? await Task.sleep(for: .milliseconds(40))
      post(.leftMouseUp, p, clicks: clicks)
      try? await Task.sleep(for: .milliseconds(80))
    }
  }
}

/// One popover button clicked as a person toggles its popover: open, closed again, open again; then twice in a row, the
/// second while it fades in, within the double-click time. Through all of it the window stays as it was: macOS's
/// title-bar double-click (the file's header) never zooms or minimizes it.
@MainActor
struct PopoverToggleProbe {
  let ctx: E2EContext
  let w: NSWindow
  let name: String
  /// Where to click, the pointer moved there first (read each time: the ⋯ shows only while hovered).
  let at: @MainActor () async throws -> NSPoint
  /// The popover's window while it's up.
  let window: @MainActor () -> NSWindow?
  /// Whether the app asks for it (its binding or state).
  let asked: @MainActor () -> Bool
  /// Closes it from the app's side and waits until it's gone.
  let reset: @MainActor () async -> Void

  private func opened() -> Bool { asked() && window().map { $0.isVisible && $0.alphaValue > 0.99 } == true }
  private func closed() -> Bool { !asked() && window() == nil }
  private func state() -> String {
    "asked \(asked()), window \(window().map { "visible \($0.isVisible), alpha \($0.alphaValue)" } ?? "none")"
  }

  /// The window as it was before the clicks: not zoomed or minimized by them.
  private func staysPut(_ before: NSRect, _ when: String) {
    ctx.expect(w.frame == before && !w.isMiniaturized, "\(name): \(when), the window stays as it was",
               "\(before) → \(w.frame), zoomed \(w.isZoomed), miniaturized \(w.isMiniaturized)")
  }

  func run() async {
    let before = w.frame
    do {
      await reset()
      // Past the buttons' own "just closed" guards (0.3 s).
      await ctx.sleep(0.5)
      await E2EInput.click(at: try await at(), in: w)
      ctx.expect(await ctx.poll(timeout: 3) { opened() }, "\(name): the first click opens it", state())
      await ctx.sleep(0.5)  // the second click as a person's, once it's open (not within its fade: that's below)
      await E2EInput.click(at: try await at(), in: w)
      await ctx.sleep(0.6)  // its fade out, whole: closed() is read once it's done
      ctx.expect(closed(), "\(name): a second click on it closes it", state())
      await ctx.sleep(0.2)  // with the 0.6 s above, past the buttons' "just closed" guard (0.3 s)
      await E2EInput.click(at: try await at(), in: w)
      ctx.expect(await ctx.poll(timeout: 3) { opened() }, "\(name): a third click opens it again", state())
      staysPut(before, "open, closed and open again")

      // A click while it opens: the first click's release opens it, and the second press lands as soon as its window is
      // up, within its fade (0.12 s designed); bare presses, with none of a whole click's settling between them. Within
      // the double-click time, so the second carries a click count of 2, as the window server would give it: the kind of
      // pair macOS reads as a title-bar double-click (the control above).
      await reset()
      await ctx.sleep(0.5)  // past the buttons' "just closed" guards (0.3 s)
      let p = try await at()
      @MainActor func press(_ clickCount: Int) async {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          if let e = E2EInput.mouseEvent(type, at: p, in: w, clickCount: clickCount, pressure: type == .leftMouseDown ? 1 : 0) {
            E2EInput.dispatch(e)
          }
          if type == .leftMouseDown { await ctx.sleep(0.01) }  // a press and its release, 10 ms apart
        }
      }
      await press(1)
      _ = await ctx.poll(timeout: 2, interval: 0.002) { window() != nil }
      let during = state()
      await press(2)
      await ctx.sleep(1.0)  // whatever the two presses started, finished: read the state it rests in
      let isOpen = opened(), isClosed = closed()
      ctx.log("\(name): second click while it opened (then: \(during)); a second on: \(state())")
      ctx.expect(isOpen || isClosed, "\(name): a click while it opens leaves it open or closed, never half", state())
      staysPut(before, "two presses within the double-click time")
      await ctx.sleep(0.4)  // past the buttons' "just closed" guard (0.3 s)
      await E2EInput.click(at: try await at(), in: w)
      let toggled = await ctx.poll(timeout: 3) { isOpen ? closed() : opened() }
      ctx.expect(toggled, "\(name): and the next click \(isOpen ? "closes" : "opens") it", state())
    } catch {
      ctx.expect(false, "\(name): its button", "\(error)")
    }
    await reset()
  }
}
