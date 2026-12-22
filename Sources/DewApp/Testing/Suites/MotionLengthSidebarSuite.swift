#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Every animation 25 % shorter (`Motion`), the sidebar and the Workspaces sheet: a reordered row's slide, the
/// workspace row's drop-down (its drip, timed on screen: 200 ms open and 150 ms close), the sheet's opening
/// fan. Each at `Motion.factor` 1 (the unscaled lengths) and 0.75 in the same build, to the same ends; with Reduce
/// Motion (the unscaled lengths) and "Allow Animations" off (as at × 1). Explicit only: `motion-length-sidebar`.
final class MotionLengthSidebarSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("motion-length-sidebar", explicitOnly: true) { s in
      s.summary = "Sidebar and Workspaces sheet animations at × 0.75 of the unscaled lengths, same ends; Reduce Motion and animations off unscaled."
      let needs: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures]
      s.test("rows: a reordered row slides at × 0.75, to the same place", timeout: 300, requires: needs) { ctx in
        try await MotionLengthSidebarChecks.rowSlide(ctx)
      }
      s.test("workspace row: the drop-down opens in 200 ms and closes in 150 ms, unscaled with Reduce Motion, none with animations off", timeout: 600,
             requires: needs) { ctx in
        try await MotionLengthSidebarChecks.drip(ctx)
      }
      s.test("Workspaces sheet: the opening fan plays at × 0.75, unscaled with Reduce Motion", timeout: 300, requires: needs) { ctx in
        try await MotionLengthSidebarChecks.fan(ctx)
      }
    }]
  }
}

@MainActor
enum MotionLengthSidebarChecks {
  // MARK: rows

