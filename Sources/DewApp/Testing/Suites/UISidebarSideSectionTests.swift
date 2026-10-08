import AppKit
import DewCore

/// The Side section follows Main, and under a long Main sits on the list's bottom edge as tall as its pages, growing
/// with them up to 70 % of the window's height (`SideSectionPlacement`): in a short workspace it's right under Main as
/// before, in a long one Main scrolls above it. While a page is dragged its drop area fills the rest of the list up to
/// the mark, and a page dropped there lands at the Side section's end.
extension UISuites {
  func addSideSectionTests(_ s: E2ESuite) {
    s.test("sidebar: the Side section follows Main, grows with its pages up to 70 % of the window, and its drop area fills the rest while dragging",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      let table = try ctx.unwrap(list.table, "table")
      let sideTable = try ctx.unwrap(list.sideTable, "side table")
      let content = try ctx.unwrap(w.contentView, "content view")
      let mark = content.bounds.height * SideSectionPlacement.markFractionOfWindow

      @MainActor func mainHeight() -> CGFloat { table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0 }
      @MainActor func sideHeight() -> CGFloat {
        sideTable.numberOfRows > 0 ? sideTable.rect(ofRow: sideTable.numberOfRows - 1).maxY : 0
      }
      /// The Side section on the list's bottom edge, as tall as its rows.
      @MainActor func sideFitsItsPages() -> Bool {
        container.sideTop.map { abs($0 - (container.bounds.height - sideHeight())) < 0.5 } == true
      }
      /// The Side section's top edge from the window's top edge.
      @MainActor func sideTopInWindow() -> CGFloat? {
        container.sideTop.map { content.bounds.height - container.convert(NSPoint(x: 0, y: $0), to: nil).y }
      }
      /// The Side section's drop area (its last row while dragging), in the side table.
      @MainActor func dropArea() -> NSRect? {
        let last = sideTable.numberOfRows - 1
        guard last >= 0, list.row(last, in: sideTable)?.debugID == "empty.side" else { return nil }
        return sideTable.rect(ofRow: last)
      }
      @MainActor func order(_ ws: String, _ area: E2ETabSnapshot.Area) -> [String] { ctx.order(d, ws).filter { ctx.tab(d, $0)?.area == area } }
      @MainActor func makeSidePages(_ ids: some Sequence<String>) {
        for id in ids { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
      }
      /// Picks up row `id`, then holds it over `point` (window coordinates) and returns the gesture, not released.
      @MainActor func pickUp(_ id: String, over point: @MainActor () -> NSPoint?) async throws -> E2EDragGesture {
        let src = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(ctx.name(d, id))")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.08)
        try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
        try await ctx.waitUntil("the drop area is shown", timeout: 2) { dropArea() != nil }
        await g.move(to: try ctx.unwrap(point(), "drop point"), duration: 0.35)
        await g.hover(0.15)
        return g
      }
      /// The drop area's middle, in window coordinates.
      @MainActor func dropAreaMiddle() -> NSPoint? {
        dropArea().map { sideTable.convert(NSPoint(x: $0.midX, y: $0.midY), to: nil) }
      }

      // A short workspace: the Side section right under Main, as before, and far above the mark.
      let short = try await ctx.workspace(d, "SideShort", tree: [("a", []), ("b", []), ("s1", []), ("s2", [])])
      makeSidePages([short["s1"], short["s2"]])
      try await ctx.waitUntil("two side pages", timeout: 3) { [short["s1"], short["s2"]].allSatisfy { ctx.tab(d, $0)?.area == .side } }
      try await ctx.waitUntil("the Side section right under Main", timeout: 3) {
        container.sideTop.map { abs($0 - mainHeight()) < 0.5 } == true
      }
      ctx.log("window \(content.bounds.height) pt, mark \(mark) pt; short: Side at \(sideTopInWindow() ?? -1) pt, Main \(mainHeight()) pt")
      ctx.expect((sideTopInWindow() ?? .infinity) < mark - 100, "a short Main keeps it well above the mark")

      // Dragging there: the drop area runs from under the side pages down to the bottom of the list.
      var g = try await pickUp(short["a"], over: dropAreaMiddle)
      let shortDrop = try ctx.unwrap(dropArea(), "drop area while dragging")
      ctx.log("short: drop area \(shortDrop.minY)–\(shortDrop.maxY) pt in a \(container.side.frame.height) pt Side section")
      ctx.expect(abs(shortDrop.maxY - container.side.frame.height) < 1, "the drop area reaches the bottom of the list")
      ctx.expect(shortDrop.height > 300, "and takes the rest of it", "\(shortDrop.height) pt")
      ctx.expectEqual((d as? E2EShellAdapter)?.dragHoveredTarget(), "createPage", "under side pages it's the end of the Side section")
      ctx.capture(w, "side-short-drag")
      let before = d.e2eWorkspaces()
      let sideBefore = order(short.ws, .side)
      await g.release()
      try await ctx.waitUntil("a is a side page", timeout: 3) { ctx.tab(d, short["a"])?.area == .side }
      ctx.expectEqual(order(short.ws, .side), sideBefore + [short["a"]], "dropped at the end of the Side section")
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on the short Side section")

      // A long workspace with two side pages: Main runs past the bottom of the list, so the Side section sits on that
      // edge as tall as its pages, under the mark, and Main scrolls above it.
      let long = try await ctx.workspace(d, "SideLong", tree: (1...38).map { ("\($0)", []) })
      let o = long.order
      try await ctx.waitUntil("every page has a row", timeout: 3) { o.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil } }
      makeSidePages([long["37"], long["38"]])
      let mainOrder = order(long.ws, .main)
      try await ctx.clickRow(d, w, try ctx.unwrap(mainOrder.first, "first main page"))
      try await ctx.waitUntil("the Side section on the bottom edge, as tall as its two pages", timeout: 3) {
        sideFitsItsPages() && order(long.ws, .side).count == 2
      }
      ctx.log("long, 2 side pages: Side at \(sideTopInWindow() ?? -1) pt (\(sideHeight()) pt tall), Main \(mainHeight()) pt in a \(container.main.frame.height) pt part")
      ctx.expectEqual(sideHeight(), 34 + 2 * Metrics.tabRowPitch + Metrics.tabRowPitch, "its header, the two pages and New Side Page")
      ctx.expect((sideTopInWindow() ?? 0) > mark + 100, "well under the mark")
      ctx.expect(container.side.pin == nil, "every row in its place: New Side Page isn't pinned")
      ctx.expect(mainHeight() > container.main.frame.height, "Main runs past it")
      try await ctx.waitUntil("Main's New Page row pinned above the Side section", timeout: 3) { container.pin?.section == .main }
      let pin = try ctx.unwrap(container.pin, "pin")
      ctx.expectEqual(pin.top, container.main.frame.height - pin.height, "on Main's bottom edge, right above the Side header")
      ctx.expect(mainOrder.last.map { d.e2eSidebarRowFrame(tabID: $0) == nil } == true, "Main's last page is out of sight")
      ctx.expect(d.e2eSidebarRowFrame(tabID: long["37"]) != nil, "the side pages are in sight")
      ctx.capture(w, "side-long-two")

      // More side pages: the Side section grows up, and stops on the mark. Main's pinned New Page row slides up with it,
      // from where it was drawn.
      let pinTopBefore = pin.top
      makeSidePages([long["36"], long["35"], long["34"], long["33"]])
      try await ctx.waitUntil("six side pages", timeout: 3) { order(long.ws, .side).count == 6 }
      try await ctx.waitUntil("the Side section on the mark", timeout: 3) { sideTopInWindow().map { abs($0 - mark) < 1 } == true }
      ctx.log("long, 6 side pages: Side at \(sideTopInWindow() ?? -1) pt, \(sideHeight()) pt of rows in a \(container.side.frame.height) pt part")
      let pinTopAfter = try ctx.unwrap(container.pin?.top, "Main's pinned row on the mark")
      ctx.expect(pinTopAfter < pinTopBefore - 100, "Main's pinned row went up with the Side section", "\(pinTopBefore) → \(pinTopAfter) pt")
      ctx.expectEqual(container.lastPinnedRowSlides[.main], pinTopBefore - pinTopAfter, "it slid from where it was drawn")
      ctx.expect(sideHeight() > container.side.frame.height, "its pages run past the bottom: it scrolls on its own")
      try await ctx.waitUntil("New Side Page pinned at the bottom", timeout: 3) { container.side.pin?.section == .side }

      // Scrolling Main leaves the Side section where it is.
      let mainPoint = container.convert(NSPoint(x: container.bounds.midX, y: container.main.frame.midY), to: nil)
      let offset = container.scroll.contentView.bounds.minY
      E2EInput.scroll(dy: -200, at: mainPoint, in: w)
      try await ctx.waitUntil("Main scrolled", timeout: 2) { container.scroll.contentView.bounds.minY > offset + 20 }
      ctx.expect(sideTopInWindow().map { abs($0 - mark) < 1 } == true, "the Side section stays on the mark")
      ctx.capture(w, "side-long")

      // Back to two side pages: back down to the bottom edge.
      makeSidePages([long["36"], long["35"], long["34"], long["33"]])
      try await ctx.waitUntil("two side pages again", timeout: 3) { order(long.ws, .side).count == 2 }
      try await ctx.waitUntil("the Side section back on the bottom edge", timeout: 3) { sideFitsItsPages() }
      // The last page moved back is Main's active page now: the list slides to it (0.2 s) before a row is picked up.
      await ctx.sleep(0.35)

      // Dragging a page in the long workspace: the Side section takes the room up to the mark, and its drop area fills
      // it under the side pages.
      let dragged = mainOrder[1]
      g = try await pickUp(dragged, over: dropAreaMiddle)
      let longDrop = try ctx.unwrap(dropArea(), "drop area while dragging")
      ctx.log("long: drop area \(longDrop.minY)–\(longDrop.maxY) pt in a \(container.side.frame.height) pt Side section")
      ctx.expect(sideTopInWindow().map { abs($0 - mark) < 1 } == true, "the Side section goes up to the mark while dragging")
      ctx.expect(abs(longDrop.maxY - container.side.frame.height) < 1, "the drop area reaches the bottom of the list")
      ctx.capture(w, "side-long-drag")
      let beforeLong = d.e2eWorkspaces()
      let sideBeforeLong = order(long.ws, .side)
      await g.release()
      try await ctx.waitUntil("the page is a side page", timeout: 3) { ctx.tab(d, dragged)?.area == .side }
      ctx.expectEqual(order(long.ws, .side), sideBeforeLong + [dragged], "dropped at the end of the Side section")
      ctx.expect(E2ETabInvariants.conservation(before: beforeLong, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on the long Side section")
      try await ctx.waitUntil("the Side section back on the bottom edge, as tall as its three pages", timeout: 3) {
        sideFitsItsPages() && abs(sideHeight() - (34 + 4 * Metrics.tabRowPitch)) < 0.5
      }
    }
  }
}
