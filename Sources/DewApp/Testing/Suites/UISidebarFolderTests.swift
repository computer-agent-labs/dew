
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The menus tracking now (`NSMenu.didBeginTrackingNotification` / `didEndTrackingNotification`: a menu opened by a
/// right-click, not its submenus).
@MainActor private final class OpenMenus { var menus: [NSMenu] = [] }

/// Folders: a right-click on the list's empty space makes one; pages dragged onto it go in and
/// sit on its card, indented so their icons line up with the folder's; a closed folder shows only the page shown; its ✓
/// asks first, then marks its pages as done with one Undo. Inside a folder a divider splits it: pages dragged onto a
/// closed one go under it; ⇧-click picks a range of pages. A folder or divider dragged by its row moves with its pages,
/// right where it's dropped.
extension UISuites {
  func addSidebarFolderTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    s.test("folders: New Folder from the empty space's menu; pages dragged in sit on its card in line with its icon; closed, the shown page peeks out; ✓ asks, then one Undo",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // The people's sidebar: its workspace row's swipe previews once made a second row for the folder, whose own name
      // field took the keys ("Reading" ended as "R"), and whose own peek or icon picker closed the real row's.
      try workspaceRowOn(ctx, app)
      let t = try await ctx.workspace(d, "Folders", tree: [("a", []), ("b", ["b1"]), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      @MainActor func page(_ name: String) throws -> BrowserTab { try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t[name] }, name) }

      // 1. Right-click under the last page: the list's empty space offers New Folder, whose name is ready to type.
      let last = try ctx.unwrap(await ctx.rowFrame(d, try ctx.unwrap(t.order.last, "the last page")), "the last row")
      let point = NSPoint(x: last.midX, y: last.minY - 70)
      let menu = try ctx.unwrap(Self.contextMenu(at: point, in: w), "a menu on the list's empty space")
      ctx.expectEqual(menu.items.map(\.title), ["New Page", "New Folder", "New Pinned Folder"], "the empty space's menu")
      menu.performActionForItem(at: try ctx.unwrap(menu.items.firstIndex { $0.title == "New Folder" }, "New Folder"))
      let folder = try ctx.unwrap(workspace.folders.first, "a folder")
      ctx.expectEqual(app.sidebar.renamingFolderItemID, folder.id, "its name ready to type")
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil }
      // Typed as soon as its row shows: every letter is the name's, none a Dew shortcut. The app's field once took the
      // keys a turn after its row showed: a letter ran its shortcut and Return went to what that opened (seen after
      // the `repro-tabload` suite).
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      await E2EInput.type("Reading", in: w)
      ctx.expect(env.modals.modal == nil, "no shortcut ran while the name was typed", "\(env.modals.modal.map(\.screenName) ?? "")")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("renamed", timeout: 2) { folder.name == "Reading" }
      ctx.capture(w, "folders-new-folder-named")
      ctx.expect(FolderLayout.pages(in: folder).isEmpty, "empty at first")

      // 2. A page dragged onto the empty folder's drop area goes in.
      let r1 = try await ctx.dragOnto(d, w, t["c"], tagged: "folderDropArea.\(folder.id.uuidString)", lighting: "folder")
      let c = try page("c"), b = try page("b")
      try await ctx.waitUntil("c in the folder", timeout: 3) { FolderLayout.folder(of: c) === folder }
      await ctx.afterDrop(d, r1, "into an empty folder")

      // 3. A page dragged onto the folder's row, lower half: the folder's top, with its subpage.
      let r2 = try await ctx.dragOnto(d, w, t["b"], tagged: "folderRow.\(folder.id.uuidString)", fromTop: 0.75, lighting: nil)
      try await ctx.waitUntil("b in the folder", timeout: 3) { FolderLayout.folder(of: b) === folder }
      ctx.expectEqual(FolderLayout.pages(in: folder).map(\.id.uuidString), [t["b"], t["b1"], t["c"]], "at its top, with its subpage")
      await ctx.afterDrop(d, r2, "onto the folder's row", persisted: true)

      // 3b. A page dragged onto the New Page row goes to Main's top, right under the button: above the folder, not in
      //     it. From under the folder, so it has somewhere to go.
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let a = try page("a")
      app.actions.moveTab(a, relativeTo: c, isAbove: false)
      FolderLayout.normalize(workspace)
      try await ctx.waitUntil("a under the folder", timeout: 3) { ctx.order(d, t.ws).last == t["a"] }
      try await self.windowAtRest(ctx, "a under the folder", in: w)
      let r3 = try await ctx.dragOnto(d, w, t["a"], onto: {
        list.rows.firstIndex { $0.debugID == "create.main" }.flatMap { i in list.table.map { $0.convert($0.rect(ofRow: i), to: nil) } }
      }, label: "the New Page row", lighting: "createPage")
      try await ctx.waitUntil("a at Main's top", timeout: 3) { ctx.order(d, t.ws).first == t["a"] }
      ctx.expect(FolderLayout.folder(of: a) == nil, "above the folder, not in it")
      await ctx.afterDrop(d, r3, "onto the New Page row")

      // 4. The folder's icon where a page's favicon is; on its card, its pages one subpage indent right of it.
      try await self.windowAtRest(ctx, "dropped onto the New Page row", in: w)
      let icon = try ctx.unwrap(E2EViewFrames.frame("folderRow.icon.\(folder.id.uuidString)", in: w), "the folder's icon")
      let bRow = try ctx.unwrap(await ctx.rowFrame(d, t["b"]), "row b")
      let faviconX = bRow.minX + Metrics.subTabIndent + Metrics.tabPadding + Metrics.leftIconWidth / 2
      ctx.expect(abs(icon.midX - (faviconX - Metrics.subTabIndent)) < 1, "the folder's icon one subpage indent left of its pages' favicons",
                 "icon \(icon.midX), favicon \(faviconX)")
      ctx.capture(w, "folders-card")

      // 5. Closed: only the shown page peeks out.
      try await ctx.clickRow(d, w, t["a"])
      let row = try ctx.unwrap(E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w), "the folder's row")
      await E2EInput.click(at: NSPoint(x: row.minX + row.width * 0.6, y: row.midY), in: w)
      try await ctx.waitUntil("the folder closed", timeout: 2) { folder.isCollapsed }
      try await ctx.waitUntil("its pages hidden", timeout: 2) { d.e2eSidebarRowFrame(tabID: t["c"]) == nil }
      app.actions.goToTab(c)
      try await ctx.waitUntil("the shown page peeks out", timeout: 2) { d.e2eSidebarRowFrame(tabID: t["c"]) != nil }
      ctx.expect(d.e2eSidebarRowFrame(tabID: t["b"]) == nil, "the others stay in")
      try await self.windowAtRest(ctx, "the shown page peeks out", in: w)
      ctx.capture(w, "folders-closed-peek")

      // 6. ✓ asks first; Return marks its pages as done and removes it; one Undo brings everything back.
      let folderRow = try ctx.unwrap(E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w), "the folder's row")
      await E2EInput.hover(to: NSPoint(x: folderRow.midX, y: folderRow.midY), in: w)
      try await ctx.waitUntil("✓ on hover", timeout: 2) { E2EViewFrames.frame("folderRow.done.\(folder.id.uuidString)", in: w) != nil }
      let done = try ctx.unwrap(E2EViewFrames.frame("folderRow.done.\(folder.id.uuidString)", in: w), "✓")
      await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("asked first", timeout: 2) { d.e2ePresentedModalIDs().contains("confirm.Mark 3 pages as done?") }
      ctx.expectEqual(FolderLayout.pages(in: folder).count, 3, "nothing closed before the answer")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("its pages done, the folder gone", timeout: 3) { workspace.folders.isEmpty && ctx.order(d, t.ws) == [t["a"]] }
      await d.e2eUndo()
      try await ctx.waitUntil("one Undo brings them back", timeout: 3) { workspace.folders == [folder] && FolderLayout.pages(in: folder).count == 3 }
      ctx.checkTree(d, "after a folder's pages were done and undone")
    }

    // Only a page opened from a page in a folder goes in it; Lazy Search's (its key), a shortcut's or
    // an extension's open outside, as normal pages.
    s.test("folders: a page opened from Lazy Search by its key while a page in a folder is shown opens below the folder, not in it",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Folder opens", tree: [("a", []), ("b", []), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group([pages[0], pages[1]]) else { try ctx.fail("a folder") }
      folder.name = "Work"
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil }

      // The folder's first page shown, Lazy Search by its key, an address typed, Return.
      try await ctx.clickRow(d, w, t.order[0])
      try await ctx.waitUntil("a shown", timeout: 3) { workspace.primaryTab === pages[0] }
      let key = try ctx.unwrap(commands.env.shortcuts.shortcuts(for: .lazySearch).first, "Lazy Search's key")
      w.makeFirstResponder(nil)
      await LagInput.press(key, in: w)
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { commands.currentLazySearchModel != nil }
      try await ctx.waitUntil("its field has the keys", timeout: 3) { NSApp.keyWindow?.firstResponder is NSTextView }
      let url = try ctx.fixture("/tab", ["n": "searched-\(UUID().uuidString.prefix(8))"])
      await E2EInput.type(url.absoluteString, in: w)
      try await ctx.waitUntil("typed", timeout: 3) { commands.currentLazySearchModel?.searchText == url.absoluteString }
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("the address opens as a page", timeout: 5) { workspace.tabs.contains { $0.url == url } }
      let opened = try ctx.unwrap(workspace.tabs.first { $0.url == url }, "the new page")
      ctx.expect(opened.parent == nil, "a page, not a subpage")
      ctx.expect(FolderLayout.folder(of: opened) == nil, "outside the folder")
      @MainActor func shown() -> [String] { FolderLayout.entries(of: workspace).map { $0.folder?.name ?? ($0.families.first?.root.id.uuidString ?? "?") } }
      ctx.expectEqual(shown(), ["Work", opened.id.uuidString, t.order[2]], "right below the folder")
      ctx.expectEqual(FolderLayout.pages(in: folder).map(\.id), [pages[0].id, pages[1].id], "the folder keeps only its pages")
      try await ctx.waitUntil("its row under the folder", timeout: 3) { d.e2eSidebarRowFrame(tabID: opened.id.uuidString) != nil }
      try await self.windowAtRest(ctx, "its row under the folder", in: w)
      ctx.capture(w, "folders-lazy-search-opens-below")
    }

    // What a New Page's bar opens loads in that New Page, where it sits: one made by a folder's menu (New Page in
    // Folder), one dragged down the list, one in a pinned folder (whose first address is its pinned one). Before, the
    // bar made a new page first under the button and the New Page went, so the page left where the New Page was.
    s.test("folders: an address entered on a New Page in Folder's bar, or on a New Page dragged down the list, in a pinned folder or in the Side Page, opens in that New Page where it sits",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Folder New Page", tree: [("a", []), ("b", []), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      @MainActor func shown() -> [String] {
        FolderLayout.entries(of: workspace).map { $0.folder?.name ?? ($0.families.first?.root.id.uuidString ?? "?") }
      }
      // The New Page shown, its bar up: an address entered (what Return does on its row). The page it opened.
      @MainActor func enterAddress(_ name: String, side: Bool = false) async throws -> BrowserTab {
        try await ctx.waitUntil("its bar open", timeout: 3) { commands.currentLazySearchModel != nil }
        let url = try ctx.fixture("/tab", ["n": "\(name)-\(UUID().uuidString.prefix(8))"])
        let model = try ctx.unwrap(commands.currentLazySearchModel, "the bar's model")
        model.searchText = url.absoluteString
        try await ctx.waitUntil("its address row first", timeout: 3) {
          if case .goTo? = commands.currentLazySearchModel?.selectedOption?.action { return true } else { return false }
        }
        model.perform(try ctx.unwrap(model.selectedOption, "the address row"))
        try await ctx.waitUntil("the address opens", timeout: 5) { workspace.tabs.contains { $0.url == url } }
        let opened = try ctx.unwrap(workspace.tabs.first { $0.url == url }, "the page")
        ctx.expect((side ? workspace.secondaryTab : workspace.primaryTab) === opened, "shown")
        try await ctx.waitUntil("its row", timeout: 3) { d.e2eSidebarRowFrame(tabID: opened.id.uuidString) != nil }
        return opened
      }

      // 1. Turn into Folder on the first page; the folder's menu: New Page in Folder. Its New Page shows in the folder.
      guard case .folder(let folder)? = app.actions.group([pages[0]]) else { try ctx.fail("a folder") }
      folder.name = "Work"
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil }
      let row = try ctx.unwrap(E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w), "the folder's row")
      let menu = try ctx.unwrap(Self.contextMenu(at: NSPoint(x: row.midX, y: row.midY), in: w), "the folder's menu")
      menu.performActionForItem(at: try ctx.unwrap(menu.items.firstIndex { $0.title == "New Page in Folder" }, "New Page in Folder"))
      try await ctx.waitUntil("its New Page shown in the folder", timeout: 3) {
        workspace.primaryTab.map { $0.isFreshNewPage && FolderLayout.folder(of: $0) === folder } == true
      }
      let inFolder = try ctx.unwrap(workspace.primaryTab, "the New Page")
      try await ctx.waitUntil("its row in the folder", timeout: 3) { d.e2eSidebarRowFrame(tabID: inFolder.id.uuidString) != nil }
      try await self.windowAtRest(ctx, "its row in the folder", in: w)
      ctx.capture(w, "folders-new-page-in-folder-before-address")
      let first = try await enterAddress("in-folder")
      ctx.expect(first === inFolder, "loaded in the New Page itself")
      ctx.expect(FolderLayout.folder(of: first) === folder, "in the folder")
      ctx.expectEqual(FolderLayout.pages(in: folder).map(\.id), [pages[0].id, first.id], "after the folder's page, where its New Page was")
      ctx.expectEqual(shown(), ["Work", t.order[1], t.order[2]], "nothing new outside the folder")
      try await self.windowAtRest(ctx, "the address loaded in the folder", in: w)
      ctx.capture(w, "folders-new-page-in-folder-after-address")

      // 2. A New Page dragged down the list, below b: what its bar opens stays there.
      let dragged = try ctx.unwrap(app.actions.newPage(inSide: false, openCommandBar: false), "a New Page")
      app.actions.moveTab(dragged, relativeTo: pages[1], isAbove: false)
      ctx.expectEqual(shown(), ["Work", t.order[1], dragged.id.uuidString, t.order[2]], "the New Page below b")
      app.openCommandBar?(CommandBarRequest(mode: .newPage(inSide: false)))
      try await ctx.waitUntil("its row below b", timeout: 3) { d.e2eSidebarRowFrame(tabID: dragged.id.uuidString) != nil }
      try await self.windowAtRest(ctx, "its row below b", in: w)
      ctx.capture(w, "folders-new-page-dragged-down-before-address")
      let second = try await enterAddress("dragged-down")
      ctx.expect(second === dragged, "loaded in the New Page itself")
      ctx.expectEqual(shown(), ["Work", t.order[1], second.id.uuidString, t.order[2]], "where the New Page was, below b")
      try await self.windowAtRest(ctx, "the address loaded below b", in: w)
      ctx.capture(w, "folders-new-page-dragged-down-after-address")

      // 3. A pinned folder's New Page: unpinned while it's a New Page, it takes the folder's pin with its first address,
      // its pinned one, in the folder.
      guard case .folder(let pinned)? = app.actions.group([pages[2]]) else { try ctx.fail("a second folder") }
      pinned.name = "Kept"
      app.actions.setPinned(true, for: pinned)
      ctx.expect(pinned.isPinned, "pinned")
      let fresh = try ctx.unwrap(app.actions.newPage(in: pinned), "its New Page")
      ctx.expect(!fresh.pinned, "not pinned while it's a New Page")
      let third = try await enterAddress("pinned")
      ctx.expect(third === fresh, "loaded in the New Page itself")
      ctx.expect(FolderLayout.folder(of: third) === pinned, "in the pinned folder")
      ctx.expect(third.pinned, "still pinned")
      ctx.expectEqual(third.pinnedURL, third.url, "its first address is its pinned one")
      try await self.windowAtRest(ctx, "the address loaded in the pinned folder", in: w)
      ctx.capture(w, "folders-new-page-pinned-folder-after-address")

      // 4. New Side Page (⇧⌘T's action), an address entered on its bar: the Side pane goes from the New Page to the page,
      // with no other Side page made.
      let sideNew = try ctx.unwrap(app.actions.newPage(inSide: true), "a Side New Page")
      try await ctx.waitUntil("the Side New Page shown", timeout: 3) { app.displayedSecondaryTab === sideNew }
      let sidePages = workspace.secondaryTabs.count
      let fourth = try await enterAddress("side", side: true)
      ctx.expect(fourth === sideNew, "loaded in the Side New Page itself")
      ctx.expectEqual(workspace.secondaryTabs.count, sidePages, "no other Side page")
      let panel = app.rightPanel
      try await ctx.waitUntil("the Side pane shows the page", timeout: 10) {
        panel.showing && panel.sideViewType == .sideWebView && app.displayedSecondaryTab === fourth
          && d.e2eBrowser(tabID: fourth.id.uuidString)?.view.window === w
      }
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: fourth.id.uuidString), "the Side page's browser")
      try await ctx.waitUntil("the Side page loaded", timeout: 20) {
        !sideBrowser.state.isLoading && sideBrowser.state.url?.path == "/tab"
      }
      try await self.windowAtRest(ctx, "the Side page loaded", in: w)
      ctx.capture(w, "folders-new-page-side-after-address")
    }

    s.test("folders: a folder in a folder is a divider; a page dragged onto a closed divider or its peeking page goes under it; ⇧-click picks a range",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Dividers", tree: [("a", []), ("b", []), ("c", []), ("d", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }

      // ⇧-click: from the page picked last to this one, as the list shows them.
      try await ctx.clickRow(d, w, t.order[0])
      let third = try ctx.unwrap(await ctx.rowFrame(d, t.order[2]), "third row")
      await E2EInput.click(at: NSPoint(x: third.minX + min(70, third.width / 3), y: third.midY), in: w, modifiers: .shift)
      try await ctx.waitUntil("a range picked", timeout: 2) { workspace.liveState.selection.count == 3 }
      ctx.expectEqual(workspace.liveState.selection.map(\.id.uuidString), Array(t.order.prefix(3)), "the first three, in order")

      // Grouped: a folder; grouped again inside it: a divider (one level of folders).
      guard case .folder(let folder)? = app.actions.group(workspace.liveState.selection) else { try ctx.fail("a folder") }
      guard case .divider(let divider)? = app.actions.group([pages[2]]) else { try ctx.fail("a divider in it") }
      ctx.expectEqual(folder.dividers, [divider], "grouped inside the folder: a divider there")
      try await ctx.waitUntil("the divider's row", timeout: 3) { E2EViewFrames.frame("dividerRow.\(divider.id.uuidString)", in: w) != nil }
      try await self.windowAtRest(ctx, "the divider's row", in: w)
      ctx.capture(w, "folders-divider")

      // A closed divider takes a page dropped on it, at its end: the page shows there while it's dragged, as in any slot.
      app.actions.toggleCollapse(divider)
      try await ctx.waitUntil("its page hidden", timeout: 2) { d.e2eSidebarRowFrame(tabID: t.order[2]) == nil }
      // Its lower half: the upper half is right above the divider, loose in the folder (`TabDragSession.updateOverDivider`),
      // and the row's middle is where the gap opening under the drag leaves it either side.
      let r = try await ctx.dragOnto(d, w, t.order[3], tagged: "dividerRow.\(divider.id.uuidString)", fromTop: 0.75, lighting: nil)
      try await ctx.waitUntil("d under the divider", timeout: 3) { FolderLayout.divider(of: pages[3]) === divider }
      ctx.expectEqual(FolderLayout.pages(under: divider).map(\.id), [pages[2].id, pages[3].id], "at its end")
      ctx.expect(divider.isCollapsed, "it stays closed")
      await ctx.afterDrop(d, r, "onto a closed divider", persisted: true)

      // Its page shown peeks out under it, and stands for it: a page dragged onto it goes under the divider too. On the
      // row's lower part: over its middle a drop pairs the page with that row's (`TabDragSession.updateAttach`).
      app.actions.goToTab(pages[3])
      try await ctx.waitUntil("the shown page peeks out", timeout: 2) { d.e2eSidebarRowFrame(tabID: t.order[3]) != nil }
      let peek = try await ctx.dragOnto(d, w, t.order[0], onto: { d.e2eSidebarRowFrame(tabID: t.order[3]) },
                                        label: "the closed divider's peeking page", fromTop: 0.8, lighting: nil)
      try await ctx.waitUntil("a under the divider", timeout: 3) { FolderLayout.divider(of: pages[0]) === divider }
      ctx.expectEqual(FolderLayout.pages(under: divider).map(\.id), [pages[2].id, pages[3].id, pages[0].id], "at its end")
      await ctx.afterDrop(d, peek, "onto a closed divider's peeking page", persisted: true)
    }

    s.test("folders: a folder dragged by its row moves with its pages; dropped between two pages of another folder it becomes a divider right there",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Folder drag", tree: [("a", []), ("b", []), ("c", []), ("e", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let o = t.order
      let pages = try o.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let first)? = app.actions.group([pages[0], pages[1]]) else { try ctx.fail("a folder") }
      guard case .folder(let second)? = app.actions.group([pages[2]]) else { try ctx.fail("another folder") }
      first.name = "First"
      second.name = "Second"
      @MainActor func shown() -> [String] { FolderLayout.entries(of: workspace).map { $0.folder?.name ?? ($0.families.first?.root.id.uuidString ?? "?") } }
      ctx.expectEqual(shown(), ["First", "Second", o[3]], "two folders, then a page")
      try await ctx.waitUntil("the folders' rows", timeout: 3) {
        E2EViewFrames.frame("folderRow.\(first.id.uuidString)", in: w) != nil && E2EViewFrames.frame("folderRow.\(second.id.uuidString)", in: w) != nil
      }

      // 1. By its row, below the last page: its pages move with it.
      try await ctx.dragFolder(d, w, first, onto: { d.e2eSidebarRowFrame(tabID: o[3]) }, fromTop: 0.8) {
        d.e2eDragProjection().map { $0.anchorTabID == o[3] && !$0.above } ?? false
      }
      try await ctx.waitUntil("the folder below the page", timeout: 3) { shown() == ["Second", o[3], "First"] }
      ctx.expectEqual(FolderLayout.pages(in: first).map(\.id), [pages[0].id, pages[1].id], "its pages with it, in order")
      ctx.checkTree(d, "after a folder was dragged")

      // 2. Between the other folder's two pages: one level of folders, so it's a
      // divider there, and its row shows there while it's dragged; the page under it stays loose.
      try await ctx.dragFolder(d, w, second, onto: { d.e2eSidebarRowFrame(tabID: o[1]) }, fromTop: 0.25) {
        d.e2eDragProjection().map { $0.anchorTabID == o[1] && $0.above } ?? false
      }
      try await ctx.waitUntil("a divider in the other folder", timeout: 3) { workspace.folders == [first] }
      ctx.expectEqual(first.dividers.map(\.name), ["Second"], "named after the folder")
      ctx.expectEqual(FolderLayout.pages(in: first).map(\.id), [pages[0].id, pages[2].id, pages[1].id], "right there")
      ctx.expectEqual(FolderLayout.divider(of: pages[2])?.name, "Second", "its page under it")
      ctx.expect(FolderLayout.divider(of: pages[1]) == nil, "not the page under it")
      try await self.windowAtRest(ctx, "the folder in the folder", in: w)
      ctx.capture(w, "folders-folder-into-folder")
      await d.e2eUndo()
      try await ctx.waitUntil("Undo makes it a folder again", timeout: 3) { Set(workspace.folders.map(\.name)) == ["First", "Second"] }
      ctx.checkTree(d, "after a folder became a divider and back")
    }

    // A folder goes to another workspace whole (`BrowserActions.moveFolder`): from its menu's "Move to", and dropped on
    // that workspace's tile. One Undo brings it back each time.
    s.test("folders: Move to on a folder's menu, then a folder dropped on a workspace's tile, moves it whole to that workspace; one Undo each",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let there = try await ctx.workspace(d, "Folder target", tree: [("o", [])])
      let target = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == there.ws }, "the target workspace")
      let t = try await ctx.workspace(d, "Folder move", tree: [("a", ["a1"]), ("b", []), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let a = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["a"] }, "a")
      let b = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["b"] }, "b")
      guard case .folder(let folder)? = app.actions.group([a, b]) else { try ctx.fail("a folder") }
      folder.name = "Trip"
      folder.icon = "🧭"
      // The page shown is the folder's, with a subpage: the page outside the folder takes its pane.
      app.actions.goToTab(a, userInitiated: false)
      let tag = "folderRow.\(folder.id.uuidString)"
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame(tag, in: w) != nil }
      let inFolder = [t["a"], t["a1"], t["b"]]
      @MainActor func arrived() -> Bool {
        folder.workspace === target && workspace.folders.isEmpty && ctx.order(d, t.ws) == [t["c"]]
          && FolderLayout.pages(in: folder).map(\.id.uuidString) == inFolder
      }
      @MainActor func back() -> Bool {
        folder.workspace === workspace && target.folders.isEmpty && ctx.order(d, t.ws) == inFolder + [t["c"]]
          && FolderLayout.pages(in: folder).map(\.id.uuidString) == inFolder
      }
      try await self.windowAtRest(ctx, "the folder before the move", in: w)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "folders-move-before")

      // 1. Its menu: "Move to" lists the workspace, then Create new workspace; picking it moves the folder there whole.
      let row = try ctx.unwrap(E2EViewFrames.frame(tag, in: w), "the folder's row")
      let menu = try ctx.unwrap(Self.contextMenu(at: NSPoint(x: row.midX, y: row.midY), in: w), "the folder's menu")
      let moveTo = try ctx.unwrap(menu.items.first { $0.title == "Move to" }?.submenu, "Move to")
      let titles = moveTo.items.map(\.title)
      ctx.expect(titles.contains(target.titleWithIcon()), "the target is offered", "\(titles)")
      ctx.expect(!titles.contains(workspace.titleWithIcon()), "not its own workspace", "\(titles)")
      ctx.expectEqual(titles.last, "Create new workspace", "then a new workspace")
      moveTo.performActionForItem(at: try ctx.unwrap(moveTo.items.firstIndex { $0.title == target.titleWithIcon() }, "the target's item"))
      try await ctx.waitUntil("the folder in the other workspace, whole", timeout: 3) { arrived() }
      ctx.expect(folder.name == "Trip" && folder.icon == "🧭", "its name and icon")
      ctx.expectEqual(app.library.currentWorkspace?.id.uuidString, t.ws, "you stay where you are")
      ctx.expectEqual(workspace.primaryTab?.id.uuidString, t["c"], "the page outside the folder is shown, not an empty pane")
      try await self.windowAtRest(ctx, "the folder moved away", in: w)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "folders-move-source-after")
      await d.e2eUndo()
      try await ctx.waitUntil("one Undo brings it back", timeout: 3) { back() }
      ctx.expect(workspace.primaryTab === a, "and shows the page that was shown")

      // 2. Dragged by its row and held on the box at the bottom left, the workspace row opens (as for a page); dropped on the
      //    other workspace's tile there, which lights, the folder goes there whole.
      try workspaceRowOn(ctx, app)
      let workspaceRow = try ctx.unwrap(app.workspaceRow, "the workspace row")
      try await ctx.waitUntil("the folder's row, the workspace row on", timeout: 3) { E2EViewFrames.frame(tag, in: w) != nil }
      try await self.windowAtRest(ctx, "the folder's row, the workspace row on", in: w)
      let folderRow = try ctx.unwrap(E2EViewFrames.frame(tag, in: w), "the folder's row")
      let icon = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "the box at the bottom left")
      let onIcon = NSPoint(x: icon.midX, y: icon.midY)
      let g = await E2EDragGesture.begin(at: NSPoint(x: folderRow.minX + folderRow.width * 0.6, y: folderRow.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.06)
      try await ctx.waitUntil("the folder's drag started", timeout: 3) { app.sidebar.tabDrag?.draggedFolder === folder }
      await g.move(to: onIcon, duration: 0.35)
      for _ in 0..<60 where !workspaceRow.isInteractive { await g.hover(0.025) }
      try ctx.require(workspaceRow.isInteractive, "the folder held on the box opens the workspace row")
      let tile = try ctx.unwrap((d as? E2EShellAdapter)?.e2eVisibleWorkspaceTileFrame(workspaceID: there.ws), "the target's tile in the row")
      await g.move(to: NSPoint(x: tile.midX, y: tile.midY), duration: 0.3)
      for _ in 0..<20 where app.sidebar.tabDrag?.hoveredTarget != .workspace(target.id) { await g.hover(0.05) }
      try ctx.require(app.sidebar.tabDrag?.hoveredTarget == .workspace(target.id), "the folder over the workspace's tile lights it",
                      "\(String(describing: app.sidebar.tabDrag?.hoveredTarget))")
      await g.release()
      try await ctx.waitUntil("dropped on the tile, the folder is there whole", timeout: 3) { arrived() }
      await d.e2eSelectWorkspace(id: there.ws)
      try await ctx.waitUntil("the target shown", timeout: 3) { E2EViewFrames.frame(tag, in: w) != nil }
      try await self.windowAtRest(ctx, "the target shown", in: w)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "folders-move-target-after")
      await d.e2eSelectWorkspace(id: t.ws)
      await d.e2eUndo()
      try await ctx.waitUntil("one Undo brings it back again", timeout: 3) { back() }
      ctx.checkTree(d, "after a folder moved to another workspace and back")
    }

    // The folder menu's "Move to" open on the real screen, light and dark (a system menu: no window capture takes it).
    // A real right-click opens the menu, the arrow keys walk to "Move to" and open it.
    s.test("folders look: a folder's Move to menu open on the real screen, light and dark", timeout: 120,
           requires: shell.union([.foreground, .captures])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      for title in ["Reading", "Work"] { _ = try await ctx.workspace(d, title, tree: [("o", [])]) }
      let t = try await ctx.workspace(d, "Weekend", tree: [("a", []), ("b", []), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try ["a", "b"].map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t[id] }, id) }
      guard case .folder(let folder)? = app.actions.group(pages) else { try ctx.fail("a folder") }
      folder.name = "Trip"
      folder.icon = "🧭"
      let tag = "folderRow.\(folder.id.uuidString)"
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame(tag, in: w) != nil }
      try await ctx.env.ensureForeground(w)
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real clicks needed") }
      let screen = try ctx.unwrap(w.screen ?? NSScreen.main, "the screen")
      let screenHeight = try ctx.unwrap(NSScreen.screens.first, "the main display").frame.maxY
      @MainActor func post(_ type: CGEventType, _ point: NSPoint) {
        let p = w.convertPoint(toScreen: point)
        E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: p.x, y: screenHeight - p.y),
                mouseButton: .right))
      }
      @MainActor func key(_ code: CGKeyCode) async {
        for down in [true, false] {
          E2ERealInput.post(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
          await ctx.sleep(0.03)  // a key's pace
        }
      }
      let open = OpenMenus()
      let began = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
        guard let menu = note.object as? NSMenu else { return }
        nonisolated(unsafe) let tracked = menu
        MainActor.assumeIsolated { open.menus.append(tracked) }
      }
      let ended = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
        guard let menu = note.object as? NSMenu else { return }
        nonisolated(unsafe) let tracked = menu
        MainActor.assumeIsolated { open.menus.removeAll { $0 === tracked } }
      }
      let saved = app.preferences.colorScheme
      ctx.onCleanup {
        NotificationCenter.default.removeObserver(began)
        NotificationCenter.default.removeObserver(ended)
        app.colorScheme = saved
      }
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        let row = try ctx.unwrap(E2EViewFrames.frame(tag, in: w), "the folder's row")
        let onRow = NSPoint(x: row.midX, y: row.midY)
        post(.mouseMoved, onRow)
        await ctx.sleep(0.2)  // the pointer rests on the row before the right-click
        post(.rightMouseDown, onRow)
        await ctx.sleep(0.05)  // the press held a moment, as a click is
        post(.rightMouseUp, onRow)
        try await ctx.waitUntil("the folder's menu opens (\(scheme.rawValue))", timeout: 3) { open.menus.count == 1 }
        let menu = try ctx.unwrap(open.menus.first, "the folder's menu")
        for _ in 0..<40 where menu.highlightedItem?.title != "Move to" {
          await key(125)
          await ctx.sleep(0.05)  // the menu tracks in its own loop: a key at a time
        }
        try ctx.require(menu.highlightedItem?.title == "Move to", "the arrow keys reach Move to",
                        menu.highlightedItem?.title ?? "nothing highlighted")
        // → opens it with its first row lit (a submenu sends no begin-tracking notice of its own).
        let moveTo = try ctx.unwrap(menu.highlightedItem?.submenu, "Move to's menu")
        await key(124)
        try await ctx.waitUntil("Move to opens", timeout: 3) { moveTo.highlightedItem != nil }
        let titles = moveTo.items.map(\.title)
        ctx.expect(titles.contains { $0.contains("Reading") } && titles.contains { $0.contains("Work") }
                     && titles.last == "Create new workspace",
                   "the workspaces, then Create new workspace", "\(titles)")
        await ctx.sleep(0.5)  // the menu's tracking loop draws it before the screen shot
        _ = ctx.captureScreen(screen, "folders-move-to-menu-\(scheme.rawValue)")
        menu.cancelTracking()
        try await ctx.waitUntil("the menu closes", timeout: 3) { open.menus.isEmpty }
      }
    }

    // A workspace without pages: its folders have no pages, and a folder's drag carried by its first page would never
    // start (`TabDragSession.draggingTab`).
    s.test("folders: in a workspace without pages, a folder dragged by its row onto Drop here to lock is locked; one Undo",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Empty folder lock", tree: [])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      ctx.expect(workspace.tabs.isEmpty, "no pages")
      let folder = try ctx.unwrap(app.actions.createFolder(in: workspace, name: "Empty"), "a folder")
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil }

      // Up onto "Drop here to lock" (the hairline's row where there's none, as on main: the drag never started).
      let lit = try await ctx.dragRowByHand(w, tagged: "folderRow.\(folder.id.uuidString)", onto: {
        E2EViewFrames.frame("sidebar.lockDropArea", in: w) ?? E2EViewFrames.frame("sidebar.workspaceActions", in: w)
      }, fromTop: 0.5, capture: "folders-empty-folder-over-drop-here-to-lock") {
        (d as? E2EShellAdapter)?.dragHoveredTarget() == "lockedSection"
      }
      try ctx.require(lit, "the folder over Drop here to lock lights it")
      try await ctx.waitUntil("the folder is locked", timeout: 3) { folder.isPinned }
      ctx.expect(PinnedSection.isShown(in: workspace), "above the hairline")
      try await self.windowAtRest(ctx, "the folder locked", in: w)
      ctx.capture(w, "folders-empty-folder-locked-by-drag")
      await d.e2eUndo()
      try await ctx.waitUntil("Undo unlocks it", timeout: 3) { !folder.isPinned }
    }

    // The only page of a closed folder, shown under it, is dragged out of it above or below as pages are: the row's top
    // and bottom are outside it.
    s.test("folders: a closed folder's only page dragged onto the top or the bottom of its row comes out above or below it; its middle keeps it in",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Closed folder page", tree: [("g", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let g = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["g"] }, "g")
      guard case .folder(let folder)? = app.actions.group([g]) else { try ctx.fail("a folder") }
      folder.name = "Folder"
      // Shown: a closed folder shows only the page in front, peeking out under its row.
      app.actions.goToTab(g, userInitiated: false)
      folder.isCollapsed = true
      let tag = "folderRow.\(folder.id.uuidString)"
      @MainActor func shown() -> [String] { FolderLayout.entries(of: workspace).map { $0.folder?.name ?? "g" } }
      try await ctx.waitUntil("the closed folder, its page peeking out", timeout: 3) {
        E2EViewFrames.frame(tag, in: w) != nil && d.e2eSidebarRowFrame(tabID: t["g"]) != nil && FolderLayout.folder(of: g) === folder
      }

      // 1. Its row's top: right above it, outside it.
      try await ctx.dragOnto(d, w, t["g"], onto: { E2EViewFrames.frame(tag, in: w) }, label: "the closed folder's row, top", fromTop: 0.15,
                             lighting: nil)
      try await ctx.waitUntil("g right above the folder", timeout: 3) { FolderLayout.folder(of: g) == nil && shown() == ["g", "Folder"] }
      try await self.windowAtRest(ctx, "g above the folder", in: w)
      ctx.capture(w, "folders-closed-folder-page-out-above")
      await d.e2eUndo()
      try await ctx.waitUntil("Undo puts it back in", timeout: 3) { FolderLayout.folder(of: g) === folder }

      // 2. Its row's bottom: right after it, outside it.
      try await ctx.dragOnto(d, w, t["g"], onto: { E2EViewFrames.frame(tag, in: w) }, label: "the closed folder's row, bottom", fromTop: 0.85,
                             lighting: nil)
      try await ctx.waitUntil("g right after the folder", timeout: 3) { FolderLayout.folder(of: g) == nil && shown() == ["Folder", "g"] }
      try await self.windowAtRest(ctx, "g after the folder", in: w)
      ctx.capture(w, "folders-closed-folder-page-out-below")
      await d.e2eUndo()
      try await ctx.waitUntil("Undo puts it back in", timeout: 3) { FolderLayout.folder(of: g) === folder }

      // 3. Its row's middle: into it, so it stays.
      try await ctx.dragOnto(d, w, t["g"], onto: { E2EViewFrames.frame(tag, in: w) }, label: "the closed folder's row, middle", fromTop: 0.5,
                             lighting: nil)
      _ = await ctx.poll(timeout: 0.5) { FolderLayout.folder(of: g) !== folder }
      ctx.expect(FolderLayout.folder(of: g) === folder, "still in the folder")
    }

    // As a subpage held left comes out from under its page, by position: a page held left past its folder card's indent
    // comes out of it, right after the folder, over the folder's own row too.
    s.test("folders: a page held left past its folder's indent comes out of it, right after the folder, closed or open",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Folder page left", tree: [("g", []), ("a", []), ("m", []), ("b", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      @MainActor func page(_ name: String) throws -> BrowserTab { try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t[name] }, name) }
      let g = try page("g"), a = try page("a"), m = try page("m"), b = try page("b")
      guard case .folder(let closed)? = app.actions.group([g]) else { try ctx.fail("a folder") }
      closed.name = "Closed"
      guard case .folder(let open)? = app.actions.group([a, m, b]) else { try ctx.fail("another folder") }
      open.name = "Open"
      app.actions.goToTab(g, userInitiated: false)
      closed.isCollapsed = true
      @MainActor func shown() -> [String] {
        FolderLayout.entries(of: workspace).map { $0.folder?.name ?? ($0.families.first.flatMap { f in t.byName.first { $0.value == f.root.id.uuidString }?.key } ?? "?") }
      }
      // The rows as the folders made them (window coordinates: under is lower): g peeking out under the closed folder's
      // row, then the open folder's row and its pages.
      try await ctx.waitUntil("g peeking out under the closed folder, the open one's pages under it", timeout: 3) {
        guard let closedRow = E2EViewFrames.frame("folderRow.\(closed.id.uuidString)", in: w),
              let openRow = E2EViewFrames.frame("folderRow.\(open.id.uuidString)", in: w),
              let gRow = d.e2eSidebarRowFrame(tabID: t["g"]), let aRow = d.e2eSidebarRowFrame(tabID: t["a"]),
              let mRow = d.e2eSidebarRowFrame(tabID: t["m"]) else { return false }
        return gRow.maxY <= closedRow.minY + 1 && openRow.maxY <= gRow.minY + 1 && aRow.maxY <= openRow.minY + 1
          && mRow.maxY <= aRow.minY + 1
      }

      /// Picks `id`'s row up 60 % across and starts the drag sideways (left, so it's never indented by it). The drag's own
      /// rows come in above as it starts, moving the rows down under the pointer, and the dragged row follows the pointer:
      /// so the pointer goes onto a row that stays (`reference`, at `fromTop` of it) in small steps, then left past the
      /// folder card's indent on that row until the page is out of its folder, and lets go.
      @MainActor func holdLeft(_ id: String, onto reference: @MainActor () -> NSRect?, fromTop: CGFloat,
                               capture name: String?) async throws -> Bool {
        try await ctx.env.ensureForeground(w)
        let row = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: id), "the row")
        let start = NSPoint(x: row.minX + row.width * 0.6 - 12, y: row.midY)
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: start.x + 12, y: start.y), in: w)
        await gesture.move(to: start, duration: 0.1)
        await ctx.sleep(0.35)  // held still so the drag picks the row up
        @MainActor func refY() -> CGFloat { reference().map { $0.maxY - $0.height * fromTop } ?? start.y }
        for _ in 1...4 {
          await gesture.move(to: NSPoint(x: start.x, y: refY()), duration: 0.05)
          await gesture.hover(0.1)
        }
        var out = false
        for attempt in 0..<6 {
          await gesture.move(to: NSPoint(x: row.minX + 10, y: refY()), duration: attempt == 0 ? 0.3 : 0.08)
          await gesture.hover(0.1)
          if app.sidebar.tabDrag?.leavesFolder == true { out = true; break }
        }
        if let name {
          _ = await ctx.poll(timeout: 0.3) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
          ctx.capture(w, name)
        }
        await gesture.release()
        await E2EInput.settle(0.3)
        return out
      }

      // 1. The closed folder's only page, the pointer on the folder's row (into it), held left: right after the folder.
      var out = try await holdLeft(t["g"], onto: { E2EViewFrames.frame("folderRow.\(closed.id.uuidString)", in: w) }, fromTop: 0.5,
                                   capture: "folders-closed-folder-page-held-left")
      try ctx.require(out, "g held left comes out of the closed folder")
      try await ctx.waitUntil("g right after the closed folder", timeout: 3) { FolderLayout.folder(of: g) == nil && shown() == ["Closed", "g", "Open"] }

      // 2. The open folder's middle page, the pointer on the page above it (where it is), held left: right after the
      //    whole folder.
      out = try await holdLeft(t["m"], onto: { d.e2eSidebarRowFrame(tabID: t["a"]) }, fromTop: 0.75, capture: "folders-open-folder-page-held-left")
      try ctx.require(out, "m held left comes out of the open folder")
      try await ctx.waitUntil("m right after the open folder", timeout: 3) {
        FolderLayout.folder(of: m) == nil && FolderLayout.folder(of: a) === open && FolderLayout.folder(of: b) === open
          && shown() == ["Closed", "g", "Open", "m"]
      }
    }

    // Held on a page's row or a folder's row, only that row shows where the page goes: the held row lights; the dragged
    // page's slot keeps its place, undrawn; let go on a folder's row, the page goes in at its end.
    s.test("folders: a page held on a page's row or a folder's row, open or closed, lights only that row; let go on a folder's, it goes in at its end",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Folder hold", tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", []), ("f", []),
                                                               ("g", ["g1"])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      @MainActor func page(_ name: String) throws -> BrowserTab { try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t[name] }, name) }
      let a = try page("a"), b = try page("b"), c = try page("c"), dd = try page("d"), e = try page("e"), f = try page("f")
      guard case .folder(let open)? = app.actions.group([c, dd]) else { try ctx.fail("the open folder") }
      open.name = "Open"
      guard case .folder(let closed)? = app.actions.group([e, f]) else { try ctx.fail("the closed folder") }
      closed.name = "Closed"
      app.actions.goToTab(a, userInitiated: false)
      closed.isCollapsed = true
      @MainActor func folderRow(_ folder: PageFolder) -> NSRect? { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) }
      try await ctx.waitUntil("the rows", timeout: 3) {
        d.e2eSidebarRowFrame(tabID: t["a"]) != nil && d.e2eSidebarRowFrame(tabID: t["b"]) != nil && folderRow(open) != nil
          && folderRow(closed) != nil && d.e2eSidebarRowFrame(tabID: t["e"]) == nil
      }
      /// The dragged page's own row in the list (its slot).
      @MainActor func slotRow(_ tab: BrowserTab) -> TabRow? {
        var found: TabRow?
        @MainActor func walk(_ view: NSView) {
          if found == nil, let row = view as? TabRow, !row.isPreview, row.window === w, row.tab === tab { found = row }
          for sub in view.subviews where found == nil { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return found
      }
      /// Onto `target`'s middle in small steps (the rows the drag brings move it), then held there until `lit`.
      @MainActor func hold(_ g: E2EDragGesture, onto target: @MainActor () -> NSRect?, until lit: @MainActor () -> Bool) async -> Bool {
        @MainActor func mid() -> NSPoint? { target().map { NSPoint(x: $0.minX + $0.width * 0.4, y: $0.midY) } }
        for _ in 1...4 {
          if let p = mid() { await g.move(to: p, duration: 0.05) }
          await g.hover(0.03)
        }
        for _ in 0..<20 where !lit() {
          if let p = mid() { await g.move(to: NSPoint(x: p.x + 1, y: p.y), duration: 0.02) }
          await g.hover(0.08)
        }
        return lit()
      }
      @MainActor func pickUp(_ id: String) async throws -> E2EDragGesture {
        try await ctx.env.ensureForeground(w)
        let row = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: id), "the row")
        let g = await E2EDragGesture.begin(at: NSPoint(x: row.minX + row.width * 0.4, y: row.midY), in: w)
        await g.move(to: NSPoint(x: row.minX + row.width * 0.4 + 12, y: row.midY + 2), duration: 0.1)
        await ctx.sleep(0.35)  // held still so the drag picks the row up
        return g
      }

      // 1. b held on a's row: a's row lit as the folder they'd make, b's slot kept but undrawn.
      var g = try await pickUp(t["b"])
      var lit = await hold(g, onto: { d.e2eSidebarRowFrame(tabID: t["a"]) }) { app.sidebar.tabDrag?.attachTarget === a }
      try ctx.require(lit, "a's row lights")
      try await ctx.waitUntil("only a's row shows: b's slot undrawn", timeout: 2) {
        E2EViewFrames.frame("tabRow.attachTarget.\(a.id.uuidString)", in: w) != nil && slotRow(b)?.slotOutlineDrawnForTesting == false
      }
      _ = await ctx.poll(timeout: 0.2) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
      ctx.capture(w, "folders-hold-page-row")

      // 2. On to the open folder's row, held: that row lit instead, b's slot still undrawn; let go, b at its end.
      lit = await hold(g, onto: { folderRow(open) }) { app.sidebar.tabDrag?.folderTarget === open }
      try ctx.require(lit, "the open folder's row lights")
      try await ctx.waitUntil("only the open folder's row shows", timeout: 2) {
        E2EViewFrames.frame("folderRow.holdTarget.\(open.id.uuidString)", in: w) != nil
          && E2EViewFrames.frame("tabRow.attachTarget.\(a.id.uuidString)", in: w) == nil
          && slotRow(b)?.slotOutlineDrawnForTesting == false
      }
      _ = await ctx.poll(timeout: 0.2) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
      ctx.capture(w, "folders-hold-open-folder")
      await g.release()
      try await ctx.waitUntil("b at the open folder's end", timeout: 3) { FolderLayout.pages(in: open) == [c, dd, b] }
      await E2EInput.settle(0.3)

      // 3. a held on the closed folder's row: lit; let go, a at its end, the folder still closed.
      g = try await pickUp(t["a"])
      lit = await hold(g, onto: { folderRow(closed) }) { app.sidebar.tabDrag?.folderTarget === closed }
      try ctx.require(lit, "the closed folder's row lights")
      try await ctx.waitUntil("only the closed folder's row shows", timeout: 2) {
        E2EViewFrames.frame("folderRow.holdTarget.\(closed.id.uuidString)", in: w) != nil && slotRow(a)?.slotOutlineDrawnForTesting == false
      }
      _ = await ctx.poll(timeout: 0.2) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
      ctx.capture(w, "folders-hold-closed-folder")
      await g.release()
      try await ctx.waitUntil("a at the closed folder's end", timeout: 3) { FolderLayout.pages(in: closed) == [e, f, a] }
      ctx.expect(closed.isCollapsed, "the closed folder stays closed")
      await E2EInput.settle(0.3)

      // 4. A subpage held on the open folder's row: its slot's dots go with the slot, not left drawn where it was.
      let g1 = try page("g1")
      g = try await pickUp(t["g1"])
      lit = await hold(g, onto: { folderRow(open) }) { app.sidebar.tabDrag?.folderTarget === open }
      try ctx.require(lit, "the open folder's row lights for g1")
      _ = await ctx.poll(timeout: 0.2) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
      ctx.capture(w, "folders-hold-subpage-dots")
      ctx.expect(slotRow(g1)?.slotOutlineDrawnForTesting == false && slotRow(g1)?.subpageDotsDrawnForTesting == false,
                 "held: g1's slot and its dots undrawn")
      await g.release()
      try await ctx.waitUntil("g1 at the open folder's end", timeout: 3) { FolderLayout.folder(of: g1) === open }
      await E2EInput.settle(0.3)
    }

    // A folder without pages goes to the same places as one with pages, its row shown where it lands; across the
    // hairline it takes that side's lock.
    s.test("folders: a folder without pages dragged by its row lands where its row shows: above a page, across the hairline, back on New Page",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Empty folder reorder", tree: [("l", []), ("a", []), ("b", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let l = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["l"] }, "l")
      app.actions.togglePin(l, notify: false)
      let folder = try ctx.unwrap(app.actions.createFolder(in: workspace, name: "Empty"), "a folder")
      @MainActor func shown() -> [String] {
        FolderLayout.entries(of: workspace).map { $0.folder?.name ?? ($0.families.first.flatMap { f in t.byName.first { $0.value == f.root.id.uuidString }?.key } ?? "?") }
      }
      try await ctx.waitUntil("the folder's row, last", timeout: 3) {
        E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil && shown() == ["l", "a", "b", "Empty"]
      }
      let tag = "folderRow.\(folder.id.uuidString)"
      @MainActor func slot(above page: String) -> Bool {
        d.e2eDragProjection().map { $0.anchorTabID == t[page] && $0.above } ?? false
      }

      // 1. Onto a's upper half: right above it, under the hairline.
      var shows = try await ctx.dragRowByHand(w, tagged: tag, onto: { d.e2eSidebarRowFrame(tabID: t["a"]) }, fromTop: 0.25,
                                              capture: "folders-empty-folder-over-a-slot") { slot(above: "a") }
      try ctx.require(shows, "its row shows right above a")
      try await ctx.waitUntil("it lands above a", timeout: 3) { shown() == ["l", "Empty", "a", "b"] }
      ctx.expect(!folder.isPinned, "still unlocked")

      // 2. Onto l's lower half: under the last pinned page, above the hairline, pinned.
      shows = try await ctx.dragRowByHand(w, tagged: tag, onto: { d.e2eSidebarRowFrame(tabID: t["l"]) }, fromTop: 0.75,
                                          capture: nil) { slot(above: "a") && (d as? E2EShellAdapter)?.dragHoveredTarget() == nil }
      try ctx.require(shows, "its row shows under l")
      try await ctx.waitUntil("it's locked, under l", timeout: 3) { folder.isPinned && shown() == ["l", "Empty", "a", "b"] }
      try await self.windowAtRest(ctx, "locked under l", in: w)
      ctx.capture(w, "folders-empty-folder-locked-under-l")

      // 3. Onto New Page: first under the hairline, unpinned.
      shows = try await ctx.dragRowByHand(w, tagged: tag, onto: { Self.newPageFrame(in: w) }, fromTop: 0.5,
                                          capture: nil) { (d as? E2EShellAdapter)?.dragHoveredTarget() == "createPage" }
      try ctx.require(shows, "New Page lights")
      try await ctx.waitUntil("it's unlocked, first under the hairline", timeout: 3) { !folder.isPinned && shown() == ["l", "Empty", "a", "b"] }
      ctx.checkTree(d, "after an empty folder's drags")
    }

    // A folder emptied by Take Out of Folder shows where its page was, the page right under it. That page dragged: the
    // folder stays put (going with the page, under the slot, it would move the rows under a still pointer and flip the
    // slot between two places), and the page lands where it showed. With `DEW_E2E_RECORD_VIDEO=1` it records the
    // drags' frames (`emptied-folder-drag/`, `frames.ffconcat` for ffmpeg).
    s.test("folders: a page taken out of its folder, dragged over the next page's top or bottom half, keeps its slot while the pointer stays there, the emptied folder where it is; released, it lands where it showed",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let t = try await ctx.workspace(d, "Emptied folder", tree: [("w", []), ("p", []), ("x", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let o = t.order
      let p = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == o[1] }, "p")
      guard case .folder(let folder)? = app.actions.group([p]) else { try ctx.fail("a folder") }
      folder.name = "F"
      app.actions.takeOutOfFolder([p])
      let names = [o[0]: "w", o[1]: "p", o[2]: "x", folder.id.uuidString: "F"]
      // Named, for the video (the fixture pages' titles are all the server's address).
      for (id, name) in names where id != folder.id.uuidString {
        if let page = workspace.tabs.first(where: { $0.id.uuidString == id }) { app.actions.renameTab(page, as: name) }
      }
      @MainActor func shown() -> [String] { FolderLayout.entries(of: workspace).map { $0.folder?.name ?? names[$0.families.first?.root.id.uuidString ?? ""] ?? "?" } }
      /// Main's pages and folders as the list's rows show them (during a drag, the dragged page at its slot).
      @MainActor func rows() -> [String] {
        list.rows.compactMap { row in
          let parts = row.debugID.split(separator: ".")
          guard parts.count >= 2, parts[0] == "tab" || parts[0] == "folder" else { return nil }
          return names[String(parts[1])]
        }
      }
      ctx.expectEqual(shown(), ["w", "F", "p", "x"], "taken out: under its emptied folder")
      try await ctx.waitUntil("the rows", timeout: 3) {
        rows() == ["w", "F", "p", "x"] && E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil
      }
      try await self.windowAtRest(ctx, "the rows", in: w)
      try await ctx.env.ensureForeground(w)

      let wRow = try ctx.unwrap(await ctx.rowFrame(d, o[0]), "row w")
      let pRow = try ctx.unwrap(await ctx.rowFrame(d, o[1]), "row p")
      let xRow = try ctx.unwrap(await ctx.rowFrame(d, o[2]), "row x")
      let table = try ctx.unwrap(list.table, "the list's table")
      let column = (table.enclosingScrollView ?? table).convert((table.enclosingScrollView ?? table).bounds, to: nil)
      // The list from above w to well under x: a drag adds rows above them (Main's label, "Drop here to lock").
      let region = NSRect(x: column.minX, y: xRow.minY - 6 * xRow.height, width: column.width,
                          height: wRow.maxY + 2 * wRow.height - (xRow.minY - 6 * xRow.height)).intersection(column)
      // Recorded only when asked for (`DEW_E2E_RECORD_VIDEO=1` in `DEW_E2E_APP_ENV`, for a before/after pair).
      let frames = ctx.artifactDirectory.appendingPathComponent("emptied-folder-drag")
      let recorder = E2EVideoRecorder.isRequested ? E2EVideoRecorder(window: w, rect: region) : nil
      if E2EVideoRecorder.isRequested && recorder == nil { ctx.log("no video: window capture unavailable") }
      // A run that fails part way keeps what it recorded (nothing on a second call).
      ctx.onCleanup { _ = try? await recorder?.finish(to: frames) }

      /// The slot (or target) each time it changed.
      var timeline: [String] = []
      @MainActor func note() {
        let slot = d.e2eDragProjection().map { pr in
          pr.anchorTabID.map { "\(names[$0] ?? "?") \(pr.above ? "above" : "below")" } ?? ((d as? E2EShellAdapter)?.dragHoveredTarget() ?? "none")
        } ?? "no drag"
        if timeline.last != slot { timeline.append(slot) }
      }
      /// Holds the pointer at `point` for `seconds`, as a hand does: a point or two up and down, a move every 30 ms.
      /// Returns the slots it showed after the first 0.25 s.
      @MainActor func hold(_ g: E2EDragGesture, at point: NSPoint, for seconds: TimeInterval) async -> [String] {
        await g.move(to: point, duration: 0.3) { recorder?.pointer(at: $0); note() }
        let start = E2EInput.now
        var seen: [String] = []
        var i = 0
        while E2EInput.now - start < seconds {
          let jitter: CGFloat = [0, 1.5, 0, -1.5][i % 4]
          i += 1
          await g.move(to: NSPoint(x: point.x, y: point.y + jitter), duration: 0.03, hz: 60) { recorder?.pointer(at: $0); note() }
          if E2EInput.now - start > 0.25, let last = timeline.last, seen.last != last { seen.append(last) }
        }
        return seen
      }
      /// A drag of p, picked up at its row, ending with a release at `drop`; each point is read from x's row as it is
      /// then (the drag's rows move the list down, and x moves as p's slot does). Returns the rows shown just before the release.
      @MainActor func drag(holding points: [(String, (NSRect) -> NSPoint)], drop: (NSRect) -> NSPoint) async throws -> [String] {
        let from = try ctx.unwrap(await ctx.rowFrame(d, o[1]), "row p")
        let g = await E2EDragGesture.begin(at: NSPoint(x: from.minX + from.width * 0.3, y: from.midY), in: w)
        recorder?.pointer(at: g.position)
        await g.move(to: NSPoint(x: g.position.x + 10, y: g.position.y - 6), duration: 0.06) { recorder?.pointer(at: $0) }
        let started = await ctx.poll(timeout: 1.0, interval: 0.01) { d.e2eDragProjection() != nil }
        if !started { await g.release(); try ctx.fail("the drag of p didn't start") }
        await g.hover(0.3)
        @MainActor func x() throws -> NSRect { try ctx.unwrap(d.e2eSidebarRowFrame(tabID: o[2]), "row x while dragging") }
        for (label, point) in points {
          let seen = await hold(g, at: point(try x()), for: 1.5)
          ctx.log("\(label): \(seen.joined(separator: " → "))")
          ctx.expect(seen.count == 1, "\(label): one slot while the pointer stays there", seen.joined(separator: " → "))
        }
        _ = await hold(g, at: drop(try x()), for: 0.6)
        let before = rows()
        await g.release()
        recorder?.pointer(at: g.position)
        _ = await ctx.poll(timeout: 1.5, interval: 0.01) { d.e2eDragProjection() == nil }
        try await self.windowAtRest(ctx, "the drop settled", in: w)
        return before
      }

      // Window coordinates: a row's top is its maxY.
      let xTop = { (x: NSRect) in NSPoint(x: pRow.midX, y: x.maxY - x.height * 0.3) }
      let xBottom = { (x: NSRect) in NSPoint(x: pRow.midX, y: x.minY + x.height * 0.25) }
      // 1. Over x's top half, then its bottom half, then back to its top half, released there.
      let shownBefore = try await drag(holding: [("x's top half", xTop), ("x's bottom half", xBottom)], drop: xTop)
      ctx.log("timeline: \(timeline.joined(separator: " → "))")
      ctx.expectEqual(shownBefore, ["w", "F", "p", "x"], "over x's top half: p under the emptied folder, above x")
      try await ctx.waitUntil("dropped", timeout: 2) { rows() == shownBefore }
      ctx.expectEqual(shown(), shownBefore, "released: where it showed")

      // 2. Released over x's bottom half: under x, the emptied folder staying under w.
      timeline = []
      let shownBelow = try await drag(holding: [], drop: xBottom)
      ctx.log("timeline: \(timeline.joined(separator: " → "))")
      ctx.expectEqual(shownBelow, ["w", "F", "x", "p"], "over x's bottom half: p under x, the folder where it was")
      try await ctx.waitUntil("dropped", timeout: 2) { rows() == shownBelow }
      ctx.expectEqual(shown(), shownBelow, "released: where it showed")
      ctx.expect(FolderLayout.pages(in: folder).isEmpty, "the folder still empty")

      if let recorder {
        let count = try await recorder.finish(to: frames)
        ctx.log("video: \(count) frames in emptied-folder-drag/")
      }
      ctx.checkTree(d, "after the emptied folder's page was dragged")
    }

    s.test("folders: a divider dragged by its row moves with its pages, right where it's dropped, taking none; out of its folder it becomes a folder",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Divider drag", tree: [("a", []), ("b", []), ("c", []), ("e", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let o = t.order
      let pages = try o.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group([pages[0], pages[1], pages[2]]) else { try ctx.fail("a folder") }
      let divider = try ctx.unwrap(app.actions.createDivider(with: [pages[2]], in: folder), "a divider")
      divider.name = "Later"
      try await ctx.waitUntil("the divider's row", timeout: 3) { E2EViewFrames.frame("dividerRow.\(divider.id.uuidString)", in: w) != nil }

      // 1. By its row, between the folder's two pages: right there, with its page; the page under it stays loose
      // (a divider doesn't take the pages under it).
      try await ctx.dragRow(d, w, tagged: "dividerRow.\(divider.id.uuidString)", onto: { d.e2eSidebarRowFrame(tabID: o[1]) },
                            fromTop: 0.25) {
        d.e2eDragProjection().map { $0.anchorTabID == o[1] && $0.above } ?? false
      }
      try await ctx.waitUntil("the divider between the two pages", timeout: 3) {
        FolderLayout.pages(in: folder).map(\.id) == [pages[0].id, pages[2].id, pages[1].id]
      }
      ctx.expectEqual(FolderLayout.pages(under: divider).map(\.id), [pages[2].id], "only its own page")
      ctx.expect(FolderLayout.divider(of: pages[1]) == nil, "b stays loose")
      try await self.windowAtRest(ctx, "the divider moved", in: w)
      ctx.capture(w, "folders-divider-moved")
      ctx.checkTree(d, "after a divider was dragged")

      // 2. Out of its folder, below the last page: one level of folders, so it's a folder there, named after it.
      try await ctx.dragRow(d, w, tagged: "dividerRow.\(divider.id.uuidString)", onto: { d.e2eSidebarRowFrame(tabID: o[3]) },
                            fromTop: 0.8) {
        d.e2eDragProjection().map { $0.anchorTabID == o[3] && !$0.above } ?? false
      }
      try await ctx.waitUntil("a folder of its own", timeout: 3) { workspace.folders.count == 2 }
      let made = try ctx.unwrap(workspace.folders.first { $0 !== folder }, "the new folder")
      ctx.expectEqual(made.name, "Later", "named after the divider")
      ctx.expectEqual(FolderLayout.pages(in: made).map(\.id), [pages[2].id], "with its page")
      ctx.expect(folder.dividers.isEmpty, "gone from the folder")
      ctx.expectEqual(ctx.order(d, t.ws), [o[0], o[1], o[3], o[2]], "below the last page")
      try await self.windowAtRest(ctx, "the divider made a folder", in: w)
      ctx.capture(w, "folders-divider-to-folder")
      await d.e2eUndo()
      try await ctx.waitUntil("Undo makes it a divider again", timeout: 3) { workspace.folders == [folder] && folder.dividers == [divider] }
      ctx.checkTree(d, "after a divider became a folder and back")
    }

    // A divider's faint box, and the dashed drop outline while a page or a divider is dragged in a
    // folder; a divider moved above another takes none of its pages.
    s.test("folders: a divider's box, and the drop outline while dragging in a folder", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Divider looks", tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", []), ("f", []), ("g", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let o = t.order
      let pages = try o.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      // Names to tell them apart in the screenshots.
      for (page, name) in zip(pages, ["Inbox", "Article", "Paper", "Notes", "Spec", "Trip ideas", "Calendar"]) { page.overriddenTitle = name }
      guard case .folder(let folder)? = app.actions.group(pages) else { try ctx.fail("a folder") }
      folder.name = "Work"
      let reading = try ctx.unwrap(app.actions.createDivider(with: [pages[1], pages[2]], in: folder), "Reading")
      reading.name = "Reading"
      let later = try ctx.unwrap(app.actions.createDivider(with: [pages[5]], in: folder), "Later")
      later.name = "Later"
      try await ctx.waitUntil("the dividers' rows", timeout: 3) {
        E2EViewFrames.frame("dividerRow.\(later.id.uuidString)", in: w) != nil
      }
      try await self.windowAtRest(ctx, "the dividers' rows", in: w)
      ctx.capture(w, "divider-box")

      // Found: the caret's hover box ran past the divider's pill and over its dashes. Like a page's caret, its box
      // sits inside the pill (the row less its inset above and below), a page action's slot: 25 pt wide, the pill less its
      // padding above and below tall (24 pt at Default spacing).
      // At rest a divider shows no caret (as a page's and a folder's); hovered, it fades in at the row's end.
      let caretTag = "dividerRow.caret.\(reading.id.uuidString)"
      let row = try ctx.unwrap(E2EViewFrames.frame("dividerRow.\(reading.id.uuidString)", in: w), "Reading's row")
      ctx.expect(E2EViewFrames.frame(caretTag, in: w) == nil, "at rest, a divider shows no caret")
      await E2EInput.hover(to: NSPoint(x: row.maxX - FolderMetrics.cardInset - Metrics.tabPadding - Metrics.leftIconWidth / 2, y: row.midY), in: w)
      try await ctx.waitUntil("the divider's caret on hover", timeout: 2) { E2EViewFrames.frame(caretTag, in: w) != nil }
      try await self.windowAtRest(ctx, "the divider's caret on hover", in: w)
      let caret = try ctx.unwrap(E2EViewFrames.frame(caretTag, in: w), "Reading's caret")
      let pill = row.insetBy(dx: 0, dy: RowSize.pillInset)
      let caretHeight = RowSize.pill - 2 * RowSize.pillPadding
      ctx.expect(pill.contains(caret), "the caret's box stays inside the divider's pill", "\(caret) in \(pill)")
      ctx.expect(abs(caret.width - Metrics.leftIconWidth) < 0.5 && abs(caret.height - caretHeight) < 0.5,
                 "the caret's box is a page caret's", "\(caret.size), expected 25 × \(caretHeight)")
      // Hovered, a divider shows a folder row's ⋯ between its dashes and its caret.
      let optionsTag = "dividerRow.options.\(reading.id.uuidString)"
      try await ctx.waitUntil("the divider's ⋯ on hover", timeout: 2) { E2EViewFrames.frame(optionsTag, in: w) != nil }
      try await self.windowAtRest(ctx, "the divider's ⋯ on hover", in: w)
      let options = try ctx.unwrap(E2EViewFrames.frame(optionsTag, in: w), "Reading's ⋯")
      let caretNow = try ctx.unwrap(E2EViewFrames.frame(caretTag, in: w), "Reading's caret")
      ctx.expect(pill.contains(options) && options.maxX <= caretNow.minX + 0.5, "the ⋯ sits in the pill, before the caret",
                 "\(options) and \(caretNow)")
      ctx.expect(abs(options.width - Metrics.leftIconWidth) < 0.5, "the ⋯ keeps a page action's 25 pt", "\(options.size)")
      ctx.capture(w, "divider-caret-hovered")
      // The folder's caret too: a page caret's box, level with the folder's icon, not the pill's full height. At
      // rest the icon shows; hovered, the caret takes its place, as a page's favicon turns into its caret.
      let folderIcon = try ctx.unwrap(E2EViewFrames.frame("folderRow.icon.\(folder.id.uuidString)", in: w), "Work's icon")
      await E2EInput.hover(to: NSPoint(x: folderIcon.midX, y: folderIcon.midY), in: w)
      _ = await ctx.poll(timeout: 0.4) { E2EViewFrames.frame("folderRow.caret.\(folder.id.uuidString)", in: w) != nil }
      try await self.windowAtRest(ctx, "Work's caret on hover", in: w)
      let folderCaret = try ctx.unwrap(E2EViewFrames.frame("folderRow.caret.\(folder.id.uuidString)", in: w), "Work's caret")
      ctx.expect(abs(folderCaret.midX - folderIcon.midX) <= 0.5, "hovered, the caret sits where the folder's icon was",
                 "\(folderCaret) and \(folderIcon)")
      ctx.expect(abs(folderCaret.width - Metrics.leftIconWidth) < 0.5 && abs(folderCaret.height - caretHeight) < 0.5,
                 "the folder caret's box is a page caret's", "\(folderCaret.size), expected 25 × \(caretHeight)")
      // Level to the pixel: the 17 pt icon can't sit centered in an even-height box at 1x, where its origin goes to a whole
      // pixel (SwiftUI's rounding, which the AppKit app's frames show), half a point off.
      let pixel = 1 / max(1, w.backingScaleFactor)
      ctx.expect(abs(folderCaret.midY - folderIcon.midY) <= pixel / 2 + 0.01, "the folder caret's box is level with its icon",
                 "\(folderCaret) and \(folderIcon)")
      ctx.capture(w, "folder-caret-hovered")
      ctx.expect(E2EViewFrames.frame(optionsTag, in: w) == nil, "the divider's ⋯ goes with the pointer")
      ctx.expect(E2EViewFrames.frame(caretTag, in: w) == nil, "the divider's caret goes with the pointer")
      await E2EInput.hover(to: NSPoint(x: (w.contentView?.bounds.maxX ?? 0) - 40, y: row.midY), in: w)
      try await self.windowAtRest(ctx, "the pointer off the rows", in: w)

      // A page dragged between Reading's two pages: the dashed outline where it lands. (Onto the lower half of the first:
      // the drag's rows move the list two rows down as it starts, which puts the second page's upper half right where
      // the page was picked up, and there it keeps its own place, `DragController.pickUpBand`.)
      try await ctx.dragOnto(d, w, o[4], onto: { d.e2eSidebarRowFrame(tabID: o[1]) }, label: "b's lower half", fromTop: 0.75,
                             lighting: nil, midDrag: {
                               _ = await ctx.poll(timeout: 0.4) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
                               ctx.capture(w, "drag-page-into-divider")
                             })
      try await ctx.waitUntil("Spec in Reading", timeout: 3) { FolderLayout.membership(of: pages[4])?.dividerID == reading.id }
      // Later dragged right above Reading: its row dashed where it lands.
      try await ctx.dragRow(d, w, tagged: "dividerRow.\(later.id.uuidString)", onto: { E2EViewFrames.frame("dividerRow.\(reading.id.uuidString)", in: w) },
                            fromTop: 0.2, until: { d.e2eDragProjection()?.anchorTabID == o[1] },
                            midDrag: {
                              _ = await ctx.poll(timeout: 0.4) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
                              ctx.capture(w, "drag-divider-above-divider")
                            })
      try await ctx.waitUntil("Later above Reading", timeout: 3) { folder.dividers == [later, reading] }
      ctx.expectEqual(pages.map { FolderLayout.membership(of: $0)?.dividerID }, [nil, reading.id, reading.id, nil, reading.id, later.id, nil],
                      "each divider keeps only its own pages")
      try await self.windowAtRest(ctx, "Later above Reading", in: w)
      ctx.capture(w, "divider-moved-above")
    }

    s.test("folders: a page back from the split screen joins its folder where the folder is now", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Split back", tree: [("a", []), ("b", []), ("e", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let o = t.order
      let pages = try o.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group([pages[0], pages[1]]) else { try ctx.fail("a folder") }
      folder.name = "Work"
      @MainActor func shown() -> [String] { FolderLayout.entries(of: workspace).map { $0.folder?.name ?? ($0.families.first?.root.id.uuidString ?? "?") } }
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil }

      // 1. Its first page goes to the split screen; 2. the folder is dragged below the last page meanwhile.
      app.actions.toggleTabInSideView(pages[0])
      try await ctx.waitUntil("a in the split screen", timeout: 3) { pages[0].displayInSideView }
      try await self.windowAtRest(ctx, "a in the split screen", in: w)
      try await ctx.dragFolder(d, w, folder, onto: { d.e2eSidebarRowFrame(tabID: o[2]) }, fromTop: 0.8) {
        d.e2eDragProjection().map { $0.anchorTabID == o[2] && !$0.above } ?? false
      }
      try await ctx.waitUntil("the folder below the page", timeout: 3) { shown() == [o[2], "Work"] }

      // 3. Back in Main: at the folder's end, and the folder stays where it was moved.
      app.actions.toggleTabInSideView(pages[0])
      try await ctx.waitUntil("a back in Main", timeout: 3) { !pages[0].displayInSideView }
      ctx.expectEqual(shown(), [o[2], "Work"], "the folder stays below the page")
      ctx.expectEqual(FolderLayout.pages(in: folder).map(\.id), [pages[1].id, pages[0].id], "at its end")
      try await ctx.waitUntil("its row under the page's", timeout: 3) {
        guard let a = d.e2eSidebarRowFrame(tabID: o[0]), let e = d.e2eSidebarRowFrame(tabID: o[2]) else { return false }
        return a.maxY <= e.minY
      }
      try await self.windowAtRest(ctx, "back from the split screen", in: w)
      ctx.capture(w, "folders-back-from-split")
      ctx.checkTree(d, "after a page came back from the split screen")
    }

    // Renaming a folder or a divider, a click elsewhere keeps what was typed; Esc still
    // puts the old name back.
    s.test("folders: a click away keeps a folder's or divider's new name; Esc keeps the old one", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Folder rename", tree: [("a", []), ("b", []), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group([pages[1], pages[2]]) else { try ctx.fail("a folder") }
      folder.name = "Work"
      let divider = try ctx.unwrap(app.actions.createDivider(with: [pages[2]], in: folder), "a divider")
      divider.name = "Later"
      @MainActor func renameField(in view: NSView) -> SidebarNSTextField? {
        if let field = view as? SidebarNSTextField { return field }
        for sub in view.subviews { if let found = renameField(in: sub) { return found } }
        return nil
      }
      @MainActor func editing() -> Bool { w.contentView.flatMap(renameField)?.currentEditor() != nil }
      @MainActor func rename(_ id: UUID, to text: String) async throws {
        // A double-click on its name, as a person starts it (a rename set in code while the page has the keys never
        // gets them).
        let tag = id == folder.id ? "folderRow.\(id.uuidString)" : "dividerRow.\(id.uuidString)"
        try await ctx.waitUntil("the row on screen", timeout: 3) { E2EViewFrames.frame(tag, in: w) != nil }
        try await self.windowAtRest(ctx, "the row on screen", in: w)
        let row = try ctx.unwrap(E2EViewFrames.frame(tag, in: w), "the row")
        @MainActor func collapsed() -> Bool { id == folder.id ? folder.isCollapsed : divider.isCollapsed }
        let before = collapsed()
        await E2EInput.click(at: NSPoint(x: row.minX + 85, y: row.midY), in: w, clickCount: 2)
        try await ctx.waitUntil("the rename field has the keys", timeout: 3) { editing() }
        await E2EInput.press("a", modifiers: .command, in: w)
        await E2EInput.type(text, in: w)
        _ = await ctx.poll(timeout: 0.2) { collapsed() != before }
        // The row's button opens or closes it on each click's release, so the double-click's two cancel out: it stays as
        // open or closed as it was, and only the rename starts.
        ctx.expectEqual(collapsed(), before, "a double-click on the name leaves it \(before ? "closed" : "open")")
      }
      for (id, name, old) in [(folder.id, "Reading list", "Work"), (divider.id, "Someday", "Later")] {
        try await rename(id, to: name)
        try await ctx.clickRow(d, w, t["a"])
        try await ctx.waitUntil("a click away ends the rename", timeout: 3) { app.sidebar.renamingFolderItemID == nil }
        let saved = id == folder.id ? folder.name : divider.name
        ctx.expectEqual(saved, name, "a click away keeps “\(name)” (was “\(old)”)")
        try await rename(id, to: "Not kept")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Esc ends the rename", timeout: 3) { app.sidebar.renamingFolderItemID == nil }
        ctx.expectEqual(id == folder.id ? folder.name : divider.name, name, "Esc keeps “\(name)”")
      }
      // Then a page's rename in the same window opens and stays open with the keys: its field, focused before the row
      // placed it, was selected again as it was placed (the window's field editor kept the folder's and divider's size),
      // and the row read that as a click away.
      let page = try ctx.unwrap(await ctx.rowFrame(d, t["a"]), "a's row")
      // Waited for by the row's field being made, not by the rename: one that closed in the turn it opened shows too.
      let opened = RenameSession.opened
      await E2EInput.click(at: NSPoint(x: page.minX + min(70, page.width / 3), y: page.midY), in: w, clickCount: 2)
      try await ctx.waitUntil("a double-click on a's row opens a rename field", timeout: 3) { RenameSession.opened != opened }
      try await self.windowAtRest(ctx, "a's rename field", in: w)
      ctx.capture(w, "page-rename-after-folder-rename")
      // Not typed on when it closed: the keys would go to the window, where letters are Dew's shortcuts.
      guard app.sidebar.renamingTabID == pages[0].id else {
        try ctx.fail("a is still being renamed 0.5 s later (now \(app.sidebar.renamingTabID?.uuidString ?? "nil"))")
      }
      ctx.expect(editing(), "a's rename field has the keys")
      await E2EInput.press("a", modifiers: .command, in: w)
      await E2EInput.type("Inbox", in: w)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return ends a's rename", timeout: 3) { app.sidebar.renamingTabID == nil }
      ctx.expectEqual(pages[0].overriddenTitle, "Inbox", "a is renamed “Inbox”")
    }

    // The caret doesn't show all the time. A page with sub-pages (hidden or shown) and a folder show
    // their icon at rest; hovered, the icon turns into the caret in its place, as a page's icon turns into a folder's
    // while a page is held on it.
    s.test("folders: a page with sub-pages and a folder show their icon at rest, the caret only while hovered", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Carets", tree: [("p", ["p1"]), ("q", ["q1"]), ("x", []), ("y", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      @MainActor func page(_ name: String) throws -> BrowserTab { try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t[name] }, name) }
      let p = try page("p"), q = try page("q")
      guard case .folder(let folder)? = app.actions.group([try page("x")]) else { try ctx.fail("a folder") }
      folder.name = "Work"
      let pCollapsed = p.collapseChildren, qCollapsed = q.collapseChildren
      ctx.onCleanup {
        if p.collapseChildren != pCollapsed { app.actions.toggleCollapse(p) }
        if q.collapseChildren != qCollapsed { app.actions.toggleCollapse(q) }
      }
      if !p.collapseChildren { app.actions.toggleCollapse(p) }
      if q.collapseChildren { app.actions.toggleCollapse(q) }
      app.actions.goToTab(try page("y"), userInitiated: false)
      @MainActor func row(_ tab: BrowserTab) -> TabRow? {
        var found: TabRow?
        @MainActor func walk(_ view: NSView) {
          if found == nil, let row = view as? TabRow, !row.isPreview, row.window === w, row.tab === tab { found = row }
          for sub in view.subviews where found == nil { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return found
      }
      let iconTag = "folderRow.icon.\(folder.id.uuidString)", caretTag = "folderRow.caret.\(folder.id.uuidString)"
      @MainActor func away() async {
        await E2EInput.hover(to: NSPoint(x: (w.contentView?.bounds.maxX ?? 0) - 40, y: (w.contentView?.bounds.midY ?? 0)), in: w)
      }
      @MainActor func atRest() -> Bool {
        row(p)?.drawnForTesting.face == "favicon" && row(q)?.drawnForTesting.face == "favicon"
          && E2EViewFrames.frame(iconTag, in: w) != nil && E2EViewFrames.frame(caretTag, in: w) == nil
      }
      await away()
      try await ctx.waitUntil("p, q and the folder at rest, their icons showing and no caret", timeout: 3) { atRest() }
      try await self.windowAtRest(ctx, "the rows at rest", in: w)
      ctx.capture(w, "carets-at-rest")
      // Hovered: each page's favicon turns into its caret (p's sub-page hidden, q's shown).
      for (name, tab) in [("p", p), ("q", q)] {
        let frame = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: t[name]), "\(name)'s row")
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
        try await ctx.waitUntil("hovered, \(name)'s favicon turns into its caret", timeout: 2) { row(tab)?.drawnForTesting.face == "caret" }
        try await self.windowAtRest(ctx, "\(name) hovered", in: w)
        ctx.capture(w, "caret-hovered-\(name)")
      }
      // The folder: its icon in the pages' icon line, the caret in its place while hovered.
      let icon = try ctx.unwrap(E2EViewFrames.frame(iconTag, in: w), "the folder's icon")
      let folderRow = try ctx.unwrap(E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w), "the folder's row")
      let pRow = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: t["p"]), "p's row")
      ctx.expect(abs(icon.midX - (pRow.minX + Metrics.tabPadding + Metrics.leftIconWidth / 2)) < 1,
                 "the folder's icon is in line with a page's favicon", "icon \(icon.midX), row \(pRow.minX)")
      await E2EInput.hover(to: NSPoint(x: folderRow.minX + folderRow.width * 0.6, y: folderRow.midY), in: w)
      try await ctx.waitUntil("hovered, the folder's icon turns into its caret", timeout: 2) {
        E2EViewFrames.frame(caretTag, in: w) != nil && E2EViewFrames.frame(iconTag, in: w) == nil
      }
      let caret = try ctx.unwrap(E2EViewFrames.frame(caretTag, in: w), "the folder's caret")
      ctx.expect(abs(caret.midX - icon.midX) <= 0.5 && abs(caret.midY - icon.midY) <= 1, "the caret sits where the icon was",
                 "\(caret) and \(icon)")
      try await self.windowAtRest(ctx, "the folder hovered", in: w)
      ctx.capture(w, "caret-hovered-folder")
      // The pointer gone, the icons come back.
      await away()
      try await ctx.waitUntil("the icons back once the pointer leaves", timeout: 3) { atRest() }
    }

    // Found: a folder's emoji icon (🏛) was cut flat at the top: a 16 pt emoji is bigger than the
    // 17 pt box it was laid out in. On screen its ink is as big as the same emoji's drawn with room around it, and as tall
    // as a page's favicon, so the row is as far from the next as a page's is.
    s.test("folders: an emoji folder icon is drawn whole, not cut at the top", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Folder emoji", tree: [("a", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let page = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["a"] }, "page")
      guard case .folder(let folder)? = app.actions.group([page]) else { try ctx.fail("a folder") }
      folder.name = "Design-led"
      for emoji in ["🏛", "🌲"] {
        app.actions.setIcon(emoji, for: folder)
        try await ctx.waitUntil("the folder's icon", timeout: 3) { E2EViewFrames.frame("folderRow.icon.\(folder.id.uuidString)", in: w) != nil }
        try await self.windowAtRest(ctx, "the folder's icon", in: w)
        // Measured once the rows are still: the first page of a workspace brings the line in above New Page, then the
        // folder's row comes in, and while its page slides down under it the page's favicon is within the 6 pt.
        // Measured from our own window by its id (`windowImage`): no grant, no macOS prompt, and the window server's
        // picture of the row as it is composited, so a clipped emoji shows clipped. A run with --e2e-screen-capture
        // also checks the screen's picture of the window holds the same ink.
        @MainActor func ink(_ image: CGImage) throws -> (real: CGSize?, whole: CGSize) {
          let box = try ctx.unwrap(E2EViewFrames.frame("folderRow.icon.\(folder.id.uuidString)", in: w), "the folder's icon")
          let scale = CGFloat(image.width) / w.frame.width
          // Top-left window points, 6 pt of room around the 17 pt box (more than the line's overflow).
          let area = CGRect(x: box.minX - 6, y: w.frame.height - box.maxY - 6, width: box.width + 12, height: box.height + 12)
          let background = try ctx.unwrap(E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: area.minX + 1, y: area.minY + 1), scale: scale),
                                           "the row's background")
          let whole = try ctx.unwrap(Self.wholeEmojiInkSize(emoji, size: RowGlyph.emojiFontSize(emoji, appearance: w.effectiveAppearance, scale: scale),
                                                            background: background),
                                     "\(emoji)'s ink drawn with room")
          return (Self.inkSize(image, area: area, scale: scale, background: background), whole)
        }
        // Whole: no smaller than drawn with room, either way (a cut takes ink away). Not "no bigger": the row's emoji is
        // drawn into its layer and composited over the day's backdrop, and how many of its pale edge pixels stand out
        // from the one background pixel sampled differs from the reference's by up to 3 pt across and 2 pt down.
        func same(_ a: CGSize, _ b: CGSize) -> Bool { a.width >= b.width - 1 && a.height >= b.height - 1 }
        var real = CGSize.zero, whole = CGSize.zero
        for attempt in 0..<12 {
          if attempt > 0 { await ctx.sleep(0.15) }  // a moment between tries
          let measured = try ink(try ctx.unwrap(E2ECapture.windowImage(w), "a capture of the window"))
          real = try ctx.unwrap(measured.real, "\(emoji)'s ink on screen")
          whole = measured.whole
          if same(real, whole) { break }
        }
        ctx.capture(w, "folder-emoji-icon-\(emoji)")
        ctx.expect(same(real, whole), "\(emoji) on screen no smaller than drawn whole", "on screen \(real), whole \(whole)")
        // Its height from the drawing's own alpha: against the day's backdrop a dark emoji's edge doesn't stand out.
        let drawing = CALayer()
        RowGlyph.place(emoji: emoji, in: drawing, center: .zero, appearance: w.effectiveAppearance, scale: 2)
        let picture = try ctx.unwrap(drawing.contents.map { $0 as! CGImage }, "\(emoji)'s drawing")
        let tall = try ctx.unwrap(IconGlyph.inkPixels(picture), "\(emoji)'s ink").height / 2
        ctx.expect(tall <= RowSize.favicon && tall >= RowSize.favicon - 0.5, "\(emoji) is as tall as a page's favicon",
                   "\(tall) against \(RowSize.favicon)")
        // Opted in: the screen's picture of the window (a screen region, gated) has the same ink, tried like the loop above.
        if let why = E2EBackground.enabled ? "background mode" : E2ECapture.screenCaptureSkipReason {
          ctx.log("\(emoji): no comparison with the screen's picture: \(why)")
        } else {
          var onScreen: CGSize?, why = "no picture of the screen"
          for attempt in 0..<12 {
            if attempt > 0 { await ctx.sleep(0.15) }  // a moment between tries
            guard let image = E2ECapture.screenImage(in: w.frame) else { why = "no picture of the screen"; continue }
            do { onScreen = try ink(image).real; why = onScreen == nil ? "no ink in the screen's picture" : why } catch {
              onScreen = nil; why = "the screen's picture couldn't be measured: \(error)"
            }
            if let onScreen, same(onScreen, real) { break }
          }
          ctx.log("\(emoji): screen \(onScreen.map { "\($0)" } ?? why), window \(real)")
          ctx.expect(onScreen.map { same($0, real) } ?? false, "\(emoji): the screen's picture has the same ink as the window's",
                     "screen \(onScreen.map { "\($0)" } ?? why), window \(real)")
        }
      }
    }

    // The drop-in, with a bit of glow.
    s.test("folders: a page dropped on a closed folder is swallowed by its icon: the count waits for it, then the icon bounces and the row glows; with animations off it just goes in",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(FolderDropIn.plays(app), "animations on, Reduce Motion off")
      let t = try await ctx.workspace(d, "Drop-in", tree: [("a", []), ("b", []), ("c", []), ("e", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group([pages[0], pages[1]]) else { try ctx.fail("a folder") }
      folder.name = "Reading"
      app.actions.goToTab(pages[3])
      app.actions.toggleCollapse(folder)
      try await ctx.waitUntil("the closed folder's row", timeout: 3) {
        folder.isCollapsed && E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil
      }
      @MainActor func previewShown() -> Bool { NSApp.windows.contains { $0 is DragPreviewPanel && $0.isVisible } }

      // 1. Dropped on it: in at its end, the folder still closed; the count says 2 until the page has gone in.
      let landings = FolderDropIn.landings(of: folder.id, app)
      var heldCount: Int?
      // A foreground run with private captures keeps the drop-in's frames (the sidebar's column, for a review clip).
      var burst: E2EFrameBurst?
      let r = try await ctx.dragOnto(d, w, t.order[2], onto: { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) },
                                     label: "the closed folder's row", lighting: nil, midDrag: {
        guard let row = E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) else { return }
        // The folder's part of the sidebar, its column's width: the workspace's title down to New Page.
        let around = NSRect(x: 0, y: row.minY - 170, width: row.maxX + 24, height: 290)
        FolderDropIn.trace = []
        burst = E2EFrameBurst.start(rect: w.convertToScreen(around), seconds: 1.2)
      })
      if app.sidebar.dropIn?.itemID == folder.id { heldCount = FolderDropIn.shownCount(FolderLayout.pages(in: folder).count, of: folder.id, app) }
      ctx.expectEqual(FolderLayout.pages(in: folder).map(\.id), [pages[0].id, pages[1].id, pages[2].id], "c at its end")
      ctx.expect(folder.isCollapsed, "it stays closed")
      if let heldCount { ctx.expectEqual(heldCount, 2, "the count waits for the page") }
      try await ctx.waitUntil("the page landed: the bounce and glow", timeout: 1) {
        FolderDropIn.landings(of: folder.id, app) == landings + 1 && app.sidebar.dropIn == nil
      }
      ctx.expectEqual(FolderDropIn.shownCount(FolderLayout.pages(in: folder).count, of: folder.id, app), 3, "then 3")
      try await ctx.waitUntil("the preview swallowed and gone", timeout: 1) { !previewShown() }
      if let burst { await burst.finish(ctx, name: "folders-drop-in-frame") } else { ctx.log("folders-drop-in-frame: \(E2EFrameBurst.skipReason)") }
      // Once it's all over: a capture holds the main thread for a few hundred ms.
      ctx.capture(w, "folders-drop-in", drawn: true)
      await ctx.afterDrop(d, r, "onto a closed folder", persisted: true)

      // 2. Animations off: it goes in, nothing plays, the preview goes at once.
      let animations = app.preferences.enableAnimations
      ctx.onCleanup { app.preferences.enableAnimations = animations }
      app.preferences.enableAnimations = false
      var stillBurst: E2EFrameBurst?
      let still = try await ctx.dragOnto(d, w, t.order[3], onto: { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) },
                                         label: "the closed folder's row", lighting: nil, midDrag: {
        guard let row = E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) else { return }
        FolderDropIn.trace = []
        stillBurst = E2EFrameBurst.start(rect: w.convertToScreen(NSRect(x: 0, y: row.minY - 170, width: row.maxX + 24, height: 290)), seconds: 1.2)
      })
      try await ctx.waitUntil("e in the folder", timeout: 3) { FolderLayout.folder(of: pages[3]) === folder }
      ctx.expect(app.sidebar.dropIn == nil, "no drop-in held")
      ctx.expect(!previewShown(), "the preview gone at once")
      _ = await ctx.poll(timeout: 0.4) { FolderDropIn.landings(of: folder.id, app) > landings + 1 }
      ctx.expectEqual(FolderDropIn.landings(of: folder.id, app), landings + 1, "no bounce")
      await stillBurst?.finish(ctx, name: "folders-drop-in-still-frame")
      await ctx.afterDrop(d, still, "onto a closed folder, animations off", persisted: true)
    }

    // Folder peek: rest on a closed folder for half a second.
    s.test("folders: resting on a closed folder peeks into it; typing picks the first match, Return shows it under the still-closed folder; Esc and leaving close it",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let t = try await ctx.workspace(d, "Folder peek", tree: [("a", []), ("b", []), ("c", []), ("d", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group(Array(pages[1...])) else { try ctx.fail("a folder") }
      folder.name = "Reading"
      folder.isCollapsed = true
      try await ctx.clickRow(d, w, t["a"])
      try await ctx.waitUntil("the closed folder's row", timeout: 3) { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil }
      @MainActor func peekWindow() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && $0 is FolderPeekWindow }
      }
      /// The pointer onto page a's row, off every folder row (as a hand moves away).
      @MainActor func hoverAway() async throws {
        let aRow = try ctx.unwrap(await ctx.rowFrame(d, t["a"]), "row a")
        await E2EInput.hover(to: NSPoint(x: aRow.midX, y: aRow.midY), in: w)
        await ctx.sleep(0.1)  // the pointer rests off the folder
      }
      @MainActor func hoverFolder() async throws {
        let row = try ctx.unwrap(E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w), "the folder's row")
        await E2EInput.hover(to: NSPoint(x: row.minX + row.width * 0.4, y: row.midY), in: w)
      }

      // 1. Resting on it: nothing at first, the peek after about half a second, beside the row.
      try await hoverFolder()
      _ = await ctx.poll(timeout: 0.25) { app.sidebar.peekItemID != nil }
      ctx.expect(app.sidebar.peekItemID == nil, "not at once")
      try await ctx.waitUntil("the peek", timeout: 2) { app.sidebar.peekItemID == folder.id && peekWindow() != nil }
      let peek = try ctx.unwrap(peekWindow(), "the peek's window")
      // The bubble, in its window's room for its shadow.
      ctx.expect(peek.frame.minX + Self.peekMargin >= w.frame.minX + (E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w)?.maxX ?? 0) - 4,
                 "beside the row", "peek \(peek.frame), window \(w.frame)")
      try await self.windowAtRest(ctx, "the peek shown", in: peek)
      ctx.capture(peek, "folder-peek")

      // 2. Typing the last page's name: the first match picked; Return shows it, the folder stays closed with it in view.
      let target = pages[3]
      // A name of its own: the fixture pages are all "Tab 0" once loaded and the server's address before, so typing one
      // matched the others too, and Return showed the first.
      target.overriddenTitle = "Lighthouse notes"
      let name = Self.peekTitle(of: target)
      try await ctx.waitUntil("its field has the keys", timeout: 3) { peek.firstResponder is NSTextView }
      await E2EInput.type(name, in: peek)
      try await ctx.waitUntil("typed", timeout: 3) { app.sidebar.peekEngaged }
      await E2EInput.press(.returnKey, in: peek)
      try await ctx.waitUntil("the page shown", timeout: 3) { workspace.primaryTab === target }
      try await ctx.waitUntil("the peek closed", timeout: 2) { app.sidebar.peekItemID == nil && peekWindow() == nil }
      ctx.expect(folder.isCollapsed, "the folder stays closed")
      try await ctx.waitUntil("the page in view under it", timeout: 2) { d.e2eSidebarRowFrame(tabID: target.id.uuidString) != nil }
      ctx.expect(d.e2eSidebarRowFrame(tabID: t["b"]) == nil, "the others stay in")

      // 3. Esc closes it, and resting on the row still doesn't bring it back.
      try await ctx.clickRow(d, w, t["a"])
      try await hoverAway()
      try await hoverFolder()
      try await ctx.waitUntil("the peek again", timeout: 3) { app.sidebar.peekItemID == folder.id && peekWindow() != nil }
      try await self.windowAtRest(ctx, "the peek shown again", in: try ctx.unwrap(peekWindow(), "the peek"))
      await E2EInput.press(.escape, in: try ctx.unwrap(peekWindow(), "the peek"))
      try await ctx.waitUntil("Esc closes it", timeout: 2) { app.sidebar.peekItemID == nil }
      try await hoverFolder()
      _ = await ctx.poll(timeout: 0.9) { app.sidebar.peekItemID != nil }
      ctx.expect(app.sidebar.peekItemID == nil, "not back while the pointer stays on the row")

      // 4. Away and back, it peeks again; leaving the row (not into the peek) closes it.
      try await hoverAway()
      try await hoverFolder()
      try await ctx.waitUntil("the peek once more", timeout: 3) { app.sidebar.peekItemID == folder.id }
      // The peek comes out where the row's tooltips would go. Resting on the closed folder's ✓, the peek steps aside
      // and the ✓ shows its tooltip, the ✓ still under the pointer.
      @MainActor func tooltip() -> ToolTipWindow? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      let doneID = "folderRow.done.\(folder.id.uuidString)", doneTip = "Mark as done"
      var done = try ctx.unwrap(E2EViewFrames.visibleFrame(doneID, in: w), "the closed folder's ✓")
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("resting on the row's ✓ closes its peek", timeout: 2) { app.sidebar.peekItemID == nil && peekWindow() == nil }
      try await ctx.waitUntil("a closed folder's ✓ shows its tooltip", timeout: 2) { tooltip()?.rows.first?.title == doneTip }
      ctx.expect(E2EViewFrames.visibleFrame(doneID, in: w) != nil, "the ✓ stays under the pointer")
      if let tip = tooltip(), let image = E2ECapture.screenImage(in: w.convertToScreen(done).union(tip.frame).insetBy(dx: -24, dy: -24)),
         let png = E2ECapture.pngData(image) {
        ctx.attach(png, name: "tooltip-closed-folder-done.png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      }
      // Straight onto the ✓ from elsewhere, no peek open: its tooltip, and no peek while the pointer rests there.
      try await hoverAway()
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("the ✓'s tooltip, coming straight onto it", timeout: 2) { tooltip()?.rows.first?.title == doneTip }
      _ = await ctx.poll(timeout: 0.7) { app.sidebar.peekItemID != nil || peekWindow() != nil }
      ctx.expect(app.sidebar.peekItemID == nil && peekWindow() == nil, "no peek while the pointer rests on the ✓")
      // Off the ✓ onto the row's name, the peek comes; onto the ✓ it steps aside, and back on the name it is back,
      // the pointer never leaving the row.
      try await hoverFolder()
      try await ctx.waitUntil("the peek, off the ✓ onto the row's name", timeout: 3) { app.sidebar.peekItemID == folder.id }
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("the ✓ closes the peek again", timeout: 2) { app.sidebar.peekItemID == nil }
      try await hoverFolder()
      try await ctx.waitUntil("the peek, from the ✓ back onto the name", timeout: 3) { app.sidebar.peekItemID == folder.id }
      // Straight to a top bar button, the peek still closing: its tooltip shows once the peek has gone.
      let toggle = try await ctx.visibleControl("topbar.sidebarToggle", in: w, "the sidebar button")
      let toggleTip = TopBar.sidebarToggleTitle(app)
      await E2EInput.hover(to: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
      try await ctx.waitUntil("leaving closes it", timeout: 2) { app.sidebar.peekItemID == nil }
      try await ctx.waitUntil("the button's tooltip shows after the peek", timeout: 2) { tooltip()?.rows.first?.title == toggleTip }
      // Back on the row after that, it peeks again: the pointer had left it.
      await ctx.sleep(0.2)  // the pointer rests on the button before coming back
      try await hoverFolder()
      try await ctx.waitUntil("back on the row after leaving, the peek again", timeout: 3) { app.sidebar.peekItemID == folder.id }
      try await hoverAway()
      try await ctx.waitUntil("leaving closes it again", timeout: 2) { app.sidebar.peekItemID == nil }

      // 5. An open folder never peeks, and its ✓ has its tooltip.
      folder.isCollapsed = false
      try await ctx.waitUntil("the folder open in the sidebar", timeout: 2) { d.e2eSidebarRowFrame(tabID: t["b"]) != nil }
      try await self.windowAtRest(ctx, "the open folder laid out", in: w)
      try await hoverFolder()
      _ = await ctx.poll(timeout: 0.9) { app.sidebar.peekItemID != nil || peekWindow() != nil }
      ctx.expect(app.sidebar.peekItemID == nil && peekWindow() == nil, "no peek on an open folder")
      done = try ctx.unwrap(E2EViewFrames.visibleFrame(doneID, in: w), "the open folder's ✓")
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("an open folder's ✓ shows its tooltip", timeout: 3) {
        tooltip()?.rows.first?.title == doneTip
      }
    }

    // A folder closed by a click under the still pointer peeks, as one the pointer comes onto does, in the Pinned
    // section too: the peek isn't asked only when the pointer comes onto a row. The reported steps: a pinned page
    // with four subpages, "Turn into Folder", a name typed, Return.
    s.test("folders: a locked folder closed by a click, the pointer still on its row, peeks into it; opened again, the peek goes; closed again, it peeks again",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let t = try await ctx.workspace(d, "Locked peek", tree: [("a", ["a1", "a2", "a3", "a4"]), ("r", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pinned = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      try await ctx.clickRow(d, w, t["a"])
      if !pinned.pinned { app.actions.togglePin(pinned, notify: false) }
      try await ctx.waitUntil("a locked, up in the Locked section", timeout: 3) { pinned.pinned && PinnedSection.isShown(in: workspace) }
      // As the page's menu does (`FolderPageMenuItems`): the folder, its name being edited.
      guard case .folder(let folder)? = app.actions.group([pinned]) else { try ctx.fail("a folder") }
      app.sidebar.renamingFolderItemID = folder.id
      try await ctx.waitUntil("its name field has the keys", timeout: 3) { w.firstResponder is NSTextView }
      await E2EInput.type("Pinned reading", in: w)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("named", timeout: 3) { folder.name == "Pinned reading" && app.sidebar.renamingFolderItemID == nil }
      ctx.expect(folder.isPinned && !folder.isCollapsed && FolderLayout.pages(in: folder).count == 5,
                 "an open locked folder of a and its four subpages")
      let rowID = "folderRow.\(folder.id.uuidString)"
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame(rowID, in: w) != nil }
      @MainActor func peekWindow() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && $0 is FolderPeekWindow }
      }
      let rRow = try ctx.unwrap(await ctx.rowFrame(d, t["r"]), "row r")
      await E2EInput.hover(to: NSPoint(x: rRow.midX, y: rRow.midY), in: w)
      await ctx.sleep(0.1)  // the pointer rests off the folder
      let row = try ctx.unwrap(E2EViewFrames.frame(rowID, in: w), "the folder's row")
      let spot = NSPoint(x: row.minX + row.width * 0.4, y: row.midY)
      await E2EInput.hover(to: spot, in: w)
      try await ctx.waitUntil("the row hovered", timeout: 2) { app.sidebar.hoveredFolderItemID == folder.id }
      _ = await ctx.poll(timeout: 0.7) { app.sidebar.peekItemID != nil }
      ctx.expect(app.sidebar.peekItemID == nil, "no peek while it's open")

      // A click closes it, the pointer staying on the row: the peek.
      await E2EInput.click(at: spot, in: w)
      try await ctx.waitUntil("the click closed it", timeout: 2) { folder.isCollapsed }
      try await ctx.waitUntil("the peek", timeout: 2) { app.sidebar.peekItemID == folder.id && peekWindow() != nil }
      try await self.windowAtRest(ctx, "the peek shown", in: try ctx.unwrap(peekWindow(), "the peek's window"))
      ctx.capture(try ctx.unwrap(peekWindow(), "the peek's window"), "folder-peek-locked")

      // A click opens it again, the pointer still there: the peek goes. Another closes it: the peek is back.
      await E2EInput.click(at: spot, in: w)
      try await ctx.waitUntil("open, the peek gone", timeout: 2) { !folder.isCollapsed && app.sidebar.peekItemID == nil && peekWindow() == nil }
      await ctx.sleep(0.3)  // a pause before the next click
      await E2EInput.click(at: spot, in: w)
      try await ctx.waitUntil("closed again", timeout: 2) { folder.isCollapsed }
      try await ctx.waitUntil("the peek again", timeout: 2) { app.sidebar.peekItemID == folder.id && peekWindow() != nil }
    }

    // Folder actions: Copy All Links, Paste Link into Folder; Lazy Search opens a folder.
    s.test("folders: its menu copies all its links and pastes a link into it; Lazy Search finds it by name and opens it",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Folder links", tree: [("a", []), ("b", ["b1"]), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group([pages[1], pages[3]]) else { try ctx.fail("a folder") }
      let name = "Links \(Int.random(in: 1000...9999))"
      folder.name = name
      try await ctx.waitUntil("the folder's row", timeout: 3) { E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w) != nil }
      // The Mac's clipboard is the user's too: put back what was there.
      let saved = NSPasteboard.general.pasteboardItems?.map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } } ?? []
      defer {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(saved.map { formats in
          let item = NSPasteboardItem()
          for (type, data) in formats { item.setData(data, forType: type) }
          return item
        })
      }

      // 1. The folder's menu has both, in its first and second groups.
      let row = try ctx.unwrap(E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w), "the folder's row")
      let menu = try ctx.unwrap(Self.contextMenu(at: NSPoint(x: row.midX, y: row.midY), in: w), "the folder's menu")
      let titles = menu.items.map(\.title)
      ctx.expect(titles.contains("Paste Link into Folder") && titles.contains("Copy All Links"), "both in its menu", "\(titles)")

      // 2. Copy All Links: its pages' links, subpage too, one per line.
      menu.performActionForItem(at: try ctx.unwrap(menu.items.firstIndex { $0.title == "Copy All Links" }, "Copy All Links"))
      let expected = [pages[1], pages[2], pages[3]].compactMap { $0.url?.absoluteString }.joined(separator: "\n")
      try await ctx.waitUntil("its links copied", timeout: 2) { NSPasteboard.general.string(forType: .string) == expected }

      // 3. Paste Link into Folder: the copied address as a page at its end, shown.
      let url = try ctx.fixture("/tab", ["n": "pasted-\(UUID().uuidString.prefix(6))"])
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(url.absoluteString, forType: .string)
      let again = try ctx.unwrap(Self.contextMenu(at: NSPoint(x: row.midX, y: row.midY), in: w), "the folder's menu again")
      again.performActionForItem(at: try ctx.unwrap(again.items.firstIndex { $0.title == "Paste Link into Folder" }, "Paste Link into Folder"))
      try await ctx.waitUntil("the pasted page in the folder", timeout: 3) {
        workspace.tabs.first { $0.url == url }.map { FolderLayout.folder(of: $0) === folder && workspace.primaryTab === $0 } ?? false
      }
      ctx.expect(FolderLayout.rootPages(in: folder).last?.url == url, "at its end")

      // 4. Lazy Search: its name offers it under Folders; Return opens it, closed before.
      folder.isCollapsed = true
      try await ctx.clickRow(d, w, t["a"])
      let key = try ctx.unwrap(commands.env.shortcuts.shortcuts(for: .lazySearch).first, "Lazy Search's key")
      w.makeFirstResponder(nil)
      await LagInput.press(key, in: w)
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { commands.currentLazySearchModel != nil }
      try await ctx.waitUntil("its field has the keys", timeout: 3) { NSApp.keyWindow?.firstResponder is NSTextView }
      await E2EInput.type(name, in: w)
      try await ctx.waitUntil("the folder offered", timeout: 3) {
        commands.currentLazySearchModel?.sections.first { $0.title == "Folders" }?.options.first?.title == name
      }
      let model = try ctx.unwrap(commands.currentLazySearchModel, "Lazy Search")
      let option = try ctx.unwrap(model.sections.first { $0.title == "Folders" }?.options.first, "the folder's row")
      model.perform(option)
      try await ctx.waitUntil("the folder open", timeout: 3) { !folder.isCollapsed && commands.currentLazySearchModel == nil }
      try await ctx.waitUntil("its pages in view", timeout: 3) { d.e2eSidebarRowFrame(tabID: t["c"]) != nil }
    }

  }

  /// The size (points) of the bounds of the pixels in `area` (top-left window points) that differ from `background`.
  @MainActor
  static func inkSize(_ image: CGImage, area: CGRect, scale: CGFloat, background: E2ECapture.Pixel) -> CGSize? {
    let px = CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale).integral
    guard let crop = image.cropping(to: px), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let width = crop.width, height = crop.height
    var buf = [UInt8](repeating: 0, count: width * height * 4)
    guard let cg = CGContext(data: &buf, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    cg.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
    var xs: [Int] = [], ys: [Int] = []
    for y in 0..<height {
      for x in 0..<width {
        let i = (y * width + x) * 4
        let diff = max(abs(Int(buf[i]) - background.r), abs(Int(buf[i + 1]) - background.g), abs(Int(buf[i + 2]) - background.b))
        if diff > 40 { xs.append(x); ys.append(y) }
      }
    }
    guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return nil }
    return CGSize(width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale)
  }

  /// The menu a right-click at `point` (window coordinates) would show: the first view from the one under the point up
  /// to the window's content that has one (AppKit's `rightMouseDown` walk).
  @MainActor
  static func contextMenu(at point: NSPoint, in window: NSWindow) -> NSMenu? {
    guard let content = window.contentView,
          let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
      return nil
    }
    var view = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
    while let current = view {
      if let menu = current.menu(for: event) { return menu }
      view = current.superview
    }
    return nil
  }
}

