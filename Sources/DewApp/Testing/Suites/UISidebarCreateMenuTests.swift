#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Carbon.HIToolbox
import DewCore

/// The sidebar's "+" in its bottom-right corner with the workspace row on (`SidebarCreateButton`): it opens the
/// create menu ("+" turns "×"), the menu's rows run in the window it was opened in,
/// the keys move through the rows that can run, and a page dropped on the "+" starts a workspace with it.
extension UISuites {
  func addSidebarCreateMenuTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    s.test("sidebar create menu: the corner + opens it and holds the sidebar; a click on ×, Esc close it; New Workspace makes one and edits its title",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      _ = try await ctx.workspace(d, "Create menu", tree: [("c1", [])])
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "in front, settled", in: w)
      ctx.expectEqual(WorkspaceRowSlots.plan(app, width: app.workspaceRow.rowFrame.width).order, WorkspaceRowSlots.regular(app).map(\.id),
                      "the row holds only the workspaces (no \"+\")")
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
      let allWorkspaces = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "All workspaces")
      ctx.expect(plus.minX > allWorkspaces.maxX && abs(plus.midY - allWorkspaces.midY) < 1, "in the bottom-right corner, level with All workspaces")
      // A quarter bigger than the row's cells.
      for (name, frame) in [("the +", plus), ("All workspaces", allWorkspaces)] {
        ctx.expect(abs(frame.width - SidebarCornerButton.cell) < 0.5 && abs(frame.height - SidebarCornerButton.cell) < 0.5,
                   "\(name) is \(Int(SidebarCornerButton.cell)) pt", "\(frame.size)")
      }
      ctx.expectEqual(app.sidebar.dropFrames.newWorkspaceButton.map { Int($0.midX.rounded()) }, Int(plus.midX.rounded()),
                      "the corner + is the \"+\" drop target")

      @MainActor func menuShown() -> Bool { windowShowing("sidebar.createMenu") != nil }
      @MainActor func open() async throws {
        // The real pointer onto the "+" first (a posted click alone doesn't move it), as a person's is.
        await E2EInput.hover(to: NSPoint(x: plus.midX, y: plus.midY), in: w)
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("the menu opens", timeout: 3) { menuShown() && app.layout.showingSidebarCreateMenu }
        try await self.windowAtRest(ctx, "the menu settled", in: try ctx.unwrap(windowShowing("sidebar.createMenu"), "the menu").0)
      }

      // The pointer still on the "×" with the menu open: still the hand (`HeldPointingHand`), at once and a moment later.
      // Dew's own cursor only (`NSCursor.current`): the Mac's (`currentSystem`) is whatever app last set it, a background
      // run's Dew beside this one included.
      //
      // Another app's window taking the keyboard (a background run's Dew opening its own menu beside this one) makes the
      // window server send Dew a key-focus event (type 21), and AppKit answers it by setting the arrow outright, whatever
      // is under the pointer. A person sees the hand again once Dew has the keyboard back; a background run's window takes
      // it without Dew ever losing the front, so only the next pointer move would put the hand back. A try that one
      // lands in (from the click to the last check: `KeyFocusWatch`) proves nothing: the menu is closed and opened
      // again, so every try goes through the menu's own window taking the keyboard and the hand coming back after it,
      // until a try goes by with none (that run's menu tests take a few seconds). None quiet in 10 s is ENV, or a
      // failure once a check has already failed (ENV would hide it).
      let watch = E2EBackground.enabled ? nil : KeyFocusWatch()
      defer { watch?.stop() }
      let hand = NSCursor.pointingHand.image.tiffRepresentation
      @MainActor func handShown() -> Bool {
        NSCursor.current === NSCursor.pointingHand || NSCursor.current.image.tiffRepresentation == hand
      }
      @MainActor func shown() -> String { handShown() ? "the hand" : NSCursor.current === NSCursor.arrow ? "the arrow" : "\(NSCursor.current)" }
      let tries = Date()
      while true {
        let clicked = ProcessInfo.processInfo.systemUptime
        try await open()
        guard let watch else { break }
        let atOnce = (handShown(), shown())
        _ = await ctx.poll(timeout: 0.6) { !handShown() }
        let later = (handShown(), shown())
        ctx.log("the hand's try: \(watch.timeline(since: clicked))")
        guard watch.outsideResets(since: clicked) > 0 else {
          ctx.expect(atOnce.0, "the hand stays over the × once the menu is open", "current \(atOnce.1)")
          ctx.expect(later.0, "and a moment later", "current \(later.1)")
          break
        }
        guard Date().timeIntervalSince(tries) < 10 else {
          guard ctx.assertions.allSatisfy(\.passed) else {
            throw E2EFailure(description: "the hand over the ×: another app's window took the keyboard in every try for 10 s, "
                             + "after an earlier failure")
          }
          throw E2EEnvBlocked(description: "another app's window took the keyboard in every try for 10 s: the hand over the × can't be checked")
        }
        ctx.log("another app's window took the keyboard during the try (a key-focus event, no Dew window changing key within "
                + "\(Int(KeyFocusWatch.ownWindow * 1000)) ms): the menu closed and opened again")
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("a click on × closes it (to try again)", timeout: 3) { !menuShown() && !app.layout.showingSidebarCreateMenu }
        await ctx.sleep(0.3)  // past the + button's "just closed" guard (0.3 s)
      }
      watch?.stop()
      ctx.expect(app.layout.showingLeftPanelPopover, "it holds a floating sidebar open")
      if watch != nil {
        // Off the "×" onto the bare bar between the corners, the menu still open: the arrow again.
        await E2EInput.hover(to: NSPoint(x: (allWorkspaces.maxX + plus.minX) / 2, y: plus.midY), in: w)
        _ = await ctx.poll(timeout: 0.3) { !handShown() }
        ctx.expect(!handShown(), "the arrow once the pointer leaves it", "current \(shown())")
        await E2EInput.hover(to: NSPoint(x: plus.midX, y: plus.midY), in: w)
      }
      for item in SidebarCreateMenu.Item.allCases {
        ctx.expect(windowShowing("sidebar.createMenu.\(item)") != nil, "the menu lists \(item)")
      }
      if let (mw, _) = windowShowing("sidebar.createMenu") { _ = ctx.capture(mw, "sidebar-create-menu") }
      _ = ctx.capture(w, "sidebar-create-menu-window")

      // The "×" closes it, and that click doesn't open it again.
      await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
      try await ctx.waitUntil("a click on × closes it", timeout: 3) { !menuShown() && !app.layout.showingSidebarCreateMenu }
      _ = await ctx.poll(timeout: 0.5) { menuShown() }
      ctx.expect(!menuShown(), "and it stays closed")
      ctx.expect(!app.layout.showingLeftPanelPopover, "nothing holds the sidebar any more")

      try await open()
      let (mw, _) = try ctx.unwrap(windowShowing("sidebar.createMenu"), "the menu's window")
      await E2EInput.press(.escape, in: mw)
      try await ctx.waitUntil("Esc closes it", timeout: 3) { !menuShown() && !app.layout.showingSidebarCreateMenu }
      await ctx.sleep(0.4)  // past the + button's "just closed" guard (0.3 s)

      // New Workspace: a new one, current, its title being edited (as the row's "+" did).
      try await open()
      let before = Set(app.library.workspaces.map(\.id))
      let (rw, row) = try ctx.unwrap(windowShowing("sidebar.createMenu.workspace"), "New Workspace")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: rw)
      try await ctx.waitUntil("a new workspace, current", timeout: 4) {
        app.currentWorkspace.map { !before.contains($0.id) } ?? false
      }
      let created = try ctx.unwrap(app.currentWorkspace, "the new workspace")
      ctx.onCleanup { app.actions.deleteWorkspace(created) }
      try await ctx.waitUntil("its title is being edited", timeout: 3) { created.liveState.editingAttribute == .title }
      ctx.expect(!menuShown() && !app.layout.showingSidebarCreateMenu, "the menu is gone")
      created.liveState.editingAttribute = nil
    }

    // A new workspace's settings, then its icon button: the popover grows for the icon picker at once.
    // It kept the settings' height most times, its content centered in it, the name cut at the top and the grid after
    // Favorites at the bottom, until a hover redrew the title: it only took its content's size when the title drew, which
    // could come first (`DewPopoverHostingController`). Rounds at different delays once the settings stop moving. Then its glass
    // and rim stayed short, the content running past the bubble's outline.
    s.test("sidebar create menu: a new workspace's icon picker opens at its full size", requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let home = try await ctx.workspace(d, "Icon picker size", tree: [("i1", [])])
      await d.e2eSelectTab(id: home["i1"])
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "in front, settled", in: w)
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")

      for (round, delay) in [0.0, 0.05, 0.15, 0.4, 1.0].enumerated() {
        let before = Set(app.library.workspaces.map(\.id))
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("the menu opens", timeout: 3) { windowShowing("sidebar.createMenu.workspace") != nil }
        try await self.windowAtRest(ctx, "the menu settled", in: try ctx.unwrap(windowShowing("sidebar.createMenu.workspace"), "the menu").0)
        let (rw, row) = try ctx.unwrap(windowShowing("sidebar.createMenu.workspace"), "New Workspace")
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: rw)
        try await ctx.waitUntil("a new workspace, its settings open", timeout: 4) {
          (app.currentWorkspace.map { !before.contains($0.id) } ?? false) && windowShowing("workspaceSettings.icon") != nil
        }
        let created = try ctx.unwrap(app.currentWorkspace, "the new workspace")
        ctx.onCleanup { if app.library.workspaces.contains(created) { app.actions.deleteWorkspace(created, undoable: false) } }
        // Just after a launch the settings can change size a moment after they open, their extensions section filling in
        // as the installed extensions load (it once opened 24 pt taller and shrank, 258 → 234 pt), and the popover follows
        // its content, so a click where the icon button first was can miss it. Each round's delay starts once they stop
        // moving (polled every 0.25 s).
        var last: [CGRect]?
        try await ctx.waitUntil("the settings stop moving", timeout: 3, poll: 0.25) {
          let now = windowShowing("workspaceSettings.icon").map { [$0.0.frame, $0.1] }
          defer { last = now }
          return now != nil && now == last
        }
        await ctx.sleep(delay)  // the round's own wait before the click
        let (pw, icon) = try ctx.unwrap(windowShowing("workspaceSettings.icon"), "the icon button")
        let settingsHeight = pw.frame.height
        await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: pw)
        try await ctx.waitUntil("the icon picker shows", timeout: 3) {
          created.liveState.editingAttribute == .icon && E2EViewFrames.frame("workspaceSettings.iconPicker", in: pw) != nil
        }
        try await ctx.waitUntilSteady("the popover at the picker's size") { pw.frame }
        try await self.windowAtRest(ctx, "the icon picker settled", in: pw)
        let bounds = try ctx.unwrap(pw.contentView?.bounds, "the popover's content")
        let name = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.name", in: pw), "the name field")
        let picker = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.iconPicker", in: pw), "the picker")
        ctx.log("round \(round) (\(delay) s): settings \(settingsHeight) → popover \(pw.frame.size), name \(name), picker \(picker)")
        ctx.expect(name.maxY <= bounds.maxY - 10 && picker.minY >= bounds.minY + 10,
                   "round \(round): the name and the whole picker are inside the popover", "name \(name) picker \(picker) in \(bounds)")
        // The bubble's glass and rim, drawn from the window view's top, fill the window (they once took the change twice
        // and the outline ended above the picker's last rows).
        let frameView = try ctx.unwrap(pw.contentView, "the popover's view")
        let layers = frameView.subviews.map { "\(type(of: $0)) \($0.frame)" }
        ctx.expect(frameView.frame.size == pw.frame.size && frameView.subviews.filter { $0.frame != frameView.bounds }.count <= 1,
                   "round \(round): the bubble's glass and rim are the popover's size", "\(pw.frame.size): \(layers)")
        _ = ctx.capture(pw, "new-workspace-icon-picker-\(round)")
        created.liveState.editingAttribute = nil
        app.actions.deleteWorkspace(created, undoable: false)
        try await ctx.waitUntil("back on the first workspace", timeout: 4) {
          d.e2eCurrentWorkspaceID() == home.ws && windowShowing("workspaceSettings.icon") == nil
        }
        await ctx.sleep(0.3)  // past the + button's "just closed" guard (0.3 s)
      }
    }

    s.test("sidebar create menu: ↓ ↑ move through the rows, Return, Space and the keypad's Enter run New Folder; New Folder is off in Agent hub",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let t = try await ctx.workspace(d, "Create keys", tree: [("k1", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "the workspace")
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "in front, settled", in: w)
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
      await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
      try await ctx.waitUntil("the menu opens", timeout: 3) { windowShowing("sidebar.createMenu") != nil }
      let (mw, _) = try ctx.unwrap(windowShowing("sidebar.createMenu"), "the menu's window")
      try await self.windowAtRest(ctx, "the menu settled", in: mw)
      ctx.expect(mw.isKeyWindow, "the menu has the keyboard")
      // New Workspace, Incognito, Folder: ↓ three times; ↑ then ↓
      // come back to it.
      for _ in 0..<3 { await E2EInput.press(.downArrow, in: mw) }
      await E2EInput.press(.upArrow, in: mw)
      await E2EInput.press(.downArrow, in: mw)
      let folders = workspace.folders.count
      await E2EInput.press(.returnKey, in: mw)
      try await ctx.waitUntil("Return made a folder", timeout: 4) { workspace.folders.count == folders + 1 }
      try await ctx.waitUntil("its name is being edited", timeout: 3) { app.sidebar.renamingFolderItemID != nil }
      ctx.expect(windowShowing("sidebar.createMenu") == nil && !app.layout.showingSidebarCreateMenu, "the menu is gone")
      app.sidebar.renamingFolderItemID = nil
      try await ctx.waitUntil("the menu's popover is gone", timeout: 3) { windowShowing("sidebar.createMenu") == nil }
      await ctx.sleep(0.4)  // past the + button's "just closed" guard (0.3 s)

      // Space and the keypad's Enter run the lit row too.
      let keypadEnter = E2EInput.Key(keyCode: UInt16(kVK_ANSI_KeypadEnter), characters: "\u{3}",
                                     charactersIgnoringModifiers: "\u{3}", impliedModifiers: [.numericPad])
      for (name, key) in [("Space", E2EInput.Key.space), ("the keypad's Enter", keypadEnter)] {
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("the menu opens for \(name)", timeout: 3) { windowShowing("sidebar.createMenu") != nil }
        let (keysWindow, _) = try ctx.unwrap(windowShowing("sidebar.createMenu"), "the menu's window")
        try await self.windowAtRest(ctx, "the menu settled for \(name)", in: keysWindow)
        for _ in 0..<3 { await E2EInput.press(.downArrow, in: keysWindow) }
        let count = workspace.folders.count
        await E2EInput.press(key, in: keysWindow)
        try await ctx.waitUntil("\(name) made a folder", timeout: 4) { workspace.folders.count == count + 1 }
        try await ctx.waitUntil("its name is being edited", timeout: 3) { app.sidebar.renamingFolderItemID != nil }
        app.sidebar.renamingFolderItemID = nil
        try await ctx.waitUntil("the menu is gone after \(name)", timeout: 3) { windowShowing("sidebar.createMenu") == nil }
        await ctx.sleep(0.4)  // past the + button's "just closed" guard (0.3 s)
      }

      // Agent hub: its folders are its threads', so New Folder is off.
      let agents = app.actions.ensureAgents()
      app.actions.goToWorkspace(agents)
      try await ctx.waitUntil("on \(agents.displayTitle)", timeout: 3) { app.currentWorkspace === agents }
      ctx.expect(!SidebarCreateMenu.Item.folder.isEnabled(in: app), "New Folder is off in Agent hub")
      app.actions.goToWorkspace(workspace)
      try await ctx.waitUntil("back on the workspace", timeout: 3) { app.currentWorkspace === workspace }
      ctx.expect(SidebarCreateMenu.Item.folder.isEnabled(in: app), "and on again in a workspace of the person's")
    }

    // A regression check: the pointer on New Folder once lit New Incognito Workspace (hover 43 pt above the pointer,
    // while the menu was an AppKit popover whose key view was the browser window's first responder too). The condition
    // itself is recreated in `ui/popover hover: a view in another window*`. Three openings, as the offset didn't show
    // on every one.
    s.test("sidebar create menu: the pointer lights the row under it, and nothing between rows",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      _ = try await ctx.workspace(d, "Create hover", tree: [("h1", [])])
      try await self.windowAtRest(ctx, "the workspace settled", in: w)
      for opening in 1...3 {
        let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("the menu opens (\(opening))", timeout: 3) { windowShowing("sidebar.createMenu") != nil }
        let (mw, _) = try ctx.unwrap(windowShowing("sidebar.createMenu"), "the menu's window")
        try await self.windowAtRest(ctx, "the menu settled (\(opening))", in: mw)
        let lit = { E2EViewFrames.frame("sidebar.createMenu.lit", in: mw) }
        for item in SidebarCreateMenu.Item.allCases where item.isEnabled(in: app) {
          let row = try ctx.unwrap(E2EViewFrames.frame("sidebar.createMenu.\(item)", in: mw), "the \(item) row")
          // Its center, then near its top and bottom edges.
          for y in [row.midY, row.maxY - 4, row.minY + 4] {
            await E2EInput.hover(to: NSPoint(x: row.midX, y: y), in: mw)
            try await ctx.waitUntil("opening \(opening): the pointer \(Int(row.maxY - y)) pt into \(item) lights it, lit: \(lit().map { "\($0)" } ?? "none")",
                                    timeout: 2) {
              lit().map { abs($0.midY - row.midY) < 1 } == true
            }
          }
        }
        // The hairline above New Folder: between rows, nothing is lit.
        let folder = try ctx.unwrap(E2EViewFrames.frame("sidebar.createMenu.folder", in: mw), "the folder row")
        await E2EInput.hover(to: NSPoint(x: folder.midX, y: folder.maxY + 8), in: mw)
        try await ctx.waitUntil("opening \(opening): nothing is lit on the hairline", timeout: 2) { lit() == nil }
        let close = try await ctx.visibleControl("sidebar.create", in: w, "the ×")
        await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: w)
        try await ctx.waitUntil("the menu closes (\(opening))", timeout: 3) { windowShowing("sidebar.createMenu") == nil }
        await ctx.sleep(0.4)  // past the + button's "just closed" guard (0.3 s)
      }
    }

    // With a floating sidebar revealed by the left edge, the menu holds it while the pointer goes into the
    // menu and out over the page; closing the menu lets it go.
    s.test("sidebar create menu: a floating sidebar stays out while the menu is open, and hides once it's closed",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      if layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      try workspaceRowOn(ctx, app)
      _ = try await ctx.workspace(d, "Create floating", tree: [("f1", [])])
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !layout.showLeftPanel }
      try await self.windowAtRest(ctx, "the sidebar hidden, settled", in: w)
      let content = try ctx.unwrap(w.contentView, "content view")
      let height = content.bounds.height
      for _ in 0..<3 where !layout.showLeftPanel {
        await E2EInput.hover(to: NSPoint(x: 0.5, y: height / 2), in: w)
        _ = await ctx.poll(timeout: 0.12) { layout.showLeftPanel }
      }
      try await ctx.waitUntil("the left edge reveals the sidebar", timeout: 2) { layout.showLeftPanel }
      try await self.windowAtRest(ctx, "the floating sidebar out", in: w)
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the floating sidebar's corner +")
      await E2EInput.hover(to: NSPoint(x: plus.midX, y: plus.midY), in: w)
      await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
      try await ctx.waitUntil("the menu opens", timeout: 3) { windowShowing("sidebar.createMenu") != nil && layout.showingLeftPanelPopover }
      // Into the menu, then out over the page, far from the sidebar.
      let (mw, menuFrame) = try ctx.unwrap(windowShowing("sidebar.createMenu"), "the menu")
      await E2EInput.hover(to: NSPoint(x: menuFrame.midX, y: menuFrame.midY), in: mw)
      await ctx.sleep(0.3)  // the pointer rests in the menu before it goes out over the page
      let away = NSPoint(x: content.bounds.maxX - 60, y: height / 2)
      await E2EInput.hover(to: away, in: w)
      _ = await ctx.poll(timeout: 0.8) { !layout.showLeftPanel }
      ctx.expect(layout.showLeftPanel, "the sidebar stays out while the menu is open")
      _ = ctx.capture(w, "sidebar-create-menu-floating")
      await E2EInput.press(.escape, in: mw)
      try await ctx.waitUntil("Esc closes the menu and lets go of the sidebar", timeout: 3) {
        windowShowing("sidebar.createMenu") == nil && !layout.showingLeftPanelPopover
      }
      await E2EInput.hover(to: NSPoint(x: away.x - 4, y: away.y + 4), in: w)
      try await ctx.waitUntil("with the pointer away, the sidebar hides", timeout: 3) { !layout.showLeftPanel }
    }

    // A menu row runs in the window the menu was opened in, only while that window is still the active one.
    s.test("sidebar create menu: a pick runs only in its own window while it's the active one; another window brought forward closes the menu",
           timeout: 60, requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      try workspaceRowOn(ctx, first)
      let t = try await ctx.workspace(d, "Create windows", tree: [("w1", [])])
      let mine = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == t.ws }, "the first window's workspace")
      // A workspace of its own for the second window, as File › New Window makes one when every one is shown.
      let other = first.actions.createUntitledWorkspace(goTo: false, editTitle: false)
      ctx.onCleanup { first.actions.deleteWorkspace(other, undoable: false, userInitiated: false) }
      let second = windows.openWindow(showing: other, frame: nil)
      second.newPage(inSide: false)
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.waitUntil("the second window is active", timeout: 4) { windows.active === second }
      // A new window lays out in its first frame (its frame is set before its content), so its corner + is waited for.
      try await ctx.waitUntil("the second window, on a new empty workspace, has its corner + too", timeout: 2) {
        E2EViewFrames.frame("sidebar.create", in: w2) != nil || !second.workspaceRow.isOn
      }
      // Deterministic, no timing: the run itself (what a pick runs once its popover has gone) for the first window while
      // the second is the active one does nothing, in either window. (The pick's waiting for its popover is
      // `DeferredPicks`, unit-tested.)
      let (mine0, other0) = (mine.folders.count, other.folders.count)
      SidebarCreateButton.run(.folder, in: first)
      _ = await ctx.poll(timeout: 0.3) { other.folders.count != other0 || mine.folders.count != mine0 }
      ctx.expectEqual(other.folders.count, other0, "no folder in the active (second) window")
      ctx.expectEqual(mine.folders.count, mine0, "nor in the first, not the active one")

      // The first window active again: the same run makes its folder there.
      windows.activate(first)
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the first window is active again", timeout: 3) { windows.active === first && w.isKeyWindow }
      SidebarCreateButton.run(.folder, in: first)
      try await ctx.waitUntil("a folder in the first window's workspace", timeout: 3) { mine.folders.count == mine0 + 1 }
      ctx.expectEqual(other.folders.count, other0, "and none in the second")
      first.sidebar.renamingFolderItemID = nil

      // The menu opened in the first window and the second brought forward: AppKit closes it, and no sidebar stays held.
      try await self.windowAtRest(ctx, "the first window settled", in: w)
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the first window's corner +")
      await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
      try await ctx.waitUntil("the menu opens", timeout: 3) { windowShowing("sidebar.createMenu") != nil }
      windows.activate(second)
      w2.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the menu goes with its window in the back", timeout: 3) {
        windowShowing("sidebar.createMenu") == nil
      }
      try await ctx.waitUntil("no sidebar is held", timeout: 2) {
        !first.layout.showingLeftPanelPopover && !second.layout.showingLeftPanelPopover
      }
      windows.activate(first)
      w.makeKeyAndOrderFront(nil)
    }

    s.test("sidebar create menu: a page dropped on the corner + starts a workspace with it; the row opening and closing keeps the target",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let t = try await ctx.workspace(d, "Create drop", tree: [("A", []), ("B", [])])
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "in front, settled", in: w)
      let target = try ctx.unwrap(app.sidebar.dropFrames.newWorkspaceButton, "the \"+\" drop target")
      ctx.expect(app.sidebar.dropFrames.newWorkspaceButtonPinned, "pinned: it never scrolls away")
      row.iconClicked()
      try await ctx.waitUntil("the row opens", timeout: 4) { row.isInteractive }
      try await self.windowAtRest(ctx, "the row open, settled", in: w)
      ctx.expectEqual(app.sidebar.dropFrames.newWorkspaceButton, target, "the open row leaves it alone")
      row.iconClicked()
      try await ctx.waitUntil("the row closes", timeout: 4) { !row.isVisible }
      try await self.windowAtRest(ctx, "the row closed, settled", in: w)
      ctx.expectEqual(app.sidebar.dropFrames.newWorkspaceButton, target, "the closed row leaves it alone")

      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
      let before = Set(d.e2eWorkspaces().map(\.id))
      let r = try await ctx.drag(d, w, t["A"], toPoint: NSPoint(x: plus.midX, y: plus.midY), expectTarget: "newWorkspaceButton")
      try await ctx.waitUntil("a new workspace", timeout: 3) { d.e2eWorkspaces().count > before.count }
      let created = d.e2eWorkspaces().first { !before.contains($0.id) }
      ctx.expectEqual(created?.tabs.map(\.id), [t["A"]], "it holds the dropped page")
      ctx.expectEqual(ctx.order(d, t.ws), [t["B"]], "the old workspace keeps B")
      ctx.expect(windowShowing("sidebar.createMenu") == nil, "a drop doesn't open the menu")
      await ctx.afterDrop(d, r, "corner + drop", persisted: true)
    }

    // Esc and a click outside its settings both cancel a new workspace from the "+"
    // (`WorkspaceSettingsPopover.closedByClickOutside`), back to the previous workspace, also a click on its ⋯ or the
    // column's title, which opens nothing more; a typed name, a page, a changed setting or settings opened later keep it.
    // The click that cancels does nothing else: not on the previous workspace's page, not on another
    // workspace's tile; one that only closes the settings goes through. (A longer name made its screenshots' paths too
    // long.)
    s.test("sidebar create menu: a new workspace is canceled by Esc or a click outside, not once it's in use",
           timeout: 120, requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarSwitchShown()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let home = try await ctx.workspace(d, "Create cancel", tree: [("h1", [])])
      let homeWorkspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == home.ws }, "the first workspace")
      await d.e2eSelectTab(id: home["h1"])
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "in front, settled", in: w)
      // The first workspace's page counts the presses, releases and clicks it gets.
      let homePage = try ctx.unwrap(d.e2eBrowser(tabID: home["h1"]), "the first workspace's page")
      _ = try await ctx.js(homePage, """
        (window.__presses = 0, ['mousedown', 'mouseup', 'click'].forEach(t => addEventListener(t, () => window.__presses++, true)), true)
        """)
      @MainActor func pagePresses() async throws -> Int { try await ctx.js(homePage, "window.__presses").int ?? -1 }
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
      let content = try ctx.unwrap(w.contentView, "window content")
      // On the page, far from the sidebar and the popover.
      let away = NSPoint(x: content.bounds.maxX - 30, y: 80)
      let before = Set(app.library.workspaces.map(\.id))
      /// The workspaces the steps keep on purpose.
      var kept: Set<UUID> = []

      @MainActor func newWorkspace() async throws -> Workspace {
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("the menu opens", timeout: 3) { windowShowing("sidebar.createMenu.workspace") != nil }
        try await self.windowAtRest(ctx, "the menu settled", in: try ctx.unwrap(windowShowing("sidebar.createMenu.workspace"), "the menu").0)
        let (rw, row) = try ctx.unwrap(windowShowing("sidebar.createMenu.workspace"), "New Workspace")
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: rw)
        try await ctx.waitUntil("a new workspace, current, its settings open", timeout: 4) {
          (app.currentWorkspace.map { !before.contains($0.id) } ?? false) && windowShowing("workspaceSettings.name") != nil
        }
        let created = try ctx.unwrap(app.currentWorkspace, "the new workspace")
        ctx.onCleanup { if app.library.workspaces.contains(created) { app.actions.deleteWorkspace(created, undoable: false) } }
        ctx.expect(created.liveState.editingAttribute == .title, "its title is being edited")
        try await self.windowAtRest(ctx, "its settings settled", in: try ctx.unwrap(windowShowing("workspaceSettings.name"), "its settings").0)
        return created
      }

      /// The name field has the keyboard (its field editor in the settings' key window), as a click in it gives it.
      @MainActor func focusedName() async throws -> NSWindow {
        let (pw, name) = try ctx.unwrap(windowShowing("workspaceSettings.name"), "the settings' name field")
        await E2EInput.click(at: NSPoint(x: name.minX + 30, y: name.midY), in: pw)
        try await ctx.waitUntil("typing goes to the name field", timeout: 2) {
          pw.isKeyWindow && (pw.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        return pw
      }

      @MainActor func expectCancelled(_ created: Workspace, _ how: String) async throws {
        try await ctx.waitUntil("\(how) deletes the new workspace and the previous one comes back", timeout: 4) {
          !app.library.workspaces.contains(created) && d.e2eCurrentWorkspaceID() == home.ws
        }
        ctx.expectEqual(app.currentWorkspace?.activeTab?.id.uuidString, home["h1"], "with its page")
        ctx.expectEqual(Set(app.library.workspaces.map(\.id)), before.union(kept), "no workspace left over")
        // Gone once its close has faded out (75 ms, `DewPopover.close`): waited for, not checked inside the fade.
        ctx.expect(await ctx.poll(timeout: 2) { windowShowing("workspaceSettings.name") == nil }, "the settings are gone")
        await ctx.sleep(0.3)  // past the + button's "just closed" guard (0.3 s)
      }

      // Esc, as before.
      let byEsc = try await newWorkspace()
      await E2EInput.press(.escape, in: try await focusedName())
      try await expectCancelled(byEsc, "Esc")

      // A click outside its settings does the same.
      let byClick = try await newWorkspace()
      _ = ctx.capture(w, "new-workspace-settings-open")
      await E2EInput.click(at: away, in: w)
      _ = await ctx.poll(timeout: 2) { windowShowing("workspaceSettings.name") == nil }
      try await self.windowAtRest(ctx, "clicked out, settled", in: w)
      _ = ctx.capture(w, "new-workspace-click-out")
      try await expectCancelled(byClick, "a click outside")
      ctx.expectEqual(try await pagePresses(), 0, "the click that canceled it never reaches the page that comes back")

      // A name typed and not yet saved: the click keeps the workspace, named.
      let named = try await newWorkspace()
      let namePopover = try await focusedName()
      await E2EInput.type("Kept by name", in: namePopover)
      try await ctx.waitUntil("the name typed", timeout: 2) { (namePopover.firstResponder as? NSTextView)?.string == "Kept by name" }
      await E2EInput.click(at: away, in: w)
      try await ctx.waitUntil("the settings close, the workspace stays with the typed name", timeout: 4) {
        windowShowing("workspaceSettings.name") == nil && named.title == "Kept by name"
      }
      ctx.expect(app.library.workspaces.contains(named), "a named workspace isn't canceled")
      kept.insert(named.id)
      // Named, it's made: Lazy Search opens in it, as after Return.
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      try await ctx.waitUntil("Lazy Search opens in the named workspace", timeout: 3) { commands.currentLazySearchModel != nil }
      // It's the New Page's own search: empty, with no page before it to go back to, Esc can leave it up. It goes with its
      // page when the workspace changes.
      await E2EInput.press(.escape, in: NSApp.keyWindow ?? w)
      _ = await ctx.poll(timeout: 1) { commands.env.modals.modal == nil }
      ctx.expect(commands.env.modals.modal == nil || commands.env.isEmbeddedNewPageSearch(commands.env.modals.modal),
                 "Esc closes it, or it's the New Page's own search", commands.env.modals.modal?.screenName ?? "none")
      app.actions.goToWorkspace(homeWorkspace)
      try await ctx.waitUntil("back on the first workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }
      try await ctx.waitUntil("its search goes with its page", timeout: 3) { commands.env.modals.modal == nil }

      // A page put in it while the settings are open: the click keeps it, unnamed.
      let used = try await newWorkspace()
      let page = try ctx.unwrap(app.actions.createTab(in: used, url: try ctx.fixture("/nav/a.html")), "a page in it")
      try await self.windowAtRest(ctx, "the page put in it", in: w)
      await E2EInput.click(at: away, in: w)
      try await ctx.waitUntil("the settings close", timeout: 4) { windowShowing("workspaceSettings.name") == nil }
      _ = await ctx.poll(timeout: 0.3) { !app.library.workspaces.contains(used) || !used.tabs.contains(page) }
      ctx.expect(app.library.workspaces.contains(used) && used.tabs.contains(page), "a workspace in use isn't canceled")
      kept.insert(used.id)
      app.actions.goToWorkspace(homeWorkspace)
      try await ctx.waitUntil("back on the first workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }

      /// The click that canceled it opened no settings, the previous workspace's included (its release lands on the
      /// title or ⋯ now showing that workspace).
      @MainActor func expectNoSettings(_ how: String) async {
        _ = await ctx.poll(timeout: 0.5) {
          windowShowing("workspaceSettings.name") != nil || homeWorkspace.liveState.editingAttribute != nil
        }
        ctx.expect(windowShowing("workspaceSettings.name") == nil && homeWorkspace.liveState.editingAttribute == nil,
                   "\(how) opens no settings")
      }

      // Its own ⋯, the settings' toggle: a click outside the popover too, so it cancels, and opens nothing after.
      let byMore = try await newWorkspace()
      let more = try await ctx.visibleControl("workspaceRow.settings", in: w, "the title's ⋯")
      await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
      try await expectCancelled(byMore, "a click on its ⋯")
      await expectNoSettings("the click on the ⋯")

      // A setting changed in the popover (its icon): the click keeps it.
      let iconed = try await newWorkspace()
      iconed.icon = "star.fill"
      try await self.windowAtRest(ctx, "the icon set", in: w)
      await E2EInput.click(at: away, in: w)
      try await ctx.waitUntil("the settings close", timeout: 4) { windowShowing("workspaceSettings.name") == nil }
      _ = await ctx.poll(timeout: 0.3) { !app.library.workspaces.contains(iconed) }
      ctx.expect(app.library.workspaces.contains(iconed), "a workspace given an icon isn't canceled")
      kept.insert(iconed.id)
      app.actions.goToWorkspace(homeWorkspace)
      try await ctx.waitUntil("back on the first workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }

      // An unnamed, empty workspace from before: its settings opened later (⋯, More Settings) and clicked out of keep it.
      let older = app.actions.createWorkspace(title: "", icon: "")
      ctx.onCleanup { if app.library.workspaces.contains(older) { app.actions.deleteWorkspace(older, undoable: false) } }
      older.liveState.editingAttribute = .settings
      try await ctx.waitUntil("its settings open", timeout: 4) { windowShowing("workspaceSettings.name") != nil }
      try await self.windowAtRest(ctx, "its settings settled", in: try ctx.unwrap(windowShowing("workspaceSettings.name"), "its settings").0)
      await E2EInput.click(at: away, in: w)
      try await ctx.waitUntil("the settings close", timeout: 4) { windowShowing("workspaceSettings.name") == nil }
      _ = await ctx.poll(timeout: 0.3) { !app.library.workspaces.contains(older) }
      ctx.expect(app.library.workspaces.contains(older), "settings opened later never cancel a workspace")
      kept.insert(older.id)
      app.actions.goToWorkspace(homeWorkspace)
      try await ctx.waitUntil("back on the first workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }

      // The column's title (workspace row off), clicked while a new workspace's settings are open (⌘N's): canceled, and
      // the click opens nothing after.
      app.preferences.enableWorkspaceRow = false
      app.workspaceRowSettingChanged()
      try await self.windowAtRest(ctx, "the workspace row off, settled", in: w)
      let fresh = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
      ctx.onCleanup { if app.library.workspaces.contains(fresh) { app.actions.deleteWorkspace(fresh, undoable: false) } }
      try await ctx.waitUntil("its settings open beside the column's title", timeout: 4) {
        windowShowing("workspaceSettings.name") != nil
      }
      try await self.windowAtRest(ctx, "its settings settled", in: try ctx.unwrap(windowShowing("workspaceSettings.name"), "its settings").0)
      let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "the column's title")
      await E2EInput.click(at: NSPoint(x: title.minX + 40, y: title.midY), in: w)
      try await expectCancelled(fresh, "a click on the column's title")
      await expectNoSettings("the click on the title")

      // Another workspace's tile: the click cancels the new workspace and doesn't switch to that one.
      let freshAgain = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
      ctx.onCleanup { if app.library.workspaces.contains(freshAgain) { app.actions.deleteWorkspace(freshAgain, undoable: false) } }
      try await ctx.waitUntil("its settings open", timeout: 4) { windowShowing("workspaceSettings.name") != nil }
      try await self.windowAtRest(ctx, "its settings settled", in: try ctx.unwrap(windowShowing("workspaceSettings.name"), "its settings").0)
      let tile = try ctx.unwrap(d.e2eWorkspaceTileFrame(workspaceID: named.id.uuidString), "the named workspace's tile")
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      try await expectCancelled(freshAgain, "a click on another workspace's tile")
      _ = await ctx.poll(timeout: 0.3) { d.e2eCurrentWorkspaceID() != home.ws }
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), home.ws, "the click doesn't go on to switch to the tile's workspace")

      // Settings of a workspace in use (opened later) closed by a click on another workspace's tile: the click goes
      // through and switches to it.
      homeWorkspace.liveState.editingAttribute = .settings
      try await ctx.waitUntil("the first workspace's settings open", timeout: 4) { windowShowing("workspaceSettings.name") != nil }
      try await self.windowAtRest(ctx, "its settings settled", in: try ctx.unwrap(windowShowing("workspaceSettings.name"), "its settings").0)
      let tileAgain = try ctx.unwrap(d.e2eWorkspaceTileFrame(workspaceID: named.id.uuidString), "the named workspace's tile")
      await E2EInput.click(at: NSPoint(x: tileAgain.midX, y: tileAgain.midY), in: w)
      try await ctx.waitUntil("a click that only closes the settings goes on to switch workspace", timeout: 4) {
        windowShowing("workspaceSettings.name") == nil && d.e2eCurrentWorkspaceID() == named.id.uuidString
      }
      ctx.expect(app.library.workspaces.contains(homeWorkspace), "and the first workspace stays")
    }
  }
}

