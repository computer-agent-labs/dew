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
    for carried in ["page", "pin", "folder's page", "folder"] {
      s.test("sidebar at the top drag sweeps the strip with a \(carried): moved slowly from the strip's left end to its right end and back, with pauses, each place shows once, ticks once, and the slot moves only the way the pointer does",
             timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
        try await self.stripSweep(ctx, carrying: carried)
      }
    }
    s.test("sidebar at the top drag onto the Pinned line with a folder: with pins there, the line and the Pinned section's end are one place, and the folder let go there is pinned at the end",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      try await self.stripFolderOnPinnedLine(ctx)
    }
    s.test("sidebar at the top drag from the Pinned section's end onto empty Main: the move ticks once and the pin let go there is unpinned",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      try await self.stripPinOntoEmptyMain(ctx)
    }
    s.test("sidebar at the top drag across a page pill at a steady pace: let go on its far edge while its hold still waits and the page lands where the slot shows",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      try await self.stripSteadyAcrossPill(ctx)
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

extension UISuites {
  /// A pill carried from the strip's left end to its right end and back, one point an event at a hand's slow pace with
  /// short pauses (none long enough to start a hold over a pill), the way a person looks for a place. Every place along
  /// the way shows once and ticks once, and the slot only moves the way the pointer does: it never goes back, and
  /// nothing between two places shows a place met before. Logs every place met (the pointer's x, the place, where the
  /// slot stands, the ticks) and, with `DEW_E2E_RECORD_VIDEO=1`, films the strip with each tick marked.
  @MainActor
  fileprivate func stripSweep(_ ctx: E2EContext, carrying carried: String) async throws {
    let pinnedMode = PinnedSection.isEnabled
    ctx.onCleanup { PinnedSection.isEnabled = pinnedMode }
    PinnedSection.isEnabled = true
    let names = ["p1", "p2", "a", "b", "b1", "c", "d", "f1", "f2", "e", "g", "s1"]
    let tree: [(String, [String])] = [("p1", []), ("p2", []), ("a", []), ("b", ["b1"]), ("c", []), ("d", []),
                                      ("f1", []), ("f2", []), ("e", []), ("g", []), ("s1", [])]
    let t = try await self.topStrip(ctx, tree: tree, folder: ["f1", "f2"])
    let (app, w, workspace) = (t.app, t.w, t.workspace)
    var byID: [UUID: String] = [t.folder.id: "F"]
    for n in names { byID[try t.page(n).id] = n }
    app.actions.pinTabs([try t.page("p1"), try t.page("p2")], pinned: true)
    app.actions.toggleTabInSideView(try t.page("s1"))
    if let fav = app.actions.addFavorite(url: try ctx.fixture("/nav/a.html"), title: "Fav", open: false) {
      byID[fav.id] = "fav"
      ctx.onCleanup { app.library.removeFavorite(fav) }
    }
    await ctx.sleep(0.8)
    let d = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
    @MainActor func name(_ id: UUID?) -> String { id.map { byID[$0] ?? "?" } ?? "-" }
    @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
    @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
    @MainActor func ticks() -> Int { StripFeedbackProbe.haptics + app.dragController.hapticCount }
    @MainActor func entries() -> [String] { SidebarStripRow.strip(for: workspace).entries.map { name($0.id) } }
    /// What a release would do, in a word (a hold's wait over a pill's middle left out: it changes no place).
    @MainActor func place() -> String {
      guard d.isDragging else { return d.lifted == nil ? "none" : "handed" }
      var parts: [String] = []
      if d.overPin { parts.append("pin") }
      if d.overPinCell { parts.append("pinCell") }
      if d.overFavorites { parts.append("fav") }
      if d.overSideCell { parts.append("sideCell") }
      if d.overMainCell { parts.append("mainCell") }
      if d.overMainCreate { parts.append("create") }
      if let offer = d.pageDropOffer { parts.append("offer(\(name(offer.pageID)):\(offer.selected.map { "\($0)" } ?? "-"))") }
      if let p = d.heldPage { parts.append("held(\(name(p.id)))") }
      if let f = d.heldFolder { parts.append("heldFolder(\(name(f.id)))") }
      if let f = d.slotFolder { parts.append("inFolder(\(name(f.id)))") }
      if let row = d.slotRow, !d.slotIdle {
        var s = "\(row == .strip ? "S" : "D")["
        if let b = d.slotBefore { s += "<\(name(b))" }
        if let a = d.slotAfter { s += ">\(name(a))" }
        if d.slotInPinned { s += " pinned" }
        if d.slotIndented { s += " sub" }
        if d.slotAtPinnedEnd { s += " end" }
        parts.append(s + "]")
      }
      return parts.isEmpty ? "nothing" : parts.joined(separator: " ")
    }
    /// Where the strip's slot stands on screen (window x), while it's shown.
    @MainActor func slotSpan() -> ClosedRange<CGFloat>? {
      guard d.isDragging, d.slotRow == .strip, !d.slotIdle, let slot = d.stripSlot, let space = d.space else { return nil }
      let r = space.convert(slot, to: nil)
      return r.minX...r.maxX
    }

    let strip = try ctx.unwrap(frame("sidebar"), "the strip")
    let y = strip.midY
    let initial = entries()
    ctx.log("strip \(NSStringFromRect(strip)) entries \(initial)")
    for (id, n) in byID.sorted(by: { $0.value < $1.value }) {
      if let f = pill(id) { ctx.log("  pill \(n) \(Int(f.minX))-\(Int(f.maxX))") }
    }
    for id in ["strip.mainLabel", "strip.pinnedRule", "strip.sideLabel", "strip.newPage"] {
      if let f = frame(id) { ctx.log("  \(id) \(Int(f.minX))-\(Int(f.maxX))") }
    }

    // Lift it: a page or a pin from its pill, a folder's page from its row in the folder's drawer, a folder by its pill.
    let carriedPage: BrowserTab? = switch carried {
    case "page": try t.page("e")
    case "pin": try t.page("p1")
    case "folder's page": try t.page("f1")
    default: nil
    }
    let carriedID = carriedPage?.id ?? t.folder.id
    let g: E2EDragGesture
    if carried == "folder's page" {
      app.sidebar.stripDropDown = t.folder.id
      @MainActor func row() -> NSRect? {
        guard let drawer = E2EViewFrames.visibleFrame("strip.drawer", in: w) else { return nil }
        return E2EViewFrames.frames("strip.pill.\(carriedID.uuidString)", in: w).first { drawer.contains(NSPoint(x: $0.midX, y: $0.midY)) }
      }
      try await ctx.waitUntil("the folder's drawer with f1", timeout: 3) { row() != nil }
      await ctx.sleep(0.5)
      let r = try ctx.unwrap(row(), "f1's row in the drawer")
      g = await E2EDragGesture.begin(at: NSPoint(x: r.minX + 14, y: r.midY), in: w)
      await g.move(to: NSPoint(x: r.minX + 14, y: r.midY + (strip.midY > r.midY ? 14 : -14)), duration: 0.1)
    } else {
      let from = try ctx.unwrap(pill(carriedID), "\(carried)'s pill")
      g = await E2EDragGesture.begin(at: NSPoint(x: from.minX + min(14, from.width / 3), y: from.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 14, y: from.midY), duration: 0.1)
    }
    try await ctx.waitUntil("\(carried) is lifted", timeout: 3) { d.lifted != nil }
    let lo = strip.minX + 2, hi = strip.maxX - 2
    await g.move(to: NSPoint(x: lo, y: y), duration: 0.6)
    await g.hover(0.5)

    let filmPart = NSRect(x: strip.minX, y: strip.minY - 70, width: strip.width, height: strip.height + 76)
    let film = E2EVideoRecorder.isRequested
      ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("sweep-video"), fps: 30,
                      seconds: 150, alone: true, part: filmPart) : nil
    // A hand's pace: a point an event, 10-14 ms apart, pausing 0.15-0.35 s every 23-41 pt.
    let gaps: [Int] = [23, 37, 29, 41, 31], pauses: [Double] = [0.15, 0.3, 0.2, 0.35, 0.25]
    var problems: [String] = []
    /// The place as a release lands: a chooser with no choice under the pointer lands where the slot is, a folder lit
    /// by a hold or outlined by the slot takes what's carried the same way, and Pin lands at the Pinned section's end as
    /// the slot there does (`StripDrag.Place.landing`).
    func landing(_ place: String) -> String {
      let tokens = place.split(separator: " ")
      if tokens.contains("pin") || tokens.contains("end]") { return "pinned end" }
      return tokens.filter { !($0.hasPrefix("offer(") && $0.hasSuffix(":-)")) }
        .map { $0.replacingOccurrences(of: "heldFolder(", with: "into(").replacingOccurrences(of: "inFolder(", with: "into(") }
        .joined(separator: " ")
    }
    for rightward in [true, false] {
      let arrow = rightward ? "→" : "←"
      film?.mark("sweep \(arrow)")
      var rows: [String] = []
      var seen: [String] = []
      var last = place(), lastTicks = ticks(), lastSlot = slotSpan()
      var x = g.position.x, step = 0, untilPause = gaps[0], pauseIndex = 0, newPlaces = 0
      let t0 = ticks()
      // The ticks since the landing last changed, and whether that change was to a place (one tick) or to none (none):
      // a tick comes with the row's next layout, an event or so after the change.
      var since = (x: x, ticks: 0, expected: 0, row: 0)
      @MainActor func settle() {
        guard since.ticks != since.expected else { return }
        let what = "\(arrow) x=\(Int(since.x)): \(since.ticks) ticks for \(since.expected == 0 ? "no new place" : "one new place")"
        problems.append(what)
        rows[since.row] += "  ✗ \(since.ticks) TICKS"
      }
      if landing(last) != "nothing", landing(last) != "handed" { seen.append(landing(last)) }
      rows.append("x=\(Int(x)) \(last) slot \(lastSlot.map { "\(Int($0.lowerBound))-\(Int($0.upperBound))" } ?? "-")")
      @MainActor func look() {
        let now = place(), n = ticks(), slot = slotSpan()
        var flags: [String] = []
        let changed = landing(now) != landing(last)
        if changed {
          settle()
          let isPlace = landing(now) != "nothing" && landing(now) != "handed"
          if isPlace {
            if seen.contains(landing(now)) { flags.append("BACK to a place met before") }
            seen.append(landing(now))
            newPlaces += 1
          }
          if let was = lastSlot, let slot, rightward ? slot.lowerBound < was.lowerBound - 2 : slot.lowerBound > was.lowerBound + 2 {
            flags.append("SLOT BACK \(Int(was.lowerBound)) → \(Int(slot.lowerBound))")
          }
          since = (x, 0, isPlace ? 1 : 0, rows.count)
        }
        since.ticks += n - lastTicks
        if now != last || n != lastTicks {
          let line = "x=\(Int(x)) \(now) slot \(slot.map { "\(Int($0.lowerBound))-\(Int($0.upperBound))" } ?? "-") ticks \(n - t0)"
            + (n > lastTicks ? " +\(n - lastTicks)" : "") + (flags.isEmpty ? "" : "  ✗ " + flags.joined(separator: ", "))
          rows.append(line)
          if !flags.isEmpty {
            problems.append("\(arrow) \(line)")
            // What the drag read over the last few events, to see which way it came to the place.
            for entry in StripPillDragProbe.trace.suffix(6) { rows.append("      \(entry)") }
          }
          film?.mark("\(arrow) \(line)")
          if n > lastTicks { film?.key("tick \(n - t0)") }
        }
        if let slot { lastSlot = slot }
        last = now
        lastTicks = n
      }
      while rightward ? x < hi : x > lo {
        x += rightward ? 1 : -1
        step += 1
        await g.move(to: NSPoint(x: x, y: y), duration: step % 2 == 0 ? 0.010 : 0.014)
        if step % 3 == 0 { film?.click(at: g.position) }
        look()
        untilPause -= 1
        if untilPause == 0 {
          let pause = pauses[pauseIndex % pauses.count]
          var waited = 0.0
          while waited < pause {
            await g.hover(0.05)
            waited += 0.05
            look()
          }
          pauseIndex += 1
          untilPause = gaps[pauseIndex % gaps.count]
        }
      }
      await g.hover(0.4)
      look()
      settle()
      ctx.log("sweep \(arrow): \(newPlaces) places, \(ticks() - t0) ticks\n    " + rows.joined(separator: "\n    "))
    }
    if let film { ctx.log("film: \(try await film.finish()) frames") }
    await g.move(to: NSPoint(x: lo, y: y), duration: 0.1)
    await g.release()
    await ctx.sleep(0.6)
    if entries() != initial || carriedPage.map({ $0.workspace !== workspace || $0.parent != nil }) == true { app.undo(); await ctx.sleep(0.5) }
    ctx.log("problems:\n  " + (problems.isEmpty ? "none" : problems.joined(separator: "\n  ")))
    ctx.expect(problems.isEmpty, "each place shows once and ticks once, and the slot moves only the way the pointer does", "\(problems.count)")
  }
}