extension E2EContext {
  /// A real drag of row `id` onto the row tagged `tag` (a folder's or divider's row, a folder's drop area) at `fromTop`
  /// of its height, its frame read again at each try (the list moves under the dragged page), until the drag shows
  /// `lighting` lit (nil: a slot in the list); released there.
  @discardableResult
  func dragOnto(_ d: any E2EShellDriving, _ w: NSWindow, _ id: String, tagged tag: String, fromTop: CGFloat = 0.5,
                lighting target: String?) async throws -> E2EDragResult {
    try await dragOnto(d, w, id, onto: { E2EViewFrames.frame(tag, in: w) }, label: tag, fromTop: fromTop, lighting: target)
  }

  /// The same onto the frame `frame` gives (window coordinates), `label` naming it in the log.
  @discardableResult
  func dragOnto(_ d: any E2EShellDriving, _ w: NSWindow, _ id: String, onto frame: @MainActor () -> NSRect?, label tag: String,
                fromTop: CGFloat = 0.5, lighting target: String?, midDrag: (@MainActor () async -> Void)? = nil) async throws -> E2EDragResult {
    try await env.ensureForeground(w)
    let before = d.e2eWorkspaces()
    let src = try unwrap(await rowFrame(d, id), "source row frame")
    let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
    await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.06)
    let started = await poll(timeout: 1.0, interval: 0.01) { d.e2eDragProjection() != nil }
    if !started {
      await g.release()
      try fail("posted mouse drag of row \(name(d, id)) did not start a sidebar drag")
    }
    let adapter = d as? E2EShellAdapter
    var matched = false
    for attempt in 0..<6 {
      guard let f = frame() else { break }
      // Window coordinates: the row's top is its maxY.
      await g.move(to: NSPoint(x: f.midX, y: f.maxY - f.height * fromTop), duration: attempt == 0 ? 0.45 : 0.08)
      await g.hover(0.08)
      let hovered = adapter?.dragHoveredTarget()
      // The list opens its gap as the drag goes: while the row is still moving, the pointer may be over the slot next to it.
      let inPlace = frame() == f || attempt == 5
      if inPlace && hovered == target && (target != nil || d.e2eDragProjection()?.anchorTabID != nil) {
        matched = true
        break
      }
    }
    let projection = d.e2eDragProjection()
    if matched { await midDrag?() }
    await g.release()
    _ = await poll(timeout: 1.5, interval: 0.01) { d.e2eDragProjection() == nil }
    await E2EInput.settle(0.05)
    log("drag \(name(d, id)) onto \(tag) at \(fromTop) of it: \(matched ? "lit" : "not lit") (\(target ?? "a slot"))")
    try require(matched, "the drag shows \(target ?? "a slot") on \(tag)")
    return E2EDragResult(before: before, started: started, projectionMatched: matched, projection: projection)
  }
}

