#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Mouse paths used to review the horizontal sidebar. Geometry and order are read from the live window and workspace.
@MainActor
struct StripMouseReview {
  let t: TopStripSetup
  let ctx: E2EContext

  func frame(_ id: String) throws -> NSRect {
    try ctx.unwrap(E2EViewFrames.frame(id, in: t.w), id)
  }

  func pill(_ id: UUID) throws -> NSRect { try frame("strip.pill.\(id.uuidString)") }

  var ruleFrame: NSRect? {
    let slot = E2EViewFrames.taggedView("strip.dropSlot", in: t.w)?.superview
    let rule = slot?.superview?.subviews.compactMap { $0 as? StripRule }.first { !$0.isHidden }
    return rule.map { $0.convert($0.bounds, to: nil) }
  }
  func rule() throws -> NSRect { try ctx.unwrap(ruleFrame, "pinned rule") }

  var carried: StripPill? { E2EViewFrames.taggedView("strip.draggedPill", in: t.w)?.superview as? StripPill }

  func at(_ f: NSRect, _ fraction: CGFloat = 0.5) -> NSPoint {
    NSPoint(x: f.minX + f.width * fraction, y: f.midY)
  }

  /// (`dx`: past the column's 10 pt pickup, `StripPickup.distance`.)
  func lift(_ id: UUID, fraction: CGFloat = 0.5, dx: CGFloat = 12) async throws -> E2EDragGesture {
    let from = at(try pill(id), fraction)
    let g = await E2EDragGesture.begin(at: from, in: t.w)
    await g.move(to: NSPoint(x: from.x + dx, y: from.y), duration: 0.10)
    try await ctx.waitUntil("a carried pill is visible", timeout: 2) { E2EViewFrames.frame("strip.draggedPill", in: t.w) != nil }
    // The drop areas and Main's flag a lift opens slide the row along, over more than one layout (the row's own, then
    // the strip's as the pills' room changes): a route aims once it has stopped moving, as a hand would.
    var last: [NSRect] = []
    for _ in 0..<30 {
      let now = SidebarStripItems.items(for: t.workspace).compactMap { E2EViewFrames.frame("strip.pill.\($0.id.uuidString)", in: t.w) }
      if !now.isEmpty, now == last { break }
      last = now
      await ctx.sleep(0.05)
    }
    return g
  }

  func state(_ name: String, _ g: E2EDragGesture) {
    let slot = E2EViewFrames.frame("strip.dropSlot", in: t.w)
    let ghost = E2EViewFrames.frame("strip.draggedPill", in: t.w)
    let rule = ruleFrame
    ctx.log("\(name) pointer=\(NSStringFromPoint(g.position)) ruleX=\(rule?.midX.description ?? "-") slot=\(slot.map(NSStringFromRect) ?? "-") ghost=\(ghost.map(NSStringFromRect) ?? "-") pinnedSlot=\(StripPillDragProbe.slotInPinned) target=\(StripPillDragProbe.target)")
    ctx.capture(t.w, name)
  }

  var pinned: [UUID] { SidebarStripItems.items(for: t.workspace).filter(\.inPinnedSection).map(\.id) }
}

extension UISuites {
  func addStripMouseReview(_ s: E2ESuite) {
    let req: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures]
    addStripMouseRoutes(s, requires: req)
    addStripMouseBoundaries(s, requires: req)

    s.test("strip mouse review sole pin stays pinned after a short lift", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: [("pin", []), ("main", []), ("other", [])], folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let p = try t.page("pin")
      for placement in [SidebarPlacement.top, .bottom] {
        t.app.sidebarPlacement = placement
        if !p.pinned { t.app.actions.togglePin(p, notify: false) }
        await ctx.sleep(0.4)
        try ctx.require(r.pinned == [p.id], "exactly one pinned page")
        let before = try r.pill(p.id)
        ctx.capture(t.w, "sole-\(placement)-before")
        let g = try await r.lift(p.id)
        await g.hover(0.16)
        try ctx.require(before.contains(g.position), "release inside the original pin")
        r.state("sole-\(placement)-held", g)
        await g.release()
        await ctx.sleep(0.18)
        ctx.log("\(placement) source=\(NSStringFromRect(before)) stayedPinned=\(p.pinned) end=\(StripPillDragProbe.ends.last ?? "-")")
        ctx.expect(p.pinned && r.pinned == [p.id], "lifting inside the only pinned icon keeps its pin")
        ctx.capture(t.w, "sole-\(placement)-after")
      }
    }

