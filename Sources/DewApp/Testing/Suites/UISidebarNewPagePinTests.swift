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
      if NSApp.isActive && !E2EBackground.enabled {
        await E2EInput.hover(to: point, in: w)
        await ctx.sleep(0.3)
        let hovered = app.currentWorkspace?.liveState.hoveringTab
        ctx.expect(hovered == nil, "no page behind it is hovered", hovered.map { ctx.name(d, $0.id.uuidString) } ?? "")
      } else {
        ctx.log("hover not checked (background mode: no real pointer)")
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
  }
}
