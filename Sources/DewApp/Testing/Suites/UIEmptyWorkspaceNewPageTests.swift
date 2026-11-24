import AppKit
import DewCore

/// On a new workspace, the New Page button becomes the new page's row instead of adding a second one under it
/// (two New Page rows) (`SidebarRowsBuilder.loneFreshNewPage`). With the workspace row (the usual layout) and with the
/// workspace column: a new workspace from the "+" menu, the button clicked, one row in its place; the button again goes
/// to it; given up (Esc), the button is back; used (an address loaded), the button is back above it, under the
/// hairline, with "Drop here to lock" above that until a page is locked.
extension UISuites {
  func addEmptyWorkspaceNewPageTests(_ s: E2ESuite) {
    for layout in ["workspace row", "workspace column"] {
      s.test("empty workspace (\(layout)): the New Page button turns into its New Page, one row, and comes back when it's given up or used",
             requires: [.shellDriver, .fixtures]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        if layout == "workspace row" { try workspaceRowOn(ctx, app) } else { await ctx.lockedSectionOn() }
        let list = try ctx.unwrap(app.dragController.tabList, "tab list")
        let table = try ctx.unwrap(list.table, "table")
        let shot = layout.replacingOccurrences(of: " ", with: "-")
        @MainActor func rows() -> [String] { list.rows.map(\.debugID) }
        @MainActor func lazySearchOpen() -> Bool {
          if case .lazySearch? = env.modals.modal { return true } else { return false }
        }

        // A new workspace as the sidebar's "+" menu makes it, named.
        let ws = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
        ctx.onCleanup { if app.library.workspaces.contains(ws) { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) } }
        await ctx.sleep(0.3)
        app.actions.editWorkspace(ws, title: "Projects", icon: "🧹")
        ws.liveState.editingAttribute = nil
        // Named, Lazy Search opens in it by itself; given up here, to start from the empty workspace.
        try await ctx.waitUntil("named: Lazy Search opens in it", timeout: 3) { lazySearchOpen() }
        env.modals.clickOut(keyboardShortcut: true)
        try await ctx.waitUntil("empty: only the New Page button", timeout: 3) { !lazySearchOpen() && rows() == ["create.main"] }
        await ctx.sleep(0.3)   // the title drawn with its name
        _ = ctx.capture(w, "\(shot)-1-empty")

        // The button clicked: the New Page in its place, the only row, and Lazy Search open on it.
        let row = try ctx.unwrap(list.rows.firstIndex { $0.debugID == "create.main" }, "the button's row")
        let buttonRect = table.convert(table.rect(ofRow: row), to: nil)
        await E2EInput.click(at: NSPoint(x: buttonRect.minX + 70, y: buttonRect.midY), in: w)
        try await ctx.waitUntil("Lazy Search on a New Page", timeout: 3) { lazySearchOpen() && ws.tabs.count == 1 }
        let page = try ctx.unwrap(ws.tabs.first, "the New Page")
        ctx.expect(page.isFreshNewPage && page.isPrimary, "the New Page is shown")
        try await ctx.waitUntil("one row: the New Page, in the button's place", timeout: 3) { rows() == ["tab.\(page.id.uuidString).main"] }
        await ctx.sleep(0.3)   // past the row's fade-in, and the title's room under it laid out (SwiftUI, a later pass)
        let pageRect = table.convert(table.rect(ofRow: 0), to: nil)
        ctx.expectEqual(pageRect.minY, buttonRect.minY, "where the button was")
        _ = ctx.capture(w, "\(shot)-2-new-page")

        // The button's action again (what a click or ⌘T on another page does): the same page, still one row.
        app.actions.newPage(inSide: false, openCommandBar: false)
        ctx.expect(ws.tabs.count == 1 && ws.tabs.first === page, "the same New Page")
        ctx.expectEqual(rows(), ["tab.\(page.id.uuidString).main"], "still one row")

        // Esc: the page is given up and the button is back where it was.
        env.modals.clickOut(keyboardShortcut: true)
        try await ctx.waitUntil("given up: the button again", timeout: 3) { !lazySearchOpen() && ws.tabs.isEmpty && rows() == ["create.main"] }
        _ = ctx.capture(w, "\(shot)-3-given-up")

        // Used: an address loaded in it brings the button back above it, under the hairline, and nothing locked yet, "Drop
        // here to lock" above the hairline.
        await E2EInput.click(at: NSPoint(x: buttonRect.minX + 70, y: buttonRect.midY), in: w)
        try await ctx.waitUntil("Lazy Search on a New Page again", timeout: 3) { lazySearchOpen() && ws.tabs.count == 1 }
        let used = try ctx.unwrap(ws.tabs.first, "the New Page")
        env.modals.dismiss()
        app.navigate(tabID: used.id, to: try ctx.fixture("/theme/red.html"))
        try await ctx.waitUntil("used: the lock drop area, the hairline, the button, then the page", timeout: 5) {
          rows() == ["lockDrop", "actions", "create.main", "tab.\(used.id.uuidString).main"]
        }
        await ctx.sleep(0.3)
        _ = ctx.capture(w, "\(shot)-4-used")
      }
    }
  }
}
