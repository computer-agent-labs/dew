#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Review 11 (2026-12-07), the drawer's rows after they took the column's indent, dots and ✓: an indented subpage's row
/// is still its whole line (a page let go in a folder's left gutter beside it leaves the folder; its dots light it,
/// open it and pick it up), its mark is the column's at every Text size and only the active row's in the pane that has
/// the keyboard, a pinned row's ✓ stands before its pin, and a folder being renamed shows no ✓.
extension UISuites {
  func addTopStripDrawerLineTests(_ s: E2ESuite, requires req: Set<E2ERequirement>) {
    for placement in [SidebarPlacement.top, .bottom] {
      let edge = placement == .top ? "top" : "bottom"
      s.test("sidebar at the top and bottom, a drawer subpage's whole line at the \(edge): a page let go in the folder's left gutter beside a subpage lands loose right after the folder, with one Undo; the subpage is lit, opened and picked up by its dots",
             timeout: 150, requires: req) { ctx in
        let t = try await self.topStrip(ctx, tree: [("x", []), ("p", ["c", "c2"]), ("m", []), ("k", [])], folder: ["p", "m"], inPlace: true)
        let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
        let (x, p, c, k) = (try t.page("x"), try t.page("p"), try t.page("c"), try t.page("k"))
        let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
        let r = StripMouseReview(t: t, ctx: ctx)
        let content = try ctx.unwrap(w.contentView, "content")
        @MainActor func order() -> [UUID] { SidebarStripItems.items(for: ws).map(\.id) }
        @MainActor func row(_ page: BrowserTab) -> NSRect? { self.drawerLine(page, in: w) }
        @MainActor func done(_ page: BrowserTab) -> NSRect? { E2EViewFrames.visibleFrame("strip.row.done.\(page.id.uuidString)", in: w) }
        @MainActor func inFolder() -> Bool {
          c.parent === p && FolderLayout.folder(of: c) === folder && FolderLayout.folder(of: p) === folder
        }
        let before = order()
        var after = before.filter { $0 != x.id }
        after.insert(x.id, at: (try ctx.unwrap(after.firstIndex(of: folder.id), "the folder's place")) + 1)
        try ctx.require(after != before && inFolder() && FolderLayout.folder(of: x) == nil && x.parent == nil,
                        "x is loose, not right after the folder, which holds p and its subpage c")
        app.sidebarPlacement = placement
        try await self.windowAtRest(ctx, "\(edge): the strip in place", in: w)
        app.sidebar.stripDropDown = folder.id
        try await ctx.waitUntil("the folder's drawer with p and c", timeout: 3) { row(p) != nil && row(c) != nil }
        try await self.windowAtRest(ctx, "\(edge): the drawer open", in: w)
        let space = try ctx.unwrap(drag.space, "the strip's space")
        /// The drawer's list in the window, where it hangs now (it follows its pill along the bar).
        @MainActor func list() throws -> NSRect { try ctx.unwrap(drag.drawerViewport.map { space.convert($0, to: nil) }, "the drawer's list") }
        try ctx.require((try ctx.unwrap(row(c), "c's row")).minX - (try list()).minX > 30, "c's pill starts right of the folder's 30 pt gutter")

        // x lifted from the bar and held at its own place (the pickup's moment kept open: no pill is held over), then
        // let go with one mouse-up 25 pt into the list, in the folder's left gutter before c's pill: beside c's upper
        // rim, on its line, and in the 4 pt between p's row and c's, on no row. No slot was there before the release.
        let clock = drag.clock, pickedUp = CACurrentMediaTime()
        drag.clock = { pickedUp }
        defer { drag.clock = clock }
        @MainActor func letGo(_ place: String, above cTop: CGFloat) async throws {
          app.sidebar.stripDropDown = folder.id
          try await ctx.waitUntil("\(edge), \(place): the folder's drawer", timeout: 3) { row(p) != nil && row(c) != nil && drag.lifted == nil }
          try await self.windowAtRest(ctx, "\(edge), \(place): the drawer open", in: w)
          let g = try await r.lift(x.id)
          try ctx.require(drag.lifted?.entry.id == x.id && !drag.handedOff, "\(edge), \(place): x is lifted from the bar")
          // (The bar's pills close up round x's place, and the drawer goes with its pill: aimed where it hangs now.)
          try await self.windowAtRest(ctx, "\(edge), \(place): the bar closed up round x", in: w)
          let at = NSPoint(x: (try list()).minX + 25, y: (try ctx.unwrap(row(c), "c's row, x lifted")).maxY + cTop)
          let up = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseUp, at: at, in: w, pressure: 0), "mouse-up \(place)")
          let undo = app.undoChangeCount
          E2EInput.dispatch(up, via: .send)
          await g.release(hold: 0)
          try await ctx.waitUntil("\(edge), \(place): the release finishes", timeout: 2) { drag.lifted == nil }
          ctx.expect(FolderLayout.folder(of: x) == nil && x.parent == nil && !x.pinned && !x.displayInSideView,
                     "\(edge): let go in the folder's gutter \(place), x is a loose Main page of its own",
                     "in the folder \(FolderLayout.folder(of: x) === folder), parent \(x.parent.map { $0 === p ? "p" : $0 === c ? "c" : "another" } ?? "none")")
          ctx.expectEqual(order(), after, "\(edge), \(place): x lands right after the folder")
          ctx.expect(inFolder(), "\(edge), \(place): the folder keeps p and its subpage c")
          ctx.expectEqual(app.undoChangeCount, undo + 1, "\(edge), \(place): one Undo for the drop")
          if app.undoChangeCount > undo { app.undo() }
          try await ctx.waitUntil("\(edge), \(place): Undo puts x back where it was", timeout: 3) {
            order() == before && FolderLayout.folder(of: x) == nil && x.parent == nil && inFolder()
          }
        }
        try await letGo("beside c's upper rim", above: -4)
        try await letGo("between p's row and c's", above: 2)

        // The subpage by its dots, as the column's row by its: lit with its ✓ under the pointer there and in the room
        // before them, opened by a click, picked up by a pull.
        app.actions.goToTab(k)
        app.sidebar.stripDropDown = folder.id
        try await ctx.waitUntil("\(edge): the folder's drawer again", timeout: 3) { row(p) != nil && row(c) != nil && drag.lifted == nil }
        try await self.windowAtRest(ctx, "\(edge): the drawer open again", in: w)
        let line = try ctx.unwrap(row(c), "c's row")
        let top = try ctx.unwrap(row(p), "p's row")
        let dots = try ctx.unwrap(UIScenarios.views(of: StripSubpageDots.self, in: content).filter(\.drawnForTesting)
          .map { $0.convert($0.bounds, to: nil) }.first { abs($0.midY - line.midY) < 1 }, "c's dots")
        let onDots = NSPoint(x: dots.midX, y: dots.midY)
        await E2EInput.hover(to: NSPoint(x: top.minX + 80, y: top.midY), in: w)
        await ctx.sleep(0.2)  // the pointer rests off the drawer before it comes onto c's dots
        await E2EInput.hover(to: onDots, in: w)
        _ = await ctx.poll(timeout: 2, interval: 0.05) { done(c) != nil }
        ctx.expect(done(c) != nil, "\(edge): the pointer on c's dots is on c's row: its ✓ shows")
        await E2EInput.hover(to: NSPoint(x: top.minX + 80, y: top.midY), in: w)
        _ = await ctx.poll(timeout: 2, interval: 0.05) { done(c) == nil }
        ctx.expect(done(c) == nil, "\(edge): off c's line its ✓ goes")
        // (The row is 6 pt into the list and its dots' slot starts 5 pt on, since the rows lost their caret's room,
        // 2026-12-08: 8 pt in is before the dots.)
        let before12 = NSPoint(x: (try list()).minX + 8, y: line.midY)
        await E2EInput.hover(to: before12, in: w)
        _ = await ctx.poll(timeout: 2, interval: 0.05) { done(c) != nil }
        ctx.expect(done(c) != nil, "\(edge): in the room before its dots the pointer is on c's row too")
        try await PageRowStills.both(ctx, w, "line-hover-\(edge)", prepare: {
          await E2EInput.hover(to: NSPoint(x: before12.x + 1, y: before12.y), in: w)
        })
        await E2EInput.click(at: onDots, in: w)
        _ = await ctx.poll(timeout: 2, interval: 0.05) { ws.primaryTab === c }
        ctx.expect(ws.primaryTab === c && app.sidebar.stripDropDown == folder.id, "\(edge): a click on c's dots goes to c, the drawer staying")
        await ctx.sleep(0.3)  // a pause after the click, so the pull starts a press of its own
        let pull = await E2EDragGesture.begin(at: onDots, in: w)
        await pull.move(to: NSPoint(x: onDots.x, y: onDots.y - 12), duration: 0.1)
        _ = await ctx.poll(timeout: 2, interval: 0.05) { drag.lifted?.entry.id == c.id }
        ctx.expect(drag.lifted?.entry.id == c.id, "\(edge): c is picked up by its dots")
        // Let go at its own place, well across the row: p's subpage still, nothing to undo.
        let kept = app.undoChangeCount
        await pull.move(to: NSPoint(x: line.minX + line.width * 0.6, y: onDots.y - 12), duration: 0.1)
        await pull.release(hold: 0.02)
        try await ctx.waitUntil("\(edge): the pull's release finishes", timeout: 2) { drag.lifted == nil }
        ctx.expect(inFolder() && order() == before, "\(edge): let go at its own place, c stays p's subpage in the folder")
        ctx.expectEqual(app.undoChangeCount, kept, "\(edge): and nothing is left to undo")
        app.sidebar.stripDropDown = nil
      }

