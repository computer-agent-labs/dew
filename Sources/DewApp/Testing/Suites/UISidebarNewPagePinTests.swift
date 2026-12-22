#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The New Page button kept in view (`StickyCreatePageRow`): it's the first row under the workspace's hairline;
/// scrolled past, a copy
/// sticks on the list's top edge, takes the click, and the pages under it can't be clicked or hovered; under a Pinned
/// section longer than the window a copy sits on the list's bottom edge instead. A New Page opens right under it.
extension UISuites {
  func addNewPagePinTests(_ s: E2ESuite) {
    s.test("sidebar: the New Page button is the first row under the hairline, sticks to the top edge when scrolled past, and a new page opens right under it",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Long", tree: (1...40).map { ("\($0)", []) })
      let o = t.order
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      let table = try ctx.unwrap(list.table, "table")
      // `workspace(…)` only waits for the rows of short lists.
      try await ctx.waitUntil("every page has a row", timeout: 3) { o.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil } }
      try await ctx.clickRow(d, w, o[0])
      try await ctx.waitUntil("first page displayed", timeout: 3) { ctx.isDisplayed(d, w, o[0]) }
      @MainActor func createRow() -> NSRect? {
        list.rows.firstIndex { $0.debugID == "create.main" }.map { table.rect(ofRow: $0) }
      }

      // At the top of the list: the hairline, then the button in its own place, then the pages. Nothing pinned.
      ctx.expectEqual(Array(list.rows.prefix(2).map(\.debugID)), ["actions", "create.main"],
                      "the hairline, then the New Page button")
      ctx.expectEqual(list.rows.dropFirst(2).first?.tab?.id.uuidString, o[0], "the first page right under it")
      try await ctx.waitUntil("the button in its own place, in view", timeout: 3) {
        container.sticky == nil && container.main.label == nil && createRow().map { table.visibleRect.contains($0) } == true
      }

      // Wheel down the list: the hairline and the button scroll past the top edge and their copy sticks there.
      let listCenter = container.convert(NSPoint(x: container.bounds.midX, y: container.bounds.midY), to: nil)
      E2EInput.scroll(dy: -400, at: listCenter, in: w)
      try await ctx.waitUntil("scrolled down: the button stuck on the top edge", timeout: 3) {
        container.main.label?.section == .main && container.main.label?.top == 0
      }
      let label = try ctx.unwrap(container.main.label, "the stuck button")
      // The hairline's row is the list's first (no pinned pages): its top-of-list height.
      ctx.expectEqual(label.height, WorkspaceActionsRow.rowHeight(atTop: true) + RowSize.pitch, "the hairline's row and a page row")
      ctx.expect(container.sticky == nil, "not on the bottom edge too")
      let stuck = container.convert(NSRect(x: 0, y: label.top, width: container.bounds.width, height: label.height), to: nil)
      // On the button: the unit's lower row.
      let point = NSPoint(x: stuck.minX + 70, y: stuck.minY + RowSize.pitch / 2)
      let hit = w.contentView.flatMap { $0.hitTest($0.superview?.convert(point, from: nil) ?? point) }
      ctx.expect(hit.map { $0.isDescendant(of: container) && !$0.isDescendant(of: container.scroll) } ?? false,
                 "a click there reaches the stuck button, not a page under it", "\(hit.map { String(describing: type(of: $0)) } ?? "nil")")
      if NSApp.isActive || E2EBackground.enabled {   // background mode: the test's own pointer (`E2EVirtualPointer`)
        await E2EInput.hover(to: point, in: w)
        await ctx.sleep(0.3)
        let hovered = app.currentWorkspace?.liveState.hoveringTab
        ctx.expect(hovered == nil, "no page under it is hovered", hovered.map { ctx.name(d, $0.id.uuidString) } ?? "")
      } else {
        ctx.log("hover not checked (the app inactive: no real pointer)")
      }

      // A scroll with the pointer on the stuck button scrolls the list (the copy is outside the scroll view).
      let offset = container.scroll.contentView.bounds.minY
      E2EInput.scroll(dy: -80, at: point, in: w)
      try await ctx.waitUntil("a scroll over the stuck button moves the list", timeout: 2) {
        container.scroll.contentView.bounds.minY > offset + 20
      }
      ctx.expect(container.main.label?.top == 0, "it stays on the top edge")

      // A click on it opens a New Page first in the list, right under the button, and the list shows it.
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("a New Page was opened", timeout: 3) { ctx.order(d, t.ws).count == o.count + 1 }
      let added = try ctx.unwrap(ctx.order(d, t.ws).first { !o.contains($0) }, "new page")
      ctx.expectEqual(ctx.order(d, t.ws).first, added, "first in the list")
      ctx.expectEqual(d.e2eActiveTabID(), added, "and selected")
      try await ctx.waitUntil("the new page's row is in sight", timeout: 3) { d.e2eSidebarRowFrame(tabID: added) != nil }
      ctx.expectEqual(Array(list.rows.prefix(2).map(\.debugID)), ["actions", "create.main"],
                      "the button stays with a fresh New Page there")
      ctx.expectEqual(list.rows.dropFirst(2).first?.tab?.id.uuidString, added, "the new page right under the button")
      // Esc in the new page's command bar discards the page: the list as it was, the button still there.
      if let c = E2EDrivers.commands, c.e2eIsCommandBarOpen {
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("command bar closed", timeout: 3) { c.e2ePresentedModalID == nil }
        try await ctx.waitUntil("the New Page is gone", timeout: 3) { ctx.order(d, t.ws) == o }
        ctx.expect(list.rows.contains { $0.debugID == "create.main" }, "the button is still there")
      }
      ctx.checkTree(d, "after the New Page button")
    }

