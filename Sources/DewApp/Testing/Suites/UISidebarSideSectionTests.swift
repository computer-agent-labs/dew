#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The Side section follows Main, and under a long Main sits on the list's bottom edge as tall as its pages, growing
/// with them until the two share the list evenly (`SidebarSectionShares`): in a short workspace it's right under Main,
/// in a long one Main scrolls above it. While a page is dragged it works as Main: with pages, the placeholder where
/// the page lands among them and no drop area; empty, a drop area the size of Main's, which only once Main fills the
/// list grows on the list's bottom edge to fit the split screen's icon.
extension UISuites {
  func addSideSectionTests(_ s: E2ESuite) {
    s.test("sidebar: the Side section follows Main, grows with its pages until it shares the list evenly with Main, and while dragging works as Main: a drop area only when empty, Main's size unless Main fills the list, then with the icon on the bottom edge",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      let table = try ctx.unwrap(list.table, "table")
      let sideTable = try ctx.unwrap(list.sideTable, "side table")
      let content = try ctx.unwrap(w.contentView, "content view")

      @MainActor func mainHeight() -> CGFloat { table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0 }
      @MainActor func sideHeight() -> CGFloat {
        sideTable.numberOfRows > 0 ? sideTable.rect(ofRow: sideTable.numberOfRows - 1).maxY : 0
      }
      /// The Side section on the list's bottom edge, as tall as its rows: under a Main that scrolls, less the few points
      /// under Main's last whole row (`SidebarSectionShares`), left empty under the Side section.
      @MainActor func sideFitsItsPages() -> Bool {
        container.sideTop.map { let gap = container.bounds.height - sideHeight() - $0; return gap > -0.5 && gap < RowSize.pitch } == true
      }
      /// The Side section right under Main's rows (Main's label and pinned pages are the Pinned part above Main's).
      @MainActor func underMain() -> Bool {
        container.sideTop.map { abs($0 - (container.pinnedHeight + mainHeight())) < 0.5 } == true
      }
      /// The Side section's top edge from the window's top edge.
      @MainActor func sideTopInWindow() -> CGFloat? {
        container.sideTop.map { content.bounds.height - container.convert(NSPoint(x: 0, y: $0), to: nil).y }
      }
      /// An empty Side section's drop area (its last row while dragging), in the side table.
      @MainActor func dropArea() -> NSRect? {
        let last = sideTable.numberOfRows - 1
        guard last >= 0, list.row(last, in: sideTable)?.debugID == "empty.side" else { return nil }
        return sideTable.rect(ofRow: last)
      }
      /// An empty Main's drop area while dragging, in the main table.
      @MainActor func mainDropArea() -> NSRect? {
        (0..<table.numberOfRows).first { list.row($0, in: table)?.debugID == "empty.main" }.map { table.rect(ofRow: $0) }
      }
      @MainActor func order(_ ws: String, _ area: E2ETabSnapshot.Area) -> [String] { ctx.order(d, ws).filter { ctx.tab(d, $0)?.area == area } }
      @MainActor func makeSidePages(_ ids: some Sequence<String>) {
        for id in ids { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
      }
      /// Picks up row `id`, then holds it over `point` (window coordinates, read once the list shows the drag) and returns
      /// the gesture, not released.
      @MainActor func pickUp(_ id: String, over point: @MainActor () -> NSPoint?) async throws -> E2EDragGesture {
        let src = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(ctx.name(d, id))")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.08)
        try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
        await ctx.sleep(0.2)
        await g.move(to: try ctx.unwrap(point(), "drop point"), duration: 0.35)
        await g.hover(0.15)
        return g
      }
      /// A point in the lower quarter of row `id`, in window coordinates.
      @MainActor func lowerPart(_ id: String) -> NSPoint? {
        d.e2eSidebarRowFrame(tabID: id).map { NSPoint(x: $0.minX + $0.width * 0.3, y: $0.minY + $0.height * 0.25) }
      }
      /// Row `id` is in the Side section's table.
      @MainActor func inSideTable(_ id: String) -> Bool {
        UUID(uuidString: id).flatMap(list.rowIndex(ofTab:)).flatMap(list.place(ofRow:))?.0 === sideTable
      }
      /// The drop area's middle, in window coordinates.
      @MainActor func dropAreaMiddle() -> NSPoint? {
        dropArea().map { sideTable.convert(NSPoint(x: $0.midX, y: $0.midY), to: nil) }
      }

      // A short workspace: the Side section right under Main, as before.
      let short = try await ctx.workspace(d, "SideShort", tree: [("a", []), ("b", []), ("s1", []), ("s2", [])])
      makeSidePages([short["s1"], short["s2"]])
      try await ctx.waitUntil("two side pages", timeout: 3) { [short["s1"], short["s2"]].allSatisfy { ctx.tab(d, $0)?.area == .side } }
      try await ctx.waitUntil("the Side section right under Main", timeout: 3) {
        underMain()
      }
      ctx.log("window \(content.bounds.height) pt; short: Side at \(sideTopInWindow() ?? -1) pt, Main \(mainHeight()) pt")

      // Dragging a main page onto the side pages: as Main, a Side section with pages shows no drop area, only the
      // placeholder where the page lands among them. On the lower half of its last page: after it, the section's end.
      let lastShortSide = try ctx.unwrap(order(short.ws, .side).last, "last side page")
      var g = try await pickUp(short["a"]) { lowerPart(lastShortSide) }
      ctx.expect(dropArea() == nil, "no drop area in a Side section with pages")
      ctx.expectEqual(d.e2eDragProjection()?.anchorTabID, lastShortSide, "the placeholder at its last page")
      ctx.expectEqual(d.e2eDragProjection()?.above, false, "after it")
      ctx.expect(inSideTable(short["a"]), "the placeholder in the Side section")
      ctx.expect(underMain(), "the Side section stays right under Main")
      await g.hover(0.3)  // the slides (0.1 s) settled
      ctx.capture(w, "side-short-drag")
      let before = d.e2eWorkspaces()
      let sideBefore = order(short.ws, .side)
      await g.release()
      try await ctx.waitUntil("a is a side page", timeout: 3) { ctx.tab(d, short["a"])?.area == .side }
      ctx.expectEqual(order(short.ws, .side), sideBefore + [short["a"]], "dropped at the end of the Side section")
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on the short Side section")
      // ⌘Z (Undo's command): the drop is one step, with no toast; a goes back to Main where it was.
      let mainBefore = before.first { $0.id == short.ws }?.tabs.filter { $0.area == .main }.map(\.id)
      ctx.expect(!app.toasts.toasts.contains { $0.title.contains("Page moved") }, "no toast for a move in place")
      app.commandSystem?.env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("⌘Z puts a back in Main", timeout: 3) { ctx.tab(d, short["a"])?.area == .main }
      ctx.expectEqual(order(short.ws, .main), mainBefore ?? [], "where it was")
      ctx.expectEqual(order(short.ws, .side), sideBefore, "the Side section as before")

      // An empty Side section under a short Main: while a page is dragged its drop area shows right under Main,
      // the drop area as tall as its text needs and the rest of the list empty under it.
      let sideEmpty = try await ctx.workspace(d, "SideEmpty", tree: [("m1", []), ("m2", []), ("m3", [])])
      try await ctx.waitUntil("its rows", timeout: 3) { UUID(uuidString: sideEmpty["m3"]).flatMap(list.rowIndex(ofTab:)) != nil }
      await ctx.sleep(0.2)
      g = try await pickUp(sideEmpty["m1"], over: dropAreaMiddle)
      let emptyDrop = try ctx.unwrap(dropArea(), "the empty Side section's drop area while dragging")
      ctx.log("empty side: drop area \(emptyDrop.minY)–\(emptyDrop.maxY) pt in a \(container.side.frame.height) pt Side section")
      _ = ctx.capture(w, "side-section-empty-side-drop-area")
      ctx.expectEqual((d as? E2EShellAdapter)?.dragHoveredTarget(), "emptyArea", "its drop area is the target")
      ctx.expect(underMain(), "right under Main")
      ctx.expect(emptyDrop.height < 120, "as tall as its text needs", "\(emptyDrop.height) pt")
      ctx.expect(container.side.frame.height - emptyDrop.maxY > 300, "not down to the bottom of the list")
      ctx.capture(w, "side-empty-drag")
      await g.release()
      try await ctx.waitUntil("m1 is a side page", timeout: 3) { ctx.tab(d, sideEmpty["m1"])?.area == .side }

      // An empty Main (a reported screenshot: only side pages, one of them dragged): Main's drop area is the empty Side
      // section's size, and the Side section, with a page besides it, shows the placeholder among its pages.
      let mainEmpty = try await ctx.workspace(d, "MainEmpty", tree: [("x", []), ("y", [])])
      makeSidePages([mainEmpty["x"], mainEmpty["y"]])
      try await ctx.waitUntil("their rows in the Side section", timeout: 3) { inSideTable(mainEmpty["x"]) && inSideTable(mainEmpty["y"]) }
      await ctx.sleep(0.2)
      let sideOrder = order(mainEmpty.ws, .side)
      let (first, last) = (try ctx.unwrap(sideOrder.first, "first side page"), try ctx.unwrap(sideOrder.last, "last side page"))
      g = try await pickUp(first) { lowerPart(last) }
      let mainDrop = try ctx.unwrap(mainDropArea(), "Main's drop area while dragging")
      ctx.log("empty main: Main's drop area \(mainDrop.height) pt, the empty Side section's \(emptyDrop.height) pt")
      _ = ctx.capture(w, "side-section-empty-main-drop-area")
      ctx.expectEqual(mainDrop.height, emptyDrop.height, "Main's drop area and the empty Side section's are the same size")
      ctx.expect(dropArea() == nil, "no drop area in the Side section with a page besides it")
      ctx.expectEqual(d.e2eDragProjection()?.anchorTabID, last, "the placeholder at the other side page")
      await g.hover(0.3)  // the slides (0.1 s) settled
      ctx.capture(w, "side-only-drag")
      await g.release()
      try await ctx.waitUntil("dropped after the other one", timeout: 3) { order(mainEmpty.ws, .side) == [last, first] }

      // The only side page dragged into Main and back onto the Side section's drop area: the target takes its slot out
      // of Main, and the Side section stays where it is instead of moving up with Main's rows, which would leave the
      // pointer under the area, over nothing.
      let back = try await ctx.workspace(d, "SideBack", tree: [("m", []), ("s", [])])
      makeSidePages([back["s"]])
      try await ctx.waitUntil("its row in the Side section", timeout: 3) { inSideTable(back["s"]) }
      await ctx.sleep(0.2)
      g = try await pickUp(back["s"]) { lowerPart(back["m"]) }
      try await ctx.waitUntil("the Side section's drop area", timeout: 2) { dropArea() != nil }
      let backTop = try ctx.unwrap(container.sideTop, "Side section")
      await g.move(to: try ctx.unwrap(dropArea().map { sideTable.convert(NSPoint(x: $0.midX, y: $0.maxY - 10), to: nil) }, "lower part of the area"),
                   duration: 0.2)
      await g.hover(0.15)
      await g.move(to: NSPoint(x: g.position.x + 6, y: g.position.y + 3), duration: 0.1)
      await g.hover(0.15)
      ctx.expectEqual((d as? E2EShellAdapter)?.dragHoveredTarget(), "emptyArea", "the drop area stays the target")
      ctx.expectEqual(container.sideTop, backTop, "the Side section stays where it was")
      ctx.expect(d.e2eDragProjection()?.anchorTabID == nil, "no slot in Main besides it")
      await g.hover(0.3)  // the slides (0.1 s) settled
      ctx.capture(w, "side-back-drag")
      await g.release()
      try await ctx.waitUntil("the drag ended", timeout: 3) { d.e2eDragProjection() == nil }
      ctx.expectEqual(ctx.tab(d, back["s"])?.area, .side, "still a side page")
      // The same with Main just short of filling the list: the slot in Main grows the Side section's drop
      // area on the bottom edge, and entering it takes the slot out. The Side section stays there instead of going back
      // under Main, which would put a Main page under the pointer and the slot back, at each move.
      let pitch = RowSize.pitch
      // Main's rows while dragging: its label, the in-place Pin target (same height as the hairline after Main's
      // header), the New Page row, and the pages; the empty Side section is its label and its drop area.
      let aboveMainsPages = TabListDividerView.height(atTop: true)
        + WorkspaceActionsRow.rowHeight(atTop: false, followsHeader: true) + pitch
      let fitting = Int(((container.bounds.height - aboveMainsPages - TabListDividerView.height(atTop: false) - emptyDrop.height) / pitch).rounded(.down))
      let threshold = try await ctx.workspace(d, "SideThreshold", tree: (0...fitting).map { ("t\($0)", []) })
      makeSidePages([threshold["t0"]])
      try await ctx.waitUntil("its row in the Side section", timeout: 3) { inSideTable(threshold["t0"]) }
      let firstMain = try ctx.unwrap(order(threshold.ws, .main).first, "first main page")
      try await ctx.clickRow(d, w, firstMain)
      await ctx.sleep(0.35)
      g = try await pickUp(threshold["t0"]) { lowerPart(firstMain) }
      // (Grown by the icon's room, and by the few points under Main's last whole row, so it reaches the bottom edge.)
      let grown = await ctx.poll(timeout: 2) {
        dropArea().map { $0.height - emptyDrop.height - SideSectionPlacement.dropAreaIconRoom }.map { $0 > -1 && $0 < RowSize.pitch } == true
          && sideFitsItsPages()
      }
      try ctx.require(grown, "the drop area grown on the bottom edge",
                      "drop area \(dropArea().map { "\($0.height)" } ?? "none") pt (empty \(emptyDrop.height) + icon \(SideSectionPlacement.dropAreaIconRoom)); "
                        + "list \(container.bounds.height) pt, Pinned part \(container.pinnedHeight), Main's rows \(mainHeight()) in \(container.main.frame.height), "
                        + "Side at \(container.sideTop.map { "\($0)" } ?? "nil"), its rows \(sideHeight()) in \(container.side.frame.height)")
      let grownTop = try ctx.unwrap(container.sideTop, "Side section")
      ctx.log("threshold: \(fitting) main pages, Main \(mainHeight()) pt with the slot in a \(container.bounds.height) pt list")
      // Over the area where Main's rows would be without the slot.
      let overMain = try ctx.unwrap(dropArea().map { sideTable.convert(NSPoint(x: $0.midX, y: $0.minY + 30), to: nil) }, "area")
      await g.move(to: overMain, duration: 0.2)
      await g.hover(0.15)
      await g.move(to: NSPoint(x: g.position.x + 6, y: g.position.y - 3), duration: 0.1)
      await g.hover(0.15)
      ctx.expectEqual((d as? E2EShellAdapter)?.dragHoveredTarget(), "emptyArea", "the grown drop area stays the target")
      ctx.expectEqual(container.sideTop, grownTop, "the Side section stays on the bottom edge")
      ctx.expect(d.e2eDragProjection()?.anchorTabID == nil, "no slot in Main besides it")
      await g.release()
      try await ctx.waitUntil("the drag ended", timeout: 3) { d.e2eDragProjection() == nil }
      ctx.expectEqual(ctx.tab(d, threshold["t0"])?.area, .side, "still a side page")

      // A long workspace with two side pages: Main runs past the bottom of the list, so the Side section sits on that
      // edge as tall as its pages, and Main scrolls above it.
      let long = try await ctx.workspace(d, "SideLong", tree: (1...38).map { ("\($0)", []) })
      let o = long.order
      try await ctx.waitUntil("every page has a row", timeout: 3) { o.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil } }
      makeSidePages([long["37"], long["38"]])
      let mainOrder = order(long.ws, .main)
      // (Main's label comes in above its rows on the list's next pass: a click before that lands a row too high.)
      try await ctx.waitUntil("the list shows the Side section, Main under its label", timeout: 3) {
        list.rows.first?.debugID == "header.main" && list.sideStart < list.rows.count
      }
      await E2EInput.settle(0.2)
      try await ctx.clickRow(d, w, try ctx.unwrap(mainOrder.first, "first main page"))
      try await ctx.waitUntil("the Side section on the bottom edge, as tall as its two pages", timeout: 3) {
        sideFitsItsPages() && order(long.ws, .side).count == 2
      }
      ctx.log("long, 2 side pages: Side at \(sideTopInWindow() ?? -1) pt (\(sideHeight()) pt tall), Main \(mainHeight()) pt in a \(container.main.frame.height) pt part")
      ctx.expectEqual(sideHeight(), TabListDividerView.height(atTop: false) + 3 * RowSize.pitch, "its label, New Side Page and the two pages")
      ctx.expectEqual(list.row(0, in: sideTable)?.debugID, "header.side", "its label first")
      ctx.expectEqual(list.row(1, in: sideTable)?.debugID, "create.side", "then New Side Page")
      ctx.expect(container.side.sticky == nil && container.side.label == nil, "every row in its place: New Side Page isn't pinned")
      ctx.expect(mainHeight() > container.main.frame.height, "Main runs past it")
      // Main's New Page button is the first row under its hairline, in view at the list's top: no copy
      // on Main's bottom edge above the Side section.
      ctx.expect(container.sticky == nil && container.main.label == nil, "Main's New Page button in its own place, at the top")
      ctx.expectEqual(Array(list.rows.prefix(3).map(\.debugID)), ["header.main", "actions", "create.main"],
                      "Main's label, the hairline, then New Main Page")
      ctx.expect(mainOrder.last.map { d.e2eSidebarRowFrame(tabID: $0) == nil } == true, "Main's last page is out of sight")
      ctx.expect(d.e2eSidebarRowFrame(tabID: long["37"]) != nil, "the side pages are in sight")
      ctx.capture(w, "side-long-two")

      // More side pages than half the list holds: the Side section grows up until it shares the list with Main, each
      // part about as tall as the other (`SidebarSectionShares`), each scrolling on its own. (Fewer, it would keep them
      // all, as tall as its rows.)
      let more = (27...36).reversed().map { long["\($0)"] }
      makeSidePages(more)
      try await ctx.waitUntil("twelve side pages", timeout: 3) { order(long.ws, .side).count == 12 }
      try await ctx.waitUntil("the Side section in its share of the list", timeout: 3) {
        container.sideTop != nil && sideHeight() > container.side.frame.height + 0.5
          && abs(container.main.frame.height - container.side.frame.height) < 2 * RowSize.pitch
      }
      ctx.log("long, 12 side pages: Side at \(sideTopInWindow() ?? -1) pt, \(sideHeight()) pt of rows in a \(container.side.frame.height) pt part")
      ctx.expect(sideHeight() > container.side.frame.height, "its pages run past the bottom: it scrolls on its own")
      ctx.expect(container.side.sticky == nil, "New Side Page is at the Side part's top, not on its bottom edge")

      // Scrolling Main leaves the Side section where it is.
      let mainPoint = container.convert(NSPoint(x: container.bounds.midX, y: container.main.frame.midY), to: nil)
      let offset = container.scroll.contentView.bounds.minY
      let sideTopBefore = container.sideTop
      E2EInput.scroll(dy: -200, at: mainPoint, in: w)
      try await ctx.waitUntil("Main scrolled", timeout: 2) { container.scroll.contentView.bounds.minY > offset + 20 }
      ctx.expectEqual(container.sideTop, sideTopBefore, "the Side section stays where it is")
      ctx.capture(w, "side-long")

      // Back to two side pages: back down to the bottom edge.
      makeSidePages(more)
      try await ctx.waitUntil("two side pages again", timeout: 3) { order(long.ws, .side).count == 2 }
      try await ctx.waitUntil("the Side section back on the bottom edge", timeout: 3) { sideFitsItsPages() }
      // The last page moved back is Main's active page now: the list slides to it (0.2 s) before a row is picked up.
      await ctx.sleep(0.35)

      // Dragging a main page onto the side pages in the long workspace: no drop area, the placeholder after the last
      // side page, and the Side section one row taller on the bottom edge.
      let dragged = mainOrder[1]
      let lastSide = try ctx.unwrap(order(long.ws, .side).last, "last side page")
      g = try await pickUp(dragged) { lowerPart(lastSide) }
      ctx.expect(dropArea() == nil, "no drop area in a Side section with pages")
      ctx.expectEqual(d.e2eDragProjection()?.anchorTabID, lastSide, "the placeholder at the last side page")
      ctx.expect(sideFitsItsPages(), "on the bottom edge, as tall as its rows")
      ctx.expectEqual(sideHeight(), TabListDividerView.height(atTop: false) + 4 * RowSize.pitch, "its label, New Side Page, the two pages and the placeholder")
      await g.hover(0.3)  // the slides (0.1 s) settled
      ctx.capture(w, "side-long-drag")
      let beforeLong = d.e2eWorkspaces()
      let sideBeforeLong = order(long.ws, .side)
      await g.release()
      try await ctx.waitUntil("the page is a side page", timeout: 3) { ctx.tab(d, dragged)?.area == .side }
      ctx.expectEqual(order(long.ws, .side), sideBeforeLong + [dragged], "dropped at the end of the Side section")
      ctx.expect(E2ETabInvariants.conservation(before: beforeLong, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on the long Side section")
      try await ctx.waitUntil("the Side section back on the bottom edge, as tall as its three pages", timeout: 3) {
        sideFitsItsPages() && abs(sideHeight() - (TabListDividerView.height(atTop: false) + 4 * RowSize.pitch)) < 0.5
      }

      // No side pages under the long Main: to keep zero layout shift and avoid covering Main's bottom rows on pickup,
      // the empty Side drop area appends to the end of Main's scroll document (`sideTop == nil`), reachable by scrolling
      // Main to the bottom (while the right split-screen panel also opens in hover mode).
      makeSidePages(order(long.ws, .side))
      try await ctx.waitUntil("no Side section", timeout: 3) { order(long.ws, .side).isEmpty && container.sideTop == nil }
      await ctx.sleep(0.35)
      let toSide = try ctx.unwrap(order(long.ws, .main).dropFirst().first, "a main page")
      // The pages moved back are at Main's end, and its part slid down to the last one: back up to the page.
      let mainClip = container.main.scroll.contentView
      mainClip.scroll(to: NSPoint(x: mainClip.bounds.minX, y: 0))
      container.main.scroll.reflectScrolledClipView(mainClip)
      try await ctx.waitUntil("the main page in view", timeout: 2) { d.e2eSidebarRowFrame(tabID: toSide) != nil }
      g = try await pickUp(toSide) {
        let clip = container.main.scroll.contentView
        let docH = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, docH - container.main.scroll.frame.height)))
        container.main.scroll.reflectScrolledClipView(clip)
        let last = table.numberOfRows - 1
        guard last >= 0, list.row(last, in: table)?.debugID == "empty.side" else { return nil }
        let r = table.rect(ofRow: last)
        return table.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
      }
      ctx.expect(container.sideTop == nil, "empty Side stays in Main's scroll document on a full list (never covers bottom rows)")
      ctx.expectEqual((d as? E2EShellAdapter)?.dragHoveredTarget(), "emptyArea", "its drop area at the bottom of Main is the target")
      ctx.capture(w, "side-long-empty-drag")
      await g.release()
      try await ctx.waitUntil("the page is a side page", timeout: 3) { ctx.tab(d, toSide)?.area == .side }
      try await ctx.waitUntil("the Side section on the bottom edge, as tall as its page", timeout: 3) {
        sideFitsItsPages() && abs(sideHeight() - (TabListDividerView.height(atTop: false) + 2 * RowSize.pitch)) < 0.5
      }
    }