extension UISuites {
  /// A folder carried onto the Pinned line with pins there lights Pin; moved a few points left, onto the section's end,
  /// it shows its slot there with no tick (the same landing), and let go there it's pinned after the pins.
  @MainActor
  fileprivate func stripFolderOnPinnedLine(_ ctx: E2EContext) async throws {
    let pinnedMode = PinnedSection.isEnabled
    ctx.onCleanup { PinnedSection.isEnabled = pinnedMode }
    PinnedSection.isEnabled = true
    let t = try await self.topStrip(ctx, tree: ["p1", "p2", "a", "f1"].map { ($0, []) }, folder: ["f1"])
    let (app, folder) = (t.app, t.folder)
    let (p1, p2) = (try t.page("p1"), try t.page("p2"))
    app.actions.pinTabs([p1, p2], pinned: true)
    await ctx.sleep(0.6)
    let r = StripMouseReview(t: t, ctx: ctx)
    let d = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
    @MainActor func ticks() -> Int { StripFeedbackProbe.haptics + app.dragController.hapticCount }
    let g = try await r.lift(folder.id)
    let line = try r.rule()
    await g.move(to: NSPoint(x: line.midX + 15, y: line.midY), duration: 0.2)
    for _ in 0..<3 {
      let current = try r.rule()
      await g.move(to: NSPoint(x: current.midX, y: current.midY), duration: 0.08)
      await ctx.sleep(0.05)
    }
    try await ctx.waitUntil("the Pinned line lights Pin for the folder", timeout: 3) { d.overPin }
    await ctx.sleep(0.3)
    let onLine = ticks()
    let rule = try r.rule()
    await g.move(to: NSPoint(x: rule.minX - 6, y: rule.midY), duration: 0.05)
    try await ctx.waitUntil("the folder's slot at the Pinned section's end", timeout: 3) { d.slotAtPinnedEnd && !d.overPin }
    await ctx.sleep(0.3)
    r.state("folder-pinned-end", g)
    ctx.expectEqual(ticks(), onLine, "the line and the section's end are one place: no tick between them")
    await g.release()
    try await ctx.waitUntil("the folder is pinned after the pins", timeout: 3) { r.pinned == [p1.id, p2.id, folder.id] }
  }

