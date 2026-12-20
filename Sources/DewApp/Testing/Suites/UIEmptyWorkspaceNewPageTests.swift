#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// On a new workspace, the New Page button becomes the new page's row instead of adding a second one under it
/// (two New Page rows) (`SidebarRowsBuilder.loneFreshNewPage`). With the workspace row (the usual layout) and with the
/// workspace column: a new workspace from the "+" menu, the button clicked, one row in its place; the button again goes
/// to it; given up, the button is back (Esc alone keeps a workspace's only New Page: under Modern it leaves its field,
/// `CommandEnvironment.modalCenterKeepsLazySearch`); used (an address loaded), the button is back above it, under the
/// hairline, with "Drop here to lock" above that until a page is pinned.
extension UISuites {
  func addEmptyWorkspaceNewPageTests(_ s: E2ESuite) {
    for layout in ["workspace row", "workspace column"] {
      s.test("empty workspace (\(layout)): the New Page button turns into its New Page, one row, and comes back when it's given up or used",
             requires: [.shellDriver, .fixtures]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        // Esc on the New Page's search as Modern has it (Classic keeps the search open).
        let savedMode = env.settings.settings.shortcutMappingMode
        ctx.onCleanup { if env.settings.settings.shortcutMappingMode != savedMode { env.setMappingMode(savedMode) } }
        if savedMode != .modern { env.setMappingMode(.modern) }
        if layout == "workspace row" { try workspaceRowOn(ctx, app) } else { await ctx.pinnedSectionOn() }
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
        // Named, Lazy Search opens in it by itself. Esc (Modern) leaves its field and keeps the New Page, its only page;
        // given up here, to start from the empty workspace.
        try await ctx.waitUntil("named: Lazy Search opens in it", timeout: 3) { lazySearchOpen() }
        let first = try ctx.unwrap(ws.tabs.first, "its New Page")
        env.modals.clickOut(keyboardShortcut: true)
        try await ctx.waitUntil("Esc: the search closes, the New Page stays", timeout: 3) {
          !lazySearchOpen() && rows() == ["tab.\(first.id.uuidString).main"]
        }
        app.actions.discardNewPage(first)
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
        await ctx.sleep(0.3)   // past the row's fade-in, and the title's room under it laid out (a later pass)
        let pageRect = table.convert(table.rect(ofRow: 0), to: nil)
        ctx.expectEqual(pageRect.minY, buttonRect.minY, "where the button was")
        _ = ctx.capture(w, "\(shot)-2-new-page")

        // The button's action again (what a click or ⌘T on another page does): the same page, still one row.
        app.actions.newPage(inSide: false, openCommandBar: false)
        ctx.expect(ws.tabs.count == 1 && ws.tabs.first === page, "the same New Page")
        ctx.expectEqual(rows(), ["tab.\(page.id.uuidString).main"], "still one row")

        // Esc keeps it, its only page; given up, the button is back where it was.
        env.modals.clickOut(keyboardShortcut: true)
        try await ctx.waitUntil("Esc: the New Page stays, one row", timeout: 3) {
          !lazySearchOpen() && ws.tabs.count == 1 && rows() == ["tab.\(page.id.uuidString).main"]
        }
        app.actions.discardNewPage(page)
        try await ctx.waitUntil("given up: the button again", timeout: 3) { !lazySearchOpen() && ws.tabs.isEmpty && rows() == ["create.main"] }
        _ = ctx.capture(w, "\(shot)-3-given-up")

        // Used: an address loaded in it brings the button back above it, under the hairline (no empty lock drop row at rest).
        await E2EInput.click(at: NSPoint(x: buttonRect.minX + 70, y: buttonRect.midY), in: w)
        try await ctx.waitUntil("Lazy Search on a New Page again", timeout: 3) { lazySearchOpen() && ws.tabs.count == 1 }
        let used = try ctx.unwrap(ws.tabs.first, "the New Page")
        env.modals.dismiss()
        app.navigate(tabID: used.id, to: try ctx.fixture("/theme/red.html"))
        try await ctx.waitUntil("used: the hairline, the button, then the page", timeout: 5) {
          rows() == ["actions", "create.main", "tab.\(used.id.uuidString).main"]
        }
        await ctx.sleep(0.3)
        _ = ctx.capture(w, "\(shot)-4-used")
      }
    }

    // With no page (an empty workspace), an address in the sidebar stays with the buttons the person laid out: Back,
    // Forward and Reload dimmed, nothing to act on, and a click on the address starts a New Page. An address in the top
    // bar goes with the page, as it did.
    s.test("empty workspace: a sidebar address keeps its row and buttons with no page; a top bar address goes",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let start = try ctx.unwrap(app.currentWorkspace, "the current workspace")
      let layout = E2ESidebarLayout(app.layout)
      let savedAddress = app.preferences.addressBarInSidebar
      ctx.onCleanup {
        if env.modals.modal != nil { env.modals.dismiss() }
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        layout.restore(app.layout)
        app.actions.goToWorkspace(start)
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func enabled(_ id: String) -> Bool? { E2EViewFrames.tagged(id, in: w)?.view.isAccessibilityEnabled() }
      // The sidebar's row is the top bar's pill, moved: its anchors keep their names, and lie in the sidebar.
      @MainActor func inSidebar(_ id: String) -> Bool {
        guard let f = frame(id), let sidebar = frame("sidebar") else { return false }
        return sidebar.contains(CGPoint(x: f.midX, y: f.midY))
      }
      @MainActor func lazySearchOpen() -> Bool {
        if case .lazySearch? = env.modals.modal { return true } else { return false }
      }
      // The page's address, shown or not (the pill the title's anchor is in).
      @MainActor func pill() -> TitlePill? {
        var view = E2EViewFrames.taggedView("topbar.titleArea", in: w)
        while let v = view, !(v is TitlePill) { view = v.superview }
        return view as? TitlePill
      }
      app.setLeftPanel(showing: true, floating: false)
      app.setBoolPreference(.addressBarInSidebar, true)

      // An empty workspace: named, its New Page given up.
      let ws = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
      ctx.onCleanup { if app.library.workspaces.contains(ws) { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) } }
      await ctx.sleep(0.3)
      app.actions.editWorkspace(ws, title: "Empty", icon: "🧹")
      ws.liveState.editingAttribute = nil
      try await ctx.waitUntil("named: its New Page", timeout: 3) { ws.tabs.count == 1 }
      env.modals.dismiss()
      app.actions.discardNewPage(try ctx.unwrap(ws.tabs.first, "its New Page"))
      try await ctx.waitUntil("no page", timeout: 3) { ws.tabs.isEmpty && app.currentWorkspace === ws && !lazySearchOpen() }

      // The default buttons: Back, Forward and Reload by the address (Copy link shows on its hover, with a page).
      let reloadID = "topbar.button.arrow.clockwise"
      let rowIDs = ["topbar.titleBar", "topbar.titleArea", "topbar.back", "topbar.forward", reloadID]
      try await ctx.step("address in the sidebar: it stays, with Back, Forward and Reload dimmed") {
        // Once the address has let go of the page (the window lays out on its next pass), not the row the page had.
        try await ctx.waitUntil("the address with no page", timeout: 3) { pill().map { $0.tab == nil } == true }
        try await ctx.waitUntil("the address, Back, Forward and Reload in the sidebar", timeout: 3) {
          rowIDs.allSatisfy(inSidebar)
        }
        ctx.expect(enabled("topbar.back") == false && enabled("topbar.forward") == false, "Back and Forward dimmed")
        ctx.expect(enabled(reloadID) == false, "Reload dimmed")
        await ctx.sleep(0.5)
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "no-page-sidebar")
      }
      try await ctx.step("Back and Forward taken off the bar: none with no page either") {
        let saved = app.preferences.buttonLayout
        ctx.onCleanup { app.preferences.buttonLayout = saved }
        var layout = saved
        layout.remove(.builtIn(.backForward), from: try ctx.unwrap(saved.place(of: .backForward), "Back and Forward's place"))
        app.preferences.buttonLayout = layout
        try await ctx.waitUntil("no Back or Forward; the address and Reload stay", timeout: 3) {
          frame("topbar.back") == nil && frame("topbar.forward") == nil && inSidebar("topbar.titleBar") && inSidebar(reloadID)
        }
        app.preferences.buttonLayout = saved
        try await ctx.waitUntil("Back and Forward back", timeout: 3) { inSidebar("topbar.back") }
      }
      // Pressed as its click does (`editAddress`): the main window's pill takes no first click while the window isn't
      // key, as in a background run.
      try await ctx.step("pressing the address starts a New Page") {
        let address = try ctx.unwrap(pill()?.subviews.first { $0 is PillTitleArea }, "the address")
        ctx.expect(address.accessibilityPerformPress(), "pressed")
        try await ctx.waitUntil("a New Page", timeout: 3) { ws.tabs.count == 1 && ws.tabs.first?.isFreshNewPage == true }
        ctx.log("after the press: \(String(describing: env.modals.modal))")
        if env.modals.modal != nil { env.modals.dismiss() }
        app.actions.discardNewPage(try ctx.unwrap(ws.tabs.first, "the New Page"))
        try await ctx.waitUntil("no page again", timeout: 3) { ws.tabs.isEmpty && env.modals.modal == nil }
      }
      app.setBoolPreference(.addressBarInSidebar, false)
      try await ctx.step("address in the top bar: it goes with the page, as before") {
        try await ctx.waitUntil("no address and no Back", timeout: 3) { frame("topbar.titleBar") == nil && frame("topbar.back") == nil }
        await ctx.sleep(0.5)
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "no-page-topbar")
      }
    }

    // A new workspace's New Page opens its own search once named, its only page (nowhere to go back to). Under Modern,
    // Esc leaves that field as it leaves a page's (design rule M12): the New Page stays, the search closes and doesn't
    // come back by itself, the window holds the keys, and a single key ("c", the cheat sheet) is Dew's. ⌘T brings the
    // search back. Lazy Search's keys are that search's, never a second bar: Space and ⌘J bring it back and leave it,
    // cleared as Esc leaves it (one press, whatever is typed); ⌘K puts it in Commands; Space on its empty field leaves
    // it. A click out (the sidebar's empty space, the New Page around its field) leaves it keeping what's typed; a
    // click on its field brings it back, one on a chip brings it back flipped, one on a row opens it. Under Classic,
    // Esc keeps the search and its caret. Real keys and clicks, Dew in front.
    s.test("empty workspace: under Modern, Esc on a new workspace's New Page search leaves its field and Dew's single keys work; Classic keeps the caret",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let panel = app.rightPanel
      let savedMode = env.settings.settings.shortcutMappingMode
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let start = try ctx.unwrap(app.currentWorkspace, "the current workspace")
      ctx.onCleanup {
        if env.modals.modal != nil { env.modals.dismiss() }
        if env.settings.settings.shortcutMappingMode != savedMode { env.setMappingMode(savedMode) }
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
        app.actions.goToWorkspace(start)
      }
      if env.settings.settings.shortcutMappingMode != .modern { env.setMappingMode(.modern) }
      try await ctx.env.ensureForeground(w)
      @MainActor func fieldHasKeyboard() -> Bool {
        env.isEmbeddedNewPageSearch(env.modals.modal) && CommandBarFieldRegistry.field?.currentEditor() != nil
      }
      /// Dew's window has the keys, not a field: no field editor, and no field, is its first responder.
      @MainActor func windowHasKeyboard() -> Bool {
        w.isKeyWindow && !(w.firstResponder is NSText) && !(w.firstResponder is NSTextField)
      }
      @MainActor func describeKeyboard() -> String {
        "first responder \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "none"), modal \(String(describing: env.modals.modal))"
      }
      /// A new workspace, named as Return in its name field names it: its New Page's own search opens with the caret.
      @MainActor func namedWorkspace(_ name: String) async throws -> (Workspace, BrowserTab) {
        let ws = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
        ctx.onCleanup { if app.library.workspaces.contains(ws) { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) } }
        await ctx.sleep(0.3)
        app.actions.editWorkspace(ws, title: name, icon: "🧹")
        ws.liveState.editingAttribute = nil
        try await ctx.waitUntil("\(name): named, its New Page's search has the keyboard", timeout: 4) { fieldHasKeyboard() }
        let page = try ctx.unwrap(ws.tabs.first, "the New Page")
        ctx.expect(ws.tabs.count == 1 && page.isFreshNewPage, "\(name): its only page, a New Page")
        await ctx.sleep(0.4)
        return (ws, page)
      }

      try await ctx.step("Modern: Esc leaves the New Page's field; the window has the keys") {
        let (ws, page) = try await namedWorkspace("Modern Esc")
        _ = ctx.capture(w, "modern-1-search")
        await E2EInput.press(.escape, in: w)
        await ctx.sleep(0.6)   // past the next turns, where a search coming back by itself would show
        _ = ctx.capture(w, "modern-2-after-esc")
        ctx.log("after Esc: \(describeKeyboard())")
        ctx.expect(env.modals.modal == nil, "Esc leaves the search", describeKeyboard())
        ctx.expect(CommandBarFieldRegistry.field?.currentEditor() == nil, "no caret in its field")
        ctx.expect(windowHasKeyboard(), "the window has the keys, no field", describeKeyboard())
        ctx.expect(ws.tabs.count == 1 && ws.tabs.first === page && page.isFreshNewPage && app.currentWorkspace === ws,
                   "the New Page stays, in the new workspace")
      }
      try await ctx.step("Modern: a single key is Dew's there (c: the cheat sheet)") {
        let key = try ctx.unwrap(env.shortcuts.shortcuts(for: .toggleCheatSheet).first { $0.isSingleKey }, "the cheat sheet's single key")
        ctx.expectEqual(key, Shortcut("c"), "Modern's key for it")
        await E2EInput.press(Character("c"), in: w)
        try await ctx.waitUntil("c opens the cheat sheet", timeout: 3) { panel.showing && panel.sideViewType == .cheatSheet }
        ctx.expect(env.modals.modal == nil, "nothing typed into a field")
        _ = ctx.capture(w, "modern-3-cheat-sheet")
        await E2EInput.press(Character("c"), in: w)
        try await ctx.waitUntil("c again closes it", timeout: 3) { !panel.showing }
        await ctx.sleep(0.4)
      }
      try await ctx.step("Modern: Lazy Search's keys are the New Page's own search's: Space, ⌘J, ⌘K, Esc") {
        let page = try ctx.unwrap(app.currentWorkspace?.tabs.first, "the New Page")
        @MainActor func model() -> LazySearchModel? { app.commandSystem?.currentLazySearchModel }
        @MainActor func left(_ what: String) async throws {
          try await ctx.waitUntil("\(what): leaves the field, the window has the keys", timeout: 3) {
            env.modals.modal == nil && windowHasKeyboard()
          }
          ctx.expect(app.currentWorkspace?.tabs.count == 1 && app.currentWorkspace?.tabs.first === page, "\(what): the New Page stays")
        }
        await E2EInput.press(.space, in: w)
        try await ctx.waitUntil("Space: its own search has the keyboard again", timeout: 3) { fieldHasKeyboard() }
        ctx.expect(!env.floatingLazySearchShown, "no second bar over the New Page", describeKeyboard())
        await E2EInput.type("hi", in: w)
        try await ctx.waitUntil("typed in its own field", timeout: 3) { model()?.searchText == "hi" }
        _ = ctx.capture(w, "modern-4-space-back")
        await E2EInput.press(Character("j"), modifiers: .command, in: w)
        try await left("⌘J with text")
        _ = ctx.capture(w, "modern-5-cmd-j-left")
        await E2EInput.press(Character("j"), modifiers: .command, in: w)
        try await ctx.waitUntil("⌘J again: its own search", timeout: 3) { fieldHasKeyboard() }
        ctx.expect(!env.floatingLazySearchShown, "no second bar", describeKeyboard())
        ctx.expectEqual(model()?.searchText ?? "", "", "cleared as it left, as Esc does")
        await E2EInput.press(Character("k"), modifiers: .command, in: w)
        try await ctx.waitUntil("⌘K: its own search, in Commands", timeout: 3) { model()?.filter == .command && fieldHasKeyboard() }
        ctx.expect(!env.floatingLazySearchShown, "⌘K: no bar of its own", describeKeyboard())
        _ = ctx.capture(w, "modern-6-cmd-k-mode")
        await E2EInput.press(.space, in: w)
        try await left("Space on its empty field, Commands' chip alone")
        await E2EInput.press(Character("k"), modifiers: .command, in: w)
        try await ctx.waitUntil("⌘K, left: back in Commands", timeout: 3) { model()?.filter == .command && fieldHasKeyboard() }
        await E2EInput.type("hi", in: w)
        try await ctx.waitUntil("typed in Commands", timeout: 3) { model()?.searchText == "hi" }
        await E2EInput.press(.escape, in: w)
        try await left("one Esc with text and a mode")
        await ctx.sleep(0.3)
      }
      try await ctx.step("Modern: ⌘T brings the New Page's search back") {
        let page = try ctx.unwrap(app.currentWorkspace?.tabs.first, "the New Page")
        await E2EInput.press(Character("t"), modifiers: .command, in: w)
        try await ctx.waitUntil("⌘T: its search has the keyboard again", timeout: 3) { fieldHasKeyboard() }
        let back = app.commandSystem?.currentLazySearchModel
        ctx.expect(back?.searchText == "" && back?.filter == nil, "what the last Esc left is cleared: no text, no mode")
        ctx.expect(app.currentWorkspace?.tabs.count == 1 && app.currentWorkspace?.tabs.first === page, "the same New Page")
      }
      try await ctx.step("Modern: a click out (the sidebar's empty space, the New Page around its field) leaves it with what's typed; a click on its field brings it back, on a chip flipped, and a row opens") {
        let page = try ctx.unwrap(app.currentWorkspace?.tabs.first, "the New Page")
        @MainActor func host() -> NewPageSearchHost? {
          func find(_ view: NSView) -> NewPageSearchHost? {
            if let host = view as? NewPageSearchHost, !host.inSide, host.window != nil, !host.isHiddenOrHasHiddenAncestor { return host }
            for sub in view.subviews { if let hit = find(sub) { return hit } }
            return nil
          }
          return w.contentView.flatMap(find)
        }
        /// What its field holds, up or left (the host keeps the bar and its model).
        @MainActor func typed() -> String { host()?.search?.model.searchText ?? "" }
        @MainActor func leftKeepingText(_ what: String) async throws {
          try await ctx.waitUntil("\(what): leaves the field, the window has the keys", timeout: 3) {
            env.modals.modal == nil && windowHasKeyboard()
          }
          await ctx.sleep(0.6)   // past the next turns, where a search coming back by itself would show
          ctx.expect(env.modals.modal == nil && windowHasKeyboard(), "\(what): it stays left", describeKeyboard())
          ctx.expectEqual(typed(), "git", "\(what): what's typed stays")
          ctx.expect(app.currentWorkspace?.tabs.count == 1 && app.currentWorkspace?.tabs.first === page, "\(what): the New Page stays")
        }
        ctx.expect(fieldHasKeyboard(), "⌘T left its field with the keyboard", describeKeyboard())
        await E2EInput.type("git", in: w)
        try await ctx.waitUntil("typed in its field", timeout: 3) { typed() == "git" }

        // The sidebar's empty space, under its last page.
        let list = try ctx.unwrap(app.dragController.tabList?.table, "the page list")
        let last = list.convert(list.rect(ofRow: list.numberOfRows - 1), to: nil)
        let sidebar = NSPoint(x: last.midX, y: last.minY - 80)
        let frame = try ctx.unwrap(w.contentView?.superview, "the window's frame")
        ctx.log("the sidebar's empty space at \(sidebar): \(frame.hitTest(sidebar).map { String(describing: type(of: $0)) } ?? "nothing")")
        await E2EInput.click(at: sidebar, in: w)
        try await leftKeepingText("a click on the sidebar's empty space")
        _ = ctx.capture(w, "modern-7-sidebar-click-out")
        await E2EInput.press(.space, in: w)
        try await ctx.waitUntil("Space: back, with what was typed", timeout: 3) { fieldHasKeyboard() && typed() == "git" }

        // The New Page around its field: a spot on the page itself, clear of the search's cards.
        let h = try ctx.unwrap(host(), "the New Page's search host")
        h.layoutSubtreeIfNeeded()
        let cards = [h.cardFrames.field, h.cardFrames.rows, h.search?.frame].compactMap { $0 }.map { $0.insetBy(dx: -16, dy: -16) }
        let spots = stride(from: h.bounds.minY + 30, to: h.bounds.maxY - 30, by: 24).flatMap { y in
          stride(from: h.bounds.minX + 30, to: h.bounds.maxX - 30, by: 24).map { NSPoint(x: $0, y: y) }
        }
        let spot = try ctx.unwrap(spots.first { p in !cards.contains { $0.contains(p) } && frame.hitTest(h.convert(p, to: nil)) === h },
                                  "a spot on the New Page around its search")
        let around = h.convert(spot, to: nil)
        ctx.log("the New Page around its field at \(around); its cards \(cards)")
        await E2EInput.click(at: around, in: w)
        try await leftKeepingText("a click on the New Page around its field")
        _ = ctx.capture(w, "modern-8-page-click-out")
        await E2EInput.click(at: around, in: w)
        await ctx.sleep(0.6)
        ctx.expect(env.modals.modal == nil && windowHasKeyboard(), "left, a click on the picture brings nothing back", describeKeyboard())

        // A click on its field: back, with what was typed.
        let field = try ctx.unwrap(h.cardFrames.field, "the field's card")
        await E2EInput.click(at: h.convert(NSPoint(x: field.midX, y: field.midY), to: nil), in: w)
        try await ctx.waitUntil("a click on its field: back, with what was typed", timeout: 3) { fieldHasKeyboard() && typed() == "git" }
        ctx.expect(!env.floatingLazySearchShown, "its own search, no second bar", describeKeyboard())
        _ = ctx.capture(w, "modern-9-field-click-back")

        // Left, a click on a control of its bar does that control's job and brings it back: Side Page's chip comes back
        // flipped; a row opens.
        @MainActor func shown(_ view: NSView) -> Bool { view.window != nil && !view.isHiddenOrHasHiddenAncestor && view.bounds.width > 0 }
        @MainActor func views(in view: NSView, _ match: (NSView) -> Bool) -> [NSView] {
          (match(view) ? [view] : []) + view.subviews.flatMap { views(in: $0, match) }
        }
        @MainActor func center(_ view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }
        let sideID = "lazySearch.modifier.\(LazySearchModifiers.side.rawValue)"
        @MainActor func sideChip() throws -> NSView {
          let bar = try ctx.unwrap(h.search, "the bar")
          return try ctx.unwrap(views(in: bar) { $0.accessibilityIdentifier() == sideID && shown($0) }.first, "Side Page's chip on its bar")
        }
        @MainActor func locked() -> LazySearchModifiers { host()?.search?.model.lockedModifiers ?? [] }
        await E2EInput.click(at: around, in: w)
        try await leftKeepingText("a click out, before a chip")
        ctx.expect(!locked().contains(.side), "Side Page's chip is off")
        _ = ctx.capture(w, "modern-10-left-before-chip")
        await E2EInput.click(at: center(try sideChip()), in: w)
        try await ctx.waitUntil("left, a click on Side Page's chip: back, the chip on", timeout: 3) {
          fieldHasKeyboard() && locked().contains(.side)
        }
        ctx.expectEqual(typed(), "git", "the chip: what's typed stays")
        ctx.expect(!env.floatingLazySearchShown, "the chip: its own search, no second bar", describeKeyboard())
        _ = ctx.capture(w, "modern-11-chip-back-flipped")
        await E2EInput.click(at: center(try sideChip()), in: w)
        try await ctx.waitUntil("up, the chip again turns it off", timeout: 3) { !locked().contains(.side) && fieldHasKeyboard() }

        await E2EInput.click(at: around, in: w)
        try await leftKeepingText("a click out, before a row")
        let bar = try ctx.unwrap(h.search, "the bar")
        let row = try ctx.unwrap(views(in: bar) { $0 is LazySearch.Row && shown($0) }.min { center($0).y > center($1).y }, "a row on its bar")
        ctx.log("left, clicking the top row: \(host()?.search?.model.flatOptions.first.map { "\($0.title)" } ?? "?")")
        await E2EInput.click(at: center(row), in: w)
        try await ctx.waitUntil("left, a click on a row opens it: the search closes and the New Page is one no more", timeout: 5) {
          env.modals.modal == nil && !(app.focusedTab?.isFreshNewPage ?? true)
        }
        _ = ctx.capture(w, "modern-12-row-opened")
      }
      try await ctx.step("Classic: Esc keeps the search and its caret") {
        env.setMappingMode(.classic)
        _ = try await namedWorkspace("Classic Esc")
        await E2EInput.press(.escape, in: w)
        await ctx.sleep(0.6)
        _ = ctx.capture(w, "classic-after-esc")
        ctx.expect(fieldHasKeyboard(), "Classic: the search keeps the keyboard", describeKeyboard())
      }
    }

    // New Private Window (⇧⌘N under Classic) opens on its New Page's own search. ⌘T there stays on it: it used to give
    // the page up as Esc does, which emptied the private workspace and left the window on another, ordinary one. Esc
    // closes the window, and its workspace goes with it. With a page loaded in it as well, ⌘T's New Page and its Esc
    // work as anywhere: back on that page, the window kept.
    s.test("private window: ⌘T on its New Page stays there and Esc closes the window; with a page in it, Esc goes back to that page",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let windows = try ctx.unwrap(app.services.windows, "the windows")
      let savedMode = env.settings.settings.shortcutMappingMode
      ctx.onCleanup { if env.settings.settings.shortcutMappingMode != savedMode { env.setMappingMode(savedMode) } }
      if savedMode != .classic { env.setMappingMode(.classic) }

      @MainActor func openPrivateWindow(_ label: String) async throws -> (AppState, NSWindow, Workspace, BrowserTab) {
        env.run(.newPrivateWindow, keyboardShortcut: true)
        try await ctx.waitUntil("\(label): a private window on its New Page's own search", timeout: 5) {
          windows.active !== app && windows.active?.currentWorkspace?.isPrivate == true && env.isEmbeddedNewPageSearch(env.modals.modal)
        }
        let priv = try ctx.unwrap(windows.active, "\(label): the private window")
        let window = try ctx.unwrap(priv.window, "\(label): its window")
        ctx.onCleanup { if !priv.isClosed { window.close() } }
        let workspace = try ctx.unwrap(priv.currentWorkspace, "\(label): its workspace")
        let id = workspace.id
        ctx.onLateCleanup {
          if let left = app.library.workspaces.first(where: { $0.id == id }) {
            app.actions.deleteWorkspace(left, undoable: false, userInitiated: false)
          }
        }
        let page = try ctx.unwrap(workspace.tabs.first, "\(label): its New Page")
        ctx.expect(workspace.tabs.count == 1 && page.isFreshNewPage && page.isPrimary, "\(label): its only page, the New Page")
        return (priv, window, workspace, page)
      }

      try await ctx.step("⌘T on the New Page stays there; Esc closes the window") {
        let (priv, window, workspace, page) = try await openPrivateWindow("opened")
        await ctx.sleep(0.4)
        _ = ctx.capture(window, "private-1-opened")
        @MainActor func host(in view: NSView?) -> NewPageSearchHost? {
          guard let view else { return nil }
          if let host = view as? NewPageSearchHost, !host.inSide, !host.isHiddenOrHasHiddenAncestor { return host }
          for sub in view.subviews { if let found = host(in: sub) { return found } }
          return nil
        }
        let search = try ctx.unwrap(host(in: window.contentView), "its New Page's search")
        let cues = search.alreadyHereCount
        // A film of the cue (DEW_E2E_RECORD_VIDEO=1): the press, then Reduce Motion's veil.
        let film = E2EVideoRecorder.isRequested
          ? E2EWindowFilm(window: window, directory: ctx.artifactDirectory.appendingPathComponent("already-here-video"),
                          fps: 60, seconds: 6, alone: true) : nil
        if E2EVideoRecorder.isRequested, film == nil { ctx.log("FILM already-here: no video: window capture unavailable") }
        await ctx.sleep(0.4)
        film?.key("⌘T")
        film?.mark("⌘T: press")
        env.run(.newPage, keyboardShortcut: true)
        await ctx.sleep(0.6)
        ctx.expectEqual(search.alreadyHereCount, cues + 1, "⌘T: the search says it's already here, once")
        ctx.expect(!priv.isClosed && windows.active === priv, "⌘T: the private window stays in front")
        ctx.expect(priv.currentWorkspace === workspace, "⌘T: on its private workspace, not another",
                   priv.currentWorkspace?.isPrivate == false ? "an ordinary workspace" : "")
        ctx.expect(workspace.tabs.count == 1 && workspace.tabs.first === page && page.isPrimary && page.isFreshNewPage,
                   "⌘T: on the same New Page, no other made")
        ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal), "⌘T: its search stays up")
        _ = ctx.capture(window, "private-2-cmd-t")
        let savedReduce = Motion.reduceMotionOverride
        Motion.reduceMotionOverride = true
        film?.key("⌘T")
        film?.mark("⌘T under Reduce Motion: veil")
        env.run(.newPage, keyboardShortcut: true)
        await ctx.sleep(0.6)
        Motion.reduceMotionOverride = savedReduce
        ctx.expectEqual(search.alreadyHereCount, cues + 2, "⌘T under Reduce Motion: the veil")
        ctx.expect(workspace.tabs.count == 1 && page.isPrimary && env.isEmbeddedNewPageSearch(env.modals.modal),
                   "⌘T under Reduce Motion: still on the New Page")

        let beforeAddress = search.alreadyHereCount
        film?.key("⌘L")
        film?.mark("⌘L: press")
        env.run(.editActivePageLink, keyboardShortcut: true)
        await ctx.sleep(0.6)
        ctx.expectEqual(search.alreadyHereCount, beforeAddress + 1, "⌘L: the search uses the same already-here bounce")
        ctx.expect(workspace.tabs.count == 1 && page.isPrimary && env.isEmbeddedNewPageSearch(env.modals.modal),
                   "⌘L: still on the same New Page")
        if let film, let frames = try? await film.finish() { ctx.log("FILM already-here: \(frames) frames") }
        env.modals.clickOut(keyboardShortcut: true)
        try await ctx.waitUntil("Esc: the private window closes", timeout: 5) { priv.isClosed }
        try await ctx.waitUntil("Esc: its private workspace goes with it", timeout: 5) { !app.library.workspaces.contains(workspace) }
        ctx.expect(!app.isClosed && app.currentWorkspace?.isPrivate == false, "the ordinary window stays on its workspace")
      }

      try await ctx.step("with a page loaded in it: ⌘T's New Page, ⌘T again stays, Esc back on that page, the window kept") {
        let (priv, window, workspace, first) = try await openPrivateWindow("with a page")
        priv.navigate(tabID: first.id, to: try ctx.fixture("/theme/red.html"))
        try await ctx.waitUntil("its New Page is a page now", timeout: 5) { !first.isFreshNewPage && env.modals.modal == nil }
        env.run(.newPage, keyboardShortcut: true)
        try await ctx.waitUntil("⌘T: a New Page with its own search", timeout: 5) {
          env.isEmbeddedNewPageSearch(env.modals.modal) && workspace.primaryTab?.isFreshNewPage == true
        }
        let page = try ctx.unwrap(workspace.primaryTab, "the New Page")
        env.run(.newPage, keyboardShortcut: true)
        await ctx.sleep(0.6)
        ctx.expect(workspace.primaryTab === page && env.isEmbeddedNewPageSearch(env.modals.modal), "⌘T again: still on the New Page")
        env.modals.clickOut(keyboardShortcut: true)
        try await ctx.waitUntil("Esc: back on the page loaded before", timeout: 5) {
          env.modals.modal == nil && workspace.primaryTab === first && !workspace.tabs.contains(page)
        }
        ctx.expect(!priv.isClosed && priv.currentWorkspace === workspace, "Esc: the private window stays, on its workspace")
        window.close()
        try await ctx.waitUntil("closed", timeout: 5) { priv.isClosed }
      }
    }
  }
}
