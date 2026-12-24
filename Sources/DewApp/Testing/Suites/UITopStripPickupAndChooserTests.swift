#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  func addTopStripPickupAndChooserRegressions(_ s: E2ESuite, requires: Set<E2ERequirement>) {
    addStripOfferOwnershipAndPinTests(s, requires: requires.union([.foreground]))
    for placement in [SidebarPlacement.top, .bottom] {
      s.test("sidebar at the top and bottom, drawer release directly on Main at the \(placement) edge", timeout: 60, requires: requires) { ctx in
        let t = try await self.topStrip(ctx, tree: [("p1", ["child"]), ("p2", []), ("side", [])], folder: [])
        let (app, w) = (t.app, t.w)
        let (p1, p2, side) = (try t.page("p1"), try t.page("p2"), try t.page("side"))
        let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
        app.actions.removeFolder(t.folder)
        app.actions.togglePin(p1, notify: false)
        app.actions.togglePin(p2, notify: false)
        app.actions.toggleTabInSideView(side)
        app.sidebarPlacement = placement
        app.sidebar.stripDropDown = p1.id
        try await ctx.waitUntil("the parent's own row in the drawer", timeout: 3) { self.stripDrawerRow(p1.id, in: w) != nil }
        await ctx.sleep(0.35)
        try ctx.require(drag.mainCellTarget == nil && p1.pinned && p2.pinned && side.displayInSideView,
                        "the two Main parents are pinned and the cell has not opened")

        // Keep bounds notifications from sampling the old pointer after the cell lays out.
        let clips = UIScenarios.views(of: NSClipView.self, in: w.contentView).map { ($0, $0.postsBoundsChangedNotifications) }
        for (clip, _) in clips { clip.postsBoundsChangedNotifications = false }
        defer { for (clip, posts) in clips { clip.postsBoundsChangedNotifications = posts } }
        let at = try ctx.unwrap(self.stripDrawerRow(p1.id, in: w), "p1 in its real drawer")
        let press = NSPoint(x: at.minX + at.width * 0.32, y: at.midY)
        let gesture = await E2EDragGesture.begin(at: press, in: w, hold: 0.02)
        let lift = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseDragged, at: NSPoint(x: press.x + 12, y: press.y), in: w),
                                  "single move to lift the drawer row")
        let began = CACurrentMediaTime()
        E2EInput.dispatch(lift, via: .send)
        try await ctx.waitUntil("Main's cell appears before the pickup retrack", timeout: 0.24) { drag.mainCellTarget != nil }
        try ctx.require(CACurrentMediaTime() - began < 0.29 && drag.lifted?.entry.id == p1.id && !drag.handedOff,
                        "the drawer owns the lift and no timed retrack has run")
        let cell = try ctx.unwrap(drag.mainCellTarget, "visible Main cell")
        let space = try ctx.unwrap(drag.space, "strip space")
        let up = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseUp, at: space.convert(NSPoint(x: cell.midX, y: cell.midY), to: nil),
                                                   in: w, pressure: 0), "mouse-up directly on Main")
        let before = app.undoChangeCount
        E2EInput.dispatch(up, via: .send)
        try ctx.require(!p1.pinned && !p1.displayInSideView && p2.pinned && side.displayInSideView,
                        "the first event on Main unpins p1 and keeps p2 and Side in place")
        ctx.expectEqual(app.undoChangeCount, before + 1, "one Undo for the drop")
        await gesture.release(hold: 0)
        app.undo()
        ctx.expect(p1.pinned && p2.pinned && side.displayInSideView, "one Undo puts p1 back among the pins")
      }
    }

    for drawer in [false, true] {
      let surface = drawer ? "drawer row" : "pill"
      s.test("sidebar at the top, quick \(surface) release gathers the selection at its pickup slot", timeout: 60, requires: requires) { ctx in
        let t = try await self.topStrip(ctx, tree: [("a", []), ("b", ["child"]), ("c", []), ("d", []), ("x", [])],
                                        folder: drawer ? ["a", "b", "c", "d", "x"] : [])
        let (app, w, ws) = (t.app, t.w, t.workspace)
        let r = StripMouseReview(t: t, ctx: ctx)
        let (a, b, child, c, d) = (try t.page("a"), try t.page("b"), try t.page("child"), try t.page("c"), try t.page("d"))
        let x = try t.page("x")
        let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "a lift from the \(surface)")
        if drawer { app.sidebar.stripDropDown = t.folder.id } else { app.actions.removeFolder(t.folder) }
        ctx.onCleanup { ws.liveState.selection = [] }
        @MainActor func frame() -> CGRect? { drawer ? self.stripDrawerRow(b.id, in: w) : E2EViewFrames.visibleFrame("strip.pill.\(b.id)", in: w) }
        @MainActor func roots() -> [BrowserTab] { ws.primaryTabs.filter { $0.parent == nil } }
        @MainActor func dropAtPickup(inserting page: BrowserTab? = nil) async throws {
          let clock = drag.clock, pickedUp = CACurrentMediaTime()
          drag.clock = { pickedUp }
          defer { drag.clock = clock }
          let at = try ctx.unwrap(frame(), "b's \(surface)")
          let press = r.at(at, 0.30)
          let g = await E2EDragGesture.begin(at: press, in: w, hold: 0.02)
          await g.move(to: NSPoint(x: press.x + 12, y: press.y), duration: 0.04, hz: 25)
          try ctx.require(drag.carriedSession?.draggedPosition?.tab === c && !drag.handedOff,
                          "the local lift has a valid pickup slot at c")
          if let page {
            ws.liveState.selection = [b]
            app.actions.moveTab(page, relativeTo: c, isAbove: true)
            try await ctx.waitUntil("the pickup slot moves before the inserted page", timeout: 2) {
              guard drag.slotBefore == page.id,
                    let slot = E2EViewFrames.visibleFrame(drawer ? "strip.drawerSlot" : "strip.dropSlot", in: w),
                    let inserted = drawer ? self.stripDrawerRow(page.id, in: w)
                      : E2EViewFrames.visibleFrame("strip.pill.\(page.id)", in: w) else { return false }
              return drawer ? slot.midY > inserted.midY : slot.midX < inserted.midX
            }
          }
          await g.release(hold: 0)
          try await ctx.waitUntil("the local release finishes", timeout: 2) { drag.lifted == nil }
        }

        b.collapseChildren = true
        try await ctx.waitUntil("b's \(surface) is visible", timeout: 3) { frame() != nil }
        await ctx.sleep(0.35)
        let before = app.undoChangeCount
        try await dropAtPickup()
        ctx.expect(!b.collapseChildren && child.parent === b, "the same-level drop reopens b's family")
        ctx.expectEqual(roots(), [a, b, c, d, x], "the family stays in place")
        ctx.expectEqual(app.undoChangeCount, before, "no placement change adds no Undo")

        ws.liveState.selection = [b, d]
        await ctx.sleep(0.35)
        try await dropAtPickup()
        ctx.expectEqual(roots(), [a, b, d, c, x], "the pickup slot gathers b and d above c")
        ctx.expect(child.parent === b, "b's child travels with its family")
        ctx.expectEqual(app.undoChangeCount, before + 1, "one Undo for the gathered selection")
        app.undo()
        ctx.expectEqual(roots(), [a, b, c, d, x], "Undo separates the roots again")

        ws.liveState.selection = [b, d]
        await ctx.sleep(0.35)
        try await dropAtPickup(inserting: x)
        ctx.expectEqual(roots(), [a, b, d, x, c], "the frozen selection lands before the page inserted during pickup")
      }
    }

    s.test("sidebar at the top, pickup above a divider gathers the selected member into the loose rows",
           timeout: 60, requires: requires) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e"].map { ($0, []) }, folder: ["a", "b", "c", "d", "e"])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      let (a, b, c, d) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"))
      let e = try t.page("e")
      let divider = try ctx.unwrap(app.actions.createDivider(with: [c, d], in: t.folder), "divider for c and d")
      divider.isCollapsed = false
      app.sidebar.stripDropDown = t.folder.id
      ws.liveState.selection = [b, d]
      ctx.onCleanup { ws.liveState.selection = [] }
      try await ctx.waitUntil("the loose and divider rows are visible", timeout: 3) {
        self.stripDrawerRow(b.id, in: w) != nil && self.stripDrawerRow(c.id, in: w) != nil && self.stripDrawerRow(e.id, in: w) != nil
      }
      let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      let clock = drag.clock, pickedUp = CACurrentMediaTime()
      drag.clock = { pickedUp }
      defer { drag.clock = clock }
      let row = try ctx.unwrap(self.stripDrawerRow(b.id, in: w), "b's loose row")
      let press = NSPoint(x: row.minX + row.width * 0.30, y: row.midY)
      let gesture = await E2EDragGesture.begin(at: press, in: w, hold: 0.02)
      let before = app.undoChangeCount
      await gesture.move(to: NSPoint(x: press.x + 12, y: press.y), duration: 0.04, hz: 25)
      try await ctx.waitUntil("the drawer pickup marker and divider heading are visible", timeout: 2) {
        E2EViewFrames.visibleFrame("strip.drawerSlot", in: w) != nil && drag.drawerHeaderFrames[divider.id] != nil
      }
      let slot = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.drawerSlot", in: w), "drawer pickup marker")
      let upper = try ctx.unwrap(self.stripDrawerRow(a.id, in: w), "a's loose row")
      let heading = try ctx.unwrap(drag.drawerHeaderFrames[divider.id].flatMap { drag.space?.convert($0, to: nil) }, "divider heading")
      ctx.expect(drag.slotAfter == a.id && slot.midY < upper.midY && slot.midY > heading.midY,
                 "the marker is below a and above the divider heading")
      await gesture.release(hold: 0)
      try await ctx.waitUntil("the local release finishes", timeout: 2) { drag.lifted == nil }
      ctx.expectEqual(FolderLayout.pages(in: t.folder), [a, b, d, c, e], "d joins b before the divider and e stays after it")
      ctx.expect(b.dividerID == nil && d.dividerID == nil && c.dividerID == divider.id, "the gathered pages are loose in the folder")
      ctx.expectEqual(app.undoChangeCount, before + 1, "gathering adds one Undo")
      if app.undoChangeCount == before + 1 { app.undo() }
      ctx.expectEqual(FolderLayout.pages(under: divider), [c, d], "Undo restores d to the divider")
      ctx.expectEqual(FolderLayout.pages(in: t.folder), [a, b, c, d, e], "Undo restores the two loose runs")
    }

    s.test("sidebar at the top, the gap on a pill's right lands before a folder that starts with a divider",
           timeout: 60, requires: requires) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "c", "e", "b", "z"].map { ($0, []) }, folder: ["c", "e"], inPlace: true)
      let (app, w, ws) = (t.app, t.w, t.workspace)
      let (a, b, c, e, z) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("e"), try t.page("z"))
      let divider = try ctx.unwrap(app.actions.createDivider(with: [c], in: t.folder), "divider before the loose row e")
      let r = StripMouseReview(t: t, ctx: ctx)
      @MainActor func order() -> [UUID] { SidebarStripItems.items(for: ws).map(\.id) }
      try ctx.require(order() == [a.id, t.folder.id, b.id, z.id] && FolderLayout.pages(in: t.folder) == [c, e],
                      "a, the folder starting with c, b, and z are in order")

      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      let cRow = "strip.allPages.row.\(c.id)", eRow = "strip.allPages.row.\(e.id)"
      try await ctx.waitUntil("All Pages shows both folder members", timeout: 3) {
        E2EViewFrames.frame(cRow, in: w) != nil && E2EViewFrames.frame(eRow, in: w) != nil
      }
      let first = try r.frame(cRow), last = try r.frame(eRow)
      ctx.expect(first.midY > last.midY, "All Pages lists the divider member before the trailing loose page")
      app.sidebar.stripDropDown = nil
      try await ctx.waitUntil("All Pages is closed", timeout: 3) { E2EViewFrames.frame(cRow, in: w) == nil }

      let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      let before = app.undoChangeCount
      let gesture = try await r.lift(b.id)
      await gesture.move(to: r.at(try r.pill(a.id), 0.93), duration: 0.16)
      try await ctx.waitUntil("the marker is between a and the folder", timeout: 2) {
        guard let slot = E2EViewFrames.visibleFrame("strip.dropSlot", in: w),
              let leading = E2EViewFrames.frame("strip.pill.\(a.id)", in: w),
              let following = E2EViewFrames.frame("strip.pill.\(t.folder.id)", in: w) else { return false }
        return drag.slotBefore == t.folder.id && slot.midX > leading.maxX && slot.midX < following.minX
      }
      await gesture.release(hold: 0)
      try await ctx.waitUntil("the local release finishes", timeout: 2) { drag.lifted == nil }
      ctx.expectEqual(order(), [a.id, b.id, t.folder.id, z.id], "b lands loose before the whole folder")
      ctx.expect(b.folderID == nil && c.dividerID == divider.id && e.dividerID == nil, "the drop preserves the folder's sections")
      ctx.expectEqual(app.undoChangeCount, before + 1, "the positional drop adds one Undo")
      if app.undoChangeCount == before + 1 { app.undo() }
      ctx.expectEqual(order(), [a.id, t.folder.id, b.id, z.id], "Undo restores the original pill order")
    }

    for placement in [SidebarPlacement.top, .bottom] {
      s.test("sidebar at the top and bottom, quick Side pickup beside a hidden pair at the \(placement) edge",
             timeout: 60, requires: requires) { ctx in
        let t = try await self.topStrip(ctx, tree: ["m", "b", "p", "t", "d"].map { ($0, []) }, folder: [])
        let (app, w, ws) = (t.app, t.w, t.workspace)
        let (m, b, p, target, d) = (try t.page("m"), try t.page("b"), try t.page("p"), try t.page("t"), try t.page("d"))
        app.actions.removeFolder(t.folder)
        for page in [b, p, target, d] { app.actions.toggleTabInSideView(page) }
        try ctx.require(app.actions.attach(p, to: m), "p pairs with m")
        try ctx.require(ws.allSideTabs == [b, p, target, d] && ws.secondaryTabs == [b, target, d], "p is between b and t but hidden from the Side pills")
        app.sidebarPlacement = placement
        ws.liveState.selection = [b, d]
        ctx.onCleanup { ws.liveState.selection = [] }
        try await ctx.waitUntil("b and t have visible Side pills", timeout: 3) {
          guard let source = E2EViewFrames.visibleFrame("strip.pill.\(b.id)", in: w),
                E2EViewFrames.visibleFrame("strip.pill.\(target.id)", in: w) != nil else { return false }
          return (source.midY < w.contentLayoutRect.midY) == (placement == .bottom)
        }
        await ctx.sleep(0.35)
        let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
        let clock = drag.clock, pickedUp = CACurrentMediaTime()
        drag.clock = { pickedUp }
        defer { drag.clock = clock }
        let r = StripMouseReview(t: t, ctx: ctx)
        let before = app.undoChangeCount
        let press = r.at(try r.pill(b.id), 0.30)
        let gesture = await E2EDragGesture.begin(at: press, in: w, hold: 0.02)
        await gesture.move(to: NSPoint(x: press.x + 12, y: press.y), duration: 0.04, hz: 25)
        try await ctx.waitUntil("the Side pill is picked up locally", timeout: 2) {
          drag.lifted?.entry.id == b.id && !drag.handedOff && E2EViewFrames.visibleFrame("strip.dropSlot", in: w) != nil
        }
        ctx.expect(drag.carriedSession?.draggedPosition?.tab === p, "the pickup carries the hidden page as its logical anchor",
                   "anchor \(drag.carriedSession?.draggedPosition?.tab.id.uuidString ?? "none"), trace \(StripPillDragProbe.trace.suffix(5))")
        let slot = try r.frame("strip.dropSlot"), next = try r.pill(target.id)
        ctx.expect(drag.slotBefore == target.id && slot.maxX <= next.minX + 1, "the pickup marker is before t")
        await gesture.release(hold: 0)
        try await ctx.waitUntil("the local release finishes", timeout: 2) { drag.lifted == nil }
        ctx.expectEqual(ws.secondaryTabs, [b, d, target], "the same-place release gathers d next to b")
        ctx.expect(ws.attachedSide(of: m) === p, "the hidden page still belongs to its pair")
        ctx.expectEqual(app.undoChangeCount, before + 1, "gathering adds one Undo")
        if app.undoChangeCount == before + 1 { app.undo() }
        ctx.expectEqual(ws.allSideTabs, [b, p, target, d], "Undo restores the stored order")
        ctx.expect(ws.attachedSide(of: m) === p, "Undo preserves the pair")
      }
    }

    for folderCount in [1, 2] {
      s.test("sidebar at the top, pickup stays after \(folderCount) leading empty folders", timeout: 60, requires: requires) { ctx in
        let t = try await self.topStrip(ctx, tree: ["b", "c", "d"].map { ($0, []) }, folder: ["b"], inPlace: true)
        let (app, ws) = (t.app, t.workspace)
        let (b, c, d) = (try t.page("b"), try t.page("c"), try t.page("d"))
        app.actions.takeOutOfFolder([b])
        var folders = [t.folder]
        if folderCount == 2 {
          let second = try ctx.unwrap(app.actions.createFolder(in: ws), "second empty folder")
          let row = SidebarStripRow.strip(for: ws, dragged: .folder(second))
          let gap = try ctx.unwrap(row.entries.first { $0.id == b.id }?.gapBefore, "gap after the first empty folder")
          try ctx.require(row.drop(.folder(second), at: .gap(gap), actions: app.actions), "the second empty folder moves before b")
          folders.append(second)
        }
        let leadingIDs = folders.map(\.id)
        let lastFolder = try ctx.unwrap(folders.last, "last leading empty folder")
        @MainActor func order() -> [UUID] { SidebarStripItems.items(for: ws).map(\.id) }
        try ctx.require(order() == leadingIDs + [b.id, c.id, d.id], "empty folders lead b, c and d")
        let r = StripMouseReview(t: t, ctx: ctx)
        let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
        let clock = drag.clock, pickedUp = CACurrentMediaTime()
        drag.clock = { pickedUp }
        defer { drag.clock = clock }
        ws.liveState.selection = [b, d]
        ctx.onCleanup { ws.liveState.selection = [] }
        try await ctx.waitUntil("both ends of the pickup boundary are visible", timeout: 3) {
          E2EViewFrames.visibleFrame("strip.pill.\(lastFolder.id)", in: t.w) != nil
            && E2EViewFrames.visibleFrame("strip.pill.\(b.id)", in: t.w) != nil
        }
        let before = app.undoChangeCount
        let gesture = try await r.lift(b.id, fraction: 0.30)
        let slot = try r.frame("strip.dropSlot")
        let empty = try r.pill(lastFolder.id), next = try r.pill(c.id)
        ctx.expect(drag.slotBefore == c.id && slot.minX >= empty.maxX - 1 && slot.maxX <= next.minX + 1,
                   "the marker is after the last empty folder and before c")
        await gesture.release(hold: 0)
        try await ctx.waitUntil("the local release finishes", timeout: 2) { drag.lifted == nil }
        ctx.expectEqual(order(), leadingIDs + [b.id, d.id, c.id], "the selection lands at the shown boundary")
        ctx.expectEqual(app.undoChangeCount, before + 1, "gathering adds one Undo")
        if app.undoChangeCount == before + 1 { app.undo() }
        ctx.expectEqual(order(), leadingIDs + [b.id, c.id, d.id], "Undo restores the original order")
      }
    }

    for placement in [SidebarPlacement.top, .bottom] {
      let theme = placement == .top ? "light" : "dark"
      s.test("sidebar at the top and bottom, narrow held choices at the \(placement) edge", timeout: 90, requires: requires) { ctx in
        let t = try await self.topStrip(ctx, tree: ["a", "b", "keep Main"].map { ($0, []) }, folder: [])
        let (app, w, ws) = (t.app, t.w, t.workspace)
        let r = StripMouseReview(t: t, ctx: ctx)
        let (a, b) = (try t.page("a"), try t.page("b"))
        let oldFrame = w.frame, oldScheme = app.colorScheme, oldRow = app.preferences.enableWorkspaceRow
        let prior = app.library.favorites(for: ws)
        for favorite in prior { app.library.removeFavorite(favorite) }
        ctx.onCleanup {
          for favorite in app.library.favorites(for: ws) { app.library.removeFavorite(favorite) }
          for favorite in prior { app.library.insertFavorite(favorite, in: ws.favoriteScope) }
          app.colorScheme = oldScheme
          app.preferences.enableWorkspaceRow = oldRow
          app.workspaceRowSettingChanged()
          w.setFrame(oldFrame, display: true)
        }
        app.preferences.enableWorkspaceRow = true
        app.workspaceRowSettingChanged()
        app.actions.removeFolder(t.folder)
        app.actions.togglePin(a, notify: false)
        app.actions.togglePin(b, notify: false)
        ws.title = "Weekend travel and everything to book"
        for i in 0..<6 {
          let url = try ctx.fixture("/nav/b.html", ["favorite": String(i)])
          _ = try ctx.unwrap(app.actions.addFavorite(url: url, title: "Favorite \(i)", open: false), "favorite \(i)")
        }
        app.sidebarPlacement = placement
        app.colorScheme = placement == .top ? .light : .dark
        try await PixelScreen.moveToTwoX(w, ctx)
        await ctx.sleep(0.45)
        let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
        // The adjoining button clusters compact on the first resize and give some space back to the pills.
        for _ in 0..<4 where !(100...135).contains(drag.pillsRect.width) {
          var window = w.frame
          let width = window.width + 120 - drag.pillsRect.width
          if width < Metrics.windowMinSize.width, window.width == Metrics.windowMinSize.width {
            ws.title = (ws.title ?? "Weekend travel") + " plans"
          } else {
            window.size.width = max(Metrics.windowMinSize.width, width)
            w.setFrame(window, display: true)
          }
          await ctx.sleep(0.25)
        }
        try ctx.require((100...135).contains(drag.pillsRect.width), "favorites leave a narrow pill viewport", "width \(drag.pillsRect.width)")
        let gesture = try await r.lift(a.id)
        let pill = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pill.\(b.id)", in: w), "visible target pill")
        await gesture.move(to: r.at(pill), duration: 0.16)
        await ctx.sleep(0.32)
        if PixelScreen.wantsTwoX { ctx.capture(w, "narrow-chooser-\(theme)-held") }
        try await ctx.waitUntil("both choices fit in the crowded bar", timeout: 2) {
          E2EViewFrames.visibleFrame("strip.dropChoice.folder", in: w) != nil
            && E2EViewFrames.visibleFrame("strip.dropChoice.subpage", in: w) != nil
        }
        let choice = placement == .top ? "folder" : "subpage"
        await gesture.move(to: r.at(try r.frame("strip.dropChoice.\(choice)")), duration: 0.08)
        try await ctx.waitUntil("the compact \(choice) choice lights", timeout: 2) {
          StripPillDragProbe.target.hasPrefix(choice == "folder" ? "folderWith" : "subpageOf")
        }
        if PixelScreen.wantsTwoX { ctx.capture(w, "narrow-chooser-\(theme)-selected") }
        await gesture.release(hold: 0)
        ctx.expect(choice == "folder" ? a.folderID != nil && a.folderID == b.folderID : a.parent === b,
                   "release commits the choice that was lit")
        app.sidebar.renamingFolderItemID = nil
      }
    }

    s.test("sidebar at the top, the chooser seam drops on the closer choice", timeout: 60, requires: requires) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let (a, c) = (try t.page("a"), try t.page("c"))
      let drag = try ctx.unwrap(t.app.dragController.strip?.row.drag, "strip drag")
      let space = try ctx.unwrap(drag.space, "strip space")
      t.app.actions.removeFolder(t.folder)
      let before = StripProofState(t)
      let gesture = try await r.lift(a.id)
      await gesture.move(to: r.at(try r.pill(c.id), 0.42), duration: 0.18)
      try await ctx.waitUntil("both choices are drawn over c", timeout: 3) {
        drag.pageDropOffer?.pageID == c.id
          && E2EViewFrames.visibleFrame("strip.dropChoice.folder", in: t.w) != nil
          && E2EViewFrames.visibleFrame("strip.dropChoice.subpage", in: t.w) != nil
      }
      let folder = try r.frame("strip.dropChoice.folder"), subpage = try r.frame("strip.dropChoice.subpage")
      let seam = NSPoint(x: (folder.maxX + subpage.minX) / 2 + 1, y: folder.midY)
      await gesture.move(to: seam, duration: 0.08)
      try await ctx.waitUntil("the half of the seam nearest Subpage lights Subpage", timeout: 2) {
        let tracked = space.convert(drag.pointer, to: nil)
        return hypot(tracked.x - seam.x, tracked.y - seam.y) < 1
          && drag.chosenSubpageParent === c
      }
      await gesture.release(hold: 0)
      try await ctx.waitUntil("the posted release finishes the drag", timeout: 2) { drag.lifted == nil }
      ctx.expect(a.parent === c && a.folderID == nil && t.workspace.section(of: a) == .main,
                 "the seam release files a under c in Main")
      before.undo(in: t, ctx: ctx)
    }

    s.test("sidebar at the top, the wheel moves a lit chooser off its target", timeout: 60, requires: requires) { ctx in
      let names = (0..<44).map { "page\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
      let (app, w) = (t.app, t.w)
      let r = StripMouseReview(t: t, ctx: ctx)
      let (a, b) = (try t.page(names[0]), try t.page(names[6]))
      let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      let clock = drag.clock
      var now = CACurrentMediaTime()
      drag.clock = { now }
      defer { drag.clock = clock }
      app.actions.removeFolder(t.folder)
      let gesture = try await r.lift(a.id)
      let space = try ctx.unwrap(drag.space, "strip space")
      let bFrame = try ctx.unwrap(drag.stripFrames[b.id], "b during the lift")
      await gesture.move(to: space.convert(r.at(bFrame), to: nil), duration: 0.025, hz: 20)
      try await ctx.waitUntil("the pointer starts a hold on b", timeout: 2) {
        drag.stripFrames[b.id]?.contains(drag.pointer) == true && StripPillDragProbe.waitingOnPage
      }
      now += TabDragSession.attachDwell + 0.01
      drag.retrack(scrolled: false)
      try await ctx.waitUntil("the chooser opens over b", timeout: 2) {
        drag.pageDropOffer?.pageID == b.id && E2EViewFrames.visibleFrame("strip.dropChoice.subpage", in: w) != nil
      }
      let point = r.at(try r.frame("strip.dropChoice.subpage"))
      await gesture.move(to: point, duration: 0.08)
      try await ctx.waitUntil("Subpage for b lights", timeout: 2) { drag.chosenSubpageParent === b }
      let old = try ctx.unwrap(drag.stripFrames[b.id], "b's frame before the wheel")
      let scrollPoint = r.at(try r.pill(b.id))
      E2EInput.scroll(dy: -6, at: scrollPoint, in: w, precise: false, via: .send)
      try await ctx.waitUntil("the wheel moves b, which stays visible", timeout: 2) {
        drag.stripFrames[b.id].map { $0.minX < old.minX - old.width } == true
      }
      let under = space.convert(point, from: nil)
      let pillY = space.convert(scrollPoint, from: nil).y
      @MainActor func otherPillAtPointer() -> Bool {
        drag.stripFrames.contains { $0.key != b.id && $0.value.contains(CGPoint(x: under.x, y: pillY)) }
      }
      // A whole wheel tick can stop in the gap between pills. Keep the pointer still while a pill comes under it.
      for _ in 0..<3 where !otherPillAtPointer() {
        E2EInput.scroll(dy: -1, at: scrollPoint, in: w, precise: false, via: .send)
      }
      try ctx.require(otherPillAtPointer() && drag.stripFrames[b.id] != nil, "another pill is at the pointer while b is still visible")
      ctx.expect(drag.pageDropOffer == nil, "the moved chooser closes before a new hold can settle")
      await gesture.release(hold: 0)
      try await ctx.waitUntil("the release finishes", timeout: 2) { drag.lifted == nil }
      ctx.expect(a.parent == nil && a.folderID == nil, "releasing without a new hold does not file the page")
    }
  }

  @MainActor
  private func stripDrawerRow(_ page: UUID, in window: NSWindow) -> CGRect? {
    guard let drawer = E2EViewFrames.visibleFrame("strip.drawer", in: window) else { return nil }
    return E2EViewFrames.frames("strip.pill.\(page.uuidString)", in: window)
      .first { drawer.contains(NSPoint(x: $0.midX, y: $0.midY)) }
  }
}