  static func rowSlide(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    MotionMeasure.takeMotion(ctx)
    try ctx.require(app.preferences.enableAnimations, "animations enabled")
    let list = try ctx.unwrap(app.dragController.tabList, "tab list")
    let table = try ctx.unwrap(list.table, "table")
    let t = try await ctx.workspace(d, "Motion rows", tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])])
    let content = try ctx.unwrap(w.contentView, "content view")
    await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
    let movedID = t.order[0]
    let moved = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: movedID)!), "moved tab")
    var scheduled: [Double: [CFTimeInterval]] = [:]
    var ends: [Double: [NSRect]] = [:]
    for factor in [1.0, 0.75, 1.0, 0.75] {
      Motion.factor = factor
      // Down three rows, then back up: the same two slides at each length.
      for (target, above) in [(t.order[3], false), (t.order[1], true)] {
        let below = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: target)!), "target tab")
        let before = d.e2eSidebarRowFrame(tabID: movedID)
        app.actions.moveTab(moved, relativeTo: below, isAbove: above)
        var duration: CFTimeInterval?
        _ = await ctx.poll(timeout: 2, interval: 0.002) {
          guard d.e2eSidebarRowFrame(tabID: movedID) != before, let index = list.rowIndex(ofTab: moved.id),
                let slide = table.rowView(atRow: index, makeIfNecessary: false)?.layer?.animation(forKey: "dew.slide") else { return false }
          duration = slide.duration
          return true
        }
        if let duration { scheduled[factor, default: []].append(duration) }
        await ctx.sleep(0.6)
        if let frame = d.e2eSidebarRowFrame(tabID: movedID) { ends[factor, default: []].append(frame) }
      }
    }
    ctx.log("scheduled slides: \(scheduled.mapValues { $0.map { String(format: "%.3f", $0) } })")
    ctx.expect(scheduled[1]?.isEmpty == false && scheduled[1]!.allSatisfy { abs($0 - 0.1) < 1e-6 }, "the unscaled slide is 0.1 s",
               "\(scheduled[1] ?? [])")
    ctx.expect(scheduled[0.75]?.isEmpty == false && scheduled[0.75]!.allSatisfy { abs($0 - 0.075) < 1e-6 }, "at × 0.75 it is 0.075 s",
               "\(scheduled[0.75] ?? [])")
    let today = ends[1] ?? [], shorter = ends[0.75] ?? []
    ctx.expect(today.count == shorter.count && zip(today, shorter).allSatisfy { abs($0.minY - $1.minY) < 0.5 && abs($0.minX - $1.minX) < 0.5 },
               "the row ends in the same place at both lengths", "\(today) vs \(shorter)")
  }

  // MARK: workspace row

  /// The drip's length on screen: from its first frame to its last (s), or nil if none ran. Watched from before the
  /// click: the click returns about 60 ms after mouse-up (where the drip starts), which would cut that much off every reading.
  static func dripLength(_ row: WorkspaceRowController, open: @MainActor () async -> Void, _ ctx: E2EContext) async -> CFTimeInterval? {
    let watch = Task { @MainActor () -> CFTimeInterval? in
      var first: CFTimeInterval?, last: CFTimeInterval?
      let t0 = CACurrentMediaTime()
      while CACurrentMediaTime() - t0 < 3 {
        let now = CACurrentMediaTime()
        if row.view?.dripSourceForTests != nil {
          if first == nil { first = now }
          last = now
        } else if first != nil {
          break
        }
        await ctx.sleep(0.004)
      }
      guard let first, let last else { return nil }
      return last - first
    }
    await open()
    return await watch.value
  }

  static func drip(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    MotionMeasure.takeMotion(ctx)
    let animations = app.preferences.enableAnimations
    app.setBoolPreference(.enableAnimations, true)
    ctx.onCleanup { app.setBoolPreference(.enableAnimations, animations) }
    try workspaceRowOn(ctx, app)
    let row = try ctx.unwrap(app.workspaceRow, "row controller")
    _ = try await ctx.workspace(d, "Motion row", tree: [("m1", [])])
    _ = try await ctx.workspace(d, "Motion row 2", tree: [("m2", [])])
    let content = try ctx.unwrap(w.contentView, "content view")
    let away = NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY)
    await E2EInput.hover(to: away, in: w)
    await ctx.sleep(0.6)
    let icon = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "the box at the bottom left")

    /// Opens the row by clicking the box and closes it by clicking again: each drip timed on screen, and where the open row ends.
    @MainActor func once() async throws -> (open: CFTimeInterval?, close: CFTimeInterval?, end: CGRect?) {
      let open = await dripLength(row, open: { await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w) }, ctx)
      try await ctx.waitUntil("the row is open", timeout: 3) { row.isInteractive }
      await ctx.sleep(0.2)
      let end = row.rowFrameInWindow
      let close = await dripLength(row, open: { await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w) }, ctx)
      try await ctx.waitUntil("the row closes", timeout: 3) { !row.isVisible }
      await ctx.sleep(0.8)
      return (open, close, end)
    }

    var opens: [String: [CFTimeInterval]] = [:], closes: [String: [CFTimeInterval]] = [:]
    var ends: [CGRect] = []
    // "reduce": `Motion`'s Reduce Motion stand-in, i.e. the drip's as-designed fallback (factor 1). With the system's
    // Reduce Motion on, the row fades instead (0.12 s at factor 1, unchanged): that Mac can't run this check.
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { try ctx.skip("the system's Reduce Motion is on: the row fades, no drip") }
    for (name, factor, reduce) in [("today", 1.0, false), ("x075", 0.75, false), ("reduce", 0.75, true)] {
      Motion.factor = factor
      Motion.reduceMotionOverride = reduce
      for _ in 0..<3 {
        let (open, close, end) = try await once()
        if let open { opens[name, default: []].append(open) }
        if let close { closes[name, default: []].append(close) }
        if let end { ends.append(end) }
      }
    }
    Motion.reduceMotionOverride = false
    for name in ["today", "x075", "reduce"] {
      ctx.log("drip \(name): open \((opens[name] ?? []).map { String(format: "%.0f", $0 * 1000) }) ms, close \((closes[name] ?? []).map { String(format: "%.0f", $0 * 1000) }) ms")
    }
    func med(_ d: [String: [CFTimeInterval]], _ k: String) -> CFTimeInterval? { MotionMeasure.median(d[k] ?? []) }
    guard let openToday = med(opens, "today"), let openShort = med(opens, "x075"), let openReduced = med(opens, "reduce"),
          let closeToday = med(closes, "today"), let closeShort = med(closes, "x075"), let closeReduced = med(closes, "reduce") else {
      ctx.expect(false, "the drip was timed opening and closing each way", "\(opens) / \(closes)")
      return
    }
    for (key, value) in [("open.today", openToday), ("open.x075", openShort), ("close.today", closeToday), ("close.x075", closeShort)] {
      ctx.metric("motion.drip.\(key)_ms", value * 1000)
    }
    // On screen: from its first frame to its last (a frame either side at 60 Hz).
    let slack = 0.035
    ctx.expect(abs(openToday - WorkspaceDripGeometry.duration) < slack + 0.02, "today the drop-down opens in its designed 0.73 s",
               String(format: "%.0f ms", openToday * 1000))
    ctx.expect(abs(closeToday - WorkspaceDripGeometry.duration / 1.4) < slack + 0.02, "today it closes in its designed 0.52 s",
               String(format: "%.0f ms", closeToday * 1000))
    ctx.expect(abs(openShort - WorkspaceRowView.openLength) < slack, "the drop-down opens in 200 ms",
               String(format: "%.0f ms", openShort * 1000))
    ctx.expect(abs(closeShort - WorkspaceRowView.closeLength) < slack, "the drop-down closes in 150 ms",
               String(format: "%.0f ms", closeShort * 1000))
    ctx.expect(abs(openReduced / openToday - 1) < 0.08 && abs(closeReduced / closeToday - 1) < 0.1,
               "at factor 1 (Reduce Motion, animations off) it plays as designed, as today",
               String(format: "open × %.2f, close × %.2f", openReduced / openToday, closeReduced / closeToday))
    if let lo = ends.map(\.minY).min(), let hi = ends.map(\.minY).max(), let wlo = ends.map(\.width).min(), let whi = ends.map(\.width).max() {
      ctx.expect(hi - lo < 0.5 && whi - wlo < 0.5, "the row ends in the same place every way", "\(ends.count) ends")
    }

    // "Allow Animations" off: no drip at either factor (the row is there at once), as today.
    app.setBoolPreference(.enableAnimations, false)
    try await ctx.waitUntil("animations off", timeout: 2) { !AnimationPolicy.app.enabled }
    for factor in [1.0, 0.75] {
      Motion.factor = factor
      let (open, close, end) = try await once()
      ctx.expect(open == nil && close == nil, "animations off (factor \(factor)): no drip, as today",
                 [open, close].compactMap { $0 }.map { String(format: "%.0f ms", $0 * 1000) }.joined(separator: ", "))
      if let end, let first = ends.first {
        ctx.expect(abs(end.minY - first.minY) < 0.5 && abs(end.width - first.width) < 0.5, "animations off: the same open row")
      }
    }
    app.setBoolPreference(.enableAnimations, true)
  }

  // MARK: Workspaces sheet

  static func fan(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    MotionMeasure.takeMotion(ctx)
    let animations = app.preferences.enableAnimations
    app.setBoolPreference(.enableAnimations, true)
    let savedFan = UserDefaults.standard.object(forKey: WorkspaceOverviewFan.defaultsKey)
    UserDefaults.standard.set(true, forKey: WorkspaceOverviewFan.defaultsKey)
    ctx.onCleanup {
      app.setBoolPreference(.enableAnimations, animations)
      UserDefaults.standard.set(savedFan, forKey: WorkspaceOverviewFan.defaultsKey)
    }
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { try ctx.skip("the system's Reduce Motion is on: no fan") }
    for i in 0..<4 { _ = try await ctx.workspace(d, "Motion fan \(i)", tree: [("f\(i)", [])]) }
    let showAll = try ctx.unwrap(E2EInput.Key.character("a"), "the A key")
    w.makeFirstResponder(nil)

    @MainActor func open() async throws -> (slides: [(duration: CFTimeInterval, delay: CFTimeInterval)], cards: [UUID: CGRect]) {
      WorkspaceOverviewFan.lastScheduled = []
      for event in CommandTrackSuites.keyEvents(showAll, modifiers: [.command, .shift], in: w) { E2EInput.dispatch(event) }
      try await ctx.waitUntil("the Workspaces sheet opens", timeout: 5) { env.modals.modal == .workspaceOverview }
      await ctx.sleep(0.9)
      // By delay (ring), so runs compare slide for slide (they come from a dictionary, in no set order).
      let slides = WorkspaceOverviewFan.lastScheduled.sorted { ($0.delay, $0.duration) < ($1.delay, $1.duration) }
      let cards = WorkspaceOverviewState.shown?.cardFrames ?? [:]
      for event in CommandTrackSuites.keyEvents(.escape, in: w) { E2EInput.dispatch(event) }
      try await ctx.waitUntil("the Workspaces sheet closes", timeout: 5) { env.modals.modal == nil }
      await ctx.sleep(0.5)
      return (slides, cards)
    }

    var runs: [String: (slides: [(duration: CFTimeInterval, delay: CFTimeInterval)], cards: [UUID: CGRect])] = [:]
    for (name, factor, reduce) in [("today", 1.0, false), ("x075", 0.75, false), ("reduce", 0.75, true)] {
      Motion.factor = factor
      Motion.reduceMotionOverride = reduce
      runs[name] = try await open()
    }
    Motion.reduceMotionOverride = false
    for (name, run) in runs.sorted(by: { $0.key < $1.key }) {
      ctx.log("fan \(name): \(run.slides.map { String(format: "%.0f+%.0f ms", $0.delay * 1000, $0.duration * 1000) }.joined(separator: ", "))")
    }
    let today = runs["today"]?.slides ?? [], shorter = runs["x075"]?.slides ?? [], reduced = runs["reduce"]?.slides ?? []
    try ctx.require(!today.isEmpty, "the fan ran (other cards in view)")
    // The slides as designed (`WorkspaceOverview.fan`): 0.24 s for the nearest ring, longer further out, at most 0.32.
    ctx.expect(today.allSatisfy { $0.duration > WorkspaceOverview.fanDuration - 1e-6 && $0.duration < WorkspaceOverview.fanLongestDuration + 1e-6 },
               "the unscaled slides are 0.24 to 0.32 s")
    ctx.expect(shorter.count == today.count && zip(shorter, today).allSatisfy { abs($0.duration - $1.duration * 0.75) < 1e-6
      && abs($0.delay - $1.delay * 0.75) < 2e-3 }, "at × 0.75: each slide and its ring's delay × 0.75")
    ctx.expect(reduced.count == today.count && zip(reduced, today).allSatisfy { abs($0.duration - $1.duration) < 1e-6 },
               "with Reduce Motion: the unscaled slides")
    let cardsToday = runs["today"]?.cards ?? [:], cardsShorter = runs["x075"]?.cards ?? [:]
    ctx.expect(!cardsToday.isEmpty && cardsToday.allSatisfy { id, frame in
      cardsShorter[id].map { abs($0.minX - frame.minX) < 0.5 && abs($0.minY - frame.minY) < 0.5 } ?? false
    }, "the cards end in the same places at both lengths")

    // "Allow Animations" off: no fan, as today.
    app.setBoolPreference(.enableAnimations, false)
    try await ctx.waitUntil("animations off", timeout: 2) { !AnimationPolicy.app.enabled }
    let off = try await open()
    ctx.expect(off.slides.isEmpty, "animations off: no fan, as today")
    app.setBoolPreference(.enableAnimations, true)
  }
}
