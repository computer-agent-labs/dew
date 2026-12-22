#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The page list under a dragged page: held in a slim zone on the list's top or bottom edge it
/// scrolls that way, the slot following the rows going by (`DragEdgeScroll`); and a page
/// picked up in the bottom quarter of the list moves the list up by the room the split screen's drop area takes on its
/// bottom edge, so the area doesn't cover the page's place (`DragStartShift`). That drop area takes a page only a
/// quarter second after it's picked up (`DragController.splitDropAreaDelay`).
extension UISuites {
  func addDragScrollTests(_ s: E2ESuite) {
    s.test("drag: the list scrolls under a page held a moment on its top or bottom edge, not one passing through, and a page picked up low moves the list up by the split screen's drop area, which waits a quarter second",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      let table = try ctx.unwrap(list.table, "table")
      let clip = container.scroll.contentView

      @MainActor func mainOrder(_ ws: String) -> [String] { ctx.order(d, ws).filter { ctx.tab(d, $0)?.area == .main } }
      @MainActor func offset() -> CGFloat { clip.bounds.minY }
      /// Main's rows in view, in window coordinates (y up).
      @MainActor func mainView() -> NSRect {
        container.convert(container.main.scroll.frame.offsetBy(dx: 0, dy: -container.main.scrollShift), to: nil)
      }
      /// The empty Side section's drop area appended at the end of Main's scroll document while dragging.
      @MainActor func appendedSideRow(_ id: String) -> NSRect? {
        guard let idx = (0..<table.numberOfRows).last(where: { list.row($0, in: table)?.debugID == id }) else { return nil }
        return table.convert(table.rect(ofRow: idx), to: nil)
      }
      @MainActor func scrollMainToEnd() {
        let docH = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, docH - container.main.scroll.frame.height)))
        container.main.scroll.reflectScrolledClipView(clip)
      }
      @MainActor func x() -> CGFloat { mainView().minX + TabListContainerView.bleed + mainView().width * 0.3 }
      /// Points `depth` pt into Main's bottom zone (over Main's bottom rows when Side is appended to Main) or its top
      /// zone (`pastLabel` under the stuck header).
      @MainActor func bottomZone(_ depth: CGFloat) -> NSPoint {
        NSPoint(x: x(), y: mainView().minY + DragEdgeScroll.bottomZoneHeight - depth)
      }
      @MainActor func topZone(_ depth: CGFloat) -> NSPoint {
        let titled = list.rows.first?.debugID == "header.main"
        let label = titled ? TabListDividerView.height(atTop: true) : container.main.label?.height ?? TabListDividerView.height(atTop: true)
        return NSPoint(x: x(), y: mainView().maxY - label - DragEdgeScroll.pastLabel + depth)
      }
      /// Over the middle of Main's rows, near the top edge of the row there: a page held still on a row's middle pairs
      /// with that row's page (`TabDragSession.attachDwell`), and these holds are moves.
      @MainActor func middle() -> NSPoint {
        let y = mainView().midY + 7
        let pages = app.currentWorkspace?.tabs ?? []
        let row = pages.lazy.compactMap { d.e2eSidebarRowFrame(tabID: $0.id.uuidString) }.first { $0.minY <= y && y <= $0.maxY }
        return NSPoint(x: x(), y: row.map { $0.maxY - 4 } ?? y)
      }
      @MainActor func pickUp(_ id: String) async throws -> E2EDragGesture {
        try await ctx.env.ensureForeground(w)
        let src = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: id), "row \(ctx.name(d, id)) in view")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.08)
        try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
        try await ctx.waitUntil("empty Side appended to Main's scroll document", timeout: 2) {
          container.sideTop == nil && appendedSideRow("empty.side") != nil
        }
        await g.hover(0.3)
        return g
      }
      /// Holds the page over `point` and says whether the list scrolled meanwhile.
      @MainActor func hold(_ g: E2EDragGesture, at point: NSPoint, for seconds: TimeInterval) async -> CGFloat {
        await g.move(to: point, duration: 0.25)
        let before = offset()
        await g.hover(seconds)
        return offset() - before
      }
      /// Releases over the middle of Main's rows: the page lands in the slot shown there.
      @MainActor func dropInTheMiddle(_ g: E2EDragGesture, _ id: String, _ ws: String) async throws {
        await g.move(to: middle(), duration: 0.3)
        await g.hover(0.2)
        // The rows settled (a scroll's last frames moved them under the pointer): off a row's middle again, where a drop
        // makes a folder with that row's page once it lights (`TabDragSession.attachTarget`).
        await g.move(to: middle(), duration: 0.05)
        await g.hover(0.15)
        let slot = try ctx.unwrap(d.e2eDragProjection(), "projection")
        let anchor = try ctx.unwrap(slot.anchorTabID, "a slot in the middle of the list")
        await g.release()
        try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
        let order = mainOrder(ws)
        let i = try ctx.unwrap(order.firstIndex(of: id), "the page in Main")
        ctx.expectEqual(order[safe: slot.above ? i + 1 : i - 1], anchor,
                        "dropped in the slot the list showed (\(slot.above ? "above" : "below") \(ctx.name(d, anchor)))")
      }

      let long = try await ctx.workspace(d, "DragScroll", tree: (1...40).map { ("\($0)", []) })
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        long.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      // 0. The list at its top, a page picked up low: zero shift (no Side overlay, no scrollShift).
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 0))
      container.main.scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntil("the list at its top", timeout: 2) { offset() < 0.01 }
      await ctx.sleep(0.2)
      let topOrder = mainOrder(long.ws), topView = mainView()
      let lowRows = topOrder.filter { id in
        d.e2eSidebarRowFrame(tabID: id).map { $0.minY >= topView.minY && $0.midY - topView.minY < topView.height * DragStartShift.bottomFraction } ?? false
      }
      let lowPicked = try ctx.unwrap(lowRows.first, "a page in the bottom quarter")
      let lowAbove = try ctx.unwrap(topOrder.firstIndex(of: lowPicked).flatMap { topOrder[safe: $0 - 1] }, "the page above it")
      let lowBefore = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: lowAbove), "the row above it")
      let lowDrag = try await pickUp(lowPicked)
      let lowAfter = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: lowAbove), "the row above it, while dragging")
      ctx.log("picked up low at the top: push \(container.main.scrollShift) pt; row \(lowBefore.minY) → \(lowAfter.minY)")
      ctx.expectEqual(container.main.scrollShift, 0, "zero-shift drag never pushes Main's scroll view")
      ctx.expect(abs(lowAfter.minY - lowBefore.minY) < 1, "low row stayed in place on pickup (0 pt shift)",
                 "\(lowAfter.minY - lowBefore.minY) pt")
      try await dropInTheMiddle(lowDrag, lowPicked, long.ws)

      // The list at its end: the last page is the active one.
      let last = try ctx.unwrap(mainOrder(long.ws).last, "last page")
      try await ctx.clickRow(d, w, last)
      await ctx.sleep(0.35)

      // 1. A page in the bottom quarter at the list's end: stays uncovered at 0 pt shift, and held where picked up
      //    the list stays put.
      let order = mainOrder(long.ws)
      let picked = order[order.count - 2], above = order[order.count - 3]
      let rowBefore = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: above), "the row above the page")
      let viewBefore = mainView()
      ctx.expect(rowBefore.midY - viewBefore.minY < viewBefore.height * DragStartShift.bottomFraction, "in the bottom quarter")
      let scrolledBefore = app.dragController.edgeScrolledDistance
      var g = try await pickUp(picked)
      let rowAfter = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: above), "the row above the page, in view while dragging")
      ctx.log("picked up \(viewBefore.maxY - rowBefore.midY) pt down \(viewBefore.height) pt of rows; row \(rowBefore.minY) → \(rowAfter.minY)")
      ctx.expect(container.sideTop == nil, "no Side overlay covers bottom rows on a full list")
      ctx.expect(abs(rowAfter.minY - rowBefore.minY) < 1, "bottom rows did not shift on pickup",
                 "\(rowAfter.minY - rowBefore.minY) pt")
      ctx.expect(rowAfter.minY >= mainView().minY - 0.5, "still inside Main's view")
      let atRest = await hold(g, at: g.position, for: 0.4)
      ctx.expectEqual(atRest, 0, "held where it was picked up, the list stays")
      ctx.expectEqual(app.dragController.edgeScrolledDistance, scrolledBefore, "no edge scroll")
      ctx.capture(w, "drag-scroll-picked-up-low")

      // 2. Up the list from its top edge: held in the strip under the stuck Pin box past the wait, it scrolls up,
      //    the slot following the rows going by.
      let topVisible = try ctx.unwrap(order.first { d.e2eSidebarRowFrame(tabID: $0) != nil }, "top row in view")
      _ = await hold(g, at: middle(), for: 0.15)
      let up = await hold(g, at: topZone(8), for: 0.85)
      ctx.log("8 pt into the top zone (under stuck Pin box) for 0.85 s: \(up) pt")
      ctx.expect(up < -60, "it scrolled up", "\(up) pt")
      ctx.capture(w, "drag-scroll-up")
      let slotUp = try ctx.unwrap(d.e2eDragProjection()?.anchorTabID, "slot")
      let topIndex = try ctx.unwrap(order.firstIndex(of: topVisible), "top row")
      ctx.expect((order.firstIndex(of: slotUp) ?? .max) < topIndex, "the slot at a page that was above the rows in view")
      let still = await hold(g, at: middle(), for: 0.3)
      ctx.expectEqual(still, 0, "back over the rows, it stops")
      try await dropInTheMiddle(g, picked, long.ws)
      ctx.checkTree(d, "after the drop scrolled up to")

      // 3. Down the list from its bottom edge, from the top of the list.
      try await ctx.clickRow(d, w, try ctx.unwrap(mainOrder(long.ws).first, "first page"))
      await ctx.sleep(0.35)
      let fromTop = mainOrder(long.ws)[2]
      // The click's scroll to the row may still be ending on a loaded machine: read the list once it holds still. Under
      // a point, as the rows' own checks on pickup above.
      var settled = CGFloat.nan
      try await ctx.waitUntil("the list holds still after the click", timeout: 2, poll: 0.05) {
        let now = offset()
        defer { settled = now }
        return now == settled
      }
      let highUp = offset()
      g = try await pickUp(fromTop)
      ctx.expect(abs(offset() - highUp) < 1, "a page high up doesn't move the list", "\(offset() - highUp) pt")
      let lastVisible = try ctx.unwrap(mainOrder(long.ws).last { d.e2eSidebarRowFrame(tabID: $0) != nil }, "last row in view")
      _ = await hold(g, at: middle(), for: 0.15)
      let down = await hold(g, at: bottomZone(22), for: 0.6)
      ctx.log("22 pt into Main's bottom zone for 0.6 s: \(down) pt")
      ctx.expect(down > 60, "it scrolled down", "\(down) pt")
      let slotDown = try ctx.unwrap(d.e2eDragProjection()?.anchorTabID, "slot")
      let downOrder = mainOrder(long.ws)
      ctx.expect((downOrder.firstIndex(of: slotDown) ?? -1) > (downOrder.firstIndex(of: lastVisible) ?? .max),
                 "the slot at a page that was below the rows in view")
      ctx.capture(w, "drag-scroll-down")

      // 4. The zone's wait: passing through the bottom zone to the rows leaves the list still; held in the zone less
      //    than the wait, it stays; held on, it scrolls.
      _ = await hold(g, at: middle(), for: 0.15)
      await g.move(to: NSPoint(x: x(), y: mainView().minY - DragEdgeScroll.bottomZoneOverhang - 8), duration: 0.12)
      await g.hover(0.1)
      let beforePass = offset()
      await g.move(to: middle(), duration: 0.12)
      await g.hover(0.3)
      ctx.expectEqual(offset() - beforePass, 0, "passing through the zone, the list stays")
      await g.move(to: bottomZone(22), duration: 0.1)
      let beforeWait = offset()
      let untrackedBefore = app.dragController.edgeScrollUntrackedTicks
      await g.hover(DragEdgeScroll.startDelay - 0.15)
      ctx.expectEqual(offset() - beforeWait, 0, "less than the wait, the list stays")
      let untracked = app.dragController.edgeScrollUntrackedTicks - untrackedBefore
      ctx.log("waiting in the zone: \(untracked) frames not tracked again")
      if !SidebarDragFixes.edgeScrollTracksEveryFrame {
        ctx.expect(untracked > 0, "waiting in the zone, the still pointer isn't tracked again every frame", "\(untracked)")
      }
      await g.hover(0.5)
      ctx.expect(offset() - beforeWait > 20, "held on, it scrolls", "\(offset() - beforeWait) pt")
      try await dropInTheMiddle(g, fromTop, long.ws)
      ctx.checkTree(d, "after the drop scrolled down to")

      // 5. Dropped a few rows up at the list's end: zero shift throughout, page lands right above target.
      let end = try ctx.unwrap(mainOrder(long.ws).last, "last page")
      try await ctx.clickRow(d, w, end)
      await ctx.sleep(0.35)
      let endOffset = max(0, (list.table?.frame.height ?? 0) - container.main.scroll.frame.height)
      ctx.log("the list \(endOffset - offset()) pt short of its end")
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: endOffset))
      container.main.scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntil("the list at its end", timeout: 2) { offset() >= endOffset - 0.01 }
      await ctx.sleep(0.2)
      let endOrder = mainOrder(long.ws)
      let low = endOrder[endOrder.count - 2], target = endOrder[endOrder.count - 6]
      let endBefore = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: end), "last row (\(adapter.e2eSidebarRowDiagnosis(tabID: end)); Main's part \(container.main.frame.height) pt, table \(table.frame.height) pt)")
      g = try await pickUp(low)
      await g.move(to: try ctx.unwrap(d.e2eSidebarRowFrame(tabID: target).map { NSPoint(x: x(), y: $0.maxY - 8) }, "row"),
                   duration: 0.3)
      await g.hover(0.2)
      ctx.expectEqual(d.e2eDragProjection()?.anchorTabID, target, "the slot at a row above")
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      await ctx.sleep(0.2)
      let endAfter = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: end), "last row after the drop (\(adapter.e2eSidebarRowDiagnosis(tabID: end)); Main's part \(container.main.frame.height) pt)")
      ctx.expect(abs(endAfter.minY - endBefore.minY) < 1, "back where it was before the drag")
      ctx.expectEqual(mainOrder(long.ws).firstIndex(of: low).map { mainOrder(long.ws)[safe: $0 + 1] }, target, "dropped above it")

      // 5b. Scrolled to the appended empty Side header in Main's scroll document: hovering the "Side" label routes to
      //     Main's end (never drops into Side), and releasing keeps the page in Main.
      let fromMiddle = try ctx.unwrap(mainOrder(long.ws).first { (d.e2eSidebarRowFrame(tabID: $0)?.height ?? 0) > RowSize.pitch - 1 }, "a page in view")
      g = try await pickUp(fromMiddle)
      scrollMainToEnd()
      let sideHeaderRect = try ctx.unwrap(appendedSideRow("header.side"), "appended Side header")
      await g.move(to: NSPoint(x: x(), y: sideHeaderRect.midY), duration: 0.2)
      await g.hover(0.15)
      ctx.expect(adapter.dragHoveredTarget() != "emptyArea", "on the appended empty Side label, the drop area isn't the target")
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      ctx.expectEqual(ctx.tab(d, fromMiddle)?.area, .main, "released on the appended Side label, the page stays in Main")
      ctx.checkTree(d, "after the drop on the empty Side label")
      await ctx.sleep(0.3)

      // 6. Dropping onto the appended `empty.side` drop area at the bottom of Main's scroll moves the page to Side.
      let lastPage = try ctx.unwrap(mainOrder(long.ws).last, "last page")
      try await ctx.clickRow(d, w, lastPage)
      await ctx.sleep(0.25)
      g = try await pickUp(lastPage)
      scrollMainToEnd()
      let sideDropRect = try ctx.unwrap(appendedSideRow("empty.side"), "appended empty.side drop area")
      await g.move(to: NSPoint(x: x(), y: sideDropRect.midY), duration: 0.2)
      try await ctx.waitUntil("appended empty.side drop area lights", timeout: 2) { adapter.dragHoveredTarget() == "emptyArea" }
      ctx.capture(w, "drag-scroll-drop-area-at-end")
      await g.release()
      try await ctx.waitUntil("the page is a side page", timeout: 3) { ctx.tab(d, lastPage)?.area == .side }
    }

    s.test("sidebar: a section's New Page button stays on its part's top edge while its pages scroll under it, and a page dragged onto it goes to the top of the pages in view",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")

      @MainActor func order(_ ws: String, _ area: E2ETabSnapshot.Area) -> [String] { ctx.order(d, ws).filter { ctx.tab(d, $0)?.area == area } }
      @MainActor func inView(_ part: TabListContainerView.Part) -> NSRect {
        container.convert(part.scroll.frame.offsetBy(dx: 0, dy: -part.scrollShift), to: nil)
      }

      // The labels' spacing: a short workspace, two main pages and two side pages, nothing dragged.
      let short = try await ctx.workspace(d, "Spacing", tree: [("m1", []), ("m2", []), ("s1", []), ("s2", [])])
      for id in [short["s1"], short["s2"]] { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
      try await ctx.waitUntil("two side pages", timeout: 3) { order(short.ws, .side).count == 2 }
      await ctx.sleep(0.4)
      if let title = E2EViewFrames.frame("sidebar.workspaceTitle", in: w), let favorites = app.sidebar.dropFrames.favorites {
        let rows = (0..<list.rows.count).compactMap { i in list.rowRectInWindow(i).map { "\(list.rows[i].debugID.prefix(12)) \($0.minY)–\($0.maxY)" } }
        ctx.log("spacing: window \(w.contentView?.bounds.height ?? 0); applets \(favorites.minY)–\(favorites.maxY) (top-left); title \(title.minY)–\(title.maxY); rows (bottom-left) \(rows.joined(separator: ", "))")
      }
      ctx.capture(w, "label-spacing")

      let long = try await ctx.workspace(d, "StuckLabels", tree: (1...40).map { ("\($0)", []) })
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        long.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      for id in long.order.suffix(12) { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
      try await ctx.waitUntil("twelve side pages", timeout: 3) { order(long.ws, .side).count == 12 }
      // The list takes them on its next pass, and Main's label comes in above its rows: a click before that lands a
      // row too high (on the New Page button, whose Lazy Search then takes every key and hover).
      try await ctx.waitUntil("the list shows the Side section, Main under its label", timeout: 3) {
        list.rows.first?.debugID == "header.main" && list.sideStart < list.rows.count
      }
      await E2EInput.settle(0.2)
      try await ctx.clickRow(d, w, try ctx.unwrap(order(long.ws, .main).first, "first main page"))
      await ctx.sleep(0.35)
      ctx.expect(container.main.label == nil, "at the top, Main's New Page button is in its place")

      // Main scrolled: its New Page button (the section's label) on the part's top edge, the pages going
      // under it.
      let mainView = inView(container.main)
      E2EInput.scroll(dy: -300, at: NSPoint(x: mainView.midX, y: mainView.midY), in: w)
      try await ctx.waitUntil("Main's New Page button stuck on the top edge", timeout: 2) {
        container.main.label?.section == .main && container.main.label?.top == 0
      }
      let firstInView = try ctx.unwrap(order(long.ws, .main).first { d.e2eSidebarRowFrame(tabID: $0) != nil }, "a page in view")
      let firstFrame = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: firstInView), "its row")
      let stuckHeight = try ctx.unwrap(container.main.label?.height, "the stuck rows' height")
      // Main's title stays above, in the Pinned part's place (`TabListContainerView.pinned`): the stuck rows are the
      // hairline's row under it and the button.
      ctx.expectEqual(stuckHeight, TabListRowMetrics.actionsRowHeight(atTop: false, followsHeader: true) + RowSize.pitch,
                      "the hairline's row under Main's title and the button")
      ctx.expect(firstFrame.maxY <= mainView.maxY - stuckHeight + 1, "the first page in view starts under the stuck hairline and button")
      ctx.capture(w, "stuck-label-main")

      // The Side section, on the mark with its twelve pages, scrolled on its own: its New Side Page button stays too.
      let sideView = inView(container.side)
      E2EInput.scroll(dy: -200, at: NSPoint(x: sideView.midX, y: sideView.midY), in: w)
      try await ctx.waitUntil("New Side Page stuck on its part's top edge", timeout: 2) { container.side.label?.section == .side }
      ctx.expect(container.main.label?.section == .main, "Main's stays")
      ctx.capture(w, "stuck-label-side")

      // A page held on Main's stuck label (less than the wait of its scroll zone): the top edge of the first page under it.
      let dragged = try ctx.unwrap(order(long.ws, .main).last { d.e2eSidebarRowFrame(tabID: $0) != nil }, "a page low in view")
      let src = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: dragged), "its row")
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.08)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      await g.hover(0.3)
      // (On the stuck button, under the hairline's row: the hairline is the Pin target.)
      let labelPoint = NSPoint(x: inView(container.main).minX + inView(container.main).width * 0.3,
                               y: inView(container.main).maxY - stuckHeight + RowSize.pitch / 2)
      await g.move(to: NSPoint(x: labelPoint.x, y: inView(container.main).midY), duration: 0.2)
      await g.move(to: labelPoint, duration: 0.15)
      await g.hover(0.08)
      ctx.expect(container.main.label?.section == .main, "the button is stuck while dragging")
      @MainActor func firstWhollyUnder() -> String? {
        order(long.ws, .main).first { $0 != dragged && (d.e2eSidebarRowFrame(tabID: $0)?.height ?? 0) > RowSize.pitch - 1 }
      }
      let under = try ctx.unwrap(firstWhollyUnder(), "the first page wholly under it")
      /// The slot is the gap right above `id`: above it, or below the page before it (the same gap, named from the page
      /// the pointer came over).
      @MainActor func slotRightAbove(_ id: String) -> Bool {
        guard let p = d.e2eDragProjection(), let anchor = p.anchorTabID else { return false }
        let rows = order(long.ws, .main).filter { $0 != dragged }
        guard let i = rows.firstIndex(of: id) else { return false }
        return (anchor == id && p.above) || (i > 0 && anchor == rows[i - 1] && !p.above)
      }
      ctx.expect(slotRightAbove(under), "the slot right above the first page wholly under the label")
      ctx.capture(w, "stuck-label-drag")
      // Over nothing (the page): no slot, and the page's own place an outline, not the page (captured).
      let page = try ctx.unwrap(w.contentView, "content").bounds
      await g.move(to: NSPoint(x: page.midX, y: page.midY), duration: 0.25)
      await g.hover(0.25)
      ctx.expect(d.e2eDragProjection()?.anchorTabID == nil, "over nothing, no slot")
      ctx.capture(w, "dragged-over-nothing")
      await g.move(to: labelPoint, duration: 0.15)
      await g.hover(0.04)
      // Asked again: the capture above can outlast the label's scroll-zone wait (`DragEdgeScroll.startDelay`; slower in
      // background mode), and the list then scrolls a few points under the held page. Released right away for the same
      // reason: held in the stuck rows' scroll zone for the wait, the list scrolls between the check and the release.
      let underNow = try ctx.unwrap(firstWhollyUnder(), "the first page wholly under it, back on it")
      ctx.expect(slotRightAbove(underNow), "back on the label, the slot under it")
      @MainActor func place(_ id: String) -> String { order(long.ws, .main).firstIndex(of: id).map { "#\($0 + 1)" } ?? "none" }
      ctx.log("before the release: the page at \(place(dragged)), the first page under the button at \(place(underNow)); the slot at \(d.e2eDragProjection()?.anchorTabID.map(place) ?? "none"), above \(d.e2eDragProjection()?.above ?? false); target \(adapter.dragHoveredTarget() ?? "none"); Main scrolled \(container.main.scroll.contentView.bounds.minY) pt")
      await g.release(hold: 0.02)
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      ctx.log("after the release: the page at \(place(dragged)), the first page under the button then at \(place(underNow)); Main scrolled \(container.main.scroll.contentView.bounds.minY) pt")
      let after = order(long.ws, .main)
      ctx.expectEqual(after.firstIndex(of: dragged).map { after[safe: $0 + 1] }, underNow, "dropped above it")
    }

    s.test("drag: the Side section's New Page button scrolls Main down for a page coming down onto it and the Side section up for one coming up onto it, the list's bottom zone reaches past its edge, and Main's last pages have none",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")

      @MainActor func order(_ ws: String, _ area: E2ETabSnapshot.Area) -> [String] { ctx.order(d, ws).filter { ctx.tab(d, $0)?.area == area } }
      @MainActor func inView(_ part: TabListContainerView.Part) -> NSRect {
        container.convert(part.scroll.frame.offsetBy(dx: 0, dy: -part.scrollShift), to: nil)
      }
      @MainActor func offsets() -> (main: CGFloat, side: CGFloat) {
        (container.main.scroll.contentView.bounds.minY, container.side.scroll.contentView.bounds.minY)
      }
      @MainActor func x() -> CGFloat { inView(container.main).minX + TabListContainerView.bleed + inView(container.main).width * 0.3 }
      /// Moves the page to `y` (window, y up) and holds it there; how far each part scrolled meanwhile.
      @MainActor func hold(_ g: E2EDragGesture, at y: CGFloat, for seconds: TimeInterval) async -> (main: CGFloat, side: CGFloat) {
        await g.move(to: NSPoint(x: x(), y: y), duration: 0.25)
        let before = offsets()
        await g.hover(seconds)
        return (offsets().main - before.main, offsets().side - before.side)
      }

      // Enough Main pages that holding on the Side label never reaches Main's end, where the label is the Side section's top.
      let long = try await ctx.workspace(d, "SideLabelZone", tree: (1...52).map { ("\($0)", []) })
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        long.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      for id in long.order.suffix(18) { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
      try await ctx.waitUntil("eighteen side pages", timeout: 3) { order(long.ws, .side).count == 18 }
      // The list takes them on its next pass, and Main's label comes in above its rows: a click before that lands a
      // row too high (on the New Page button, whose Lazy Search then takes every key and hover).
      try await ctx.waitUntil("the list shows the Side section, Main under its label", timeout: 3) {
        list.rows.first?.debugID == "header.main" && list.sideStart < list.rows.count
      }
      await E2EInput.settle(0.2)
      try await ctx.clickRow(d, w, try ctx.unwrap(order(long.ws, .main).first, "first main page"))
      await ctx.sleep(0.35)
      // Both parts scrolled into their pages, the Side section far enough not to reach its top in the 0.6 s below (there its
      // label is Main's bottom zone alone, and the slot goes to Main's last rows).
      E2EInput.scroll(dy: -300, at: NSPoint(x: inView(container.main).midX, y: inView(container.main).midY), in: w)
      E2EInput.scroll(dy: -280, at: NSPoint(x: inView(container.side).midX, y: inView(container.side).midY), in: w)
      try await ctx.waitUntil("both parts scrolled", timeout: 2) { offsets().main > 100 && offsets().side > 220 }
      await ctx.sleep(0.3)

      let dragged = try ctx.unwrap(order(long.ws, .main).first { (d.e2eSidebarRowFrame(tabID: $0)?.height ?? 0) > RowSize.pitch - 1 }, "a page in view")
      let src = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: dragged), "its row")
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.08)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      await g.hover(0.3)
      // The Side section's label is its New Side Page button (stuck on its top edge: it's scrolled).
      let sideLabel = inView(container.side).maxY - RowSize.pitch / 2

      // Main's last page in view, just above the Side section's label: no zone.
      _ = await hold(g, at: inView(container.main).midY, for: 0.15)
      let onLast = await hold(g, at: inView(container.main).minY + 12, for: 0.6)
      ctx.expect(onLast.main == 0 && onLast.side == 0, "on Main's last page the list stays", "\(onLast)")

      // Coming down onto the Side section's label: Main scrolls down, the Side section stays.
      let down = await hold(g, at: sideLabel, for: 0.6)
      ctx.log("down onto the Side label for 0.6 s: Main \(down.main) pt, Side \(down.side) pt")
      ctx.expect(down.main > 20 && down.side == 0, "Main scrolled down", "\(down)")
      let slotDown = d.e2eDragProjection()?.anchorTabID
      ctx.expect(slotDown.map { ctx.tab(d, $0)?.area == .main } == true, "the slot on Main's last rows, not in the Side section")
      ctx.capture(w, "drag-scroll-side-label-down")

      // Coming up onto it from the Side section's pages: the Side section scrolls up, Main stays.
      _ = await hold(g, at: inView(container.side).midY, for: 0.15)
      let up = await hold(g, at: sideLabel, for: 0.6)
      ctx.log("up onto the Side label for 0.6 s: Main \(up.main) pt, Side \(up.side) pt")
      ctx.expect(up.side < -20 && up.main == 0, "the Side section scrolled up", "\(up)")
      ctx.expect(d.e2eDragProjection()?.anchorTabID.map { ctx.tab(d, $0)?.area == .side } == true, "the slot in the Side section")

      // Past the list's bottom edge, in its bottom zone: the Side section scrolls down, the slot on its last rows.
      let past = await hold(g, at: inView(container.side).minY - 5, for: 0.6)
      ctx.log("5 pt past the list's bottom edge for 0.6 s: Side \(past.side) pt")
      ctx.expect(past.side > 20, "the Side section scrolled down", "\(past)")
      let projection = d.e2eDragProjection()
      let pointer = NSPoint(x: x(), y: inView(container.side).minY - 5)
      ctx.expect(projection?.anchorTabID != nil, "a slot shows",
                 "target \(adapter.dragHoveredTarget() ?? "none"), outside \(projection?.outsideWindow ?? false), pointer \(pointer) "
                   + "side part \(inView(container.side)), content \(w.contentView?.bounds.size ?? .zero), side scrolled "
                   + "\(container.side.scroll.contentView.bounds.minY) of \(container.side.scroll.documentView.map { $0.frame.height - container.side.scroll.frame.height } ?? -1)")
      ctx.capture(w, "drag-scroll-past-bottom")
      await g.move(to: NSPoint(x: x(), y: inView(container.main).midY), duration: 0.25)
      await g.hover(0.15)
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
    }

    s.test("drag: capture zero-shift states", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      try await ctx.env.ensureForeground(w)
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      let clip = container.scroll.contentView

      let prevAppearance = NSApp.appearance
      let prevScheme = app.preferences.colorScheme
      let prevIdleMode = SidebarDragFixes.inPlaceIdlePinHover
      let originalFavorites = app.library.allFavorites.compactMap { tab in tab.favoriteScope.map { (tab, $0) } }
      let originalActiveFavorite = app.library.activeFavorite
      ctx.onCleanup {
        NSApp.appearance = prevAppearance
        app.colorScheme = prevScheme
        SidebarDragFixes.inPlaceIdlePinHover = prevIdleMode
        UISuites.removeFavorites(app, except: [])
        for (tab, scope) in originalFavorites { app.library.insertFavorite(tab, in: scope) }
        app.library.activeFavorite = originalActiveFavorite
      }

      NSApp.appearance = NSAppearance(named: .darkAqua)
      app.colorScheme = .dark
      await ctx.sleep(0.25)

      /// Captures `w` composited with any visible child windows (tooltips) and the floating drag preview panel.
      @MainActor func captureWithOverlays(_ name: String) {
        guard !E2EPrivacy.enabled || E2EPrivacy.keepsCaptures else { return }
        w.displayIfNeeded()
        guard let base = WindowSnapshot.image(of: w) else {
          ctx.log("captureWithOverlays \(name): no base image")
          return
        }
        let scale = CGFloat(base.width) / max(1, w.frame.width)
        var overlays: [NSWindow] = (w.childWindows ?? []).filter { $0.isVisible && $0.alphaValue > 0.05 }
        if let panel = app.dragController.panel, panel.isVisible, panel.alphaValue > 0.05,
           !overlays.contains(where: { $0 === panel }) {
          overlays.append(panel)
        }
        let finalImage: CGImage
        if !overlays.isEmpty,
           let cgCtx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
          cgCtx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
          for child in overlays {
            child.displayIfNeeded()
            guard let childImg = WindowSnapshot.image(of: child) else { continue }
            let dx = (child.frame.minX - w.frame.minX) * scale
            let dy = (child.frame.minY - w.frame.minY) * scale
            let cw = child.frame.width * scale
            let ch = child.frame.height * scale
            cgCtx.draw(childImg, in: CGRect(x: dx, y: dy, width: cw, height: ch))
          }
          finalImage = cgCtx.makeImage() ?? base
        } else {
          finalImage = base
        }
        if let png = E2ECapture.pngData(finalImage) {
          ctx.attach(png, name: E2EContext.slug(name) + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
        }
        ctx.log("captured \(name): \(finalImage.width)x\(finalImage.height) scale=\(scale) overlays=\(overlays.count) sidebarW=\(app.layout.savedLeftPanelWidth)")
      }

      @MainActor func awayPoint() -> NSPoint {
        let b = w.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        return NSPoint(x: b.maxX - 80, y: b.midY)
      }

      @MainActor func startHorizontalDrag(tabID: String) async throws -> (E2EDragGesture, NSRect) {
        let src = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: tabID), "row frame for \(tabID)")
        let start = NSPoint(x: src.minX + src.width * 0.35, y: src.midY)
        let g = await E2EDragGesture.begin(at: start, in: w)
        await g.move(to: NSPoint(x: start.x + 18, y: start.y - 1), duration: 0.08)
        try await ctx.waitUntil("drag started", timeout: 2) { d.e2eDragProjection() != nil }
        await g.hover(0.25)
        return (g, src)
      }

      @MainActor func releaseCleanly(_ g: E2EDragGesture, on rect: NSRect) async throws {
        await g.move(to: NSPoint(x: rect.minX + rect.width * 0.35, y: rect.midY), duration: 0.08)
        await g.hover(0.05)
        await g.release()
        try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
        await E2EInput.hover(to: awayPoint(), in: w)
        await ctx.sleep(0.2)
      }

      // Seed 5 favorites (2 rows, 1 slot open) so existing favorites also show their in-place outline during drag.
      for fav in app.library.allFavorites {
        app.effects.unload(fav)
        app.library.removeFavorite(fav)
      }
      let favNames = ["Mail", "Calendar", "Slack", "Linear", "Figma"]
      for (idx, name) in favNames.enumerated() {
        _ = app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "fav-\(idx)"]), title: name, open: false)
      }
      await ctx.sleep(0.3)

      // 1. A workspace with nothing pinned: 6 favorites, 4 pages.
      let loose = app.actions.createWorkspace(title: "Loose pages", icon: "📥", goTo: false)
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: loose.id.uuidString) }
      await d.e2eSelectWorkspace(id: loose.id.uuidString)
      try await ctx.waitUntil("it's current", timeout: 3) { d.e2eCurrentWorkspaceID() == loose.id.uuidString }
      let looseTitles = ["Your prompts", "Why I am building a browser", "X. It's what's happening", "Gibson guitar notes"]
      let looseURLs = try looseTitles.indices.map { try ctx.fixture("/tab", ["n": "q\($0)"]) }
      let looseIDs = await d.e2eCreateTabs(urls: looseURLs, parents: Array(repeating: nil, count: looseURLs.count),
                                           workspaceID: loose.id.uuidString)
      ctx.onCleanup {
        for id in looseIDs { await d.e2eCloseTab(id: id) }
      }
      await ctx.sleep(0.35)
      for (id, title) in zip(looseIDs, looseTitles) { adapter.tab(id)?.title = title }
      await ctx.sleep(0.2)
      await E2EInput.hover(to: awayPoint(), in: w)
      await ctx.sleep(0.25)
      captureWithOverlays("01-loose-rest")

      let q1 = try ctx.unwrap(looseIDs.first, "loose page 1")
      let (gLoose, q1Before) = try await startHorizontalDrag(tabID: q1)
      let q1After = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: q1), "loose page 1 during drag")
      ctx.log("Loose P1 shift: \(q1After.minY - q1Before.minY) pt; stuckLabel=\(String(describing: container.main.label))")
      ctx.expect(abs(q1After.minY - q1Before.minY) < 1, "Loose P1 did not shift on pickup", "\(q1After.minY - q1Before.minY) pt")
      ctx.expect(container.main.label == nil, "it has no sticky header covering Page 1")
      captureWithOverlays("01-loose-drag")
      try await releaseCleanly(gLoose, on: q1Before)

      // 2. Normal workspace (6 favorites, 0 pinned, 5 pages).
      let workTitles = ["Design review", "Launch checklist", "Q4 roadmap", "Customer notes", "Pricing draft"]
      let work = try await ctx.workspace(d, "Work", tree: workTitles.map { ($0, []) })
      if let ws = app.currentWorkspace { ws.title = "Work" }
      await ctx.sleep(0.35)
      for (id, title) in zip(work.order, workTitles) { adapter.tab(id)?.title = title }
      await ctx.sleep(0.2)
      await E2EInput.hover(to: awayPoint(), in: w)
      await ctx.sleep(0.25)
      captureWithOverlays("02-normal-rest")

      let w1 = work.order[0], w2 = work.order[1]
      let w2Before = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: w2), "work P2 at rest")
      let (gWork, w1Before) = try await startHorizontalDrag(tabID: w1)
      let w1After = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: w1), "work P1 during drag")
      ctx.log("Normal P1 shift: \(w1After.minY - w1Before.minY) pt")
      ctx.expect(abs(w1After.minY - w1Before.minY) < 1, "Normal P1 did not shift on pickup", "\(w1After.minY - w1Before.minY) pt")
      captureWithOverlays("02-normal-drag")

      if let pinBox = E2EViewFrames.frame("sidebar.lockDropArea", in: w) {
        await gWork.move(to: NSPoint(x: pinBox.midX, y: pinBox.midY), duration: 0.15)
        try await ctx.waitUntil("Pin box hovered", timeout: 2) { app.sidebar.tabDrag?.hoveredTarget == .pinnedSection }
        await gWork.hover(0.2)
        let w2PinHover = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: w2), "work P2 during pin hover")
        ctx.log("Normal P2 shift during Pin hover: \(w2PinHover.minY - w2Before.minY) pt")
        ctx.expect(abs(w2PinHover.minY - w2Before.minY) < 1, "Pin hover did not shift pages", "\(w2PinHover.minY - w2Before.minY) pt")
        captureWithOverlays("02-normal-pin-hover")
      }
      try await releaseCleanly(gWork, on: w1Before)

      // 5. Question 3: Idle hover above hairline at rest (Current 50 pt slide vs In-place hint + tooltip).
      @MainActor func hasVisibleTip() -> Bool {
        w.childWindows?.contains { ($0 as? ToolTipWindow)?.isVisible == true && $0.alphaValue > 0.9 } == true
      }
      let p1IdleBase = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: w1), "work P1 before idle hover")
      SidebarDragFixes.inPlaceIdlePinHover = false
      let actionsCurrent = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceActions", in: w), "actions frame")
      await E2EInput.hover(to: NSPoint(x: actionsCurrent.minX + 36, y: actionsCurrent.midY), in: w)
      try await ctx.waitUntil("legacy idle pin drop revealed", timeout: 2) {
        app.sidebar.hoveringPinDropArea && list.rows.first?.debugID == "lockDrop"
      }
      try await ctx.waitUntil("legacy idle pin tooltip visible", timeout: 3) { hasVisibleTip() }
      let p1IdleCurrent = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: w1), "work P1 under legacy idle hover")
      ctx.log("Idle hover current P1 delta: \(p1IdleCurrent.minY - p1IdleBase.minY) pt")
      captureWithOverlays("05-idle-current")
      await E2EInput.hover(to: awayPoint(), in: w)
      try await ctx.waitUntil("legacy idle pin drop collapsed", timeout: 2) {
        !app.sidebar.hoveringPinDropArea && !list.rows.contains { $0.debugID == "lockDrop" } && !hasVisibleTip()
      }
      await ctx.sleep(0.35)

      SidebarDragFixes.inPlaceIdlePinHover = true
      let actionsInPlace = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceActions", in: w), "actions frame 2")
      await E2EInput.hover(to: NSPoint(x: actionsInPlace.minX + 36, y: actionsInPlace.midY), in: w)
      try await ctx.waitUntil("in-place idle pin hover active", timeout: 2) { app.sidebar.hoveringPinDropArea }
      try await ctx.waitUntil("in-place idle pin tooltip visible", timeout: 3) { hasVisibleTip() }
      let p1IdleInPlace = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: w1), "work P1 under in-place idle hover")
      ctx.log("Idle hover in-place P1 delta: \(p1IdleInPlace.minY - p1IdleBase.minY) pt")
      ctx.expect(abs(p1IdleInPlace.minY - p1IdleBase.minY) < 1, "in-place idle hover has 0 pt shift",
                 "\(p1IdleInPlace.minY - p1IdleBase.minY) pt")
      captureWithOverlays("05-idle-inplace")
      await E2EInput.hover(to: awayPoint(), in: w)
      try await ctx.waitUntil("in-place idle pin hover off", timeout: 2) { !app.sidebar.hoveringPinDropArea }
      await ctx.sleep(0.25)

      // 4. Long scrolled list (35 pages, scrolled halfway): sticky Pin + Main here, 0 shift, bottom uncovered + Side pane open.
      let longTitles = (1...35).map { "Research article \($0)" }
      let research = try await ctx.workspace(d, "Research", tree: longTitles.map { ($0, []) })
      if let ws = app.currentWorkspace { ws.title = "Research" }
      await ctx.sleep(0.4)
      for (id, title) in zip(research.order, longTitles) { adapter.tab(id)?.title = title }
      await ctx.sleep(0.2)
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 360))
      container.main.scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntil("scrolled sticky header active", timeout: 2) { container.main.label?.section == .main }
      await E2EInput.hover(to: awayPoint(), in: w)
      await ctx.sleep(0.25)
      captureWithOverlays("04-scrolled-rest")

      let visibleLong = research.order.filter { (d.e2eSidebarRowFrame(tabID: $0)?.height ?? 0) > RowSize.pitch - 1 }
      let midID = try ctx.unwrap(visibleLong[safe: 2] ?? visibleLong.first, "visible middle page")
      let botID = try ctx.unwrap(visibleLong.last, "visible bottom page")
      let botBefore = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: botID), "bottom visible row at rest")
      let (gLong, midBefore) = try await startHorizontalDrag(tabID: midID)
      let midAfter = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: midID), "middle row during drag")
      let botAfter = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: botID), "bottom row during drag")
      ctx.log("Scrolled mid shift: \(midAfter.minY - midBefore.minY) pt; bot shift: \(botAfter.minY - botBefore.minY) pt; scrollShift=\(container.main.scrollShift); sideTop=\(String(describing: container.sideTop))")
      ctx.expect(abs(midAfter.minY - midBefore.minY) < 1, "scrolled row did not shift", "\(midAfter.minY - midBefore.minY) pt")
      ctx.expect(abs(botAfter.minY - botBefore.minY) < 1, "scrolled bottom row stayed uncovered", "\(botAfter.minY - botBefore.minY) pt")
      ctx.expectEqual(container.main.scrollShift, 0, "no scrollShift on scrolled drag")
      ctx.expect(container.sideTop == nil, "Side does not cover bottom rows on full list")
      captureWithOverlays("04-scrolled-drag")
      try await releaseCleanly(gLong, on: midBefore)

      // 3. 0 Favorites workspace: folder-tab above title (0 pt shift), expanding on hover into full Favorites drop box.
      for fav in app.library.allFavorites {
        app.effects.unload(fav)
        app.library.removeFavorite(fav)
      }
      let freshTitles = ["Homepage", "Getting started", "API Reference", "Changelog"]
      let fresh = try await ctx.workspace(d, "Fresh Space", tree: freshTitles.map { ($0, []) })
      if let ws = app.currentWorkspace { ws.title = "Fresh Space" }
      await ctx.sleep(0.35)
      for (id, title) in zip(fresh.order, freshTitles) { adapter.tab(id)?.title = title }
      await ctx.sleep(0.25)
      await E2EInput.hover(to: awayPoint(), in: w)
      await ctx.sleep(0.25)
      captureWithOverlays("03-nofav-rest")

      let f1 = fresh.order[0]
      let (gFresh, f1Before) = try await startHorizontalDrag(tabID: f1)
      let f1After = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: f1), "fresh P1 during drag")
      ctx.log("0-Fav P1 shift: \(f1After.minY - f1Before.minY) pt; favFrame=\(String(describing: app.sidebar.dropFrames.favorites))")
      ctx.expect(abs(f1After.minY - f1Before.minY) < 1, "0-Fav P1 did not shift", "\(f1After.minY - f1Before.minY) pt")
      let favFrame = try ctx.unwrap(app.sidebar.dropFrames.favorites, "Favorites folder-tab drop frame")
      captureWithOverlays("03-nofav-drag")

      if let contentH = w.contentView?.bounds.height {
        let tabPt = NSPoint(x: favFrame.midX, y: contentH - favFrame.midY)
        await gFresh.move(to: tabPt, duration: 0.15)
        try await ctx.waitUntil("Favorites folder-tab expanded", timeout: 2) { app.sidebar.tabDrag?.hoveredTarget == .favorites }
        await gFresh.hover(0.3)
        ctx.expect(!app.workspaceRow.isVisible, "hovering Favorites folder-tab did not open workspace switcher")
        captureWithOverlays("03-nofav-tab-hover")
      }
      try await releaseCleanly(gFresh, on: f1Before)

      // 6. Workspace with 2 pinned pages: folder-tab Pin (0 shift), hover expands to full Pin box (0 shift),
      // and dragging a pinned page hides "+ New Page" (0 shift).
      for (idx, name) in favNames.enumerated() {
        _ = app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "fav2-\(idx)"]), title: name, open: false)
      }
      let pinnedTitles = ["Weekly standup", "Sprint board", "PR feedback", "Bug triage", "Release notes"]
      let pinnedWs = try await ctx.workspace(d, "Product", tree: pinnedTitles.map { ($0, []) })
      if let ws = app.currentWorkspace { ws.title = "Product" }
      await ctx.sleep(0.35)
      for (id, title) in zip(pinnedWs.order, pinnedTitles) { adapter.tab(id)?.title = title }
      // Pin the first two pages.
      for id in pinnedWs.order.prefix(2) {
        if let tab = adapter.tab(id), !tab.pinned { app.actions.togglePin(tab, notify: false) }
      }
      await ctx.sleep(0.35)
      await E2EInput.hover(to: awayPoint(), in: w)
      await ctx.sleep(0.25)
      captureWithOverlays("06-pinned-rest")

      // 6a. Dragging unpinned Page 1 -> folder-tab "Drop to pin", no "+ New Page", 0 shift.
      let u1 = pinnedWs.order[2], u2 = pinnedWs.order[3]
      let u2Before = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u2), "unpinned P2 at rest")
      let (gUnpin, u1Before) = try await startHorizontalDrag(tabID: u1)
      let u1After = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u1), "unpinned P1 during drag")
      ctx.log("Pinned-ws unpinned P1 shift: \(u1After.minY - u1Before.minY) pt")
      ctx.expect(abs(u1After.minY - u1Before.minY) < 1, "unpinned P1 did not shift in pinned workspace", "\(u1After.minY - u1Before.minY) pt")
      captureWithOverlays("06-pinned-drag-unpinned")

      // 6b. Hovering folder-tab "Drop to pin" -> expands into full lit "Drop here to pin" box with 0 pt shift.
      if let pinTab = E2EViewFrames.frame("sidebar.lockDropArea", in: w) {
        await gUnpin.move(to: NSPoint(x: pinTab.midX, y: pinTab.midY), duration: 0.15)
        try await ctx.waitUntil("Pin folder-tab expanded", timeout: 2) { app.sidebar.tabDrag?.hoveredTarget == .pinnedSection }
        await gUnpin.hover(0.25)
        let u2PinHover = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u2), "unpinned P2 during pin tab expand")
        ctx.log("Pinned-ws P2 shift on pin tab expand: \(u2PinHover.minY - u2Before.minY) pt")
        ctx.expect(abs(u2PinHover.minY - u2Before.minY) < 1, "expanding Pin folder-tab caused 0 pt shift", "\(u2PinHover.minY - u2Before.minY) pt")
        captureWithOverlays("06-pinned-hover-tab")
      }
      try await releaseCleanly(gUnpin, on: u1Before)

      // 6c. Dragging a pinned page -> clean hairline + quiet air (NO "+ New Page", NO "Top of Main"), 0 pt shift.
      let p1 = pinnedWs.order[0]
      let u1Rest2 = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u1), "unpinned P1 before pinned drag")
      let (gPin, p1Before) = try await startHorizontalDrag(tabID: p1)
      let p1After = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: p1), "pinned P1 during drag")
      let u1DuringPinDrag = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u1), "unpinned P1 during pinned drag")
      ctx.log("Pinned-drag P1 shift: \(p1After.minY - p1Before.minY) pt; U1 shift: \(u1DuringPinDrag.minY - u1Rest2.minY) pt")
      ctx.expect(abs(p1After.minY - p1Before.minY) < 1, "pinned P1 did not shift on pickup", "\(p1After.minY - p1Before.minY) pt")
      ctx.expect(abs(u1DuringPinDrag.minY - u1Rest2.minY) < 1, "unpinned rows did not shift during pinned drag",
                 "\(u1DuringPinDrag.minY - u1Rest2.minY) pt")
      captureWithOverlays("06-pinned-drag-pinned")
      // Drag down below the pin hairline into the quiet space -> real dashed drop slot lights up at top of Main.
      let belowLine = NSPoint(x: u1Rest2.midX, y: u1Rest2.maxY + 18)
      await gPin.move(to: belowLine, duration: 0.15)
      await gPin.hover(0.2)
      captureWithOverlays("06-pinned-drag-pinned-unpin")
      try await releaseCleanly(gPin, on: p1Before)

      // 6d. Regression: dragging 2nd unpinned page (u2) UP past u1 and onto Pin must NOT snap u2 back below u1,
      // must hide the duplicate slot outline while Pin is lit, and releasing on Pin must pin u2.
      let (gU2, u2Rest) = try await startHorizontalDrag(tabID: u2)
      let u1FrameBefore = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u1), "u1 before u2 rises")
      await gU2.move(to: NSPoint(x: u1FrameBefore.midX, y: u1FrameBefore.maxY - 6), duration: 0.15)
      try await ctx.waitUntil("u2 moved above u1", timeout: 2) {
        guard let fU2 = d.e2eSidebarRowFrame(tabID: u2), let fU1 = d.e2eSidebarRowFrame(tabID: u1) else { return false }
        return fU2.minY > fU1.minY
      }
      let pinAreaForU2 = try ctx.unwrap(E2EViewFrames.frame("sidebar.lockDropArea", in: w), "pin area for u2")
      await gU2.move(to: NSPoint(x: pinAreaForU2.midX, y: pinAreaForU2.midY), duration: 0.15)
      try await ctx.waitUntil("u2 hovering Pin", timeout: 2) { app.sidebar.tabDrag?.hoveredTarget == .pinnedSection }
      await gU2.hover(0.15)
      let u2OverPin = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u2), "u2 frame while over Pin")
      let u1OverPin = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u1), "u1 frame while over Pin")
      ctx.log("Bug1 check: u2OverPin.minY=\(u2OverPin.minY) u1OverPin.minY=\(u1OverPin.minY) showsSlot=\(app.sidebar.tabDrag?.showsSlot ?? true)")
      ctx.expect(u2OverPin.minY > u1OverPin.minY, "u2 stayed above u1 while hovering Pin (did not snap back below first page)")
      ctx.expect(app.sidebar.tabDrag?.showsSlot == false, "duplicate list slot outline hidden while Pin box is lit")
      await gU2.release()
      try await ctx.waitUntil("u2 pinned after drop on Pin", timeout: 2) {
        !app.sidebar.isDragging && adapter.tab(u2)?.pinned == true
      }
      _ = u2Rest

      // 6e. Regression: dragging pinned page p1 (1st of 3 pinned: p1, p2, u2) DOWN across the hairline must NOT
      // teleport p1 back up above p2/u2 on the hairline row.
      let p2 = pinnedWs.order[1]
      let (gP1Down, p1Start) = try await startHorizontalDrag(tabID: p1)
      let u2PinnedFrame = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u2), "u2 pinned frame")
      await gP1Down.move(to: NSPoint(x: u2PinnedFrame.midX, y: u2PinnedFrame.minY + 6), duration: 0.15)
      try await ctx.waitUntil("p1 moved below last pinned page u2", timeout: 2) {
        guard let fP1 = d.e2eSidebarRowFrame(tabID: p1), let fU2 = d.e2eSidebarRowFrame(tabID: u2) else { return false }
        return fP1.minY < fU2.minY
      }
      let actionsFrame = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceActions", in: w), "actions hairline frame")
      // Upper half of hairline row (AppKit +y UP -> near actionsFrame.maxY): p1 stays at end of Pinned (below u2).
      await gP1Down.move(to: NSPoint(x: actionsFrame.midX, y: actionsFrame.maxY - 6), duration: 0.12)
      await gP1Down.hover(0.15)
      let p1UpperHair = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: p1), "p1 on upper hairline")
      let u2UpperHair = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u2), "u2 on upper hairline")
      let p2UpperHair = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: p2), "p2 on upper hairline")
      ctx.log("Bug2 upper hairline: p1=\(p1UpperHair.minY) u2=\(u2UpperHair.minY) p2=\(p2UpperHair.minY)")
      ctx.expect(p1UpperHair.minY < u2UpperHair.minY && p1UpperHair.minY < p2UpperHair.minY,
                 "p1 stayed below last pinned page on upper hairline (did not teleport back above pinned pages)")
      // Lower half of hairline row (near actionsFrame.minY): p1 moves smoothly into Top of Main (below hairline, above u1).
      await gP1Down.move(to: NSPoint(x: actionsFrame.midX, y: actionsFrame.minY + 5), duration: 0.12)
      try await ctx.waitUntil("p1 moved below hairline into Main", timeout: 2) {
        app.sidebar.tabDrag?.draggedPosition?.pinned == false
      }
      let p1LowerHair = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: p1), "p1 on lower hairline")
      let u1LowerHair = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: u1), "u1 on lower hairline")
      ctx.log("Bug2 lower hairline: p1=\(p1LowerHair.minY) u1=\(u1LowerHair.minY)")
      ctx.expect(p1LowerHair.minY > u1LowerHair.minY, "p1 landed right above u1 at Top of Main")
      try await releaseCleanly(gP1Down, on: p1Start)

      // 6f. Regression: dragging the only pinned page into Main in a split workspace keeps the Tidy/Clear row's
      // pre-drag height throughout the drag (0 pt shift on untouched rows below), then resizes cleanly on drop.
      let splitPin = try await ctx.workspace(d, "SplitPin", tree: [("Only pinned", []), ("Main A", []), ("Main B", []), ("Side A", [])])
      if let tab = adapter.tab(splitPin.order[0]), !tab.pinned { app.actions.togglePin(tab, notify: false) }
      if let tab = adapter.tab(splitPin.order[3]) { app.actions.toggleTabInSideView(tab) }
      try await ctx.waitUntil("split pinned workspace ready", timeout: 2) {
        adapter.tab(splitPin.order[0])?.pinned == true && adapter.tab(splitPin.order[3])?.displayInSideView == true
      }
      await ctx.sleep(0.25)
      let sp = splitPin.order[0], sm1 = splitPin.order[1], sm2 = splitPin.order[2]
      let sm2Rest = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: sm2), "sm2 at rest")
      let sm1Rest = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: sm1), "sm1 at rest")
      let (gSplitPin, _) = try await startHorizontalDrag(tabID: sp)
      await gSplitPin.move(to: NSPoint(x: sm1Rest.midX, y: sm1Rest.maxY - 6), duration: 0.15)
      try await ctx.waitUntil("only pinned page dragged into Main", timeout: 2) {
        app.sidebar.tabDrag?.draggedPosition?.pinned == false
      }
      await gSplitPin.hover(0.15)
      let sm2During = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: sm2), "sm2 during split unpin drag")
      ctx.log("Split last-pinned drag sm2 delta: \(sm2During.minY - sm2Rest.minY) pt")
      ctx.expect(abs(sm2During.minY - sm2Rest.minY) < 1, "untouched row below did not shift mid-drag",
                 "\(sm2During.minY - sm2Rest.minY) pt")
      await gSplitPin.release()
      try await ctx.waitUntil("only pinned page unpinned after drop", timeout: 2) {
        !app.sidebar.isDragging && adapter.tab(sp)?.pinned == false
      }
      await ctx.sleep(0.2)
      let sm2After = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: sm2), "sm2 after drop")
      let expectedDropDelta = TabListRowMetrics.actionsRowHeight(atTop: false)
        - TabListRowMetrics.actionsRowHeight(atTop: false, followsHeader: true)
      ctx.log("Split last-pinned drop sm2 delta: \(sm2After.minY - sm2Rest.minY) pt (expected \(expectedDropDelta) pt)")
      ctx.expect(abs((sm2After.minY - sm2Rest.minY) - expectedDropDelta) < 1, "actions row resized cleanly after drop",
                 "\(sm2After.minY - sm2Rest.minY) pt")
    }
  }
}
