#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page made a subpage, or a page of its own, where it already is: its row draws the new depth
/// (`TabListController.refreshDepths`), so a subpage dragged sideways to be a page, or Remove subpage, doesn't seem
/// to go straight back. And let go over a row's middle before it lights to pair,
/// a page lands as the list showed it (`TabDragSession.attachDwell`).
extension UISuites {
  func addSubpageDropTests(_ s: E2ESuite) {
    s.test("sidebar: a page made a subpage or a page of its own where it is draws its new depth: the command bar, a drag sideways on its row both ways, and a drop into the slot shown",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")

      /// The list's row for `page` (not a preview's copy).
      @MainActor func listRow(_ page: BrowserTab) -> TabRow? {
        var found: TabRow?
        @MainActor func walk(_ view: NSView) {
          if found == nil, let row = view as? TabRow, !row.isPreview, !row.drawOnly, row.window === w, row.tab === page { found = row }
          for sub in view.subviews where found == nil { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return found
      }
      /// The page's row draws it at its depth.
      @MainActor func expectDrawn(_ page: BrowserTab, _ name: String, subpage: Bool, _ what: String) async throws {
        ctx.expectEqual(page.parent != nil, subpage, "\(what): \(name) \(subpage ? "is a subpage" : "is a page of its own")")
        // The rows' pass for the change comes at the end of the turn, or the next frame after a drag.
        try await ctx.waitUntil("\(what): \(name)'s row", timeout: 2) { listRow(page) != nil }
        await ctx.sleep(0.3)
        ctx.expectEqual(listRow(page)?.drawnAsSubpageForTesting, subpage,
                        "\(what): \(name)'s row draws it \(subpage ? "as a subpage" : "as a page of its own")")
      }

      // The command bar: Remove subpage on the shown subpage, then Make subpage on the page it now is. Each leaves the
      // page where it is in the list.
      do {
        let t = try await ctx.workspace(d, "Depth keys", tree: [("A", ["A1"]), ("B", [])])
        let a1 = try ctx.unwrap(UUID(uuidString: t["A1"]).flatMap(app.findTab), "A1")
        try await ctx.clickRow(d, w, t["A1"])
        try await ctx.waitUntil("A1 shown", timeout: 5) { app.currentWorkspace?.primaryTab === a1 }
        try await expectDrawn(a1, "A1", subpage: true, "before")
        env.run(.removeSubpage)
        try await expectDrawn(a1, "A1", subpage: false, "Remove subpage")
        env.run(.makeSubpage)
        try await expectDrawn(a1, "A1", subpage: true, "Make subpage")
      }

      /// Picks `name` up and carries it sideways on its own row, from `fromX` to `toX` of the row's width, then lets go.
      /// The drag's rows come in above it and move the list down under the pointer: the pointer goes back onto the dragged
      /// row as it shows now (the page in its own place, no other target) before it moves sideways.
      @MainActor func dragSideways(_ t: E2ETree, _ name: String, fromX: CGFloat, toX: CGFloat, subpage: Bool, capture: String) async throws {
        let page = try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), name)
        let own = TabDragSession(draggingTab: page).draggedPosition
        let src = try ctx.unwrap(await ctx.rowFrame(d, t[name]), "row \(name)")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * fromX, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + (toX < fromX ? -12 : 12), y: g.position.y), duration: 0.08)
        try await ctx.waitUntil("\(name)'s drag started", timeout: 1.5) { app.sidebar.tabDrag != nil }
        let session = try ctx.unwrap(app.sidebar.tabDrag, "the drag")
        // Where the dragged row's frame says it is and where the drag finds it can differ while the drag's rows push the list
        // (the lock's drop area stuck on Main's top edge): from the frame's middle, down and up in small steps, to the first
        // place the drag finds its own row.
        await g.hover(0.6)
        let frame = try ctx.unwrap(list.rowIndex(ofDragged: session).flatMap(list.rowRectInWindow), "\(name)'s dragged row")
        var onOwnRow = false
        var y = frame.midY
        for step in [0, -6, 6, -12, 12, -18, 18, -24, 24, -30, 30, -36, 36, -42, 42, -48, 48, -54, 54, -60, 60] where !onOwnRow {
          y = frame.midY + CGFloat(step)
          await g.move(to: NSPoint(x: frame.minX + frame.width * fromX, y: y), duration: 0.05)
          await g.hover(0.15)
          onOwnRow = session.draggedPosition == own && session.hoveredTarget == nil && session.attachTarget == nil
        }
        try ctx.require(onOwnRow, "\(name)'s pointer on its own row, in its own place",
                        "slot \(String(describing: session.draggedPosition?.tab.id)), target \(String(describing: session.hoveredTarget))")
        let row = NSRect(x: frame.minX, y: y, width: frame.width, height: 0)
        await g.move(to: NSPoint(x: row.minX + row.width * toX, y: row.minY), duration: 0.25)
        await g.hover(0.5)
        ctx.expect(session.draggedPosition == own, "\(name) still in its own place")
        ctx.expectEqual(session.draggedIsSubTab, subpage, "the list shows \(name) \(subpage ? "as a subpage" : "as a page of its own")")
        ctx.capture(w, "\(capture)-before-release")
        await g.release()
        try await expectDrawn(page, name, subpage: subpage, "dragged sideways")
        ctx.capture(w, "\(capture)-after-release")
      }

