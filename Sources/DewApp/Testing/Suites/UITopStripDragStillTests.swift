#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A pill carried along the top strip holds its place where the row used to move under the pointer: at the pinned
/// start, by the Pin rule, past the last Main pill and at +'s edges. At each spot, a rest and a wobble of a point or
/// two keep the place and tick at most once.
extension UISuites {
  func addTopStripDragStillTests(_ s: E2ESuite) {
    for carried in ["folder", "page"] {
      s.test("sidebar at the top drag holds still with a \(carried): resting or wobbling a point or two at the pinned start, the Pin rule, the end of Main or + keeps the place and ticks at most once",
             timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
        try await self.stripDragHoldsStill(ctx, carrying: carried)
      }
    }
    s.test("sidebar at the top drag holds still with a subpage: carried up out of its drawer onto the strip and just off it toward the page, no place shows there and nothing ticks",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      try await self.stripSubpageLeavesQuietly(ctx)
    }
  }

  /// A subpage carried onto the strip and on to where nothing is the place: the room it leaves is no place, at the
  /// subpage's own depth or any other, so leaving a place for it doesn't tick.
  @MainActor
  private func stripSubpageLeavesQuietly(_ ctx: E2EContext) async throws {
    let pinnedMode = PinnedSection.isEnabled
    ctx.onCleanup { PinnedSection.isEnabled = pinnedMode }
    PinnedSection.isEnabled = true
    let t = try await self.topStrip(ctx, tree: [("p1", []), ("a", []), ("f1", ["c"]), ("f2", []), ("g", []), ("s1", [])],
                                    folder: ["f1", "f2"])
    let (app, w, workspace) = (t.app, t.w, t.workspace)
    app.actions.pinTabs([try t.page("p1")], pinned: true)
    app.actions.toggleTabInSideView(try t.page("s1"))
    await ctx.sleep(0.8)
    let d = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
    let c = try t.page("c")
    @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
    @MainActor func ticks() -> Int { StripFeedbackProbe.haptics + app.dragController.hapticCount }
    @MainActor func order() -> [UUID] { SidebarStripItems.items(for: workspace).map(\.id) }
    @MainActor func cRow() -> NSRect? {
      guard let drawer = E2EViewFrames.visibleFrame("strip.drawer", in: w) else { return nil }
      return E2EViewFrames.frames("strip.pill.\(c.id.uuidString)", in: w).first { drawer.contains(NSPoint(x: $0.midX, y: $0.midY)) }
    }
    let before = order()
    app.sidebar.stripDropDown = t.folder.id
    try await ctx.waitUntil("the folder's drawer with c", timeout: 3) { cRow() != nil }
    await ctx.sleep(0.5)
    let row = try ctx.unwrap(cRow(), "c's row in the drawer")
    let strip = try ctx.unwrap(frame("sidebar"), "the strip")
    let y = strip.midY
    let gesture = await E2EDragGesture.begin(at: NSPoint(x: row.minX + 14, y: row.midY), in: w)
    await gesture.move(to: NSPoint(x: row.minX + 14, y: row.midY + (strip.midY > row.midY ? 14 : -14)), duration: 0.1)
    try await ctx.waitUntil("c is lifted", timeout: 3) { d.lifted != nil }
    // Up onto the strip, into the spacing right after a pill (no pill's middle, so no hold over a page starts there),
    // clear of the open drawer's side so the step off the strip below meets the page, not the drawer.
    let drawer = frame("strip.drawer")
    let candidates = try ["a", "g"].compactMap { n -> CGFloat? in
      frame("strip.pill.\(try t.page(n).id.uuidString)").map { $0.maxX + 2 }
    }
    let x = try ctx.unwrap(candidates.first { cx in drawer.map { !(($0.minX - 12)...($0.maxX + 12) ~= cx) } ?? true },
                           "a gap clear of the drawer: \(candidates), drawer \(drawer.map(NSStringFromRect) ?? "-")")
    await gesture.move(to: NSPoint(x: x, y: y), duration: 0.5)
    await gesture.hover(0.6)
    try ctx.require(d.isDragging && d.slotRow == .strip && !d.slotIdle, "c shows a place in the strip: \(d.place)")
    _ = ctx.capture(w, "subpage-1-a-place-in-the-strip")
    // Just off the strip toward the page, before the page takes the drag: nothing is the place, the room stays.
    let t0 = ticks()
    let offStrip = strip.midY > row.midY ? strip.minY - 12 : strip.maxY + 12
    await gesture.move(to: NSPoint(x: x, y: offStrip), duration: 0.2)
    await gesture.hover(0.6)
    let off = d.place
    let n = ticks() - t0
    ctx.log("just off the strip: dragging \(d.isDragging), idle \(d.slotIdle), indented \(d.slotIndented), place \(off == StripDrag.Place() ? "nothing" : "\(off)"), \(n) ticks; the drag's last moves:\n    "
      + StripPillDragProbe.trace.suffix(6).joined(separator: "\n    "))
    try ctx.require(d.isDragging, "the strip still has the drag just off it")
    _ = ctx.capture(w, "subpage-2-just-off-the-strip")
    ctx.expectEqual(off, StripDrag.Place(), "just off the strip is no place")
    ctx.expectEqual(n, 0, "leaving a place for no place doesn't tick")
    // Off the strip's left end, where nothing is the place, and let go.
    await gesture.move(to: NSPoint(x: strip.minX + 2, y: y), duration: 0.2)
    await gesture.release()
    await ctx.sleep(0.5)
    if order() != before || c.parent == nil { app.undo(); await ctx.sleep(0.5) }
    try ctx.require(order() == before && c.parent != nil, "the row is as it was")
  }