      // Review 12 (2026-12-07), finding 1: a row's depth is measured across its line past the folder's indent, as the
      // column measures its row (`DragController.trackTabDrag`). In a 300 pt folder drawer that puts the 45 % mark 152 pt
      // in; measured across the whole line it stood 136 pt in, and a pointer between the two kept a subpage under its
      // parent where the column makes it a page of its own.
      s.test("sidebar at the top and bottom, a drawer row's depth across its line at the \(edge): a subpage pulled level on its own row becomes a page of the folder, a page carried level across its slot under a row lands level, each with one Undo; the slot is drawn at the depth the release gives",
             timeout: 200, requires: req) { ctx in
        let t = try await self.topStrip(ctx, tree: [("x", []), ("p", ["c"]), ("q", []), ("k", [])], folder: ["p", "q"], inPlace: true)
        let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
        let (x, p, c, q) = (try t.page("x"), try t.page("p"), try t.page("c"), try t.page("q"))
        let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
        let r = StripMouseReview(t: t, ctx: ctx)
        @MainActor func order() -> [UUID] { SidebarStripItems.items(for: ws).map(\.id) }
        @MainActor func pages() -> [UUID] { FolderLayout.pages(in: folder).map(\.id) }
        @MainActor func row(_ page: BrowserTab) -> NSRect? { self.drawerLine(page, in: w) }
        @MainActor func slot() -> NSRect? { E2EViewFrames.visibleFrame("strip.drawerSlot", in: w) }
        let indent = FolderMetrics.indent
        /// q's row, a page of the folder's own: its pill is its whole line.
        @MainActor func line() throws -> NSRect { try ctx.unwrap(row(q), "q's row, a whole line") }
        /// The window x `fraction` across a row's line as the column measures it: past the folder's indent.
        @MainActor func across(_ fraction: CGFloat) throws -> CGFloat {
          let line = try line()
          return line.minX + indent + (line.width - indent) * fraction
        }
        /// The slot is drawn a subpage's indent in from the line's start; nil with no slot.
        @MainActor func slotIndented() -> Bool? {
          guard let slot = slot(), let line = row(q) else { return nil }
          return slot.minX - line.minX > indent / 2
        }
        @MainActor func slotSettles(_ what: String) async throws -> Bool {
          try await ctx.waitUntil("\(edge), \(what): the slot shows", timeout: 3) { slot() != nil }
          var last: NSRect?
          _ = await ctx.poll(timeout: 1.5, interval: 0.05) {
            let now = slot()
            defer { last = now }
            return now != nil && now == last
          }
          return try ctx.unwrap(slotIndented(), "\(edge), \(what): the slot")
        }
        @MainActor func open() async throws {
          app.sidebar.stripDropDown = folder.id
          try await ctx.waitUntil("\(edge): the folder's drawer with p, c and q", timeout: 3) {
            row(p) != nil && row(c) != nil && row(q) != nil && drag.lifted == nil
          }
          try await self.windowAtRest(ctx, "\(edge): the drawer open", in: w)
        }
        let before = order()
        try ctx.require(c.parent === p && pages() == [p.id, c.id, q.id] && FolderLayout.folder(of: x) == nil && x.parent == nil,
                        "the folder holds p, its subpage c, and q; x is loose")
        app.sidebarPlacement = placement
        try await self.windowAtRest(ctx, "\(edge): the strip in place", in: w)
        try await open()
        let whole = try line()
        let level = (try across(0.42) - whole.minX) / whole.width
        try ctx.require(level > 0.455 && level < 0.545, "42 % across the line past the folder's indent is 45 to 55 % across the whole line",
                        "\(level) of a \(whole.width) pt line")

        // c pulled 12 pt straight left on its own row and let go within the pickup's hold, the pointer ending 42 %
        // across (level, under the 45 % mark), then 47 % across (between the marks: the depth it had).
        let clock = drag.clock
        defer { drag.clock = clock }
        @MainActor func pull(_ what: String, to fraction: CGFloat) async throws -> (drawn: Bool, undos: Int) {
          try await open()
          let own = try ctx.unwrap(row(c), "c's row")
          let end = NSPoint(x: try across(fraction), y: own.midY)
          let pickedUp = CACurrentMediaTime()
          drag.clock = { pickedUp }
          let g = await E2EDragGesture.begin(at: NSPoint(x: end.x + 12, y: end.y), in: w)
          await g.move(to: end, duration: 0.1)
          try await ctx.waitUntil("\(edge), \(what): c is picked up", timeout: 2) { drag.lifted?.entry.id == c.id }
          let drawn = try await slotSettles(what)
          let undos = app.undoChangeCount
          await g.release(hold: 0)
          try await ctx.waitUntil("\(edge), \(what): the release finishes", timeout: 2) { drag.lifted == nil }
          drag.clock = clock
          return (drawn, undos)
        }
        let pulled = try await pull("c pulled level", to: 0.42)
        ctx.expect(c.parent == nil && FolderLayout.folder(of: c) === folder,
                   "\(edge): pulled level on its own row, c is a page of the folder's own",
                   "parent \(c.parent.map { $0 === p ? "p" : "another" } ?? "none"), in the folder \(FolderLayout.folder(of: c) === folder)")
        ctx.expectEqual(pages(), [p.id, c.id, q.id], "\(edge): c stays between p and q")
        ctx.expectEqual(order(), before, "\(edge): the bar's order is as it was")
        ctx.expect(pulled.drawn == (c.parent != nil), "\(edge): the pickup's slot was drawn at the depth the release gave c",
                   "drawn \(pulled.drawn ? "a subpage's" : "level"), let go \(c.parent != nil ? "a subpage" : "level")")
        ctx.expectEqual(app.undoChangeCount, pulled.undos + 1, "\(edge): one Undo for c's new depth")
        if app.undoChangeCount > pulled.undos { app.undo() }
        try await ctx.waitUntil("\(edge): Undo makes c p's subpage again", timeout: 3) { c.parent === p && pages() == [p.id, c.id, q.id] }

        let kept = try await pull("c pulled between the marks", to: 0.47)
        ctx.expect(c.parent === p && pages() == [p.id, c.id, q.id], "\(edge): let go between the marks, c stays p's subpage")
        ctx.expect(kept.drawn, "\(edge): the depth not chosen yet, the pickup's slot is drawn as the subpage the release keeps")
        ctx.expectEqual(app.undoChangeCount, kept.undos, "\(edge): and nothing is left to undo")

        // x carried from the bar onto q's row, low and far across: its slot comes under q, a subpage's. Then down onto
        // that slot, and straight across it to 42 %: level. Let go there, it's a page of the folder's own after q.
        @MainActor func carry(_ what: String) async throws -> E2EDragGesture {
          try await open()
          let g = try await r.lift(x.id)
          try ctx.require(drag.lifted?.entry.id == x.id && !drag.handedOff, "\(edge), \(what): x is lifted from the bar")
          try await self.windowAtRest(ctx, "\(edge), \(what): the bar closed up round x", in: w)
          // At the bottom, into the drawer by its title row first, steeply off the bar: q's row is the one nearest the
          // bar there, and a flat path to it runs along the bar and moves its pills (and the drawer with them).
          if placement == .bottom {
            let frame = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.drawer", in: w), "the drawer")
            let rows = try ctx.unwrap(drag.drawerViewport.flatMap { viewport in drag.space.map { $0.convert(viewport, to: nil) } }, "the drawer's list")
            await g.move(to: NSPoint(x: frame.midX, y: (rows.maxY + frame.maxY) / 2), duration: 0.2)
            await ctx.sleep(0.4)  // held on the title row before going on down
          }
          @MainActor func underQ() -> Bool {
            drag.carriedSession?.draggedPosition.map { $0.tab === q && !$0.above } == true && slot() != nil
          }
          // (The bar's pills close up round x's place and the drawer goes with its pill: aimed again once it's still,
          // unless the slot is under q already. Under q it has moved q a row, and the pointer is on the slot.)
          for _ in 0..<2 where !underQ() {
            let under = try ctx.unwrap(row(q), "q's row, x carried")
            await g.move(to: NSPoint(x: try across(0.8), y: under.minY + under.height * 0.15), duration: 0.25)
            _ = await ctx.poll(timeout: 0.5, interval: 0.05) { underQ() }
          }
          _ = await ctx.poll(timeout: 3, interval: 0.05) { underQ() }
          let found = drag.carriedSession?.draggedPosition
          try ctx.require(underQ(), "\(edge), \(what): the slot under q",
                          "target \(StripPillDragProbe.target), slot row \(drag.slotRow.map { "\($0)" } ?? "none"), place \(found.map { "\($0.above ? "above" : "under") \($0.tab === q ? "q" : $0.tab === p ? "p" : $0.tab === c ? "c" : "another")" } ?? "none"), slot \(slot().map { "\($0)" } ?? "none"), q's row \(row(q).map { "\($0)" } ?? "none"), pointer \(g.position), drawer \(app.sidebar.stripDropDown == folder.id ? "open" : "closed"), last targets \(StripPillDragProbe.trace.suffix(8).map { String($0.prefix(40)) })")
          let under = try await slotSettles(what)
          try ctx.require(under, "\(edge), \(what): far across q's row the slot under it is a subpage's")
          let place = try ctx.unwrap(slot(), "the slot under q")
          await g.move(to: NSPoint(x: try across(0.8), y: place.midY), duration: 0.15)
          await ctx.sleep(0.3)  // held on the slot before it's read
          let onSlot = try await slotSettles(what)
          try ctx.require(onSlot && drag.carriedSession?.draggedPosition?.tab === q,
                          "\(edge), \(what): on its slot, still a subpage's under q")
          await g.move(to: NSPoint(x: try across(0.42), y: (try ctx.unwrap(slot(), "the slot under q")).midY), duration: 0.2)
          await ctx.sleep(0.3)  // held there before the caller lets go or looks
          return g
        }
        @MainActor func letGo(_ g: E2EDragGesture, _ what: String) async throws {
          await g.release(hold: 0.02)
          try await ctx.waitUntil("\(edge), \(what): the release finishes", timeout: 2) { drag.lifted == nil }
        }
        @MainActor func back(_ what: String) async throws {
          try await ctx.waitUntil("\(edge), \(what): Undo puts x back on the bar", timeout: 3) {
            order() == before && FolderLayout.folder(of: x) == nil && x.parent == nil && pages() == [p.id, c.id, q.id]
          }
        }
        let g = try await carry("x carried level")
        let drawn = try await slotSettles("x carried level")
        let undos = app.undoChangeCount
        try await letGo(g, "x carried level")
        ctx.expect(x.parent == nil && FolderLayout.folder(of: x) === folder && !x.pinned && !x.displayInSideView,
                   "\(edge): carried level across its slot under q, x is a page of the folder's own",
                   "parent \(x.parent.map { $0 === q ? "q" : "another" } ?? "none"), in the folder \(FolderLayout.folder(of: x) === folder)")
        ctx.expectEqual(pages(), [p.id, c.id, q.id, x.id], "\(edge): x lands right after q")
        ctx.expectEqual(order(), before.filter { $0 != x.id }, "\(edge): the bar keeps its other pills' order")
        ctx.expect(drawn == (x.parent != nil), "\(edge): the slot was drawn at the depth the release gave x",
                   "drawn \(drawn ? "a subpage's" : "level"), let go \(x.parent != nil ? "a subpage" : "level")")
        ctx.expectEqual(app.undoChangeCount, undos + 1, "\(edge): one Undo for the drop")
        if app.undoChangeCount > undos { app.undo() }
        try await back("x carried level")

        // The slot there, in both appearances (the top only: the same drawing at the bottom).
        if placement == .top {
          let scheme = app.preferences.colorScheme
          ctx.onCleanup { app.colorScheme = scheme }
          for look in [ColorSchemeSetting.light, .dark] {
            app.colorScheme = look
            try await self.waitAppearance(ctx, in: w, dark: look == .dark)
            let held = try await carry("the slot's still, \(look.rawValue)")
            let shot = "slot-level-\(look.rawValue)"
            if let image = E2ECapture.screenImage(in: w.frame), let png = E2ECapture.pngData(image) {
              _ = ctx.attach(png, name: "\(shot).png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
            } else {
              ctx.log("\(shot): window capture (\(E2ECapture.screenCaptureSkipReason ?? "background run"))")
              E2EWindowHelpers.captureWithPopovers(ctx, w, shot)
            }
            let taken = app.undoChangeCount
            try await letGo(held, "the slot's still, \(look.rawValue)")
            if app.undoChangeCount > taken { app.undo() }
            try await back("the slot's still, \(look.rawValue)")
          }
          app.colorScheme = scheme
        }
        app.sidebar.stripDropDown = nil
      }
    }

    // A folder's pill showed its count and no chevron, so nothing said it opens (2026-12-07). Its title is its name and
    // the page shown in it, which hardly ever fits whole, and the chevron gave way to that whole title. It gives way to
    // the folder's own name only, as a page pill's does to the page's.
    for placement in [SidebarPlacement.top, .bottom] {
      let edge = placement == .top ? "top" : "bottom"
      s.test("sidebar at the top and bottom, a folder pill's chevron at the \(edge): beside its count as a page pill's with subpages, down while its drawer is closed and up while it's open, and gone only when the folder's own name has no room beside it",
             timeout: 150, requires: req) { ctx in
        let t = try await self.topStrip(ctx, tree: [("a", ["a1"]), ("p", []), ("q", []), ("k", [])], folder: ["p", "q"], inPlace: true)
        let (app, w, folder) = (t.app, t.w, t.folder)
        let (a, p) = (try t.page("a"), try t.page("p"))
        let content = try ctx.unwrap(w.contentView, "content")
        let (folderName, pageName) = (folder.name, a.overriddenTitle)
        ctx.onCleanup {
          app.actions.renameFolder(folder, as: folderName)
          a.overriddenTitle = pageName
        }
        app.actions.renameTab(p, as: "A page with quite a long title")
        app.actions.goToTab(p)
        app.sidebarPlacement = placement
        try await self.windowAtRest(ctx, "\(edge): the strip in place", in: w)
        @MainActor func pill(_ id: UUID) -> StripPill? {
          UIScenarios.views(of: StripPill.self, in: content).first { $0.entry?.id == id && $0.kind == .strip && !$0.isHiddenOrHasHiddenAncestor }
        }
        let (folderPill, pagePill) = (try ctx.unwrap(pill(folder.id), "the folder's pill"), try ctx.unwrap(pill(a.id), "a's pill"))
        /// A pill's title is cut short (its whole text needs more than its label has).
        @MainActor func cut(_ pill: StripPill, _ text: String) -> Bool? {
          UIScenarios.views(of: NSTextField.self, in: pill).first { $0.stringValue == text && !$0.isHiddenOrHasHiddenAncestor }
            .map { $0.intrinsicContentSize.width > $0.frame.width + 0.5 }
        }
        let title = "\(folder.displayName) · \(p.titleForTabRow)"
        try ctx.require(cut(folderPill, title) == true && cut(pagePill, a.titleForTabRow) == false,
                        "\(edge): the folder's pill has no room for its whole title (its name and the page shown in it); a's title fits",
                        "folder \(cut(folderPill, title).map { "\($0)" } ?? "no title"), a \(cut(pagePill, a.titleForTabRow).map { "\($0)" } ?? "no title")")
        try ctx.require(app.sidebar.stripDropDown == nil, "\(edge): no drawer is open")

        // At rest: the same chevron as a's, in the same place beside the count.
        let pages = try ctx.unwrap(pagePill.chevronForTesting, "\(edge): a's chevron, a page with a subpage")
        let (pageCount, folderCount) = (try ctx.unwrap(pagePill.countFrameForTesting, "a's count"),
                                        try ctx.unwrap(folderPill.countFrameForTesting, "\(edge): the folder's count"))
        ctx.expect(folderPill.chevronForTesting != nil, "\(edge): the folder's pill shows a chevron beside its count")
        if let mark = folderPill.chevronForTesting {
          ctx.expectEqual(mark.symbol, "chevron.down", "\(edge): down while the folder's drawer is closed")
          ctx.expectEqual(pages.symbol, "chevron.down", "\(edge): as a's while its drawer is closed")
          ctx.expect(abs(mark.frame.width - pages.frame.width) < 0.5 && abs(mark.frame.height - pages.frame.height) < 0.5,
                     "\(edge): the folder's chevron is the size of a's", "\(mark.frame.size) against \(pages.frame.size)")
          ctx.expect(abs((mark.frame.minX - folderCount.minX) - (pages.frame.minX - pageCount.minX)) < 0.5
                       && abs((mark.frame.midY - folderCount.midY) - (pages.frame.midY - pageCount.midY)) < 0.5,
                     "\(edge): and stands where a's does in the count's capsule",
                     "\(mark.frame.minX - folderCount.minX) pt in against \(pages.frame.minX - pageCount.minX)")
        }
        try await PageRowStills.both(ctx, w, "folder-chevron-\(edge)")

        // A click on the count opens the drawer, another closes it: the chevron turns with it, as a's.
        @MainActor func turns(_ pill: StripPill, _ id: UUID, _ what: String) async throws {
          for (open, symbol) in [(true, "chevron.up"), (false, "chevron.down")] {
            let count = try ctx.unwrap(pill.countFrameForTesting, "\(edge): \(what) count")
            await E2EInput.click(at: NSPoint(x: count.midX, y: count.midY), in: w)
            _ = await ctx.poll(timeout: 2, interval: 0.05) { (app.sidebar.stripDropDown == id) == open }
            ctx.expect((app.sidebar.stripDropDown == id) == open, "\(edge): a click on \(what) count \(open ? "opens" : "closes") its drawer")
            _ = await ctx.poll(timeout: 2, interval: 0.05) { pill.chevronForTesting?.symbol == symbol }
            ctx.expectEqual(pill.chevronForTesting?.symbol, symbol, "\(edge): \(what) chevron is \(open ? "up while its drawer is open" : "down again once it's closed")")
            if open, id == folder.id {
              try await self.windowAtRest(ctx, "\(edge): the folder's drawer open", in: w)
              try await PageRowStills.both(ctx, w, "folder-chevron-open-\(edge)")
            }
          }
        }
        try await turns(folderPill, folder.id, "the folder's")
        try await turns(pagePill, a.id, "a's")

        // Short of room for its own name, the count alone, by the page pill's rule.
        app.actions.renameFolder(folder, as: "A folder with a name far too long for its pill")
        app.actions.renameTab(a, as: "A page with a title far too long for its pill")
        _ = await ctx.poll(timeout: 2, interval: 0.05) { folderPill.chevronForTesting == nil && pagePill.chevronForTesting == nil }
        ctx.expect(folderPill.chevronForTesting == nil && folderPill.countFrameForTesting != nil,
                   "\(edge): a folder whose own name has no room shows its count alone")
        ctx.expect(pagePill.chevronForTesting == nil && pagePill.countFrameForTesting != nil,
                   "\(edge): as a page whose title has no room does")
        app.actions.renameFolder(folder, as: folderName)
        _ = await ctx.poll(timeout: 2, interval: 0.05) { folderPill.chevronForTesting != nil }
        ctx.expect(folderPill.chevronForTesting != nil, "\(edge): its name short again, the folder's chevron is back")
      }
    }

    // A drawer row's chevron the column's way (2026-12-08): a page with subpages shows its favicon at rest and the
    // column's caret in its place only while its row is hovered (`TabRow`'s icon slot), a click on it folding its
    // subpages and another showing them again. It stood beside the favicon at all times, in a column of its own before
    // every row's icon: the icon now starts at the pill's padding, and a subpage's row at the column's indent.
    for placement in [SidebarPlacement.top, .bottom] {
      let edge = placement == .top ? "top" : "bottom"
      s.test("sidebar at the top and bottom, a drawer row's chevron at the \(edge): a page with subpages shows its favicon at rest, at the pill's padding, and the column's chevron in its place only while its row is hovered; a click on it folds its subpages and another shows them again",
             timeout: 150, requires: req) { ctx in
        let t = try await self.topStrip(ctx, tree: [("x", []), ("p", ["c"]), ("q", []), ("k", [])], folder: ["p", "q"], inPlace: true)
        let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
        let (p, c, q, k) = (try t.page("p"), try t.page("c"), try t.page("q"), try t.page("k"))
        let content = try ctx.unwrap(w.contentView, "content")
        let folded = p.collapseChildren
        ctx.onCleanup { p.collapseChildren = folded }
        @MainActor func row(_ page: BrowserTab) -> NSRect? { self.drawerLine(page, in: w) }
        @MainActor func view(_ page: BrowserTab) -> StripDrawerRow? {
          UIScenarios.views(of: StripDrawerRow.self, in: content).first { $0.tab === page && !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0 }
        }
        /// On `page`'s row, over its title.
        @MainActor func onTitle(_ page: BrowserTab, _ nudge: CGFloat = 0) throws -> NSPoint {
          let at = try ctx.unwrap(row(page), "the row to point at")
          return NSPoint(x: at.minX + 90 + nudge, y: at.midY)
        }
        try ctx.require(c.parent === p && !p.collapseChildren && FolderLayout.pages(in: folder).map(\.id) == [p.id, c.id, q.id],
                        "the folder holds p, its subpage c shown under it, and q")
        app.actions.goToTab(k)
        app.sidebarPlacement = placement
        try await self.windowAtRest(ctx, "\(edge): the strip in place", in: w)

        // A row's first hover (its caret is made on it): the favicon turns away and the caret turns in after it, both
        // about the slot's middle, as on every later hover and as the column's slot (made with no face
        // before it, the caret stood in the favicon's place at once on that hover). The drawer's rows are made as it
        // opens, so each look gets its own first hover. The app's moves ten times longer, so the turn is on screen for
        // the samples (each face as it's drawn, frame by frame) and for a still of it a third of a second in.
        if AnimationPolicy.app.enabled {
          let (scheme, factor) = (app.preferences.colorScheme, Motion.developerFactor)
          ctx.onCleanup {
            app.colorScheme = scheme
            Motion.developerFactor = factor
          }
          for look in [ColorSchemeSetting.light, .dark] {
            let what = "\(edge), \(look.rawValue)"
            app.colorScheme = look
            app.sidebar.stripDropDown = folder.id
            try await ctx.waitUntil("\(what): the folder's drawer with p and q", timeout: 3) { row(p) != nil && row(q) != nil }
            try await self.waitAppearance(ctx, in: w, dark: look == .dark)
            await E2EInput.hover(to: try onTitle(q), in: w)
            try await self.windowAtRest(ctx, "\(what): the pointer on q", in: w)
            let fresh = try ctx.unwrap(view(p), "\(what): p's row's view")
            try ctx.require(!fresh.caretMadeForTesting, "\(what): p's caret isn't made before its row's first hover")
            let atRest = try ctx.unwrap(fresh.faviconFrameForTesting, "\(what): p's favicon at rest")
            typealias Faces = (favicon: NSRect?, caret: NSRect?)
            /// The pointer onto p's row: each frame's faces until the turn is over. `still`: the window's picture a third
            /// of a second in.
            @MainActor func hoverTurn(still name: String?) async throws -> [Faces] {
              Motion.developerFactor = DeveloperSpeed.tenTimesSlower.lengthFactor
              defer { Motion.developerFactor = factor }
              await E2EInput.hover(to: try onTitle(p), in: w)
              let began = E2EInput.now
              var samples: [Faces] = []
              var still = false
              for _ in 0..<200 {
                let now = fresh.slotFacesForTesting
                samples.append(now)
                // Over: the favicon gone, the caret whole in its box.
                if still, now.favicon == nil, let caret = now.caret, caret.width > RowSize.iconSlot - 0.6 { break }
                if !still, E2EInput.now - began >= 0.33 {
                  still = true
                  // The window as it's drawn now (as `PageRowStills` takes it where the screen isn't captured).
                  if let name { E2EWindowHelpers.captureWithPopovers(ctx, w, name) }
                }
                await ctx.sleep(0.02)  // a sample each frame
              }
              return samples
            }
            /// A face mid-turn: drawn clearly narrower than at rest, and not yet edge-on.
            func turning(_ face: NSRect?, of whole: CGFloat) -> Bool { face.map { $0.width > 1 && $0.width < whole - 2 } == true }
            func text(_ face: NSRect?) -> String { face.map { String(format: "%.1f@%+.1f", $0.width, $0.midX - atRest.midX) } ?? "-" }
            func frames(_ samples: [Faces]) -> String { samples.map { "\(text($0.favicon))|\(text($0.caret))" }.joined(separator: " ") }
            /// How far off the slot's middle a turning face is drawn at most (a turn in perspective leans a little).
            func lean(_ faces: [NSRect?], of whole: CGFloat) -> CGFloat {
              faces.filter { turning($0, of: whole) }.compactMap { $0 }.map { abs($0.midX - atRest.midX) }.max() ?? 0
            }

            let samples = try await hoverTurn(still: "row-chevron-first-hover-\(edge)-\(look.rawValue)")
            let away = samples.indices.filter { turning(samples[$0].favicon, of: atRest.width) }
            let into = samples.indices.filter { turning(samples[$0].caret, of: RowSize.iconSlot) }
            let seen = frames(samples)
            ctx.log("\(what): p's first hover, each frame's favicon|caret as width@middle off the slot's: \(seen)")
            ctx.expect(!away.isEmpty, "\(what): on its row's first hover p's favicon turns away, still drawn while it does",
                       "favicon|caret per frame: \(seen)")
            ctx.expect(!into.isEmpty, "\(what): and its caret turns in, not whole at once", "favicon|caret per frame: \(seen)")
            if let lastAway = away.last, let firstInto = into.first {
              ctx.expect(firstInto > lastAway, "\(what): the caret turns in once the favicon has turned away",
                         "the favicon last mid-turn in frame \(lastAway), the caret first in frame \(firstInto)")
              let edgeOn = samples[...lastAway].allSatisfy { ($0.caret?.width ?? 0) < 2 }
              ctx.expect(edgeOn, "\(what): the caret stays edge-on until then",
                         "favicon|caret per frame: \(seen)")
            }
            let last = samples.last
            ctx.expect(last?.favicon == nil && (last?.caret?.width ?? 0) > RowSize.iconSlot - 0.6,
                       "\(what): the turn over, the caret stands whole in the favicon's place", "favicon|caret per frame: \(seen)")

            // The pointer off and on again: the first turn was this later one's, each face leaning as far off the slot's
            // middle on its way.
            await E2EInput.hover(to: try onTitle(q), in: w)
            _ = await ctx.poll(timeout: 3, interval: 0.05) {
              let now = fresh.slotFacesForTesting
              return now.caret == nil && now.favicon.map { $0.width > atRest.width - 0.6 } == true
            }
            try await self.windowAtRest(ctx, "\(what): p's favicon back", in: w)
            let later = try await hoverTurn(still: nil)
            ctx.log("\(what): p's next hover, the same: \(frames(later))")
            let leans = (favicon: lean(samples.map { $0.favicon }, of: atRest.width), caret: lean(samples.map { $0.caret }, of: RowSize.iconSlot))
            let laterLeans = (favicon: lean(later.map { $0.favicon }, of: atRest.width), caret: lean(later.map { $0.caret }, of: RowSize.iconSlot))
            let laterAway = later.contains { turning($0.favicon, of: atRest.width) }
            let laterInto = later.contains { turning($0.caret, of: RowSize.iconSlot) }
            ctx.expect(laterAway && laterInto, "\(what): the next hover turns both faces too", "favicon|caret per frame: \(frames(later))")
            ctx.expect(abs(leans.favicon - laterLeans.favicon) < 0.75 && abs(leans.caret - laterLeans.caret) < 0.75,
                       "\(what): the first hover's faces turn as the next hover's, about the same middle",
                       "off the slot's middle at most: favicon \(leans.favicon) pt then \(laterLeans.favicon), caret \(leans.caret) then \(laterLeans.caret)")
            await E2EInput.hover(to: try onTitle(q), in: w)
            app.sidebar.stripDropDown = nil
            try await ctx.waitUntil("\(what): the drawer closed, its rows gone", timeout: 3) { view(p) == nil && row(p) == nil }
            try await self.windowAtRest(ctx, "\(what): the drawer closed", in: w)
          }
          app.colorScheme = scheme
          try await self.windowAtRest(ctx, "\(edge): the look back", in: w)
        } else {
          ctx.log("\(edge): animations are off here: the first hover's turn isn't checked (nothing turns)")
        }

        app.sidebar.stripDropDown = folder.id
        try await ctx.waitUntil("\(edge): the folder's drawer with p, c and q", timeout: 3) { row(p) != nil && row(c) != nil && row(q) != nil }
        try await self.windowAtRest(ctx, "\(edge): the drawer open", in: w)
        let (pView, cView, qView) = (try ctx.unwrap(view(p), "p's row's view"), try ctx.unwrap(view(c), "c's row's view"),
                                     try ctx.unwrap(view(q), "q's row's view"))

        // At rest (the pointer on q, a page without subpages): no chevron on any row; the favicons in one column at the
        // pill's padding, a subpage's row and favicon one column indent in, its dots under its parent's favicon.
        await E2EInput.hover(to: try onTitle(q), in: w)
        try await self.windowAtRest(ctx, "\(edge): the pointer on q", in: w)
        let (pRow, cRow, qRow) = (try ctx.unwrap(row(p), "p's row"), try ctx.unwrap(row(c), "c's row"), try ctx.unwrap(row(q), "q's row"))
        ctx.expect(pView.chevronForTesting == nil, "\(edge): at rest p's row shows no chevron",
                   "drawn at \(pView.chevronForTesting.map { "\($0.frame)" } ?? "nowhere")")
        ctx.expect(qView.chevronForTesting == nil, "\(edge): q, a page without subpages, shows none under the pointer either")
        let rest = try ctx.unwrap(pView.faviconFrameForTesting, "\(edge): p's favicon at rest")
        let slotMid = pRow.minX + Metrics.tabPadding + RowSize.iconSlot / 2
        ctx.expect(abs(rest.midX - slotMid) < 0.6, "\(edge): p's favicon stands in the icon slot at the pill's padding, as the column's row's",
                   "its middle \(rest.midX - pRow.minX) pt into the pill, the slot's \(slotMid - pRow.minX)")
        if let other = qView.faviconFrameForTesting {
          ctx.expect(abs(other.midX - rest.midX) < 0.6, "\(edge): q's favicon stands in the same column", "\(other.midX) against \(rest.midX)")
        } else {
          ctx.expect(false, "\(edge): q's favicon shows")
        }
        ctx.expect(abs(cRow.minX - pRow.minX - RowSize.subIndent) < 0.6, "\(edge): c's row sits at the column's indent",
                   "\(cRow.minX - pRow.minX) pt in, the column's \(RowSize.subIndent)")
        if let sub = cView.faviconFrameForTesting {
          ctx.expect(abs(sub.midX - rest.midX - RowSize.subIndent) < 0.6, "\(edge): c's favicon is one column indent in from p's",
                     "\(sub.midX - rest.midX) pt")
        } else {
          ctx.expect(false, "\(edge): c's favicon shows")
        }
        let dots = UIScenarios.views(of: StripSubpageDots.self, in: content).filter(\.drawnForTesting).map { $0.convert($0.bounds, to: nil) }
          .first { abs($0.midY - cRow.midY) < 1 }
        ctx.expect(dots.map { abs($0.midX - rest.midX) < 0.6 && abs($0.maxX - cRow.minX) < 0.6 } == true,
                   "\(edge): c's dots stand under p's favicon, before c's row", "dots \(dots.map { "\($0)" } ?? "none"), p's favicon \(rest)")
        ctx.expect(abs(qRow.minX - pRow.minX) < 0.6, "\(edge): q's row starts where p's does")
        try await PageRowStills.both(ctx, w, "row-chevron-rest-\(edge)", prepare: {
          await E2EInput.hover(to: try onTitle(q, 1), in: w)
        })

        // The pointer on p's row (on its title, not its icon): the chevron in the favicon's place, the column's caret
        // in the column's icon slot box, turned down while c shows.
        @MainActor func hoverP(_ nudge: CGFloat = 0) async throws {
          await E2EInput.hover(to: try onTitle(p, nudge), in: w)
          _ = await ctx.poll(timeout: 2, interval: 0.05) { pView.chevronForTesting != nil && pView.faviconFrameForTesting == nil }
        }
        try await hoverP()
        try await self.windowAtRest(ctx, "\(edge): p hovered", in: w)
        ctx.expect(pView.faviconFrameForTesting == nil, "\(edge): hovered, p's favicon gives its place to the chevron",
                   "the favicon still drawn at \(pView.faviconFrameForTesting.map { "\($0)" } ?? "nowhere")")
        let hovered = try ctx.unwrap(pView.chevronForTesting, "\(edge): p's chevron under the pointer")
        ctx.expectEqual(hovered.symbol, "arrowtriangle.right.fill", "\(edge): the chevron is the column's caret glyph")
        ctx.expect(abs(hovered.frame.midX - rest.midX) < 0.6 && abs(hovered.frame.midY - pRow.midY) < 0.6,
                   "\(edge): it stands where the favicon stood", "chevron \(hovered.frame), the favicon was at \(rest)")
        ctx.expect(abs(hovered.frame.width - RowSize.iconSlot) < 0.6 && abs(hovered.frame.height - (RowSize.pill - 2 * RowSize.pillPadding)) < 0.6,
                   "\(edge): in the column's icon slot box", "\(hovered.frame.size)")
        ctx.expect(hovered.open, "\(edge): turned down while p's subpage shows")
        ctx.expect(qView.chevronForTesting == nil && qView.faviconFrameForTesting != nil, "\(edge): q keeps its favicon")
        try await PageRowStills.both(ctx, w, "row-chevron-hover-\(edge)", prepare: { try await hoverP(1) })

        // A click on it folds c into p (the page shown stays k's: the click isn't the row's), another shows c again.
        // (Aimed again each time: at the bottom the drawer hangs over its pill, so its rows move as one goes.)
        @MainActor func clickChevron(_ what: String) async throws {
          try await hoverP()
          let mark = try ctx.unwrap(pView.chevronForTesting, "\(edge): p's chevron \(what)")
          let slot = NSPoint(x: mark.frame.midX, y: mark.frame.midY)
          await E2EInput.hover(to: slot, in: w)
          _ = await ctx.poll(timeout: 0.3) { pView.chevronForTesting == nil }
          ctx.expect(pView.chevronForTesting != nil, "\(edge): the chevron stays with the pointer on it, \(what)")
          await E2EInput.click(at: slot, in: w)
        }
        try await clickChevron("to fold")
        _ = await ctx.poll(timeout: 2, interval: 0.05) { p.collapseChildren && row(c) == nil }
        ctx.expect(p.collapseChildren && row(c) == nil, "\(edge): a click on the chevron folds c into p",
                   "folded \(p.collapseChildren), c's row \(row(c).map { "\($0)" } ?? "gone")")
        ctx.expect(ws.primaryTab === k && app.sidebar.stripDropDown == folder.id, "\(edge): the page shown stays k, the drawer open")
        try await self.windowAtRest(ctx, "\(edge): c folded into p", in: w)
        try await hoverP()
        _ = await ctx.poll(timeout: 2, interval: 0.05) { pView.chevronForTesting?.open == false }
        ctx.expect(pView.chevronForTesting?.open == false, "\(edge): folded, the chevron under the pointer is turned back")
        ctx.expect(pView.faviconFrameForTesting == nil, "\(edge): folded and hovered, still in the favicon's place")
        try await PageRowStills.both(ctx, w, "row-chevron-folded-\(edge)", prepare: { try await hoverP(1) })
        try await clickChevron("to unfold")
        _ = await ctx.poll(timeout: 2, interval: 0.05) { !p.collapseChildren && row(c) != nil }
        ctx.expect(!p.collapseChildren && row(c) != nil, "\(edge): another click shows c again")
        ctx.expect(c.parent === p && ws.primaryTab === k, "\(edge): c is still p's subpage, k the page shown")
        try await self.windowAtRest(ctx, "\(edge): c shown again", in: w)
        try await hoverP()
        _ = await ctx.poll(timeout: 2, interval: 0.05) { pView.chevronForTesting?.open == true }
        ctx.expect(pView.chevronForTesting?.open == true, "\(edge): and the chevron is turned down again")

        // The pointer off p's row: its favicon again, where it stood.
        await E2EInput.hover(to: try onTitle(q), in: w)
        _ = await ctx.poll(timeout: 2, interval: 0.05) { pView.chevronForTesting == nil && pView.faviconFrameForTesting != nil }
        ctx.expect(pView.chevronForTesting == nil, "\(edge): the pointer off p's row, its chevron goes")
        ctx.expect(pView.faviconFrameForTesting.map { abs($0.midX - rest.midX) < 0.6 } == true, "\(edge): and its favicon is back where it stood")
        app.sidebar.stripDropDown = nil
      }
    }

    s.test("sidebar at the top, a subpage's mark at every Text size and with the keyboard in the other pane: in the drawer and in All Pages the favicons are the column's size, a subpage's one column indent in from its parent's with its dots under the parent's favicon, and the dots are the active row's only while its pane has the keyboard",
           timeout: 300, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", ["a1", "a2"]), ("b", []), ("s", [])], folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (a, a1, side) = (try t.page("a"), try t.page("a1"), try t.page("s"))
      let content = try ctx.unwrap(w.contentView, "content")
      app.actions.toggleTabInSideView(side)
      app.actions.goToTab(side)
      app.actions.goToTab(a1)
      try await ctx.waitUntil("a1 in Main beside the Side page", timeout: 5) { ws.primaryTab === a1 && ws.secondaryTab === side }
      let size = app.textSize
      ctx.onCleanup {
        app.textSize = size
        ws.liveState.focusedOn = .primary
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func listRow(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      /// A row's own favicon (its first: a pair's side page's comes after it), in the window. Read from the row's view:
      /// the page's toolbar under the lists has favicons too.
      @MainActor func favicon(of row: NSView?) -> NSRect? {
        UIScenarios.views(of: Favicon.self, in: row).filter { !$0.isHiddenOrHasHiddenAncestor }.map { $0.convert($0.bounds, to: nil) }
          .min { $0.minX < $1.minX }
      }
      @MainActor func drawerRow(_ page: BrowserTab) -> NSView? {
        UIScenarios.views(of: StripDrawerRow.self, in: content).first { $0.tab === page && !$0.isHiddenOrHasHiddenAncestor }
      }
      @MainActor func listRowView(_ page: BrowserTab) -> NSView? {
        E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview
      }
      /// The dots drawn on `row`'s line.
      @MainActor func mark(of row: NSRect) -> StripSubpageDots? {
        UIScenarios.views(of: StripSubpageDots.self, in: content).filter(\.drawnForTesting)
          .first { abs($0.convert($0.bounds, to: nil).midY - row.midY) < 1 }
      }
      /// The checks both lists share, on a parent's row and its subpage's.
      @MainActor func check(_ list: String, _ name: String, parent: NSView?, sub subView: NSView?) async throws {
        let (parentIcon, subIcon) = (try ctx.unwrap(favicon(of: parent), "\(list), \(name): a's favicon"),
                                     try ctx.unwrap(favicon(of: subView), "\(list), \(name): a1's favicon"))
        let sub = try ctx.unwrap(subView.map { $0.convert($0.bounds, to: nil) }, "\(list), \(name): a1's row")
        ctx.expect(abs(parentIcon.width - RowSize.favicon) < 0.5 && abs(subIcon.width - RowSize.favicon) < 0.5,
                   "\(list), \(name): the favicons are the column's size", "\(parentIcon.width) and \(subIcon.width) pt, the column's \(RowSize.favicon)")
        ctx.expect(abs(subIcon.midX - parentIcon.midX - RowSize.subIndent) < 0.5,
                   "\(list), \(name): a1's favicon is one column indent in from a's", "\(subIcon.midX - parentIcon.midX) pt, the column's \(RowSize.subIndent)")
        let dots = try ctx.unwrap(mark(of: sub), "\(list), \(name): a1's dots")
        let at = dots.convert(dots.bounds, to: nil)
        ctx.expect(abs(at.midX - parentIcon.midX) < 0.3 && abs(at.width - RowSize.iconSlot) < 0.5 && abs(at.maxX - sub.minX) < 0.5,
                   "\(list), \(name): a1's dots stand under a's favicon, in a column icon slot before its row",
                   "dots \(at), a's favicon \(parentIcon), a1's row \(sub)")
        // The pane with the keyboard: Main's, where a1 is shown; then Side's.
        ws.liveState.focusedOn = .primary
        _ = await ctx.poll(timeout: 1, interval: 0.05) { dots.activeForTesting }
        ctx.expect(dots.activeForTesting, "\(list), \(name): the keyboard in Main, a1's dots are the active row's")
        ws.liveState.focusedOn = .secondary
        _ = await ctx.poll(timeout: 1, interval: 0.05) { !dots.activeForTesting }
        ctx.expect(!dots.activeForTesting, "\(list), \(name): the keyboard in Side, a1's dots are no longer the active row's")
        if name == TextSize.default.title {
          try await self.windowAtRest(ctx, "\(list), \(name): the keyboard in Side", in: w)
          try await PageRowStills.both(ctx, w, "side-keys-\(list)")
        }
        ws.liveState.focusedOn = .primary
        _ = await ctx.poll(timeout: 1, interval: 0.05) { dots.activeForTesting }
        try await self.windowAtRest(ctx, "\(list), \(name): the keyboard back in Main", in: w)
        if name == TextSize.largest.title { try await PageRowStills.both(ctx, w, "largest-\(list)") }
      }
      for textSize in TextSize.allCases {
        let name = textSize.title
        app.textSize = textSize
        app.sidebar.stripDropDown = a.id
        try await ctx.waitUntil("\(name): a's drawer with a1", timeout: 3) { self.drawerLine(a, in: w) != nil && self.drawerLine(a1, in: w) != nil }
        try await self.windowAtRest(ctx, "\(name): a's drawer open", in: w)
        try await check("drawer", name, parent: drawerRow(a), sub: drawerRow(a1))
        app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        try await ctx.waitUntil("\(name): All Pages with a and a1", timeout: 3) { listRow(a) != nil && listRow(a1) != nil }
        try await self.windowAtRest(ctx, "\(name): All Pages open", in: w)
        let (listParent, listSub) = (try ctx.unwrap(listRow(a), "a's row in All Pages"), try ctx.unwrap(listRow(a1), "a1's row in All Pages"))
        ctx.expect(abs(listSub.minX - listParent.minX - RowSize.subIndent) < 0.5, "allpages, \(name): a1's row is one column indent in from a's",
                   "\(listSub.minX - listParent.minX) pt, the column's \(RowSize.subIndent)")
        try await check("allpages", name, parent: listRowView(a), sub: listRowView(a1))
        app.sidebar.stripDropDown = nil
        try await self.windowAtRest(ctx, "\(name): All Pages closed", in: w)
      }
    }

    s.test("sidebar at the top, a pinned drawer row's Mark as done stands just before its pin, which keeps its place at the row's end; a folder being renamed shows no Mark as done on its title row",
           timeout: 120, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("pp", ["ps"]), ("c", []), ("d", [])], folder: ["c"])
      let (app, w, folder) = (t.app, t.w, t.folder)
      let (pp, ps) = (try t.page("pp"), try t.page("ps"))
      let content = try ctx.unwrap(w.contentView, "content")
      ctx.onCleanup { app.sidebar.renamingFolderItemID = nil }
      @MainActor func done(_ page: BrowserTab) -> NSRect? { E2EViewFrames.visibleFrame("strip.row.done.\(page.id.uuidString)", in: w) }
      app.actions.togglePin(pp, notify: false)
      app.sidebar.stripDropDown = pp.id
      try await ctx.waitUntil("the pinned page's drawer", timeout: 3) { self.drawerLine(pp, in: w) != nil && self.drawerLine(ps, in: w) != nil }
      try await self.windowAtRest(ctx, "the pinned page's drawer open", in: w)
      let row = try ctx.unwrap(self.drawerLine(pp, in: w), "the pinned page's row")
      let view = try ctx.unwrap(UIScenarios.views(of: StripDrawerRow.self, in: content).first { $0.tab === pp && !$0.isHiddenOrHasHiddenAncestor },
                                "the pinned page's row's view")
      let rest = try ctx.unwrap(view.pinFrameForTesting, "the pin at rest")
      ctx.expect(done(pp) == nil, "no ✓ at rest")
      await E2EInput.hover(to: NSPoint(x: row.minX + 70, y: row.midY), in: w)
      try await ctx.waitUntil("the pinned page's ✓ under the pointer", timeout: 3) { done(pp) != nil }
      try await self.windowAtRest(ctx, "the pinned page's row hovered", in: w)
      let (tick, pin) = (try ctx.unwrap(done(pp), "the ✓"), try ctx.unwrap(view.pinFrameForTesting, "the pin, the row hovered"))
      ctx.expect(abs(pin.minX - rest.minX) < 0.5 && abs(pin.maxX - rest.maxX) < 0.5, "the pin keeps its place at the row's end as ✓ shows",
                 "at rest \(rest), hovered \(pin)")
      ctx.expect(tick.maxX <= pin.minX + 0.5 && abs(pin.midX - tick.midX - RowSize.iconSlot) < 1,
                 "✓ stands in its box just before the pin, as the column's pinned row", "✓ \(tick), pin \(pin)")
      try await PageRowStills.both(ctx, w, "pinned-done", prepare: {
        await E2EInput.hover(to: NSPoint(x: row.minX + 71, y: row.midY), in: w)
      })

      // Pin hidden from page rows (Your buttons): the pinned row draws no pin, as the column's pinned row draws none
      // (`TabRow.showsPin`), and its ✓ keeps the row's end, where an unpinned row's stands (review 12, finding 6,
      // 2026-12-07: the pin stayed, and ✓ stood a box in from the end before it).
      let savedLayout = app.preferences.buttonLayout
      ctx.onCleanup { app.preferences.buttonLayout = savedLayout }
      var hidden = savedLayout
      hidden.remove(.builtIn(.pagePin), from: .pageRow)
      try ctx.require(!PageRowLayout(hidden).shows(.pagePin) && PageRowLayout(hidden).shows(.pageDone) && pp.pinned && !ps.pinned,
                      "Pin is hidden from page rows, ✓ still shows; the page is pinned, its subpage isn't")
      let sub = try ctx.unwrap(self.drawerLine(ps, in: w), "the subpage's row")
      await E2EInput.hover(to: NSPoint(x: sub.minX + 70, y: sub.midY), in: w)
      try await ctx.waitUntil("the subpage's ✓ under the pointer", timeout: 3) { done(ps) != nil && done(pp) == nil }
      try await self.windowAtRest(ctx, "the subpage's row hovered", in: w)
      let end = try ctx.unwrap(done(ps), "an unpinned row's ✓")
      app.preferences.buttonLayout = hidden
      _ = await ctx.poll(timeout: 2, interval: 0.05) { view.pinFrameForTesting == nil }
      ctx.expect(view.pinFrameForTesting == nil, "Pin hidden from page rows, the pinned row draws no pin",
                 "drawn at \(view.pinFrameForTesting.map { "\($0)" } ?? "nowhere")")
      await E2EInput.hover(to: NSPoint(x: row.minX + 72, y: row.midY), in: w)
      try await ctx.waitUntil("the pinned page's ✓ under the pointer, Pin hidden", timeout: 3) { done(pp) != nil }
      try await self.windowAtRest(ctx, "the pinned page's row hovered, Pin hidden", in: w)
      let alone = try ctx.unwrap(done(pp), "the ✓, Pin hidden")
      ctx.expect(abs(alone.minX - end.minX) < 0.5 && abs(alone.maxX - end.maxX) < 0.5,
                 "Pin hidden, the pinned row's ✓ keeps the row's end, where an unpinned row's stands", "✓ \(alone), an unpinned row's \(end)")
      ctx.expect(view.pinFrameForTesting == nil, "and no pin comes with the pointer on the row")
      try await PageRowStills.both(ctx, w, "pin-hidden", prepare: {
        await E2EInput.hover(to: NSPoint(x: row.minX + 73, y: row.midY), in: w)
      })
      app.preferences.buttonLayout = savedLayout
      _ = await ctx.poll(timeout: 2, interval: 0.05) { view.pinFrameForTesting != nil }
      ctx.expect(view.pinFrameForTesting != nil, "Pin shown on page rows again, the pinned row's pin is back")
      app.sidebar.stripDropDown = nil
      try await self.windowAtRest(ctx, "the pinned page's drawer closed", in: w)

      // The folder's ✓ on its title row under the pointer goes while the folder is renamed (from its pill's menu), as
      // the column's folder row hides its actions then, and comes back after.
      @MainActor func folderDone() -> NSRect? { E2EViewFrames.visibleFrame("strip.drawer.done", in: w) }
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("the folder's drawer", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) != nil }
      try await self.windowAtRest(ctx, "the folder's drawer open", in: w)
      let drawer = try ctx.unwrap(E2EViewFrames.frame("strip.drawer", in: w), "the drawer")
      let name = try ctx.unwrap(UIScenarios.views(of: NSTextField.self, in: content)
        .filter { $0.stringValue == folder.displayName && !$0.isHiddenOrHasHiddenAncestor }.map { $0.convert($0.bounds, to: nil) }
        .first { drawer.contains(NSPoint(x: $0.midX, y: $0.midY)) }, "the folder's name on its title row")
      await E2EInput.hover(to: NSPoint(x: name.minX + 20, y: name.midY), in: w)
      try await ctx.waitUntil("the folder's ✓ on the title row under the pointer", timeout: 3) { folderDone() != nil }
      app.sidebar.renamingFolderItemID = folder.id
      _ = await ctx.poll(timeout: 2, interval: 0.05) { folderDone() == nil }
      ctx.expect(folderDone() == nil, "while the folder is renamed its title row shows no ✓")
      ctx.expect(app.sidebar.stripDropDown == folder.id, "the drawer stays open through the rename")
      try await PageRowStills.both(ctx, w, "folder-rename", prepare: {
        await E2EInput.hover(to: NSPoint(x: name.minX + 21, y: name.midY), in: w)
      })
      app.sidebar.renamingFolderItemID = nil
      await E2EInput.hover(to: NSPoint(x: name.minX + 22, y: name.midY), in: w)
      _ = await ctx.poll(timeout: 2, interval: 0.05) { folderDone() != nil }
      ctx.expect(folderDone() != nil, "the rename over, the ✓ is back under the pointer")
      app.sidebar.stripDropDown = nil
    }
  }

  /// `page`'s row in the open drawer (its pill's frame in the window; the bar's pill has the same id).
  fileprivate func drawerLine(_ page: BrowserTab, in window: NSWindow) -> NSRect? {
    guard let drawer = E2EViewFrames.visibleFrame("strip.drawer", in: window) else { return nil }
    return E2EViewFrames.frames("strip.pill.\(page.id.uuidString)", in: window).first { drawer.contains(NSPoint(x: $0.midX, y: $0.midY)) }
  }
}