/// The window server's key-focus events (type 21: Dew lost or got the keyboard, which AppKit answers by setting the
/// arrow) and Dew's own windows taking or giving up the keyboard, by time, from `init` to `stop`.
@MainActor private final class KeyFocusWatch {
  private var keyFocus: [TimeInterval] = []
  private var dewKeyChanges: [TimeInterval] = []
  private var monitor: Any?
  private var observers: [NSObjectProtocol] = []

  init() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: .any) { [weak self] event in
      // When the window server sent it (the uptime clock): the main thread may get to it late on a busy Mac.
      if event.type.rawValue == 21 { MainActor.assumeIsolated { self?.keyFocus.append(event.timestamp) } }
      return event
    }
    observers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map {
      NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.dewKeyChanges.append(ProcessInfo.processInfo.systemUptime) }
      }
    }
  }

  func stop() {
    monitor.map(NSEvent.removeMonitor)
    monitor = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
  }

  /// When each came, in ms after `origin`: for the log.
  func timeline(since origin: TimeInterval) -> String {
    let ms = { (times: [TimeInterval]) in times.map { "\(Int((($0 - origin) * 1000).rounded()))" }.joined(separator: ", ") }
    return "key-focus events at [\(ms(keyFocus))] ms, Dew key changes at [\(ms(dewKeyChanges))] ms after the click"
  }

  /// How near a Dew key change a key-focus event is Dew's own.
  static let ownWindow: TimeInterval = 0.1

  /// Key-focus events since `start` with no window of Dew's taking or giving up the keyboard within `ownWindow` of
  /// them: another app's window taking it. Dew's own key changes bring that event too, and count as Dew's.
  func outsideResets(since start: TimeInterval) -> Int {
    keyFocus.filter { t in t >= start && !dewKeyChanges.contains { abs($0 - t) <= Self.ownWindow } }.count
  }
}
