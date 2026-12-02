#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// One drop target at a time, and what it shows is where the page goes: a page let go over a shown target drops there.
/// A section's New Page button is the top of its section;
/// a workspace tile, the favorites, the split screen or an empty section's drop area is lit with no slot in the list; over
/// no target the page is back in its place and a release does nothing.
extension UISuites {
  func addDragOvershootTests(_ s: E2ESuite) {
    s.test("drag: one target at a time and the page goes where it shows; a New Page button is its section's top; over nothing the page goes back and the drop cancels",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarOn()
      await ctx.lockedSectionOn()
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let app = try ctx.unwrap(adapter.app, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")

      @MainActor func order(_ ws: String, _ area: E2ETabSnapshot.Area) -> [String] { ctx.order(d, ws).filter { ctx.tab(d, $0)?.area == area } }
      @MainActor func rowIndex(_ id: String) -> Int? { UUID(uuidString: id).flatMap(list.rowIndex(ofTab:)) }
      @MainActor func makeSidePages(_ ids: [String]) async throws {
        for id in ids { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
        try await ctx.waitUntil("\(ids.count) side pages", timeout: 3) { ids.allSatisfy { ctx.tab(d, $0)?.area == .side } }
        // The list moves their rows into the Side section on its next pass, and the rows slide there (0.1 s).
        try await ctx.waitUntil("their rows in the Side section", timeout: 3) {
          ids.allSatisfy { rowIndex($0).map { $0 >= list.sideStart } == true }
        }
        await E2EInput.settle(0.2)
      }
      /// The middle of row `debugID` (e.g. "create.main", "empty.main") while the list shows it, in window coordinates.
      @MainActor func row(_ debugID: String) -> NSPoint? {
        list.rows.firstIndex { $0.debugID == debugID }.flatMap { list.rowRectInWindow($0) }.map { NSPoint(x: $0.midX, y: $0.midY) }
      }
      /// The middle of the workspace title above the list, in window coordinates.
      @MainActor func title() -> NSPoint? {
        E2EViewFrames.frame("sidebar.workspaceTitle", in: w).map { NSPoint(x: $0.midX, y: $0.midY) }
      }
      /// Picks up page `id` (the list then shows its drag rows: the drop areas).
      @MainActor func pickUp(_ id: String) async throws -> E2EDragGesture {
        try await ctx.env.ensureForeground(w)
        let src = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(ctx.name(d, id))")
        let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.08)
        try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
        try await ctx.waitUntil("Main's New Page button is shown", timeout: 2) { row("create.main") != nil }
        return g
      }
      /// Holds the page over `point` (window coordinates, read when it's needed: the rows move during a drag). Returns
      /// the lit target and the slot in the list.
      @MainActor func hover(_ g: E2EDragGesture, over point: @MainActor () -> NSPoint?, _ what: String) async throws
        -> (target: String?, slot: E2EDragProjection?) {
        await g.move(to: try ctx.unwrap(point(), what), duration: 0.35)
        await g.hover(0.15)
        let target = adapter.dragHoveredTarget(), projection = d.e2eDragProjection()
        let slot = projection?.anchorTabID == nil ? nil : projection
        ctx.log("over \(what): target \(target ?? "none"), slot \(slot.map { "\($0.above ? "above" : "below") \(ctx.name(d, $0.anchorTabID ?? ""))" } ?? "none")")
        return (target, slot)
      }
      @MainActor func release(_ g: E2EDragGesture) async throws {
        await g.release()
        try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      }

      // Main with pages, three side pages.
      let t = try await ctx.workspace(d, "One target", tree: [("a", []), ("b", []), ("c", []), ("s1", []), ("s2", []), ("s3", [])])
      try await makeSidePages([t["s1"], t["s2"], t["s3"]])
      let main = order(t.ws, .main)
      let otherWorkspace = try ctx.unwrap(d.e2eWorkspaces().first { $0.id != t.ws }?.id, "another workspace")
      let tile = try await ctx.visibleWorkspaceTile(d, w, otherWorkspace)

      // A side page dragged up past Main's first page, onto Main's New Page button: the slot above Main's first page,
      // landed.
      var before = d.e2eWorkspaces()
      var g = try await pickUp(t["s3"])
      var over = try await hover(g, over: { row("create.main") }, "Main's New Page button")
      ctx.expectEqual(over.target, "createPage", "the button is the target: the top of its pages")
      ctx.expect(over.slot?.anchorTabID == main.first && over.slot?.above == true, "the slot above Main's first page",
                 String(describing: over.slot))
      try await release(g)
      try await ctx.waitUntil("s3 is a main page", timeout: 3) { ctx.tab(d, t["s3"])?.area == .main }
      ctx.expectEqual(order(t.ws, .main), [t["s3"]] + main, "released on the button: at the top of Main")
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on Main's New Page button")

      // Over a workspace tile only the tile is the target; then over the title above the list, nothing: no target, no
      // slot, the page back in its place in the Side section, and the release does nothing.
      before = d.e2eWorkspaces()
      let orderBefore = ctx.order(d, t.ws)
      g = try await pickUp(t["s2"])
      over = try await hover(g, over: { NSPoint(x: tile.midX, y: tile.midY) }, "another workspace's tile")
      ctx.expectEqual(over.target, "workspace", "the tile is the target")
      ctx.expect(over.slot == nil, "and no slot in the list besides it", String(describing: over.slot))
      over = try await hover(g, over: title, "the workspace title")
      ctx.expect(over.target == nil && over.slot == nil, "over nothing: no target and no slot",
                 "\(over.target ?? "none"), \(String(describing: over.slot))")
      ctx.expect(rowIndex(t["s2"]).map { $0 >= list.sideStart } == true, "the page back in its place, in the Side section")
      try await release(g)
      ctx.expectEqual(ctx.order(d, t.ws), orderBefore, "released over nothing: nothing moved")
      ctx.expectEqual(ctx.tab(d, t["s2"])?.area, .side, "still a side page")
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the release over nothing")
      await ctx.checkPersisted(d, "after the drops above Main")

      // Main empty (every page in Side): its New Page button takes the page with no slot (no page there to place one
      // by), and so does its drop area under it. The hairline and the button stay where they are during the drag (the
      // empty workspace's own New Page row coming and going with the slot would move every row under the pointer).
      let e = try await ctx.workspace(d, "One target empty", tree: [("x", []), ("y", []), ("z", [])])
      try await makeSidePages([e["x"], e["y"], e["z"]])
      ctx.expect(order(e.ws, .main).isEmpty, "Main is empty")
      before = d.e2eWorkspaces()
      g = try await pickUp(e["z"])
      ctx.expectEqual(Array(list.rows.prefix(5).map(\.debugID)), ["header.main", "lockDrop", "actions", "create.main", "empty.main"],
                      "Main's label, the lock drop area, the hairline, the button and Main's drop area while dragging")
      over = try await hover(g, over: { row("create.main") }, "the empty Main's New Page button")
      ctx.expectEqual(over.target, "createPage", "the button is the target")
      ctx.expect(over.slot == nil, "no slot in the Side section besides it", String(describing: over.slot))
      try await release(g)
      try await ctx.waitUntil("z is a main page", timeout: 3) { ctx.tab(d, e["z"])?.area == .main }
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on the empty Main's New Page button")

      try await makeSidePages([e["z"]])
      ctx.expect(order(e.ws, .main).isEmpty, "Main is empty again")
      let others = order(e.ws, .side).filter { $0 != e["z"] }
      before = d.e2eWorkspaces()
      g = try await pickUp(e["z"])
      over = try await hover(g, over: { row("empty.main") }, "Main's drop area")
      ctx.expectEqual(over.target, "emptyArea", "Main's drop area")
      ctx.expect(over.slot == nil, "no slot in the Side section besides it", String(describing: over.slot))
      try await release(g)
      try await ctx.waitUntil("z is a main page again", timeout: 3) { ctx.tab(d, e["z"])?.area == .main }
      ctx.expectEqual(order(e.ws, .side), others, "the other side pages stay")
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on Main's drop area")
      await ctx.checkPersisted(d, "after the drops into the empty Main")

      // Main's only page held still on the Side section's New Page button (then on its header): shown in
      // Side it leaves Main empty, Main's drop area comes and pushes the Side section down under the pointer. The target
      // holds still, and the release does what it shows.
      let f = try await ctx.workspace(d, "One target still", tree: [("m", []), ("s", [])])
      try await makeSidePages([f["s"]])
      before = d.e2eWorkspaces()
      g = try await pickUp(f["m"])
      let sideHeader = try ctx.unwrap(row("create.side"), "the Side section's New Page button")
      await g.move(to: sideHeader, duration: 0.3)
      var seen: [String] = []
      for _ in 0..<6 {
        await g.hover(0.08)
        seen.append("\(adapter.dragHoveredTarget() ?? "none")/\(d.e2eDragProjection()?.anchorTabID.map { ctx.name(d, $0) } ?? "no slot")")
      }
      ctx.log("held on the Side section's button: \(seen.joined(separator: " → "))")
      ctx.expect(Set(seen.suffix(4)).count == 1, "the target holds still under a still pointer", seen.joined(separator: " → "))
      let slotShown = d.e2eDragProjection()?.anchorTabID != nil
      try await release(g)
      try await ctx.waitUntil("the drop settled", timeout: 3) { ctx.tab(d, f["m"])?.area == (slotShown ? .side : .main) }
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop held on the Side section's button")

      // "Drop here to lock": the line says where to drop, and the area above the hairline takes the page, locked, at
      // the Locked section's end, and goes with the drag.
      let k = try await ctx.workspace(d, "One target lock", tree: [("p", []), ("q", []), ("r", [])])
      before = d.e2eWorkspaces()
      g = try await pickUp(k["r"])
      over = try await hover(g, over: { row("lockDrop") }, "the lock drop area")
      ctx.expectEqual(over.target, "lockedSection", "the area is the target")
      try await release(g)
      try await ctx.waitUntil("r is locked, first in the list", timeout: 3) {
        ctx.tab(d, k["r"])?.isLocked == true && ctx.order(d, k.ws).first == k["r"]
      }
      ctx.expect(row("lockDrop") == nil, "the area goes when the drag ends")
      ctx.expectEqual(list.rows.dropFirst().first?.debugID, "actions", "the locked page, then the hairline")
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on the lock drop area")

      // With a locked page, the page shows at the Locked section's end and takes the area's place: one drop area, and
      // the hairline stays put.
      let m = try await ctx.workspace(d, "One target lock slot", tree: [("p", []), ("q", []), ("r", [])])
      if let p = adapter.tab(m["p"]), !p.locked { app.actions.toggleLock(p, notify: false) }
      try await ctx.waitUntil("p locked, first in the list", timeout: 3) {
        ctx.tab(d, m["p"])?.isLocked == true && ctx.order(d, m.ws).first == m["p"]
      }
      // The list shows it: "Drop here to lock" (there until a page is locked) gone and the rows under
      // it moved up into its room, so r is picked up where its row is drawn.
      try await ctx.waitUntil("the list shows p locked: the lock drop area gone", timeout: 3) {
        row("lockDrop") == nil && list.rows.first?.tab?.id.uuidString == m["p"]
      }
      await E2EInput.settle(0.3)
      before = d.e2eWorkspaces()
      g = try await pickUp(m["r"])
      let hairline = try ctx.unwrap(row("actions"), "the hairline").y
      ctx.expect(row("lockDrop") != nil, "the area shows while the page is under the hairline")
      over = try await hover(g, over: { row("lockDrop") }, "the lock drop area")
      ctx.expectEqual(over.target, "lockedSection", "the area is the target")
      ctx.expectEqual(over.slot.flatMap(\.anchorTabID), m["p"], "the page shows right under the locked page")
      ctx.expect(row("lockDrop") == nil && row("lockRoom") != nil, "the page took the area's place",
                 list.rows.map(\.debugID).joined(separator: " "))
      ctx.expectEqual(row("actions")?.y, hairline, "the hairline didn't move")
      ctx.capture(w, "lock-slot-replaces-area")
      try await release(g)
      try await ctx.waitUntil("r is locked, right under p", timeout: 3) {
        ctx.tab(d, m["r"])?.isLocked == true && Array(ctx.order(d, m.ws).prefix(2)) == [m["p"], m["r"]]
      }
      ctx.expect(row("lockRoom") == nil, "the room goes when the drag ends")
      ctx.expect(E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces()).isEmpty, "no tab lost or duplicated")
      ctx.checkTree(d, "after the drop on the lock drop area with a locked page")
    }
  }
}
