import AppKit
import DewCore

/// The sidebar's bottom (2026-11-05): no footer. Sync went (auto-sync does it) and ⌘ went to the top bar, then
/// into Lazy Search (the top bar over the sidebar is the magnifier only): its "Commands" row (once
/// "Search all Dew Commands"; 2026-11-11) and ⌘K open the Command Line on the cheat sheet and feedback. What's last in the page column ends level with
/// the workspace column's last tile (All workspaces, under Shared with me): a pinned New Page row, Main's or the split screen's, or the update card,
/// which pushes the list up. The workspace title, in the footer from 09-29, is back above the first page
/// (at a page row's size, more space to the applets and the first page than between pages, the pinned
/// extensions at its right end); a click on it opens Workspace Settings, where the name and icon are edited.
extension UISuites {
  func addSidebarBottomTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    // Clicks, and Esc only with the app in front (else what Esc runs): it runs in background mode too
    // (`E2EVirtualPointer`).
    s.test("sidebar bottom: no footer; over the sidebar the top bar ends in Lazy Search alone, whose Search all Dew Commands row, like ⌘K, opens the Command Line on the cheat sheet and feedback",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.workspace(d, "Bottom", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      let before = app.layout.leftPanelWidth
      ctx.onCleanup { app.layout.leftPanelWidth = before }
      app.layout.leftPanelWidth = Metrics.sidebarDefaultWidth
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      try await ctx.waitUntil("Lazy Search is on screen over the wider sidebar", timeout: 3) {
        frame("sidebar").map { abs($0.width - Metrics.sidebarDefaultWidth) < 0.5 } == true && frame("topbar.lazySearch") != nil
      }
      let toggle = try ctx.unwrap(frame("topbar.sidebarToggle"), "sidebar toggle"), search = try ctx.unwrap(frame("topbar.lazySearch"), "Lazy Search")
      let sidebar = try ctx.unwrap(frame("sidebar"), "sidebar")
      ctx.log("toggle \(toggle) Lazy Search \(search) sidebar \(sidebar)")
      ctx.expect(abs(search.maxX - (sidebar.maxX - Metrics.appMargin)) < 0.5, "Lazy Search at the segment's end", "ends at \(search.maxX)")
      ctx.expect(abs(toggle.midY - search.midY) < 1, "one row")
      ctx.expect(search.minY > sidebar.maxY - 60, "in the top bar, over the sidebar")
      ctx.expect(frame("topbar.commandLine") == nil && frame("topbar.cleanUp") == nil, "no ⌘ and no clean-up in the top bar")
      ctx.expect(frame("sidebarFooter.sync") == nil && frame("sidebarFooter.commandLine") == nil, "no footer buttons")

      @MainActor func close(_ what: String) async throws {
        if ctx.canUseRealInput(w) {
          await E2EInput.press(.escape, in: w)
        } else {
          system.env.modals.clickOut(keyboardShortcut: true)   // what Esc runs
        }
        try await ctx.waitUntil("\(what) closes", timeout: 3) { !c.e2eIsCommandBarOpen }
      }
      await E2EInput.hover(to: NSPoint(x: search.midX, y: search.midY), in: w)
      await E2EInput.click(at: NSPoint(x: search.midX, y: search.midY), in: w)
      try await ctx.waitUntil("Lazy Search opens", timeout: 3) { c.e2eIsCommandBarOpen && !c.e2eCommandBarResults().isEmpty }
      ctx.onCleanup { E2ECommandDriver.system?.env.modals.dismiss() }
      // The empty bar's "Commands" row (every Dew command; 2026-11-11: it took the "Search all Dew Commands" row's
      // place, `LazySearchOptionsBuilder.emptyBarCommands`), which Tab opens too.
      ctx.expect(c.e2eCommandBarResults().contains { $0.id == "Start|commands" && $0.title == "Commands" }, "Lazy Search offers the Command Line",
                 "\(c.e2eCommandBarResults().map(\.title))")
      _ = ctx.capture(w, "topbar-lazy-search")
      try await close("Lazy Search")

      system.run(.lazySearchCommands)
      try await ctx.waitUntil("⌘K opens the Command Line", timeout: 3) { c.e2eIsCommandBarOpen && !c.e2eCommandBarResults().isEmpty }
      let first = c.e2eCommandBarResults().prefix(2).map(\.title)
      ctx.expectEqual(first, ["Shortcuts cheat sheet", "Report a problem"], "the Command Line opens on the cheat sheet and feedback")
      try await close("the Command Line")
    }

    // Dragged narrower than the narrowest sidebar the top bar's row never spills onto the page's: Lazy Search hides.
    s.test("sidebar bottom: the top bar's row over the sidebar keeps its buttons whole and never spills past the sidebar",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.workspace(d, "Widths", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      let before = app.layout.leftPanelWidth
      ctx.onCleanup { app.layout.leftPanelWidth = before }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      for width in [LayoutState.minLeftPanelWidth, 240, Metrics.sidebarDefaultWidth] {
        app.layout.leftPanelWidth = width
        try await ctx.waitUntil("the sidebar is \(Int(width)) pt", timeout: 3) {
          frame("sidebar").map { abs($0.maxX - width) < 0.5 } == true && frame("topbar.lazySearch") != nil
        }
        await ctx.sleep(0.2)
        let search = try ctx.unwrap(frame("topbar.lazySearch"), "Lazy Search")
        ctx.expect(search.maxX <= width - Metrics.appMargin + 0.5, "\(Int(width)) pt: the row ends inside the sidebar",
                   "Lazy Search ends at \(search.maxX)")
        ctx.expect(abs(search.width - Metrics.topBarButtonMaxWidth) < 0.5, "\(Int(width)) pt: Lazy Search not squeezed", "\(search.width) pt")
      }
    }

    s.test("sidebar bottom: a pinned New Page row (Main's, then the split screen's) and the update card end level with the workspace column's last tile (All workspaces)",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let previousUpdate = app.readyUpdateVersion, previousNote = app.crashNote
      app.readyUpdateVersion = nil
      app.crashNote = nil
      ctx.onCleanup {
        app.readyUpdateVersion = previousUpdate
        app.crashNote = previousNote
      }
      let t = try await ctx.workspace(d, "BottomLong", tree: (1...40).map { ("\($0)", []) })
      let o = t.order
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("every page has a row", timeout: 3) { o.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil } }
      try await ctx.clickRow(d, w, o[0])
      @MainActor func order(_ area: E2ETabSnapshot.Area) -> [String] { ctx.order(d, t.ws).filter { ctx.tab(d, $0)?.area == area } }
      // The workspace column's last tile: All workspaces, under Quick's and Agents'.
      @MainActor func tile() -> NSRect? { E2EViewFrames.frame("sidebar.allWorkspaces", in: w) }
      /// A part's pinned row's pill (36 pt, 2 pt inside its 40 pt row), window coordinates.
      @MainActor func pill(_ part: TabListContainerView.Part) -> NSRect? {
        guard let pin = part.pin else { return nil }
        let row = NSRect(x: 0, y: part.frame.minY + pin.top, width: container.bounds.width, height: pin.height)
        return container.convert(row, to: nil).insetBy(dx: 0, dy: (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2)
      }

      try await ctx.waitUntil("Main's New Page row pinned", timeout: 3) { container.pin?.section == .main && tile() != nil }
      let tileFrame = try ctx.unwrap(tile(), "the column's last tile"), mainPill = try ctx.unwrap(pill(container.main), "pinned pill")
      ctx.log("All workspaces \(tileFrame), pinned New Page pill \(mainPill)")
      ctx.expect(abs(mainPill.minY - tileFrame.minY) < 0.5, "the pinned New Page pill ends level with the tile",
                 "pill bottom \(mainPill.minY), tile bottom \(tileFrame.minY)")
      _ = ctx.capture(w, "bottom-new-page")

      // An update: the card takes the bottom place, the list (and its pinned row) above it.
      app.readyUpdateVersion = "9.9.9"
      try await ctx.waitUntil("the update card shows", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) != nil }
      await ctx.sleep(0.5)
      let card = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "update card")
      let pushed = try ctx.unwrap(pill(container.main), "pinned pill over the card")
      ctx.log("update card \(card), pinned pill \(pushed)")
      ctx.expect(abs(card.minY - tileFrame.minY) < 0.5, "the card ends level with the tile", "card bottom \(card.minY), tile bottom \(tileFrame.minY)")
      ctx.expect(pushed.minY > card.maxY + 4, "the pinned New Page row went up above the card")
      _ = ctx.capture(w, "bottom-update-card")
      // Restart's answers in the card (`ReadyUpdateFlow`): the same frame, the words and the button (or a spinner in its
      // place) swapped.
      ctx.onCleanup { app.services.updateCardState = .ready }
      let states: [(UpdateCardState, String, String)] = [
        (.restarting, "Restarting…", "sidebar.updateReady.spinner"),
        (.downloading(version: "9.9.10"), "Downloading…", "sidebar.updateReady.spinner"),
        (.failed(version: "9.9.10", restarts: true), "Couldn’t download", "sidebar.updateReady.tryAgain"),
        (.checking, "Checking…", "sidebar.updateReady.spinner"),
        (.upToDate(version: "9.9.9"), "You’re up to date", "sidebar.updateReady.upToDate"),
        (.checkFailed, "Couldn’t check", "sidebar.updateReady.tryAgain"),
        (.ready, "Update ready", "sidebar.updateReady.restart"),
      ]
      for (state, words, control) in states {
        app.services.updateCardState = state
        try await ctx.waitUntil("the card shows \(words)", timeout: 3) {
          E2EViewFrames.frame(control, in: w) != nil
        }
        let shown = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "update card showing \(words)")
        ctx.expect(shown == card, "\(words): the card keeps its frame", "\(shown) vs \(card)")
        let slot = try ctx.unwrap(E2EViewFrames.frame(control, in: w), "\(words)'s control")
        ctx.expect(slot.maxX <= card.maxX, "\(words): the control sits in the button's place",
                   "\(slot)")
        let others = ["sidebar.updateReady.spinner", "sidebar.updateReady.tryAgain", "sidebar.updateReady.restart",
                      "sidebar.updateReady.upToDate"].filter { $0 != control }
        ctx.expect(others.allSatisfy { E2EViewFrames.frame($0, in: w) == nil }, "\(words): only its own control shows")
      }
      // At the narrowest sidebar it still stays in the pages' column (the rows' pills, inside the list's bleed).
      let width = app.layout.leftPanelWidth
      ctx.onCleanup { app.layout.leftPanelWidth = width }
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      try await ctx.waitUntil("the sidebar is at its narrowest", timeout: 3) {
        E2EViewFrames.frame("sidebar", in: w).map { abs($0.maxX - LayoutState.minLeftPanelWidth) < 0.5 } == true
      }
      await ctx.sleep(0.3)
      let narrow = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "update card at the narrowest")
      let column = try ctx.unwrap(pill(container.main), "pinned pill at the narrowest").insetBy(dx: TabListContainerView.bleed, dy: 0)
      ctx.expect(narrow.minX >= column.minX - 0.5 && narrow.maxX <= column.maxX + 0.5, "at the narrowest the card stays in the pages' column",
                 "card \(narrow), column \(column)")
      _ = ctx.capture(w, "bottom-update-card-narrowest")
      app.layout.leftPanelWidth = width
      app.readyUpdateVersion = nil
      try await ctx.waitUntil("the card went", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) == nil }
      // Check for updates' answer with no update ready: the card shows for it, in the same place, and goes with it.
      app.services.updateCardState = .upToDate(version: "9.9.9")
      try await ctx.waitUntil("the up-to-date card shows with no update ready", timeout: 3) {
        E2EViewFrames.frame("sidebar.updateReady.upToDate", in: w) != nil
      }
      let answer = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "up-to-date card")
      ctx.expect(answer == card, "the answer takes the update card's place", "\(answer) vs \(card)")
      app.services.updateCardState = .ready
      try await ctx.waitUntil("the answer went", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) == nil }
      // A crash note holds the card place over Update ready; while Check for updates' answer is brought into sight, the
      // update card takes it.
      let noteBefore = app.crashNote
      ctx.onCleanup { app.crashNote = noteBefore; app.services.updateCardAnswering = false; app.readyUpdateVersion = nil }
      app.crashNote = CrashNote(kind: .pageCrashed, runLaunchedAt: Date())
      app.readyUpdateVersion = "9.9.9"
      await ctx.sleep(0.5)
      ctx.expect(E2EViewFrames.frame("sidebar.updateReady", in: w) == nil, "the crash note keeps its place over Update ready")
      app.services.updateCardAnswering = true
      try await ctx.waitUntil("Check for updates' answer takes the crash note's place", timeout: 3) {
        E2EViewFrames.frame("sidebar.updateReady.restart", in: w) != nil
      }
      app.services.updateCardAnswering = false
      try await ctx.waitUntil("the crash note comes back after", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) == nil }
      app.crashNote = noteBefore
      app.readyUpdateVersion = nil
      try await ctx.waitUntil("the card place is empty again", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) == nil }

      // A split screen with more pages than fit: its New Side Page row is pinned in the bottom place.
      for id in o.suffix(30) { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
      try await ctx.waitUntil("the Side section runs past the list's bottom", timeout: 5) {
        order(.side).count == 30 && container.sideTop != nil && !container.side.scroll.isHidden
      }
      // The split screen's page may have scrolled the Side section to its end, where New Side Page is in its own place:
      // back to its top.
      await ctx.sleep(0.4)
      let clip = container.side.scroll.contentView
      clip.scroll(to: .zero)
      container.side.scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntil("New Side Page pinned at the bottom", timeout: 3) { pill(container.side) != nil }
      let sidePill = try ctx.unwrap(pill(container.side), "pinned side pill")
      ctx.log("pinned New Side Page pill \(sidePill)")
      ctx.expect(abs(sidePill.minY - tileFrame.minY) < 0.5, "the pinned New Side Page pill ends level with the tile",
                 "pill bottom \(sidePill.minY), tile bottom \(tileFrame.minY)")
      _ = ctx.capture(w, "bottom-side-page")
    }

    s.test("workspace title: above the first page at a page row's size, below the applets; 16 pt from the applets, then the 22 pt actions row 2 pt under it and 8 pt above the first page (pages are 4 pt apart); at the top in a private workspace, centred on the first workspace tile",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // A private workspace shows the shared set's applets: a real profile's copy has some.
      Self.isolatePrivateAppletFixtures(ctx, app)
      let tree = try await ctx.workspace(d, "Title", tree: [("a", []), ("b", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      // The list's order (new pages go on top).
      let order = ctx.order(d, tree.ws)
      try ctx.require(order.count == 2, "two pages", "\(order.count)")
      let first = order[0], second = order[1]
      try await ctx.env.ensureForeground(w)
      @MainActor func title() -> NSRect? { E2EViewFrames.frame("sidebar.workspaceTitle", in: w) }
      @MainActor func applets() -> NSRect? { E2EViewFrames.frame("applets", in: w) }
      @MainActor func actions() -> NSRect? { E2EViewFrames.frame("sidebar.workspaceActions", in: w) }
      try await ctx.waitUntil("the title, the actions row and the applets are on screen", timeout: 3) {
        title() != nil && actions() != nil && applets() != nil
      }
      // Window coordinates (y up). Rows are 40 pt with the 36 pt pill in the middle.
      let t = try ctx.unwrap(title(), "title"), ap = try ctx.unwrap(applets(), "applets"), row = try ctx.unwrap(actions(), "actions row")
      let pill1 = try ctx.unwrap(await ctx.rowFrame(d, first), "first row").insetBy(dx: 0, dy: 2)
      let pill2 = try ctx.unwrap(await ctx.rowFrame(d, second), "second row").insetBy(dx: 0, dy: 2)
      ctx.log("applets \(ap) title \(t) actions \(row) first \(pill1) second \(pill2)")
      ctx.expect(abs(t.width - pill1.width) < 1 && abs(t.height - pill1.height) < 1 && abs(t.minX - pill1.minX) < 1,
                 "the title's pill is a page's pill (36 pt high, as wide)", "title \(t.size) page \(pill1.size)")
      ctx.expect(ap.minY > t.maxY && t.minY > row.maxY && row.minY > pill1.maxY, "applets, then the title, the actions row, the first page")
      ctx.expect(abs(ap.minY - t.maxY - 16) < 1, "16 pt from the applets to the title", "\(ap.minY - t.maxY)")
      ctx.expect(abs(t.minY - row.maxY - 2) < 1 && abs(row.height - 22) < 1 && abs(row.minY - pill1.maxY - 8) < 1,
                 "the 22 pt actions row 2 pt under the title, 8 pt above the first page",
                 "\(t.minY - row.maxY) / \(row.height) / \(row.minY - pill1.maxY)")
      ctx.expect(abs(pill1.minY - pill2.maxY - 4) < 1, "pages stay 4 pt apart", "\(pill1.minY - pill2.maxY)")
      _ = ctx.capture(w, "workspace-title-applets")

      // A private workspace has no applets: the title is at the top, centred on the first workspace tile like the
      // applets, with the actions row between it and the first page.
      app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      try await ctx.waitUntil("no applets in the private workspace", timeout: 3) { applets() == nil && title() != nil }
      try await ctx.waitUntil("the title moved up", timeout: 3) { (title()?.maxY ?? 0) > t.maxY + 1 }
      let tp = try ctx.unwrap(title(), "title"), pillP = try ctx.unwrap(await ctx.rowFrame(d, first), "first row").insetBy(dx: 0, dy: 2)
      ctx.log("private: title \(tp) first \(pillP)")
      // Where the first tile is with the column at its top (its laid-out frame moves when the column is scrolled).
      let column = try ctx.unwrap((d as? E2EShellAdapter)?.e2eWorkspaceListViewport(), "workspace column")
      let tileMidY = column.maxY - Metrics.workspaceTileSize / 2
      ctx.log("workspace column \(column), first tile \(String(describing: app.library.visibleWorkspaces.first { !$0.isSpecial }.flatMap { d.e2eWorkspaceTileFrame(workspaceID: $0.id.uuidString) }))")
      ctx.expect(abs(tp.midY - tileMidY) < 1, "the title's pill is centred on the first workspace tile's place",
                 "title \(tp), tile centre \(tileMidY)")
      ctx.expect(abs(tp.minY - pillP.maxY - (2 + 22 + 8)) < 1, "still 32 pt to the first page, the actions row between", "\(tp.minY - pillP.maxY)")
      _ = ctx.capture(w, "workspace-title-private")
    }

    s.test("workspace title: opens Workspace Settings beside it; the name and icon are edited there (Return saves, Esc reverts, ⌥W focuses the name)",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Title", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      try await ctx.env.ensureForeground(w)
      let original = ws.title ?? ""
      @MainActor func popover() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("workspaceSettings.name", in: $0) != nil }
      }
      @MainActor func center(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
      @MainActor func typingInPopover() -> Bool {
        guard let p = popover(), p.isKeyWindow, let editor = p.firstResponder as? NSTextView else { return false }
        return editor.isFieldEditor
      }

      let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "title")
      await E2EInput.hover(to: center(title), in: w)
      await E2EInput.click(at: center(title), in: w)
      try await ctx.waitUntil("Workspace Settings opens", timeout: 3) { ws.liveState.editingAttribute == .settings && popover() != nil }
      let p = try ctx.unwrap(popover(), "popover")
      ctx.expect(E2EViewFrames.frame("workspaceSettings.icon", in: p) != nil, "the icon is in the popover")
      // Beside the title, arrow pointing at its pill. The popover window's frame
      // includes shadow margins, so compare its centre.
      let titleOnScreen = w.convertToScreen(title)
      ctx.expect(p.frame.midX > titleOnScreen.maxX && p.frame.minY < titleOnScreen.midY && titleOnScreen.midY < p.frame.maxY,
                 "the popover opens beside the title", "popover \(p.frame), title \(titleOnScreen)")

      // Name: click the field, type, Return saves and closes.
      let name = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.name", in: p), "name field")
      await E2EInput.click(at: NSPoint(x: name.minX + 30, y: name.midY), in: p)
      try await ctx.waitUntil("typing goes to the name field", timeout: 2) { typingInPopover() }
      await E2EInput.press("a", modifiers: .command, in: p)
      let renamed = "Title \(Int.random(in: 100...999))"
      await E2EInput.type(renamed, in: p)
      await E2EInput.press(.returnKey, in: p)
      try await ctx.waitUntil("Return renamed the workspace and closed the popover", timeout: 3) {
        ws.title == renamed && ws.liveState.editingAttribute == nil && popover() == nil
      }
      ctx.expect(ws.title != original, "renamed")

      // The ⋯ (row on or off): no ⋯ off the title; on it the ⋯ comes in, and its whole box opens the
      // settings (a click near its corner, not on the dots).
      await E2EInput.hover(to: NSPoint(x: title.midX, y: title.maxY + 200), in: w)
      try await ctx.waitUntil("no ⋯ off the title", timeout: 2) { E2EViewFrames.frame("workspaceTitle.more", in: w) == nil }
      await E2EInput.hover(to: center(title), in: w)
      try await ctx.waitUntil("the ⋯ on the hovered title", timeout: 2) { E2EViewFrames.frame("workspaceTitle.more", in: w) != nil }
      await ctx.sleep(0.25)
      let more = try ctx.unwrap(E2EViewFrames.frame("workspaceTitle.more", in: w), "the ⋯")
      ctx.expect(more.maxX <= title.maxX + 0.5, "the ⋯ at the title's end", "⋯ \(more), title \(title)")
      // The tagged frame has the title's 5 pt above and below the box: near the box's own corner.
      await E2EInput.click(at: NSPoint(x: more.minX + 3, y: more.midY - 9), in: w)
      try await ctx.waitUntil("the ⋯ opens Workspace Settings", timeout: 3) { ws.liveState.editingAttribute == .settings && popover() != nil }
      await E2EInput.click(at: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
      try await ctx.waitUntil("and a click away closes it", timeout: 3) { ws.liveState.editingAttribute == nil && popover() == nil }

      // ⌥W opens the popover with the name focused; Esc reverts and closes.
      await E2EInput.press("w", modifiers: .option, in: w)
      try await ctx.waitUntil("⌥W opens the popover on the name", timeout: 3) { ws.liveState.editingAttribute == .title && typingInPopover() }
      let p2 = try ctx.unwrap(popover(), "popover")
      await E2EInput.type("zzz", in: p2)
      await E2EInput.press(.escape, in: p2)
      try await ctx.waitUntil("Esc closed the popover", timeout: 3) { ws.liveState.editingAttribute == nil && popover() == nil }
      ctx.expectEqual(ws.title, renamed, "Esc kept the saved name")

      // Icon: the icon button shows the picker in the popover; a pick applies at once.
      await E2EInput.click(at: center(title), in: w)
      try await ctx.waitUntil("Workspace Settings opens again", timeout: 3) { popover() != nil }
      let p3 = try ctx.unwrap(popover(), "popover")
      let settingsSize = p3.frame.size
      let icon = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.icon", in: p3), "icon button")
      await E2EInput.click(at: center(icon), in: p3)
      try await ctx.waitUntil("the icon picker shows", timeout: 3) {
        ws.liveState.editingAttribute == .icon && E2EViewFrames.frame("workspaceSettings.iconPicker", in: p3) != nil
      }
      await ctx.sleep(0.4)
      // The picker takes the settings section's place, the popover as wide and taller for it (the settings alone end
      // under their extension tiles).
      ctx.expect(abs(p3.frame.width - settingsSize.width) < 1 && p3.frame.height >= settingsSize.height - 1,
                 "the picker takes the settings section's place (as wide, never shorter)", "\(settingsSize) → \(p3.frame.size)")
      let cell = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.iconCell.🚀", in: p3), "🚀 cell")
      await E2EInput.click(at: center(cell), in: p3)
      try await ctx.waitUntil("the pick applied", timeout: 3) { ws.icon == "🚀" }
      _ = ctx.capture(w, "workspace-title-settings-icon")

      // A click on the title closes the popover (it doesn't reopen).
      await E2EInput.click(at: center(title), in: w)
      await ctx.sleep(0.5)
      ctx.expect(popover() == nil && ws.liveState.editingAttribute == nil, "a click on the title closes the popover")
    }
  }
}