  /// With Main empty, Main's place is drawn after the last pin, outside the section. A pin carried from the section's
  /// A page carried at a steady pace from the gap before b into b's far edge and let go at once: b's hold (to drop onto
  /// it) is still waiting, since the pointer never settles, and the release lands where the slot shows, not where it
  /// showed before the pointer reached b.
  @MainActor
  fileprivate func stripSteadyAcrossPill(_ ctx: E2EContext) async throws {
    let t = try await self.topStrip(ctx, tree: ["a", "b", "c", "d", "e", "f"].map { ($0, []) }, folder: [])
    let app = t.app
    app.actions.removeFolder(t.folder)
    await ctx.sleep(0.6)
    let r = StripMouseReview(t: t, ctx: ctx)
    let d = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
    let (b, e) = (try t.page("b"), try t.page("e"))
    @MainActor func order() -> [UUID] { SidebarStripItems.items(for: t.workspace).map(\.id) }
    @MainActor func slot() -> NSRect? { E2EViewFrames.frame("strip.dropSlot", in: t.w) }
    @MainActor func ticks() -> Int { StripFeedbackProbe.haptics + app.dragController.hapticCount }
    let g = try await r.lift(e.id)
    let b0 = try r.pill(b.id)
    await g.move(to: NSPoint(x: b0.minX - 4, y: b0.midY), duration: 0.4)
    await g.hover(0.3)
    try await ctx.waitUntil("the slot stands before b", timeout: 3) {
      guard let s = slot(), let bp = try? r.pill(b.id) else { return false }
      return s.maxX <= bp.minX + 1
    }
    let bp = try r.pill(b.id)
    let end = bp.minX + 0.85 * bp.width
    let t0 = ticks()
    var x = g.position.x
    while x < end {
      x = min(end, x + 2)
      await g.move(to: NSPoint(x: x, y: bp.midY), duration: 0.008, hz: 125)
    }
    let shown = try ctx.unwrap(slot(), "the slot just before the release")
    let bNow = try r.pill(b.id)
    let slotBeforeB = shown.midX < bNow.midX
    let target = StripPillDragProbe.target
    let trace = StripPillDragProbe.trace.suffix(4)
    await g.release(hold: 0)
    try await ctx.waitUntil("the drag ended", timeout: 3) { d.lifted == nil }
    let landed = order()
    let eBeforeB = try ctx.unwrap(landed.firstIndex(of: e.id), "e in the strip") < (try ctx.unwrap(landed.firstIndex(of: b.id), "b"))
    ctx.log("slot \(NSStringFromRect(shown)) b \(NSStringFromRect(bNow)) pointer x \(Int(x)) target '\(target)' ticks \(ticks() - t0)")
    ctx.expect(slotBeforeB == eBeforeB, "e lands on the side of b its slot showed",
               "slot \(slotBeforeB ? "before" : "after") b, e landed \(eBeforeB ? "before" : "after") b; trace \(trace)")
  }