  @MainActor
  private func stripDragHoldsStill(_ ctx: E2EContext, carrying carried: String) async throws {
    let pinnedMode = PinnedSection.isEnabled
    ctx.onCleanup { PinnedSection.isEnabled = pinnedMode }
    PinnedSection.isEnabled = true
    let names = ["p1", "p2", "a", "b", "c", "f1", "f2", "e", "g", "s1"]
    let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: ["f1", "f2"])
    let (app, w, workspace) = (t.app, t.w, t.workspace)
    app.actions.pinTabs([try t.page("p1"), try t.page("p2")], pinned: true)
    app.actions.toggleTabInSideView(try t.page("s1"))
    await ctx.sleep(0.8)
    let d = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
    var byID: [UUID: String] = [t.folder.id: "F"]
    for n in names { byID[try t.page(n).id] = n }

    @MainActor func name(_ id: UUID?) -> String { id.map { byID[$0] ?? "?" } ?? "-" }
    @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
    @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
    @MainActor func ticks() -> Int { StripFeedbackProbe.haptics + app.dragController.hapticCount }
    @MainActor func entries() -> [String] { SidebarStripRow.strip(for: workspace).entries.map { name($0.id) } }
    /// What a release would do, in a word: the slot's place, a cell, + or a folder.
    @MainActor func place() -> String {
      guard d.isDragging else { return d.lifted == nil ? "none" : "handed" }
      var parts: [String] = []
      if d.overPin { parts.append("pin") }
      if d.overSideCell { parts.append("sideCell") }
      if d.overMainCell { parts.append("mainCell") }
      if d.overMainCreate { parts.append("create") }
      if let f = d.heldFolder { parts.append("heldFolder(\(name(f.id)))") }
      if let f = d.slotFolder { parts.append("inFolder(\(name(f.id)))") }
      if let row = d.slotRow, !d.slotIdle {
        parts.append("\(row == .strip ? "S" : "D")[<\(name(d.slotBefore))>\(name(d.slotAfter))\(d.slotInPinned ? " pinned" : "")]")
      }
      return parts.isEmpty ? "nothing" : parts.joined(separator: " ")
    }

    let strip = try ctx.unwrap(frame("sidebar"), "the strip")
    let y = strip.midY
    let initial = entries()
    let carriedID = try carried == "folder" ? t.folder.id : t.page("e").id
    let p1 = try ctx.unwrap(pill(try t.page("p1").id), "p1")
    let a = try ctx.unwrap(pill(try t.page("a").id), "a")
    let rule = try ctx.unwrap(frame("strip.pinnedRule"), "the pinned rule")
    let side = try ctx.unwrap(frame("strip.sideLabel"), "the Side label")
    let plus = try ctx.unwrap(frame("strip.newPage"), "+")
    let lastMainID = try carried == "folder" ? t.page("g").id : t.folder.id
    let lastMain = try ctx.unwrap(pill(lastMainID), "the last Main pill")
    let spots: [(String, [CGFloat])] = [
      ("pinned start", Array(stride(from: p1.minX - 8, through: p1.minX + 6, by: 2))),
      ("Pin rule", Array(stride(from: rule.minX - 4, through: a.minX + 4, by: 2))),
      ("end of Main", Array(stride(from: lastMain.maxX + 2, through: side.minX + 6, by: 4))),
      ("+", Array(stride(from: plus.minX - 4, through: plus.minX + 4, by: 2)) + Array(stride(from: plus.maxX - 4, through: plus.maxX + 4, by: 2))),
    ]