      // A reported case: a subpage dragged left on its own row, shown as a page of its own, let go there. Then back.
      do {
        let t = try await ctx.workspace(d, "Depth drag out", tree: [("A", ["A1"]), ("B", [])])
        try await ctx.clickRow(d, w, t["B"])
        await ctx.sleep(0.3)
        try await dragSideways(t, "A1", fromX: 0.6, toX: 0.1, subpage: false, capture: "sideways-out")
        try await dragSideways(t, "A1", fromX: 0.3, toX: 0.85, subpage: true, capture: "sideways-in")
      }

      // A page dropped into the slot the list showed it in, under another page, indented: the row was already there
      // during the drag, so it's kept, and draws the subpage it is now.
      do {
        let t = try await ctx.workspace(d, "Depth drop", tree: [("A", []), ("B", []), ("C", [])])
        let c = try ctx.unwrap(UUID(uuidString: t["C"]).flatMap(app.findTab), "C")
        try await ctx.clickRow(d, w, t["B"])
        await ctx.sleep(0.3)
        let src = try ctx.unwrap(await ctx.rowFrame(d, t["C"]), "row C")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.08)
        try await ctx.waitUntil("C's drag started", timeout: 1.5) { app.sidebar.tabDrag != nil }
        await g.hover(0.4)
        // A's row's foot (AppKit's y up: near its minY), off its middle, where the page would pair with A.
        let a = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: t["A"]), "row A")
        await g.move(to: NSPoint(x: a.minX + a.width * 0.85, y: a.minY + 3), duration: 0.3)
        await g.hover(0.4)
        let session = try ctx.unwrap(app.sidebar.tabDrag, "the drag")
        ctx.expectEqual(session.draggedPosition?.tab.id.uuidString, t["A"], "the slot is under A")
        ctx.expectEqual(session.draggedIsSubTab, true, "the list shows C as A's subpage")
        await g.release()
        try await expectDrawn(c, "C", subpage: true, "dropped under A")
      }

      // Shown as A's subpage, then onto A's row's middle and let go before A's row lights to pair: it lands as shown, A's
      // subpage, not A's pair.
      do {
        let t = try await ctx.workspace(d, "Depth quick", tree: [("A", []), ("B", []), ("C", [])])
        let (a, c) = (try ctx.unwrap(UUID(uuidString: t["A"]).flatMap(app.findTab), "A"),
                      try ctx.unwrap(UUID(uuidString: t["C"]).flatMap(app.findTab), "C"))
        try await ctx.clickRow(d, w, t["B"])
        await ctx.sleep(0.3)
        let src = try ctx.unwrap(await ctx.rowFrame(d, t["C"]), "row C")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.08)
        try await ctx.waitUntil("C's drag started", timeout: 1.5) { app.sidebar.tabDrag != nil }
        await g.hover(0.4)
        let foot = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: t["A"]), "row A")
        await g.move(to: NSPoint(x: foot.minX + foot.width * 0.85, y: foot.minY + 3), duration: 0.3)
        await g.hover(0.4)
        let session = try ctx.unwrap(app.sidebar.tabDrag, "the drag")
        ctx.expectEqual(session.draggedPosition?.tab.id.uuidString, t["A"], "the slot is under A")
        ctx.expectEqual(session.draggedIsSubTab, true, "the list shows C as A's subpage")
        let mid = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: t["A"]), "row A")
        await g.move(to: NSPoint(x: mid.minX + mid.width * 0.85, y: mid.midY), duration: 0.03)
        ctx.expect(session.attachTarget == nil, "A's row not lit yet")
        ctx.expectEqual(session.draggedIsSubTab, true, "still shown as A's subpage")
        ctx.capture(w, "quick-release-before-release")
        await g.release()
        try await ctx.waitUntil("the drag ended", timeout: 2) { app.sidebar.tabDrag == nil }
        await ctx.sleep(0.4)
        ctx.capture(w, "quick-release-after-release")
        ctx.expect(a.workspace?.attachedMain(of: c) == nil, "C isn't paired with A")
        ctx.expect(c.parent === a, "C is A's subpage")
        try await expectDrawn(c, "C", subpage: true, "let go before A's row lit")
      }
    }
  }
}
