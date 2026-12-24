#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  func addTopStripPlacementTests(_ s: E2ESuite) {
    let requirements: Set<E2ERequirement> = [.shellDriver, .fixtures]
    addTopStripPickupAndChooserRegressions(s, requires: requirements)
    addTopStripVerticalReturns(s, requires: requirements.union([.foreground]))

    for placement in [SidebarPlacement.top, .bottom] {
      for folder in [true, false] {
        let choice = folder ? "folder" : "subpage"
        let edge = placement == .top ? "top" : "bottom"
        let theme = folder ? "light" : "dark"
        s.test("sidebar at the top and bottom, held pill choice: \(edge) \(choice)",
               timeout: 90, requires: requirements) { ctx in
          let t = try await self.topStrip(ctx, tree: [("Inbox", []), ("Travel plans", []), ("Reading list", [])], folder: [])
          let r = StripMouseReview(t: t, ctx: ctx)
          let (source, target) = (try t.page("Inbox"), try t.page("Travel plans"))
          let scheme = t.app.colorScheme
          let frame = t.w.frame
          ctx.onCleanup {
            t.app.colorScheme = scheme
            t.app.sidebar.renamingFolderItemID = nil
            if PixelScreen.wantsTwoX { t.w.setFrame(frame, display: true) }
          }
          t.workspace.removeFolder(t.folder)
          t.app.sidebarPlacement = placement
          t.app.colorScheme = folder ? .light : .dark
          try await PixelScreen.moveToTwoX(t.w, ctx)
          await ctx.sleep(0.3)
          let drag = try await r.lift(source.id)
          let receiver = try r.pill(target.id)
          await drag.move(to: r.at(receiver), duration: 0.1)
          try await ctx.waitUntil("the hold on the page settles", timeout: 3) { StripPillDragProbe.holdReady }

          try await ctx.waitUntil("both choices are visible on the held pill", timeout: 3) {
            E2EViewFrames.frame("strip.dropChoice.folder", in: t.w) != nil
              && E2EViewFrames.frame("strip.dropChoice.subpage", in: t.w) != nil
          }
          let hit = try r.frame("strip.dropChoice.\(choice)")
          let bounds = try ctx.unwrap(t.w.contentView, "window content")
          for name in ["folder", "subpage"] {
            let button = try r.frame("strip.dropChoice.\(name)")
            ctx.expect(bounds.convert(bounds.bounds, to: nil).contains(button), "\(name) stays fully in the window")
            let heldPill = try r.pill(target.id)
            ctx.expect(placement == .top ? button.maxY <= heldPill.minY : button.minY >= heldPill.maxY,
                       "\(name) sits on the page side of the held pill")
          }
          await drag.move(to: r.at(hit), duration: 0.12)
          let projection = StripPillDragProbe.trace.suffix(8)
          ctx.log("\(edge) \(choice): held pill \(try r.pill(target.id)), choice \(hit), projection \(projection)")
          try await ctx.waitUntil("the \(choice) target is lit", timeout: 3) {
            StripPillDragProbe.target.hasPrefix(folder ? "folderWith" : "subpageOf")
          }
          if PixelScreen.wantsTwoX {
            await ctx.sleep(0.2)
            ctx.capture(t.w, "held-pill-\(edge)-\(theme)")
          }
          await drag.release()
          if folder {
            try await ctx.waitUntil("the two pages are in the new folder", timeout: 3) {
              source.folderID != nil && source.folderID == target.folderID && source.parent == nil
            }
          } else {
            try await ctx.waitUntil("the source is now the target's subpage", timeout: 3) {
              source.parent === target && source.folderID == nil
            }
          }
        }
      }
    }

    s.test("sidebar at the top, a gap between pins stays pinned with the rule clipped to the right",
           timeout: 90, requires: requirements) { ctx in
      let names = (1...60).map { "pin\($0)" }
      let t = try await self.topStrip(ctx, tree: (names + ["side"]).map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      let pins = try names.map { try t.page($0) }
      for pin in pins { t.app.actions.togglePin(pin, notify: false) }
      let side = try t.page("side")
      t.app.actions.toggleTabInSideView(side)
      let source = pins[8]
      await ctx.sleep(0.4)
      let firstID = "strip.pill.\(pins[0].id.uuidString)"
      let view = try ctx.unwrap(E2EViewFrames.taggedView(firstID, in: t.w), "the first pin")
      let scroll = try ctx.unwrap(view.enclosingScrollView, "the pinned scroll view")
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
      let drag = try await r.lift(source.id)
      let original = r.pinned
      for _ in 0..<3 {
        let first = try r.pill(pins[0].id), second = try r.pill(pins[1].id)
        await drag.move(to: NSPoint(x: (first.maxX + second.minX) / 2, y: first.midY), duration: 0.08)
      }
      try ctx.require(E2EViewFrames.visibleFrame("strip.pinnedRule", in: t.w) == nil, "the rule is offscreen")
      try ctx.require(StripPillDragProbe.slotInPinned, "the inter-pin gap offers a pinned slot")
      await drag.release()
      try await ctx.waitUntil("the source is between the first two pins", timeout: 3) {
        r.pinned.prefix(3).elementsEqual([pins[0].id, source.id, pins[1].id])
      }
      ctx.expect(source.pinned && source.pinnedURL != nil && side.displayInSideView, "the source stays pinned and Side stays put")
      t.app.undo()
      try await ctx.waitUntil("Undo restores exact pin order", timeout: 3) { r.pinned == original }
    }

    s.test("sidebar at the top, section headers use the next row and past the last pill is blank",
           timeout: 90, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "s1", "s2"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let (app, ws) = (t.app, t.workspace)
      let (a, b, c, s1, s2) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("s1"), try t.page("s2"))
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
      app.actions.toggleTabInSideView(s2)
      await ctx.sleep(0.25)

      let main = try await r.lift(c.id)
      await main.move(to: r.at(try r.frame("strip.mainLabel")), duration: 0.24)
      await main.release()
      try await ctx.waitUntil("the Classic Main header puts the page first", timeout: 3) { ws.primaryTabs.first === c }

      let side = try await r.lift(s2.id, dx: -12)
      await side.move(to: r.at(try r.frame("strip.sideLabel")), duration: 0.24)
      // Leaving the pickup closes its slot and the row widens again, moving the label: aim at where it is now.
      for _ in 0..<3 { await side.move(to: r.at(try r.frame("strip.sideLabel")), duration: 0.08) }
      await side.release()
      try await ctx.waitUntil("the Classic Side header puts the page first", timeout: 3) { ws.secondaryTabs.first === s2 }

      PinnedSection.isEnabled = true
      app.actions.togglePin(a, notify: false)
      var hidden = buttons
      hidden.set(.newPageRow, hidden: true)
      app.preferences.buttonLayout = hidden
      await ctx.sleep(0.25)
      let overPin = try await r.lift(b.id, dx: -12)
      await overPin.move(to: r.at(try r.frame("strip.mainLabel")), duration: 0.24)
      await overPin.release()
      try await ctx.waitUntil("the hidden-create header hits the first pin", timeout: 3) { r.pinned == [b.id, a.id] }

      let beyond = try await r.lift(s2.id)
      for _ in 0..<3 {
        let last = try r.pill(s1.id)
        await beyond.move(to: NSPoint(x: last.maxX + 5, y: last.midY), duration: 0.08)
      }
      try ctx.require(StripPillDragProbe.target.isEmpty, "five points after the last pill show no target")
      await beyond.release()
      ctx.expect(ws.secondaryTabs.map(\.id) == [s2.id, s1.id], "a blank release preserves Side order")
    }

    s.test("sidebar at the top, Main's header visits the leading empty folder",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "moving", "side"].map { ($0, []) }, folder: ["a"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      let a = try t.page("a"), moving = try t.page("moving"), side = try t.page("side")
      let pinnedMode = PinnedSection.isEnabled
      ctx.onCleanup { PinnedSection.isEnabled = pinnedMode }
      PinnedSection.isEnabled = false
      t.app.actions.takeOutOfFolder([a])
      t.app.actions.toggleTabInSideView(side)
      await ctx.sleep(0.25)
      let drag = try await r.lift(moving.id)
      await drag.move(to: r.at(try r.frame("strip.mainLabel")), duration: 0.24)
      try await ctx.waitUntil("the header offers the folder face", timeout: 3) {
        StripPillDragProbe.target.hasPrefix("folder(")
      }
      await drag.release()
      ctx.expect(moving.folderID == t.folder.id && moving.parent == nil, "the header files the page inside the leading folder")
    }

    s.test("sidebar at the top, Main's ordinary header shows its slot after a leading empty folder",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["first", "moving", "side"].map { ($0, []) }, folder: ["first"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      let first = try t.page("first"), moving = try t.page("moving"), side = try t.page("side")
      let buttons = t.app.preferences.buttonLayout
      let pinnedMode = PinnedSection.isEnabled
      ctx.onCleanup {
        t.app.preferences.buttonLayout = buttons
        PinnedSection.isEnabled = pinnedMode
      }
      PinnedSection.isEnabled = true
      t.app.preferences.buttonLayout = .standard
      t.app.actions.takeOutOfFolder([first])
      t.app.actions.toggleTabInSideView(side)
      await ctx.sleep(0.3)
      @MainActor func ids() -> [UUID] { SidebarStripItems.items(for: t.workspace).map(\.id) }
      try ctx.require(ids() == [t.folder.id, first.id, moving.id, side.id], "empty folder, first loose page, source and Side")
      let drag = try await r.lift(moving.id)
      let header = try r.frame("strip.mainLabel")
      await drag.move(to: r.at(header), duration: 0.025, hz: 20)
      try await ctx.waitUntil("the ordinary Main header draws a slot", timeout: 2) {
        E2EViewFrames.frame("strip.dropSlot", in: t.w) != nil
      }
      let slot = try r.frame("strip.dropSlot")
      let empty = try r.pill(t.folder.id), neighbor = try r.pill(first.id)
      ctx.expect(slot.minX >= empty.maxX - 1 && slot.maxX <= neighbor.minX + 1,
                 "the header's slot stands between the empty folder and the first loose page")
      await drag.release(hold: 0)
      try await ctx.waitUntil("the page lands immediately after the empty folder", timeout: 2) {
        ids() == [t.folder.id, moving.id, first.id, side.id]
      }
      ctx.expect(moving.folderID == nil && moving.parent == nil, "the header leaves the page at root level")
    }

    s.test("sidebar at the top, a sticky Side heading takes the first exposed Side pill",
           timeout: 90, requires: requirements) { ctx in
      let names = (1...60).map { "side\($0)" }
      let t = try await self.topStrip(ctx, tree: (["main"] + names).map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      t.app.actions.togglePin(try t.page("main"), notify: false)
      let pages = try names.map { try t.page($0) }
      for page in pages { t.app.actions.toggleTabInSideView(page) }
      let source = try ctx.unwrap(t.workspace.secondaryTabs.last, "the last Side page")
      t.app.actions.goToTab(source)
      await ctx.sleep(0.4)
      let view = try ctx.unwrap(E2EViewFrames.taggedView("strip.pill.\(source.id.uuidString)", in: t.w), "the last Side pill")
      let scroll = try ctx.unwrap(view.enclosingScrollView, "the Side pill's scroll view")
      let content = try ctx.unwrap(scroll.documentView, "the pill row")
      scroll.contentView.scroll(to: NSPoint(x: content.bounds.width - scroll.contentView.bounds.width, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      let drag = try await r.lift(source.id, dx: -12)
      let header = try r.frame("strip.sideLabel.stuck")
      ctx.expect(E2EViewFrames.visibleFrame("strip.pin.stuck", in: t.w) == nil, "sticky Side offers no Pin box")
      let first = try ctx.unwrap(t.workspace.secondaryTabs.first { page in
        guard page !== source, let frame = E2EViewFrames.frame("strip.pill.\(page.id.uuidString)", in: t.w) else { return false }
        return frame.minX >= header.maxX
          && E2EViewFrames.visibleFrame("strip.pill.\(page.id.uuidString)", in: t.w) != nil
      }, "the first wholly exposed Side pill")
      await drag.move(to: r.at(header), duration: 0.025, hz: 20)
      try await ctx.waitUntil("the slot is directly before the exposed Side pill", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.dropSlot", in: t.w),
              let frame = E2EViewFrames.frame("strip.pill.\(first.id.uuidString)", in: t.w) else { return false }
        return abs(frame.minX - slot.maxX - StripPills.cellSpacing) < 1  // the strip's cells, not the column's row gap
      }
      await drag.release(hold: 0)
      try await ctx.waitUntil("the released page precedes that Side pill", timeout: 3) {
        guard let index = t.workspace.secondaryTabs.firstIndex(of: first), index > 0 else { return false }
        return t.workspace.secondaryTabs[index - 1] === source
      }
    }

    s.test("sidebar at the top, the visible divider beside the empty Pin cell pins the page",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      let source = try t.page("b")
      let drag = try await r.lift(source.id)
      try ctx.require(r.pinned.isEmpty && E2EViewFrames.frame("strip.pin.cell", in: t.w) != nil, "the empty pinned section is visible")
      for _ in 0..<3 {
        let rule = try r.rule()
        await drag.move(to: NSPoint(x: rule.midX, y: rule.midY), duration: 0.09)
      }
      try await ctx.waitUntil("the empty section's line is the active Pin target", timeout: 3) { StripPillDragProbe.overPin }
      await drag.release()
      try await ctx.waitUntil("the page is pinned by the line", timeout: 3) { r.pinned == [source.id] }
    }

    s.test("sidebar at the top, moving back onto the slot resets page and folder holds",
           timeout: 90, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "f1", "f2", "moving"].map { ($0, []) },
                                    folder: ["f1", "f2"])
      let r = StripMouseReview(t: t, ctx: ctx)
      let a = try t.page("a"), b = try t.page("b"), moving = try t.page("moving")
      for targetID in [a.id, t.folder.id] {
        let drag = try await r.lift(moving.id)
        let bFrame = try r.pill(b.id)
        await drag.move(to: NSPoint(x: bFrame.minX - 1, y: bFrame.midY), duration: 0.16)
        let slot = try r.frame("strip.dropSlot")
        await drag.move(to: r.at(try r.pill(targetID)), duration: 0.025, hz: 20)
        try ctx.require(!StripPillDragProbe.holdReady, "the first visit is brief")
        await drag.move(to: r.at(slot), duration: 0.025, hz: 20)
        await drag.hover(0.68)
        try ctx.require(t.app.sidebar.stripDropDown == nil, "waiting on the slot never springs the folder")
        await drag.move(to: r.at(try r.pill(targetID)), duration: 0.025, hz: 20)
        try ctx.require(!StripPillDragProbe.holdReady, "the second visit starts a fresh hold")
        await drag.release(hold: 0)
        ctx.expect(moving.folderID == nil, "release before the fresh hold settles uses the loose slot")
      }
    }

    s.test("sidebar at the top, the lower rim of a loose drawer row stays ahead of the divider",
           timeout: 90, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["loose", "peek", "member", "moving"].map { ($0, []) },
                                    folder: ["loose", "peek", "member"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      let (loose, peek, member, moving) = (try t.page("loose"), try t.page("peek"), try t.page("member"), try t.page("moving"))
      let divider = PageDivider(name: "Details", isCollapsed: true)
      t.folder.insertDivider(divider, at: 0)
      let membership = FolderMembership(folderID: t.folder.id, dividerID: divider.id)
      peek.setMembership(membership)
      member.setMembership(membership)
      t.folder.isCollapsed = true
      FolderLayout.normalize(t.workspace)
      t.app.actions.goToTab(peek)
      t.app.sidebar.stripDropDown = t.folder.id
      let original = FolderLayout.pages(under: divider).map(\.id)
      try await ctx.waitUntil("the collapsed divider exposes its shown page", timeout: 3) {
        E2EViewFrames.frame("strip.pill.\(peek.id.uuidString)", in: t.w) != nil
      }
      let lower = try await r.lift(moving.id)
      let looseFrame = try r.pill(loose.id)
      await lower.move(to: NSPoint(x: looseFrame.midX, y: lower.position.y), duration: 0.22)
      let rim = try r.pill(loose.id)
      await lower.move(to: NSPoint(x: rim.midX, y: rim.minY + 5), duration: 0.025, hz: 20)
      await lower.release(hold: 0)
      try await ctx.waitUntil("the loose row's lower rim stays above the divider", timeout: 3) {
        FolderLayout.pages(in: t.folder).map(\.id) == [loose.id, moving.id] + original
          && moving.folderID == t.folder.id && moving.dividerID == nil && moving.parent == nil
      }
      t.app.undo()
      try await ctx.waitUntil("Undo takes the root out of the folder again", timeout: 3) {
        moving.folderID == nil && E2EViewFrames.frame("strip.pill.\(moving.id.uuidString)", in: t.w) != nil
      }
    }

    s.test("sidebar at the top, vertical motion inside the inline Pin cell does not arm it",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "favorite"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      let source = try t.page("a")
      let favorite = try t.page("favorite")
      try ctx.require(t.app.actions.makeFavorite(favorite), "the existing Favorite keeps the two targets apart")
      ctx.onCleanup { t.app.actions.unfavorite(favorite, into: t.workspace) }
      await ctx.sleep(0.3)
      let drag = try await r.lift(source.id, fraction: 0.18)
      await ctx.sleep(0.32)
      let cell = try r.frame("strip.pin.cell")
      let to = NSPoint(x: drag.position.x, y: drag.position.y - 9)
      try ctx.require(cell.contains(drag.position) && cell.contains(to), "both points are inside the inline Pin cell")
      await drag.move(to: to, duration: 0.09)
      ctx.expect(!StripPillDragProbe.overPin, "vertical travel does not arm Pin")
      await drag.release(hold: 0)
      ctx.expect(!source.pinned, "letting go after vertical travel keeps the page loose")
    }

    s.test("sidebar at the top, a favorite can go straight from its well to the Pin cell",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      let favorite = try ctx.unwrap(t.app.actions.addFavorite(url: try ctx.fixture("/nav/c.html"), title: "Pin me", open: false),
                                    "the source Favorite")
      ctx.onCleanup { if favorite.isFavorite { t.app.library.removeFavorite(favorite) } }
      let tileID = "strip.favorite.\(favorite.id.uuidString)"
      try await ctx.waitUntil("the Favorite tile appears", timeout: 3) { E2EViewFrames.frame(tileID, in: t.w) != nil }
      let tile = try r.frame(tileID)
      let start = NSPoint(x: tile.minX + 3, y: tile.midY)
      let drag = await E2EDragGesture.begin(at: start, in: t.w)
      await drag.move(to: NSPoint(x: start.x + 12, y: start.y), duration: 0.1)
      try await ctx.waitUntil("the carried Favorite exposes the Pin cell", timeout: 3) {
        E2EViewFrames.frame("strip.pin.cell", in: t.w) != nil
      }
      let cell = try r.frame("strip.pin.cell")
      await drag.move(to: r.at(cell), duration: 0.025, hz: 20)
      ctx.expect(StripPillDragProbe.overPin, "Pin accepts the Favorite on its first hit outside the well")
      await drag.release(hold: 0)
      try await ctx.waitUntil("the Favorite becomes a pinned page", timeout: 3) {
        !favorite.isFavorite && favorite.workspace === t.workspace && favorite.pinned
      }
    }

    s.test("sidebar at the top, a favorite uses the visible half of a clipped pill",
           timeout: 60, requires: requirements) { ctx in
      let names = (1...40).map { "page\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let target = try t.page(names[24])
      let buttons = t.app.preferences.buttonLayout
      var hidden = buttons
      hidden.set(.newPageRow, hidden: true)
      t.app.preferences.buttonLayout = hidden
      t.app.actions.removeFolder(t.folder)
      let favorite = try ctx.unwrap(t.app.actions.addFavorite(url: try ctx.fixture("/nav/c.html"),
                                                               title: "Clipped drop", open: false), "the source Favorite")
      ctx.onCleanup {
        t.app.preferences.buttonLayout = buttons
        if favorite.isFavorite { t.app.library.removeFavorite(favorite) }
      }
      let tileID = "strip.favorite.\(favorite.id.uuidString)"
      try await ctx.waitUntil("the Favorite tile appears", timeout: 3) { E2EViewFrames.frame(tileID, in: t.w) != nil }
      let tile = try r.frame(tileID)
      let start = NSPoint(x: tile.minX + 3, y: tile.midY)
      let drag = await E2EDragGesture.begin(at: start, in: t.w)
      await drag.move(to: NSPoint(x: start.x + 12, y: start.y), duration: 0.1)
      await drag.move(to: NSPoint(x: start.x + 12, y: start.y - 75), duration: 0.15)
      try await ctx.waitUntil("the Favorite has no target over content", timeout: 3) {
        StripPillDragProbe.target.isEmpty && E2EViewFrames.frame("strip.draggedPill", in: t.w) != nil
      }
      let first = try t.page(names[0])
      let view = try ctx.unwrap(E2EViewFrames.taggedView("strip.pill.\(first.id.uuidString)", in: t.w), "the first pill view")
      let scroll = try ctx.unwrap(view.enclosingScrollView, "the pill scroll view")
      let clip = scroll.contentView
      let viewport = clip.convert(clip.bounds, to: nil)
      let full = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(target.id.uuidString)", in: t.w, pastLeftEdge: true),
                                "the full frame of the offscreen target")
      let delta = full.midX - viewport.maxX - 3
      clip.scroll(to: NSPoint(x: clip.bounds.minX + delta, y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      let row = try r.pill(target.id)
      let release = NSPoint(x: viewport.maxX + 6, y: row.midY)
      try ctx.require(row.minX < viewport.maxX && viewport.maxX < row.midX && row.midX < release.x,
                      "the overhang is over the hidden half of a visible leading half")
      await drag.move(to: release, duration: 0.025, hz: 20)
      await drag.release(hold: 0)
      try ctx.require(!favorite.isFavorite && favorite.parent == nil, "the scroll overhang accepts a level drop")
      let order = t.workspace.primaryTabs.map(\.id)
      let targetIndex = try ctx.unwrap(order.firstIndex(of: target.id), "the target's saved position")
      ctx.expect(targetIndex > 0 && order[targetIndex - 1] == favorite.id,
                 "the Favorite lands before the visible half of the pill")
    }

    s.test("sidebar at the top, a Favorite uses the visible half of a clipped drawer row",
           timeout: 60, requires: requirements) { ctx in
      let names = (1...28).map { "member\($0)" }
      let t = try await self.topStrip(ctx, tree: (["outside"] + names).map { ($0, []) }, folder: names)
      let r = StripMouseReview(t: t, ctx: ctx)
      let target = try t.page(names[10])
      let favorite = try ctx.unwrap(t.app.actions.addFavorite(url: try ctx.fixture("/nav/c.html"),
                                                               title: "Drawer drop", open: false), "the source Favorite")
      ctx.onCleanup { if favorite.isFavorite { t.app.library.removeFavorite(favorite) } }
      t.app.sidebar.stripDropDown = t.folder.id
      let rowID = "strip.pill.\(target.id.uuidString)"
      let tileID = "strip.favorite.\(favorite.id.uuidString)"
      try await ctx.waitUntil("the drawer and Favorite tile appear", timeout: 3) {
        E2EViewFrames.taggedView(rowID, in: t.w) != nil && E2EViewFrames.frame(tileID, in: t.w) != nil
      }
      let tile = try r.frame(tileID)
      let start = NSPoint(x: tile.minX + 3, y: tile.midY)
      let drag = await E2EDragGesture.begin(at: start, in: t.w)
      await drag.move(to: NSPoint(x: start.x + 12, y: start.y), duration: 0.1)
      await drag.move(to: NSPoint(x: start.x + 12, y: try r.frame("strip.drawer").minY - 48), duration: 0.15)
      try await ctx.waitUntil("the Favorite has no target over content", timeout: 2) {
        StripPillDragProbe.target.isEmpty && E2EViewFrames.frame("strip.draggedPill", in: t.w) != nil
      }
      let view = try ctx.unwrap(E2EViewFrames.taggedView(rowID, in: t.w), "the full drawer row")
      let scroll = try ctx.unwrap(view.enclosingScrollView, "the drawer scroll view")
      let clip = scroll.contentView
      let viewport = clip.convert(clip.bounds, to: nil)
      let offscreen = try r.pill(target.id)
      let delta = viewport.maxY + 3 - offscreen.midY
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
      scroll.reflectScrolledClipView(clip)
      let row = try r.pill(target.id)
      let release = NSPoint(x: r.at(row, 0.33).x, y: viewport.maxY + 6)
      try ctx.require(row.minY < viewport.maxY && viewport.maxY < row.midY && row.midY < release.y,
                      "only the lower half is visible and the overhang reaches the hidden upper half")
      await drag.move(to: release, duration: 0.025, hz: 20)
      await drag.release(hold: 0)
      try ctx.require(!favorite.isFavorite && favorite.folderID == t.folder.id && favorite.parent == nil,
                      "the drawer's scroll overhang accepts a level drop")
      let order = FolderLayout.rootPages(in: t.folder)
      let targetIndex = try ctx.unwrap(order.firstIndex(of: target), "the target's saved position")
      ctx.expect(order.indices.contains(targetIndex + 1) && order[targetIndex + 1] === favorite,
                 "the Favorite lands after the visible lower half of the row")
    }

    s.test("sidebar at the top, a pin stays pinned on the rule and unpins outside its Main edge",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "side"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      let a = try t.page("a"), b = try t.page("b"), side = try t.page("side")
      t.app.actions.togglePin(a, notify: false)
      t.app.actions.togglePin(b, notify: false)
      t.app.actions.toggleTabInSideView(side)
      let original = r.pinned
      await ctx.sleep(0.3)
      for fraction in [0.25, 0.75, 1.25] {
        let drag = try await r.lift(a.id, dx: -12)
        let line = try r.rule()
        await drag.move(to: NSPoint(x: line.maxX + 15, y: line.midY), duration: 0.20)
        for _ in 0..<3 {
          let current = try r.rule()
          await drag.move(to: NSPoint(x: current.minX + current.width * fraction, y: current.midY), duration: 0.08)
        }
        let live = try r.rule()
        let offset = drag.position.x - live.minX
        try ctx.require(abs(offset - live.width * fraction) < 0.2, "release is at the measured position by the rule")
        await drag.release(hold: 0)
        if fraction < 1 {
          try ctx.require(r.pinned == original, "both points inside the rule preserve the pin order")
        } else {
          ctx.expect(!a.pinned && a.pinnedURL == nil && !a.displayInSideView && b.pinned && side.displayInSideView,
                     "just outside the rule, the page lands in loose Main")
        }
      }
    }

    s.test("sidebar at the top, quick pickup from an only divider page leaves the loose drop area unlit",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["outside", "inside"].map { ($0, []) }, folder: ["inside"])
      let r = StripMouseReview(t: t, ctx: ctx)
      let inside = try t.page("inside")
      let divider = PageDivider(name: "Details", isCollapsed: false)
      t.folder.insertDivider(divider, at: 0)
      inside.setMembership(FolderMembership(folderID: t.folder.id, dividerID: divider.id))
      FolderLayout.normalize(t.workspace)
      t.app.sidebar.stripDropDown = t.folder.id
      try await ctx.waitUntil("the divider member appears", timeout: 3) {
        E2EViewFrames.frame("strip.pill.\(inside.id.uuidString)", in: t.w) != nil
      }
      let start = r.at(try r.pill(inside.id), 0.33)
      let drag = await E2EDragGesture.begin(at: start, in: t.w)
      await drag.move(to: NSPoint(x: start.x + 12, y: start.y), duration: 0.025, hz: 20)
      let area = try ctx.unwrap(E2EViewFrames.taggedView("strip.drawer.dropArea", in: t.w)?.superview as? StripFolderDropArea,
                                "the projected-empty loose drop area")
      ctx.expect(!area.isHidden && !area.isLit, "the home reservation does not light the loose drop area")
      await drag.release(hold: 0)
      ctx.expect(inside.folderID == t.folder.id && inside.dividerID == divider.id,
                 "quick release preserves the page's exact divider membership")
    }

    s.test("sidebar at the top, the reservation follows a drawer pickup into shared tracking",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "moving", "c", "outside"].map { ($0, []) },
                                    folder: ["b", "moving", "c"])
      let r = StripMouseReview(t: t, ctx: ctx)
      let moving = try t.page("moving"), c = try t.page("c")
      t.app.sidebar.stripDropDown = t.folder.id
      try await ctx.waitUntil("the source drawer is open", timeout: 3) {
        E2EViewFrames.frame("strip.pill.\(moving.id.uuidString)", in: t.w) != nil
      }
      let drag = try await r.lift(moving.id)
      let drawer = try r.frame("strip.drawer")
      await drag.move(to: NSPoint(x: 1, y: drawer.minY - 72), duration: 0.25)
      try await ctx.waitUntil("the shared page drag owns the pointer", timeout: 3) { t.app.sidebar.tabDrag != nil }
      let slot = try ctx.unwrap(E2EViewFrames.taggedView("strip.drawerSlot", in: t.w)?.superview as? StripDropSlot,
                                "the drawer's source reservation")
      ctx.expect(!slot.lit && E2EViewFrames.frame("strip.dropSlot", in: t.w) == nil, "only the drawer's slot reserves the pickup")
      let reservation = try r.frame("strip.drawerSlot")
      let next = try r.pill(c.id)
      ctx.expect(reservation.minY >= next.maxY - 1, "the reservation sits before the next member")
      await drag.release()
      ctx.expect(moving.folderID == t.folder.id, "neutral release leaves the source in its folder")
    }

    s.test("sidebar at the top, a drawer reservation stays below its own divider heading",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["outside", "moving", "later"].map { ($0, []) }, folder: ["moving", "later"])
      let r = StripMouseReview(t: t, ctx: ctx)
      let moving = try t.page("moving"), later = try t.page("later")
      let first = PageDivider(name: "First", isCollapsed: false)
      let second = PageDivider(name: "Second", isCollapsed: false)
      t.folder.insertDivider(first, at: 0)
      t.folder.insertDivider(second, at: 1)
      moving.setMembership(FolderMembership(folderID: t.folder.id, dividerID: first.id))
      later.setMembership(FolderMembership(folderID: t.folder.id, dividerID: second.id))
      FolderLayout.normalize(t.workspace)
      t.app.sidebar.stripDropDown = t.folder.id
      try await ctx.waitUntil("the members of both dividers appear", timeout: 3) {
        [moving, later].allSatisfy { E2EViewFrames.frame("strip.pill.\($0.id.uuidString)", in: t.w) != nil }
      }
      let headers = UIScenarios.views(of: StripPagesList.DividerHeader.self, in: t.w.contentView)
      let firstHeader = try ctx.unwrap(headers.first { $0.divider === first }, "the source divider heading")
      let secondHeader = try ctx.unwrap(headers.first { $0.divider === second }, "the following divider heading")
      for handoff in [false, true] {
        let start = r.at(try r.pill(moving.id), 0.33)
        let drag = await E2EDragGesture.begin(at: start, in: t.w)
        await drag.move(to: NSPoint(x: start.x + 12, y: start.y), duration: 0.025, hz: 20)
        if handoff {
          let drawer = try r.frame("strip.drawer")
          await drag.move(to: NSPoint(x: 1, y: drawer.minY - 72), duration: 0.20)
          try await ctx.waitUntil("the shared controller takes the drawer pickup", timeout: 3) { t.app.sidebar.tabDrag != nil }
        }
        let slot = try ctx.unwrap(E2EViewFrames.taggedView("strip.drawerSlot", in: t.w)?.superview as? StripDropSlot,
                                  "the drawer's source reservation")
        let reservation = try r.frame("strip.drawerSlot")
        let above = firstHeader.convert(firstHeader.bounds, to: nil)
        let below = secondHeader.convert(secondHeader.bounds, to: nil)
        ctx.expect(reservation.maxY <= above.minY + 1 && reservation.minY >= below.maxY - 1,
                   "the reservation appears below its own heading and before the next divider")
        ctx.expect(slot.lit == !handoff, "only the local reservation is lit")
        await drag.release(hold: 0)
        ctx.expect(moving.dividerID == first.id && later.dividerID == second.id, "release preserves both memberships")
      }
    }

    s.test("sidebar at the top, an undivided drawer reservation stays before the first divider",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["outside", "moving", "later"].map { ($0, []) }, folder: ["moving", "later"])
      let r = StripMouseReview(t: t, ctx: ctx)
      let moving = try t.page("moving"), later = try t.page("later")
      let divider = PageDivider(name: "Details", isCollapsed: false)
      t.folder.insertDivider(divider, at: 0)
      later.setMembership(FolderMembership(folderID: t.folder.id, dividerID: divider.id))
      FolderLayout.normalize(t.workspace)
      t.app.sidebar.stripDropDown = t.folder.id
      try await ctx.waitUntil("the loose and divider members appear", timeout: 3) {
        [moving, later].allSatisfy { E2EViewFrames.frame("strip.pill.\($0.id.uuidString)", in: t.w) != nil }
      }
      let headers = UIScenarios.views(of: StripPagesList.DividerHeader.self, in: t.w.contentView)
      let heading = try ctx.unwrap(headers.first { $0.divider === divider }, "the first divider heading")
      for handoff in [false, true] {
        let start = r.at(try r.pill(moving.id), 0.33)
        let drag = await E2EDragGesture.begin(at: start, in: t.w)
        await drag.move(to: NSPoint(x: start.x + 12, y: start.y), duration: 0.025, hz: 20)
        if handoff {
          let drawer = try r.frame("strip.drawer")
          await drag.move(to: NSPoint(x: 1, y: drawer.minY - 72), duration: 0.20)
          try await ctx.waitUntil("the shared controller takes the drawer pickup", timeout: 3) { t.app.sidebar.tabDrag != nil }
        }
        let slot = try ctx.unwrap(E2EViewFrames.taggedView("strip.drawerSlot", in: t.w)?.superview as? StripDropSlot,
                                  "the drawer's source reservation")
        let reservation = try r.frame("strip.drawerSlot")
        ctx.expect(reservation.minY >= heading.convert(heading.bounds, to: nil).maxY - 1,
                   "the reservation stands before the first divider heading")
        ctx.expect(slot.lit == !handoff, "only the local reservation is lit")
        await drag.release(hold: 0)
        ctx.expect(moving.folderID == t.folder.id && moving.dividerID == nil && later.dividerID == divider.id,
                   "release preserves both memberships")
      }
    }

    s.test("sidebar at the top, All Pages springs the drawer of a loose parent",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: [("root", ["one", "two"]), ("moving", []), ("other", [])], folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let root = try t.page("root"), source = try t.page("moving")
      let one = try t.page("one"), two = try t.page("two")
      t.app.actions.removeFolder(t.folder)
      root.collapseChildren = false
      t.app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      let rowID = "strip.allPages.row.\(source.id.uuidString)"
      try await ctx.waitUntil("the source's All Pages row is visible", timeout: 3) {
        E2EViewFrames.frame(rowID, in: t.w) != nil
      }
      await ctx.sleep(0.4)
      let start = r.at(try r.frame(rowID))
      let drag = await E2EDragGesture.begin(at: start, in: t.w)
      await drag.move(to: NSPoint(x: start.x, y: start.y + 14), duration: 0.1)
      await ctx.sleep(0.25)
      await drag.move(to: r.at(try r.pill(root.id)), duration: 0.36)
      try await ctx.waitUntil("the loose parent's drawer springs open", timeout: 2) {
        t.app.sidebar.stripDropDown == root.id && E2EViewFrames.frame("strip.drawer", in: t.w) != nil
      }
      for _ in 0..<3 {
        let sibling = try r.pill(two.id)
        await drag.move(to: NSPoint(x: sibling.maxX - 16, y: sibling.maxY - 6), duration: 0.1)
      }
      await drag.release(hold: 0)
      try await ctx.waitUntil("the moved page lands between the parent's existing children", timeout: 3) {
        t.workspace.primaryTabs.filter { $0.parent === root }.map(\.id) == [one.id, source.id, two.id]
      }
    }

    s.test("sidebar at the top, a collapsed divider peek inside an open drawer takes the page at its end",
           timeout: 90, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["loose", "peek", "member", "moving"].map { ($0, []) },
                                    folder: ["loose", "peek", "member"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      let (peek, member, moving) = (try t.page("peek"), try t.page("member"), try t.page("moving"))
      let divider = PageDivider(name: "Details", isCollapsed: true)
      t.folder.insertDivider(divider, at: 0)
      let membership = FolderMembership(folderID: t.folder.id, dividerID: divider.id)
      peek.setMembership(membership)
      member.setMembership(membership)
      t.folder.isCollapsed = true
      FolderLayout.normalize(t.workspace)
      t.app.actions.goToTab(peek)
      t.app.sidebar.stripDropDown = t.folder.id
      let original = FolderLayout.pages(under: divider).map(\.id)
      try await ctx.waitUntil("the selected page is visible in the collapsed divider", timeout: 3) {
        E2EViewFrames.frame("strip.pill.\(peek.id.uuidString)", in: t.w) != nil
      }

      let drag = try await r.lift(moving.id)
      let peekFrame = try r.pill(peek.id)
      await drag.move(to: NSPoint(x: peekFrame.midX, y: drag.position.y), duration: 0.22)
      for _ in 0..<3 {
        await drag.move(to: r.at(try r.pill(peek.id)), duration: 0.08)
      }
      r.state("collapsed-divider-peek", drag)
      await drag.release(hold: 0)
      ctx.log("peek drop: folder=\(moving.folderID == t.folder.id) divider=\(moving.dividerID == divider.id) parent=\(moving.parent != nil)")
      try await ctx.waitUntil("the selected peek takes the page at the divider end", timeout: 3) {
        FolderLayout.pages(under: divider).map(\.id) == original + [moving.id] && moving.parent == nil
      }
      t.app.undo()
      try await ctx.waitUntil("Undo returns the loose root", timeout: 3) {
        moving.folderID == nil && E2EViewFrames.frame("strip.pill.\(moving.id.uuidString)", in: t.w) != nil
      }
    }

    s.test("sidebar at the top, a drawer whose pages are all lifted has an empty drop area",
           timeout: 90, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "moving"].map { ($0, []) }, folder: ["a", "b"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      let (a, b, moving) = (try t.page("a"), try t.page("b"), try t.page("moving"))
      t.app.sidebar.stripDropDown = t.folder.id
      try await ctx.waitUntil("the drawer has both of its pages at rest", timeout: 3) {
        [a, b].allSatisfy { E2EViewFrames.frame("strip.pill.\($0.id.uuidString)", in: t.w) != nil }
      }
      t.workspace.liveState.selection = [moving, a, b]
      ctx.onCleanup { t.workspace.liveState.selection = [] }
      let batch = try await r.lift(moving.id)
      try await ctx.waitUntil("the drawer offers its empty area even while the model still has pages", timeout: 3) {
        E2EViewFrames.frame("strip.drawer.dropArea", in: t.w) != nil && FolderLayout.pages(in: t.folder).count == 2
      }
      let area = try r.frame("strip.drawer.dropArea")
      await batch.move(to: NSPoint(x: area.midX, y: batch.position.y), duration: 0.20)
      await batch.move(to: r.at(try r.frame("strip.drawer.dropArea")), duration: 0.20)
      await batch.release()
      try await ctx.waitUntil("the explicit area files the carried roots", timeout: 3) {
        [moving, a, b].allSatisfy { $0.folderID == t.folder.id && $0.dividerID == nil && $0.parent == nil }
      }
    }

    s.test("sidebar at the top, a level drawer drop inside visible siblings shows after their family",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: [("root", ["c1", "c2"]), ("next", []), ("moving", [])],
                                    folder: ["root", "next"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      let (root, c1, c2, next, moving) = (try t.page("root"), try t.page("c1"), try t.page("c2"),
                                        try t.page("next"), try t.page("moving"))
      root.collapseChildren = false
      t.app.sidebar.stripDropDown = t.folder.id
      try await ctx.waitUntil("both siblings are visible in the folder", timeout: 3) {
        [c1, c2].allSatisfy { E2EViewFrames.frame("strip.pill.\($0.id.uuidString)", in: t.w) != nil }
      }
      let drag = try await r.lift(moving.id, dx: -12)
      let child = try r.pill(c2.id)
      await drag.move(to: NSPoint(x: child.minX + 58, y: drag.position.y), duration: 0.15)
      let aim = try r.pill(c2.id)
      await drag.move(to: NSPoint(x: aim.minX + 58, y: aim.maxY - 5), duration: 0.025, hz: 20)
      try await ctx.waitUntil("the level slot is after the last sibling", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.drawerSlot", in: t.w),
              let last = E2EViewFrames.frame("strip.pill.\(c2.id.uuidString)", in: t.w) else { return false }
        return slot.maxY <= last.minY + 1
      }
      await drag.release(hold: 0)
      try await ctx.waitUntil("the released root lands at the displayed family boundary", timeout: 3) {
        moving.parent == nil && FolderLayout.pages(in: t.folder).map(\.id) == [root.id, c1.id, c2.id, moving.id, next.id]
      }
    }

    s.test("sidebar at the top, the rim of a closed empty folder takes the page",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "moving"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let moving = try t.page("moving")
      t.folder.isCollapsed = true
      t.app.actions.setPinned(true, for: t.folder)
      await ctx.sleep(0.30)
      let drag = try await r.lift(moving.id, dx: -12)
      let rim = try r.pill(t.folder.id)
      await drag.move(to: r.at(rim, 0.18), duration: 0.025, hz: 20)
      ctx.log("closed empty rim \(NSStringFromRect(rim)), target \(StripPillDragProbe.target), \(StripPillDragProbe.trace.suffix(4))")
      try ctx.require(StripPillDragProbe.target.hasPrefix("folder("), "the rim shows a drop into the empty folder")
      await drag.release(hold: 0)
      try await ctx.waitUntil("the rim of the empty folder files the page", timeout: 3) {
        moving.folderID == t.folder.id && moving.pinned
      }
    }

    s.test("sidebar at the top, the rim of an open empty folder takes the page",
           timeout: 60, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "moving"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let moving = try t.page("moving")
      t.app.actions.setPinned(true, for: t.folder)
      t.app.sidebar.stripDropDown = t.folder.id
      try await ctx.waitUntil("the empty drawer is open", timeout: 3) {
        E2EViewFrames.visibleFrame("strip.drawer", in: t.w) != nil
      }
      let drag = try await r.lift(moving.id, dx: -12)
      await drag.move(to: r.at(try r.pill(t.folder.id), 0.18), duration: 0.025, hz: 20)
      try ctx.require(StripPillDragProbe.target.hasPrefix("folder("), "the open empty folder's rim shows an inside drop")
      await drag.release(hold: 0)
      try await ctx.waitUntil("the page lands inside the open empty folder", timeout: 3) {
        moving.folderID == t.folder.id && moving.pinned
      }
    }

    s.test("sidebar at the top and bottom, crossing the strip's height keeps the positional slot level",
           timeout: 90, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      let a = try t.page("a"), b = try t.page("b"), c = try t.page("c")
      for placement in [SidebarPlacement.top, .bottom] {
        t.app.sidebarPlacement = placement
        await ctx.sleep(0.35)
        let drag = try await r.lift(c.id, dx: -12)
        let bFrame = try r.pill(b.id)
        let outerY = placement == .top ? bFrame.maxY - 6 : bFrame.minY + 6
        let innerY = placement == .top ? bFrame.minY + 6 : bFrame.maxY - 6
        await drag.move(to: NSPoint(x: bFrame.minX - 1, y: outerY), duration: 0.025, hz: 20)
        try await ctx.waitUntil("the level slot precedes b", timeout: 3) {
          guard let slot = E2EViewFrames.frame("strip.dropSlot", in: t.w), let target = try? r.pill(b.id) else { return false }
          return slot.maxX <= target.minX + 1
        }
        let level = try r.frame("strip.dropSlot")
        await drag.move(to: NSPoint(x: level.midX, y: innerY), duration: 0.16)
        let across = try r.frame("strip.dropSlot")
        ctx.expect(abs(across.height - level.height) < 0.5, "the positional slot keeps its height")
        await drag.release()
        try await ctx.waitUntil("c lands before b as a page of its own", timeout: 3) {
          c.parent == nil && t.workspace.primaryTabs.map(\.id) == [a.id, c.id, b.id]
        }
        t.app.undo()
        try await ctx.waitUntil("Undo restores the page order", timeout: 3) {
          t.workspace.primaryTabs.map(\.id) == [a.id, b.id, c.id]
        }
      }
    }

    s.test("sidebar at the top, a group over a drawer divider's lower heading and first page shows after the whole divider",
           timeout: 90, requires: requirements) { ctx in
      let t = try await self.topStrip(ctx, tree: ["loose", "first", "last", "a", "b"].map { ($0, []) },
                                    folder: ["loose", "first", "last"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      let (first, last, a, b) = (try t.page("first"), try t.page("last"), try t.page("a"), try t.page("b"))
      let divider = try ctx.unwrap(t.app.actions.createDivider(with: [first, last], in: t.folder), "the divider")
      guard case .folder(let source)? = t.app.actions.group([a, b]) else {
        return try ctx.require(false, "the source folder")
      }
      t.app.sidebar.renamingFolderItemID = nil
      t.folder.isCollapsed = true
      t.app.sidebar.stripDropDown = t.folder.id
      try await ctx.waitUntil("both divider members are visible in the drawer", timeout: 3) {
        [first, last].allSatisfy { E2EViewFrames.frame("strip.pill.\($0.id.uuidString)", in: t.w) != nil }
      }
      let drag = try await r.lift(source.id, dx: -12)
      let member = try r.pill(first.id)
      await drag.move(to: NSPoint(x: member.midX, y: drag.position.y), duration: 0.15)
      let heading = try ctx.unwrap(UIScenarios.views(of: StripPagesList.DividerHeader.self, in: t.w.contentView)
        .first { $0.divider === divider && !$0.isHiddenOrHasHiddenAncestor }, "the open drawer's divider heading")
      let headingFrame = heading.convert(heading.bounds, to: nil)
      await drag.move(to: NSPoint(x: headingFrame.midX, y: headingFrame.minY + headingFrame.height * 0.25),
                      duration: 0.025, hz: 20)
      try await ctx.waitUntil("the lower heading shows the slot after the divider", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.drawerSlot", in: t.w),
              let row = E2EViewFrames.frame("strip.pill.\(last.id.uuidString)", in: t.w) else { return false }
        return slot.maxY <= row.minY + 1
      }
      await drag.move(to: r.at(try r.pill(first.id)), duration: 0.025, hz: 20)
      try await ctx.waitUntil("the slot sits past the divider's last page", timeout: 3) {
        guard let slot = E2EViewFrames.frame("strip.drawerSlot", in: t.w),
              let row = E2EViewFrames.frame("strip.pill.\(last.id.uuidString)", in: t.w) else { return false }
        return slot.maxY <= row.minY + 1
      }
      ctx.capture(t.w, "group-after-divider")
      await drag.release(hold: 0)
      try await ctx.waitUntil("the moved roots form their own divider after both members", timeout: 3) {
        guard let added = FolderLayout.divider(of: a) else { return false }
        return t.folder.dividers == [divider, added] && FolderLayout.pages(under: added).map(\.id) == [a.id, b.id]
      }
      t.app.undo()
      try await ctx.waitUntil("one Undo restores the source folder", timeout: 3) {
        t.workspace.folder(withID: source.id) != nil && t.folder.dividers == [divider]
      }
    }
  }
}

extension UISuites {
  private enum ReturnTarget: String, CaseIterable {
    case gap, pinned, side, heldPill = "held-pill", main
  }

  private func addTopStripVerticalReturns(_ s: E2ESuite, requires: Set<E2ERequirement>) {
    let targets = ReturnTarget.allCases.map { ($0, false) } + [(.gap, true)]
    let routes = [SidebarPlacement.top, .bottom].flatMap { placement in
      targets.map { (placement, $0.0, $0.1) }
    }
    for (placement, target, fromSide) in routes {
      let sourceSection = fromSide ? "Side" : "Main"
      for dark in [false, true] where !dark || PixelScreen.wantsTwoX {
        let theme = dark ? "dark" : "light"
        s.test("sidebar at the top and bottom, a real vertical pickup from \(sourceSection) returns straight to \(target.rawValue) at \(placement) (\(theme))",
               timeout: 60, requires: requires) { ctx in
          let t = try await self.topStrip(ctx, tree: ["source", "neighbor", "last"].map { ($0, []) }, folder: [])
          let (app, w) = (t.app, t.w)
          let r = StripMouseReview(t: t, ctx: ctx)
          let source = try t.page("source"), neighbor = try t.page("neighbor"), last = try t.page("last")
          let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
          let frame = w.frame, scheme = app.colorScheme
          ctx.onCleanup {
            app.colorScheme = scheme
            app.dragController.onDragEventProcessed = nil
            if PixelScreen.wantsTwoX || w.frame != frame { w.setFrame(frame, display: true) }
          }
          app.actions.removeFolder(t.folder)
          app.sidebarPlacement = placement
          if fromSide { app.actions.toggleTabInSideView(source) }
          if target == .pinned { app.actions.togglePin(neighbor, notify: false) }
          if target == .main {
            for page in [source, neighbor, last] { app.actions.togglePin(page, notify: false) }
          }
          app.colorScheme = dark ? .dark : .light
          try await PixelScreen.moveToTwoX(w, ctx)
          await ctx.sleep(0.35)

          let before = StripProofState(t)
          let start = r.at(try r.pill(source.id))
          let screen = RealMouse.screen(start, in: w)
          await RealMouse.move(to: screen)
          // Pressed during the sidebar's motion to the top or bottom: the pill takes the drag, not the window.
          let origin = w.frame.origin
          RealMouse.press(.leftMouseDown, screen)
          var mouse = screen
          var isDown = true
          defer { if isDown { RealMouse.post(.leftMouseUp, mouse) } }
          await ctx.sleep(0.08)
          mouse = RealMouse.screen(NSPoint(x: start.x, y: start.y + (placement == .bottom ? 96 : -96)), in: w)
          RealMouse.post(.leftMouseDragged, mouse)
          try await ctx.waitUntil("the vertical pickup hands the pill over the page", timeout: 3) {
            drag.handedOff && app.sidebar.tabDrag != nil
          }
          // Side keeps the column's existing pickup delay, and the cells must have been laid out before the entry.
          await ctx.sleep(0.35)
          let destination: NSPoint
          switch target {
          case .gap: destination = r.at(try r.pill(last.id), 0.90)
          case .pinned: destination = r.at(try r.rule())
          case .side: destination = r.at(try r.frame("strip.side.cell"))
          case .heldPill: destination = r.at(try r.pill(neighbor.id))
          case .main: destination = r.at(try r.frame("strip.main.cell"))
          }
          @MainActor func ready() -> Bool {
            guard !drag.handedOff else { return false }
            switch target {
            case .gap:
              guard let lifted = drag.lifted else { return false }
              let row = SidebarStripRow.strip(for: t.workspace, dragged: lifted.dragged, session: drag.carriedSession)
              guard let entry = row.entries.first(where: { $0.id == last.id }) else { return false }
              return drag.target == .gap(entry.gapAfter)
            case .pinned: return drag.overPin
            case .side: return drag.overSideCell
            case .heldPill: return StripPillDragProbe.waitingOnPage
            case .main: return drag.overMainCell
            }
          }
          let content = try ctx.unwrap(w.contentView, "window content")
          let expected = CGPoint(x: destination.x, y: content.bounds.height - destination.y)
          var firstHit: Bool?
          app.dragController.onDragEventProcessed = { _, point, _ in
            guard firstHit == nil, hypot(point.x - expected.x, point.y - expected.y) < 2 else { return }
            firstHit = ready()
          }
          mouse = RealMouse.screen(destination, in: w)
          RealMouse.post(.leftMouseDragged, mouse)
          try await ctx.waitUntil("the one return move reaches the window", timeout: 3) { firstHit != nil }
          ctx.expect(firstHit == true, "\(target.rawValue) is targeted on the first event, with no sideways move")

          if target == .heldPill {
            ctx.log("held pill entry at \(destination), projection \(StripPillDragProbe.trace.suffix(5))")
            try await ctx.waitUntil("the still pointer settles the hold", timeout: 3) { drag.pageDropOffer?.pageID == neighbor.id }
            // The offer is set a layout pass before its choices have frames.
            try await ctx.waitUntil("the Subpage choice shows", timeout: 1) { E2EViewFrames.frame("strip.dropChoice.subpage", in: w) != nil }
            let choice = try r.frame("strip.dropChoice.subpage")
            mouse = RealMouse.screen(r.at(choice), in: w)
            RealMouse.post(.leftMouseDragged, mouse)
            try await ctx.waitUntil("the Subpage choice is lit", timeout: 2) { drag.chosenSubpageParent === neighbor }
          }
          if PixelScreen.wantsTwoX {
            await ctx.sleep(0.16)
            ctx.capture(w, "a14-return-\(sourceSection.lowercased())-\(target.rawValue)-\(placement)-\(theme)")
          }
          RealMouse.post(.leftMouseUp, mouse)
          isDown = false
          try await ctx.waitUntil("one release ends the drag", timeout: 3) { drag.lifted == nil && !app.sidebar.isDragging }
          ctx.expectEqual(NSStringFromPoint(w.frame.origin), NSStringFromPoint(origin), "the window stays put")
          var expectedMain = before.main.filter { $0 != source.id }
          var expectedSide = before.side.filter { $0 != source.id }
          switch target {
          case .gap, .main: expectedMain.append(source.id)
          case .pinned, .heldPill:
            let index = try ctx.unwrap(expectedMain.firstIndex(of: neighbor.id), "the target's position")
            expectedMain.insert(source.id, at: index + 1)
          case .side: expectedSide.append(source.id)
          }
          ctx.expect(source.parent === (target == .heldPill ? neighbor : nil) && source.folderID == nil,
                     "the page has the expected parent and folder")
          ctx.expect(source.pinned == (target == .pinned) && source.displayInSideView == (target == .side),
                     "the page lands in the chosen section")
          ctx.expectEqual(t.workspace.primaryTabs.map(\.id), expectedMain, "Main order")
          ctx.expectEqual(t.workspace.allSideTabs.map(\.id), expectedSide, "Side order")
          before.undo(in: t, ctx: ctx)
        }
      }
    }
  }
}
