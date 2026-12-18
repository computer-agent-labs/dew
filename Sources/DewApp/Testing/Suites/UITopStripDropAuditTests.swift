#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A survey of the strip's drop places (sidebar at the top): a carried pill swept slowly across the whole strip, one
/// point at a time, both ways, then rested and wobbled by a point or two at every place change it met, then let go at
/// each to see where it lands. It logs what it saw (places, ticks, landings) and fails on a place that comes back in one
/// sweep, a rest or wobble that changes the place or ticks, and a release that lands elsewhere than shown.
/// Several minutes a test, so a suite of its own that runs only when named (`ui-strip-survey`), not with `ui`.
extension UISuites {
  func addTopStripDropAuditTests(_ s: E2ESuite) {
    for carried in ["e", "p1", "folder"] {
      s.test("sidebar at the top drop survey \(carried): a slow sweep shows each place once, a rest or a 1-2 pt wobble keeps it with no tick, and a release lands where it shows",
             timeout: 600, requires: [.shellDriver, .fixtures]) { ctx in
        try await self.surveyStripDrops(ctx, carrying: carried)
      }
    }
    s.test("sidebar at the top drop survey across: a page swept slowly down from the strip into the page and back at each pill and between them keeps one place at a time, and held on a folder its drawer's rows the same",
           timeout: 600, requires: [.shellDriver, .fixtures]) { ctx in
      try await self.surveyStripDropsAcross(ctx)
    }
  }

  @MainActor
  private func surveyStripDrops(_ ctx: E2EContext, carrying carried: String) async throws {
    let pinnedMode = PinnedSection.isEnabled
    ctx.onCleanup { PinnedSection.isEnabled = pinnedMode }
    PinnedSection.isEnabled = true
    let names = ["p1", "p2", "a", "b", "b1", "c", "cs", "d", "f1", "f2", "e", "g", "s1"]
    let tree: [(String, [String])] = [("p1", []), ("p2", []), ("a", []), ("b", ["b1"]), ("c", []), ("cs", []), ("d", []),
                                      ("f1", []), ("f2", []), ("e", []), ("g", []), ("s1", [])]
    let t = try await self.topStrip(ctx, tree: tree, folder: ["f1", "f2"])
    let (app, w, workspace) = (t.app, t.w, t.workspace)
    var byID: [UUID: String] = [t.folder.id: "F"]
    for n in names { byID[try t.page(n).id] = n }
    app.actions.pinTabs([try t.page("p1"), try t.page("p2")], pinned: true)
    _ = app.actions.attach(try t.page("cs"), to: try t.page("c"))
    app.actions.toggleTabInSideView(try t.page("s1"))
    if let fav = app.actions.addFavorite(url: try ctx.fixture("/nav/a.html"), title: "Fav", open: false) { byID[fav.id] = "fav" }
    await ctx.sleep(0.8)
    let drag0 = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")

    @MainActor func name(_ id: UUID?) -> String { id.map { byID[$0] ?? String($0.uuidString.prefix(4)) } ?? "-" }
    @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
    @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
    @MainActor func ticks() -> Int { StripFeedbackProbe.haptics + app.dragController.hapticCount }
    @MainActor func entries() -> [String] { SidebarStripRow.strip(for: workspace).entries.map { name($0.id) } }
    /// The place the strip shows (what a release would do), as one word.
    @MainActor func place() -> String {
      let d = drag0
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
        if let div = d.slotDivider { s += " div\(name(div))\(d.slotAfterDivider ? "+" : "")" }
        s += "]"
        parts.append(s)
      }
      if d.freezesPillSlot { parts.append("frozen") }
      return parts.isEmpty ? "nothing" : parts.joined(separator: " ")
    }

    let strip = try ctx.unwrap(frame("sidebar"), "the strip")
    let y = strip.midY
    let initial = entries()
    ctx.log("strip \(NSStringFromRect(strip)) entries \(initial)")
    for (id, n) in byID.sorted(by: { $0.value < $1.value }) {
      if let f = pill(id) { ctx.log("  pill \(n) \(Int(f.minX))-\(Int(f.maxX))") }
    }
    for id in ["strip.newPage", "strip.sideLabel", "strip.side.cell", "strip.pin.cell", "strip.main.cell", "strip.mainLabel", "strip.pinnedRule"] {
      if let f = frame(id) { ctx.log("  \(id) \(Int(f.minX))-\(Int(f.maxX))") }
    }