extension E2EContext {
  /// A real drag of `folder`'s row onto the frame `target` gives (read again at each try: the list moves under it) at
  /// `fromTop` of its height, until `shows` holds; released there.
  func dragFolder(_ d: any E2EShellDriving, _ w: NSWindow, _ folder: PageFolder, onto target: @MainActor () -> NSRect?,
                  fromTop: CGFloat, until shows: @MainActor () -> Bool) async throws {
    try await dragRow(d, w, tagged: "folderRow.\(folder.id.uuidString)", onto: target, fromTop: fromTop, until: shows)
  }

  /// The same for the row tagged `tag` (a folder's or a divider's).
  func dragRow(_ d: any E2EShellDriving, _ w: NSWindow, tagged tag: String, onto target: @MainActor () -> NSRect?,
               fromTop: CGFloat, until shows: @MainActor () -> Bool, midDrag: (@MainActor () async -> Void)? = nil) async throws {
    try await env.ensureForeground(w)
    let row = try unwrap(E2EViewFrames.frame(tag, in: w), "the row \(tag)")
    let g = await E2EDragGesture.begin(at: NSPoint(x: row.minX + row.width * 0.6, y: row.midY), in: w)
    await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.06)
    let started = await poll(timeout: 1.0, interval: 0.01) { d.e2eDragProjection() != nil }
    if !started {
      await g.release()
      try fail("posted mouse drag of the row \(tag) did not start a drag")
    }
    var matched = false
    for attempt in 0..<6 {
      guard let f = target() else { break }
      await g.move(to: NSPoint(x: f.midX, y: f.maxY - f.height * fromTop), duration: attempt == 0 ? 0.45 : 0.08)
      await g.hover(0.08)
      if shows() { matched = true; break }
    }
    if matched { await midDrag?() }
    await g.release()
    _ = await poll(timeout: 1.5, interval: 0.01) { d.e2eDragProjection() == nil }
    await E2EInput.settle(0.05)
    log("drag of \(tag): \(matched ? "shown where it lands" : "never shown where it should land")")
    try require(matched, "the drag of \(tag) shows where it lands")
  }
}

