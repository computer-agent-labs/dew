#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The strip's pickup, carry and landing feedback against the column's (the review of the strip's drag and drop,
/// 2026-12-06): what a refused pickup leaves alone, where ☰'s rows can go, what lights and ticks, what lands where, and
/// how what's carried is drawn.
extension UISuites {
  func addTopStripFeedbackTests(_ s: E2ESuite) {
    let req: Set<E2ERequirement> = [.shellDriver, .fixtures]
    @MainActor func waitPagesLoaded(_ ctx: E2EContext, in ws: Workspace, window w: NSWindow) async throws {
      try await ctx.waitUntil("pages loaded", timeout: 10) {
        ws.tabs.allSatisfy {
          $0.dewPage != nil || $0.liveState.isNotLoaded
            || (!$0.liveState.loadState.isLoading && $0.liveState.mainContentLoadedAt != nil)
        }
      }
      try await self.sidebarAtRest(ctx, "pages and strip still", in: w)
    }
    @MainActor func waitAllPagesReady(_ ctx: E2EContext, rowID: String, in w: NSWindow) async throws {
      try await ctx.waitUntil("the list shown whole and still", timeout: 3) {
        guard let row = E2EViewFrames.tagged(rowID, in: w)?.view else { return false }
        return sequence(first: row, next: \.superview).allSatisfy { $0.alphaValue >= 1 }
          && Self.layersAtRest(in: row.enclosingScrollView ?? row)
      }
      try await ctx.waitUntilSteady("allPages row at rest", timeout: 3) { E2EViewFrames.frame(rowID, in: w) }
    }

    // ☰'s list picks up what the column's rows do and nothing else, and a row out of it reaches a place inside a folder.
    s.test("sidebar at the top, All Pages pickup: a row or heading whose name is being typed stays a press and the list stays as it was; a page lifted from the list springs a folder's drawer and lands between its pages",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e", "f"].map { ($0, []) }, folder: ["c", "d"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (c, d, e, f) = (try t.page("c"), try t.page("d"), try t.page("e"), try t.page("f"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func panels() -> [StripListPanel] { views(StripListPanel.self, in: content) }
      @MainActor func openList() async throws {
        app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        try await ctx.waitUntil("☰'s list", timeout: 3) {
          frame("strip.allPages.list") != nil && panels().first?.alphaValue == 1
        }
        try await self.windowAtRest(ctx, "☰'s list still", in: w)
        try await ctx.waitUntilSteady("☰'s list frame", timeout: 3) { frame("strip.allPages.list") }
      }
      app.sidebar.renamingFolderItemID = nil
      ctx.onCleanup {
        app.sidebar.renamingTabID = nil
        app.sidebar.renamingFolderItemID = nil
      }

      // 1. The rule itself: nothing whose name is being typed is picked up, as the column's rows pick none up.
      app.sidebar.renamingTabID = e.id
      ctx.expect(!StripPickup.lifts(.page(e), app: app) && StripPickup.lifts(.page(f), app: app),
                 "a page being renamed is not picked up, another is")
      app.sidebar.renamingTabID = nil
      app.sidebar.renamingFolderItemID = folder.id
      ctx.expect(!StripPickup.lifts(.folder(folder), app: app), "a folder being renamed is not picked up")
      app.sidebar.renamingFolderItemID = nil
      ctx.expect(StripPickup.lifts(.folder(folder), app: app) && StripPickup.lifts(.page(e), app: app), "both are once their names are set")
      try await self.windowAtRest(ctx, "strip ready", in: w)

      // 2. ☰'s list: e's row pressed, its name then being typed, moved 14 pt. No drag begins, and the list is as it was
      // (it faded for a drag that never began). Let go, the press is the click it was.
      try await openList()
      let eRow = try ctx.unwrap(row(e), "e's row in ☰'s list")
      let holds = StripFeedbackProbe.listHolds
      let refused = await E2EDragGesture.begin(at: NSPoint(x: eRow.minX + 60, y: eRow.midY), in: w)
      app.sidebar.renamingTabID = e.id
      await refused.move(to: NSPoint(x: eRow.minX + 74, y: eRow.midY), duration: 0.1)
      await ctx.sleep(0.25)
      ctx.expect(app.sidebar.renamingTabID == e.id, "e's name is still being typed")
      ctx.expect(frame("strip.draggedPill") == nil && StripFeedbackProbe.listHolds == holds, "a row being renamed lifts nothing")
      ctx.expect(panels().first?.alphaValue == 1, "the list stays as it was", "alpha \(panels().first?.alphaValue ?? -1)")
      app.sidebar.renamingTabID = nil
      await refused.release()
      try await ctx.waitUntil("the press was a click: e is shown and the list closed", timeout: 3) {
        workspace.primaryTab === e && app.sidebar.stripDropDown == nil
      }
      // (e loads now: the list is made again as its title comes, and a press held across that is lost.)
      try await ctx.waitUntil("e loaded", timeout: 10) { !e.liveState.loadState.isLoading && e.liveState.mainContentLoadedAt != nil }

      // The folder's heading the same.
      try await openList()
      let heading = try ctx.unwrap(views(StripPagesList.FolderHeader.self, in: content).first { $0.folder === folder }
        .map { $0.convert($0.bounds, to: nil) }, "the folder's heading in ☰'s list")
      let held = await E2EDragGesture.begin(at: NSPoint(x: heading.minX + 40, y: heading.midY), in: w)
      app.sidebar.renamingFolderItemID = folder.id
      await held.move(to: NSPoint(x: heading.minX + 26, y: heading.midY), duration: 0.1)
      await ctx.sleep(0.25)
      ctx.expect(app.sidebar.renamingFolderItemID == folder.id, "the folder's name is still being typed")
      ctx.expect(frame("strip.draggedPill") == nil, "a folder being renamed isn't lifted by its heading")
      ctx.expect(panels().first?.alphaValue == 1, "and the list stays as it was", "alpha \(panels().first?.alphaValue ?? -1)")
      app.sidebar.renamingFolderItemID = nil
      await held.release()
      try await self.windowAtRest(ctx, "after refused folder press", in: w)
      ctx.expect(app.sidebar.stripDropDown == SidebarUIState.stripAllPagesID, "the list is still open")

      // 3. f's row lifted out of the list and held on the folder's pill: the folder's drawer springs open, as under a pill
      // dragged along the strip, so the page can be put between two of its pages. Let go between c and d, it's there, and
      // nothing of the list is left.
      var lifted: E2EDragGesture?
      for attempt in 1...3 where lifted == nil {
        if app.sidebar.stripDropDown != SidebarUIState.stripAllPagesID { try await openList() }
        let fRow = try ctx.unwrap(row(f), "f's row in ☰'s list")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: fRow.minX + 60, y: fRow.midY), in: w)
        await gesture.move(to: NSPoint(x: fRow.minX + 60, y: fRow.midY + 14), duration: 0.1)
        // (The list gives way only to a drag that began; the page drag may have it already, over the page.)
        if await ctx.poll(timeout: 1, { (panels().first?.alphaValue ?? 1) < 1 || frame("strip.draggedPill") != nil || app.sidebar.tabDrag != nil }) {
          lifted = gesture
        } else {
          // (The list was made again under the press: a page's title came.)
          ctx.log("attempt \(attempt): the list changed under the press, pressing again")
          await gesture.release()
          try await self.windowAtRest(ctx, "after retry release", in: w)
        }
      }
      let lift = try ctx.unwrap(lifted, "f lifted out of ☰'s list")
      let folderPill = try ctx.unwrap(pill(folder.id), "the folder's pill")
      await lift.move(to: NSPoint(x: folderPill.midX, y: folderPill.midY), duration: 0.4)
      try await ctx.waitUntil("the folder's pill takes it", timeout: 3) { StripPillDragProbe.target.hasPrefix("folder") }
      try await ctx.waitUntil("held there, the folder's drawer springs open under a page from ☰'s list", timeout: 3) {
        app.sidebar.stripDropDown == folder.id && frame("strip.drawer") != nil && pill(c.id) != nil && pill(d.id) != nil
      }
      try await self.windowAtRest(ctx, "drawer still", in: w)
      try await ctx.waitUntilSteady("c and d rows", timeout: 3) { [pill(c.id), pill(d.id)] }
      @MainActor func slotBetween() -> Bool {
        guard let slot = frame("strip.drawerSlot"), let c = pill(c.id), let d = pill(d.id) else { return false }
        return slot.maxY <= c.minY + 1 && slot.minY >= d.maxY - 1
      }
      // The top of d's row: the place between c and d. (The rows part for the slot as the page comes down over them:
      // d's row is aimed at where it is, as a hand follows it.)
      for _ in 0..<4 where !slotBetween() {
        let dRow = try ctx.unwrap(pill(d.id), "d's row in the drawer")
        await lift.move(to: NSPoint(x: dRow.midX, y: dRow.maxY - 6), duration: 0.3)
        _ = await ctx.poll(timeout: 0.4) { slotBetween() }
      }
      do {
        try await ctx.waitUntil("the slot between c and d", timeout: 1) { slotBetween() }
      } catch {
        ctx.log("no slot between c and d: pointer \(NSStringFromPoint(lift.position)) target '\(StripPillDragProbe.target)' page drag \(app.sidebar.tabDrag != nil) hand-offs \(StripPillDragProbe.handOffs) open \(app.sidebar.stripDropDown == folder.id) slot \(frame("strip.drawerSlot").map(NSStringFromRect) ?? "-") c \(pill(c.id).map(NSStringFromRect) ?? "-") d \(pill(d.id).map(NSStringFromRect) ?? "-") drawer \(frame("strip.drawer").map(NSStringFromRect) ?? "-") carried \(frame("strip.draggedPill").map(NSStringFromRect) ?? "-") panels \(panels().count) trace \(StripPillDragProbe.trace.suffix(4))")
        throw error
      }
      ctx.capture(w, "all-pages-into-drawer")
      await lift.release()
      try await ctx.waitUntil("f lands between c and d", timeout: 3) { FolderLayout.pages(in: folder).map(\.id) == [c.id, f.id, d.id] }
      try await ctx.waitUntil("nothing of the list is left", timeout: 3) { panels().isEmpty }
      ctx.expect(!StripFeedbackProbe.closedHand, "the pointer is its own again")
      app.sidebar.stripDropDown = nil
    }

    // The landing follows the pages that were carried: the closed folder or divider that took them, and no other.
    s.test("sidebar at the top, landing: a folder that grew for another reason mid-drag plays nothing, and a page dropped under a closed divider's heading goes into the divider's icon",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e", "f", "g"].map { ($0, []) }, folder: ["c", "d", "e"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, b, d, e, f, g) = (try t.page("a"), try t.page("b"), try t.page("d"), try t.page("e"), try t.page("f"), try t.page("g"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      let other = try ctx.unwrap(app.actions.createFolder(in: workspace), "a second folder")
      other.name = "Other"
      app.actions.move([g], into: other)
      let notes = try ctx.unwrap(app.actions.createDivider(with: [d, e], in: folder), "a divider of d and e")
      app.actions.renameDivider(notes, as: "Notes")
      app.sidebar.renamingFolderItemID = nil
      try await self.windowAtRest(ctx, "strip settled", in: w)
      try await ctx.waitUntilSteady("f pill", timeout: 3) { pill(f.id) }
      // (A divider whose name is being typed isn't picked up either, as the column's divider row.)
      app.sidebar.renamingFolderItemID = notes.id
      ctx.expect(!StripPickup.lifts(.divider(notes), app: app), "a divider being renamed is not picked up")
      app.sidebar.renamingFolderItemID = nil
      ctx.expect(StripPickup.lifts(.divider(notes), app: app), "and is once its name is set")
      guard FolderDropIn.plays(app) else { try ctx.skip("landings don't play here (animations off or Reduce Motion)") }
      @MainActor func heading() -> NSRect? {
        views(StripPagesList.DividerHeader.self, in: content).first { $0.divider === notes && $0.alphaValue > 0 && !$0.isHiddenOrHasHiddenAncestor }
          .map { $0.convert($0.bounds, to: nil) }.flatMap { $0.height > 1 ? $0 : nil }
      }

      // 1. f carried; b goes into the other folder (closed) by another hand meanwhile; f let go where it's held. Nothing
      // this drag carried went into a folder: nothing lands in the one that grew.
      let fPill = try ctx.unwrap(pill(f.id), "f's pill")
      let landed = StripFeedbackProbe.landings.count
      let idle = await E2EDragGesture.begin(at: NSPoint(x: fPill.minX + 20, y: fPill.midY), in: w)
      await idle.move(to: NSPoint(x: fPill.minX + 34, y: fPill.midY), duration: 0.1)
      try await ctx.waitUntil("f is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      app.actions.move([b], into: other)
      try await ctx.waitUntil("b went into the other folder while f was carried", timeout: 3) {
        FolderLayout.folder(of: b) === other
      }
      try await self.windowAtRest(ctx, "strip after b moved", in: w)
      try ctx.require(FolderLayout.folder(of: b) === other, "b went into the other folder while f was carried")
      await idle.release()
      try await ctx.waitUntil("idle drag ended", timeout: 3) {
        frame("strip.draggedPill") == nil && !app.sidebar.isDragging
      }
      try await self.windowAtRest(ctx, "after idle release", in: w)
      ctx.expect(FolderLayout.folder(of: f) !== other, "f didn't go into it")
      if FolderLayout.folder(of: f) == nil {
        ctx.expectEqual(StripFeedbackProbe.landings.count, landed, "no landing into a folder that grew for another reason")
        ctx.expect(app.sidebar.dropIn == nil, "and no pill holds its count back")
      } else {
        ctx.expect(false, "f stays out of every folder", "it went into \(FolderLayout.folder(of: f)?.displayName ?? "?")")
      }

      // 2. The folder's drawer open, its divider closed, the page shown (e) peeking out under its heading: a dropped on
      // e's row goes under the closed divider, and into the divider's icon, as the column's closed divider row takes a
      // drop.
      app.actions.goToTab(e)
      try await ctx.waitUntil("e loaded", timeout: 10) {
        !e.liveState.loadState.isLoading && e.liveState.mainContentLoadedAt != nil
      }
      notes.isCollapsed = true
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("the drawer with the closed divider's heading", timeout: 3) { frame("strip.drawer") != nil && heading() != nil }
      try await self.windowAtRest(ctx, "drawer still", in: w)
      try await ctx.waitUntilSteady("a pill", timeout: 3) { pill(a.id) }
      ctx.expect(pill(d.id) == nil && pill(e.id) != nil, "of the closed divider's pages only the one shown peeks out")
      let from = try ctx.unwrap(pill(a.id), "a's pill")
      let before = StripFeedbackProbe.landings.count
      let drop = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
      await drop.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("a is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      try await self.windowAtRest(ctx, "strip after lift", in: w)
      try await ctx.waitUntilSteady("e row", timeout: 3) { pill(e.id) }
      let h = try ctx.unwrap(pill(e.id), "e's row under the closed divider's heading")
      await drop.move(to: NSPoint(x: h.midX, y: h.minY + 4), duration: 0.4)
      await drop.hover(0.1)
      ctx.log("over e's row: target \(StripPillDragProbe.target)")
      await drop.release(hold: 0.05)
      do {
        try await ctx.waitUntil("a is under the closed divider", timeout: 3) { FolderLayout.divider(of: a) === notes }
      } catch {
        ctx.log("a not under the divider: its folder \(FolderLayout.folder(of: a)?.displayName ?? "none"), divider \(FolderLayout.divider(of: a)?.name ?? "none"), folder's pages \(FolderLayout.pages(in: folder).map { $0.title ?? "?" }), under Notes \(FolderLayout.pages(under: notes).map { $0.title ?? "?" }), closed \(notes.isCollapsed), e's row \(NSStringFromRect(h)), released at \(NSStringFromPoint(drop.position)), drawer \(frame("strip.drawer").map(NSStringFromRect) ?? "-"), ends \(StripPillDragProbe.ends.suffix(1)), trace \(StripPillDragProbe.trace.suffix(3))")
        throw error
      }
      ctx.expectEqual(StripFeedbackProbe.landings.count, before + 1, "the drop under the closed divider plays its landing")
      ctx.expect(StripFeedbackProbe.landings.last == notes.id, "into the divider's icon, not a folder's")
      ctx.capture(w, "divider-landing")
      try await ctx.waitUntil("landed: the heading's bounce is due", timeout: 3) {
        app.sidebar.dropIn == nil && FolderDropIn.landings(of: notes.id, app) >= 1
      }
      ctx.expect(app.sidebar.stripDropDown == folder.id, "the drawer is still open")
      app.sidebar.stripDropDown = nil
    }

    // The strip's + is Main's New Page row: a place, shown as one.
    s.test("sidebar at the top, plus: a page carried over the strip's + lights it with one tick and + stays under the pointer; let go there, the page is Main's first",
           timeout: 90, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (a, d) = (try t.page("a"), try t.page("d"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil }.map(\.id) }
      app.actions.removeFolder(t.folder)
      try await self.windowAtRest(ctx, "strip settled", in: w)
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }
      try ctx.require(!app.preferences.buttonLayout.hides(.newPageRow), "the New Page button shows")
      try ctx.require(roots().first == a.id && roots().last == d.id, "a first, d last")
      let from = try ctx.unwrap(pill(d.id), "d's pill")
      let drag = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
      await drag.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("d is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      try await self.windowAtRest(ctx, "strip after lift", in: w)
      try await ctx.waitUntilSteady("strip.newPage", timeout: 3) { frame("strip.newPage") }
      ctx.expect(!StripFeedbackProbe.createLit, "+ is unlit until the page is over it")
      // The row lays itself out again as the page crosses Side's label and cell on the way: + is aimed at where it is,
      // as a hand follows it.
      var plus = try ctx.unwrap(frame("strip.newPage"), "the strip's +")
      var ticks = StripFeedbackProbe.haptics
      for _ in 0..<4 where !StripFeedbackProbe.createLit {
        // Just short of + first: a place on the way (Side's cell) ticks there, before the count for + starts.
        plus = try ctx.unwrap(frame("strip.newPage"), "the strip's +")
        await drag.move(to: NSPoint(x: plus.minX - 10, y: plus.midY), duration: 0.3)
        await ctx.sleep(0.3)
        plus = try ctx.unwrap(frame("strip.newPage"), "the strip's +")
        ticks = StripFeedbackProbe.haptics
        await drag.move(to: NSPoint(x: plus.midX, y: plus.midY), duration: 0.3)
        _ = await ctx.poll(timeout: 0.4) { StripFeedbackProbe.createLit }
      }
      do {
        try await ctx.waitUntil("+ lights under the carried page", timeout: 1) { StripFeedbackProbe.createLit }
      } catch {
        ctx.log("+ unlit: pointer \(NSStringFromPoint(drag.position)) + was \(NSStringFromRect(plus)) is \(frame("strip.newPage").map(NSStringFromRect) ?? "-") target '\(StripPillDragProbe.target)' page drag \(app.sidebar.tabDrag != nil) side cell \(frame("strip.side.cell").map(NSStringFromRect) ?? "-") side label \(frame("strip.sideLabel").map(NSStringFromRect) ?? "-") slot \(frame("strip.dropSlot").map(NSStringFromRect) ?? "-") carried \(frame("strip.draggedPill").map(NSStringFromRect) ?? "-") ticks \(StripFeedbackProbe.haptics - ticks) trace \(StripPillDragProbe.trace.suffix(4))")
        throw error
      }
      try await self.windowAtRest(ctx, "+ lit settled", in: w)
      try await ctx.waitUntilSteady("strip.newPage lit", timeout: 3) { frame("strip.newPage") }
      ctx.expectEqual(StripFeedbackProbe.haptics, ticks + 1, "coming over + ticks once")
      let plusNow = try ctx.unwrap(frame("strip.newPage"), "the strip's + while it's the place")
      ctx.expect(abs(plusNow.minX - plus.minX) < 1 && plusNow.contains(drag.position), "+ stays under the pointer",
                 "was \(NSStringFromRect(plus)), now \(NSStringFromRect(plusNow)), pointer \(NSStringFromPoint(drag.position))")
      // (A slot the row had stands first in Main; one that had none, crossing Side's cell, shows + alone.)
      if let slot = frame("strip.dropSlot"), let first = pill(a.id) {
        ctx.expect(slot.maxX <= first.minX + 1, "a slot in the row stands first in Main, before a",
                   "slot \(NSStringFromRect(slot)), a \(NSStringFromRect(first))")
      }
      // The carried pill is as big as +'s face: it steps off it, as off a held pill, so the lit face shows.
      if let carried = frame("strip.draggedPill") {
        ctx.expect(!carried.contains(NSPoint(x: plusNow.midX, y: plusNow.midY)), "the carried pill steps off the lit +",
                   "carried \(NSStringFromRect(carried)), + \(NSStringFromRect(plusNow))")
      } else {
        ctx.expect(false, "the carried pill shows beside the lit +")
      }
      // A move inside +: still the one place.
      await drag.move(to: NSPoint(x: plus.midX + 3, y: plus.midY), duration: 0.1)
      await ctx.sleep(0.2)
      ctx.expect(StripFeedbackProbe.createLit, "+ stays lit under a pointer moving on it")
      ctx.expectEqual(StripFeedbackProbe.haptics, ticks + 1, "no tick for a move inside +")
      ctx.capture(w, "plus-lit")
      await drag.release()
      try await ctx.waitUntil("d is Main's first page", timeout: 3) { roots().first == d.id }
      ctx.expect(!StripFeedbackProbe.createLit, "+ is unlit after the drop")
      ctx.expect(frame("strip.dropSlot") == nil, "and no slot is left")
    }

    // One place for a favorite, shown once.
    s.test("sidebar at the top, favorite place: with favorites in the well a drawer's row lifted is offered the well alone, lit under it, and no Favorite tile at the strip's end; with none, the tile",
           timeout: 120, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d"].map { ($0, []) }, folder: ["c", "d"])
      let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
      let c = try t.page("c")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      var favorites: [BrowserTab] = []
      ctx.onCleanup { for tab in favorites where tab.isFavorite { app.library.removeFavorite(tab) } }
      for tab in app.library.favorites(for: ws) { app.library.removeFavorite(tab) }
      @MainActor func liftRow() async throws -> E2EDragGesture {
        app.sidebar.stripDropDown = folder.id
        try await ctx.waitUntil("the folder's drawer with c's row", timeout: 3) {
          guard let drawer = frame("strip.drawer"), let row = pill(c.id) else { return false }
          return drawer.contains(NSPoint(x: row.midX, y: row.midY))
        }
        try await self.windowAtRest(ctx, "drawer still", in: w)
        try await ctx.waitUntilSteady("c row", timeout: 3) { pill(c.id) }
        let row = try ctx.unwrap(pill(c.id), "c's row")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: row.minX + 60, y: row.midY), in: w)
        await gesture.move(to: NSPoint(x: row.minX + 60, y: row.midY - 14), duration: 0.1)
        try await ctx.waitUntil("c is lifted out of the drawer", timeout: 3) { frame("strip.draggedPill") != nil }
        try await self.windowAtRest(ctx, "c lift settled", in: w)
        return gesture
      }

      // 1. No favorite yet: the tile at the strip's end is the place (the well isn't there to take it).
      try await self.windowAtRest(ctx, "favorites removed", in: w)
      guard StripDrag.canDropFavorite(c, in: ws, emptySet: true, app: app) else { try ctx.skip("this workspace takes no favorite") }
      let none = try await liftRow()
      let tile = frame("strip.favorites.drop")
      await none.release()
      try await ctx.waitUntil("c drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
      try await self.windowAtRest(ctx, "after c release", in: w)
      guard tile != nil else { try ctx.skip("the strip shows no favorites here (no workspace chip)") }

      // 2. Favorites in the well: the well is the one place, lit under the carried page; no second one at the strip's end.
      for (path, title) in [("/nav/a.html", "Fav X"), ("/nav/b.html", "Fav Y")] {
        if let tab = app.actions.addFavorite(url: try ctx.fixture(path), title: title, open: false) { favorites.append(tab) }
      }
      try ctx.require(favorites.count == 2, "two favorites")
      try await ctx.waitUntil("their tiles in the well", timeout: 3) {
        favorites.allSatisfy { frame("strip.favorite.\($0.id.uuidString)") != nil }
      }
      let some = try await liftRow()
      ctx.expect(frame("strip.favorites.drop") == nil, "no Favorite tile at the strip's end while the well is there to take the page")
      let first = try ctx.unwrap(frame("strip.favorite.\(favorites[0].id.uuidString)"), "the first favorite's tile")
      await some.move(to: NSPoint(x: first.midX, y: first.midY), duration: 0.4)
      try await ctx.waitUntil("the well is lit under the carried page", timeout: 3) { StripPillDragProbe.overFavorites }
      ctx.expect(frame("strip.favorites.drop") == nil, "still the one place")
      ctx.capture(w, "favorite-one-place")
      await some.release()
      try await ctx.waitUntil("c is a favorite", timeout: 3) { c.isFavorite }
      favorites.append(c)
      app.sidebar.stripDropDown = nil
    }

    // What's carried, and how it's drawn while a place is held or the page drag has it.
    s.test("sidebar at the top and bottom, carried pill: held on a folder it steps off on both axes, by the whole step; handed to the page its slot in the row is unlit, and lit again when it's back; the stack and a divider's card wear the raised edges",
           timeout: 180, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e", "f"].map { ($0, []) }, folder: ["c", "d", "e"])
      let (app, w, folder) = (t.app, t.w, t.folder)
      let (a, b, d, e, f) = (try t.page("a"), try t.page("b"), try t.page("d"), try t.page("e"), try t.page("f"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      @MainActor func slotView() -> StripDropSlot? { E2EViewFrames.taggedView("strip.dropSlot", in: w)?.superview as? StripDropSlot }
      @MainActor func lift(_ id: UUID) async throws -> E2EDragGesture {
        let from = try ctx.unwrap(pill(id), "the pill to lift")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
        await gesture.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
        try await ctx.waitUntil("lifted", timeout: 3) { frame("strip.draggedPill") != nil }
        try await self.windowAtRest(ctx, "lift settled", in: w)
        try await ctx.waitUntilSteady("draggedPill", timeout: 3) { frame("strip.draggedPill") }
        return gesture
      }
      app.sidebar.renamingFolderItemID = nil

      // 1. Held on the folder's pill, the carried pill steps 28 pt along and 22 pt off the strip (under it at the top,
      // over it at the bottom), from where it was carried: the whole step on both axes, as the column's carried row steps
      // off a held row.
      for placement in [SidebarPlacement.top, .bottom] {
        app.sidebarPlacement = placement
        try await ctx.waitUntil("the strip is \(placement)", timeout: 3) {
          guard let strip = frame("sidebar"), let content = w.contentView else { return false }
          return abs(strip.height - ShellGeometry.stripHeight) < 1
            && (placement == .top ? strip.maxY > content.bounds.midY : strip.maxY < content.bounds.midY)
        }
        try await self.windowAtRest(ctx, "strip settled", in: w)
        try await ctx.waitUntilSteady("f pill", timeout: 3) { pill(f.id) }
        let hold = try await lift(f.id)
        let carriedFree = try ctx.unwrap(frame("strip.draggedPill"), "the carried pill")
        let offsetFree = carriedFree.midX - hold.position.x
        let target = try ctx.unwrap(pill(folder.id), "the folder's pill")
        await hold.move(to: NSPoint(x: target.midX, y: target.midY), duration: 0.3)
        try await ctx.waitUntil("the hold on the folder settles (\(placement))", timeout: 3) { StripPillDragProbe.holdReady }
        try await self.windowAtRest(ctx, "held step settled", in: w)
        try await ctx.waitUntilSteady("draggedPill held", timeout: 3) { frame("strip.draggedPill") }
        let carriedHeld = try ctx.unwrap(frame("strip.draggedPill"), "the carried pill, held")
        let along = carriedHeld.midX - hold.position.x - offsetFree
        // (Window coordinates go up: under the strip is lower.)
        let off = placement == .top ? carriedFree.midY - carriedHeld.midY : carriedHeld.midY - carriedFree.midY
        ctx.expect(abs(along - 28) < 1.5, "\(placement): it steps 28 pt along the strip", "\(along)")
        ctx.expect(abs(off - 22) < 1.5, "\(placement): and the whole 22 pt off it, away from the window's edge", "\(off)")
        if placement == .top { ctx.capture(w, "held-step") }
        // Off the folder before its drawer springs, and back home.
        let home = try ctx.unwrap(frame("strip.newPage"), "the strip's +")
        await hold.move(to: NSPoint(x: home.minX - 12, y: target.midY), duration: 0.15)
        await hold.release()
        try await ctx.waitUntil("hold drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
        try await self.windowAtRest(ctx, "after hold release", in: w)
        try ctx.require(FolderLayout.folder(of: f) == nil, "f is still loose (\(placement))")
        app.sidebar.stripDropDown = nil
      }
      app.sidebarPlacement = .top
      try await ctx.waitUntil("the strip is back at the top", timeout: 3) {
        guard let strip = frame("sidebar"), let content = w.contentView else { return false }
        return abs(strip.height - ShellGeometry.stripHeight) < 1 && strip.maxY > content.bounds.midY
      }
      try await self.windowAtRest(ctx, "top strip settled", in: w)
      try await ctx.waitUntilSteady("b pill", timeout: 3) { pill(b.id) }

      // 2. b carried down into the page: the page drag has it. Its slot keeps its room in the row, unlit (nothing lets go
      // there); brought back onto the strip, the slot is a place again, lit.
      let handOffs = StripPillDragProbe.handOffs
      let over = try await lift(b.id)
      ctx.expect(slotView()?.lit == true, "the slot is lit while the strip has the pill")
      let band = try ctx.unwrap(frame("sidebar"), "the strip")
      await over.move(to: NSPoint(x: over.position.x, y: band.minY - 60), duration: 0.3)
      try await ctx.waitUntil("the page drag takes it", timeout: 3) { StripPillDragProbe.handOffs > handOffs && app.sidebar.tabDrag != nil }
      try await ctx.waitUntil("slot unlit", timeout: 3) { slotView()?.lit == false }
      try await self.windowAtRest(ctx, "handed off slot settled", in: w)
      if let slot = slotView(), frame("strip.dropSlot") != nil {
        ctx.expect(!slot.lit, "its slot in the row is unlit while the page drag carries it")
      } else {
        ctx.expect(false, "its slot keeps its room in the row while the page drag carries it")
      }
      ctx.capture(w, "handed-off-slot")
      let back = try ctx.unwrap(pill(a.id), "a's pill")
      await over.move(to: NSPoint(x: back.maxX - 6, y: back.midY), duration: 0.3)
      try await ctx.waitUntil("back on the strip, its slot is lit again", timeout: 3) {
        app.sidebar.tabDrag == nil && slotView()?.lit == true && frame("strip.dropSlot") != nil
      }
      await over.release()
      try await ctx.waitUntil("over drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
      try await self.windowAtRest(ctx, "after over release", in: w)

      // 3. More than one page carried: the card behind the pill has the raised edges (the light, the shadow under it),
      // not a shadow all round; a divider's carried card the same.
      let notes = try ctx.unwrap(app.actions.createDivider(with: [d, e], in: folder), "a divider of d and e")
      app.actions.renameDivider(notes, as: "Notes")
      app.sidebar.renamingFolderItemID = nil
      try await self.windowAtRest(ctx, "divider created", in: w)
      try await ctx.waitUntilSteady("folder pill", timeout: 3) { pill(folder.id) }
      let many = try await lift(folder.id)
      try await ctx.waitUntil("the carried folder counts its pages", timeout: 3) { StripFeedbackProbe.carriedCount == 3 }
      let stack = try ctx.unwrap(views(StripCarriedCount.StackCard.self, in: content).first, "the stack card")
      ctx.expect((stack.layer?.shadowOpacity ?? 0) == 0, "the stack card has no shadow all round")
      ctx.expect((stack.layer?.sublayers ?? []).filter { !$0.isHidden && $0.contents != nil }.count >= 2,
                 "it wears the raised edges: the light and the shadow under it")
      // In both appearances (a move lets the card take the new one's colors, as any move of the hand does).
      try await PageRowStills.both(ctx, w, "carried-stack", prepare: {
        await many.move(to: NSPoint(x: many.position.x + 1, y: many.position.y), duration: 0.05)
        try await self.windowAtRest(ctx, "carried-stack", in: w)
      })
      await many.release()
      try await ctx.waitUntil("many drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
      try await self.windowAtRest(ctx, "after many release", in: w)
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("the drawer with the divider's heading", timeout: 3) {
        frame("strip.drawer") != nil && views(StripPagesList.DividerHeader.self, in: content).contains { $0.divider === notes && $0.frame.height > 1 }
      }
      try await self.windowAtRest(ctx, "drawer with divider", in: w)
      try await ctx.waitUntilSteady("divider header", timeout: 3) {
        views(StripPagesList.DividerHeader.self, in: content).first { $0.divider === notes && $0.frame.height > 1 }
          .map { $0.convert($0.bounds, to: nil) }
      }
      let header = try ctx.unwrap(views(StripPagesList.DividerHeader.self, in: content).first { $0.divider === notes && $0.frame.height > 1 }
        .map { $0.convert($0.bounds, to: nil) }, "the divider's heading")
      let divider = await E2EDragGesture.begin(at: NSPoint(x: header.minX + 30, y: header.midY), in: w)
      await divider.move(to: NSPoint(x: header.minX + 30, y: header.midY + 12), duration: 0.1)
      try await ctx.waitUntil("the divider is lifted", timeout: 3) { !views(StripCarriedDivider.self, in: content).isEmpty }
      let card = try ctx.unwrap(views(StripCarriedDivider.self, in: content).first, "the divider's carried card")
      try await self.windowAtRest(ctx, "carried divider", in: w)
      ctx.expect((card.layer?.shadowOpacity ?? 0) == 0, "the divider's card has no shadow all round")
      ctx.expect((card.layer?.sublayers ?? []).filter { !$0.isHidden && $0.contents != nil }.count >= 2,
                 "it wears the raised edges too")
      try await PageRowStills.both(ctx, w, "carried-divider", prepare: {
        await divider.move(to: NSPoint(x: divider.position.x + 1, y: divider.position.y), duration: 0.05)
        try await self.windowAtRest(ctx, "carried-divider", in: w)
      })
      await divider.move(to: NSPoint(x: header.minX + 30, y: header.midY), duration: 0.1)
      await divider.release()
      try await ctx.waitUntil("divider drag ended", timeout: 3) { views(StripCarriedDivider.self, in: content).isEmpty }
      app.sidebar.stripDropDown = nil
    }

    // Review 2 (2026-12-07): landings that overlap, a landing only for what the drop itself put in, and the shared
    // drag's own preview landing too.
    s.test("sidebar at the top, landings in a row: a drop into a folder while the carried pill before is still on its way ends that one, landed; no carried pill is left on screen and each landing lands once",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e", "f"].map { ($0, []) }, folder: ["e"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      let other = try ctx.unwrap(app.actions.createFolder(in: workspace), "a second folder")
      other.name = "Other"
      app.actions.move([try t.page("f")], into: other)
      app.sidebar.renamingFolderItemID = nil
      try await self.windowAtRest(ctx, "strip ready", in: w)
      try await ctx.waitUntilSteady("folder pill", timeout: 3) { pill(folder.id) }
      guard FolderDropIn.plays(app) else { try ctx.skip("landings don't play here (animations off or Reduce Motion)") }
      // The app's moves ten times longer (what Developer mode's Animation speed sets, `Motion.developerFactor`): a pill is
      // on its way for 2.6 s, so the next drop comes while it is.
      let factor = Motion.developerFactor
      ctx.onCleanup { Motion.developerFactor = factor }
      Motion.developerFactor = DeveloperSpeed.tenTimesSlower.lengthFactor
      @MainActor func drop(_ page: BrowserTab, into target: PageFolder) async throws {
        let from = try ctx.unwrap(pill(page.id), "the pill to drop")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w, hold: 0.05)
        await gesture.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.08)
        try await ctx.waitUntil("lifted", timeout: 3) { frame("strip.draggedPill") != nil }
        for _ in 0..<3 where !StripPillDragProbe.target.hasPrefix("folder") {
          let to = try ctx.unwrap(pill(target.id), "the folder's pill")
          await gesture.move(to: NSPoint(x: to.midX, y: to.midY), duration: 0.15)
          _ = await ctx.poll(timeout: 0.15) { StripPillDragProbe.target.hasPrefix("folder") }
        }
        try ctx.require(StripPillDragProbe.target.hasPrefix("folder"), "the folder takes it")
        await gesture.release(hold: 0.03)
        try await ctx.waitUntil("it's in the folder", timeout: 3) { FolderLayout.folder(of: page) === target }
      }
      let (begun, landed, overlapped) = (StripFeedbackProbe.landings.count, StripFeedbackProbe.landed, StripFeedbackProbe.overlapped)
      let (before, beforeOther) = (FolderDropIn.landings(of: folder.id, app), FolderDropIn.landings(of: other.id, app))
      // a into the first folder, b into the other while a's pill is on its way, c into the first again while b's is.
      try await drop(try t.page("a"), into: folder)
      try await drop(try t.page("b"), into: other)
      try await drop(try t.page("c"), into: folder)
      ctx.expectEqual(StripFeedbackProbe.landings.count, begun + 3, "three landings began")
      try ctx.require(StripFeedbackProbe.overlapped >= overlapped + 1, "a landing began while the one before was on its way")
      ctx.log("\(StripFeedbackProbe.overlapped - overlapped) of the landings began during the one before")
      // (The last pill's own 2.6 s.)
      try await ctx.waitUntil("every landing has landed, once", timeout: 6) { StripFeedbackProbe.landed == landed + 3 }
      try await ctx.waitUntil("no carried pill is left on screen", timeout: 4) {
        views(StripPill.self, in: content).allSatisfy { !$0.lifted } && frame("strip.draggedPill") == nil
      }
      await ctx.sleep(0.3)
      ctx.expectEqual(StripFeedbackProbe.landed, landed + 3, "and none landed twice")
      ctx.expectEqual(FolderDropIn.landings(of: folder.id, app), before + 2, "the first folder's icon landed its two")
      ctx.expectEqual(FolderDropIn.landings(of: other.id, app), beforeOther + 1, "the other's its one")
      ctx.expect(app.sidebar.dropIn == nil, "no pill holds its count back")
      ctx.capture(w, "landings-in-a-row")
    }

    s.test("sidebar at the top, landing only for the drop: a carried page that something else files in a folder mid-drag lands nothing on a release over nothing",
           timeout: 90, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d"].map { ($0, []) }, folder: ["a"])
      let (app, w, folder) = (t.app, t.w, t.folder)
      let d = try t.page("d")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      app.sidebar.renamingFolderItemID = nil
      try await self.windowAtRest(ctx, "strip ready", in: w)
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }
      guard FolderDropIn.plays(app) else { try ctx.skip("landings don't play here (animations off or Reduce Motion)") }
      let begun = StripFeedbackProbe.landings.count
      let from = try ctx.unwrap(pill(d.id), "d's pill")
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
      await gesture.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("d is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      // Over the window's buttons: on the strip, and no place for a page.
      let strip = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true), "the strip")
      await gesture.move(to: NSPoint(x: strip.minX + 45, y: strip.midY), duration: 0.3)
      try await ctx.waitUntil("no place under the pointer, the strip's drag still", timeout: 3) {
        StripPillDragProbe.target.isEmpty && app.sidebar.tabDrag == nil
      }
      // Another hand (a sync) files the carried page itself.
      app.actions.move([d], into: folder)
      try await ctx.waitUntil("d was filed while it was carried", timeout: 3) { FolderLayout.folder(of: d) === folder }
      await gesture.release()
      try await ctx.waitUntil("release ended drag", timeout: 3) {
        frame("strip.draggedPill") == nil && !StripFeedbackProbe.closedHand
      }
      try await self.windowAtRest(ctx, "after release", in: w)
      ctx.expect(FolderLayout.folder(of: d) === folder, "the release changed nothing")
      ctx.expectEqual(StripFeedbackProbe.landings.count, begun, "and played no landing: this drop put nothing in the folder")
      ctx.expect(app.sidebar.dropIn == nil, "no pill holds its count back")
      ctx.expect(frame("strip.draggedPill") == nil && !StripFeedbackProbe.closedHand, "the carried pill is gone and the pointer is its own")
    }

    // In front: the main window's title takes no first click, so in a window that isn't key a press on it only makes the
    // window key and carries nothing (as the page address specs, which drag the title too).
    s.test("sidebar at the top, title landing: a page's title dropped on a closed folder's pill goes into its icon, which lands it",
           timeout: 90, requires: req.union([.foreground])) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c"].map { ($0, []) }, folder: ["c"])
      let (app, w, folder) = (t.app, t.w, t.folder)
      let a = try t.page("a")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      app.sidebar.renamingFolderItemID = nil
      app.actions.goToTab(a)
      try await ctx.waitUntil("a's title shows", timeout: 5) { frame("topbar.title.\(a.id.uuidString)") != nil }
      try await self.windowAtRest(ctx, "a title ready", in: w)
      try await ctx.waitUntilSteady("a title frame", timeout: 3) { frame("topbar.title.\(a.id.uuidString)") }
      guard FolderDropIn.plays(app) else { try ctx.skip("landings don't play here (animations off or Reduce Motion)") }
      let title = try ctx.unwrap(frame("topbar.title.\(a.id.uuidString)"), "a's title")
      let before = FolderDropIn.landings(of: folder.id, app)
      let count = FolderLayout.pages(in: folder).count
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: title.midX, y: title.midY), in: w)
      await gesture.move(to: NSPoint(x: title.midX + 10, y: title.midY), duration: 0.1)
      try await ctx.waitUntil("the title is dragged", timeout: 3) { app.sidebar.addressDragTabID == a.id }
      try await self.windowAtRest(ctx, "title drag strip", in: w)
      for _ in 0..<3 where app.dragController.strip?.row.drag.target != .folder(folder) {
        let to = try ctx.unwrap(pill(folder.id), "the folder's pill")
        await gesture.move(to: NSPoint(x: to.midX, y: to.midY), duration: 0.25)
        _ = await ctx.poll(timeout: 0.25) { app.dragController.strip?.row.drag.target == .folder(folder) }
      }
      try ctx.require(app.dragController.strip?.row.drag.target == .folder(folder), "the folder's pill takes the dragged title")
      await gesture.release()
      try await ctx.waitUntil("a is in the folder", timeout: 3) { FolderLayout.folder(of: a) === folder }
      if app.sidebar.dropIn?.itemID == folder.id {
        ctx.expectEqual(app.sidebar.dropIn?.countBefore, count, "the pill holds the count it had until the page is in")
      }
      try await ctx.waitUntil("the folder's icon lands it", timeout: 3) {
        FolderDropIn.landings(of: folder.id, app) == before + 1 && app.sidebar.dropIn == nil
      }
      ctx.expect(!app.sidebar.isDragging, "the drag is over")
    }

    s.test("sidebar at the top, plus with Classic sidebar: the slot kept under the lit + stands where the page lands, at Main's end, and not before Main's first page",
           timeout: 90, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "s1"].map { ($0, []) }, folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      let (a, b, c, s1) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("s1"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      @MainActor func slotView() -> StripDropSlot? { E2EViewFrames.taggedView("strip.dropSlot", in: w)?.superview as? StripDropSlot }
      let pinnedMode = PinnedSection.isEnabled
      let buttons = app.preferences.buttonLayout
      ctx.onCleanup {
        PinnedSection.isEnabled = pinnedMode
        app.preferences.buttonLayout = buttons
      }
      app.actions.removeFolder(t.folder)
      PinnedSection.isEnabled = false
      app.preferences.buttonLayout = .standard
      app.actions.toggleTabInSideView(s1)
      try await self.windowAtRest(ctx, "classic strip", in: w)
      try await ctx.waitUntilSteady("a pill", timeout: 3) { pill(a.id) }
      try ctx.require(ws.primaryTabs.map(\.id) == [a.id, b.id, c.id] && s1.displayInSideView, "a, b and c in Main, s1 in Side")
      let from = try ctx.unwrap(pill(a.id), "a's pill")
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
      await gesture.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("a is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      try await self.windowAtRest(ctx, "after a lift", in: w)
      try await ctx.waitUntilSteady("s1 pill", timeout: 3) { pill(s1.id) }
      // Onto the end of Side's pill: a slot in the row, right before +.
      for _ in 0..<4 {
        let side = try ctx.unwrap(pill(s1.id), "s1's pill")
        if let slot = frame("strip.dropSlot"), slot.minX >= side.maxX - 1 { break }
        await gesture.move(to: NSPoint(x: side.maxX - 6, y: side.midY), duration: 0.3)
        _ = await ctx.poll(timeout: 0.35) {
          guard let slot = frame("strip.dropSlot"), let s = pill(s1.id) else { return false }
          return slot.minX >= s.maxX - 1
        }
      }
      try ctx.require(frame("strip.dropSlot") != nil, "a slot in the row before the page reaches +")
      // From that slot straight onto +, in one move (a hand crossing the few points between them in one event: slower, the
      // blank between them takes the slot away first, and + is lit alone).
      let plus = try ctx.unwrap(frame("strip.newPage"), "the strip's +")
      await gesture.move(to: NSPoint(x: plus.midX, y: plus.midY), duration: 0.02, hz: 20)
      try await ctx.waitUntil("+ is lit under the carried page", timeout: 3) { StripFeedbackProbe.createLit }
      try await self.windowAtRest(ctx, "+ lit settled", in: w)
      let plusNow = try ctx.unwrap(frame("strip.newPage"), "the strip's + while it's the place")
      ctx.expect(plusNow.contains(gesture.position), "+ stays under the pointer", "was \(NSStringFromRect(plus)), now \(NSStringFromRect(plusNow))")
      try await ctx.waitUntilSteady("dropSlot under +", timeout: 3) { frame("strip.dropSlot") }
      let slot = try ctx.unwrap(frame("strip.dropSlot"), "the slot kept while + is the place")
      let (first, last) = (try ctx.unwrap(pill(b.id), "b's pill"), try ctx.unwrap(pill(c.id), "c's pill"))
      let side = try ctx.unwrap(pill(s1.id), "s1's pill")
      ctx.log("slot \(NSStringFromRect(slot)) drawn \(slotView()?.alphaValue ?? -1), b \(NSStringFromRect(first)), c \(NSStringFromRect(last)), s1 \(NSStringFromRect(side))")
      if (slotView()?.alphaValue ?? 0) > 0 {
        ctx.expect(slot.minX >= last.maxX - 1 && slot.maxX <= side.minX + 1, "the slot stands at Main's end, after c and before Side",
                   "slot \(NSStringFromRect(slot))")
        ctx.expect(!(slot.maxX <= first.minX + 1), "not before Main's first page")
      }
      ctx.capture(w, "plus-classic")
      await gesture.release()
      try await ctx.waitUntil("a is Main's last page, where the slot stood", timeout: 3) { ws.primaryTabs.map(\.id) == [b.id, c.id, a.id] }
      ctx.expect(s1.displayInSideView, "Side as it was")
    }

    // In Agents a thread's chat stays where it is: its row in ☰'s list is a press, never a drag, and the list stays.
    s.test("sidebar at the top, All Pages in Agents: a chat's row dragged lifts nothing and the list stays as it was",
           timeout: 90, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      guard let agents = app.library.workspaces.first(where: \.isAgents) else { try ctx.skip("no Agents workspace here") }
      ctx.onCleanup {
        app.sidebar.stripDropDown = nil
        app.actions.goToWorkspace(workspace)
      }
      let oldPillID = workspace.tabs.first.map { "strip.pill.\($0.id.uuidString)" }
      app.actions.goToWorkspace(agents)
      try await ctx.waitUntil("agents current", timeout: 3) {
        app.currentWorkspace === agents && oldPillID.map { frame($0) == nil } ?? true
      }
      try await self.sidebarAtRest(ctx, "agents strip", in: w)
      guard let chat = agents.tabs.first(where: { $0.dewPage == .agentThread }) else { try ctx.skip("Agents has no chat here") }
      ctx.expect(!StripPickup.lifts(.page(chat), app: app), "a thread's chat is not picked up in Agents")
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { frame("strip.allPages.list") != nil }
      try await self.taggedAtRest(ctx, "strip.allPages.list", "agents list", in: w)
      try await ctx.waitUntilSteady("agents list frame", timeout: 3) { frame("strip.allPages.list") }
      guard let row = frame("strip.allPages.row.\(chat.id.uuidString)") else { try ctx.skip("☰'s list has no row for the chat here") }
      let holds = StripFeedbackProbe.listHolds
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: row.minX + 60, y: row.midY), in: w)
      await gesture.move(to: NSPoint(x: row.minX + 60, y: row.midY - 16), duration: 0.12)
      await ctx.sleep(0.5)
      ctx.expect(frame("strip.draggedPill") == nil && app.sidebar.tabDrag == nil && !StripFeedbackProbe.closedHand
                   && StripFeedbackProbe.listHolds == holds, "the chat's row lifts nothing")
      ctx.expect(views(StripListPanel.self, in: content).first?.alphaValue == 1, "and the list stays as it was",
                 "alpha \(views(StripListPanel.self, in: content).first?.alphaValue ?? -1)")
      await gesture.move(to: NSPoint(x: row.minX + 60, y: row.midY), duration: 0.08)
      await gesture.release()
      try await self.windowAtRest(ctx, "after agents release", in: w)
    }

    // Review 3 (2026-12-07): what a release costs, landings of both owners, and the slot under a lit + once more.
    s.test("sidebar at the top, release cost: a release reads the workspace's layout once for its landing, and not at all when no landing can play",
           timeout: 90, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e"].map { ($0, []) }, folder: ["c", "d"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let b = try t.page("b")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      let other = try ctx.unwrap(app.actions.createFolder(in: workspace), "a second folder")
      app.actions.move([try t.page("e")], into: other)
      _ = app.actions.createDivider(with: [try t.page("d")], in: folder)
      app.sidebar.renamingFolderItemID = nil
      try await self.windowAtRest(ctx, "strip ready", in: w)
      try await ctx.waitUntilSteady("b pill", timeout: 3) { pill(b.id) }
      let animations = app.preferences.enableAnimations
      ctx.onCleanup { app.preferences.enableAnimations = animations }
      // (Counted folder by folder and divider by divider, each count read the whole layout again: 1 + 2 folders + 1
      // divider here, 150 in a workspace of 50 folders with two dividers each.)
      @MainActor func releaseOverNothing() async throws -> Int {
        let from = try ctx.unwrap(pill(b.id), "b's pill")
        let read = StripFeedbackProbe.landingLayouts
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
        await gesture.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
        try await ctx.waitUntil("b is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
        let strip = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true), "the strip")
        await gesture.move(to: NSPoint(x: strip.minX + 45, y: strip.midY), duration: 0.3)
        try await ctx.waitUntil("over nothing", timeout: 3) {
          StripPillDragProbe.target.isEmpty && app.sidebar.tabDrag == nil
        }
        await gesture.release()
        try await ctx.waitUntil("drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
        try await self.windowAtRest(ctx, "after release", in: w)
        try ctx.require(FolderLayout.folder(of: b) == nil, "b is still loose")
        return StripFeedbackProbe.landingLayouts - read
      }
      if FolderDropIn.plays(app) {
        ctx.expectEqual(try await releaseOverNothing(), 1, "one reading of the layout for a release that could land")
      }
      app.preferences.enableAnimations = false
      try await self.windowAtRest(ctx, "animations off", in: w)
      ctx.expectEqual(try await releaseOverNothing(), 0, "none with animations off: no landing can play")
    }

    // In front: the main window's title takes no first click, so in a window that isn't key a press on it only makes the
    // window key and carries nothing (as the page address specs, which drag the title too).
    s.test("sidebar at the top, landings of both kinds: a pill dropped while a title's preview is on its way lands that one at once, and the title's landing later lets go of nothing of the pill's, in the same folder or another",
           timeout: 180, requires: req.union([.foreground])) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e", "f"].map { ($0, []) }, folder: ["e"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, b, c, d) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"))
      let strip = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      let space = try ctx.unwrap(strip.space, "strip space")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      let other = try ctx.unwrap(app.actions.createFolder(in: workspace), "a second folder")
      other.name = "Other"
      app.actions.move([try t.page("f")], into: other)
      app.sidebar.renamingFolderItemID = nil
      try await self.windowAtRest(ctx, "strip ready", in: w)
      guard FolderDropIn.plays(app) else { try ctx.skip("landings don't play here (animations off or Reduce Motion)") }
      // The app's moves twenty times longer: a landing takes seconds, so the pill is dropped well inside the title's.
      let factor = Motion.developerFactor
      ctx.onCleanup { Motion.developerFactor = factor }
      Motion.developerFactor = 2 * DeveloperSpeed.tenTimesSlower.lengthFactor
      let landsAfter = Motion.duration(FolderDropIn.gulpDuration) * FolderDropIn.landsAt
      ctx.log("a page is in \(landsAfter) s after its drop")
      @MainActor func dropTitle(of page: BrowserTab, into target: PageFolder) async throws -> CFTimeInterval {
        app.actions.goToTab(page)
        try await ctx.waitUntil("its title shows", timeout: 5) { frame("topbar.title.\(page.id.uuidString)") != nil }
        try await ctx.waitUntilSteady("title frame", timeout: 3) { frame("topbar.title.\(page.id.uuidString)") }
        let title = try ctx.unwrap(frame("topbar.title.\(page.id.uuidString)"), "the page's title")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: title.midX, y: title.midY), in: w)
        await gesture.move(to: NSPoint(x: title.midX + 10, y: title.midY), duration: 0.1)
        try await ctx.waitUntil("the title is dragged", timeout: 3) {
          app.sidebar.addressDragTabID == page.id && strip.stripFrames[target.id] != nil
        }
        // Aim at the folder's live drop frame while the preceding slot and its animation can still be moving.
        // Drop before the drawer springs open so the title plays a landing.
        for _ in 0..<3 where strip.target != .folder(target) {
          let to = try ctx.unwrap(strip.stripFrames[target.id], "the folder's drop frame")
          await gesture.move(to: space.convert(CGPoint(x: to.midX, y: to.midY), to: nil), duration: 0.025, hz: 20)
        }
        try ctx.require(strip.target == .folder(target), "the folder's pill takes the dragged title",
                        "target \(String(describing: strip.target)), pointer \(strip.pointer), folder \(String(describing: strip.stripFrames[target.id]))")
        await gesture.release(hold: 0.02)
        let released = CACurrentMediaTime()
        try await ctx.waitUntil("the page is in the folder", timeout: 3) { FolderLayout.folder(of: page) === target }
        try ctx.require(app.sidebar.stripDropDown != target.id, "the folder's drawer stayed closed (the title wasn't held on its pill)")
        return released
      }
      @MainActor func dropPill(_ page: BrowserTab, into target: PageFolder) async throws {
        let from = try ctx.unwrap(pill(page.id), "the pill to drop")
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w, hold: 0.05)
        await gesture.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.08)
        try await ctx.waitUntil("lifted", timeout: 3) { frame("strip.draggedPill") != nil }
        for _ in 0..<3 where !StripPillDragProbe.target.hasPrefix("folder") {
          let to = try ctx.unwrap(pill(target.id), "the folder's pill")
          await gesture.move(to: NSPoint(x: to.midX, y: to.midY), duration: 0.15)
          _ = await ctx.poll(timeout: 0.15) { StripPillDragProbe.target.hasPrefix("folder") }
        }
        try ctx.require(StripPillDragProbe.target.hasPrefix("folder"), "the folder takes it")
        await gesture.release(hold: 0.03)
        try await ctx.waitUntil("it's in the folder", timeout: 3) { FolderLayout.folder(of: page) === target }
      }
      @MainActor func wait(until time: CFTimeInterval) async {
        let left = time - CACurrentMediaTime()
        if left > 0 { await ctx.sleep(left) }
      }

      // 1. The same folder: a's title into it, then b's pill while the title's preview is on its way.
      var (landings, count) = (FolderDropIn.landings(of: folder.id, app), FolderLayout.pages(in: folder).count)
      let (begunBefore, readBefore) = (StripFeedbackProbe.landings.count, StripFeedbackProbe.landingLayouts)
      var released = try await dropTitle(of: a, into: folder)
      ctx.log("after the title's drop: landings begun \(StripFeedbackProbe.landings.count - begunBefore), layout read \(StripFeedbackProbe.landingLayouts - readBefore), plays \(FolderDropIn.plays(app)), open drawer \(app.sidebar.stripDropDown == folder.id), drop-in \(String(describing: app.sidebar.dropIn)), landed \(FolderDropIn.landings(of: folder.id, app) - landings), dragging \(app.sidebar.isDragging)")
      ctx.expect(app.sidebar.dropIn == FolderDropIn(itemID: folder.id, countBefore: count), "the pill holds its count for the title's landing",
                 "\(String(describing: app.sidebar.dropIn)), it had \(count)")
      ctx.expectEqual(FolderDropIn.landings(of: folder.id, app), landings, "which hasn't landed yet")
      await ctx.sleep(0.2)
      try await dropPill(b, into: folder)
      try ctx.require(CACurrentMediaTime() < released + landsAfter - 0.3, "the pill was dropped while the title's preview was on its way",
                      "\(CACurrentMediaTime() - released) s after the title, which lands at \(landsAfter) s")
      ctx.expectEqual(FolderDropIn.landings(of: folder.id, app), landings + 1, "the pill's landing beginning lands the title's, once")
      ctx.expect(app.sidebar.dropIn == FolderDropIn(itemID: folder.id, countBefore: count + 1), "and the pill holds its own count")
      // Past the moment the title's preview is in: it lets go of nothing of the pill's.
      await wait(until: released + landsAfter + 0.35)
      ctx.expect(app.sidebar.dropIn == FolderDropIn(itemID: folder.id, countBefore: count + 1),
                 "the title's landing doesn't let the pill's count go", "\(String(describing: app.sidebar.dropIn))")
      ctx.expectEqual(FolderDropIn.landings(of: folder.id, app), landings + 1, "nor land a second time")
      try await ctx.waitUntil("the pill's own landing lands", timeout: 10) {
        FolderDropIn.landings(of: folder.id, app) == landings + 2 && app.sidebar.dropIn == nil
      }

      // 2. Another folder: c's title into the first, then d's pill into the other while that preview is on its way.
      try await ctx.waitUntil("ready for second title drop", timeout: 3) {
        app.sidebar.dropIn == nil && !app.sidebar.isDragging && pill(d.id) != nil
      }
      (landings, count) = (FolderDropIn.landings(of: folder.id, app), FolderLayout.pages(in: other).count)
      let otherLandings = FolderDropIn.landings(of: other.id, app)
      released = try await dropTitle(of: c, into: folder)
      await ctx.sleep(0.2)
      try await dropPill(d, into: other)
      try ctx.require(CACurrentMediaTime() < released + landsAfter - 0.3, "the pill was dropped while the title's preview was on its way",
                      "\(CACurrentMediaTime() - released) s after the title, which lands at \(landsAfter) s")
      ctx.expectEqual(FolderDropIn.landings(of: folder.id, app), landings + 1, "the first folder's icon lands the title, though the pill went elsewhere")
      ctx.expect(app.sidebar.dropIn == FolderDropIn(itemID: other.id, countBefore: count), "the other folder's pill holds its count")
      await wait(until: released + landsAfter + 0.35)
      ctx.expectEqual(FolderDropIn.landings(of: folder.id, app), landings + 1, "the title's landing lands once")
      ctx.expect(app.sidebar.dropIn == FolderDropIn(itemID: other.id, countBefore: count), "and leaves the other pill's count held")
      try await ctx.waitUntil("the pill's landing lands in the other folder", timeout: 10) {
        FolderDropIn.landings(of: other.id, app) == otherLandings + 1 && app.sidebar.dropIn == nil
      }
    }

    s.test("sidebar at the top, plus past a folder without pages: the slot kept under the lit + stands after the folder, beside Main's first page, where the page lands",
           timeout: 90, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "x"].map { ($0, []) }, folder: [], inPlace: true, folderAt: [0])
      let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, b, c, x) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("x"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      @MainActor func slotView() -> StripDropSlot? { E2EViewFrames.taggedView("strip.dropSlot", in: w)?.superview as? StripDropSlot }
      @MainActor func order() -> [UUID] { SidebarStripItems.items(for: ws).map(\.id) }
      let buttons = app.preferences.buttonLayout
      ctx.onCleanup { app.preferences.buttonLayout = buttons }
      app.preferences.buttonLayout = .standard
      app.sidebar.renamingFolderItemID = nil
      // The folder made where a was, then a taken out of it: a folder without pages standing before Main's first page.
      app.actions.takeOutOfFolder([a])
      try await self.windowAtRest(ctx, "strip ready", in: w)
      try await ctx.waitUntilSteady("x pill", timeout: 3) { pill(x.id) }
      try ctx.require(PinnedSection.isEnabled, "the Pinned section is on")
      try ctx.require(order() == [folder.id, a.id, b.id, c.id, x.id], "the folder without pages first, then a, b, c and x",
                      "\(order().map { $0.uuidString.prefix(4) }), folder \(folder.id.uuidString.prefix(4))")
      let from = try ctx.unwrap(pill(x.id), "x's pill")
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
      await gesture.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("x is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      try await self.windowAtRest(ctx, "x lifted", in: w)
      try await ctx.waitUntilSteady("strip.newPage", timeout: 3) { frame("strip.newPage") }
      try ctx.require(frame("strip.dropSlot") != nil, "x's slot in the row")
      // Straight onto + from its slot, in one move.
      let plus = try ctx.unwrap(frame("strip.newPage"), "the strip's +")
      await gesture.move(to: NSPoint(x: plus.midX, y: plus.midY), duration: 0.02, hz: 20)
      try await ctx.waitUntil("+ is lit under the carried page", timeout: 3) { StripFeedbackProbe.createLit }
      try await self.windowAtRest(ctx, "+ lit still", in: w)
      let slot = try ctx.unwrap(frame("strip.dropSlot"), "the slot kept while + is the place")
      let (empty, first) = (try ctx.unwrap(pill(folder.id), "the folder's pill"), try ctx.unwrap(pill(a.id), "a's pill"))
      ctx.log("slot \(NSStringFromRect(slot)) drawn \(slotView()?.alphaValue ?? -1), folder \(NSStringFromRect(empty)), a \(NSStringFromRect(first))")
      if (slotView()?.alphaValue ?? 0) > 0 {
        ctx.expect(slot.minX >= empty.maxX - 1 && slot.maxX <= first.minX + 1, "the slot stands after the folder and before a",
                   "slot \(NSStringFromRect(slot))")
      }
      ctx.capture(w, "plus-past-empty-folder")
      await gesture.release()
      try await ctx.waitUntil("x is Main's first page, after the folder", timeout: 3) { order() == [folder.id, x.id, a.id, b.id, c.id] }
      ctx.expect(FolderLayout.pages(in: folder).isEmpty && FolderLayout.folder(of: x) == nil, "the folder still has no pages")
    }

    // Review 4 (2026-12-07): landings per window, a row of ☰'s list at its own place, and nothing under the hand at
    // pickup on a scrolled row.
    s.test("sidebar at the top, landings in two windows: a landing beginning in one window leaves the other window's alone, and each lands in its own window",
           timeout: 30, requires: []) { ctx in
      let (one, two) = (SidebarUIState(), SidebarUIState())
      let (f, g) = (UUID(), UUID())
      let first = StripLandings.begin(StripLanding(id: f, countBefore: 2), in: one)
      let second = StripLandings.begin(StripLanding(id: g, countBefore: 5), in: two)
      ctx.expect(one.dropIn == FolderDropIn(itemID: f, countBefore: 2) && one.dropInLandings[f] == nil,
                 "the first window's landing is still on its way after one began in the second")
      ctx.expect(two.dropIn == FolderDropIn(itemID: g, countBefore: 5) && two.dropInLandings[f] == nil,
                 "the second window holds its own count and landed nothing of the first's")
      StripLandings.land(first, in: one)
      ctx.expect(one.dropIn == nil && one.dropInLandings[f] == 1, "the first lands in its own window: its count let go, its icon landing it once")
      ctx.expect(two.dropIn == FolderDropIn(itemID: g, countBefore: 5) && two.dropInLandings[g] == nil, "the second window's is untouched")
      StripLandings.land(second, in: two)
      ctx.expect(two.dropIn == nil && two.dropInLandings[g] == 1, "and lands in its own")
      // In one window a landing still ends the one before, landed, and the one before's own end then does nothing.
      let before = StripLandings.begin(StripLanding(id: f, countBefore: 3), in: one)
      let after = StripLandings.begin(StripLanding(id: g, countBefore: 1), in: one)
      ctx.expect(one.dropInLandings[f] == 2 && one.dropIn == FolderDropIn(itemID: g, countBefore: 1), "in one window the next landing lands the one before")
      StripLandings.land(before, in: one)
      ctx.expect(one.dropInLandings[f] == 2 && one.dropIn == FolderDropIn(itemID: g, countBefore: 1), "which lands once")
      StripLandings.land(after, in: one)
      ctx.expect(one.dropIn == nil && one.dropInLandings[g] == 1, "and the next lands itself")
      // The shared preview's landing is the window's too.
      StripLandings.beginShared(StripLanding(id: f, countBefore: 4), in: two)
      ctx.expect(!StripLandings.landShared(into: f, in: one), "a window with no shared landing into the folder has none to land")
      ctx.expect(StripLandings.landShared(into: f, in: two) && two.dropInLandings[f] == 1 && two.dropIn == nil, "its own window lands it")
    }

    s.test("sidebar at the top, All Pages pickup place: a row moved sideways where it was picked up becomes a subpage of the page above, or a page of its own, in place and with the list as it was; let go there at once it's unchanged; held past the moment it's carried and the list gives way",
           timeout: 120, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (a, b, c) = (try t.page("a"), try t.page("b"), try t.page("c"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func listShown() -> Bool {
        app.sidebar.stripDropDown == SidebarUIState.stripAllPagesID && views(StripListPanel.self, in: content).first?.alphaValue == 1
      }
      @MainActor func order() -> [UUID] { workspace.primaryTabs.map(\.id) }
      app.actions.removeFolder(t.folder)
      // (Their titles have come: the list is made again as one does, and a press held across that is lost.)
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      let shown = workspace.primaryTab
      try ctx.require(order() == [a.id, b.id, c.id] && b.parent == nil, "a, b and c, pages of their own")

      // 1. b's row moved sideways past its middle within the moment: a subpage of a, where it is.
      var holds = StripFeedbackProbe.listHolds
      var at = try ctx.unwrap(row(b), "b's row")
      var gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.66, y: at.midY), duration: 0.08)
      ctx.expect(StripFeedbackProbe.listHolds == holds + 1, "the row is held at its own place")
      ctx.expect(frame("strip.draggedPill") == nil && app.sidebar.tabDrag == nil && listShown(), "nothing is carried off and the list is as it was")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("b is a subpage of a", timeout: 3) { b.parent === a }
      ctx.expect(order() == [a.id, b.id, c.id] && listShown() && workspace.primaryTab === shown, "in place, the list still open, no page gone to")

      // 2. Back before its middle: a page of its own again.
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      holds = StripFeedbackProbe.listHolds
      at = try ctx.unwrap(row(b), "b's row, one indent in")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.7, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.2, y: at.midY), duration: 0.08)
      ctx.expect(StripFeedbackProbe.listHolds == holds + 1 && listShown(), "held at its own place again")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("b is a page of its own", timeout: 3) { b.parent == nil }
      ctx.expect(order() == [a.id, b.id, c.id] && listShown(), "in place, the list still open")

      // 3. Picked up and let go at once, no depth changed: nothing moves, and it wasn't a click.
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(c.id.uuidString)", in: w)
      at = try ctx.unwrap(row(c), "c's row")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY - 12), duration: 0.06)
      await gesture.release(hold: 0.02)
      try await self.windowAtRest(ctx, "step 3 settled", in: w)
      ctx.expect(order() == [a.id, b.id, c.id] && c.parent == nil && b.parent == nil, "nothing moved")
      ctx.expect(listShown() && workspace.primaryTab === shown, "the list is still open, and the press went to no page")

      // 4. Held past the moment: carried, and the list gives way, as before.
      at = try ctx.unwrap(row(c), "c's row")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY - 12), duration: 0.06)
      try await ctx.waitUntil("held past the moment, the row is carried and the list gives way", timeout: 2) {
        (views(StripListPanel.self, in: content).first?.alphaValue ?? 1) < 1
          && (frame("strip.draggedPill") != nil || app.sidebar.tabDrag != nil)
      }
      // Onto the strip, before a: the first of Main's pages.
      let first = try ctx.unwrap(frame("strip.pill.\(a.id.uuidString)"), "a's pill")
      await gesture.move(to: NSPoint(x: first.minX + 8, y: first.midY), duration: 0.3)
      try await ctx.waitUntil("a slot among the pills", timeout: 3) { StripPillDragProbe.target.hasPrefix("gap") }
      await gesture.release()
      try await ctx.waitUntil("c lands before a and the list is gone", timeout: 3) {
        order() == [c.id, a.id, b.id] && app.sidebar.stripDropDown == nil
      }
    }

    s.test("sidebar at the top, scrolled row pickup: no stuck label comes in under the hand that picks up a pill at the row's start; it shows once the pointer has left its place",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: (1...42).map { ("p\($0)", []) }, folder: [])
      let (app, w) = (t.app, t.w)
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      app.actions.removeFolder(t.folder)
      // A favorite in the well: no "add a favorite" cell opens before the pills at pickup and slides the row along, so
      // the row's start stays under the pointer.
      var favorites: [BrowserTab] = []
      ctx.onCleanup { for tab in favorites where tab.isFavorite { app.library.removeFavorite(tab) } }
      if let tab = app.actions.addFavorite(url: try ctx.fixture("/nav/a.html"), title: "Fav", open: false) { favorites.append(tab) }
      try await ctx.waitUntil("fav tile", timeout: 3) {
        favorites.allSatisfy { frame("strip.favorite.\($0.id.uuidString)") != nil }
      }
      try await self.windowAtRest(ctx, "fav settled", in: w)
      let page = try t.page("p8")
      let tag = "strip.pill.\(page.id.uuidString)"
      let pillView = try ctx.unwrap(E2EViewFrames.taggedView(tag, in: w)?.superview, "p8's pill")
      let scroll = try ctx.unwrap(pillView.enclosingScrollView, "the pills' row")
      let clip = scroll.contentView
      // Scrolled until p8 crosses the row's start, 26 pt of it left in view.
      clip.scroll(to: NSPoint(x: pillView.frame.maxX - 26, y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await self.windowAtRest(ctx, "scrolled strip", in: w)
      try await ctx.waitUntilSteady("visible p8", timeout: 3) { E2EViewFrames.visibleFrame(tag, in: w) }
      let visible = try ctx.unwrap(E2EViewFrames.visibleFrame(tag, in: w), "the part of p8 in view")
      try ctx.require(clip.bounds.minX > 1 && visible.width > 12 && visible.width < 40, "p8 crosses the row's start",
                      "\(NSStringFromRect(visible)), scrolled \(clip.bounds.minX)")
      try ctx.require(frame("strip.mainLabel.stuck") == nil, "no stuck label at rest")
      // Picked up by that part, straight across the strip (10 pt and a little, still on it).
      let press = NSPoint(x: visible.minX + 12, y: visible.midY)
      let rowStart = scroll.convert(scroll.bounds, to: nil).minX
      let gesture = await E2EDragGesture.begin(at: press, in: w)
      await gesture.move(to: NSPoint(x: press.x, y: press.y - 11), duration: 0.1)
      try await ctx.waitUntil("p8 is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      await ctx.sleep(0.5)
      try ctx.require(abs(scroll.convert(scroll.bounds, to: nil).minX - rowStart) < 1, "the row's start is where it was: still under the pointer",
                      "\(rowStart) → \(scroll.convert(scroll.bounds, to: nil).minX)")
      ctx.expect(frame("strip.mainLabel.stuck") == nil && frame("strip.pin.stuck") == nil, "nothing came in under the hand at pickup",
                 "Main \(frame("strip.mainLabel.stuck").map(NSStringFromRect) ?? "-"), pointer \(NSStringFromPoint(gesture.position))")
      ctx.capture(w, "scrolled-pickup")
      // In one move down into the page, where the page drag takes it, and in one move straight back to where it was picked
      // up: the pointer has left the label's place, whoever had the drag, so the label is there now.
      let handOffs = StripPillDragProbe.handOffs
      await gesture.move(to: NSPoint(x: press.x + 30, y: press.y - 140), duration: 0.02, hz: 20)
      try await ctx.waitUntil("the page drag takes it over the page", timeout: 3) { StripPillDragProbe.handOffs > handOffs && app.sidebar.tabDrag != nil }
      try await self.windowAtRest(ctx, "handed off", in: w)
      await gesture.move(to: NSPoint(x: press.x, y: press.y - 11), duration: 0.02, hz: 20)
      try await ctx.waitUntil("back where it was picked up, the stuck Main label shows: the pointer had left its place", timeout: 3) {
        app.sidebar.tabDrag == nil && frame("strip.mainLabel.stuck") != nil
      }
      // Along the row, away from the row's start: still there.
      await gesture.move(to: NSPoint(x: press.x + 260, y: press.y - 11), duration: 0.3)
      ctx.expect(frame("strip.mainLabel.stuck") != nil, "and stays while the drag goes on")
      await gesture.release()
      try await ctx.waitUntil("and goes with the drag", timeout: 3) { frame("strip.mainLabel.stuck") == nil }
    }

    // Review 5 (2026-12-07): a row of ☰'s list is one gesture from its lift to its release.
    s.test("sidebar at the top, All Pages one gesture: the release is read where it comes; the pages lifted and the drag begun at the lift are the ones carried on; a folder's pages change depth and leave it at their own place",
           timeout: 180, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e"].map { ($0, []) }, folder: ["d", "e"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, b, c, d, e) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"), try t.page("e"))
      let content = try ctx.unwrap(w.contentView, "content")
      let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func listShown() -> Bool {
        app.sidebar.stripDropDown == SidebarUIState.stripAllPagesID && views(StripListPanel.self, in: content).first?.alphaValue == 1
      }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil && FolderLayout.folder(of: $0) == nil }.map(\.id) }
      @MainActor func openList() async throws {
        if app.sidebar.stripDropDown != SidebarUIState.stripAllPagesID { app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID }
        try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil && listShown() }
        try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      }
      @MainActor func up(at point: NSPoint) {
        if let event = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, pressure: 0) { E2EInput.dispatch(event) }
      }
      app.sidebar.renamingFolderItemID = nil
      let selection = workspace.liveState.selection
      ctx.onCleanup { workspace.liveState.selection = selection }
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try await openList()
      try ctx.require(roots() == [a.id, b.id, c.id] && b.parent == nil, "a, b and c, pages of their own")

      // 1. b moved sideways to a subpage's depth, then let go back on the left with the mouse-up alone: the release is
      // read where it comes, and b stays a page of its own.
      var at = try ctx.unwrap(row(b), "b's row")
      var gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.7, y: at.midY), duration: 0.08)
      ctx.expect(StripFeedbackProbe.closedHand && frame("strip.allPages.carried") != nil && listShown(),
                 "held at its place: the closed hand, the carried row over the list, the list as it was")
      up(at: NSPoint(x: at.minX + at.width * 0.15, y: at.midY))
      try await ctx.waitUntil("carried cleared", timeout: 3) {
        frame("strip.allPages.carried") == nil && !StripFeedbackProbe.closedHand
      }
      await gesture.release()
      ctx.expect(b.parent == nil && roots() == [a.id, b.id, c.id], "let go on the left by the mouse-up alone, b is a page of its own",
                 "its parent \(b.parent === a ? "a" : b.parent == nil ? "none" : "another")")
      ctx.expect(listShown() && frame("strip.allPages.carried") == nil && !StripFeedbackProbe.closedHand, "the list as it was, nothing carried")

      // 2. b and c selected, b lifted; the selection changes while b is still at its place; then out of the list by its
      // side (its place is over the list only) and onto the strip before a. The pages lifted are the ones that land,
      // and the drag is the one begun at the lift.
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      workspace.liveState.selection = [b, c]
      at = try ctx.unwrap(row(b), "b's row")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 14, y: at.midY), duration: 0.05)
      let session = try ctx.unwrap(stripDrag.carriedSession, "the drag's pages, from the lift")
      ctx.expect(stripDrag.heldInList && session.selectedTabs.count == 2 && StripFeedbackProbe.carriedCount == 2,
                 "b and c are carried from the lift, counted on the carried row", "\(session.selectedTabs.count), badge \(StripFeedbackProbe.carriedCount)")
      workspace.liveState.selection = [b]
      let list = try ctx.unwrap(frame("strip.allPages.list"), "☰'s list")
      await gesture.move(to: NSPoint(x: list.minX - 40, y: at.midY), duration: 0.06)
      try await ctx.waitUntil("out of the list by its side, the list gives way", timeout: 2) {
        !stripDrag.heldInList && (views(StripListPanel.self, in: content).first?.alphaValue ?? 1) < 1
      }
      ctx.expect(stripDrag.carriedSession === session || app.sidebar.tabDrag === session, "carried on with the pages lifted, not what is selected now")
      // (The place the drag last showed is read after a move onto the strip: what an earlier drag left there says nothing.)
      StripPillDragProbe.target = ""
      for _ in 0..<4 where !StripPillDragProbe.target.hasPrefix("gap") || stripDrag.handedOff {
        let first = try ctx.unwrap(frame("strip.pill.\(a.id.uuidString)"), "a's pill")
        await gesture.move(to: NSPoint(x: first.minX + 8, y: first.midY), duration: 0.25)
        _ = await ctx.poll(timeout: 0.3) { StripPillDragProbe.target.hasPrefix("gap") && !stripDrag.handedOff }
      }
      try ctx.require(StripPillDragProbe.target.hasPrefix("gap") && !stripDrag.handedOff, "a slot among the pills",
                      "target '\(StripPillDragProbe.target)', handed off \(stripDrag.handedOff), pointer \(NSStringFromPoint(gesture.position))")
      ctx.expect(stripDrag.carriedSession === session, "still the pages lifted")
      await gesture.release()
      try await ctx.waitUntil("b and c both land before a", timeout: 3) { roots() == [b.id, c.id, a.id] }

      // 3. The folder saved closed in the column: the list shows its pages all the same, and e's own place is one in an
      // open folder. Sideways it's a subpage of d; back, a page of the folder again; out by the folder's left gutter, out
      // of the folder.
      folder.isCollapsed = true
      try await self.windowAtRest(ctx, "folder collapsed", in: w)
      try await openList()
      at = try ctx.unwrap(row(e), "e's row, in the folder")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.75, y: at.midY), duration: 0.08)
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("e is a subpage of d, in the folder saved closed", timeout: 3) { e.parent === d }
      ctx.expect(FolderLayout.folder(of: e) === folder && listShown(), "still in the folder, the list as it was")
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(e.id.uuidString)", in: w)
      at = try ctx.unwrap(row(e), "e's row, one indent in")
      let inFolder = try ctx.unwrap(row(d), "d's row")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.7, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: inFolder.minX + inFolder.width * 0.25, y: at.midY), duration: 0.08)
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("e is a page of the folder again", timeout: 3) { e.parent == nil && FolderLayout.folder(of: e) === folder }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(e.id.uuidString)", in: w)
      at = try ctx.unwrap(row(e), "e's row")
      let panel = try ctx.unwrap(frame("strip.allPages.list"), "☰'s list")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: panel.minX + 12, y: at.midY), duration: 0.08)
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("out by the folder's left gutter, e is out of the folder", timeout: 3) { FolderLayout.folder(of: e) == nil }
      ctx.expect(FolderLayout.folder(of: d) === folder && listShown(), "d stays in it, the list as it was")
    }

    s.test("sidebar at the top, All Pages list made again: a row carried from the list goes on being carried when the list is made again under it, and lands where it's let go",
           timeout: 120, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (a, b, c) = (try t.page("a"), try t.page("b"), try t.page("c"))
      let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func rowView(_ page: BrowserTab) -> NSView? {
        E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview
      }
      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil && FolderLayout.folder(of: $0) == nil }.map(\.id) }
      app.actions.removeFolder(t.folder)
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { frame("strip.allPages.row.\(b.id.uuidString)") != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      let pressed = try ctx.unwrap(rowView(b), "b's row")
      let at = try ctx.unwrap(frame("strip.allPages.row.\(b.id.uuidString)"), "b's row")
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 14, y: at.midY), duration: 0.05)
      try ctx.require(stripDrag.heldInList, "b is lifted and at its own place")
      // The list made again under it (another hand adds a folder).
      let added = try ctx.unwrap(app.actions.createFolder(in: workspace), "a folder made meanwhile")
      app.sidebar.renamingFolderItemID = nil
      try await ctx.waitUntil("the list is made again: b has a new row", timeout: 2) { rowView(b).map { $0 !== pressed } ?? false }
      ctx.expect(stripDrag.lifted?.entry.id == b.id, "b is still carried")
      // Held past the moment and carried on to the strip, the row that was pressed long gone.
      try await ctx.waitUntil("held past the moment, the list gives way", timeout: 2) { !stripDrag.heldInList }
      // (The place the drag last showed is read after a move onto the strip: what an earlier drag left there says nothing.)
      StripPillDragProbe.target = ""
      for _ in 0..<4 where !StripPillDragProbe.target.hasPrefix("gap") || stripDrag.handedOff {
        let first = try ctx.unwrap(frame("strip.pill.\(a.id.uuidString)"), "a's pill")
        await gesture.move(to: NSPoint(x: first.minX + 8, y: first.midY), duration: 0.25)
        _ = await ctx.poll(timeout: 0.3) { StripPillDragProbe.target.hasPrefix("gap") && !stripDrag.handedOff }
      }
      try ctx.require(StripPillDragProbe.target.hasPrefix("gap"), "the pointer still moves the carried row: a slot among the pills",
                      "target '\(StripPillDragProbe.target)', page drag \(app.sidebar.tabDrag != nil)")
      await gesture.release()
      try await ctx.waitUntil("b lands before a", timeout: 3) { roots() == [b.id, a.id, c.id] }
      try await ctx.waitUntil("and the drag is over, the list gone", timeout: 3) { stripDrag.lifted == nil && app.sidebar.stripDropDown == nil }
      app.actions.removeFolder(added)
    }

    s.test("sidebar at the top, All Pages Side row: a Side page lifted in the list and let go at its own place leaves the Side page showing, not Downloads, as the column's same drag does",
           timeout: 90, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "s1", "s2"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (s1, s2) = (try t.page("s1"), try t.page("s2"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      let (showing, view) = (app.rightPanel.showing, app.rightPanel.sideViewType)
      ctx.onCleanup {
        app.rightPanel.sideViewType = view
        app.rightPanel.showing = showing
      }
      app.actions.removeFolder(t.folder)
      app.actions.toggleTabInSideView(s1)
      app.actions.toggleTabInSideView(s2)
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try ctx.require(s1.displayInSideView && s2.displayInSideView, "two pages in Side")
      app.rightPanel.sideViewType = .downloadManager
      app.rightPanel.showing = true
      try await ctx.waitUntil("Downloads is showing", timeout: 3) { app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager }
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { frame("strip.allPages.row.\(s2.id.uuidString)") != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(s2.id.uuidString)", in: w)
      let order = workspace.secondaryTabs.map(\.id)
      let at = try ctx.unwrap(frame("strip.allPages.row.\(s2.id.uuidString)"), "s2's row")
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY - 12), duration: 0.06)
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("the Side page shows in the panel, as after the column's pickup and release", timeout: 3) {
        app.rightPanel.sideViewType == .sideWebView
      }
      ctx.expect(workspace.secondaryTabs.map(\.id) == order, "Side's order as it was")
      ctx.expect(app.sidebar.stripDropDown == SidebarUIState.stripAllPagesID, "the list still open")
    }

    s.test("sidebar at the top, landing after the column's: a strip landing into a folder the column's own flight is still on its way to lands that one, and the column's end then lets go of nothing",
           timeout: 30, requires: []) { ctx in
      let sidebar = SidebarUIState()
      let f = UUID()
      // The column's flight, begun before the window showed the strip: its count held back by the folder alone.
      sidebar.dropIn = FolderDropIn(itemID: f, countBefore: 2)
      let number = StripLandings.begin(StripLanding(id: f, countBefore: 3), in: sidebar)
      ctx.expect(sidebar.dropInLandings[f] == 1, "the strip's landing beginning lands the column's, once")
      ctx.expect(sidebar.dropIn == FolderDropIn(itemID: f, countBefore: 3), "and holds its own count")
      // The column's flight comes to its end (`DragController.landDropIn` asks first).
      ctx.expect(StripLandings.landShared(into: f, in: sidebar), "the column's end finds its flight landed already")
      ctx.expect(sidebar.dropIn == FolderDropIn(itemID: f, countBefore: 3) && sidebar.dropInLandings[f] == 1,
                 "and lets go of nothing of the strip's, nor lands again")
      StripLandings.land(number, in: sidebar)
      ctx.expect(sidebar.dropIn == nil && sidebar.dropInLandings[f] == 2, "the strip's own landing lands itself")
      ctx.expect(!StripLandings.landShared(into: f, in: sidebar), "and a later flight of the column's is the column's own again")
    }

    s.test("sidebar at the top, All Pages pickup slot: a same-level release reopens a collapsed family and gathers separated selected roots as in the column",
           timeout: 90, requires: req) { ctx in
      let (driver, _) = try await ctx.shell()
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", ["b1"]), ("c", []), ("d", [])], folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (a, b, b1, c, d) = (try t.page("a"), try t.page("b"), try t.page("b1"), try t.page("c"), try t.page("d"))
      let rowID = "strip.allPages.row.\(b.id.uuidString)"
      app.actions.removeFolder(t.folder)
      ctx.onCleanup { workspace.liveState.selection = [] }

      @MainActor func roots() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil }.map(\.id) }
      for placement in [SidebarPlacement.left, .top] {
        app.sidebarPlacement = placement
        try await ctx.waitUntil("the \(placement) layout is mounted", timeout: 3) {
          app.sidebar.stripMounted == (placement == .top)
        }
        if placement == .top { app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID }
        @MainActor func row() -> NSRect? {
          placement == .top ? E2EViewFrames.frame(rowID, in: w) : driver.e2eSidebarRowFrame(tabID: b.id.uuidString)
        }
        @MainActor func dropOnPickup() async throws {
          let at = try ctx.unwrap(row(), "b's row in the \(placement) layout")
          let press = NSPoint(x: at.minX + at.width * 0.22, y: at.midY)
          let gesture = await E2EDragGesture.begin(at: press, in: w, hold: 0.03)
          await gesture.move(to: NSPoint(x: press.x + 14, y: press.y), duration: 0.05)
          let stripDrag = app.dragController.strip?.row.drag
          let session = placement == .top ? stripDrag?.carriedSession : app.sidebar.tabDrag
          try ctx.require(session?.draggedPosition?.tab === c && session?.draggedPosition?.above == true,
                          "pickup has a valid slot above c in the \(placement) layout")
          if placement == .top { try ctx.require(stripDrag?.heldInList == true, "still over the held list row") }
          await gesture.release(hold: 0.02)
        }

        b.collapseChildren = true
        try await ctx.waitUntil("b's row", timeout: 3) { row() != nil }
        try await self.windowAtRest(ctx, "row ready", in: w)
        try await ctx.waitUntilSteady("b's row", timeout: 3) { row() }
        let before = app.undoChangeCount
        try await dropOnPickup()
        ctx.expect(!b.collapseChildren && b1.parent === b, "a valid same-level drop reopens the family in the \(placement) layout")
        ctx.expectEqual(roots(), [a.id, b.id, c.id, d.id], "the family stays in place")
        ctx.expectEqual(app.undoChangeCount, before, "a drop without a placement change adds no Undo")

        workspace.liveState.selection = [b, d]
        try await self.windowAtRest(ctx, "selection ready", in: w)
        try await ctx.waitUntilSteady("b's row selected", timeout: 3) { row() }
        try await dropOnPickup()
        try await ctx.waitUntil("b and d gather above c in the \(placement) layout", timeout: 2) { roots() == [a.id, b.id, d.id, c.id] }
        ctx.expect(b1.parent === b, "b's child travels with the selection")
        ctx.expectEqual(app.undoChangeCount, before + 1, "one Undo for the selection's move")
        app.undo()
        try await ctx.waitUntil("Undo restores the separated roots", timeout: 2) { roots() == [a.id, b.id, c.id, d.id] }
        workspace.liveState.selection = []
      }
    }

    s.test("sidebar at the top, All Pages divider depth: a visible member can become a subpage in a divider saved closed",
           timeout: 60, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("loose", []), ("a", []), ("b", [])], folder: ["a", "b"])
      let (app, w, folder) = (t.app, t.w, t.folder)
      let (a, b) = (try t.page("a"), try t.page("b"))
      let divider = try ctx.unwrap(app.actions.createDivider(with: [a, b], in: folder), "divider with a and b")
      divider.isCollapsed = true
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      let rowID = "strip.allPages.row.\(b.id.uuidString)"
      try await ctx.waitUntil("b is visible in the list", timeout: 3) { E2EViewFrames.frame(rowID, in: w) != nil }
      try await waitAllPagesReady(ctx, rowID: rowID, in: w)
      let at = try ctx.unwrap(E2EViewFrames.frame(rowID, in: w), "b's row")
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.30, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.75, y: at.midY), duration: 0.08)
      try ctx.require(app.dragController.strip?.row.drag.heldInList == true, "still over the held list row")
      // The move's last events can still be queued when it returns: the depth is drawn once the app has handled
      // them, well inside the list's hold, which ends after about 0.3 s, so look for it until then, not once.
      let deeper = await ctx.poll(timeout: 0.2, interval: 0.01) {
        (E2EViewFrames.frame(rowID, in: w)?.minX ?? at.minX) > at.minX
      }
      ctx.expect(deeper, "b's held row is drawn at subpage depth", "\(E2EViewFrames.frame(rowID, in: w).map { "\($0)" } ?? "no row") from \(at)")
      try ctx.require(app.dragController.strip?.row.drag.heldInList == true, "the list still holds b's row")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("b is stored as a subpage of a", timeout: 2) { b.parent === a }
      ctx.expect(FolderLayout.divider(of: a) === divider && FolderLayout.divider(of: b) === divider, "both pages stay in their divider")
      ctx.expect(divider.isCollapsed, "the column's collapse preference stays saved")
    }

    // The line after the pinned pages and a page's subpage drawer, at both edges, light and dark.
    // The drawer's rows read and act as the column's: a subpage one column indent in behind the
    // column's dots, the column row's ✓ on the row under the pointer (a page's own row's takes its subpages with it, a
    // folder's title's its pages), each with its Undo, and no ✕.
    s.test("sidebar at the top and bottom, pinned line and subpage drawer: the line after the pinned pages reads clearly; a page's drawer starts with the page's own row, no title row above it, its subpages one column indent in behind the column's dots; every row has the column's Mark as done on hover, the page's own row's closing its subpages with it; a folder's keeps its title, with the folder's Mark as done",
           timeout: 300, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("x", []), ("y", []), ("a", ["a1", "a2", "a3"]), ("b", []), ("c", [])], folder: [])
      let (app, w) = (t.app, t.w)
      app.actions.removeFolder(t.folder)
      let (x, y, a, a1, c) = (try t.page("x"), try t.page("y"), try t.page("a"), try t.page("a1"), try t.page("c"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      /// The labels showing `text` inside the open drawer.
      @MainActor func drawerLabels(_ text: String) -> [NSTextField] {
        guard let drawer = frame("strip.drawer") else { return [] }
        return views(NSTextField.self, in: content).filter {
          let at = $0.convert($0.bounds, to: nil)
          return $0.stringValue == text && !$0.isHiddenOrHasHiddenAncestor && drawer.contains(NSPoint(x: at.midX, y: at.midY))
        }
      }
      app.actions.togglePin(x, notify: false)
      app.actions.togglePin(y, notify: false)
      app.actions.goToTab(a)
      let original = app.colorScheme
      ctx.onCleanup { app.colorScheme = original }
      for placement in [SidebarPlacement.top, .bottom] {
        let edge = placement == .top ? "top" : "bottom"
        app.sidebar.stripDropDown = nil
        app.sidebarPlacement = placement
        try await ctx.waitUntil("the strip is at the \(edge)", timeout: 3) {
          guard let strip = frame("sidebar"), let content = w.contentView else { return false }
          return abs(strip.height - ShellGeometry.stripHeight) < 1
            && (placement == .top ? strip.maxY > content.bounds.midY : strip.maxY < content.bounds.midY)
        }
        try await ctx.waitUntil("the line after the pinned pages shows", timeout: 3) {
          E2EViewFrames.visibleFrame("strip.pinnedRule", in: w) != nil
        }
        try await self.windowAtRest(ctx, "line settled", in: w)
        try await ctx.waitUntilSteady("pinnedRule", timeout: 3) { E2EViewFrames.visibleFrame("strip.pinnedRule", in: w) }
        try await PageRowStills.both(ctx, w, "line-\(edge)")
        app.sidebar.stripDropDown = a.id
        try await ctx.waitUntil("a's drawer of subpages is open", timeout: 3) {
          frame("strip.drawer") != nil && frame("strip.pill.\(a1.id.uuidString)") != nil
        }
        try await self.windowAtRest(ctx, "drawer settled", in: w)
        try await ctx.waitUntilSteady("drawer rows", timeout: 3) { [pill(a.id), pill(a1.id)] }
        // The page's own row is the drawer's top (the list's 6 pt and the row's pill inset under the panel's edge), its
        // name said once: no title row repeats it (2026-12-07).
        let drawer = try ctx.unwrap(frame("strip.drawer"), "the drawer")
        let (parent, sub) = (try ctx.unwrap(pill(a.id), "a's row"), try ctx.unwrap(pill(a1.id), "a1's row"))
        ctx.expect(abs(drawer.maxY - parent.maxY - (6 + RowSize.pillInset)) < 1, "\(edge): a's row is the drawer's top",
                   "\(drawer.maxY - parent.maxY) pt under its top edge, expected \(6 + RowSize.pillInset)")
        let named = [a, a1, try t.page("a2"), try t.page("a3")].filter { $0.titleForTabRow == a.titleForTabRow }.count
        try ctx.require(!a.titleForTabRow.isEmpty, "a has a name")
        ctx.expectEqual(drawerLabels(a.titleForTabRow).count, named, "\(edge): a's name shows on its row only (and on rows named alike)")
        // A subpage as the column lists it: the column's dots in the icon slot before its row, under its parent's
        // favicon, and its own favicon one column indent in from its parent's; the page's own row has no dots, and
        // runs to the panel's end as its subpages do (no ✕ beside it).
        @MainActor func favicon(in row: NSRect) -> NSRect? {
          views(Favicon.self, in: content).filter { !$0.isHiddenOrHasHiddenAncestor }.map { $0.convert($0.bounds, to: nil) }
            .first { row.contains(NSPoint(x: $0.midX, y: $0.midY)) }
        }
        let (parentIcon, subIcon) = (try ctx.unwrap(favicon(in: parent), "a's favicon"), try ctx.unwrap(favicon(in: sub), "a1's favicon"))
        ctx.expect(abs(subIcon.midX - parentIcon.midX - RowSize.subIndent) < 0.5, "\(edge): a1's favicon is one column indent in from a's",
                   "\(subIcon.midX - parentIcon.midX) pt")
        ctx.expect(abs(sub.minX - parent.minX - StripDrawer.subIndent) < 0.5, "\(edge): a1's row starts where a's icon slot ends",
                   "\(sub.minX - parent.minX) pt")
        let dots = views(StripSubpageDots.self, in: content).filter(\.drawnForTesting).map { $0.convert($0.bounds, to: nil) }
        ctx.expectEqual(dots.count, 3, "\(edge): each of a's three subpages has the column's dots")
        ctx.expect(dots.contains { abs($0.maxX - sub.minX) < 0.5 && abs($0.midY - sub.midY) < 0.5 && abs($0.width - RowSize.iconSlot) < 0.5
                                     && abs($0.midX - parentIcon.midX) < 1 },
                   "\(edge): a1's dots stand in the icon slot before its row, under a's favicon", "\(dots) before \(sub), a's favicon \(parentIcon)")
        ctx.expect(!dots.contains { abs($0.midY - parent.midY) < 1 }, "\(edge): a's own row has no dots")
        ctx.expect(abs(parent.maxX - sub.maxX) < 0.5 && abs(drawer.maxX - parent.maxX - 6) < 1,
                   "\(edge): the top row runs to the panel's end, no ✕ beside it", "a \(parent), a1 \(sub), drawer \(drawer)")
        try await PageRowStills.both(ctx, w, "drawer-\(edge)")
        app.actions.goToTab(a1)
        try await ctx.waitUntil("a1 selected", timeout: 3) { t.workspace.primaryTab === a1 }
        try await self.windowAtRest(ctx, "a1 selected still", in: w)
        try await PageRowStills.both(ctx, w, "drawer-sub-\(edge)")
        app.actions.goToTab(a)
        try await ctx.waitUntil("a selected", timeout: 3) { t.workspace.primaryTab === a }
        try await self.windowAtRest(ctx, "a selected still", in: w)

        // The column row's ✓ on the row under the pointer, in its box at the row's end; none at rest.
        let (a2, a3) = (try t.page("a2"), try t.page("a3"))
        @MainActor func done(_ page: BrowserTab) -> NSRect? { E2EViewFrames.visibleFrame("strip.row.done.\(page.id.uuidString)", in: w) }
        @MainActor func subs() -> [BrowserTab] { t.workspace.primaryTabs.filter { $0.parent === a && !$0.liveState.pendingDeletion } }
        ctx.expect(done(a) == nil && done(a1) == nil, "\(edge): no ✓ at rest")
        let onA2 = try ctx.unwrap(pill(a2.id), "a2's row")
        await E2EInput.hover(to: NSPoint(x: onA2.minX + 40, y: onA2.midY), in: w)
        try await ctx.waitUntil("\(edge): a2's ✓ shows under the pointer", timeout: 3) { done(a2) != nil }
        let tick = try ctx.unwrap(done(a2), "a2's ✓")
        ctx.expect(abs(tick.maxX - (onA2.maxX - Metrics.tabPadding)) < 0.5 && abs(tick.width - RowSize.iconSlot) < 0.5
                     && abs(tick.midY - onA2.midY) < 1,
                   "\(edge): the ✓ is the column's box at the row's end", "✓ \(tick) on \(onA2)")
        ctx.expect(done(a) == nil && done(a1) == nil, "\(edge): only the row under the pointer has it")
        try await PageRowStills.both(ctx, w, "drawer-done-\(edge)", prepare: {
          await E2EInput.hover(to: NSPoint(x: onA2.minX + 44, y: onA2.midY), in: w)
        })
        // Clicked, it marks that subpage done; the others stay, the drawer with them. Undo brings it back.
        let undo = app.undoChangeCount
        let at = try ctx.unwrap(done(a2), "a2's ✓")
        await E2EInput.hover(to: NSPoint(x: at.midX, y: at.midY), in: w)
        await E2EInput.click(at: NSPoint(x: at.midX, y: at.midY), in: w)
        try await ctx.waitUntil("\(edge): a2 is marked done, a1 and a3 stay in the open drawer", timeout: 3) {
          subs().map(\.id) == [a1.id, a3.id] && pill(a2.id) == nil && app.sidebar.stripDropDown == a.id
        }
        ctx.expect(app.undoChangeCount > undo, "\(edge): the ✓ leaves an Undo")
        app.undo()
        try await ctx.waitUntil("\(edge): Undo brings a2 back between a1 and a3", timeout: 3) {
          subs().map(\.id) == [a1.id, a2.id, a3.id] && pill(a2.id) != nil
        }
        try await self.windowAtRest(ctx, "a2 restored still", in: w)
        // The rows moved under a still pointer, there and back: only the row under it now is lit with its ✓ (a3's row,
        // which had come under the pointer, isn't left looking hovered).
        ctx.expect(done(a3) == nil && done(a1) == nil, "\(edge): no ✓ is left on a row the pointer is no longer on")
        // The page's own row's ✓: hovered, its subpages strike through with it; clicked, the page and its subpages go
        // (as the column's ✓ on a page with subpages), and the drawer with them. One Undo brings them all back.
        let top = try ctx.unwrap(pill(a.id), "a's row")
        await E2EInput.hover(to: NSPoint(x: top.minX + 60, y: top.midY), in: w)
        try await ctx.waitUntil("\(edge): a's ✓ shows under the pointer", timeout: 3) { done(a) != nil }
        let all = try ctx.unwrap(done(a), "a's ✓")
        await E2EInput.hover(to: NSPoint(x: all.midX, y: all.midY), in: w)
        try await ctx.waitUntil("\(edge): a's ✓ hovered previews its subpages going too", timeout: 3) { a.liveState.sidebarDonePreview }
        try await self.windowAtRest(ctx, "done preview still", in: w)
        try await PageRowStills.both(ctx, w, "drawer-done-all-\(edge)", prepare: {
          await E2EInput.hover(to: NSPoint(x: all.midX + 1, y: all.midY), in: w)
        })
        await E2EInput.click(at: NSPoint(x: all.midX, y: all.midY), in: w)
        try await ctx.waitUntil("\(edge): a and its subpages are marked done, its drawer gone", timeout: 3) {
          a.liveState.pendingDeletion && subs().isEmpty && app.sidebar.stripDropDown == nil && frame("strip.drawer") == nil
        }
        ctx.expect(!a.liveState.sidebarDonePreview, "\(edge): no preview is left on the page")
        ctx.expect(!x.liveState.pendingDeletion && !y.liveState.pendingDeletion && !c.liveState.pendingDeletion, "\(edge): the other pages stay")
        app.undo()
        try await ctx.waitUntil("\(edge): one Undo brings a and its three subpages back", timeout: 3) {
          !a.liveState.pendingDeletion && subs().map(\.id) == [a1.id, a2.id, a3.id] && pill(a.id) != nil
        }
        // Esc closes the drawer, as before (and its pill, again).
        app.sidebar.stripDropDown = a.id
        try await ctx.waitUntil("\(edge): a's drawer again", timeout: 3) { frame("strip.drawer") != nil }
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("\(edge): Esc closes a's drawer", timeout: 3) { app.sidebar.stripDropDown == nil && frame("strip.drawer") == nil }
      }
      // ☰'s list: a subpage one column indent in behind the same dots, as the column lists it.
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      @MainActor func listRow(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      try await ctx.waitUntil("☰'s list with a's subpages", timeout: 3) { listRow(a) != nil && listRow(a1) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(a.id.uuidString)", in: w)
      let (listParent, listSub) = (try ctx.unwrap(listRow(a), "a's row in ☰'s list"), try ctx.unwrap(listRow(a1), "a1's row in ☰'s list"))
      ctx.expect(abs(listSub.minX - listParent.minX - Metrics.subTabIndent) < 0.5, "☰'s list: a1 is one column indent in from a",
                 "\(listSub.minX - listParent.minX) pt")
      let listDots = views(StripSubpageDots.self, in: content).filter(\.drawnForTesting).map { $0.convert($0.bounds, to: nil) }
      ctx.expectEqual(listDots.count, 3, "☰'s list: each of a's three subpages has the column's dots")
      ctx.expect(listDots.contains { abs($0.maxX - listSub.minX) < 0.5 && abs($0.midY - listSub.midY) < 0.5 },
                 "☰'s list: a1's dots stand in the icon slot before its row", "\(listDots) before \(listSub)")
      ctx.expect(!listDots.contains { abs($0.midY - listParent.midY) < 1 }, "☰'s list: a's own row has no dots")
      try await PageRowStills.both(ctx, w, "allpages-sub")
      app.sidebar.stripDropDown = nil
      try await ctx.waitUntil("list closed", timeout: 3) { frame("strip.allPages.list") == nil }
      try await self.windowAtRest(ctx, "list closed still", in: w)
      // A folder's drawer keeps its title row (its name is on no row): the name, the pages under it; on the title row
      // under the pointer, the column folder row's ✓ (it asks first, then its pages go; one Undo).
      let folder = try ctx.unwrap(app.actions.createFolder(in: t.workspace), "folder")
      folder.name = "Launch plan"
      app.actions.move([c], into: folder)
      try await self.windowAtRest(ctx, "folder created", in: w)
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("the folder's drawer is open", timeout: 3) { frame("strip.drawer") != nil && pill(c.id) != nil }
      try await self.windowAtRest(ctx, "folder drawer still", in: w)
      try await ctx.waitUntilSteady("c row", timeout: 3) { pill(c.id) }
      let drawer = try ctx.unwrap(frame("strip.drawer"), "the folder's drawer")
      let row = try ctx.unwrap(pill(c.id), "c's row")
      ctx.expectEqual(drawerLabels("Launch plan").count, 1, "the folder's name on its title row")
      ctx.expect(abs(drawer.maxY - row.maxY - (36 + RowSize.pillInset)) < 1, "its pages start under the title row",
                 "\(drawer.maxY - row.maxY) pt under the top edge, expected \(36 + RowSize.pillInset)")
      ctx.expect(E2EViewFrames.visibleFrame("strip.drawer.done", in: w) == nil, "no ✓ on the title row at rest")
      let name = try ctx.unwrap(drawerLabels("Launch plan").first.map { $0.convert($0.bounds, to: nil) }, "the folder's name")
      await E2EInput.hover(to: NSPoint(x: name.minX + 20, y: name.midY), in: w)
      try await ctx.waitUntil("the folder's ✓ shows on the title row under the pointer", timeout: 3) {
        E2EViewFrames.visibleFrame("strip.drawer.done", in: w) != nil
      }
      let folderDone = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.drawer.done", in: w), "the folder's ✓")
      ctx.expect(abs(folderDone.midY - name.midY) < 2 && abs(folderDone.maxX - (row.maxX - Metrics.tabPadding)) < 0.5 && folderDone.minY >= row.maxY,
                 "the folder's ✓ is on the title's line, where the rows' own ✓ end", "✓ \(folderDone), name \(name), c \(row)")
      try await PageRowStills.both(ctx, w, "drawer-folder-done", prepare: {
        await E2EInput.hover(to: NSPoint(x: name.minX + 24, y: name.midY), in: w)
      })
      await E2EInput.hover(to: NSPoint(x: folderDone.midX, y: folderDone.midY), in: w)
      await E2EInput.click(at: NSPoint(x: folderDone.midX, y: folderDone.midY), in: w)
      let (driver, _) = try await ctx.shell()
      try await ctx.waitUntil("it asks first, as the column's folder ✓ does", timeout: 3) {
        driver.e2ePresentedModalIDs().contains("confirm.Mark 1 page as done?")
      }
      ctx.expect(!c.liveState.pendingDeletion, "nothing closes before the answer")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("the folder's page is marked done, the folder and its drawer gone with it", timeout: 3) {
        c.liveState.pendingDeletion && !t.workspace.folders.contains(folder) && app.sidebar.stripDropDown == nil && frame("strip.drawer") == nil
      }
      app.undo()
      try await ctx.waitUntil("one Undo brings the folder and its page back", timeout: 3) {
        !c.liveState.pendingDeletion && FolderLayout.folder(of: c) != nil
      }
      // A pair's row has a ✓ for each half, on the half under the pointer, as the column's paired row: the side half's
      // marks the side page done and leaves the main page in its row.
      let b = try t.page("b")
      try ctx.require(app.actions.attach(b, to: c), "b paired with c")
      app.sidebar.stripDropDown = try ctx.unwrap(FolderLayout.folder(of: c), "c's folder").id
      try await ctx.waitUntil("c's row in its folder's drawer, with b beside it", timeout: 3) {
        guard let drawer = frame("strip.drawer"), let row = pill(c.id) else { return false }
        return drawer.contains(NSPoint(x: row.midX, y: row.midY)) && t.workspace.attachedSide(of: c) === b
      }
      try await self.windowAtRest(ctx, "pair drawer still", in: w)
      try await ctx.waitUntilSteady("pair row", timeout: 3) { pill(c.id) }
      let pair = try ctx.unwrap(pill(c.id), "the pair's row")
      @MainActor func half(_ name: String) -> NSRect? { E2EViewFrames.visibleFrame("strip.row.\(name).\(c.id.uuidString)", in: w) }
      await E2EInput.hover(to: NSPoint(x: pair.minX + pair.width * 0.25, y: pair.midY), in: w)
      try await ctx.waitUntil("the main half's ✓ under the pointer, none on the side half", timeout: 3) {
        guard let main = half("done") else { return false }
        return half("sideDone") == nil && main.maxX <= pair.midX
      }
      await E2EInput.hover(to: NSPoint(x: pair.minX + pair.width * 0.75, y: pair.midY), in: w)
      try await ctx.waitUntil("the side half's ✓ under the pointer, none on the main half", timeout: 3) {
        guard let side = half("sideDone") else { return false }
        return half("done") == nil && side.minX >= pair.midX
      }
      try await PageRowStills.both(ctx, w, "drawer-pair-done", prepare: {
        await E2EInput.hover(to: NSPoint(x: pair.minX + pair.width * 0.75 + 1, y: pair.midY), in: w)
      })
      let sideDone = try ctx.unwrap(half("sideDone"), "the side half's ✓")
      await E2EInput.hover(to: NSPoint(x: sideDone.midX, y: sideDone.midY), in: w)
      await E2EInput.click(at: NSPoint(x: sideDone.midX, y: sideDone.midY), in: w)
      try await ctx.waitUntil("the side page is marked done, the main page stays in its row", timeout: 3) {
        b.liveState.pendingDeletion && !c.liveState.pendingDeletion && pill(c.id) != nil
      }
      app.undo()
      try await ctx.waitUntil("Undo brings the side page back", timeout: 3) { !b.liveState.pendingDeletion }
      app.sidebar.stripDropDown = nil
    }

    // A page's drawer rows drag as the column's rows do, each way with a real pointer: inside the
    // drawer, into it, and out of it to Main, the Pinned section, Side, and onto a pill as its subpage or into a folder
    // with it.
    s.test("sidebar at the top, a page's drawer rows drag as the column's: a subpage reorders in its drawer, a pill comes into it as a subpage, and its rows go out to Main, to the Pinned section, to Side, under another page as its subpage and into a folder with one",
           timeout: 240, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("pin", []), ("p", ["s1", "s2", "s3", "s4", "s5"]), ("q", []), ("r", []), ("z", []), ("side", [])],
                                      folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (pin, p, q, r, z, side) = (try t.page("pin"), try t.page("p"), try t.page("q"), try t.page("r"), try t.page("z"), try t.page("side"))
      let (s1, s2, s3, s4, s5) = (try t.page("s1"), try t.page("s2"), try t.page("s3"), try t.page("s4"), try t.page("s5"))
      let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      app.actions.togglePin(pin, notify: false)
      app.actions.toggleTabInSideView(side)
      app.actions.goToTab(q)
      ctx.onCleanup { app.sidebar.renamingFolderItemID = nil }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ page: BrowserTab) -> NSRect? { frame("strip.pill.\(page.id.uuidString)") }
      @MainActor func subs(_ of: BrowserTab) -> [UUID] { ws.tabs.filter { $0.parent === of && !$0.liveState.pendingDeletion }.map(\.id) }
      @MainActor func mainRoots() -> [UUID] { ws.primaryTabs.filter { $0.parent == nil && !$0.pinned }.map(\.id) }
      /// Where the drag stands, for a step that doesn't come.
      @MainActor func state() -> String {
        let rows = [("p", p), ("q", q), ("r", r), ("s1", s1), ("s2", s2), ("s3", s3), ("s4", s4), ("s5", s5), ("z", z)]
          .compactMap { name, page in pill(page).map { "\(name) \(NSStringFromRect($0))" } }.joined(separator: ", ")
        let carries = drag.lifted.map { "from \($0.from)" } ?? "nothing"
        let offer = drag.pageDropOffer.map { $0.pageID == q.id ? "q" : $0.pageID == r.id ? "r" : "another" } ?? "none"
        return "target \(StripPillDragProbe.target), carries \(carries), handed off \(drag.handedOff), in Pinned \(StripPillDragProbe.slotInPinned), "
          + "bar slot \(frame("strip.dropSlot").map(NSStringFromRect) ?? "-"), drawer slot \(frame("strip.drawerSlot").map(NSStringFromRect) ?? "-"), "
          + "drawer \(frame("strip.drawer").map(NSStringFromRect) ?? "-"), offer over \(offer), rows: \(rows), subs of p \(subs(p).count), "
          + "ends \(StripPillDragProbe.ends.suffix(1))"
      }
      /// Waits up to 3 s for `done`; says where the drag stands if it doesn't come.
      @MainActor func until(_ what: String, _ done: @MainActor () -> Bool) async throws {
        let ok = await ctx.poll(timeout: 3, interval: 0.02, done)
        if !ok { ctx.log("\(what): \(state())") }
        try ctx.require(ok, what)
      }
      /// p's drawer open, `page`'s row in it at rest.
      @MainActor func openDrawer(for page: BrowserTab) async throws -> NSRect {
        app.sidebar.stripDropDown = p.id
        try await ctx.waitUntil("\(page.titleForTabRow)'s row in p's drawer", timeout: 3) {
          guard let drawer = frame("strip.drawer"), let row = pill(page) else { return false }
          return drawer.contains(NSPoint(x: row.midX, y: row.midY)) && drag.lifted == nil
        }
        try await self.windowAtRest(ctx, "drawer still", in: w)
        try await ctx.waitUntilSteady("drawer row", timeout: 3) { pill(page) }
        return try ctx.unwrap(pill(page), "the row")
      }
      /// `page`'s drawer row picked up by a real press and a 12 pt pull down.
      @MainActor func lift(_ page: BrowserTab, _ name: String) async throws -> E2EDragGesture {
        let row = try await openDrawer(for: page)
        let press = NSPoint(x: row.minX + 40, y: row.midY)
        let g = await E2EDragGesture.begin(at: press, in: w)
        await g.move(to: NSPoint(x: press.x, y: press.y - 12), duration: 0.1)
        _ = await ctx.poll(timeout: 2, interval: 0.02) { drag.lifted?.entry.id == page.id }
        if drag.lifted?.entry.id != page.id {
          let under = w.contentView.flatMap { content in content.hitTest(content.superview.map { $0.convert(press, from: nil) } ?? press) }
          let hit = under.map { String(describing: type(of: $0)) } ?? "nothing"
          let carried = drag.lifted.map { $0.entry.id == p.id ? "p's own row" : "another row" } ?? "nothing"
          let drawer = frame("strip.drawer").map(NSStringFromRect) ?? "none"
          ctx.log("\(name) not lifted: carries \(carried), handed off \(drag.handedOff), the column's drag \(app.sidebar.tabDrag != nil), sidebar dragging \(app.sidebar.isDragging), under the press \(hit), row \(NSStringFromRect(row)), drawer \(drawer), ends \(StripPillDragProbe.ends.suffix(2))")
        }
        try ctx.require(drag.lifted?.entry.id == page.id, "\(name) is lifted out of its row by a 12 pt pull")
        return g
      }
      /// Held over `target`'s pill until it offers Folder and Subpage, then let go on `choice`.
      @MainActor func choose(_ choice: String, on target: BrowserTab, with g: E2EDragGesture) async throws {
        // The pills part for the carried row's slot as it comes onto the bar: aimed at the pill's middle where it lies
        // now, again once they've parted, as a hand follows it; then held still.
        for _ in 0..<4 {
          let over = try ctx.unwrap(pill(target), "the pill to hold over")
          if abs(g.position.x - over.midX) < over.width * 0.15, abs(g.position.y - over.midY) < 4 { break }
          await g.move(to: NSPoint(x: over.midX, y: over.midY), duration: 0.25)
          try await self.windowAtRest(ctx, "choose target", in: w)
          try await ctx.waitUntilSteady("target pill", timeout: 3) { pill(target) }
        }
        let held = try ctx.unwrap(pill(target), "the pill held over")
        ctx.log("held at \(NSStringFromPoint(g.position)) over \(NSStringFromRect(held))")
        await g.hover(0.3)
        try await until("held over the pill, it offers Folder and Subpage") {
          drag.pageDropOffer?.pageID == target.id && E2EViewFrames.visibleFrame("strip.dropChoice.\(choice)", in: w) != nil
        }
        let at = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.dropChoice.\(choice)", in: w), "the \(choice) choice")
        await g.move(to: NSPoint(x: at.midX, y: at.midY), duration: 0.12)
        try await ctx.waitUntil("the \(choice) choice lights", timeout: 3) {
          StripPillDragProbe.target.hasPrefix(choice == "folder" ? "folderWith" : "subpageOf")
        }
        await g.release()
        try await until("the release finishes") { drag.lifted == nil }
      }

      // 1. Inside the drawer: s3 up above s1, as a subpage still (past 55 % across the row).
      var g = try await lift(s3, "s3")
      let first = try ctx.unwrap(pill(s1), "s1's row")
      await g.move(to: NSPoint(x: first.minX + first.width * 0.7, y: first.maxY - 4), duration: 0.3)
      try await until("the slot above s1, one indent in") {
        guard let slot = frame("strip.drawerSlot"), let row = pill(s1), let top = pill(p) else { return false }
        return slot.minY >= row.maxY - 1 && slot.minX >= top.minX + StripDrawer.subIndent - 1
      }
      ctx.capture(w, "page-drawer-reorder")
      await g.release()
      try await until("s3 leads p's subpages") { subs(p) == [s3, s1, s2, s4, s5].map(\.id) }

      // 2. Into the drawer: z's pill down under s3's row, as p's subpage.
      try await self.windowAtRest(ctx, "after reorder", in: w)
      _ = try await openDrawer(for: s3)
      let zPill = try ctx.unwrap(pill(z), "z's pill")
      g = await E2EDragGesture.begin(at: NSPoint(x: zPill.minX + 20, y: zPill.midY), in: w)
      await g.move(to: NSPoint(x: zPill.minX + 34, y: zPill.midY), duration: 0.1)
      try await until("z is lifted") { drag.lifted?.entry.id == z.id }
      let under = try ctx.unwrap(pill(s3), "s3's row")
      await g.move(to: NSPoint(x: under.minX + under.width * 0.7, y: zPill.midY), duration: 0.3)
      await g.move(to: NSPoint(x: under.minX + under.width * 0.7, y: under.minY + 4), duration: 0.3)
      try await until("z's slot in the drawer") { frame("strip.drawerSlot") != nil }
      // The rows part for the slot as the pointer comes down: aimed again at s3's lower edge, where it lies now.
      try await self.windowAtRest(ctx, "drawer slot still", in: w)
      try await ctx.waitUntilSteady("s3 row", timeout: 3) { pill(s3) }
      let lower = try ctx.unwrap(pill(s3), "s3's row, the slot open")
      await g.move(to: NSPoint(x: lower.minX + lower.width * 0.7, y: lower.minY + 4), duration: 0.2)
      try await until("the slot in the drawer under s3") {
        guard let slot = frame("strip.drawerSlot"), let row = pill(s3) else { return false }
        return slot.maxY <= row.minY + 1
      }
      await g.release()
      try await until("z is p's subpage, after s3") { subs(p) == [s3, z, s1, s2, s4, s5].map(\.id) }

      // 3. Out to Main: s5 up into the gap before q, a page of its own there.
      g = try await lift(s5, "s5")
      let qPill = try ctx.unwrap(pill(q), "q's pill")
      await g.move(to: NSPoint(x: qPill.minX - 1, y: qPill.midY), duration: 0.025, hz: 20)
      try await until("the slot on the bar before q") {
        guard let slot = frame("strip.dropSlot"), let now = pill(q) else { return false }
        return slot.maxX <= now.minX + 1
      }
      ctx.capture(w, "page-drawer-to-main")
      await g.release()
      try await until("s5 is a Main page of its own right before q") {
        let roots = mainRoots()
        guard let i = roots.firstIndex(of: q.id), i > 0 else { return false }
        return roots[i - 1] == s5.id && s5.parent == nil && !s5.displayInSideView && !s5.pinned
      }

      // 4. Out to the Pinned section: s4 up into the gap between the pinned page and the divider.
      g = try await lift(s4, "s4")
      let pinPill = try ctx.unwrap(pill(pin), "the pinned page's pill")
      await g.move(to: NSPoint(x: pinPill.maxX + 1, y: pinPill.midY), duration: 0.025, hz: 20)
      try await until("the slot in the Pinned section") { frame("strip.dropSlot") != nil && StripPillDragProbe.slotInPinned }
      let pinnedSlot = try ctx.unwrap(frame("strip.dropSlot"), "the pinned slot")
      await g.move(to: NSPoint(x: pinnedSlot.midX, y: pinnedSlot.midY), duration: 0.025, hz: 20)
      await g.release()
      try await until("s4 is pinned, a page of its own") { s4.pinned && s4.parent == nil && !s4.displayInSideView }
      ctx.expect(pin.pinned, "the pinned page stays pinned")

      // 5. Out to Side: s2 up into the gap before the Side page.
      g = try await lift(s2, "s2")
      let sidePill = try ctx.unwrap(pill(side), "the Side page's pill")
      await g.move(to: NSPoint(x: sidePill.minX - 1, y: sidePill.midY), duration: 0.025, hz: 20)
      try await until("the slot before the Side page") {
        guard let slot = frame("strip.dropSlot"), let now = pill(side) else { return false }
        return slot.maxX <= now.minX + 1
      }
      await g.release()
      try await until("s2 is a Side page of its own") { s2.displayInSideView && s2.parent == nil }

      // 6. Onto a pill, Subpage: s1 held over r becomes r's subpage.
      g = try await lift(s1, "s1")
      try await choose("subpage", on: r, with: g)
      try await until("s1 is r's subpage") { s1.parent === r && subs(r) == [s1.id] }

      // 7. Onto a pill, Folder: s3 held over q makes a folder of the two.
      g = try await lift(s3, "s3")
      try await choose("folder", on: q, with: g)
      try await until("s3 and q are in one folder") { s3.folderID != nil && s3.folderID == q.folderID && s3.parent == nil }
      app.sidebar.renamingFolderItemID = nil
      ctx.expectEqual(subs(p), [z.id], "p keeps the subpage that came in")
      app.sidebar.stripDropDown = nil
    }

    // Review 11 (2026-12-07): a drawer subpage's whole line, its mark at every Text size, a pinned row's ✓ and its pin.
    addTopStripDrawerLineTests(s, requires: req)

    // One dashed outline for the place a pinned page will land, never two stacked.
    s.test("sidebar at the top, pinned place: a pinned page lifted shows one dashed outline where it will land (the only pin at home, among other pins, carried over the page); the section's own outline shows only while the place is elsewhere",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["x", "y", "a", "b"].map { ($0, []) }, folder: [])
      let (app, w) = (t.app, t.w)
      app.actions.removeFolder(t.folder)
      let (x, y, a) = (try t.page("x"), try t.page("y"), try t.page("a"))
      let content = try ctx.unwrap(w.contentView, "content")
      let root = try ctx.unwrap(content.layer, "the window's layer")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      /// Every dashed outline drawn now (`DropOutline`'s dashes, stroked, nothing round it hidden or clear), in the
      /// window's layer.
      @MainActor func outlines(in layer: CALayer) -> [CGRect] {
        guard !layer.isHidden, layer.opacity > 0.01 else { return [] }
        var found: [CGRect] = []
        if let shape = layer as? CAShapeLayer, shape.lineDashPattern?.isEmpty == false, let path = shape.path,
           (shape.strokeColor?.alpha ?? 0) > 0.01 {
          found.append(shape.convert(path.boundingBoxOfPath, to: root))
        }
        return found + (layer.sublayers ?? []).flatMap { outlines(in: $0) }
      }
      /// How many of them go round the middle of `rect` (in the window).
      @MainActor func outlines(round rect: NSRect) -> Int {
        let at = content.convert(rect, from: nil)
        return outlines(in: root).filter { $0.contains(CGPoint(x: at.midX, y: at.midY)) }.count
      }
      @MainActor func lift(_ id: UUID) async throws -> E2EDragGesture {
        let home = try ctx.unwrap(pill(id), "the pinned pill")
        StripPillDragProbe.slotInPinned = false
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: home.midX - 5, y: home.midY), in: w)
        await gesture.move(to: NSPoint(x: home.midX + 7, y: home.midY), duration: 0.1)
        try await ctx.waitUntil("lifted, its slot at home in the Pinned section", timeout: 3) {
          frame("strip.draggedPill") != nil && frame("strip.dropSlot") != nil && StripPillDragProbe.slotInPinned
        }
        try await self.windowAtRest(ctx, "pinned lift still", in: w)
        try await ctx.waitUntilSteady("dropSlot", timeout: 3) { frame("strip.dropSlot") }
        return gesture
      }

      // (A favorite in the well: with none, a lifted page opens the Favorite tile at the row's start and the row slides
      // along under the hand.)
      var favorites: [BrowserTab] = []
      ctx.onCleanup { for tab in favorites where tab.isFavorite { app.library.removeFavorite(tab) } }
      if app.library.favorites(for: t.workspace).isEmpty,
         let tab = app.actions.addFavorite(url: try ctx.fixture("/nav/b.html"), title: "Kept", open: false) {
        favorites.append(tab)
        try await ctx.waitUntil("the favorite's tile", timeout: 3) { frame("strip.favorite.\(tab.id.uuidString)") != nil }
      }

      // 1. The only pin, lifted at home: its slot's outline, and no second one of the section's round it.
      app.actions.togglePin(x, notify: false)
      try await ctx.waitUntil("x is pinned, the line after it", timeout: 3) { E2EViewFrames.visibleFrame("strip.pinnedRule", in: w) != nil }
      try await self.windowAtRest(ctx, "x pinned", in: w)
      try await ctx.waitUntilSteady("x pill", timeout: 3) { pill(x.id) }
      let one = try await lift(x.id)
      // (Carried a little under where it was pressed, still on its place, so the place's top shows clear of the carried
      // pill.)
      let under = one.position.y - 10
      try await PageRowStills.both(ctx, w, "pinned-place", prepare: {
        await one.move(to: NSPoint(x: one.position.x, y: under + (one.position.y == under ? 1 : 0)), duration: 0.05)
        try await self.windowAtRest(ctx, "pinned-place", in: w)
      })
      ctx.expect(StripPillDragProbe.slotInPinned && app.sidebar.tabDrag == nil, "still the strip's drag, its place at home in the Pinned section")
      ctx.expectEqual(outlines(round: try ctx.unwrap(frame("strip.dropSlot"), "the slot")), 1, "the only pin lifted at home: one dashed outline at its place")
      await one.release()
      try await ctx.waitUntil("one drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
      try await self.windowAtRest(ctx, "after one release", in: w)
      ctx.expect(x.pinned, "let go at home, x is still pinned")

      // 2. Among other pins: at home, then past y, still one.
      app.actions.togglePin(y, notify: false)
      try await self.windowAtRest(ctx, "y pinned", in: w)
      try await ctx.waitUntilSteady("x and y pills", timeout: 3) { [pill(x.id), pill(y.id)] }
      let many = try await lift(x.id)
      ctx.expectEqual(outlines(round: try ctx.unwrap(frame("strip.dropSlot"), "the slot")), 1, "lifted at home beside another pin: one dashed outline at its place")
      for _ in 0..<3 {
        guard let other = pill(y.id), let slot = frame("strip.dropSlot"), slot.minX < other.minX else { break }
        await many.move(to: NSPoint(x: other.maxX + 1, y: other.midY), duration: 0.025, hz: 20)
        _ = await ctx.poll(timeout: 0.4) {
          guard let other = pill(y.id), let slot = frame("strip.dropSlot") else { return false }
          return slot.minX > other.minX && StripPillDragProbe.slotInPinned
        }
      }
      try await ctx.waitUntil("the slot past y, in the Pinned section still", timeout: 3) {
        guard let other = pill(y.id), let slot = frame("strip.dropSlot") else { return false }
        return slot.minX > other.minX && StripPillDragProbe.slotInPinned
      }
      try await self.windowAtRest(ctx, "slot past y", in: w)
      ctx.expectEqual(outlines(round: try ctx.unwrap(frame("strip.dropSlot"), "the slot")), 1, "moved among the pins: one dashed outline at its place")

      // 3. Its place in Main: the slot's outline there, and the section's own round the pin left in it (it takes the
      // page still), one each.
      for _ in 0..<4 where StripPillDragProbe.slotInPinned {
        guard let first = pill(a.id) else { break }
        await many.move(to: NSPoint(x: first.minX - 1, y: first.midY), duration: 0.025, hz: 20)
        _ = await ctx.poll(timeout: 0.4) { !StripPillDragProbe.slotInPinned }
      }
      try await ctx.waitUntil("the slot in Main", timeout: 3) { frame("strip.dropSlot") != nil && !StripPillDragProbe.slotInPinned }
      try await self.windowAtRest(ctx, "slot in Main", in: w)
      ctx.expectEqual(outlines(round: try ctx.unwrap(frame("strip.dropSlot"), "the slot")), 1, "its place in Main: one dashed outline there")
      ctx.expectEqual(outlines(round: try ctx.unwrap(pill(y.id), "y's pill")), 1, "and the Pinned section's outline round the pin left in it")

      // 4. Back before y, then carried over the page: its place keeps its room there, with one outline at most.
      for _ in 0..<4 where !StripPillDragProbe.slotInPinned {
        guard let other = pill(y.id) else { break }
        await many.move(to: NSPoint(x: other.minX - 1, y: other.midY), duration: 0.025, hz: 20)
        _ = await ctx.poll(timeout: 0.4) { StripPillDragProbe.slotInPinned }
      }
      try await ctx.waitUntil("the slot in the Pinned section again", timeout: 3) { frame("strip.dropSlot") != nil && StripPillDragProbe.slotInPinned }
      ctx.expectEqual(outlines(round: try ctx.unwrap(frame("strip.dropSlot"), "the slot")), 1, "back among the pins: one dashed outline at its place")
      let place = try ctx.unwrap(frame("strip.dropSlot"), "the slot")
      await many.move(to: NSPoint(x: many.position.x, y: many.position.y - 120), duration: 0.4)
      try await ctx.waitUntil("the page drag carries x over the page", timeout: 3) { app.sidebar.tabDrag != nil }
      try await self.windowAtRest(ctx, "over page outlines", in: w)
      let kept = frame("strip.dropSlot") ?? place
      ctx.log("carried over the page: slot \(frame("strip.dropSlot").map(NSStringFromRect) ?? "-"), \(outlines(round: kept)) outline(s) at its place")
      ctx.expect(outlines(round: kept) <= 1, "carried over the page: never two dashed outlines at its place", "\(outlines(round: kept))")
      await many.move(to: NSPoint(x: place.midX, y: place.midY), duration: 0.4)
      try await ctx.waitUntil("returned to strip", timeout: 3) { app.sidebar.tabDrag == nil }
      await many.release()
      try await ctx.waitUntil("many drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
    }

    // Review 6 (2026-12-07): ☰'s list while a row is held at its own place.
    s.test("sidebar at the top, All Pages held row, review 6: a page that comes in under the held row doesn't take it as its subpage; a row lifted by its lower edge keeps its place a few points on; the other selected pages dim with it, the carried row rides at the height it was pressed, and a folder's subpage shows one indent in",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("x", []), ("f", ["f1"])], folder: ["f"])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      let (a, b, c, x, f, f1) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("x"), try t.page("f"), try t.page("f1"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func rowView(_ page: BrowserTab) -> NSView? { E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview }
      @MainActor func listShown() -> Bool {
        app.sidebar.stripDropDown == SidebarUIState.stripAllPagesID && views(StripListPanel.self, in: content).first?.alphaValue == 1
      }
      let selection = workspace.liveState.selection
      ctx.onCleanup { workspace.liveState.selection = selection }
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil && row(f1) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)

      // 1. A folder's subpage one indent in on the folder's card, as a subpage outside it.
      let (parentRow, childRow) = (try ctx.unwrap(row(f), "f's row"), try ctx.unwrap(row(f1), "f1's row"))
      ctx.expect(abs(childRow.minX - parentRow.minX - Metrics.subTabIndent) < 0.5, "a folder's subpage shows one indent in from its parent",
                 "\(childRow.minX - parentRow.minX) pt")

      // 2. b lifted by its lower edge and carried 9 pt further down within the moment: still at its own place (the
      // column's band is round the pickup, not the row's middle).
      var at = try ctx.unwrap(row(b), "b's row")
      var gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.2, y: at.minY + 2), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.2 + 12, y: at.minY + 2), duration: 0.05)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.2 + 12, y: at.minY - 7), duration: 0.04)
      ctx.expect(frame("strip.allPages.carried") != nil && frame("strip.draggedPill") == nil && listShown(),
                 "lifted 2 pt above its lower edge and carried 9 pt down, the row is still at its own place")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("held row released", timeout: 3) { frame("strip.allPages.carried") == nil }
      try await self.windowAtRest(ctx, "list settled", in: w)
      ctx.expect(workspace.primaryTabs.filter { $0.parent == nil && FolderLayout.folder(of: $0) == nil }.map(\.id) == [a.id, b.id, c.id, x.id],
                 "let go there, nothing moved")

      // 3. a and b selected, a lifted near its row's top: b dims with it, and the carried row rides at the height it was
      // pressed (the strip's row carries it so).
      workspace.liveState.selection = [a, b]
      try await self.windowAtRest(ctx, "selection settled", in: w)
      _ = try await ctx.waitUntilSteady("a row steady", timeout: 3) { row(a) }
      at = try ctx.unwrap(row(a), "a's row")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.2, y: at.maxY - 4), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.2 + 12, y: at.maxY - 4), duration: 0.05)
      let carried = frame("strip.allPages.carried")
      ctx.expect(rowView(b)?.alphaValue == 0.5 && rowView(a)?.alphaValue == 0.5, "the other selected page dims with the lifted one",
                 "a \(rowView(a)?.alphaValue ?? -1), b \(rowView(b)?.alphaValue ?? -1)")
      ctx.expect(carried.map { abs($0.maxY - (gesture.position.y + 4)) < 2 } == true, "the carried row rides 4 pt under its top, as it was pressed",
                 "carried \(carried.map(NSStringFromRect) ?? "-"), pointer \(NSStringFromPoint(gesture.position))")
      await gesture.release(hold: 0.02)
      _ = await ctx.poll(timeout: 3) { frame("strip.allPages.carried") == nil && rowView(b)?.alphaValue == 1 }
      try await self.windowAtRest(ctx, "list settled", in: w)
      ctx.expect(rowView(b)?.alphaValue == 1, "let go, b's row is as it was")
      workspace.liveState.selection = []
      try await self.windowAtRest(ctx, "selection cleared", in: w)

      // 4. b held at its place, one indent in (a's subpage), as x comes in between b and c: let go, b is a's subpage, not
      // the subpage of the page that came in under it.
      try ctx.require(workspace.primaryTabs.filter { $0.parent == nil && FolderLayout.folder(of: $0) == nil }.map(\.id) == [a.id, b.id, c.id, x.id]
                        && b.parent == nil, "a, b, c, x")
      at = try ctx.unwrap(row(b), "b's row")
      let holds = StripFeedbackProbe.listHolds
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.66, y: at.midY), duration: 0.06)
      app.actions.moveTab(x, relativeTo: c, isAbove: true)
      ctx.expect(StripFeedbackProbe.listHolds == holds + 1 && frame("strip.draggedPill") == nil, "b is held at its own place as x comes in under it")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("b is a subpage", timeout: 3) { b.parent != nil }
      ctx.expect(b.parent === a && x.parent == nil, "b is a's subpage, not x's", "b's parent \(b.parent?.id.uuidString.prefix(4) ?? "-")")
      app.sidebar.stripDropDown = nil
    }

    s.test("sidebar at the top, All Pages clipped row, review 6: a row the list's edge cuts has no place past that edge: carried there, the list gives way",
           timeout: 120, requires: req) { ctx in
      let names = (0..<18).map { "p\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
      let (app, w) = (t.app, t.w)
      app.actions.removeFolder(t.folder)
      let pages = try names.map { try t.page($0) }
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      try await waitPagesLoaded(ctx, in: t.workspace, window: w)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { frame("strip.allPages.list") != nil && row(pages[0]) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(pages[0].id.uuidString)", in: w)
      let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")
      let panel = try ctx.unwrap(views(StripListPanel.self, in: content).first, "the list's panel")
      let scroll = try ctx.unwrap(views(NSScrollView.self, in: panel).first, "the list's scroll")
      // The first row reaching past the list's lower edge (its whole frame, cut or not), scrolled so 6 pt of it show.
      @MainActor func whole(_ page: BrowserTab) -> NSRect? {
        E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview.map { $0.convert($0.bounds, to: nil) }
      }
      let cut = try ctx.unwrap(pages.first { page in whole(page).map { $0.minY < list.minY - 1 } == true },
                               "a row reaching past the list's lower edge")
      let showing = try ctx.unwrap(whole(cut), "its row").maxY - list.minY
      var origin = scroll.contentView.bounds.origin
      origin.y += 6 - showing
      scroll.contentView.scroll(to: origin)
      scroll.reflectScrolledClipView(scroll.contentView)
      _ = try await ctx.waitUntilSteady("cut row steady", timeout: 3) { whole(cut) }
      let at = try ctx.unwrap(whole(cut), "the cut row")
      try ctx.require(abs(at.maxY - list.minY - 6) < 1.5, "6 pt of the row show", "\(at.maxY - list.minY) pt")
      // Lifted on what shows of it, then carried 8 pt down: past the list's edge, still within half a row of the pickup.
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: list.minY + 3), in: w, hold: 0.03)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 12, y: list.minY + 3), duration: 0.05)
      ctx.expect(frame("strip.allPages.carried") != nil, "lifted on what shows of it, the row is held at its place")
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 12, y: list.minY - 5), duration: 0.04)
      _ = await ctx.poll(timeout: 0.5) { frame("strip.allPages.carried") == nil }
      ctx.expect(frame("strip.allPages.carried") == nil, "carried past the list's edge, the row has left its place: the list gives way",
                 "carried \(frame("strip.allPages.carried").map(NSStringFromRect) ?? "-")")
      // Back onto its own pill on the strip (or where it is), and let go.
      if let home = frame("strip.pill.\(cut.id.uuidString)") { await gesture.move(to: NSPoint(x: home.midX, y: home.midY), duration: 0.3) }
      await gesture.release()
      try await ctx.waitUntil("drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
      app.sidebar.stripDropDown = nil
    }

    s.test("sidebar at the top, All Pages to Main, review 6: a pinned page lifted in the list and let go straight on Main's drop area, with no move seen outside it, is unpinned",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["p1", "p2", "s"].map { ($0, []) }, folder: [])
      let (app, w) = (t.app, t.w)
      app.actions.removeFolder(t.folder)
      let (p1, p2, side) = (try t.page("p1"), try t.page("p2"), try t.page("s"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func up(at point: NSPoint) {
        if let event = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, pressure: 0) { E2EInput.dispatch(event) }
      }
      var favorites: [BrowserTab] = []
      ctx.onCleanup { for tab in favorites where tab.isFavorite { app.library.removeFavorite(tab) } }
      if app.library.favorites(for: t.workspace).isEmpty,
         let tab = app.actions.addFavorite(url: try ctx.fixture("/nav/b.html"), title: "Kept", open: false) { favorites.append(tab) }
      app.actions.togglePin(p1, notify: false)
      app.actions.togglePin(p2, notify: false)
      app.actions.toggleTabInSideView(side)
      try await waitPagesLoaded(ctx, in: t.workspace, window: w)
      try ctx.require(p1.pinned && p2.pinned && side.displayInSideView, "p1 and p2 pinned, s in Side")
      var proved = false
      for attempt in 0..<4 where !proved {
        if !p1.pinned { app.actions.togglePin(p1, notify: false) }
        app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        try await ctx.waitUntil("☰'s list", timeout: 3) { row(p1) != nil }
        try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(p1.id.uuidString)", in: w)
        let at = try ctx.unwrap(row(p1), "p1's row")
        let began = CACurrentMediaTime()
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.02)
        await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 12, y: at.midY), duration: 0.04)
        // Main's drop area lays out as the page is lifted (nothing of Main's is left under the line).
        var cell: NSRect?
        if await ctx.poll(timeout: max(0.01, 0.24 - (CACurrentMediaTime() - began)), interval: 0.01,
                          { frame("strip.main.cell") != nil }) {
          cell = frame("strip.main.cell")
        }
        let within = CACurrentMediaTime() - began
        if let cell, within < 0.26 {
          // The release alone, on the cell's middle: no move was seen between the list and the cell.
          up(at: NSPoint(x: cell.midX, y: cell.midY))
          _ = await ctx.poll(timeout: 2) { !p1.pinned && !p1.displayInSideView }
          try await self.windowAtRest(ctx, "drop settled", in: w)
          proved = true
          ctx.log("attempt \(attempt): let go on Main's drop area \(Int(within * 1000)) ms after the press")
          ctx.expect(!p1.pinned && !p1.displayInSideView, "let go straight on Main's drop area, p1 is unpinned, in Main")
        } else {
          ctx.log("attempt \(attempt): too late for the moment (\(Int(within * 1000)) ms, cell \(cell != nil))")
        }
        await gesture.release()
        try await ctx.waitUntil("drag ended", timeout: 3) { frame("strip.draggedPill") == nil && frame("strip.allPages.carried") == nil }
        app.sidebar.stripDropDown = nil
        try await ctx.waitUntil("list closed", timeout: 3) { frame("strip.allPages.list") == nil }
      }
      try ctx.require(proved, "one release came within the pickup's moment")
    }

    s.test("sidebar at the top, All Pages and Esc, review 6: Esc while a row is still held at its place closes the list and the drag goes on: its place on the strip shows before it's let go, and it lands there",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (a, b, c, d) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      var favorites: [BrowserTab] = []
      ctx.onCleanup { for tab in favorites where tab.isFavorite { app.library.removeFavorite(tab) } }
      if app.library.favorites(for: workspace).isEmpty,
         let tab = app.actions.addFavorite(url: try ctx.fixture("/nav/b.html"), title: "Kept", open: false) { favorites.append(tab) }
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      var proved = false
      for attempt in 0..<4 where !proved {
        try ctx.require(workspace.primaryTabs.map(\.id) == [a.id, b.id, c.id, d.id], "a, b, c, d")
        app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        try await ctx.waitUntil("☰'s list", timeout: 3) { row(c) != nil }
        try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(c.id.uuidString)", in: w)
        let at = try ctx.unwrap(row(c), "c's row")
        StripPillDragProbe.target = ""
        let began = CACurrentMediaTime()
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.02)
        await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 12, y: at.midY), duration: 0.04)
        let held = frame("strip.allPages.carried") != nil
        await E2EInput.press(.escape, in: w)
        let within = CACurrentMediaTime() - began
        guard held, within < 0.27 else {
          ctx.log("attempt \(attempt): Esc came too late for the moment (\(Int(within * 1000)) ms, held \(held))")
          await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), duration: 0.1)
          await gesture.release()
          try await ctx.waitUntil("drag ended", timeout: 3) { frame("strip.draggedPill") == nil && frame("strip.allPages.carried") == nil }
          app.sidebar.stripDropDown = nil
          try await ctx.waitUntil("list closed", timeout: 3) { frame("strip.allPages.list") == nil }
          continue
        }
        proved = true
        ctx.log("attempt \(attempt): Esc \(Int(within * 1000)) ms after the press, the row still at its place")
        ctx.expect(app.sidebar.stripDropDown == nil, "Esc closes the list")
        // On toward the strip: b's pill's near end, c's place before it.
        for _ in 0..<5 where !(StripPillDragProbe.target.hasPrefix("gap") && frame("strip.dropSlot") != nil) {
          guard let target = pill(b.id) else { break }
          await gesture.move(to: NSPoint(x: target.minX + 5, y: target.midY), duration: 0.2)
          _ = await ctx.poll(timeout: 0.4) { StripPillDragProbe.target.hasPrefix("gap") && frame("strip.dropSlot") != nil }
        }
        ctx.expect(StripPillDragProbe.target.hasPrefix("gap") && frame("strip.dropSlot") != nil && frame("strip.draggedPill") != nil,
                   "carried on after Esc, its place on the strip shows before it's let go",
                   "target '\(StripPillDragProbe.target)', slot \(frame("strip.dropSlot").map(NSStringFromRect) ?? "-"), carried \(frame("strip.draggedPill").map(NSStringFromRect) ?? "-")")
        await gesture.release()
        try await ctx.waitUntil("c lands before b", timeout: 3) { workspace.primaryTabs.map(\.id) == [a.id, c.id, b.id, d.id] }
        _ = await ctx.poll(timeout: 3) { !StripFeedbackProbe.closedHand && frame("strip.draggedPill") == nil }
        ctx.expect(!StripFeedbackProbe.closedHand && frame("strip.draggedPill") == nil, "the closed hand and the carried pill are gone")
      }
      try ctx.require(proved, "one Esc came within the pickup's moment")
    }

    s.test("sidebar at the top, All Pages in Agents, review 6: a thread's page held at its place in the list and let go in the gutter stays in its thread, and takes no depth there",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      let thread = AgentThread(title: "Review six", sourceWorkspaceID: workspace.id, sourceProfileID: BrowserProfile.personalID, surface: .panel)
      ctx.onCleanup {
        app.sidebar.stripDropDown = nil
        app.actions.goToWorkspace(workspace)
        app.actions.deleteAgentThread(thread.id)
      }
      guard app.actions.openAgentThread(thread) != nil,
            let one = app.actions.openInAgentThread(try ctx.fixture("/nav/a.html"), thread: thread.id),
            let two = app.actions.openInAgentThread(try ctx.fixture("/nav/b.html"), thread: thread.id) else {
        try ctx.skip("no Agents thread with pages could be made here")
      }
      let hub = app.actions.ensureAgents()
      let oldPillID = t.workspace.tabs.first.map { "strip.pill.\($0.id.uuidString)" }
      app.actions.goToWorkspace(hub)
      try await ctx.waitUntil("Agents workspace current", timeout: 3) {
        app.currentWorkspace === hub && oldPillID.map { frame($0) == nil } ?? true
      }
      try await waitPagesLoaded(ctx, in: hub, window: w)
      let folder = try ctx.unwrap(FolderLayout.folder(of: two), "the thread's folder")
      try ctx.require(FolderLayout.folder(of: one) === folder && hub.isAgents, "both pages in the thread, in Agents")
      let order = FolderLayout.pages(in: folder).map(\.id)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list with the thread's pages", timeout: 3) { row(one) != nil && row(two) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(two.id.uuidString)", in: w)
      let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")

      // 1. Into the gutter and let go within the moment: still in its thread, in its place.
      var holds = StripFeedbackProbe.listHolds
      var at = try ctx.unwrap(row(two), "the page's row")
      var gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + 40, y: at.midY), in: w, hold: 0.02)
      await gesture.move(to: NSPoint(x: list.minX + 12, y: at.midY), duration: 0.06)
      ctx.expect(StripFeedbackProbe.listHolds == holds + 1 && frame("strip.draggedPill") == nil, "the page is held at its own place, in the gutter")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("held row released", timeout: 3) { frame("strip.allPages.carried") == nil }
      try await self.windowAtRest(ctx, "list settled", in: w)
      ctx.expect(FolderLayout.folder(of: two) === folder && FolderLayout.pages(in: folder).map(\.id) == order,
                 "let go in the gutter, the page is still in its thread, in its place")

      // 2. Past the row's middle and let go: no subpage in a thread.
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(two.id.uuidString)", in: w)
      holds = StripFeedbackProbe.listHolds
      at = try ctx.unwrap(row(two), "the page's row")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.02)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.8, y: at.midY), duration: 0.06)
      ctx.expect(StripFeedbackProbe.listHolds == holds + 1, "held at its own place again")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("held row released", timeout: 3) { frame("strip.allPages.carried") == nil }
      try await self.windowAtRest(ctx, "list settled", in: w)
      ctx.expect(two.parent == nil && FolderLayout.folder(of: two) === folder && FolderLayout.pages(in: folder).map(\.id) == order,
                 "let go past its middle, the page is no subpage: flat in its thread, as it was")
    }

    s.test("sidebar at the top, landing over the column's flight, review 6: a strip landing begun while the column's preview is still flying into the folder ends that preview at once",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d"].map { ($0, []) }, folder: ["d"])
      let (app, w, folder) = (t.app, t.w, t.folder)
      let (a, b) = (try t.page("a"), try t.page("b"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      @MainActor func columnRow(_ page: BrowserTab) -> NSRect? {
        func find(_ view: NSView) -> NSView? {
          if view.accessibilityIdentifier() == "tabRow.\(page.id.uuidString)", !view.isHiddenOrHasHiddenAncestor { return view }
          for sub in view.subviews { if let found = find(sub) { return found } }
          return nil
        }
        return find(content).map { $0.convert($0.bounds, to: nil) }
      }
      let factor = Motion.developerFactor
      ctx.onCleanup { Motion.developerFactor = factor }
      app.sidebar.renamingFolderItemID = nil
      folder.isCollapsed = true
      // The column, and a's row dragged into the closed folder there, slowly: its preview flies into the folder's icon.
      app.sidebarPlacement = .left
      try await ctx.waitUntil("the column with a's row and the folder's", timeout: 5) {
        columnRow(a) != nil && frame("folderRow.\(folder.id.uuidString)") != nil
      }
      try await self.windowAtRest(ctx, "column settled", in: w)
      _ = try await ctx.waitUntilSteady("a row steady", timeout: 3) { columnRow(a) }
      let from = try ctx.unwrap(columnRow(a), "a's row in the column")
      let gulps = FolderGulpCounters.gulps
      let column = await E2EDragGesture.begin(at: NSPoint(x: from.minX + from.width * 0.6, y: from.midY), in: w)
      await column.move(to: NSPoint(x: from.minX + from.width * 0.6 - 16, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("a's row is dragged in the column", timeout: 3) { app.sidebar.tabDrag != nil }
      // (The rows move as the drag begins: the folder's row is read again at each step, until it takes the page.)
      for _ in 0..<8 where app.sidebar.tabDrag?.folderTarget !== folder {
        guard let into = frame("folderRow.\(folder.id.uuidString)") else { break }
        await column.move(to: NSPoint(x: into.midX, y: into.midY), duration: 0.2)
        await column.hover(0.3)
      }
      try ctx.require(app.sidebar.tabDrag?.folderTarget === folder, "the closed folder's row takes a")
      Motion.developerFactor = 20
      let flight = Motion.duration(FolderDropIn.gulpDuration)
      await column.release()
      try await ctx.waitUntil("a is in the folder", timeout: 3) { FolderLayout.folder(of: a) === folder }
      try await ctx.waitUntil("the column's preview flies into the folder's icon", timeout: 3) { FolderGulpCounters.gulps == gulps + 1 }
      let flying = CACurrentMediaTime()
      Motion.developerFactor = factor
      // The strip, in the same window, and b's pill let go on the folder's while that preview is still on its way.
      app.sidebarPlacement = .top
      try await ctx.waitUntil("the strip with b's pill and the folder's", timeout: 3) { pill(b.id) != nil && pill(folder.id) != nil }
      _ = try await ctx.waitUntilSteady("b pill steady", timeout: 3) { pill(b.id) }
      let lift = try ctx.unwrap(pill(b.id), "b's pill")
      let strip = await E2EDragGesture.begin(at: NSPoint(x: lift.minX + 20, y: lift.midY), in: w)
      await strip.move(to: NSPoint(x: lift.minX + 34, y: lift.midY), duration: 0.08)
      StripPillDragProbe.target = ""
      for _ in 0..<3 where !StripPillDragProbe.target.hasPrefix("folder") {
        guard let target = pill(folder.id) else { break }
        await strip.move(to: NSPoint(x: target.midX, y: target.midY), duration: 0.15)
        _ = await ctx.poll(timeout: 0.15) { StripPillDragProbe.target.hasPrefix("folder") }
      }
      try ctx.require(StripPillDragProbe.target.hasPrefix("folder"), "the folder's pill takes b", "target '\(StripPillDragProbe.target)'")
      let before = CACurrentMediaTime()
      try ctx.require(before - flying < flight * 0.6 && FolderGulpCounters.ended < flying,
                      "the column's preview is still on its way as b is let go",
                      "\(before - flying) s of \(flight) s, ended \(FolderGulpCounters.ended - flying)")
      await strip.release()
      try await ctx.waitUntil("b is in the folder", timeout: 3) { FolderLayout.folder(of: b) === folder }
      _ = await ctx.poll(timeout: 1) { FolderGulpCounters.ended >= before }
      ctx.expect(FolderGulpCounters.ended >= before && FolderGulpCounters.ended - flying < flight * 0.8,
                 "the strip's landing beginning ends the column's preview: in and gone at once",
                 "ended \(FolderGulpCounters.ended - flying) s after it began, of \(flight) s")
    }

    // Review 7 (2026-12-07).
    s.test("sidebar at the top, All Pages held row, review 7: two selected pages held as a subpage, the selection shrunk and a page come in under them, land under the page above, not the one that came in; a folder's page held in the gutter shows at the folder's end, under the page that was below it",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "d", "c", "x", "m", "n"].map { ($0, []) }, folder: ["m", "n"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, b, d, c, x, m, n) = (try t.page("a"), try t.page("b"), try t.page("d"), try t.page("c"), try t.page("x"), try t.page("m"), try t.page("n"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func rowView(_ page: BrowserTab) -> NSView? { E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview }
      let selection = workspace.liveState.selection
      ctx.onCleanup { workspace.liveState.selection = selection }
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil && row(n) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")

      // 1. m held in its folder's gutter: it shows at the folder's end, under n, where it will land.
      try ctx.require(FolderLayout.pages(in: folder).map(\.id) == [m.id, n.id], "m then n in the folder")
      var at = try ctx.unwrap(row(m), "m's row")
      var holds = StripFeedbackProbe.listHolds
      var gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + 40, y: at.midY), in: w, hold: 0.02)
      await gesture.move(to: NSPoint(x: list.minX + 12, y: at.midY), duration: 0.06)
      let (held, below) = (rowView(m)?.frame, rowView(n)?.frame)
      ctx.expect(StripFeedbackProbe.listHolds == holds + 1 && frame("strip.draggedPill") == nil, "m is held at its own place, in the gutter")
      ctx.expect(held != nil && below != nil && held!.minY > below!.minY, "held in the gutter, m shows under n, at the folder's end",
                 "m \(held.map(NSStringFromRect) ?? "-"), n \(below.map(NSStringFromRect) ?? "-")")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("m is out of the folder", timeout: 3) { FolderLayout.folder(of: m) == nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)

      // 2. b and d selected, b held one indent in; the selection shrinks to b and x comes in between d and c: let go, both
      // are a's subpages (the page above them), not x's.
      workspace.liveState.selection = [b, d]
      try await self.windowAtRest(ctx, "selection settled", in: w)
      _ = try await ctx.waitUntilSteady("b row steady", timeout: 3) { row(b) }
      at = try ctx.unwrap(row(b), "b's row")
      holds = StripFeedbackProbe.listHolds
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.02)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.66, y: at.midY), duration: 0.06)
      workspace.liveState.selection = [b]
      app.actions.moveTab(x, relativeTo: c, isAbove: true)
      ctx.expect(StripFeedbackProbe.listHolds == holds + 1 && frame("strip.draggedPill") == nil, "b is held at its own place as x comes in")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("b is a subpage", timeout: 3) { b.parent != nil }
      ctx.expect(b.parent === a && d.parent === a && x.parent == nil, "b and d are a's subpages, not x's",
                 "b under \(b.parent?.id.uuidString.prefix(4) ?? "-"), d under \(d.parent?.id.uuidString.prefix(4) ?? "-"), a \(a.id.uuidString.prefix(4)), x \(x.id.uuidString.prefix(4))")
      app.sidebar.stripDropDown = nil
    }

    s.test("sidebar at the top, All Pages clipped row, review 7: a row cut by the list's lower or upper edge, lifted on what shows of it and carried 25 pt into the list, has left its place",
           timeout: 150, requires: req) { ctx in
      let names = (0..<22).map { "p\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
      let (app, w) = (t.app, t.w)
      app.actions.removeFolder(t.folder)
      let pages = try names.map { try t.page($0) }
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func whole(_ page: BrowserTab) -> NSRect? {
        E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview.map { $0.convert($0.bounds, to: nil) }
      }
      try await waitPagesLoaded(ctx, in: t.workspace, window: w)
      for lower in [true, false] {
        let edge = lower ? "lower" : "upper"
        app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        try await ctx.waitUntil("☰'s list", timeout: 3) { frame("strip.allPages.list") != nil && whole(pages[0]) != nil }
        try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(pages[0].id.uuidString)", in: w)
        let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")
        let panel = try ctx.unwrap(views(StripListPanel.self, in: content).first { $0.alphaValue == 1 }, "the list's panel")
        let scroll = try ctx.unwrap(views(NSScrollView.self, in: panel).first, "the list's scroll")
        var origin = scroll.contentView.bounds.origin
        if !lower {
          origin.y = 100
          scroll.contentView.scroll(to: origin)
          scroll.reflectScrolledClipView(scroll.contentView)
          _ = try await ctx.waitUntilSteady("scrolled list steady", timeout: 3) { whole(pages[0]) }
        }
        // The row reaching past that edge, scrolled so 6 pt of it show.
        let cut = try ctx.unwrap(lower ? pages.first { whole($0).map { $0.minY < list.minY - 1 } == true }
                                   : pages.last { whole($0).map { $0.maxY > list.maxY + 1 } == true }, "a row reaching past the \(edge) edge")
        let rect = try ctx.unwrap(whole(cut), "its row")
        let showing = lower ? rect.maxY - list.minY : list.maxY - rect.minY
        origin = scroll.contentView.bounds.origin
        origin.y += lower ? 6 - showing : showing - 6
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        _ = try await ctx.waitUntilSteady("cut row steady", timeout: 3) { whole(cut) }
        let at = try ctx.unwrap(whole(cut), "the cut row")
        let shows = lower ? at.maxY - list.minY : list.maxY - at.minY
        try ctx.require(abs(shows - 6) < 1.5, "6 pt of the row show at the \(edge) edge", "\(shows) pt")
        let y = lower ? list.minY + 3 : list.maxY - 3
        let began = CACurrentMediaTime()
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: y), in: w, hold: 0.02)
        await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 12, y: y), duration: 0.04)
        ctx.expect(frame("strip.allPages.carried") != nil, "\(edge): lifted on what shows of it, the row is held at its place")
        // 25 pt into the list: more than half a row from where it was lifted. (Read as soon as the move has been heard,
        // and before the pickup's moment is over, which ends the hold by itself.)
        await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 12, y: lower ? y + 25 : y - 25), duration: 0.04)
        _ = await ctx.poll(timeout: max(0.01, 0.22 - (CACurrentMediaTime() - began)), interval: 0.01) {
          frame("strip.allPages.carried") == nil
        }
        let within = CACurrentMediaTime() - began
        ctx.expect(frame("strip.allPages.carried") == nil && within < 0.27, "\(edge): carried 25 pt into the list, the row has left its place",
                   "carried \(frame("strip.allPages.carried").map(NSStringFromRect) ?? "-"), \(Int(within * 1000)) ms after the press, pointer \(NSStringFromPoint(gesture.position)), lifted at y \(y)")
        if let home = frame("strip.pill.\(cut.id.uuidString)") { await gesture.move(to: NSPoint(x: home.midX, y: home.midY), duration: 0.3) }
        await gesture.release()
        try await ctx.waitUntil("drag ended", timeout: 3) { frame("strip.draggedPill") == nil && frame("strip.allPages.carried") == nil }
        app.sidebar.stripDropDown = nil
        try await ctx.waitUntil("list closed", timeout: 3) { frame("strip.allPages.list") == nil }
      }
    }

    s.test("sidebar at the top, All Pages closed under the drag, review 7: with the list closed by Esc, the row's old place there claims nothing: let go on the page's Side card where the row was, the page goes to Side",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "s"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (b, side) = (try t.page("b"), try t.page("s"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      app.actions.toggleTabInSideView(side)
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try ctx.require(side.displayInSideView && !b.displayInSideView, "s in Side, b in Main")
      var proved = false
      for attempt in 0..<4 where !proved {
        app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil }
        try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
        let at = try ctx.unwrap(row(b), "b's row")
        let content = try ctx.unwrap(w.contentView, "content").bounds
        guard at.midX > content.midX + 40 else { try ctx.skip("the list isn't over the page's Side half here") }
        let began = CACurrentMediaTime()
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w, hold: 0.02)
        await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3 + 12, y: at.midY), duration: 0.04)
        let held = frame("strip.allPages.carried") != nil
        await E2EInput.press(.escape, in: w)
        let within = CACurrentMediaTime() - began
        guard held, within < 0.27 else {
          ctx.log("attempt \(attempt): Esc came too late for the moment (\(Int(within * 1000)) ms, held \(held))")
          await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), duration: 0.1)
          await gesture.release()
          try await ctx.waitUntil("drag ended", timeout: 3) { frame("strip.draggedPill") == nil && frame("strip.allPages.carried") == nil }
          app.sidebar.stripDropDown = nil
          try await ctx.waitUntil("list closed", timeout: 3) { frame("strip.allPages.list") == nil }
          continue
        }
        proved = true
        // Out over the page's Main half (the page drag takes it), then back to where the row was: the page's Side half.
        await gesture.move(to: NSPoint(x: content.midX * 0.5, y: content.midY), duration: 0.3)
        try await ctx.waitUntil("the page drag carries b over the page", timeout: 3) { app.sidebar.tabDrag != nil }
        await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), duration: 0.3)
        await gesture.hover(0.8)
        await gesture.release()
        try await ctx.waitUntil("b is in Side: the row's old place claimed nothing", timeout: 3) { b.displayInSideView }
        ctx.expect(workspace.secondaryTabs.contains { $0 === b } || b.displayInSideView, "b is a Side page")
      }
      try ctx.require(proved, "one Esc came within the pickup's moment")
    }

    s.test("sidebar at the top, pinned Subpage choice, review 7: with a pinned page's Subpage choice lit, the Pinned section's own outline is not drawn round it, come to from Main or from among the pins",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["p", "q", "a", "b"].map { ($0, []) }, folder: [])
      let (app, w) = (t.app, t.w)
      app.actions.removeFolder(t.folder)
      let (p, q, a, b) = (try t.page("p"), try t.page("q"), try t.page("a"), try t.page("b"))
      let strip = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      let space = try ctx.unwrap(strip.space, "strip space")
      let content = try ctx.unwrap(w.contentView, "content")
      let root = try ctx.unwrap(content.layer, "the window's layer")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
      @MainActor func outlines(in layer: CALayer) -> [CGRect] {
        guard !layer.isHidden, layer.opacity > 0.01 else { return [] }
        var found: [CGRect] = []
        if let shape = layer as? CAShapeLayer, shape.lineDashPattern?.isEmpty == false, let path = shape.path,
           (shape.strokeColor?.alpha ?? 0) > 0.01 {
          found.append(shape.convert(path.boundingBoxOfPath, to: root))
        }
        return found + (layer.sublayers ?? []).flatMap { outlines(in: $0) }
      }
      /// The dashed outlines drawn round the whole of `rect` and more (the Pinned section's goes 3 pt past its pills).
      @MainActor func outlines(wrapping rect: NSRect) -> Int {
        let whole = content.convert(rect, from: nil).insetBy(dx: -1, dy: -1)
        return outlines(in: root).filter { $0.contains(whole) }.count
      }
      var favorites: [BrowserTab] = []
      ctx.onCleanup { for tab in favorites where tab.isFavorite { app.library.removeFavorite(tab) } }
      if app.library.favorites(for: t.workspace).isEmpty,
         let tab = app.actions.addFavorite(url: try ctx.fixture("/nav/b.html"), title: "Kept", open: false) { favorites.append(tab) }
      app.actions.togglePin(p, notify: false)
      app.actions.togglePin(q, notify: false)
      try await waitPagesLoaded(ctx, in: t.workspace, window: w)
      for (page, fromPins) in [(a, false), (b, true)] {
        let way = fromPins ? "from among the pins" : "from Main"
        let from = try ctx.unwrap(pill(page.id), "the pill to lift")
        StripPillDragProbe.target = ""
        StripPillDragProbe.slotInPinned = false
        let drag = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 20, y: from.midY), in: w)
        await drag.move(to: NSPoint(x: from.minX + 34, y: from.midY), duration: 0.1)
        try await ctx.waitUntil("lifted", timeout: 3) { frame("strip.draggedPill") != nil }
        try await self.windowAtRest(ctx, "lift settled", in: w)
        _ = try await ctx.waitUntilSteady("p pill steady", timeout: 3) { pill(p.id) }
        if fromPins {
          for _ in 0..<4 where !StripPillDragProbe.slotInPinned {
            guard let first = pill(p.id), let second = pill(q.id) else { break }
            await drag.move(to: NSPoint(x: (first.maxX + second.minX) / 2, y: first.midY), duration: 0.2)
            _ = await ctx.poll(timeout: 0.4) { StripPillDragProbe.slotInPinned }
          }
          try ctx.require(StripPillDragProbe.slotInPinned, "the slot stands between the pins first")
        } else {
          ctx.expectEqual(outlines(wrapping: try ctx.unwrap(pill(p.id), "p's pill")), 1, "\(way): with its place in Main, the Pinned section's outline shows round the pins")
        }
        // (In one step onto p's middle: on the way there by steps, its place would stand in a gap between the pins, and
        // the section's outline is rightly gone for that.)
        for _ in 0..<5 where frame("strip.dropChoice.subpage") == nil {
          guard let target = pill(p.id) else { break }
          await drag.move(to: NSPoint(x: target.midX, y: target.midY), duration: 0.02, hz: 20)
          await drag.hover(0.5)
        }
        if !fromPins { ctx.expect(!StripPillDragProbe.slotInPinned, "\(way): its place never stood among the pins") }
        let offer = try ctx.unwrap(strip.pageDropOffer, "\(way): p's chooser")
        let choice = try ctx.unwrap(offer.frame(for: .subpage), "\(way): p's Subpage choice")
        ctx.expectEqual(outlines(wrapping: try ctx.unwrap(pill(p.id), "p's pill")), 0,
                        "\(way): opening the chooser hides the Pinned section outline")
        let crossingX = (max(offer.anchor.minX, offer.bounds.minX) + min(offer.anchor.maxX, offer.bounds.maxX)) / 2
        let crossing = CGPoint(x: crossingX, y: (offer.anchor.maxY + choice.minY) / 2)
        await drag.move(to: space.convert(crossing, to: nil), duration: 0.025, hz: 20)
        try ctx.require(strip.pageDropOffer?.pageID == p.id, "\(way): the crossing stays in p's chooser",
                        "pointer \(strip.pointer), crossing \(crossing), held \(offer.anchor), chooser \(offer.bounds), handed off \(strip.handedOff)")
        let center = CGPoint(x: choice.midX, y: choice.midY)
        await drag.move(to: space.convert(center, to: nil), duration: 0.025, hz: 20)
        ctx.log("\(way): pointer \(strip.pointer), aimed \(center), offer \(String(describing: strip.pageDropOffer?.selected)), handed off \(strip.handedOff)")
        try await ctx.waitUntil("\(way): the Subpage choice is lit", timeout: 3) { StripPillDragProbe.target.lowercased().contains("subpage") }
        _ = await ctx.poll(timeout: 0.4) { outlines(wrapping: pill(p.id) ?? .zero) == 0 }
        ctx.expectEqual(outlines(wrapping: try ctx.unwrap(pill(p.id), "p's pill")), 0,
                        "\(way): with p's Subpage choice lit, no Pinned section outline is drawn round it")
        await drag.release()
        try await ctx.waitUntil("\(way): the page is p's subpage", timeout: 3) { page.parent === p }
        try await ctx.waitUntil("drag ended", timeout: 3) { frame("strip.draggedPill") == nil }
        try await self.windowAtRest(ctx, "drop settled", in: w)
      }
    }

    // Review 8 (2026-12-07).
    s.test("sidebar at the top, All Pages gutter, review 8: held in the gutter with another selected page of its folder, both leave it: the pages that stay close up and the one held row shows at the folder's end",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", ["c1"]), ("d", []), ("e", [])], folder: ["b", "c", "d", "e"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (b, c1, d, e) = (try t.page("b"), try t.page("c1"), try t.page("d"), try t.page("e"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func rowView(_ page: BrowserTab) -> NSView? { E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview }
      let selection = workspace.liveState.selection
      ctx.onCleanup { workspace.liveState.selection = selection }
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil && row(e) != nil && row(c1) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")
      try ctx.require(FolderLayout.folder(of: c1) === folder && c1.parent != nil, "c1 is c's subpage, in the folder")

      var at: NSRect
      var gesture: E2EDragGesture
      // b and d selected, b held in the gutter: d's row goes with it, c, c1 and e close up, and b's row shows under e.
      workspace.liveState.selection = [b, d]
      try await self.windowAtRest(ctx, "selection settled", in: w)
      _ = try await ctx.waitUntilSteady("b row steady", timeout: 3) { row(b) }
      at = try ctx.unwrap(row(b), "b's row")
      let holds = StripFeedbackProbe.listHolds
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + 40, y: at.midY), in: w, hold: 0.02)
      await gesture.move(to: NSPoint(x: list.minX + 12, y: at.midY), duration: 0.06)
      let (held, gone, sub, last) = (rowView(b)?.frame, rowView(d)?.alphaValue, rowView(c1)?.frame, rowView(e)?.frame)
      ctx.expect(StripFeedbackProbe.listHolds == holds + 1 && frame("strip.draggedPill") == nil, "b is held at its own place, in the gutter")
      ctx.expect(gone == 0, "the other selected page's row leaves with it", "d's row at \(gone ?? -1)")
      ctx.expect(sub != nil && last != nil && abs(last!.minY - sub!.minY - 34) < 0.5, "the pages that stay close up over both",
                 "c1 \(sub.map(NSStringFromRect) ?? "-"), e \(last.map(NSStringFromRect) ?? "-")")
      ctx.expect(held != nil && last != nil && held!.minY > last!.minY, "and the one held row shows at the folder's end, under e",
                 "b \(held.map(NSStringFromRect) ?? "-"), e \(last.map(NSStringFromRect) ?? "-")")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("b and d are out of the folder", timeout: 3) { FolderLayout.folder(of: b) == nil && FolderLayout.folder(of: d) == nil }
      app.sidebar.stripDropDown = nil
    }

    s.test("sidebar at the top, All Pages row moved under a still pointer, review 8: carried over the page's Side card, with the list made again so its row lies elsewhere, a release where the row now is comes back to it and drops nothing on the card",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "x", "s"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (a, b, c, x, side) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("x"), try t.page("s"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func whole(_ page: BrowserTab) -> NSRect? {
        E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview.map { $0.convert($0.bounds, to: nil) }
      }
      @MainActor func up(at point: NSPoint) {
        if let event = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, pressure: 0) { E2EInput.dispatch(event) }
      }
      app.actions.toggleTabInSideView(side)
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try ctx.require(side.displayInSideView && workspace.primaryTabs.map(\.id) == [a.id, b.id, c.id, x.id], "s in Side; a, b, c, x in Main")
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      let at = try ctx.unwrap(row(b), "b's row")
      let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")
      let content = try ctx.unwrap(w.contentView, "content").bounds
      guard at.midX > content.midX + 40, list.minY - 90 > 40 else { try ctx.skip("the list isn't over the page's Side half here") }
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY - 14), duration: 0.1)
      // Onto the page's Side half, under the list: the page drag has it, the Side card under the pointer.
      await gesture.move(to: NSPoint(x: at.midX, y: list.minY - 70), duration: 0.4)
      try await ctx.waitUntil("the page drag carries b over the page", timeout: 3) { app.sidebar.tabDrag != nil }
      await gesture.hover(0.9)
      // The list is made again with x above b: its row lies a row further down, the pointer still where it was.
      app.actions.moveTab(x, relativeTo: b, isAbove: true)
      try await ctx.waitUntil("b row moved", timeout: 3) { whole(b).map { abs($0.midY - at.midY) > 20 } == true }
      _ = try await ctx.waitUntilSteady("b row steady", timeout: 3) { whole(b) }
      let now = try ctx.unwrap(whole(b), "b's row as the list has it now")
      try ctx.require(abs(now.midY - at.midY) > 20 && app.sidebar.tabDrag != nil, "b's row lies elsewhere, the page drag still has b",
                      "was \(NSStringFromRect(at)), now \(NSStringFromRect(now))")
      // The release alone, where the row now is: no move was heard since the row moved.
      up(at: NSPoint(x: now.minX + now.width * 0.3, y: now.midY))
      try await ctx.waitUntil("drag ended", timeout: 3) { app.sidebar.tabDrag == nil }
      try await self.windowAtRest(ctx, "drop settled", in: w)
      ctx.expect(!b.displayInSideView && workspace.primaryTabs.map(\.id) == [a.id, x.id, b.id, c.id] && app.sidebar.tabDrag == nil,
                 "let go where its row now is, b is back at its row: nothing dropped on the Side card under it",
                 "b in Side \(b.displayInSideView), page drag \(app.sidebar.tabDrag != nil)")
      await gesture.release()
      try await ctx.waitUntil("carried pill gone", timeout: 3) { frame("strip.draggedPill") == nil }
      app.sidebar.stripDropDown = nil
    }

    // Review 9 (2026-12-07).
    s.test("sidebar at the top, All Pages shown again, review 9: back on its row the list shows again; with the list made again so another row lies under the still pointer, the list fades again, as it does when the pointer leaves the row",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "x", "s"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (a, b, c, x, side) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("x"), try t.page("s"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func whole(_ page: BrowserTab) -> NSRect? {
        E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview.map { $0.convert($0.bounds, to: nil) }
      }
      @MainActor func listAlpha() -> CGFloat { views(StripListPanel.self, in: content).first?.alphaValue ?? -1 }
      @MainActor func up(at point: NSPoint) {
        if let event = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, pressure: 0) { E2EInput.dispatch(event) }
      }
      app.actions.toggleTabInSideView(side)
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try ctx.require(side.displayInSideView && workspace.primaryTabs.map(\.id) == [a.id, b.id, c.id, x.id], "s in Side; a, b, c, x in Main")
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      let at = try ctx.unwrap(row(b), "b's row")
      let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")
      guard at.midX > content.bounds.midX + 40, list.minY - 90 > 40 else { try ctx.skip("the list isn't over the page's Side half here") }
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY - 14), duration: 0.1)
      // Out onto the page's Side half, under the list, then back onto its own row: the list shows again.
      await gesture.move(to: NSPoint(x: at.midX, y: list.minY - 70), duration: 0.4)
      try await ctx.waitUntil("the page drag carries b over the page", timeout: 3) { app.sidebar.tabDrag != nil }
      await gesture.hover(0.5)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), duration: 0.4)
      try await ctx.waitUntil("back on its row, the list shows again", timeout: 3) { listAlpha() == 1 }
      try await self.windowAtRest(ctx, "list shown still", in: w)
      // The list is made again with x above b: another row lies under the pointer, which hasn't moved.
      app.actions.moveTab(x, relativeTo: b, isAbove: true)
      try await ctx.waitUntil("b row moved", timeout: 3) { whole(b).map { abs($0.midY - at.midY) > 20 } == true }
      _ = await ctx.poll(timeout: 2) { listAlpha() == 0 }
      try await self.windowAtRest(ctx, "list faded still", in: w)
      let now = try ctx.unwrap(whole(b), "b's row as the list has it now")
      try ctx.require(abs(now.midY - at.midY) > 20, "b's row lies elsewhere", "was \(NSStringFromRect(at)), now \(NSStringFromRect(now))")
      ctx.expect(listAlpha() == 0, "with another row under the still pointer, the list fades again: what's behind it shows",
                 "the list at \(listAlpha())")
      // Let go there, with no move: the drag ends as what shows says (no list in the way of the Side card).
      up(at: gesture.position)
      try await ctx.waitUntil("drag ended", timeout: 3) { app.sidebar.tabDrag == nil && frame("strip.draggedPill") == nil }
      try await self.windowAtRest(ctx, "drop settled", in: w)
      ctx.log("let go where the pointer was: b in Side \(b.displayInSideView), Main \(workspace.primaryTabs.map { $0.id.uuidString.prefix(4) })")
      ctx.expect(app.sidebar.tabDrag == nil && frame("strip.draggedPill") == nil, "the drag is over")
      await gesture.release()
      try await self.windowAtRest(ctx, "release settled", in: w)
      app.sidebar.stripDropDown = nil
    }

    s.test("sidebar at the top, All Pages gutter, review 9: a folder's page held in the gutter lies edge to edge where a loose row does, and back in the folder where it was; carried with a pair's side page alone, the pair's row stays in sight and the rows under it close up by one",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "m", "n", "s"].map { ($0, []) }, folder: ["b", "m", "n"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, b, m, n, side) = (try t.page("a"), try t.page("b"), try t.page("m"), try t.page("n"), try t.page("s"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func rowView(_ page: BrowserTab) -> NSView? { E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview }
      @MainActor func whole(_ page: BrowserTab) -> NSRect? { rowView(page).map { $0.convert($0.bounds, to: nil) } }
      let selection = workspace.liveState.selection
      ctx.onCleanup { workspace.liveState.selection = selection }
      try ctx.require(app.actions.attach(side, to: m), "s paired with m")
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try ctx.require(FolderLayout.pages(in: folder).contains { $0 === b } && FolderLayout.folder(of: m) === folder, "b and m in the folder")
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil && row(n) != nil && row(a) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")
      let (loose, filed) = (try ctx.unwrap(whole(a), "a's row, a loose one"), try ctx.unwrap(whole(n), "n's row, in the folder"))

      // 1. b held in the gutter lies edge to edge where a loose row does; back in the folder, where a page of it does.
      var at = try ctx.unwrap(row(b), "b's row")
      var gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + 40, y: at.midY), in: w, hold: 0.02)
      await gesture.move(to: NSPoint(x: list.minX + 12, y: at.midY), duration: 0.06)
      let out = whole(b)
      ctx.expect(frame("strip.draggedPill") == nil && out.map { abs($0.minX - loose.minX) < 0.5 && abs($0.maxX - loose.maxX) < 0.5 } == true,
                 "held in the gutter, b's row lies edge to edge where a loose row does",
                 "b \(out.map(NSStringFromRect) ?? "-"), a loose row \(NSStringFromRect(loose))")
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), duration: 0.05)
      let back = whole(b)
      ctx.expect(back.map { abs($0.minX - filed.minX) < 0.5 && abs($0.maxX - filed.maxX) < 0.5 } == true,
                 "back in the folder, its row lies where a page of the folder's does",
                 "b \(back.map(NSStringFromRect) ?? "-"), a page of the folder's \(NSStringFromRect(filed))")
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("held row released", timeout: 3) { frame("strip.allPages.carried") == nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      try ctx.require(FolderLayout.folder(of: b) === folder, "b as it was")

      // 2. b and s (m's side page) carried, b held in the gutter: m's row stays in sight, and n closes up by b's row only.
      workspace.liveState.selection = [b, side]
      try await self.windowAtRest(ctx, "selection settled", in: w)
      _ = try await ctx.waitUntilSteady("b row steady", timeout: 3) { row(b) }
      at = try ctx.unwrap(row(b), "b's row")
      let under = try ctx.unwrap(rowView(n)?.frame, "n's row")
      gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + 40, y: at.midY), in: w, hold: 0.02)
      await gesture.move(to: NSPoint(x: list.minX + 12, y: at.midY), duration: 0.06)
      let (pair, closed) = (rowView(m)?.alphaValue, rowView(n)?.frame)
      ctx.expect(frame("strip.draggedPill") == nil && pair.map { $0 > 0.9 } == true, "the pair's row stays in sight: its main page isn't carried",
                 "m's row at \(pair ?? -1)")
      ctx.expect(closed.map { abs(under.minY - $0.minY - 34) < 0.5 } == true, "the rows under close up by the one row that leaves",
                 "n was \(NSStringFromRect(under)), is \(closed.map(NSStringFromRect) ?? "-")")
      // (Back in the folder and let go: nothing moves.)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), duration: 0.05)
      await gesture.release(hold: 0.02)
      try await ctx.waitUntil("held row released", timeout: 3) { frame("strip.allPages.carried") == nil }
      app.sidebar.stripDropDown = nil
    }

    // Review 10 (2026-12-07).
    s.test("sidebar at the top, All Pages gutter band, review 10: a folder's subpage taken out by the gutter at 12 pt and let go at 34 pt, in the band that keeps what shows, is out of the folder as its row showed, and one Undo puts it back; let go at 12 pt the same; brought back past 38 pt it stays in the folder; and with the list made again under it in the band, it's out still",
           timeout: 240, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("c", ["c1"]), ("e", []), ("y", []), ("z", [])], folder: ["c", "e"])
      let (app, w, workspace, folder) = (t.app, t.w, t.workspace, t.folder)
      let (a, c, c1, e) = (try t.page("a"), try t.page("c"), try t.page("c1"), try t.page("e"))
      let (y, z) = (try t.page("y"), try t.page("z"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func rowView(_ page: BrowserTab) -> NSView? { E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview }
      @MainActor func whole(_ page: BrowserTab) -> NSRect? { rowView(page).map { $0.convert($0.bounds, to: nil) } }
      let before = workspace.primaryTabs.map(\.id)
      @MainActor func order() -> [UUID] { workspace.primaryTabs.map(\.id) }
      @MainActor func undo() { app.commandSystem?.env.run(.undoLastAction, keyboardShortcut: true) }
      @MainActor func asItWas() -> Bool { c1.parent === c && FolderLayout.folder(of: c1) === folder && order() == before }
      @MainActor func leaves() -> Bool? { app.dragController.strip?.row.drag.carriedSession?.leavesFolder }
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try ctx.require(c1.parent === c && FolderLayout.folder(of: c1) === folder && FolderLayout.folder(of: e) === folder
                      && FolderLayout.folder(of: a) == nil, "c1 is c's subpage in the folder, e stays in it, a is loose")
      // Out of the folder it lands right after it: after e, the folder's last page.
      var out = before.filter { $0 != c1.id }
      out.insert(c1.id, at: (try ctx.unwrap(out.firstIndex(of: e.id), "e's place")) + 1)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(c1) != nil && row(e) != nil && row(a) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(c1.id.uuidString)", in: w)
      // (A loose row lies edge to edge in the pickup frame: its left edge is the frame's.)
      let loose = try ctx.unwrap(whole(a), "a's row, a loose one")

      // Each: the stops from the pickup frame's left edge, at the row's height, then let go at the last one.
      // (The last one with the list made again under the held row, in the band: two loose pages next to each other
      // change places, so no other row moves.)
      let cases: [(name: String, stops: [CGFloat], leaves: Bool, remade: Bool)] = [
        ("12 pt then 34 pt", [12, 34], true, false), ("12 pt", [12], true, false), ("12 pt, then back to 44 pt", [12, 44], false, false),
        ("12 pt then 34 pt, the list made again there", [12, 34], true, true),
      ]
      for (name, stops, leaving, remade) in cases {
        var proved = false
        for attempt in 0..<4 where !proved {
          try ctx.require(asItWas(), "\(name): c1 is c's subpage in the folder to begin with")
          let at = try ctx.unwrap(row(c1), "c1's row")
          let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + 40, y: at.midY), in: w, hold: 0.02)
          // (The pickup's moment runs from the lift, which the first move makes: timed from right before it.)
          let began = CACurrentMediaTime()
          // (To the gutter in one event: the lift and its way out. Then the drift, at the same height.)
          await gesture.move(to: NSPoint(x: loose.minX + stops[0], y: at.midY), duration: 0.02, hz: 20)
          _ = await ctx.poll(timeout: max(0.01, 0.12 - (CACurrentMediaTime() - began)), interval: 0.01) { leaves() == true }
          let wentOut = leaves()
          for stop in stops.dropFirst() { await gesture.move(to: NSPoint(x: loose.minX + stop, y: at.midY), duration: 0.04) }
          _ = await ctx.poll(timeout: max(0.01, 0.16 - (CACurrentMediaTime() - began)), interval: 0.01) { leaves() == leaving }
          var madeAgain = false
          if remade {
            let old = rowView(c1)
            app.actions.moveTab(z, relativeTo: y, isAbove: true)
            _ = await ctx.poll(timeout: max(0.01, 0.24 - (CACurrentMediaTime() - began)), interval: 0.01) { rowView(c1) !== old }
            madeAgain = rowView(c1) !== old
          }
          // What shows, the pointer against the pickup frame, and what the session says, right before the mouse-up.
          let (held, last, shown, carried) = (whole(c1), rowView(e)?.frame, rowView(c1)?.frame, frame("strip.allPages.carried") != nil)
          let preUp = leaves()
          let pointer = gesture.position
          await gesture.release(hold: 0.02)
          let within = CACurrentMediaTime() - began
          _ = await ctx.poll(timeout: 2) {
            frame("strip.allPages.carried") == nil && (!leaving || FolderLayout.folder(of: c1) == nil)
          }
          try await self.windowAtRest(ctx, "release settled", in: w)
          ctx.log("\(name), attempt \(attempt): pointer \(NSStringFromPoint(pointer)), \(pointer.x - loose.minX) pt into the pickup frame \(NSStringFromRect(loose)), out at 12 pt \(wentOut.map { "\($0)" } ?? "-"), the list made again \(madeAgain), leavesFolder before the mouse-up \(preUp.map { "\($0)" } ?? "-"), held at its place \(carried), let go \(Int(within * 1000)) ms after the lift's move began; then parent \(c1.parent.map { $0 === c ? "c" : "another" } ?? "none"), in the folder \(FolderLayout.folder(of: c1) === folder), order \(order().map { $0.uuidString.prefix(4) })")
          guard carried, within < 0.27, madeAgain == remade else {
            // Too late for the pickup's moment (or the list wasn't made again in time): not this case. As it was again, and
            // once more.
            if c1.parent !== c || FolderLayout.folder(of: c1) !== folder {
              undo()
              _ = await ctx.poll(timeout: 3) { c1.parent === c && FolderLayout.folder(of: c1) === folder }
              _ = await ctx.poll(timeout: 3) { whole(c1).map { $0.minX > loose.minX + 10 } == true }
              try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(c1.id.uuidString)", in: w)
            }
            if remade, order().firstIndex(of: z.id).map({ $0 + 1 }) == order().firstIndex(of: y.id) {
              app.actions.moveTab(y, relativeTo: z, isAbove: true)
              _ = await ctx.poll(timeout: 3) { order().firstIndex(of: y.id).map({ $0 + 1 }) == order().firstIndex(of: z.id) }
              try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(c1.id.uuidString)", in: w)
            }
            continue
          }
          proved = true
          if remade {
            // z and y changed places under it: out of the folder still, right after it, the pages as they lie now.
            ctx.expect(preUp == true, "\(name): out of the folder still right before the mouse-up")
            ctx.expect(held.map { abs($0.minX - loose.minX) < 0.5 && abs($0.maxX - loose.maxX) < 0.5 } == true,
                       "\(name): its row shows out of the folder still, edge to edge where a loose row lies",
                       "c1 \(held.map(NSStringFromRect) ?? "-"), a loose row \(NSStringFromRect(loose))")
            let wanted = out.map { $0 == y.id ? z.id : $0 == z.id ? y.id : $0 }
            ctx.expect(c1.parent == nil && FolderLayout.folder(of: c1) == nil && order() == wanted,
                       "\(name): let go there, it's what showed: a page of its own, out of the folder, right after it",
                       "parent \(c1.parent == nil ? "none" : "kept"), in the folder \(FolderLayout.folder(of: c1) === folder), order \(order().map { $0.uuidString.prefix(4) }), wanted \(wanted.map { $0.uuidString.prefix(4) })")
            continue
          }
          ctx.expect(wentOut == true, "\(name): at 12 pt, in the gutter, the subpage is on its way out of the folder")
          if leaving {
            ctx.expect(preUp == true, "\(name): still out of the folder right before the mouse-up")
            ctx.expect(held.map { abs($0.minX - loose.minX) < 0.5 && abs($0.maxX - loose.maxX) < 0.5 } == true,
                       "\(name): its row shows out of the folder, edge to edge where a loose row lies",
                       "c1 \(held.map(NSStringFromRect) ?? "-"), a loose row \(NSStringFromRect(loose))")
            ctx.expect(shown != nil && last != nil && shown!.minY > last!.minY, "\(name): and at the folder's end, under e",
                       "c1 \(shown.map(NSStringFromRect) ?? "-"), e \(last.map(NSStringFromRect) ?? "-")")
            ctx.expect(c1.parent == nil && FolderLayout.folder(of: c1) == nil && order() == out,
                       "\(name): let go there, it's what showed: a page of its own, out of the folder, right after it",
                       "parent \(c1.parent == nil ? "none" : "kept"), in the folder \(FolderLayout.folder(of: c1) === folder), order \(order().map { $0.uuidString.prefix(4) }), wanted \(out.map { $0.uuidString.prefix(4) })")
            undo()
            _ = await ctx.poll(timeout: 3) { asItWas() }
            _ = await ctx.poll(timeout: 3) { whole(c1).map { $0.minX > loose.minX + 10 } == true }
            try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(c1.id.uuidString)", in: w)
            ctx.expect(asItWas(), "\(name): one Undo puts it back: c's subpage, in the folder, in its old place",
                       "parent \(c1.parent.map { $0 === c ? "c" : "another" } ?? "none"), in the folder \(FolderLayout.folder(of: c1) === folder), order \(order().map { $0.uuidString.prefix(4) })")
          } else {
            ctx.expect(preUp == false, "\(name): back past the band, it's in the folder again right before the mouse-up")
            ctx.expect(FolderLayout.folder(of: c1) === folder && order() == before, "\(name): let go there, it stays in the folder, in its place",
                       "in the folder \(FolderLayout.folder(of: c1) === folder), order \(order().map { $0.uuidString.prefix(4) })")
          }
          // (As it was for the next one, whatever this one left.)
          if !asItWas() {
            undo()
            _ = await ctx.poll(timeout: 3) { asItWas() }
            _ = await ctx.poll(timeout: 3) { whole(c1).map { $0.minX > loose.minX + 10 } == true }
            try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(c1.id.uuidString)", in: w)
          }
        }
        try ctx.require(proved, "\(name): one release came within the pickup's moment")
      }
      app.sidebar.stripDropDown = nil
    }

    s.test("sidebar at the top, All Pages row back under a still pointer, review 10: the list faded for its row gone from under the still pointer shows again when the row comes back under it, and let go there the page stays in Main, as the list shown says",
           timeout: 150, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "x", "s"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (a, b, c, x, side) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("x"), try t.page("s"))
      let content = try ctx.unwrap(w.contentView, "content")
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func rowView(_ page: BrowserTab) -> NSView? { E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview }
      @MainActor func whole(_ page: BrowserTab) -> NSRect? { rowView(page).map { $0.convert($0.bounds, to: nil) } }
      @MainActor func listAlpha() -> CGFloat { views(StripListPanel.self, in: content).first?.alphaValue ?? -1 }
      @MainActor func up(at point: NSPoint) {
        if let event = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, pressure: 0) { E2EInput.dispatch(event) }
      }
      app.actions.toggleTabInSideView(side)
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try ctx.require(side.displayInSideView && workspace.primaryTabs.map(\.id) == [a.id, b.id, c.id, x.id], "s in Side; a, b, c, x in Main")
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(b) != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(b.id.uuidString)", in: w)
      let at = try ctx.unwrap(row(b), "b's row")
      let list = try ctx.unwrap(frame("strip.allPages.list"), "the list")
      guard at.midX > content.bounds.midX + 40, list.minY - 90 > 40 else { try ctx.skip("the list isn't over the page's Side half here") }
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), in: w)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY - 14), duration: 0.1)
      // Out onto the page's Side half, under the list, then back onto its own row on purpose: the list shows again.
      await gesture.move(to: NSPoint(x: at.midX, y: list.minY - 70), duration: 0.4)
      try await ctx.waitUntil("the page drag carries b over the page", timeout: 3) { app.sidebar.tabDrag != nil }
      await gesture.hover(0.5)
      await gesture.move(to: NSPoint(x: at.minX + at.width * 0.3, y: at.midY), duration: 0.4)
      try await ctx.waitUntil("back on its row, the list shows again", timeout: 3) { listAlpha() == 1 }
      try await self.windowAtRest(ctx, "list shown still", in: w)
      let still = gesture.position
      // The mouse stays where it is from here. x goes above b: b's row moves away from under it, and the list fades.
      app.actions.moveTab(x, relativeTo: b, isAbove: true)
      try await ctx.waitUntil("b row moved away and list faded", timeout: 3) {
        whole(b).map { abs($0.midY - at.midY) > 20 } == true && listAlpha() == 0
      }
      try await self.windowAtRest(ctx, "list faded still", in: w)
      let away = try ctx.unwrap(whole(b), "b's row with x above it")
      try ctx.require(abs(away.midY - at.midY) > 20 && listAlpha() == 0, "b's row lies elsewhere and the list has faded",
                      "was \(NSStringFromRect(at)), now \(NSStringFromRect(away)), the list at \(listAlpha())")
      // x goes back where it was: b's row is under the same pointer again.
      app.actions.moveTab(x, relativeTo: c, isAbove: false)
      try await ctx.waitUntil("b row back under still pointer", timeout: 3) { whole(b)?.contains(still) == true }
      _ = await ctx.poll(timeout: 2) { listAlpha() == 1 }
      try await self.windowAtRest(ctx, "list shown again still", in: w)
      let again = try ctx.unwrap(whole(b), "b's row with x back in its place")
      try ctx.require(again.contains(still) && gesture.position == still && workspace.primaryTabs.map(\.id) == [a.id, b.id, c.id, x.id],
                      "b's row is back under the pointer, which hasn't moved", "row \(NSStringFromRect(again)), pointer \(NSStringFromPoint(still))")
      ctx.expect(listAlpha() == 1, "with its row back under the still pointer, the list shows again: a release there is the row's",
                 "the list at \(listAlpha())")
      ctx.expect(rowView(b)?.alphaValue == 0.5, "and its row is dimmed there, as on any return to it", "b's row at \(rowView(b)?.alphaValue ?? -1)")
      // Let go there, with no move: b is back at its row, in Main, and nothing went to the Side card behind the list.
      up(at: still)
      try await ctx.waitUntil("drag ended", timeout: 3) { app.sidebar.tabDrag == nil && frame("strip.draggedPill") == nil }
      try await self.windowAtRest(ctx, "drop settled", in: w)
      ctx.expect(!b.displayInSideView && workspace.primaryTabs.map(\.id) == [a.id, b.id, c.id, x.id] && workspace.secondaryTabs.map(\.id) == [side.id],
                 "let go there, b stays in Main where it was: what the list shown said",
                 "b in Side \(b.displayInSideView), Main \(workspace.primaryTabs.map { $0.id.uuidString.prefix(4) })")
      ctx.expect(app.sidebar.tabDrag == nil && frame("strip.draggedPill") == nil, "the drag is over")
      await gesture.release()
      try await self.windowAtRest(ctx, "release settled", in: w)
      app.sidebar.stripDropDown = nil
    }

    s.test("sidebar at the top, All Pages pair halves, review 10: a pair's side page lifted alone dims its own half of the row, the main page beside it at full strength; the main page lifted dims the row; the drag called off, the row and the pair are as they were",
           timeout: 200, requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "m", "n", "s"].map { ($0, []) }, folder: [])
      let (app, w, workspace) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (m, side) = (try t.page("m"), try t.page("s"))
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func row(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func rowView(_ page: BrowserTab) -> NSView? { E2EViewFrames.taggedView("strip.allPages.row.\(page.id.uuidString)", in: w)?.superview }
      /// The pair's row, its main page's title and its side page's (left to right), each one's strength.
      @MainActor func strengths() -> (row: CGFloat, main: CGFloat, side: CGFloat)? {
        guard let view = rowView(m) else { return nil }
        let titles = view.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
        guard titles.count == 2 else { return nil }
        return (view.alphaValue, titles[0].alphaValue, titles[1].alphaValue)
      }
      @MainActor func text(_ read: (row: CGFloat, main: CGFloat, side: CGFloat)?) -> String {
        read.map { "row \($0.row), main page's title \($0.main), side page's title \($0.side)" } ?? "no pair row"
      }
      try ctx.require(app.actions.attach(side, to: m), "s paired with m")
      try await waitPagesLoaded(ctx, in: workspace, window: w)
      try ctx.require(workspace.attachedSide(of: m) === side && workspace.liveState.selection.isEmpty, "m and s are a pair, nothing is selected")
      ctx.log("the window is active: \(w.isKeyWindow)")
      let main = workspace.primaryTabs.map(\.id)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("☰'s list", timeout: 3) { row(m) != nil && strengths() != nil }
      try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(m.id.uuidString)", in: w)
      let rest = strengths()
      try ctx.require(rest.map { $0.row == 1 && $0.main == 1 && $0.side == 1 } == true, "the pair's row at full strength to begin with", text(rest))

      let halves: [(String, CGFloat)] = [("side", 0.75), ("main", 0.25)]
      for (half, part) in halves {
        var proved = false
        for attempt in 0..<4 where !proved {
          let at = try ctx.unwrap(row(m), "the pair's row")
          let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
          let began = CACurrentMediaTime()
          let gesture = await E2EDragGesture.begin(at: NSPoint(x: at.minX + at.width * part, y: at.midY), in: w, hold: 0.02)
          await gesture.move(to: NSPoint(x: at.minX + at.width * part + 14, y: at.midY), duration: 0.04)
          _ = await ctx.poll(timeout: max(0.01, 0.2 - (CACurrentMediaTime() - began)), interval: 0.01) {
            frame("strip.allPages.carried") != nil
          }
          // While the mouse is down, the row still at its place.
          let (held, down) = (frame("strip.allPages.carried") != nil, strengths())
          let carried = drag.carriedPages.map(\.id)
          let within = CACurrentMediaTime() - began
          // Called off (as a workspace switch calls a drag off), the mouse still down; then the mouse-up.
          drag.cancel()
          _ = await ctx.poll(timeout: 2) {
            frame("strip.allPages.carried") == nil && strengths().map { $0.row == 1 && $0.main == 1 && $0.side == 1 } == true
          }
          let off = strengths()
          await gesture.release()
          try await self.windowAtRest(ctx, "release settled", in: w)
          ctx.log("\(half) half, attempt \(attempt): held at its place \(held) \(Int(within * 1000)) ms after the press, carrying \(carried.map { $0 == side.id ? "s" : $0 == m.id ? "m" : "another" }); mouse down: \(text(down)); called off: \(text(off))")
          guard held, within < 0.27 else {
            if app.sidebar.stripDropDown == nil {
              app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
              try await ctx.waitUntil("☰'s list again", timeout: 3) { row(m) != nil && strengths() != nil }
              try await waitAllPagesReady(ctx, rowID: "strip.allPages.row.\(m.id.uuidString)", in: w)
            }
            continue
          }
          proved = true
          if half == "side" {
            ctx.expect(carried == [side.id], "the side half lifted carries the side page alone")
            ctx.expect(down.map { $0.row == 1 && $0.main == 1 } == true,
                       "the side page lifted alone: the row and its main page stay at full strength, the main page isn't carried", text(down))
            ctx.expect(down.map { $0.side == 0.5 } == true, "and the side page's own half is dimmed, as a carried row is", text(down))
          } else {
            ctx.expect(down.map { $0.row == 0.5 } == true, "the main page lifted: the row is dimmed, as any carried row", text(down))
          }
          ctx.expect(off.map { $0.row == 1 && $0.main == 1 && $0.side == 1 } == true, "\(half) half: called off, the row is at full strength again, both halves", text(off))
          ctx.expect(workspace.attachedSide(of: m) === side && workspace.primaryTabs.map(\.id) == main && app.sidebar.tabDrag == nil
                      && frame("strip.draggedPill") == nil,
                     "\(half) half: and the pair is as it was, nothing moved")
        }
        try ctx.require(proved, "\(half) half: one reading came within the pickup's moment")
      }
      app.sidebar.stripDropDown = nil
    }
  }
}