    var unsteady: [String] = []
    var total = 0
    // On request (`DEW_E2E_RECORD_VIDEO=1`), a film of the carried folder at the pinned start: the pointer's spot as a
    // ripple, and each tick as a cap at the foot.
    let filmPart = NSRect(x: max(0, p1.minX - 220), y: strip.minY - 6, width: 520, height: strip.height + 12)
    let film = E2EVideoRecorder.isRequested && carried == "folder"
      ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("pinned-start-video"), fps: 30,
                      seconds: 90, alone: true, part: filmPart) : nil
    for (label, xs) in spots {
      let filming = film != nil && label == "pinned start"
      for x in xs {
        let from = try ctx.unwrap(pill(carriedID), "the carried pill")
        let g = await E2EDragGesture.begin(at: NSPoint(x: from.minX + min(14, from.width / 3), y: from.midY), in: w)
        await g.move(to: NSPoint(x: g.position.x + 14, y: from.midY), duration: 0.1)
        try await ctx.waitUntil("the pill is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
        await g.hover(0.3)
        // The last 15 pt at a slow drag's pace, one point per event, then a rest and a wobble.
        await g.move(to: NSPoint(x: x - 15, y: y), duration: 0.4)
        var px = x - 15
        while px < x {
          px += 1
          await g.move(to: NSPoint(x: px, y: y), duration: 0.008)
        }
        // A carried page resting just inside a pill's side opens the Subpage chooser there (a hold over a page, with its
        // own timing and halves), and the wobble steps on and off that pill: not an edge between places, passed over.
        let onPillSide = carried == "page" && (names.map { try? t.page($0).id } + [t.folder.id]).contains { id in
          guard let id, id != carriedID, let f = pill(id), f.minX <= x, x < f.maxX else { return false }
          return x - f.minX < 3 || f.maxX - x < 3
        }
        if onPillSide {
          ctx.log("\(label) x=\(Int(x)): just inside a pill's side once lifted, passed over")
        } else {
          let t0 = ticks()
          StripPillDragProbe.trace.removeAll()
          var places = [place()]
          if filming { film?.mark("x=\(Int(x)): rest, then a 1-2 pt wobble") }
          var filmedTicks = 0
          @MainActor func filmStep() {
            guard filming, let film else { return }
            film.click(at: g.position)
            if ticks() - t0 > filmedTicks {
              filmedTicks = ticks() - t0
              film.key("tick \(filmedTicks)")
            }
          }
          for _ in 0..<8 {
            await g.hover(0.1)
            filmStep()
            if places.last != place() { places.append(place()) }
          }
          for dx in [1.0, -1.0, 2.0, -2.0, 1.0, -1.0, 0.0] as [CGFloat] {
            await g.move(to: NSPoint(x: x + dx, y: y), duration: 0.03)
            await g.hover(0.06)
            filmStep()
            if places.last != place() { places.append(place()) }
          }
          await g.hover(0.3)
          let n = ticks() - t0
          total += n
          if filming { film?.mark("x=\(Int(x)): \(n) ticks, \(places.joined(separator: " → "))") }
          if places.count > 2 || n > 1 {
            unsteady.append("\(label) x=\(Int(x)): \(places.joined(separator: " → ")) (\(n) ticks)")
            let span = { (r: CGRect?) in r.map { "\(Int($0.minX))-\(Int($0.maxX))" } ?? "-" }
            ctx.log("\(label) x=\(Int(x)): rule \(span(d.pinnedRuleHit)) slot \(span(d.stripSlot)), the drag's last moves:\n    "
              + StripPillDragProbe.trace.suffix(12).joined(separator: "\n    "))
          }
        }
        // Off the strip's left end, where nothing is the place, and let go.
        await g.move(to: NSPoint(x: strip.minX + 2, y: y), duration: 0.2)
        await g.release()
        await ctx.sleep(0.4)
        if entries() != initial { app.undo(); await ctx.sleep(0.5) }
        try ctx.require(entries() == initial, "the row is as it was after \(label) x=\(Int(x)): \(entries())")
      }
      if filming, let film { ctx.log("film: \(try await film.finish()) frames") }
    }
    ctx.log("ticks at rest or wobble, all spots: \(total)")
    ctx.log("unsteady:\n  " + (unsteady.isEmpty ? "none" : unsteady.joined(separator: "\n  ")))
    ctx.expect(unsteady.isEmpty, "a rest or a 1-2 pt wobble keeps the place and ticks at most once", "\(unsteady.count)")
  }
}