extension UISuites {
  /// Main's New Page button in the list (its accessibility id, `CreatePageRow`), in window coordinates: the one on screen
  /// in a table, not the anchored copy's (the same id), without asking accessibility (which wants the app in front).
  @MainActor static func newPageFrame(in w: NSWindow) -> NSRect? {
    var found: NSView?
    // While a row is dragged the New Page row is Main's drag strip, under that id.
    func isNewPage(_ v: NSView) -> Bool {
      let id = v.accessibilityIdentifier()
      return id == "sidebar.newPage" || (id == "sidebar.mainDragStrip" && v.accessibilityLabel() != "Top of Side")
    }
    func walk(_ v: NSView) {
      if isNewPage(v), !v.isHiddenOrHasHiddenAncestor,
         sequence(first: v, next: \.superview).contains(where: { $0 is NSTableView }) {
        found = v
        return
      }
      for sub in v.subviews where found == nil { walk(sub) }
    }
    w.contentView.map(walk)
    return found.map { $0.convert($0.bounds, to: nil) }
  }
}

extension E2EContext {
  /// A real drag of the row tagged `tag` onto `target` at `fromTop` of its height, tried a few times until `shows`
  /// holds, then captured as `capture` (before the release, whether it held or not: a drag that never started shows that
  /// too) and released. Returns whether `shows` held.
  func dragRowByHand(_ w: NSWindow, tagged tag: String, onto target: @MainActor () -> NSRect?, fromTop: CGFloat, capture name: String?,
                     until shows: @MainActor () -> Bool) async throws -> Bool {
    try await env.ensureForeground(w)
    let row = try unwrap(E2EViewFrames.frame(tag, in: w), "the row \(tag)")
    let g = await E2EDragGesture.begin(at: NSPoint(x: row.minX + row.width * 0.6, y: row.midY), in: w)
    await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.06)
    var matched = false
    for attempt in 0..<6 {
      guard let f = target() else { break }
      await g.move(to: NSPoint(x: f.midX, y: f.maxY - f.height * fromTop), duration: attempt == 0 ? 0.45 : 0.08)
      await g.hover(0.08)
      if shows() { matched = true; break }
    }
    if let name {
      await sleep(0.3)
      capture(w, name)
    }
    await g.release()
    await E2EInput.settle(0.05)
    log("drag of \(tag) by hand: \(matched ? "shown where it lands" : "never shown where it should land")")
    return matched
  }
}

