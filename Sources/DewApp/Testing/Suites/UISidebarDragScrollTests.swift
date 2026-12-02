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
      let sideTable = try ctx.unwrap(list.sideTable, "side table")
      let clip = container.scroll.contentView

      @MainActor func mainOrder(_ ws: String) -> [String] { ctx.order(d, ws).filter { ctx.tab(d, $0)?.area == .main } }
      @MainActor func offset() -> CGFloat { clip.bounds.minY }
      /// Main's rows in view, in window coordinates (y up): where its scroll view is at rest, not where the stuck "Drop
      /// here to lock" pushes it down while a page is dragged (`Part.scrollShift`).
      @MainActor func mainView() -> NSRect {
        container.convert(container.main.scroll.frame.offsetBy(dx: 0, dy: -container.main.scrollShift), to: nil)
      }
      /// The empty Side section's drop area while dragging, in window coordinates.
      @MainActor func dropArea() -> NSRect? {
        let last = sideTable.numberOfRows - 1
        guard last >= 0, list.row(last, in: sideTable)?.debugID == "empty.side" else { return nil }
        return sideTable.convert(sideTable.rect(ofRow: last), to: nil)
      }
      @MainActor func x() -> CGFloat { mainView().minX + TabListContainerView.bleed + mainView().width * 0.3 }
      /// A point `depth` pt into Main's bottom zone (the empty Side section's label, over the drop area) or its top one
      /// (Main's title, stuck on its top edge or in its place, else the hairline and New Page button stuck there), from
      /// the zone's inner edge.
      @MainActor func bottomZone(_ depth: CGFloat) -> NSPoint { NSPoint(x: x(), y: mainView().minY - depth) }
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
        try await ctx.waitUntil("the split screen's drop area", timeout: 2) { dropArea() != nil }
        await g.hover(0.3)  // the slides (0.1 s) settled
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
      // 0. The list at its top, a page picked up low: the lift takes Main's title off its top edge, and "Drop here to lock"
      //    sticks there then, pushing the pages down. The rows still show as far higher as the drop area's room.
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
      let lowRoom = topView.height - mainView().height
      let lowAfter = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: lowAbove), "the row above it, while dragging")
      ctx.log("picked up low at the top: push \(container.main.scrollShift) pt; drop area's room \(lowRoom) pt; row \(lowBefore.minY) → \(lowAfter.minY)")
      ctx.expect(container.main.scrollShift > 0, "the lift stuck Drop here to lock on Main's top edge", "\(container.main.scrollShift) pt")
      ctx.expect(abs(lowAfter.minY - (lowBefore.minY + lowRoom)) < 1, "lifted past the title, the row is as far higher as the drop area's room",
                 "\(lowAfter.minY - lowBefore.minY) pt")
      try await dropInTheMiddle(lowDrag, lowPicked, long.ws)

      // The list at its end: the last page is the active one.
      let last = try ctx.unwrap(mainOrder(long.ws).last, "last page")
      try await ctx.clickRow(d, w, last)
      await ctx.sleep(0.35)

      // 1. A page in the bottom quarter: the list moves up by the drop area's room, and the rows that were around the
      //    page stay in view above it. Held where it was picked up, the list stays.
      let order = mainOrder(long.ws)
      let picked = order[order.count - 2], above = order[order.count - 3]
      let rowBefore = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: above), "the row above the page")
      let viewBefore = mainView()
      ctx.expect(rowBefore.midY - viewBefore.minY < viewBefore.height * DragStartShift.bottomFraction, "in the bottom quarter")
      let scrolledBefore = app.dragController.edgeScrolledDistance
      var g = try await pickUp(picked)
      let room = viewBefore.height - mainView().height
      let rowAfter = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: above), "the row above the page, in view while dragging")
      ctx.log("picked up \(viewBefore.maxY - rowBefore.midY) pt down \(viewBefore.height) pt of rows; drop area's room \(room) pt; row \(rowBefore.minY) → \(rowAfter.minY)")
      ctx.expect(room > 60, "the drop area took room from Main's rows", "\(room) pt")
      ctx.expect(abs(rowAfter.minY - (rowBefore.minY + room)) < 1, "the row is as far higher as the drop area's room",
                 "\(rowAfter.minY - rowBefore.minY) pt")
      ctx.expect(rowAfter.minY >= mainView().minY - 0.5, "above the Side section")
      let atRest = await hold(g, at: g.position, for: 0.4)
      ctx.expectEqual(atRest, 0, "held where it was picked up, the list stays")
      ctx.expectEqual(app.dragController.edgeScrolledDistance, scrolledBefore, "no edge scroll")
      ctx.capture(w, "drag-scroll-picked-up-low")

      // 2. Up the list from its top edge: held there past the wait, it scrolls up, the slot following the rows going by.
      let topVisible = try ctx.unwrap(order.first { d.e2eSidebarRowFrame(tabID: $0) != nil }, "top row in view")
      _ = await hold(g, at: middle(), for: 0.15)
      let up = await hold(g, at: topZone(22), for: 0.6)
      ctx.log("22 pt into the top zone (on Main's stuck title) for 0.6 s: \(up) pt")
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
      // Read before the pick-up, not taken as 0: the click on the first page leaves "Drop here to lock" (above the
      // hairline until a page is pinned) scrolled past.
      let highUp = offset()
      g = try await pickUp(fromTop)
      ctx.expectEqual(offset() - highUp, 0, "a page high up doesn't move the list")
      let lastVisible = try ctx.unwrap(mainOrder(long.ws).last { d.e2eSidebarRowFrame(tabID: $0) != nil }, "last row in view")
      _ = await hold(g, at: middle(), for: 0.15)
      let down = await hold(g, at: bottomZone(22), for: 0.6)
      ctx.log("22 pt into the bottom zone (on the Side label) for 0.6 s: \(down) pt")
      ctx.expect(down > 60, "it scrolled down", "\(down) pt")
      let slotDown = try ctx.unwrap(d.e2eDragProjection()?.anchorTabID, "slot")
      let downOrder = mainOrder(long.ws)
      ctx.expect((downOrder.firstIndex(of: slotDown) ?? -1) > (downOrder.firstIndex(of: lastVisible) ?? .max),
                 "the slot at a page that was below the rows in view")
      ctx.capture(w, "drag-scroll-down")

      // 4. The zone's wait: up from the split screen's drop area through the bottom zone to the rows, the list stays;
      //    held in the zone less than the wait, it stays; held on, it scrolls.
      let area = try ctx.unwrap(dropArea(), "drop area")
      await g.move(to: NSPoint(x: x(), y: area.midY), duration: 0.25)
      await g.hover(0.15)
      ctx.expectEqual(adapter.dragHoveredTarget(), "emptyArea", "the drop area is the target")
      let beforePass = offset()
      await g.move(to: middle(), duration: 0.12)
      await g.hover(0.3)
      ctx.expectEqual(offset() - beforePass, 0, "passing through the zone, the list stays")
      await g.move(to: bottomZone(22), duration: 0.1)
      let beforeWait = offset()
      let untrackedBefore = app.dragController.edgeScrollUntrackedTicks
      await g.hover(DragEdgeScroll.startDelay - 0.15)
      ctx.expectEqual(offset() - beforeWait, 0, "less than the wait, the list stays")
      // (A still pointer in a zone with the list still isn't hit-tested again each frame; only the wait goes on.)
      let untracked = app.dragController.edgeScrollUntrackedTicks - untrackedBefore
      ctx.log("waiting in the zone: \(untracked) frames not tracked again")
      if !SidebarDragFixes.edgeScrollTracksEveryFrame {
        ctx.expect(untracked > 0, "waiting in the zone, the still pointer isn't tracked again every frame", "\(untracked)")
      }
      ctx.expect(adapter.dragHoveredTarget() == nil, "on the Side label, the drop area isn't the target")
      ctx.expect(d.e2eDragProjection()?.anchorTabID.map { ctx.tab(d, $0)?.area == .main } == true, "the slot on Main's last rows")
      await g.hover(0.5)
      ctx.expect(offset() - beforeWait > 20, "held on, it scrolls", "\(offset() - beforeWait) pt")
      try await dropInTheMiddle(g, fromTop, long.ws)
      ctx.checkTree(d, "after the drop scrolled down to")

      // 5. Dropped a few rows up at the list's end: the drop area's room goes back, and the list slides down into it
      //    (from where it was drawn) to where it was before the drag.
      let end = try ctx.unwrap(mainOrder(long.ws).last, "last page")
      try await ctx.clickRow(d, w, end)
      await ctx.sleep(0.35)
      // At its end. A click on the last row doesn't scroll while it's in view, and the list is where the drops above
      // left it, which their edge scrolls' timing decides: one point short of its end on a test Mac's 1x screen, the
      // last row cut by a point. The pick-up then lifts the list as far, and the drop puts it at its end, one point
      // lower than before the drag. (A posted wheel scroll didn't move it that last point there.)
      let endOffset = max(0, (list.table?.frame.height ?? 0) - container.main.scroll.frame.height)
      ctx.log("the list \(endOffset - offset()) pt short of its end")
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: endOffset))
      container.main.scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntil("the list at its end", timeout: 2) { offset() >= endOffset - 0.01 }
      await ctx.sleep(0.2)
      let endOrder = mainOrder(long.ws)
      let low = endOrder[endOrder.count - 2], target = endOrder[endOrder.count - 6]
      let endBefore = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: end), "last row")
      g = try await pickUp(low)
      let endRoom = viewBefore.height - mainView().height
      await g.move(to: try ctx.unwrap(d.e2eSidebarRowFrame(tabID: target).map { NSPoint(x: x(), y: $0.maxY - 8) }, "row"),
                   duration: 0.3)
      await g.hover(0.2)
      ctx.expectEqual(d.e2eDragProjection()?.anchorTabID, target, "the slot at a row above")
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      let endID = try ctx.unwrap(list.rows.first { $0.tab?.id.uuidString == end }?.id, "last row's id")
      ctx.log("dropped at the end: the last row slid \(list.lastSlides[endID] ?? 0) pt; the drop area's room \(endRoom) pt")
      ctx.expect(abs((list.lastSlides[endID] ?? 0) + endRoom) < 1, "the last row slid down by the drop area's room")
      await ctx.sleep(0.2)
      let endAfter = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: end), "last row")
      ctx.expect(abs(endAfter.minY - endBefore.minY) < 1, "back where it was before the drag")
      ctx.expectEqual(mainOrder(long.ws).firstIndex(of: low).map { mainOrder(long.ws)[safe: $0 + 1] }, target, "dropped above it")

      // 5b. The empty Side section's label scrolls Main down, and with Main at its end it's still Main's end, not the
      //     split screen: the target stays off the drop area, and a release leaves the page in Main.
      let fromMiddle = try ctx.unwrap(mainOrder(long.ws).first { (d.e2eSidebarRowFrame(tabID: $0)?.height ?? 0) > 39 }, "a page in view")
      let middleRow = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: fromMiddle), "its row")
      g = await E2EDragGesture.begin(at: NSPoint(x: middleRow.minX + middleRow.width * 0.3, y: middleRow.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.08)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      await g.hover(0.3)
      let sideLabel = try ctx.unwrap(dropArea(), "drop area").maxY + TabListDividerView.height(atTop: false) / 2
      _ = await hold(g, at: middle(), for: 0.15)
      let toEnd = await hold(g, at: NSPoint(x: x(), y: sideLabel), for: 1.8)
      let atEnd = offset()
      await g.hover(0.4)
      ctx.log("on the empty Side label for 1.8 s: Main \(toEnd) pt, then still at \(offset() - atEnd) pt")
      ctx.expect(toEnd > 20 && offset() == atEnd, "Main scrolled down to its end", "\(toEnd) pt, then \(offset() - atEnd) pt")
      ctx.expect(adapter.dragHoveredTarget() != "emptyArea", "at Main's end, the label still isn't the split screen's")
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      ctx.expectEqual(ctx.tab(d, fromMiddle)?.area, .main, "released on the label, the page stays in Main")
      ctx.checkTree(d, "after the drop on the empty Side label")
      await ctx.sleep(0.3)

      // 6. The split screen's drop area waits a quarter second: the last page picked up (the list lifted, the pointer then
      //    over the drop area) and let go at once stays in its place; held still there, the area lights and takes it.
      let lastPage = try ctx.unwrap(mainOrder(long.ws).last, "last page")
      let orderBeforeQuick = mainOrder(long.ws)
      let lastRow = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: lastPage), "last row")
      let start = NSPoint(x: lastRow.minX + lastRow.width * 0.3, y: lastRow.midY)
      g = await E2EDragGesture.begin(at: start, in: w)
      await g.move(to: NSPoint(x: start.x + 12, y: start.y + 6), duration: 0.05)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      try await ctx.waitUntil("the drop area under the pointer", timeout: 0.15) { dropArea()?.contains(g.position) == true }
      ctx.expect(adapter.dragHoveredTarget() == nil, "the drop area isn't a target yet")
      await g.release(hold: 0)
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      ctx.expectEqual(ctx.tab(d, lastPage)?.area, .main, "let go at once, the page stays in Main")
      ctx.expectEqual(mainOrder(long.ws), orderBeforeQuick, "in its place")
      await ctx.sleep(0.3)
      let again = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: lastPage), "last row")
      // One drag event, then none: the lift comes after the drag's first tracking, and the drag tracks
      // the pointer again once the list has moved under it.
      g = await E2EDragGesture.begin(at: NSPoint(x: again.minX + again.width * 0.3, y: again.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 6), duration: 0.001)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      try await ctx.waitUntil("held truly still, the drop area lights", timeout: 1) { adapter.dragHoveredTarget() == "emptyArea" }
      ctx.capture(w, "drag-scroll-drop-area-after-delay")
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
      // Main's title stays too.
      ctx.expectEqual(stuckHeight, TabListDividerView.height(atTop: true) + WorkspaceActionsRow.rowHeight(atTop: false) + Metrics.tabRowPitch,
                      "Main's title, the hairline's row under it and the button")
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
      let labelPoint = NSPoint(x: inView(container.main).minX + inView(container.main).width * 0.3, y: inView(container.main).maxY - 16)
      await g.move(to: NSPoint(x: labelPoint.x, y: inView(container.main).midY), duration: 0.2)
      await g.move(to: labelPoint, duration: 0.15)
      await g.hover(0.08)
      ctx.expect(container.main.label?.section == .main, "the button is stuck while dragging")
      @MainActor func firstWhollyUnder() -> String? {
        order(long.ws, .main).first { $0 != dragged && (d.e2eSidebarRowFrame(tabID: $0)?.height ?? 0) > 39 }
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

      let long = try await ctx.workspace(d, "SideLabelZone", tree: (1...40).map { ("\($0)", []) })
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
      // Both parts scrolled to the middle of their pages.
      E2EInput.scroll(dy: -300, at: NSPoint(x: inView(container.main).midX, y: inView(container.main).midY), in: w)
      E2EInput.scroll(dy: -120, at: NSPoint(x: inView(container.side).midX, y: inView(container.side).midY), in: w)
      try await ctx.waitUntil("both parts scrolled", timeout: 2) { offsets().main > 100 && offsets().side > 40 }
      await ctx.sleep(0.3)

      let dragged = try ctx.unwrap(order(long.ws, .main).first { (d.e2eSidebarRowFrame(tabID: $0)?.height ?? 0) > 39 }, "a page in view")
      let src = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: dragged), "its row")
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.08)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      await g.hover(0.3)
      // The Side section's label is its New Side Page button (stuck on its top edge: it's scrolled).
      let sideLabel = inView(container.side).maxY - Metrics.tabRowPitch / 2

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
  }
}