    s.test("strip mouse review short folder lift preserves both neighboring folders", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["pin", "a", "b", "c", "d"].map { ($0, []) },
                                      folder: ["a", "b"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.togglePin(try t.page("pin"), notify: false)
      guard case .folder(let other)? = t.app.actions.group(try ["c", "d"].map(t.page)) else {
        return try ctx.require(false, "second folder")
      }
      t.app.sidebar.renamingFolderItemID = nil
      t.folder.name = "Alpha"
      other.name = "Bravo"
      await ctx.sleep(0.45)
      let folders = SidebarStripItems.items(for: t.workspace).compactMap { item -> PageFolder? in
        if case .folder(let f, _) = item { return f }
        return nil
      }
      try ctx.require(folders.count == 2, "two neighboring folders")
      let (source, neighbor) = (folders[0], folders[1])
      let original = try r.pill(source.id)
      let members = FolderLayout.pages(in: source).map(\.id)
      ctx.capture(t.w, "neighbors-before")
      let start = r.at(original, 0.66)
      let g = await E2EDragGesture.begin(at: start, in: t.w)
      let pickup = NSPoint(x: start.x + 12, y: start.y)
      await g.move(to: pickup, duration: 0.06)
      try ctx.require(original.contains(g.position), "the complete path fits inside the source")
      await g.release(hold: 0)
      await ctx.sleep(0.23)
      ctx.log("folders after=\(t.workspace.folders.map(\.name)) sourceMembers=\(FolderLayout.pages(in: source).count) neighborMembers=\(FolderLayout.pages(in: neighbor).count)")
      ctx.expect(t.workspace.folders.contains(source) && FolderLayout.pages(in: source).map(\.id) == members,
                 "the short pickup preserves the source folder and its members")
      ctx.capture(t.w, "neighbors-after")

      let restored = try r.pill(source.id)
      let longStart = r.at(restored, 0.66)
      let long = await E2EDragGesture.begin(at: longStart, in: t.w)
      await long.move(to: NSPoint(x: longStart.x + 12, y: longStart.y), duration: 0.06)
      try ctx.require(restored.contains(long.position), "the stationary pointer stays inside the original folder")
      try ctx.require(StripPillDragProbe.trace.last?.contains("home=true") == true, "the pickup holds while it is new")
      try await ctx.waitUntil("the pickup slot expires without further pointer movement", timeout: 2) {
        StripPillDragProbe.trace.last?.contains("home=false") == true
      }
      let strip = try r.frame("sidebar")
      await long.move(to: NSPoint(x: long.position.x, y: strip.minY - 24), duration: 0.08)
      await long.release(hold: 0)
    }

    s.test("strip mouse review Main slot stays on the Main side of the pinned rule", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["p", "q", "r", "u", "v"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      for name in ["p", "q", "r"] { t.app.actions.togglePin(try t.page(name), notify: false) }
      await ctx.sleep(0.45)
      let main = try ctx.unwrap(SidebarStripItems.items(for: t.workspace).first { !$0.inPinnedSection }, "first Main pill")
      let dragID = r.pinned[1]
      let page = try ctx.unwrap(t.workspace.tabs.first { $0.id == dragID }, "middle pin")
      let g = try await r.lift(dragID)
      await ctx.sleep(0.2)
      let m = try r.pill(main.id)
      await g.move(to: NSPoint(x: m.minX - 1, y: m.midY), duration: 0.035, hz: 20)
      await ctx.sleep(0.16)
      let slot = try r.frame("strip.dropSlot"), rule = try r.rule()
      r.state("main-gap-by-rule", g)
      ctx.expect(!StripPillDragProbe.slotInPinned && slot.minX > rule.midX, "the first Main slot is drawn right of the rule")
      let left = NSPoint(x: rule.midX - 5, y: m.midY)
      await g.move(to: left, duration: 0.035, hz: 20)
      await ctx.sleep(0.14)
      r.state("five-points-left", g)
      await g.release(hold: 0)
      await ctx.sleep(0.18)
      ctx.log("releaseX=\(left.x) renderedRule=\(rule.midX) pagePinned=\(page.pinned) end=\(StripPillDragProbe.ends.last ?? "-")")
      ctx.expect(page.pinned, "release on the Pinned side keeps the page pinned")
      ctx.capture(t.w, "five-points-left-after")
    }

    s.test("strip mouse review leading edge of an empty pinned folder respects order", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let a = try t.page("a")
      t.app.actions.setPinned(true, for: t.folder)
      await ctx.sleep(0.45)
      try ctx.require(r.pinned == [t.folder.id] && FolderLayout.pages(in: t.folder).isEmpty, "an empty folder is the only pin")
      let g = try await r.lift(a.id)
      await ctx.sleep(0.15)
      let folder = try r.pill(t.folder.id)
      await g.move(to: NSPoint(x: folder.minX - 2, y: folder.midY), duration: 0.32)
      r.state("empty-first-slot", g)
      let slot = try r.frame("strip.dropSlot"), now = try r.pill(t.folder.id)
      try ctx.require(slot.maxX <= now.minX + 1 && StripPillDragProbe.slotInPinned, "the slot shows before the empty pinned folder")
      await g.release()
      await ctx.sleep(0.21)
      ctx.log("pinned order after=\(r.pinned.map { $0 == a.id ? "page" : ($0 == t.folder.id ? "folder" : "?") })")
      ctx.expect(r.pinned == [a.id, t.folder.id], "the page lands before the empty folder as shown")
      ctx.capture(t.w, "empty-first-after")
      t.app.undo()
      try await ctx.waitUntil("Undo restores the empty folder and loose page", timeout: 3) {
        !a.pinned && a.folderID == nil && FolderLayout.pages(in: t.folder).isEmpty
      }
    }

    s.test("strip mouse review folder dropped beside an empty pinned folder pins intact", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "other"].map { ($0, []) }, folder: ["a", "b"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      let empty = try ctx.unwrap(t.app.actions.createFolder(in: t.workspace, name: "Pinned empty", pinned: true), "empty pin")
      let members = FolderLayout.pages(in: t.folder).map(\.id)
      t.app.sidebar.renamingFolderItemID = nil
      await ctx.sleep(0.45)
      try ctx.require(r.pinned == [empty.id], "one pinned empty folder")
      let g = try await r.lift(t.folder.id)
      await ctx.sleep(0.14)
      let e = try r.pill(empty.id)
      await g.move(to: NSPoint(x: e.minX - 2, y: e.midY), duration: 0.3)
      r.state("folder-at-empty-pin", g)
      let slot = try r.frame("strip.dropSlot")
      try ctx.require(slot.maxX <= (try r.pill(empty.id)).minX + 1 && StripPillDragProbe.slotInPinned, "slot before the pinned empty folder")
      await g.release()
      await ctx.sleep(0.18)
      ctx.log("source pinned=\(t.folder.isPinned) members=\(FolderLayout.pages(in: t.folder).count) pinned order=\(r.pinned)")
      ctx.expect(t.folder.isPinned && r.pinned == [t.folder.id, empty.id] && FolderLayout.pages(in: t.folder).map(\.id) == members,
                 "the whole folder lands pinned at the visible slot")
      ctx.capture(t.w, "folder-at-empty-pin-after")
    }

    s.test("strip mouse review the right favicon of a pinned pair lifts just the side page", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["main", "side", "other", "last"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let main = try t.page("main"), side = try t.page("side"), other = try t.page("other")
      try ctx.require(t.app.actions.attach(side, to: main), "paired")
      t.app.actions.togglePin(main, notify: false)
      await ctx.sleep(0.45)
      let original = try r.pill(main.id)
      ctx.capture(t.w, "paired-pin-before")
      let g = try await r.lift(main.id, fraction: 0.77)
      await ctx.sleep(0.16)
      let carried = try ctx.unwrap(r.carried, "the carried pill")
      let m = try r.pill(other.id)
      ctx.log("pinned pair sourceWidth=\(original.width) carried=\(carried.entry?.id == side.id ? "side" : carried.entry?.id == main.id ? "main" : "?") carriedWidth=\(carried.frame.width)")
      r.state("paired-pin-side-lift", g)
      ctx.expect(carried.entry?.id == side.id && carried.frame.width == 36, "the right favicon carries the single side page")
      await g.move(to: NSPoint(x: m.maxX - 4, y: m.midY), duration: 0.24)
      await g.release()
      await ctx.sleep(0.2)
      ctx.log("mainPinned=\(main.pinned) stillPaired=\(t.workspace.attachedSide(of: main) === side) sideInSide=\(side.displayInSideView)")
      ctx.expect(main.pinned && t.workspace.attachedSide(of: main) == nil && !side.displayInSideView,
                 "only the side page leaves the pinned pair for Main")
      ctx.capture(t.w, "paired-pin-side-after")
    }

    s.test("strip mouse review time over the page does not count as a folder hold", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["pin", "a", "b", "c"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let a = try t.page("a"), b = try t.page("b")
      t.app.actions.togglePin(try t.page("pin"), notify: false)
      await ctx.sleep(0.45)
      // b lifted onto a, which stays where it is (a pill sliding into the lifted one's own place is still its home).
      let g = try await r.lift(b.id)
      await ctx.sleep(0.15)
      let aFrame = try r.pill(a.id)
      let on = r.at(aFrame)
      await g.move(to: on, duration: 0.025, hz: 20)
      await ctx.sleep(0.03)
      try ctx.require(StripPillDragProbe.waitingOnPage && !StripPillDragProbe.holdReady, "briefly over a")
      let band = try r.frame("sidebar")
      let off = NSPoint(x: on.x, y: band.minY - 24)
      await g.move(to: off, duration: 0.025, hz: 20)
      await g.hover(0.68)
      ctx.log("outside at \(NSStringFromPoint(off)) strip=\(NSStringFromRect(band)) armed=\(StripPillDragProbe.holdReady)")
      r.state("folder-hold-off-strip", g)
      ctx.expect(!StripPillDragProbe.holdReady, "time outside a does not arm a folder")
      await g.move(to: r.at(try r.pill(a.id)), duration: 0.025, hz: 20)
      await g.release(hold: 0.015)
      await ctx.sleep(0.2)
      ctx.log("a folder=\(String(describing: a.folderID)) b folder=\(String(describing: b.folderID))")
      ctx.expect(a.folderID == nil && b.folderID == nil, "a quick return and release leaves the two pages loose")
      ctx.capture(t.w, "folder-hold-after-return")
    }
  }

  private func addStripMouseBoundaries(_ s: E2ESuite, requires req: Set<E2ERequirement>) {
    for left in [true, false] {
      s.test("strip mouse boundary last Main page three points \(left ? "left" : "right") of the visible rule", requires: req) { ctx in
        let t = try await self.topStrip(ctx, tree: ["pin1", "pin2", "only"].map { ($0, []) }, folder: [])
        let r = StripMouseReview(t: t, ctx: ctx)
        t.app.actions.removeFolder(t.folder)
        for name in ["pin1", "pin2"] { t.app.actions.togglePin(try t.page(name), notify: false) }
        await ctx.sleep(0.4)
        let only = try t.page("only")
        let g = try await r.lift(only.id, fraction: 0.3)
        await ctx.sleep(0.2)
        // Deliberately enter Main from the right, approach the upright divider slowly, then read it again.
        let f = try r.rule()
        await g.move(to: NSPoint(x: f.midX + 12, y: f.midY), duration: 0.24)
        await ctx.sleep(0.15)
        for _ in 0..<2 {
          let line = try r.rule()
          await g.move(to: NSPoint(x: line.midX + (left ? -3 : 3), y: line.midY), duration: 0.09)
          await ctx.sleep(0.1)
        }
        let delta = g.position.x - (try r.rule()).midX
        try ctx.require(abs(delta - (left ? -3 : 3)) <= 0.6, "release is on the requested side of the rendered line", "\(delta)")
        r.state(left ? "rule-three-left" : "rule-three-right", g)
        await g.release(hold: 0.02)
        await ctx.sleep(0.2)
        ctx.log("released \(delta) pt from rendered line, pinned=\(only.pinned), end=\(StripPillDragProbe.ends.last ?? "-")")
        ctx.expect(only.pinned == left, "the visible divider decides which section takes the only Main page")
        ctx.capture(t.w, left ? "rule-left-after" : "rule-right-after")
      }
    }

    s.test("strip mouse boundary physical HID pickup stays inside the original item", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["pin", "a", "b", "c", "d"].map { ($0, []) },
                                      folder: ["a", "b"], inPlace: true)
      let r = StripMouseReview(t: t, ctx: ctx)
      try await ctx.env.ensureForeground(t.w)
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("Mac cannot post HID events") }
      let pin = try t.page("pin")
      t.app.actions.togglePin(pin, notify: false)
      guard case .folder(let other)? = t.app.actions.group(try ["c", "d"].map(t.page)) else {
        return try ctx.require(false, "second folder")
      }
      t.folder.name = "Alpha"
      other.name = "Bravo"
      t.app.sidebar.renamingFolderItemID = nil
      await ctx.sleep(0.45)
      let source = CGEventSource(stateID: .hidSystemState)
      let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
      @MainActor func post(_ type: CGEventType, _ p: NSPoint) {
        let real = t.w.convertPoint(toScreen: p)
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: real.x, y: screenTop - real.y),
                mouseButton: .left)?.post(tap: .cghidEventTap)
      }
      @MainActor func nudge(_ f: NSRect, fraction: CGFloat, shot: String) async {
        let p = r.at(f, fraction)
        // Past the column's 10 pt pickup (`StripPickup.distance`), still inside the item.
        let q = NSPoint(x: p.x + 12, y: p.y)
        post(.mouseMoved, p)
        await ctx.sleep(0.13)
        post(.leftMouseDown, p)
        await ctx.sleep(0.08)
        for dx in 1...12 {
          post(.leftMouseDragged, NSPoint(x: p.x + CGFloat(dx), y: p.y))
          await ctx.sleep(0.018)
        }
        ctx.log("HID \(shot) from=\(NSStringFromPoint(p)) to=\(NSStringFromPoint(q)) inside=\(f.contains(q)) changes=\(StripPillDragProbe.changes) target=\(StripPillDragProbe.target)")
        post(.leftMouseUp, q)
        await ctx.sleep(0.22)
        ctx.capture(t.w, shot + "-after")
      }
      await nudge(try r.pill(pin.id), fraction: 0.5, shot: "hid-pin")
      ctx.log("HID sole pin after=\(pin.pinned)")
      ctx.expect(pin.pinned, "a short physical pickup keeps the only pin")
      if !pin.pinned { t.app.actions.togglePin(pin, notify: false) }
      await ctx.sleep(0.35)
      let first = try ctx.unwrap(SidebarStripItems.items(for: t.workspace).compactMap { item -> PageFolder? in
        if case .folder(let f, _) = item { return f }
        return nil
      }.first, "leading folder")
      let members = FolderLayout.pages(in: first).map(\.id)
      await nudge(try r.pill(first.id), fraction: 0.66, shot: "hid-folder")
      ctx.log("HID neighboring folders after=\(t.workspace.folders.map(\.name)) sourceMembers=\(FolderLayout.pages(in: first).count)")
      ctx.expect(t.workspace.folders.contains(first) && FolderLayout.pages(in: first).map(\.id) == members,
                 "a short physical pickup preserves the folder")
    }
  }

  private func addStripMouseRoutes(_ s: E2ESuite, requires req: Set<E2ERequirement>) {
    s.test("strip mouse route first page can enter the empty Pin cell directly", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      t.app.actions.removeFolder(t.folder)
      await ctx.sleep(0.3)
      let first = try ctx.unwrap(SidebarStripItems.items(for: t.workspace).first?.pages.first, "first page")
      let f = try r.pill(first.id)
      let g = try await r.lift(first.id, fraction: 22 / f.width)
      await ctx.sleep(0.18)
      let cell = try r.frame("strip.pin.cell")
      // Beneath the lift, unless the favorites' own drop area (no favorite yet, the workspace row's layout) opened first.
      let favoritesFirst = E2EViewFrames.frame("strip.favorites.cell", in: t.w) != nil
      try ctx.require(favoritesFirst || cell.contains(g.position), "empty pin cell has opened beneath the lift")
      let inside = NSPoint(x: cell.maxX - 8, y: cell.midY)
      let moved = abs(inside.x - g.position.x)
      await g.move(to: inside, duration: 0.36)
      await g.hover(0.12)
      ctx.log("first page \(first.id), moved \(moved) pt inside cell=\(NSStringFromRect(cell)) lit=\(StripPillDragProbe.overPin)")
      r.state("pin-cell-direct", g)
      await g.release()
      await ctx.sleep(0.18)
      let direct = first.pinned
      ctx.capture(t.w, "pin-cell-direct-after")
      // Same source and destination, one extra movement outside the visible cell.
      if first.pinned { t.app.actions.togglePin(first, notify: false) }
      await ctx.sleep(0.25)
      let again = try await r.lift(first.id, fraction: 22 / (try r.pill(first.id)).width)
      await ctx.sleep(0.14)
      let same = try r.frame("strip.pin.cell")
      await again.move(to: NSPoint(x: same.maxX + 50, y: same.midY), duration: 0.19)
      let returning = try r.frame("strip.pin.cell")
      await again.move(to: NSPoint(x: returning.maxX - 8, y: returning.midY), duration: 0.17)
      await again.hover(0.1)
      let backLit = StripPillDragProbe.overPin || StripPillDragProbe.slotInPinned
      await again.release()
      await ctx.sleep(0.18)
      ctx.log("direct pinned=\(direct), out and back lit=\(backLit) pinned=\(first.pinned)")
      ctx.expect(direct, "travel across the labeled empty Pin cell pins the first page")
      ctx.expect(backLit && first.pinned, "out and back onto the same cell also pins it")
      ctx.capture(t.w, "pin-cell-return-after")
    }

    for route in ["slow pin between two pins", "fast pin at the end", "overshoot back to first pin",
                  "last pin out into pages", "folder into populated Pinned", "empty section via Pin cell"] {
      s.test("strip mouse route \(route)", requires: req) { ctx in
        let t = try await self.topStrip(ctx, tree: ["one", "two", "three", "loose", "member", "main"].map { ($0, []) },
                                        folder: ["member"])
        let r = StripMouseReview(t: t, ctx: ctx)
        let loose = try t.page("loose"), main = try t.page("main")
        if route != "empty section via Pin cell" {
          for name in ["one", "two", "three"] { t.app.actions.togglePin(try t.page(name), notify: false) }
        }
        if ["fast pin at the end", "last pin out into pages", "folder into populated Pinned"].contains(route) {
          t.app.sidebarPlacement = .bottom
        }
        await ctx.sleep(0.42)
        let initial = r.pinned
        var expected = initial
        var source = loose.id
        switch route {
        case "overshoot back to first pin", "last pin out into pages": source = try ctx.unwrap(initial.last, "last pin")
        case "folder into populated Pinned": source = t.folder.id
        default: break
        }
        let g = try await r.lift(source)
        await ctx.sleep(0.18)
        StripPillDragProbe.trace = []
        let destination: NSPoint
        switch route {
        case "empty section via Pin cell":
          destination = r.at(try r.frame("strip.pin.cell"))
          expected = [source]
        case "last pin out into pages":
          let p = try r.pill(main.id)
          destination = NSPoint(x: p.maxX - 5, y: p.midY)
          expected.removeAll { $0 == source }
        case "overshoot back to first pin":
          let away = try r.pill(main.id)
          await g.move(to: NSPoint(x: away.minX - 1, y: away.midY), duration: 0.025, hz: 20)
          try await ctx.waitUntil("the overshoot opens a slot in Main", timeout: 3) {
            guard let slot = E2EViewFrames.frame("strip.dropSlot", in: t.w),
                  let rule = try? r.rule() else { return false }
            return slot.minX > rule.midX && !StripPillDragProbe.slotInPinned
          }
          let p = try r.pill(initial[0])
          destination = NSPoint(x: p.minX + 3, y: p.midY)
          expected.removeAll { $0 == source }
          expected.insert(source, at: 0)
        case "fast pin at the end":
          let p = try r.pill(initial[2])
          destination = NSPoint(x: p.maxX - 3, y: p.midY)
          expected.append(source)
        default:
          let p = try r.pill(initial[1])
          destination = NSPoint(x: p.minX + 3, y: p.midY)
          expected.insert(source, at: 1)
        }
        // The drop areas a lift opens can slide the destination under the hand where it picked the pill up: a hand that
        // hasn't moved is a short lift (it stays home, as its slot shows), so a hand aiming there comes along the row.
        if abs(destination.x - g.position.x) < StripDrag.homeTravel + 8 {
          await g.move(to: NSPoint(x: destination.x + 60, y: destination.y), duration: route == "fast pin at the end" ? 0.035 : 0.2)
        }
        await g.move(to: destination, duration: route == "fast pin at the end" ? 0.035 : 0.48)
        await g.hover(route == "fast pin at the end" ? 0.03 : 0.16)
        r.state("\(route)-held", g)
        await g.release(hold: 0.02)
        await ctx.sleep(0.2)
        ctx.log("route=\(route) trace: \(StripPillDragProbe.trace.joined(separator: " | "))")
        ctx.log("route=\(route) wanted=\(expected.map { String($0.uuidString.prefix(4)) }) actual=\(r.pinned.map { String($0.uuidString.prefix(4)) }) end=\(StripPillDragProbe.ends.last ?? "-")")
        ctx.expect(r.pinned == expected, "the drawn destination produces the requested pinned order")
        if source == t.folder.id { ctx.expect(FolderLayout.pages(in: t.folder).count == 1, "the pinned folder keeps its member") }
        ctx.capture(t.w, "\(route)-after")
      }
    }

    s.test("strip mouse route compact pair shows two favicons and its right one detaches", timeout: 90, requires: req) { ctx in
      let names = (1...45).map { "p\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let roots = t.workspace.primaryTabs.filter { $0.parent == nil }
      try ctx.require(roots.count >= 10, "overflow row")
      let (main, side, shown) = (roots[2], roots[4], roots[0])
      try ctx.require(t.app.actions.attach(side, to: main), "a pair")
      t.app.actions.goToTab(shown)
      await ctx.sleep(0.4)
      let pair = try r.pill(main.id)
      let visible = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pill.\(main.id.uuidString)", in: t.w), "pair visible in the scroller")
      try ctx.require(abs(pair.width - 55) <= 1 && abs(pair.width - visible.width) <= 1, "both favicon tiles fully in view", NSStringFromRect(pair))
      let g = try await r.lift(main.id, fraction: 0.73)
      await ctx.sleep(0.16)
      let copy = try ctx.unwrap(r.carried, "carried copy")
      ctx.log("compact pair width=\(pair.width) carried=\(copy.entry?.id == main.id ? "main" : copy.entry?.id == side.id ? "side" : "?") width=\(copy.frame.width)")
      r.state("compact-pair-right", g)
      ctx.expect(copy.entry?.id == side.id && copy.frame.width == 36, "grabbing the visible right favicon lifts only its page")
      let target = try r.pill(roots[5].id)
      await g.move(to: NSPoint(x: target.maxX - 3, y: target.midY), duration: 0.26)
      await g.release()
      await ctx.sleep(0.22)
      ctx.log("after drop still paired=\(t.workspace.attachedSide(of: main) === side) sideInSide=\(side.displayInSideView)")
      ctx.expect(t.workspace.attachedSide(of: main) == nil && !side.displayInSideView, "the dragged side leaves the pair")
      ctx.capture(t.w, "compact-pair-after")
    }

    s.test("strip mouse route wide pair and detached side use the requested icon widths", requires: req) { ctx in
      let t = try await self.topStrip(ctx, tree: ["main", "side", "pin", "other"].map { ($0, []) }, folder: [])
      let r = StripMouseReview(t: t, ctx: ctx)
      let a = try t.page("main"), b = try t.page("side"), pin = try t.page("pin"), second = try t.page("other")
      t.app.actions.togglePin(pin, notify: false)
      t.app.actions.togglePin(second, notify: false)
      try ctx.require(t.app.actions.attach(b, to: a), "wide pair")
      t.app.actions.goToTab(a)
      await ctx.sleep(0.4)
      for right in [false, true] {
        let start = try r.pill(a.id)
        try ctx.require(start.width >= 60, "wide pair for the control")
        let g = try await r.lift(a.id, fraction: right ? 0.75 : 0.25)
        await ctx.sleep(0.12)
        let first = try r.pill(r.pinned[0]), next = try r.pill(r.pinned[1])
        await g.move(to: NSPoint(x: (first.maxX + next.minX) / 2, y: first.midY), duration: 0.025, hz: 20)
        await ctx.sleep(0.18)
        let copy = try ctx.unwrap(r.carried, "carried pill")
        let f = try r.frame("strip.draggedPill"), slot = try r.frame("strip.dropSlot")
        let count = copy.subviews.filter { $0 is Favicon && !$0.isHidden }.count
        let width: CGFloat = right ? 36 : 55
        ctx.log("right=\(right) ghostWidth=\(f.width) slotWidth=\(slot.width) dxFromCenter=\(g.position.x - f.midX) visibleIcons=\(count)")
        ctx.expect(copy.entry?.id == (right ? b.id : a.id) && count == (right ? 1 : 2), "the carried icon(s) identify the right payload")
        ctx.expect(f.width == width && slot.width == width && abs(g.position.x - f.midX) <= 1, "the icon and slot match and sit under the pointer")
        r.state(right ? "wide-pair-side" : "wide-pair-main", g)
        // Releasing in genuine non-target dead space (the split divider gutter when pane cards are live) cancels cleanly.
        let strip = try r.frame("sidebar")
        let cancelX: CGFloat = if let main = t.app.sidebar.dropFrames.mainCard, let side = t.app.sidebar.dropFrames.sideCard {
          (main.maxX + side.minX) / 2
        } else {
          g.position.x
        }
        await g.move(to: NSPoint(x: cancelX, y: strip.minY - 50), duration: 0.08)
        await g.release()
        await ctx.sleep(0.2)
        try ctx.require(t.workspace.attachedSide(of: a) === b, "control pair still together")
      }
    }

    s.test("strip mouse route holding at a tall drawer edge reaches hidden rows", timeout: 90, requires: req) { ctx in
      let members = (1...24).map { "row\($0)" }
      let t = try await self.topStrip(ctx, tree: (["outside"] + members).map { ($0, []) }, folder: members)
      let r = StripMouseReview(t: t, ctx: ctx)
      await E2EInput.click(at: r.at(try r.pill(t.folder.id)), in: t.w)
      try await ctx.waitUntil("open tall drawer", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: t.w) != nil }
      await ctx.sleep(0.35)
      let pages = FolderLayout.pages(in: t.folder)
      let first = try ctx.unwrap(pages.first, "first drawer row")
      let view = try ctx.unwrap(E2EViewFrames.taggedView("strip.pill.\(first.id.uuidString)", in: t.w), "row")
      let scroll = try ctx.unwrap(view.enclosingScrollView, "drawer scroll")
      let clip = scroll.contentView
      let room = (scroll.documentView?.frame.height ?? 0) - clip.bounds.height
      try ctx.require(room > 100, "several rows are out of view")
      let start = try r.pill(first.id)
      let g = await E2EDragGesture.begin(at: NSPoint(x: start.minX + 55, y: start.midY), in: t.w)
      await g.move(to: NSPoint(x: start.minX + 55, y: start.midY - 9), duration: 0.1)
      let edge = clip.convert(clip.bounds, to: nil)
      let bottom = NSPoint(x: edge.minX + 55, y: edge.minY + 5)
      await g.move(to: bottom, duration: 0.38)
      let offset = clip.bounds.minY
      await g.hover(1.0)
      let held = clip.bounds.minY
      ctx.capture(t.w, "drawer-bottom-held")
      ctx.log("drawer overflow=\(room) pointer=\(NSStringFromPoint(bottom)) bottomEdge=\(edge.minY) at arrival=\(offset) after one second=\(held)")
      ctx.expect(held > offset + 8, "edge holding a drawer row reveals the next rows")
      ctx.expect(held <= room + 0.5, "and stops at the list's end")
      await g.release()
      t.app.sidebar.stripDropDown = nil
    }
  }
}