/// E2E only: frames of a screen region, captured off the main thread at up to 60 a second for `seconds` (the drop-in's
/// clip). Nothing in background mode (the user's desktop is on screen there), a private run without captures, or unless
/// the run asks for screen captures (`E2ECapture.screenCaptureAllowed`): a region of the screen with no window id takes in
/// other apps' windows, and on macOS 27 with the Screen Recording grant that asks a person to let Dew "bypass the system
/// private window picker" (without the grant, the Screen Recording request), a window that takes the keyboard.
final class E2EFrameBurst: @unchecked Sendable {
  private let lock = NSLock()
  private var frames: [(at: Double, image: CGImage)] = []
  private var task: Task<Void, Never>?

  /// When the first frame was asked for (`CACurrentMediaTime`).
  private(set) var startedAt = 0.0

  /// Why `start` gives no burst (for the log).
  @MainActor
  static var skipReason: String {
    if E2EBackground.enabled { return "no frames in background mode" }
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures { return "no frames (private run)" }
    return "no frames: " + (E2ECapture.screenCaptureSkipReason ?? "no capture")
  }

  @MainActor
  static func start(rect: NSRect, seconds: Double) -> E2EFrameBurst? {
    guard !E2EBackground.enabled, !E2EPrivacy.enabled || E2EPrivacy.keepsCaptures, E2ECapture.screenCaptureAllowed, let fn = E2ECapture.createImage,
          let primary = NSScreen.screens.first else { return nil }
    // Window-server coordinates: top-left origin on the primary screen.
    let flipped = CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    let burst = E2EFrameBurst()
    nonisolated(unsafe) let capture = fn
    let start = CACurrentMediaTime()
    burst.startedAt = start
    burst.task = Task.detached(priority: .userInitiated) {
      while CACurrentMediaTime() - start < seconds {
        let t0 = CACurrentMediaTime()
        if let image = capture(flipped, 1 << 0, 0, 1 << 3)?.takeRetainedValue() { burst.add(t0 - start, image) }
        let spent = CACurrentMediaTime() - t0
        if spent < 1.0 / 60 { try? await Task.sleep(for: .seconds(1.0 / 60 - spent)) }  // a frame each 60th of a second
      }
    }
    return burst
  }

