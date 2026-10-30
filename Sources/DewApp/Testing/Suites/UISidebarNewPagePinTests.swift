import AppKit
import DewCore

/// The New Page row pinned to the list's bottom edge (2026-10-01; `StickyCreatePageRow`): in a list longer than
/// the window it stays in sight and takes the click, the pages behind it can't be clicked or hovered, a scroll over it
/// scrolls the list, and scrolled to the end of the list it's back in its own place under the last page.
extension UISuites {
  func addNewPagePinTests(_ s: E2ESuite) {
    s.test("sidebar: in a long list the New Page row stays on the bottom edge, takes the click, and is in its place at the end",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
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

      // At the top of the list: pinned on the bottom edge, its own place below the visible pages.
      try await ctx.waitUntil("the New Page row pinned", timeout: 3) { container.pin?.section == .main }
      let pin = try ctx.unwrap(container.pin, "pin")
      ctx.log("list \(NSStringFromSize(container.bounds.size)), pinned at \(pin.top) (\(pin.height) pt), visible pages to \(table.visibleRect.maxY), own place at \(createRow()?.minY ?? -1)")
      ctx.expectEqual(pin.top, container.bounds.height - pin.height, "on the list's bottom edge")
      ctx.expect((createRow()?.minY ?? 0) >= table.visibleRect.maxY, "its own place is below the visible pages")
      let pinned = container.convert(NSRect(x: 0, y: pin.top, width: container.bounds.width, height: pin.height), to: nil)
      let visiblePages = table.convert(table.visibleRect, to: nil)
      ctx.expect(visiblePages.minY >= pinned.maxY - 0.5, "no page is visible behind it",
                 "pages to y \(visiblePages.minY), pinned row to y \(pinned.maxY) (window coordinates)")
      let point = NSPoint(x: pinned.minX + 70, y: pinned.midY)
      let hit = w.contentView.flatMap { $0.hitTest($0.superview?.convert(point, from: nil) ?? point) }
      ctx.expect(hit.map { $0.isDescendant(of: container) && !$0.isDescendant(of: container.scroll) } ?? false,
                 "a click there reaches the pinned row, not a page behind it", "\(hit.map { String(describing: type(of: $0)) } ?? "nil")")
      if NSApp.isActive || E2EBackground.enabled {   // background mode: the test's own pointer (`E2EVirtualPointer`)
        await E2EInput.hover(to: point, in: w)
        await ctx.sleep(0.3)
        let hovered = app.currentWorkspace?.liveState.hoveringTab
        ctx.expect(hovered == nil, "no page behind it is hovered", hovered.map { ctx.name(d, $0.id.uuidString) } ?? "")
      } else {
        ctx.log("hover not checked (the app inactive: no real pointer)")
      }

      // A scroll with the pointer on the pinned row scrolls the list (the row is outside the scroll view).
      let offset = container.scroll.contentView.bounds.minY
      E2EInput.scroll(dy: -80, at: point, in: w)
      try await ctx.waitUntil("a scroll over the pinned row moves the list", timeout: 2) {
        container.scroll.contentView.bounds.minY > offset + 20
      }

      // Wheel to the end of the list: the row is back in its own place, under the last page.
      let listCenter = container.convert(NSPoint(x: container.bounds.midX, y: container.bounds.midY / 2), to: nil)
      for _ in 0..<12 where container.pin != nil {
        E2EInput.scroll(dy: -400, at: listCenter, in: w)
        await ctx.sleep(0.12)
      }
      try await ctx.waitUntil("scrolled to the end: the row is in its own place", timeout: 3) {
        container.pin == nil && createRow().map { table.visibleRect.contains($0) } == true
      }
      ctx.expect(d.e2eSidebarRowFrame(tabID: o[o.count - 1]) != nil, "the last page shows above it")

      // A little way back up, it pins again.
      E2EInput.scroll(dy: 120, at: listCenter, in: w)
      try await ctx.waitUntil("scrolled back up: pinned again", timeout: 3) {
        container.pin.map { $0.top == container.bounds.height - $0.height } == true
      }

      // A click on the pinned row opens a New Page at the end of the list, shown in the list.
      let pinnedNow = try ctx.unwrap(container.pin, "pin")
      let rowInWindow = container.convert(NSRect(x: 0, y: pinnedNow.top, width: container.bounds.width, height: pinnedNow.height), to: nil)
      await E2EInput.click(at: NSPoint(x: rowInWindow.minX + 70, y: rowInWindow.midY), in: w)
      try await ctx.waitUntil("a New Page was opened", timeout: 3) { ctx.order(d, t.ws).count == o.count + 1 }
      let added = try ctx.unwrap(ctx.order(d, t.ws).first { !o.contains($0) }, "new page")
      ctx.expectEqual(ctx.order(d, t.ws).last, added, "at the end of the list")
      ctx.expectEqual(d.e2eActiveTabID(), added, "and selected")
      try await ctx.waitUntil("the new page's row is in sight", timeout: 3) { d.e2eSidebarRowFrame(tabID: added) != nil }
      ctx.expect(container.pin == nil, "a fresh New Page hides the button, so nothing is pinned")
      // Esc in the new page's command bar discards the page: the button is back, pinned or in its place.
      if let c = E2EDrivers.commands, c.e2eIsCommandBarOpen {
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("command bar closed", timeout: 3) { c.e2ePresentedModalID == nil }
        try await ctx.waitUntil("the New Page row is in sight again", timeout: 3) {
          container.pin != nil || createRow().map { table.visibleRect.contains($0) } == true
        }
      }
      ctx.checkTree(d, "after the pinned New Page row")
    }

    // Found (with a screenshot): at launch, and going to some workspaces, the list stopped halfway
    // down the sidebar with the New Page row pinned under it and nothing below. The list had grown in one step (the
    // window coming up at its size, a workspace without applets after one with them), and the pin was read again
    // against the part's previous height, so it stayed where it was until the list was scrolled.
    s.test("sidebar: a list that grows or shrinks at once keeps its pinned New Page row on its bottom edge",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // A private workspace shows the shared set's applets: a real profile's copy has some.
      Self.isolatePrivateAppletFixtures(ctx, app)
      let t = try await ctx.workspace(d, "Long resize", tree: (1...40).map { ("\($0)", []) })
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      try await ctx.waitUntil("the New Page row pinned", timeout: 3) { container.pin?.section == .main }
      let frame = w.frame
      defer { w.setFrame(frame, display: true) }
      @MainActor func onBottomEdge() -> Bool {
        guard let pin = container.pin else { return false }
        return abs(pin.top - (container.bounds.height - pin.height)) < 0.5 && abs(container.scroll.frame.height - pin.top) < 0.5
      }
      @MainActor func state() -> String {
        "list \(container.bounds.height) pt, pinned at \(container.pin.map { "\($0.top)" } ?? "nil"), pages to \(container.scroll.frame.height)"
      }
      for (label, dh) in [("shorter", -200.0), ("taller again", 200.0)] {
        // Each step from a right pin: a wrong one left by the step before would be corrected by this one.
        list.updatePinnedRow()
        try ctx.require(onBottomEdge(), "\(label): pinned on the bottom edge before", state())
        let before = container.bounds.height
        var f = w.frame
        f.size.height += dh
        f.origin.y -= dh
        w.setFrame(f, display: true)
        try await ctx.waitUntil("the list is \(label)", timeout: 3) { abs(container.bounds.height - (before + dh)) < 1 }
        // Nothing scrolls the list here: a stale pin stays put.
        let settled = await ctx.poll(timeout: 1) { onBottomEdge() }
        ctx.expect(settled, "\(label): pinned on the list's new bottom edge, the pages ending at its top", state())
      }

      // The same growth from a workspace switch: a private workspace shows no applets, so its list starts higher up.
      let shared = try await ctx.workspace(d, "Long applets", tree: (1...40).map { ("\($0)", []) })
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      ws.isPrivate = true
      defer { ws.isPrivate = false }
      for (label, tree, applets) in [("without applets", t, false), ("with applets", shared, true), ("without applets again", t, false)] {
        let before = container.bounds.height
        await d.e2eSelectWorkspace(id: tree.ws)
        // The first page active: the list at its top, so nothing scrolls it to the active page.
        await d.e2eSelectTab(id: tree.order[0])
        try await ctx.waitUntil("\(label): current, the applets \(applets ? "shown" : "gone")", timeout: 3) {
          d.e2eCurrentWorkspaceID() == tree.ws && (app.sidebar.dropFrames.applets != nil) == applets
        }
        // Read once the list has its new height: before it, the old pin still matches the old one.
        try await ctx.waitUntil("\(label): the list is \(applets ? "shorter" : "taller")", timeout: 3) {
          applets ? container.bounds.height < before - 1 : container.bounds.height > before + 1
        }
        let settled = await ctx.poll(timeout: 1) { onBottomEdge() }
        ctx.expect(settled, "\(label): pinned on the list's bottom edge, the pages ending at its top", state())
      }
    }
  }
}
