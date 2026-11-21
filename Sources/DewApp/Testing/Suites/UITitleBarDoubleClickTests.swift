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

    s.test("title bar double-click: two quick clicks on the main window's popover buttons (workspace title, its ⋯, the corner +) never zoom it",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Double click", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.4)
      let probe = TitleBarDoubleClickProbe(ctx, w)
      probe.describe()

      @MainActor func settings() -> Bool {
        ws.liveState.editingAttribute != nil
          && NSApp.windows.contains { $0 !== w && $0.isVisible && E2EViewFrames.frame("workspaceSettings.name", in: $0) != nil }
      }
      @MainActor func closeSettings() async {
        ws.liveState.editingAttribute = nil
        _ = await ctx.poll(timeout: 2) { !settings() }
      }

      // The workspace title opens Workspace Settings; a click on it again closes them.
      let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "the workspace title")
      let titleAt = NSPoint(x: title.midX, y: title.midY)
      await E2EInput.hover(to: titleAt, in: w)
      await probe.twice("workspace title", at: titleAt, shown: settings)
      await closeSettings()
      await probe.openThenClose("workspace title", at: titleAt, shown: settings)
      await closeSettings()

      // Its ⋯ (shown while the title is hovered).
      await E2EInput.hover(to: titleAt, in: w)
      if await ctx.poll(timeout: 2, { E2EViewFrames.frame("workspaceTitle.more", in: w) != nil }) {
        await ctx.sleep(0.25)
        let more = try ctx.unwrap(E2EViewFrames.frame("workspaceTitle.more", in: w), "the ⋯")
        let moreAt = NSPoint(x: more.minX + 3, y: more.midY - 9)
        await probe.twice("workspace title ⋯", at: moreAt, shown: settings)
        await closeSettings()
        await E2EInput.hover(to: titleAt, in: w)
        _ = await ctx.poll(timeout: 2) { E2EViewFrames.frame("workspaceTitle.more", in: w) != nil }
        await probe.openThenClose("workspace title ⋯", at: moreAt, shown: settings)
        await closeSettings()
      } else {
        ctx.log("no ⋯ on the hovered title: skipped")
      }

      // The sidebar's corner + (its create menu), with the workspace row on.
      try workspaceRowOn(ctx, app)
      await ctx.sleep(0.4)
      @MainActor func menu() -> Bool { windowShowing("sidebar.createMenu") != nil }
      if let plus = E2EViewFrames.frame("sidebar.create", in: w) {
        let plusAt = NSPoint(x: plus.midX, y: plus.midY)
        await E2EInput.hover(to: plusAt, in: w)
        await probe.twice("corner +", at: plusAt, shown: menu)
        if menu() { await E2EInput.press(.escape, in: windowShowing("sidebar.createMenu")?.0 ?? w) }
        _ = await ctx.poll(timeout: 2) { !menu() }
        await probe.openThenClose("corner +", at: plusAt, shown: menu)
        if menu() { await E2EInput.press(.escape, in: windowShowing("sidebar.createMenu")?.0 ?? w) }
      } else {
        ctx.log("no corner + with the row on: skipped")
      }

      // Control: two single clicks on the top bar's empty strip (each clickCount 1, so the strip's own double-click never
      // fires): whatever happens is macOS's gesture alone. Logged, not checked.
      await probe.control()
    }

    // A second click on a popover's button closes it, as Apple's popover did up to Dew 0.0.102 (from 0.0.103 Dew's own
    // closed on the press and the button's action opened it again: the translator stayed open); a third opens it again;
    // and a click while it fades in leaves it whole, open or closed, with the next click toggling from there.
    s.test("title bar double-click: a second click on a popover's button closes it, a third opens it, one while it opens leaves it whole (workspace title, its ⋯, the row ⋯, the corner +)",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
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
      await ctx.sleep(0.4)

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
        await ctx.sleep(0.25)
        let more = try ctx.unwrap(E2EViewFrames.frame("workspaceTitle.more", in: w), "the ⋯")
        let at = NSPoint(x: more.midX, y: more.midY)
        await E2EInput.hover(to: at, in: w)
        return at
      }, window: settingsWindow, asked: editing, reset: closeSettings).run()

      // With the workspace row on: the row title's ⋯, and the sidebar's corner + (its create menu).
      try workspaceRowOn(ctx, app)
      await ctx.sleep(0.4)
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
      await ctx.sleep(0.4)
      let before = Set(app.library.workspaces.map(\.id))
      ctx.onCleanup {
        for made in app.library.workspaces where !before.contains(made.id) { app.actions.deleteWorkspace(made, undoable: false) }
      }
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
      let plusAt = NSPoint(x: plus.midX, y: plus.midY)
      await E2EInput.hover(to: plusAt, in: w)
      await E2EInput.click(at: plusAt, in: w)
      try await ctx.waitUntil("the menu opens", timeout: 3) { windowShowing("sidebar.createMenu") != nil }
      await ctx.sleep(0.4)
      let menu = try ctx.unwrap(windowShowing("sidebar.createMenu")?.0, "the menu's window")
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
        if type == .leftMouseDown { await ctx.sleep(0.01) }
      }
      let stillUp = menu.isVisible
      ctx.log("closing: on screen \(fading) (alpha \(menu.alphaValue)), menu key \(keys.menu), window key \(keys.window); still up after the click \(stillUp)")
      ctx.expect(fading && stillUp, "Esc closes it, and the click lands while it's still on screen (its fade)",
                 "on screen \(fading), after the click \(stillUp)")
      ctx.expect(!keys.menu && keys.window, "from the start of its fade the keyboard is the window's",
                 "menu key \(keys.menu), window key \(keys.window)")
      ctx.expect(await ctx.poll(timeout: 2) { windowShowing("sidebar.createMenu") == nil && !app.layout.showingSidebarCreateMenu },
                 "then it's gone")
      await ctx.sleep(0.8)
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
      for id in [CommandID.lockMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage] {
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
      await ctx.sleep(0.4)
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
  }
}