    // ⇧→ then ⇧← (the split screen commands, as the keys run them) puts back what ⇧→ changed: the
    // subpage under its parent between the same subpages, and the split screen closed as it was. The rest of the round
    // trip is in `TabDragRulesTests.testShiftRightThenShiftLeftPutsBackWhatItChanged`.
    s.test("sidebar: ⇧→ then ⇧← puts a subpage back under its parent where it was, and closes the split screen it opened",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let t = try await ctx.workspace(d, "SideTrip", tree: [("p", ["p1", "p2", "p3"]), ("q", [])])
      let p2 = try ctx.unwrap(adapter.tab(t["p2"]), "p2")
      // Named rows, for the captures (unloaded fixture pages all read "127.0.0.1").
      for name in ["p", "p1", "p2", "p3", "q"] { adapter.tab(t[name])?.overriddenTitle = name }
      if app.effects.isSplitScreenOpen { app.effects.setSplitScreen(open: false) }
      app.actions.goToTab(p2)
      try await ctx.waitUntil("Main shows p2", timeout: 3) { app.currentWorkspace?.primaryTab === p2 }
      await ctx.sleep(0.4)
      ctx.capture(w, "side-trip-1-before")
      env.run(.sendToSideView)
      try await ctx.waitUntil("p2 in Side", timeout: 3) { ctx.tab(d, t["p2"])?.area == .side }
      await ctx.sleep(0.4)
      ctx.capture(w, "side-trip-2-in-side")
      env.run(.sendToMainView)
      try await ctx.waitUntil("p2 in Main", timeout: 3) { ctx.tab(d, t["p2"])?.area == .main }
      await ctx.sleep(0.4)
      ctx.capture(w, "side-trip-3-back")
      ctx.expectEqual(ctx.tab(d, t["p2"])?.parentID, t["p"], "a subpage of p again")
      ctx.expectEqual(ctx.children(d, t.ws, of: t["p"]), [t["p1"], t["p2"], t["p3"]], "between p1 and p3")
      ctx.expect(app.currentWorkspace?.primaryTab === p2, "Main shows it")
      ctx.expect(!app.effects.isSplitScreenOpen, "the split screen it opened is closed again")
    }

  }
}