    // Held on to, not looked up: a release over another workspace's tile takes it out of this one.
    let carriedPage: BrowserTab? = carried == "folder" ? nil : try t.page(carried)
    @MainActor func carriedID() throws -> UUID { carriedPage?.id ?? t.folder.id }
    @MainActor func lift() async throws -> E2EDragGesture {
      let from = try ctx.unwrap(pill(try carriedID()), "\(carried)'s pill")
      let g = await E2EDragGesture.begin(at: NSPoint(x: from.minX + min(14, from.width / 3), y: from.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 14, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("\(carried) is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      await g.hover(0.4)
      return g
    }
    /// Back to where it was before the drop (one Undo for each, with a fallback of a second Undo).
    @MainActor func restore() async {
      app.undo()
      await ctx.sleep(0.5)
      if entries() != initial {
        ctx.log("  (restore: one Undo left \(entries()))")
      }
    }

    // 1. Slow sweeps: one point per event, left to right and back.
    var flips: [String] = []
    var transitions: [(x: CGFloat, from: String, to: String, rightward: Bool)] = []
    var extraTicks: [String] = []
    let g = try await lift()
    let lo = strip.minX + 6, hi = strip.maxX - 6
    await g.move(to: NSPoint(x: lo, y: y), duration: 0.6)
    await g.hover(0.4)
    for rightward in [true, false] {
      var steps: [StripSurveyStep] = [StripSurveyStep(x: g.position.x, place: place(), ticks: ticks())]
      var x = g.position.x
      while rightward ? x < hi : x > lo {
        x += rightward ? 1 : -1
        await g.move(to: NSPoint(x: x, y: y), duration: 0.008)
        steps.append(StripSurveyStep(x: x, place: place(), ticks: ticks()))
      }
      await g.hover(0.4)
      var seen: [String] = [steps[0].place]
      var changes = 0
      for i in 1..<steps.count where steps[i].place != steps[i - 1].place {
        changes += 1
        let (from, to) = (steps[i - 1].place, steps[i].place)
        transitions.append((steps[i].x, from, to, rightward))
        let tickDelta = steps[i].ticks - steps[i - 1].ticks
        if tickDelta > 1 { extraTicks.append("\(rightward ? "→" : "←") x=\(Int(steps[i].x)) \(from) → \(to): \(tickDelta) ticks") }
        if seen.contains(to), to != "nothing", seen.last != to {
          // Back to a place this sweep already left: within how many points?
          let lastAt = steps[..<i].lastIndex { $0.place == to }.map { abs(steps[$0].x - steps[i].x) } ?? 0
          flips.append("\(rightward ? "→" : "←") x=\(Int(steps[i].x)) back to \(to) after \(Int(lastAt)) pt (from \(from))")
        }
        seen.append(to)
      }
      let sweepTicks = steps.last!.ticks - steps[0].ticks
      ctx.log("sweep \(rightward ? "→" : "←"): \(changes) place changes, \(sweepTicks) ticks over \(steps.count) steps")
      var line = ""
      var lastPlace = ""
      for s in steps where s.place != lastPlace {
        line += "\n    x=\(Int(s.x)) \(s.place) (ticks \(s.ticks - steps[0].ticks))"
        lastPlace = s.place
      }
      ctx.log("  places:\(line)")
    }
    await g.release()
    await ctx.sleep(0.6)
    if carried != "folder" {
      let id = try carriedID()
      let home = app.library.workspaces.first { $0.tabs.contains { $0.id == id } }
      ctx.log("released at x=\(Int(g.position.x)) shown \(place()): \(carried) is in \(home.map { $0 === workspace ? "its workspace" : "another workspace" } ?? "no workspace"), windows \(NSApp.windows.filter { $0 is MainWindow }.count), row \(entries())")
    }
    if entries() != initial { await restore() }
    if let carriedPage, carriedPage.workspace !== workspace {
      ctx.log("\(carried) is gone from the workspace after the left-end release; one Undo")
      app.undo()
      await ctx.sleep(0.6)
      try ctx.require(carriedPage.workspace === workspace, "\(carried) is back after Undo")
    }

    // 2. At each change met, rest and wobble by 1-2 pt.
    var unsteady: [String] = []
    var drops: [String] = []
    // One per boundary (both sweeps meet most twice): keyed by place pair and x to within 3 pt.
    var visited: [(CGFloat, String)] = []
    for tr in transitions {
      let key = [tr.from, tr.to].sorted().joined(separator: "|")
      if visited.contains(where: { abs($0.0 - tr.x) < 3 && $0.1 == key }) { continue }
      visited.append((tr.x, key))
      // Come to the boundary from the side the sweep came from, at the sweep's pace for the last 20 pt.
      let g = try await lift()
      let approach = tr.x + (tr.rightward ? -20 : 20)
      await g.move(to: NSPoint(x: approach, y: y), duration: 0.5)
      var x = approach
      while tr.rightward ? x < tr.x : x > tr.x {
        x += tr.rightward ? 1 : -1
        await g.move(to: NSPoint(x: x, y: y), duration: 0.008)
      }
      let atBoundary = place()
      let t0 = ticks()
      var restPlaces: [String] = [atBoundary]
      for _ in 0..<8 {
        await g.hover(0.1)
        if restPlaces.last != place() { restPlaces.append(place()) }
      }
      let restTicks = ticks() - t0
      let settled = place()
      let t1 = ticks()
      var wobblePlaces: [String] = [settled]
      for dx in [1.0, -1.0, 2.0, -2.0, 1.0, -1.0, 0.0] as [CGFloat] {
        await g.move(to: NSPoint(x: tr.x + dx, y: y), duration: 0.03)
        await g.hover(0.06)
        if wobblePlaces.last != place() { wobblePlaces.append(place()) }
      }
      await g.hover(0.4)
      let wobbleTicks = ticks() - t1
      let shown = place()
      if restPlaces.count > 2 || wobblePlaces.count > 2 || restTicks > 1 || wobbleTicks > 0 {
        unsteady.append("x=\(Int(tr.x)) \(tr.rightward ? "→" : "←") \(tr.from) → \(tr.to): rest \(restPlaces.joined(separator: " → ")) (\(restTicks) ticks), wobble \(wobblePlaces.joined(separator: " → ")) (\(wobbleTicks) ticks)")
      }
      // 3. Let go where it shows. Not on the favorites well: one Undo doesn't put the row back after a page made a favorite
      // there, and every place after it would be measured on another row. Off the strip's left end (nothing) instead.
      let id = try carriedID()
      if shown.contains("fav") {
        await g.move(to: NSPoint(x: strip.minX + 2, y: y), duration: 0.2)
        await g.release()
        await ctx.sleep(0.7)
        drops.append("x=\(Int(tr.x)) shown \(shown) → not let go there")
        if entries() != initial { await restore() }
        continue
      }
      await g.release()
      await ctx.sleep(0.7)
      let after = entries()
      let page = carriedPage
      let outcome = "pinned \(page?.pinned ?? t.folder.isPinned) fav \(page?.isFavorite ?? false) side \(page?.displayInSideView ?? false) folder \(page.flatMap { FolderLayout.folder(of: $0) }.map { name($0.id) } ?? "-") parent \(name(page?.parent?.id)) row \(after)"
      var ok: Bool? = nil
      let me = name(id)
      if let i = after.firstIndex(of: me) {
        if shown.contains("pin") || shown.contains("pinned") { ok = page?.pinned ?? t.folder.isPinned }
        if let r = shown.range(of: "S[<") {
          let rest = shown[r.upperBound...].prefix { $0 != " " && $0 != "]" && $0 != ">" }
          ok = (ok ?? true) && after.indices.contains(i + 1) && after[i + 1] == String(rest)
        } else if let r = shown.range(of: "S[>") {
          let rest = shown[r.upperBound...].prefix { $0 != " " && $0 != "]" }
          ok = (ok ?? true) && i > 0 && after[i - 1] == String(rest)
        }
      }
      if shown.contains("fav") { ok = page?.isFavorite == true }
      if shown.contains("sideCell") { ok = page?.displayInSideView == true }
      if shown.contains("inFolder(F)") || shown.contains("heldFolder(F)") { ok = page.flatMap { FolderLayout.folder(of: $0) } === t.folder }
      if shown == "nothing" { ok = after == initial }
      drops.append("x=\(Int(tr.x)) shown \(shown) → \(ok.map { $0 ? "as shown" : "ELSEWHERE" } ?? "?") (\(outcome))")
      if shown == "handed", let page, page.workspace !== workspace {
        drops[drops.count - 1] += " → went to another workspace"
      }
      if after != initial || page?.isFavorite == true || (page.map { $0.workspace !== workspace } ?? false) { await restore() }
      if entries() != initial {
        ctx.log("  state not restored after x=\(Int(tr.x)): \(entries())")
      }
    }

    ctx.log("flips (a place met again in one sweep):\n  " + (flips.isEmpty ? "none" : flips.joined(separator: "\n  ")))
    ctx.log("extra ticks (more than one per change):\n  " + (extraTicks.isEmpty ? "none" : extraTicks.joined(separator: "\n  ")))
    ctx.log("unsteady at rest or wobble:\n  " + (unsteady.isEmpty ? "none" : unsteady.joined(separator: "\n  ")))
    ctx.log("drops:\n  " + drops.joined(separator: "\n  "))
    ctx.expect(flips.isEmpty, "no place comes back in one sweep", "\(flips.count)")
    ctx.expect(unsteady.isEmpty, "a rest or a 1-2 pt wobble keeps the place, with no tick", "\(unsteady.count)")
    ctx.expect(!drops.contains { $0.contains("ELSEWHERE") }, "every release lands where it shows")
  }
}

extension UISuites {
  @MainActor
  fileprivate func surveyStripDropsAcross(_ ctx: E2EContext) async throws {
    let pinnedMode = PinnedSection.isEnabled
    ctx.onCleanup { PinnedSection.isEnabled = pinnedMode }
    PinnedSection.isEnabled = true
    let names = ["p1", "a", "b", "f1", "f2", "f3", "e", "g"]
    let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: ["f1", "f2", "f3"])
    let (app, w, workspace) = (t.app, t.w, t.workspace)
    var byID: [UUID: String] = [t.folder.id: "F"]
    for n in names { byID[try t.page(n).id] = n }
    app.actions.pinTabs([try t.page("p1")], pinned: true)
    await ctx.sleep(0.8)
    let d = try ctx.unwrap(app.dragController.strip?.row.drag, "the strip's drag")
    @MainActor func name(_ id: UUID?) -> String { id.map { byID[$0] ?? String($0.uuidString.prefix(4)) } ?? "-" }
    @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
    @MainActor func pill(_ id: UUID) -> NSRect? { frame("strip.pill.\(id.uuidString)") }
    @MainActor func ticks() -> Int { StripFeedbackProbe.haptics + app.dragController.hapticCount }
    @MainActor func entries() -> [String] { SidebarStripRow.strip(for: workspace).entries.map { name($0.id) } }
    @MainActor func place() -> String {
      guard d.isDragging else { return d.lifted == nil ? "none" : "handed" }
      var parts: [String] = []
      if d.overPin { parts.append("pin") }
      if d.overFavorites { parts.append("fav") }
      if d.overSideCell { parts.append("sideCell") }
      if d.overMainCell { parts.append("mainCell") }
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
        s += "]"
        parts.append(s)
      }
      if d.freezesPillSlot { parts.append("frozen") }
      return parts.isEmpty ? "nothing" : parts.joined(separator: " ")
    }
    let strip = try ctx.unwrap(frame("sidebar"), "the strip")
    let initial = entries()
    var flips: [String] = []
    /// One sweep along `axis` from `a` to `b` (the other coordinate fixed), one point per event; logs the places met.
    @MainActor func sweep(_ g: E2EDragGesture, label: String, from a: NSPoint, to b: NSPoint) async {
      await g.move(to: a, duration: 0.3)
      await g.hover(0.3)
      let n = Int(max(abs(b.x - a.x), abs(b.y - a.y)))
      var steps: [StripSurveyStep] = [StripSurveyStep(x: a.y, place: place(), ticks: ticks())]
      for i in 1...max(1, n) {
        let f = CGFloat(i) / CGFloat(max(1, n))
        let p = NSPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        await g.move(to: p, duration: 0.008)
        steps.append(StripSurveyStep(x: a.x == b.x ? p.y : p.x, place: place(), ticks: ticks()))
      }
      var seen: [String] = [steps[0].place]
      var line = ""
      var last = ""
      for (i, s) in steps.enumerated() where s.place != last {
        line += " | \(Int(s.x)) \(s.place)"
        if i > 0, seen.contains(s.place), seen.last != s.place, s.place != "nothing" {
          flips.append("\(label): back to \(s.place) at \(Int(s.x))")
        }
        seen.append(s.place)
        last = s.place
      }
      ctx.log("\(label): \(steps.last!.ticks - steps[0].ticks) ticks\(line)")
    }
    @MainActor func lift(_ id: UUID) async throws -> E2EDragGesture {
      let from = try ctx.unwrap(pill(id), "\(name(id))'s pill")
      let g = await E2EDragGesture.begin(at: NSPoint(x: from.minX + min(14, from.width / 3), y: from.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 14, y: from.midY), duration: 0.1)
      try await ctx.waitUntil("\(name(id)) is lifted", timeout: 3) { frame("strip.draggedPill") != nil }
      await g.hover(0.4)
      return g
    }
    let e = try t.page("e")
    // Down and back up at each pill's middle, its edges and between pills.
    let xs: [(String, CGFloat)] = try names.filter { $0 != "e" && !["f1", "f2", "f3"].contains($0) }.flatMap { n -> [(String, CGFloat)] in
      let f = try ctx.unwrap(pill(try t.page(n).id), "\(n)'s pill")
      return [("\(n) left edge", f.minX + 3), ("\(n) middle", f.midX), ("after \(n)", f.maxX + 2)]
    } + [("F middle", try ctx.unwrap(pill(t.folder.id), "F").midX)]
    for (label, x) in xs {
      let g = try await lift(e.id)
      // (Window points: y grows upward, the page is under the strip.)
      await sweep(g, label: "down at \(label)", from: NSPoint(x: x, y: strip.maxY - 4), to: NSPoint(x: x, y: strip.minY - 70))
      await sweep(g, label: "up at \(label)", from: NSPoint(x: x, y: strip.minY - 70), to: NSPoint(x: x, y: strip.maxY - 4))
      await g.move(to: NSPoint(x: strip.minX + 2, y: strip.midY), duration: 0.2)
      await g.release()
      await ctx.sleep(0.5)
      if entries() != initial { app.undo(); await ctx.sleep(0.5) }
    }
    // Into the open drawer: held on F's middle its drawer opens; then down its rows and back, and along a row.
    let g = try await lift(e.id)
    let fp = try ctx.unwrap(pill(t.folder.id), "F")
    await g.move(to: NSPoint(x: fp.midX, y: fp.midY), duration: 0.4)
    try await ctx.waitUntil("F's drawer opens", timeout: 3) { app.sidebar.stripDropDown == t.folder.id }
    await g.hover(0.4)
    let drawer = try ctx.unwrap(frame("strip.drawer"), "the drawer")
    ctx.log("drawer \(NSStringFromRect(drawer)), F \(NSStringFromRect(fp))")
    for dx in [-20.0, 0, 30] as [CGFloat] {
      let x = min(max(fp.midX + dx, drawer.minX + 10), drawer.maxX - 10)
      await sweep(g, label: "drawer down at dx \(Int(dx))", from: NSPoint(x: x, y: fp.midY), to: NSPoint(x: x, y: drawer.minY - 10))
      await sweep(g, label: "drawer up at dx \(Int(dx))", from: NSPoint(x: x, y: drawer.minY + 4), to: NSPoint(x: x, y: fp.midY))
    }
    if let row = frame("strip.drawer").map({ NSRect(x: $0.minX, y: $0.maxY - 50, width: $0.width, height: 20) }) {
      await sweep(g, label: "drawer across its second row", from: NSPoint(x: row.minX + 4, y: row.midY), to: NSPoint(x: row.maxX - 4, y: row.midY))
    }
    await g.move(to: NSPoint(x: strip.minX + 2, y: strip.midY), duration: 0.2)
    await g.release()
    ctx.log("flips:\n  " + (flips.isEmpty ? "none" : flips.joined(separator: "\n  ")))
    ctx.expect(flips.isEmpty, "no place comes back in one sweep", "\(flips.count)")
  }
}

private struct StripSurveyStep { var x: CGFloat; var place: String; var ticks: Int }
