import AppKit
import DewCore

/// Sidebar footer (request 2026-09-29): sync and ⌘, no gift or help buttons.
/// ⌘ opens the Command Line on the cheat sheet and feedback; sync's text is its
/// tooltip (above the button). The workspace title section, in the footer from 09-29, is back above the first page
/// (at a page row's size, more space to the applets and the first page than between pages, the pinned
/// extensions at its right end); a click on it opens Workspace Settings, where the name and icon are edited.
extension UISuites {
  func addSidebarFooterTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    // Hover and clicks, and Esc only with the app in front (else what Esc runs): it runs in background mode too
    // (`E2EVirtualPointer`).
    s.test("sidebar footer: sync and ⌘ in one row at the bottom; sync's tooltip above it; ⌘ opens the Command Line on the cheat sheet and feedback",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      _ = try await ctx.workspace(d, "Footer", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame("sidebarFooter.\(id)", in: w) }
      try await ctx.waitUntil("the footer is on screen", timeout: 3) { frame("sync") != nil && frame("commandLine") != nil }
      let sync = try ctx.unwrap(frame("sync"), "sync"), command = try ctx.unwrap(frame("commandLine"), "⌘")
      ctx.log("sync \(sync) ⌘ \(command)")
      ctx.expect(sync.maxX <= command.minX, "sync, then ⌘ from left to right")
      ctx.expect(abs(sync.midY - command.midY) < 4, "one row")
      ctx.expect(sync.minY < 50, "at the bottom of the window", "sync minY \(Int(sync.minY))")
      ctx.expect(E2EViewFrames.frame("sidebar.workspaceTitle", in: w).map { $0.minY > sync.maxY + 40 } ?? false,
                 "the workspace title isn't in the footer any more")

      // Tooltip: its own window above the button (compare centres).
      await E2EInput.hover(to: NSPoint(x: sync.midX, y: sync.midY), in: w)
      let syncOnScreen = w.convertToScreen(sync)
      @MainActor func tooltipAbove() -> NSWindow? {
        NSApp.windows.first { $0 is TopBarToolTipWindow && $0.isVisible && $0.frame.midY > syncOnScreen.maxY }
      }
      try await ctx.waitUntil("sync's tooltip shows above it", timeout: 3) { tooltipAbove() != nil }
      _ = ctx.capture(w, "footer-sync-tooltip")

      await E2EInput.hover(to: NSPoint(x: command.midX, y: command.midY), in: w)
      await E2EInput.click(at: NSPoint(x: command.midX, y: command.midY), in: w)
      try await ctx.waitUntil("the Command Line opens", timeout: 3) { c.e2eIsCommandBarOpen && !c.e2eCommandBarResults().isEmpty }
      ctx.onCleanup { E2ECommandDriver.system?.env.modals.dismiss() }
      let first = c.e2eCommandBarResults().prefix(2).map(\.title)
      ctx.expectEqual(first, ["Shortcuts cheat sheet", "Send feedback"], "the Command Line opens on the cheat sheet and feedback")
      _ = ctx.capture(w, "footer-command-line")
      if ctx.canUseRealInput(w) {
        await E2EInput.press(.escape, in: w)
      } else {
        try ctx.unwrap(E2ECommandDriver.system, "command system").env.modals.clickOut(keyboardShortcut: true)   // what Esc runs
      }
      try await ctx.waitUntil("the Command Line closes", timeout: 3) { !c.e2eIsCommandBarOpen }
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
      // Beside the title, arrow pointing at its pill. The popover window's frame includes
      // shadow margins, so compare its centre.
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