/// One popover button clicked as a person toggles its popover: open, closed again, open again; then twice in a row, the
/// second while it fades in.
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

  func run() async {
    do {
      await reset()
      // Past the buttons' own "just closed" guards (0.3 s).
      await ctx.sleep(0.5)
      await E2EInput.click(at: try await at(), in: w)
      ctx.expect(await ctx.poll(timeout: 3) { opened() }, "\(name): the first click opens it", state())
      await ctx.sleep(0.5)
      await E2EInput.click(at: try await at(), in: w)
      await ctx.sleep(0.6)
      ctx.expect(closed(), "\(name): a second click on it closes it", state())
      await ctx.sleep(0.2)
      await E2EInput.click(at: try await at(), in: w)
      ctx.expect(await ctx.poll(timeout: 3) { opened() }, "\(name): a third click opens it again", state())

      // A click while it opens: the first click's release opens it, and the second press lands as soon as its window is
      // up, within its fade (0.12 s designed); bare presses, with none of a whole click's settling between them.
      await reset()
      await ctx.sleep(0.5)
      let p = try await at()
      @MainActor func press() async {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          if let e = E2EInput.mouseEvent(type, at: p, in: w, pressure: type == .leftMouseDown ? 1 : 0) { E2EInput.dispatch(e) }
          if type == .leftMouseDown { await ctx.sleep(0.01) }
        }
      }
      await press()
      _ = await ctx.poll(timeout: 2, interval: 0.002) { window() != nil }
      let during = state()
      await press()
      await ctx.sleep(1.0)
      let isOpen = opened(), isClosed = closed()
      ctx.log("\(name): second click while it opened (then: \(during)); a second on: \(state())")
      ctx.expect(isOpen || isClosed, "\(name): a click while it opens leaves it open or closed, never half", state())
      await ctx.sleep(0.4)
      await E2EInput.click(at: try await at(), in: w)
      let toggled = await ctx.poll(timeout: 3) { isOpen ? closed() : opened() }
      ctx.expect(toggled, "\(name): and the next click \(isOpen ? "closes" : "opens") it", state())
    } catch {
      ctx.expect(false, "\(name): its button", "\(error)")
    }
    await reset()
  }
}

/// Two clicks on one point of the main window, and what the window did: its frame, zoomed, miniaturized.
@MainActor
private struct TitleBarDoubleClickProbe {
  let ctx: E2EContext
  let w: NSWindow

  init(_ ctx: E2EContext, _ w: NSWindow) {
    self.ctx = ctx
    self.w = w
  }

  /// The title bar's height (the strip above the content layout rect), the double-click time and the frame's gestures.
  func describe() {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    ctx.log("macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion), double-click time \(NSEvent.doubleClickInterval) s, "
            + "window \(w.frame), zoomed \(w.isZoomed), title bar \(w.frame.height - w.contentLayoutRect.maxY) pt")
    guard let frame = w.contentView?.superview else { return }
    let content = w.contentView
    func visit(_ view: NSView) -> [String] {
      view.gestureRecognizers.map { "\(type(of: view)): \(type(of: $0)) \($0.action.map(NSStringFromSelector) ?? "-") delegate \($0.delegate.map { "\(type(of: $0))" } ?? "-")" }
        + view.subviews.filter { $0 !== content }.flatMap(visit)
    }
    ctx.log("the window frame's gestures: \(visit(frame))")
  }