    // Found (with a screenshot): at launch, and going to some workspaces, the list stopped halfway
    // down the sidebar with the New Page row pinned under it and nothing below. The list had grown in one step (the
    // window coming up at its size, a workspace without favorites after one with them), and the sticky was read again
    // against the part's previous height, so it stayed where it was until the list was scrolled. The
    // button is on the bottom edge only under a Pinned section longer than the list.
    s.test("sidebar: under a long Locked section the hairline and New Page button stay in view under it, the Locked pages scrolling in their own part, as the list grows or shrinks",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // A private workspace shows the shared set's favorites: a real profile's copy has some.
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      /// Locks the first 36 of the workspace's 40 pages: a Pinned section longer than the list.
      @MainActor func pinMost(_ tree: E2ETree) throws {
        for id in tree.order.prefix(36) {
          let tab = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "page")
          if !tab.pinned { app.actions.togglePin(tab, notify: false) }
        }
      }
      let t = try await ctx.workspace(d, "Long resize", tree: (1...40).map { ("\($0)", []) })
      try pinMost(t)
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      ctx.expectEqual(ctx.order(d, t.ws), t.order, "the locked pages first, in their order")
      ctx.expectEqual(list.rows.firstIndex { $0.debugID == "actions" }, 36, "the hairline under the Locked section")
      ctx.expectEqual(list.rows.firstIndex { $0.debugID == "create.main" }, 37, "then the New Page button")
      await d.e2eSelectTab(id: t.order[0])
      /// The Locked pages in their own part, scrolling there (`SidebarSectionShares`), and right under it Main's part
      /// with the hairline and the New Page button in their own places at its top, in view.
      @MainActor func underLocked() -> Bool {
        let pinnedRows = (container.pinned.scroll.documentView as? NSTableView).map { $0.numberOfRows > 0 ? $0.rect(ofRow: $0.numberOfRows - 1).maxY : 0 } ?? 0
        let unit = TabListRowMetrics.actionsRowHeight(atTop: false) + RowSize.pitch
        return container.pinnedHeight > 0 && pinnedRows > container.pinnedHeight + 0.5
          && abs(container.main.frame.minY - container.pinnedHeight) < 0.5 && container.main.frame.height >= unit - 0.5
          && container.main.scroll.contentView.bounds.minY < 0.5 && container.sticky == nil
      }
      @MainActor func state() -> String {
        "list \(container.bounds.height) pt, Locked part \(container.pinnedHeight) pt, Main's part \(container.main.frame.minY) + \(container.main.frame.height) pt, Main scrolled \(container.main.scroll.contentView.bounds.minY) pt"
      }
      try await ctx.waitUntil("the hairline and New Page under the Locked part", timeout: 3) { underLocked() }
      // The Locked pages scroll directly under the workspace title.
      let scroll = container.pinned.scroll
      @MainActor func checkTop(_ offset: CGFloat) {
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: offset))
        scroll.reflectScrolledClipView(clip)
        ctx.expect(container.pinned.label == nil && abs(clip.bounds.minY - offset) < 0.5, "scrolled to \(offset) with no stuck header")
        let mask = scroll.layer?.mask as? CAGradientLayer
        let alpha = (mask?.colors as? [CGColor])?.first?.alpha ?? 1
        ctx.expect(offset > 0 ? alpha < 1 : alpha == 1, "the top edge fades only while scrolled", "offset \(offset), alpha \(alpha)")
      }
      checkTop(12)
      checkTop(0)
      let frame = w.frame
      defer { w.setFrame(frame, display: true) }
      for (label, dh) in [("shorter", -200.0), ("taller again", 200.0)] {
        try ctx.require(underLocked(), "\(label): under the Locked part before", state())
        let before = container.bounds.height
        var f = w.frame
        f.size.height += dh
        f.origin.y -= dh
        w.setFrame(f, display: true)
        try await ctx.waitUntil("the list is \(label)", timeout: 3) { abs(container.bounds.height - (before + dh)) < 1 }
        // Nothing scrolls the list here: a stale split stays put.
        let settled = await ctx.poll(timeout: 1) { underLocked() }
        ctx.expect(settled, "\(label): still under the Locked part, in view", state())
      }

      // The same growth from a workspace switch: a workspace whose set of favorites is empty shows none (only while a
      // page is dragged), so its list starts higher up. The other workspace is on a profile of its own, with a favorite
      // in that profile's set: the private one opens the shared set, which stays empty. The favorite is made from a page
      // of a workspace of its own on the profile, so the two lists keep their pages.
      let profile = app.actions.createProfile(name: "E2E Applets \(Int.random(in: 1000...9999))")
      ctx.onCleanup { app.actions.deleteProfile(profile.id) }
      let kept = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: kept) }
      let source = try await ctx.workspace(d, "Favorite source", tree: [("f", [])])
      let sourceWS = try ctx.unwrap(UUID(uuidString: source.ws).flatMap(app.library.workspace(withID:)), "source workspace")
      app.actions.setProfile(profile.id, for: sourceWS)
      let favorite = try ctx.unwrap(source.byName["f"].flatMap(UUID.init(uuidString:)).flatMap(app.library.tab(withID:)), "page f")
      ctx.expect(app.actions.makeFavorite(favorite), "f a favorite on the profile")
      let shared = try await ctx.workspace(d, "Long applets", tree: (1...40).map { ("\($0)", []) })
      try pinMost(shared)
      let sharedWS = try ctx.unwrap(UUID(uuidString: shared.ws).flatMap(app.library.workspace(withID:)), "workspace with applets")
      app.actions.setProfile(profile.id, for: sharedWS)
      // The switches below start from it, its favorites shown (their drop frame is written after the layout that makes
      // room for them).
      await d.e2eSelectWorkspace(id: shared.ws)
      try await ctx.waitUntil("the profile's favorites shown", timeout: 3) {
        d.e2eCurrentWorkspaceID() == shared.ws && app.sidebar.dropFrames.favorites != nil
      }
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      ws.isPrivate = true
      defer { ws.isPrivate = false }
      for (label, tree, favorites) in [("without applets", t, false), ("with applets", shared, true), ("without applets again", t, false)] {
        let before = container.bounds.height
        await d.e2eSelectWorkspace(id: tree.ws)
        // The first page active: the list at its top, so nothing scrolls it to the active page.
        await d.e2eSelectTab(id: tree.order[0])
        try await ctx.waitUntil("\(label): current, the applets \(favorites ? "shown" : "gone")", timeout: 3) {
          d.e2eCurrentWorkspaceID() == tree.ws && (app.sidebar.dropFrames.favorites != nil) == favorites
        }
        // Read once the list has its new height: before it, the old split still matches the old one.
        try await ctx.waitUntil("\(label): the list is \(favorites ? "shorter" : "taller")", timeout: 3) {
          favorites ? container.bounds.height < before - 1 : container.bounds.height > before + 1
        }
        let settled = await ctx.poll(timeout: 1) { underLocked() }
        ctx.expect(settled, "\(label): under the Locked part, in view", state())
      }

      // A click on the button opens a page right under the hairline, after the Pinned section.
      await d.e2eSelectWorkspace(id: shared.ws)
      await d.e2eSelectTab(id: shared.order[0])
      try await ctx.waitUntil("back under the Locked part", timeout: 3) { underLocked() }
      let mainTable = try ctx.unwrap(container.main.scroll.documentView as? NSTableView, "Main's table")
      let buttonRow = try ctx.unwrap((0..<mainTable.numberOfRows).first { list.row($0, in: mainTable)?.debugID == "create.main" }, "the button's row")
      let button = mainTable.convert(mainTable.rect(ofRow: buttonRow), to: nil)
      await E2EInput.click(at: NSPoint(x: button.minX + 70, y: button.midY), in: w)
      try await ctx.waitUntil("a New Page was opened", timeout: 3) { ctx.order(d, shared.ws).count == shared.order.count + 1 }
      let added = try ctx.unwrap(ctx.order(d, shared.ws).first { !shared.order.contains($0) }, "new page")
      ctx.expectEqual(ctx.order(d, shared.ws).firstIndex(of: added), 36, "right after the Locked section, before the unlocked pages")
      try await ctx.waitUntil("Main's part shows it, the button in its own place above it", timeout: 3) {
        container.sticky == nil && d.e2eSidebarRowFrame(tabID: added) != nil
      }
      if let c = E2EDrivers.commands, c.e2eIsCommandBarOpen {
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("command bar closed", timeout: 3) { c.e2ePresentedModalID == nil }
      }
      ctx.checkTree(d, "after the New Page button under a long Locked section")
    }

    // Main's title stays while scrolling. Scrolled into the Pinned section, Main's
    // title sticks alone on the top edge; scrolled past the line, the line and New Page stick under it.
    s.test("sidebar: scrolled into the Locked section its part keeps Main's title stuck on its top edge; Main's part past its line sticks the line and New Page",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Stuck title", tree: (1...34).map { ("\($0)", []) })
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      // Two side pages (Main gets its title), then fifteen pinned ones above the line.
      for id in t.order.suffix(2) { if let tab = UUID(uuidString: id).flatMap(app.findTab) { app.actions.toggleTabInSideView(tab) } }
      for id in t.order.prefix(15) {
        let tab = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "page")
        if !tab.pinned { app.actions.togglePin(tab, notify: false) }
      }
      try await ctx.waitUntil("Main's title, then the Locked section", timeout: 3) {
        list.rows.first?.debugID == "header.main" && list.rows.firstIndex { $0.debugID == "actions" } == 16
      }
      let title = TabListDividerView.height(atTop: true)
      // Main's title and the Locked pages are the Pinned part, the line, New Page and the other pages Main's
      // (`TabListContainerView.pinned`), each scrolling on its own.
      let pinnedTable = try ctx.unwrap(container.pinned.scroll.documentView as? NSTableView, "the Pinned part's table")
      try await ctx.waitUntil("the Locked pages in their own part", timeout: 3) {
        container.pinnedHeight > 0 && pinnedTable.numberOfRows > 0
          && pinnedTable.rect(ofRow: pinnedTable.numberOfRows - 1).maxY > container.pinnedHeight + 0.5
      }
      @MainActor func scroll(_ part: TabListContainerView.Part, to y: CGFloat) {
        let clip = part.scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        part.scroll.reflectScrolledClipView(clip)
      }

      scroll(container.pinned, to: 120)
      try await ctx.waitUntil("into the locked pages: the title stuck alone", timeout: 3) {
        container.pinned.label?.section == .main && abs((container.pinned.label?.height ?? 0) - title) < 0.5
      }
      ctx.expect(container.main.label == nil, "Main's part, not scrolled, sticks nothing")
      ctx.capture(w, "stuck-title-alone")

      scroll(container.main, to: 60)
      let unit = WorkspaceActionsRow.rowHeight(atTop: false) + RowSize.pitch
      try await ctx.waitUntil("Main's part past the line: the line and New Page stuck", timeout: 3) {
        abs((container.main.label?.height ?? 0) - unit) < 0.5
      }
      ctx.expect(container.pinned.label?.section == .main, "the title stays stuck above")
      ctx.capture(w, "stuck-title-and-unit")

      scroll(container.pinned, to: 0)
      scroll(container.main, to: 0)
      try await ctx.waitUntil("at the top: nothing stuck", timeout: 3) { container.main.label == nil && container.pinned.label == nil }
    }

    // The Pinned pages and Main's others are two scroll parts, and one section to use: a drop on Main's label is the top of
    // the pages under New Page, picking a page up moves no row, and a workspace opens with each part at its top.
    s.test("sidebar: with a long Locked section picking a page up moves no row, one dropped on Main's label lands under New Page, unlocked, and a workspace opens with the part without its page in front at its top",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      @MainActor func offset(_ part: TabListContainerView.Part) -> CGFloat { part.scroll.contentView.bounds.minY }
      /// A workspace of 40 pages, its first `locked` locked and the 37th in front.
      @MainActor func workspace(_ name: String, locked: Int = 36) async throws -> E2ETree {
        let t = try await ctx.workspace(d, name, tree: (1...40).map { ("\(name)\($0)", []) })
        for id in t.order.prefix(locked) { if let tab = adapter.tab(id), !tab.pinned { app.actions.togglePin(tab, notify: false) } }
        await d.e2eSelectTab(id: t.order[36])
        try await ctx.waitUntil("\(name): the Locked pages scroll in their part", timeout: 3) {
          list.rows.firstIndex { $0.debugID == "actions" } == locked && container.pinnedHeight > 0
            && (list.pinTable.map { $0.rect(ofRow: 35).maxY } ?? 0) > container.pinnedHeight + 0.5
        }
        await E2EInput.settle(0.3)
        return t
      }
      let a = try await workspace("A")
      @MainActor func pickUp(_ id: String) async throws -> E2EDragGesture {
        try await ctx.env.ensureForeground(w)
        let src = try ctx.unwrap(await ctx.rowFrame(d, id), "the page's row")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y), duration: 0.08)
        try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
        await g.hover(0.2)
        return g
      }

      // No side pages: the drag's empty Side section goes under Main's rows, taking no room from the parts.
      let pinnedBefore = container.pinnedHeight
      let rowBefore = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: a.order[36]), "the first unlocked page's row")
      var g = try await pickUp(a.order[37])
      ctx.expectEqual(container.pinnedHeight, pinnedBefore, "the Locked part keeps its height")
      ctx.expect(d.e2eSidebarRowFrame(tabID: a.order[36]).map { abs($0.minY - rowBefore.minY) < 1 } == true, "no row moved",
                 "\(rowBefore.minY) → \(d.e2eSidebarRowFrame(tabID: a.order[36])?.minY ?? -1)")
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }

      // Two side pages bring Main's label, in the Locked pages' part.
      for id in a.order.suffix(2) { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
      try await ctx.waitUntil("Main's label", timeout: 3) { list.rows.first?.debugID == "header.main" }
      await d.e2eSelectTab(id: a.order[36])
      await E2EInput.settle(0.3)
      let side = a.order[39]
      g = try await pickUp(side)
      let label = try ctx.unwrap(list.rowRectInWindow(0), "Main's label")
      await g.move(to: NSPoint(x: label.midX, y: label.midY), duration: 0.35)
      await g.hover(0.15)
      ctx.expectEqual(adapter.dragHoveredTarget(), "createPage", "Main's label stands for New Page")
      await g.release()
      try await ctx.waitUntil("the page is in Main", timeout: 3) { ctx.tab(d, side)?.area == .main }
      ctx.expectEqual(adapter.tab(side)?.pinned, false, "not locked")
      ctx.expectEqual(ctx.order(d, a.ws).firstIndex(of: side), 36, "first under New Page")

      // The Locked pages scrolled down, then another workspace: its Locked pages from the first.
      let clip = container.pinned.scroll.contentView
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 300))
      container.pinned.scroll.reflectScrolledClipView(clip)
      ctx.expect(offset(container.pinned) > 200, "scrolled into the Locked pages")
      let b = try await workspace("B")
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), b.ws, "the other workspace")
      ctx.expect(abs(offset(container.pinned)) < 0.5, "its Locked pages from their top", "\(offset(container.pinned)) pt")
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 300))
      container.pinned.scroll.reflectScrolledClipView(clip)
      await d.e2eSelectWorkspace(id: a.ws)
      try await ctx.waitUntil("back, the Locked pages from their top", timeout: 3) {
        d.e2eCurrentWorkspaceID() == a.ws && abs(offset(container.pinned)) < 0.5
      }

      // Every page locked: the drag's drop area for the empty Main takes no room from them either, and one let go where
      // it was picked up stays there.
      let c = try await workspace("C", locked: 40)
      let last = try ctx.unwrap(c.order.last { (d.e2eSidebarRowFrame(tabID: $0)?.height ?? 0) > RowSize.pitch - 1 }, "the last Locked page in view")
      let allPinned = container.pinnedHeight
      g = try await pickUp(last)
      ctx.expectEqual(container.pinnedHeight, allPinned, "every page locked: the Locked part keeps its height")
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      ctx.expectEqual(ctx.order(d, c.ws), c.order, "let go in its place: nothing moved")
      ctx.expectEqual(adapter.tab(last)?.pinned, true, "still locked")

      // As many as just leave room for the drag's Side section: its drop area doesn't grow into theirs.
      let dragRows = TabListRowMetrics.actionsRowHeight(atTop: false) + RowSize.pitch + TabListRowMetrics.dividerHeight(atTop: false)
        + TabListRowMetrics.emptyDropAreaHeight(for: .side, width: list.table?.bounds.width ?? 0)
      let count = Int((container.bounds.height - dragRows) / RowSize.pitch)
      let e = try await ctx.workspace(d, "E", tree: (1...count).map { ("E\($0)", []) })
      for id in e.order { if let tab = adapter.tab(id), !tab.pinned { app.actions.togglePin(tab, notify: false) } }
      try await ctx.waitUntil("E: every page locked", timeout: 3) { list.rows.firstIndex { $0.debugID == "actions" } == count }
      await E2EInput.settle(0.3)
      let fitting = container.pinnedHeight
      ctx.log("\(count) locked pages: \(fitting) pt, \(container.bounds.height - fitting - dragRows) pt free with the drag's rows")
      g = try await pickUp(try ctx.unwrap(e.order.last, "the last page"))
      ctx.expectEqual(container.pinnedHeight, fitting, "a list that just fits: the Locked part keeps its height")
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      ctx.expect(e.order.allSatisfy { adapter.tab($0)?.pinned == true }, "every page still locked")
    }

    // Speed: a scroll step reads the pinned New Page row and the stuck labels again only
    // when it crosses an edge where they change; every step still shows what a fresh reading gives. With the Pinned
    // section and with Classic sidebar on (the sidebar as before it). `DEW_STUCK_LABELS_EVERY_STEP=1` reads on every
    // step, as before.
    s.test("sidebar: scrolling 500 pt through 200 pages reads the stuck labels and the pinned row only where an edge crosses, and each step shows the right ones",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let was = app.preferences.pinnedSectionForTests
      ctx.onCleanup {
        app.preferences.pinnedSectionForTests = was
        await E2EInput.settle(0.3)
      }
      let t = try await ctx.workspace(d, "Stuck labels", tree: (1...200).map { ("\($0)", []) })
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("every page has a row", timeout: 5) {
        t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      // Two side pages (Main gets its title), then thirty pinned ones (with the Pinned section, a section longer than the
      // list: New Page pins on the bottom edge first).
      for id in t.order.suffix(2) { if let tab = UUID(uuidString: id).flatMap(app.findTab) { app.actions.toggleTabInSideView(tab) } }
      for id in t.order.prefix(30) {
        let tab = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "page")
        if !tab.pinned { app.actions.togglePin(tab, notify: false) }
      }
      let clip = container.main.scroll.contentView
      @MainActor func scroll(to y: CGFloat) {
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        container.main.scroll.reflectScrolledClipView(clip)
      }
      for pinned in [true, false] {
        let mode = pinned ? "Locked section" : "Classic sidebar"
        app.preferences.pinnedSectionForTests = pinned
        try await ctx.waitUntil("\(mode): the list made", timeout: 3) { PinnedSection.isEnabled == pinned && list.rows.count > 200 }
        await ctx.sleep(0.3)   // past the list's tidy-up after a change
        scroll(to: 0)
        await ctx.sleep(0.1)
        ctx.expect(list.stickyMatchesFreshReading(), "\(mode): at the top, the right pin and labels")
        let updates0 = SidebarCellCounters.stickyUpdates, skips0 = SidebarCellCounters.stickySkips
        var wrong: [CGFloat] = []
        let steps = 50
        for step in 1...steps {
          scroll(to: CGFloat(step) * 10)   // 500 pt in 10 pt steps (a trackpad's)
          if !list.stickyMatchesFreshReading() { wrong.append(clip.bounds.minY) }
        }
        let updates = SidebarCellCounters.stickyUpdates - updates0, skips = SidebarCellCounters.stickySkips - skips0
        ctx.log("\(mode): \(steps) scroll steps, \(updates) readings, \(skips) kept"
                + (SidebarDragFixes.stuckLabelsEveryStep ? " (DEW_STUCK_LABELS_EVERY_STEP: one per step)" : ""))
        ctx.expect(wrong.isEmpty, "\(mode): every step shows what a fresh reading gives", "wrong at \(wrong)")
        ctx.expect(abs(clip.bounds.minY - 500) < 0.5, "\(mode): scrolled 500 pt", "\(clip.bounds.minY)")
        if pinned { ctx.expect(container.main.label != nil, "\(mode): scrolled down, Main's title is stuck on the top edge") }
        if SidebarDragFixes.stuckLabelsEveryStep {
          ctx.expect(updates >= steps, "\(mode): with the switch on, a reading per step", "\(updates) readings")
        } else {
          ctx.expect(updates * 2 <= steps, "\(mode): readings only where an edge crosses, not per step", "\(updates) readings, \(skips) kept")
          ctx.expect(skips > 0, "\(mode): steps kept the pin and labels", "\(skips)")
        }
        // Back to the top in one jump: nothing stuck there, and still what a fresh reading gives.
        scroll(to: 0)
        ctx.expect(list.stickyMatchesFreshReading(), "\(mode): back at the top, the right pin and labels")
        ctx.expect(container.main.label == nil, "\(mode): at the top, nothing stuck")
      }
    }

    // Classic sidebar turns both features off: on, the sidebar is as before the
    // Pinned section; off, the Pinned section is back, its pinned pages above the line.
    s.test("sidebar: with Classic sidebar on the list is as before the Locked section, and turning it off brings the section back",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarSwitchShown()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let wasClassic = app.preferences.classicSidebar, wasOrdered = app.preferences.orderedPinnedTabList
      ctx.onCleanup {
        app.setBoolPreference(.classicSidebar, wasClassic)
        app.preferences.orderedPinnedTabList = wasOrdered
      }
      // (Without "Keep pinned pages on top", which a real profile may have on: then locking orders, as before.)
      app.preferences.orderedPinnedTabList = false
      let t = try await ctx.workspace(d, "Classic sidebar", tree: [("a", []), ("b", []), ("c", [])])
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let c = try ctx.unwrap(UUID(uuidString: t["c"]).flatMap(app.findTab), "page c")

      app.setBoolPreference(.classicSidebar, true)
      try await ctx.waitUntil("Classic sidebar: no line among the rows, New Page last", timeout: 3) {
        PinnedSection.isEnabled == false && !list.rows.contains { $0.debugID == "actions" } && list.rows.last?.debugID == "create.main"
      }
      // Shown in the sidebar's next layout pass after the flip (`Sidebar.layout`: hidden with the Pinned section).
      try await ctx.waitUntil("the line above the list", timeout: 2) { E2EViewFrames.frame("sidebar.workspaceActions", in: w) != nil }
      app.actions.togglePin(c, notify: false)
      await ctx.sleep(0.3)   // past the list's tidy-up after a change (`Workspace.scheduleFolderNormalize`)
      ctx.expectEqual(ctx.order(d, t.ws), t.order, "locking moves nothing")
      ctx.expectEqual(list.rows.compactMap(\.tab?.id.uuidString).suffix(3), t.order, "nor shows it first")
      ctx.checkTree(d, "with Classic sidebar on")
      ctx.expect(try ctx.unwrap(c.workspace, "workspace").tabs.filter(PinnedSection.isClearTarget).count == 2, "Clear would close the two others")
      ctx.capture(w, "classic-sidebar-on")

      app.setBoolPreference(.classicSidebar, false)
      try await ctx.waitUntil("off: the locked page above the line, New Page under it", timeout: 3) {
        PinnedSection.isEnabled && Array(list.rows.compactMap(\.tab?.id.uuidString).prefix(1)) == [t["c"]]
          && list.rows.firstIndex { $0.debugID == "actions" } != nil
      }
      ctx.expectEqual(ctx.order(d, t.ws).first, t["c"], "the locked page first in the list")
      ctx.capture(w, "classic-sidebar-off")
      ctx.checkTree(d, "after turning Classic sidebar off")
    }
  }
}