  private func add(_ at: Double, _ image: CGImage) {
    lock.withLock { frames.append((at, image)) }
  }

  /// Waits for the last frame, then keeps them as `<name>-NNN.png` with their times in `<name>-times.txt`.
  @MainActor
  func finish(_ ctx: E2EContext, name: String) async {
    await task?.value
    let all = lock.withLock { frames }
    for (i, frame) in all.enumerated() {
      if let png = E2ECapture.pngData(frame.image) {
        _ = ctx.attach(png, name: String(format: "%@-%03d.png", name, i), allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      }
    }
    let times = all.map { String(format: "%.4f", $0.at) }.joined(separator: "\n")
    _ = ctx.attach(Data(times.utf8), name: "\(name)-times.txt", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
    ctx.log("\(name): \(all.count) frames in \(String(format: "%.2f", all.last?.at ?? 0)) s")
    let steps = FolderDropIn.trace.map { "\($0.step) \(String(format: "%.3f", $0.at - startedAt))" }
    ctx.log("\(name) steps: \(steps.joined(separator: ", "))")
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// UISidebarFolderTests' helpers: the peek's names and room, and an emoji drawn whole.
extension UISuites {
  /// The name the peek shows for a page (`FolderPeekList.title`).
  @MainActor
  static func peekTitle(of page: BrowserTab) -> String { FolderPeekList.title(of: page) }

  /// The peek's room around its bubble for the shadow (`PeekBubble.margin`).
  @MainActor
  static var peekMargin: CGFloat { PeekBubble.margin }

  /// The ink size of `emoji` at `size` pt drawn in a window with room all around it, on `background` (the system font
  /// at that size, centered).
  @MainActor
  static func wholeEmojiInkSize(_ emoji: String, size: CGFloat, background: E2ECapture.Pixel) -> CGSize? {
    let canvas = CGSize(width: size + 30, height: size + 30)
    let color = NSColor(srgbRed: CGFloat(background.r) / 255, green: CGFloat(background.g) / 255, blue: CGFloat(background.b) / 255, alpha: 1)
    let host = EmojiCanvas(frame: CGRect(origin: .zero, size: canvas))
    host.text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: size)])
    host.background = color
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: canvas), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let image = rep.cgImage else { return nil }
    let repScale = CGFloat(rep.pixelsWide) / canvas.width
    return inkSize(image, area: CGRect(origin: .zero, size: canvas), scale: repScale, background: background)
  }

  private final class EmojiCanvas: NSView {
    var text = NSAttributedString()
    var background = NSColor.clear
    override func draw(_ dirtyRect: NSRect) {
      background.setFill()
      bounds.fill()
      let size = text.size()
      text.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
  }
}