  /// end straight onto it in one move ticks (a new landing: unpinned), and let go there it's unpinned.
  @MainActor
  fileprivate func stripPinOntoEmptyMain(_ ctx: E2EContext) async throws {
    let pinnedMode = PinnedSection.isEnabled
    ctx.onCleanup { PinnedSection.isEnabled = pinnedMode }
    PinnedSection.isEnabled = true
    let t = try await self.topStrip(ctx, tree: ["p1", "p2", "s1"].map { ($0, []) }, folder: [])
    let app = t.app
    app.actions.removeFolder(t.folder)
    let (p1, p2, s1) = (try t.page("p1"), try t.page("p2"), try t.page("s1"))
    app.actions.pinTabs([p1, p2], pinned: true)
    app.actions.toggleTabInSideView(s1)
    await ctx.sleep(0.6)
    let r = StripMouseReview(t: t, ctx: ctx)
    let d = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
    @MainActor func ticks() -> Int { StripFeedbackProbe.haptics + app.dragController.hapticCount }
    let g = try await r.lift(p1.id)
    for _ in 0..<3 {
      let rule = try r.rule()
      await g.move(to: NSPoint(x: rule.minX - 3, y: rule.midY), duration: 0.08)
      await ctx.sleep(0.05)
    }
    try await ctx.waitUntil("the slot at the Pinned section's end", timeout: 3) { d.slotAtPinnedEnd }
    await ctx.sleep(0.3)
    let atEnd = ticks()
    let rule = try r.rule()
    let cell = try r.frame("strip.main.cell")
    // One event, so nothing in between (the line is no place for a pin) can make the tick.
    await g.move(to: NSPoint(x: (rule.maxX + cell.minX) / 2, y: rule.midY), duration: 0.001)
    try await ctx.waitUntil("Main's place shows, outside the section", timeout: 3) {
      !d.slotIdle && d.slotRow == .strip && !d.slotInPinned
    }
    await ctx.sleep(0.3)
    r.state("pin-onto-empty-main", g)
    ctx.expectEqual(ticks(), atEnd + 1, "the move to Main's place ticks once")
    await g.release()
    try await ctx.waitUntil("p1 is unpinned, p2 still pinned", timeout: 3) { !p1.pinned && p2.pinned }
  }
}
