import AppKit
import DewCore

/// The sidebar's bottom (2026-11-05): no footer. Sync went (auto-sync does it) and ⌘ went to the top bar, left of
/// Lazy Search; it opens the Command Line on the cheat sheet and feedback. What's last in the page column ends level with
/// the last workspace tile (Shared with me): a pinned New Page row, Main's or the split screen's, or the update card,
/// which pushes the list up. The workspace title, in the footer from 09-29, is back above the first page
/// (at a page row's size, more space to the applets and the first page than between pages, the pinned
/// extensions at its right end); a click on it opens Workspace Settings, where the name and icon are edited.
extension UISuites {
  func addSidebarBottomTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    // Clicks, and Esc only with the app in front (else what Esc runs): it runs in background mode too
    // (`E2EVirtualPointer`).
    s.test("sidebar bottom: no footer; ⌘ left of Lazy Search in the top bar opens the Command Line on the cheat sheet and feedback",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.workspace(d, "Bottom", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      // Wide enough for ⌘ (it steps aside under about 242 pt).
      let before = app.layout.leftPanelWidth
      ctx.onCleanup { app.layout.leftPanelWidth = before }
      app.layout.leftPanelWidth = Metrics.sidebarDefaultWidth
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      try await ctx.waitUntil("⌘ and Lazy Search are on screen over the wider sidebar", timeout: 3) {
        frame("sidebar").map { abs($0.width - Metrics.sidebarDefaultWidth) < 0.5 } == true
          && frame("topbar.commandLine").map { $0.maxX > Metrics.sidebarDefaultWidth - 80 } == true && frame("topbar.lazySearch") != nil
      }
      let command = try ctx.unwrap(frame("topbar.commandLine"), "⌘"), search = try ctx.unwrap(frame("topbar.lazySearch"), "Lazy Search")
      let sidebar = try ctx.unwrap(frame("sidebar"), "sidebar")
      ctx.log("⌘ \(command) Lazy Search \(search) sidebar \(sidebar)")
      ctx.expect(command.maxX <= search.minX + 0.5, "⌘, then Lazy Search from left to right")
      // Their 35 pt buttons 2 pt apart: the wider ⌘ glyph gets the same ink gap on both sides (21 pt).
      ctx.expect(abs(search.minX - command.maxX - (5 - TopBarLeftSegment.commandTrailingPull)) < 0.5,
                 "Lazy Search 3 pt closer to ⌘ than the buttons' spacing", "gap \(search.minX - command.maxX)")
      ctx.expect(abs(command.midY - search.midY) < 1, "one row")
      ctx.expect(command.minY > sidebar.maxY - 60, "in the top bar, over the sidebar")
      ctx.expect(frame("sidebarFooter.sync") == nil && frame("sidebarFooter.commandLine") == nil, "no footer buttons")

      await E2EInput.hover(to: NSPoint(x: command.midX, y: command.midY), in: w)
      await E2EInput.click(at: NSPoint(x: command.midX, y: command.midY), in: w)
      try await ctx.waitUntil("the Command Line opens", timeout: 3) { c.e2eIsCommandBarOpen && !c.e2eCommandBarResults().isEmpty }
      ctx.onCleanup { E2ECommandDriver.system?.env.modals.dismiss() }
      let first = c.e2eCommandBarResults().prefix(2).map(\.title)
      ctx.expectEqual(first, ["Shortcuts cheat sheet", "Report a problem"], "the Command Line opens on the cheat sheet and feedback")
      _ = ctx.capture(w, "topbar-command-line")
      if ctx.canUseRealInput(w) {
        await E2EInput.press(.escape, in: w)
      } else {
        try ctx.unwrap(E2ECommandDriver.system, "command system").env.modals.clickOut(keyboardShortcut: true)   // what Esc runs
      }
      try await ctx.waitUntil("the Command Line closes", timeout: 3) { !c.e2eIsCommandBarOpen }
    }

    // ⌘ steps aside first (2026-11-06): where it doesn't fit at rest, and for the clean-up's hover label.
    s.test("sidebar bottom: ⌘ shows only where it fits, and gives its room to the clean-up's hover label; the row never spills past the sidebar",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.workspace(d, "Widths", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      let before = app.layout.leftPanelWidth
      ctx.onCleanup { app.layout.leftPanelWidth = before }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row() -> String {
        ["topbar.sidebarToggle", "topbar.cleanUp", "topbar.commandLine", "topbar.lazySearch"]
          .map { id in frame(id).map { "\($0.minX)–\($0.maxX)" } ?? "nil" }.joined(separator: " ")
      }
      let away = NSPoint(x: 700, y: 400)
      // With the stoplights: the whole row at rest needs about 242 pt, with "clean up" shown about 299 pt.
      for (width, fits, labelFitsBeside) in [(LayoutState.minLeftPanelWidth, false, false), (240, false, false),
                                             (281, true, false), (Metrics.sidebarDefaultWidth, true, true)] {
        app.layout.leftPanelWidth = width
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("the sidebar is \(Int(width)) pt", timeout: 3) {
          frame("sidebar").map { abs($0.maxX - width) < 0.5 } == true && frame("topbar.lazySearch") != nil
        }
        try await ctx.waitUntil("\(Int(width)) pt: ⌘ \(fits ? "shows" : "stepped aside")", timeout: 3) {
          (frame("topbar.commandLine") != nil) == fits
        }
        await ctx.sleep(0.35)   // ⌘ slides in or out (0.2 s): the row settled
        let search = try ctx.unwrap(frame("topbar.lazySearch"), "Lazy Search")
        ctx.log("\(Int(width)) pt: \(row())")
        ctx.expect(search.maxX <= width - Metrics.appMargin + 0.5, "\(Int(width)) pt: the row ends inside the sidebar",
                   "Lazy Search ends at \(search.maxX)")
        // At 210 pt the row was already 5 pt short before ⌘ (its buttons give a little); from 240 nothing gives.
        if width >= 240 {
          ctx.expect(abs(search.width - Metrics.topBarButtonMaxWidth) < 0.5, "\(Int(width)) pt: no button squeezed", row())
        }
        guard fits else { continue }
        // Hovered, the label is whole; ⌘ steps aside for it where they don't fit side by side.
        let cleanUp = try ctx.unwrap(frame("topbar.cleanUp"), "clean-up")
        await E2EInput.hover(to: NSPoint(x: cleanUp.maxX - 12, y: cleanUp.midY), in: w)
        try await ctx.waitUntil("\(Int(width)) pt: the clean-up hovered", timeout: 3) { app.sidebar.hoveringCleanUp }
        if !labelFitsBeside {
          // Mid-slide (0.2 s): ⌘ on its way under Lazy Search, for the eye.
          _ = ctx.capture(w, "left-segment-\(Int(width))-sliding")
        }
        try await ctx.waitUntil("\(Int(width)) pt: ⌘ \(labelFitsBeside ? "stays" : "steps aside for the label")", timeout: 3) {
          (frame("topbar.commandLine") != nil) == labelFitsBeside
        }
        await ctx.sleep(0.3)
        let hovered = try ctx.unwrap(frame("topbar.cleanUp"), "hovered clean-up")
        ctx.log("  hovered: \(row())")
        ctx.expect(app.sidebar.hoveringCleanUp, "\(Int(width)) pt: still hovered once the row settled")
        ctx.expect(hovered.width > 85, "\(Int(width)) pt: \"clean up\" whole, not cut short", "clean-up \(hovered.width) pt wide")
        ctx.expect((frame("topbar.lazySearch")?.maxX ?? .infinity) <= width - Metrics.appMargin + 0.5, "\(Int(width)) pt: hovered, inside the sidebar")
        _ = ctx.capture(w, "left-segment-\(Int(width))-hover")
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("\(Int(width)) pt: ⌘ back once the pointer leaves", timeout: 3) {
          !app.sidebar.hoveringCleanUp && frame("topbar.commandLine") != nil
        }
      }
    }

    s.test("sidebar bottom: a pinned New Page row (Main's, then the split screen's) and the update card end level with Shared with me's tile",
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
      let shared = try ctx.unwrap(app.library.visibleWorkspaces.last(where: \.isSpecial), "Shared with me")
      @MainActor func tile() -> NSRect? { d.e2eWorkspaceTileFrame(workspaceID: shared.id.uuidString) }
      /// A part's pinned row's pill (36 pt, 2 pt inside its 40 pt row), window coordinates.
      @MainActor func pill(_ part: TabListContainerView.Part) -> NSRect? {
        guard let pin = part.pin else { return nil }
        let row = NSRect(x: 0, y: part.frame.minY + pin.top, width: container.bounds.width, height: pin.height)
        return container.convert(row, to: nil).insetBy(dx: 0, dy: (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2)
      }

      try await ctx.waitUntil("Main's New Page row pinned", timeout: 3) { container.pin?.section == .main && tile() != nil }
      let tileFrame = try ctx.unwrap(tile(), "Shared with me's tile"), mainPill = try ctx.unwrap(pill(container.main), "pinned pill")
      ctx.log("Shared with me \(tileFrame), pinned New Page pill \(mainPill)")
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

    s.test("workspace title: above the first page at a page row's size, below the applets; 16 pt from the applets and 12 pt to the first page (pages are 4 pt apart); at the top in a private workspace, centred on the first workspace tile",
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
      try await ctx.waitUntil("the title and the applets are on screen", timeout: 3) { title() != nil && applets() != nil }
      // Window coordinates (y up). Rows are 40 pt with the 36 pt pill in the middle.
      let t = try ctx.unwrap(title(), "title"), ap = try ctx.unwrap(applets(), "applets")
      let pill1 = try ctx.unwrap(await ctx.rowFrame(d, first), "first row").insetBy(dx: 0, dy: 2)
      let pill2 = try ctx.unwrap(await ctx.rowFrame(d, second), "second row").insetBy(dx: 0, dy: 2)
      ctx.log("applets \(ap) title \(t) first \(pill1) second \(pill2)")
      ctx.expect(abs(t.width - pill1.width) < 1 && abs(t.height - pill1.height) < 1 && abs(t.minX - pill1.minX) < 1,
                 "the title's pill is a page's pill (36 pt high, as wide)", "title \(t.size) page \(pill1.size)")
      ctx.expect(ap.minY > t.maxY && t.minY > pill1.maxY, "applets, then the title, then the first page")
      ctx.expect(abs(ap.minY - t.maxY - 16) < 1, "16 pt from the applets to the title", "\(ap.minY - t.maxY)")
      ctx.expect(abs(t.minY - pill1.maxY - 12) < 1, "12 pt from the title to the first page", "\(t.minY - pill1.maxY)")
      ctx.expect(abs(pill1.minY - pill2.maxY - 4) < 1, "pages stay 4 pt apart", "\(pill1.minY - pill2.maxY)")
      _ = ctx.capture(w, "workspace-title-applets")

      // A private workspace has no applets: the title is at the top, centred on the first workspace tile like the applets
      // ("Sidebar alignment"), 12 pt above the first page.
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
      ctx.expect(abs(tp.minY - pillP.maxY - 12) < 1, "still 12 pt to the first page", "\(tp.minY - pillP.maxY)")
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
      ctx.expect(abs(p3.frame.width - settingsSize.width) < 1 && abs(p3.frame.height - settingsSize.height) < 1,
                 "the picker takes the settings section's place (the popover keeps its size)", "\(settingsSize) → \(p3.frame.size)")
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