  private func place(_ p: NSPoint) -> String {
    let hit = w.contentView?.superview?.hitTest(p).map { "\(type(of: $0))" } ?? "-"
    return "\(Int(w.frame.height - p.y)) pt from the window's top, hit \(hit)"
  }

  /// Leaves the window as it was before (`frame`), out of the dock and unzoomed.
  private func restore(_ frame: NSRect) async {
    if w.isMiniaturized {
      w.deminiaturize(nil)
      _ = await ctx.poll(timeout: 3) { !w.isMiniaturized }
    }
    if w.frame != frame {
      w.setFrame(frame, display: true)
      await ctx.sleep(0.6)
    }
  }

  private func check(_ name: String, _ how: String, before: NSRect, zoomedBefore: Bool, gap: Double, shown: Bool) async {
    await ctx.sleep(1.0)
    let after = w.frame, zoomed = w.isZoomed, mini = w.isMiniaturized
    ctx.log("\(name), \(how): mouse-downs \(Int(gap * 1000)) ms apart; popover open after \(shown); window \(before) → \(after), "
            + "zoomed \(zoomedBefore) → \(zoomed), miniaturized \(mini)")
    ctx.expect(after == before && !mini, "\(name), \(how): the window stays as it was",
               "\(before) → \(after), zoomed \(zoomedBefore) → \(zoomed), miniaturized \(mini)")
    await restore(before)
  }

  /// Open, then close at once: the second click about 200 ms after the first (within the double-click time).
  func twice(_ name: String, at p: NSPoint, shown: @MainActor () -> Bool) async {
    let before = w.frame, zoomedBefore = w.isZoomed
    ctx.log("\(name): \(place(p))")
    let t0 = CACurrentMediaTime()
    await E2EInput.click(at: p, in: w)
    let opened = shown()
    let wait = 0.2 - (CACurrentMediaTime() - t0)
    if wait > 0 { await ctx.sleep(wait) }
    let gap = CACurrentMediaTime() - t0
    await E2EInput.click(at: p, in: w)
    ctx.log("\(name), 200 ms: open after the first click \(opened)")
    await check(name, "200 ms", before: before, zoomedBefore: zoomedBefore, gap: gap, shown: shown())
  }

  /// Open, and as soon as it shows, close (a person clicking again once they see it).
  func openThenClose(_ name: String, at p: NSPoint, shown: @MainActor () -> Bool) async {
    let before = w.frame, zoomedBefore = w.isZoomed
    let t0 = CACurrentMediaTime()
    await E2EInput.click(at: p, in: w)
    let opened = await ctx.poll(timeout: 3) { shown() }
    let gap = CACurrentMediaTime() - t0
    if !opened { ctx.log("\(name): the popover didn't open within 3 s") }
    await E2EInput.click(at: p, in: w)
    await check(name, "once shown", before: before, zoomedBefore: zoomedBefore, gap: gap, shown: shown())
  }

  /// Two single clicks on the top bar's empty strip, 200 ms apart (logged only).
  func control() async {
    guard let frame = w.contentView?.superview else { return }
    let points = stride(from: CGFloat(12), to: CGFloat(40), by: 4).flatMap { down in
      stride(from: w.frame.width / 2, to: w.frame.width - 20, by: 4).map { NSPoint(x: $0, y: w.frame.height - down) }
    }
    guard let p = points.first(where: { frame.hitTest($0) is TopBarChromeNSView }) else {
      ctx.log("control: no empty top-bar strip found")
      return
    }
    let before = w.frame, zoomedBefore = w.isZoomed
    let t0 = CACurrentMediaTime()
    await E2EInput.click(at: p, in: w)
    let wait = 0.2 - (CACurrentMediaTime() - t0)
    if wait > 0 { await ctx.sleep(wait) }
    await E2EInput.click(at: p, in: w)
    await ctx.sleep(1.0)
    ctx.log("control, two single clicks on the empty strip (\(place(p))): window \(before) → \(w.frame), zoomed \(zoomedBefore) → \(w.isZoomed), "
            + "miniaturized \(w.isMiniaturized)")
    await restore(before)
  }
}
