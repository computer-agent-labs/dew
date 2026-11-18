import AppKit
import DewCore
import SwiftUI

/// Every animation 25 % shorter (`Motion`, 17 Nov 2026). Measured on screen, per display frame, against the same
/// build with `Motion.factor` at 1 (the unscaled lengths): each move is fitted to the spring or curve it runs on, and
/// the fitted length at × 0.75 is compared with the one at × 1. Also: the end states are the same at both lengths, and
/// with "Allow Animations" off (instant) or Reduce Motion on (the unscaled lengths) nothing changes against × 1.
/// Explicit only: `motion-length` (one spec per area: `motion-length/shell*`, …).
final class MotionLengthSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("motion-length", explicitOnly: true) { s in
      s.summary = "Animations at × 0.75 of today's: shell, ⌘T backdrop and toasts; same ends; animations off and Reduce Motion as today."
      let needs: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]
      s.test("shell: sidebar, focus mode and ⌘T's backdrop play at × 0.75, to the same ends", timeout: 900, requires: needs) { ctx in
        try await MotionLengthChecks.shell(ctx)
      }
      s.test("toast: slides in at × 0.75 with the same bounce", timeout: 300, requires: needs) { ctx in
        try await MotionLengthChecks.toast(ctx)
      }
      s.test("animations off stays instant and Reduce Motion keeps today's lengths", timeout: 600, requires: needs) { ctx in
        try await MotionLengthChecks.offAndReduced(ctx)
      }
    }]
  }
}

/// Fitting per-frame samples of a move (shared by the motion-length specs).
@MainActor
enum MotionMeasure {
  /// One sampled quantity per display frame while armed.
  @MainActor final class Track {
    var sample: (@MainActor () -> Double?)?
    private(set) var points: [(t: CFTimeInterval, v: Double)] = []
    var armed = false
    func tick(_ t: CFTimeInterval) {
      guard armed, let v = sample?(), points.count < 4000 else { return }
      points.append((t, v))
    }
    func start() { points.removeAll(keepingCapacity: true); armed = true }
    func stop() { armed = false }
  }

  /// The critically damped spring's progress at ωt = τ.
  nonisolated static func progress(_ tau: Double) -> Double { 1 - (1 + tau) * exp(-tau) }

  nonisolated static func tau(for p: Double) -> Double {
    var lo = 0.0, hi = 30.0
    for _ in 0..<60 {
      let mid = (lo + hi) / 2
      if progress(mid) < p { lo = mid } else { hi = mid }
    }
    return (lo + hi) / 2
  }

  /// The response (s) of the critically damped spring the samples follow, from first to last value; nil with too few
  /// frames in flight. Least squares of t against τ(p): slope 1 / ω, response 2π / ω.
  nonisolated static func fittedResponse(_ points: [(t: CFTimeInterval, v: Double)]) -> (response: Double, frames: Int)? {
    guard let a = points.first?.v, let b = points.last?.v, abs(b - a) > 1e-3 else { return nil }
    let pairs = points.compactMap { pt -> (Double, Double)? in
      let p = (pt.v - a) / (b - a)
      return p > 0.03 && p < 0.97 ? (tau(for: p), pt.t) : nil
    }
    guard pairs.count >= 2 else { return nil }
    let n = Double(pairs.count)
    let mx = pairs.map(\.0).reduce(0, +) / n, my = pairs.map(\.1).reduce(0, +) / n
    let sxx = pairs.map { ($0.0 - mx) * ($0.0 - mx) }.reduce(0, +)
    let sxy = pairs.map { ($0.0 - mx) * ($0.1 - my) }.reduce(0, +)
    guard sxx > 0 else { return nil }
    return (2 * .pi * sxy / sxx, pairs.count)
  }

  /// A curve's length whatever its shape: from the first frame past 5 % of the way to the last before 95 % (s). For
  /// timed curves (ease, linear), whose length scales with the duration however they ease.
  nonisolated static func span(_ points: [(t: CFTimeInterval, v: Double)]) -> (seconds: Double, frames: Int)? {
    guard let a = points.first?.v, let b = points.last?.v, abs(b - a) > 1e-3 else { return nil }
    let inFlight = points.filter { let p = ($0.v - a) / (b - a); return p > 0.05 && p < 0.95 }
    guard let first = inFlight.first, let last = inFlight.last, inFlight.count >= 2 else { return nil }
    return (last.t - first.t, inFlight.count)
  }

  /// Frames between the start and the end value, more than 2 % of the way from either (an instant change has none):
  /// as a share of the move, so a 0…1 opacity counts as a 300 pt slide does.
  nonisolated static func framesInBetween(_ points: [(t: CFTimeInterval, v: Double)]) -> Int {
    guard let a = points.first?.v, let b = points.last?.v, abs(b - a) > 1e-3 else { return 0 }
    return points.filter { let p = ($0.v - a) / (b - a); return p > 0.02 && p < 0.98 }.count
  }

  static func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
    guard let view else { return nil }
    if let match = view as? T { return match }
    for sub in view.subviews { if let found = find(type, in: sub) { return found } }
    return nil
  }

  /// Sets `Motion` for the test and puts it back after.
  static func takeMotion(_ ctx: E2EContext) {
    let saved = (Motion.factor, Motion.reduceMotionOverride)
    ctx.onCleanup { (Motion.factor, Motion.reduceMotionOverride) = saved }
    Motion.reduceMotionOverride = false
  }

  static func median(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.sorted()[values.count / 2] }
}

@MainActor
enum MotionLengthChecks {
  typealias Track = MotionMeasure.Track

  struct Move {
    var name: String
    /// The designed response (s) of the spring it runs on.
    var token: Double
    var sample: @MainActor () -> Double?
    var act: @MainActor () async -> Void
    var reached: @MainActor () -> Bool
    var clearsFocus = true
  }

  /// What each move measures, with the rig.
  static func moves(_ rig: ShellPerf.Rig, _ ctx: E2EContext) throws -> [Move] {
    let w = rig.w, app = rig.app, env = rig.env
    let list = try ctx.unwrap(MotionMeasure.find(TabListNSTableView.self, in: w.contentView)?.enclosingScrollView, "the sidebar's list")
    let sidebarX: @MainActor () -> Double? = { Double(list.convert(list.bounds, to: nil).minX) }
    let backdropAlpha: @MainActor () -> Double? = {
      (MotionMeasure.find(ModalBackdropNSView.self, in: w.contentView?.superview)?.e2eHostOpacity).map { Double($0) }
    }
    return [
      Move(name: "sidebar.hide", token: Animation.fastSnapResponse, sample: sidebarX, act: { rig.press(.toggleLeftPanel) },
           reached: { !app.layout.showLeftPanel }),
      Move(name: "sidebar.show", token: Animation.fastSnapResponse, sample: sidebarX, act: { rig.press(.toggleLeftPanel) },
           reached: { app.layout.showLeftPanel }),
      Move(name: "focus.on", token: Animation.slowSmoothResponse, sample: sidebarX, act: { rig.press(.focusMode) },
           reached: { app.focus.focusMode }),
      Move(name: "focus.off", token: Animation.slowSmoothResponse, sample: sidebarX, act: { rig.press(.focusMode) },
           reached: { !app.focus.focusMode }),
      Move(name: "cmdT.open", token: Animation.slowSmoothResponse, sample: backdropAlpha,
           act: { rig.pressKey(.character("t")!, .command) }, reached: { env.modals.modal?.isLazySearch == true }),
      Move(name: "cmdT.close", token: Animation.fastSnapResponse, sample: backdropAlpha, act: { rig.pressKey(.escape) },
           reached: { env.modals.modal == nil }, clearsFocus: false),
    ]
  }

  /// Runs each move `pairs` times at the current `Motion`; per move, its fitted responses, its end values, and the
  /// frames it spent between its start and end.
  static func run(_ moves: [Move], rig: ShellPerf.Rig, track: Track, pairs: Int, _ ctx: E2EContext)
    async -> [String: (fits: [Double], ends: [Double], between: [Int])] {
    var out: [String: (fits: [Double], ends: [Double], between: [Int])] = [:]
    await rig.home()
    rig.parkPointer()
    for pair in 0..<pairs {
      for move in moves {
        if move.clearsFocus { rig.w.makeFirstResponder(nil) }
        track.sample = move.sample
        await ctx.sleep(0.05)
        track.start()
        let input = CACurrentMediaTime()
        await move.act()
        let ok = await ctx.poll(timeout: 3) { move.reached() }
        // Long enough for slowSmooth at × 1 to be within a hair of its end.
        await ctx.sleep(1.2)
        track.stop()
        await ShellPerf.settle(ctx, since: input)
        let points = track.points
        var entry = out[move.name] ?? ([], [], [])
        if let end = points.last?.v { entry.ends.append(end) }
        entry.between.append(MotionMeasure.framesInBetween(points))
        if ok, let fit = MotionMeasure.fittedResponse(points) {
          entry.fits.append(fit.response)
          ctx.log(String(format: "factor %.2f%@ pair %d %@: response %.0f ms, %d frames in flight", Motion.factor,
                         Motion.reduceMotionOverride == true ? " (Reduce Motion)" : "", pair + 1, move.name, fit.response * 1000, fit.frames))
        } else {
          ctx.log("factor \(Motion.factor) pair \(pair + 1) \(move.name): no fit (reached \(ok), \(points.count) frames)")
        }
        out[move.name] = entry
      }
      await rig.home()
    }
    return out
  }

  static func rig(_ ctx: E2EContext) async throws -> (ShellPerf.Rig, Track, E2EFrameTimer) {
    let rig = try await ShellPerf.rig(ctx)
    MotionMeasure.takeMotion(ctx)
    let timer = E2EFrameTimer()
    let track = Track()
    timer.onTick = { track.tick($0) }
    timer.start(on: rig.content, capacity: 60 * 60 * 10)
    ctx.onCleanup { timer.stop() }
    // One ⌘T before measuring: the backdrop's view is made at the first showing, after the first fade's frames would
    // have been sampled (a first ⌘T measured 1 frame and "ended" at 0).
    rig.w.makeFirstResponder(nil)
    rig.pressKey(.character("t")!, .command)
    _ = await ctx.poll(timeout: 3) { rig.env.modals.modal?.isLazySearch == true }
    await ctx.sleep(0.6)
    rig.pressKey(.escape)
    _ = await ctx.poll(timeout: 3) { rig.env.modals.modal == nil }
    await rig.home()
    return (rig, track, timer)
  }

  // MARK: shell

  static func shell(_ ctx: E2EContext) async throws {
    let (rig, track, _) = try await rig(ctx)
    let moves = try moves(rig, ctx)
    Motion.factor = 1
    // 5 pairs: at × 0.75 a fastSnap move has only 3-4 frames in flight at 60 Hz, so one fit can be off by 20 %.
    let today = await run(moves, rig: rig, track: track, pairs: 5, ctx)
    Motion.factor = 0.75
    let shorter = await run(moves, rig: rig, track: track, pairs: 5, ctx)
    for move in moves {
      guard let t = MotionMeasure.median(today[move.name]?.fits ?? []), let s = MotionMeasure.median(shorter[move.name]?.fits ?? []) else {
        ctx.expect(false, "\(move.name): fitted at both lengths")
        continue
      }
      ctx.metric("motion.\(move.name).today_response_ms", t * 1000)
      ctx.metric("motion.\(move.name).x075_response_ms", s * 1000)
      ctx.metric("motion.\(move.name).ratio", s / t, unit: "ratio")
      ctx.expect(abs(t / move.token - 1) < 0.25, String(format: "%@ at × 1 runs on its %.0f ms spring", move.name, move.token * 1000),
                 String(format: "%.0f ms", t * 1000))
      // A 120 ms spring is ± 0.15 at 60 Hz (its fit rests on a few frames); a 400 ms one ± 0.1.
      let slack = move.token < 0.2 ? 0.15 : 0.1
      ctx.expect(abs(s / t - 0.75) < slack, "\(move.name) plays at × 0.75 of today's",
                 String(format: "measured × %.2f (%.0f vs %.0f ms)", s / t, s * 1000, t * 1000))
      // Same end: the last value of every run at both lengths, within a point (a 1x screen rounds a settled edge).
      let ends = (today[move.name]?.ends ?? []) + (shorter[move.name]?.ends ?? [])
      if let lo = ends.min(), let hi = ends.max() {
        ctx.expect(hi - lo < 1, "\(move.name) ends in the same place at both lengths", String(format: "ends %.2f…%.2f", lo, hi))
      }
    }
  }

  // MARK: toast

  static func toast(_ ctx: E2EContext) async throws {
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    MotionMeasure.takeMotion(ctx)
    let animations = app.preferences.enableAnimations
    app.setBoolPreference(.enableAnimations, true)
    ctx.onCleanup {
      app.setBoolPreference(.enableAnimations, animations)
      ToastSlideProbe.log.armed = false
      ToastSlideProbe.log.samples = []
    }
    w.makeFirstResponder(nil)
    app.toasts.clearAll()
    try await ctx.waitUntil("no toast up", timeout: 5) { app.toasts.visibleToasts.isEmpty }
    await ctx.sleep(1.0)
    var result: [Double: (peak: Double, settle: Double, ends: [Double])] = [:]
    for factor in [1.0, 0.75] {
      Motion.factor = factor
      var peaks: [Double] = [], settles: [Double] = [], ends: [Double] = []
      for _ in 0..<3 {
        ToastSlideProbe.log.samples = []
        ToastSlideProbe.log.armed = true
        let posted = CACurrentMediaTime()
        let id = "motion-length.check"
        app.toasts.post(Toast(id: id, title: "Motion check", text: "", icon: "checkmark.circle.fill", iconColorRole: .success))
        await ctx.sleep(1.2)
        ToastSlideProbe.log.armed = false
        let samples = ToastSlideProbe.log.samples
        app.toasts.dismiss(id: id)
        try await ctx.waitUntil("the toast went", timeout: 5) { app.toasts.visibleToasts.isEmpty }
        await ctx.sleep(1.0)
        guard samples.count >= 3 else { ctx.log("factor \(factor): \(samples.count) toast frames"); continue }
        peaks.append(samples.map(\.value).max() ?? 0)
        ends.append(samples.last?.value ?? 0)
        // In place: the frame from which it stays within 1 % of its end.
        let last = samples.lastIndex { abs($0.value - 1) > 0.01 }.map { samples[min($0 + 1, samples.count - 1)].t } ?? samples[0].t
        settles.append(last - posted)
      }
      guard let peak = peaks.max(), let settle = MotionMeasure.median(settles) else {
        ctx.expect(false, "factor \(factor): the toast's spring was seen")
        continue
      }
      ctx.log(String(format: "toast factor %.2f: peak %.3f, in place (±1 %%) %.0f ms after posting", factor, peak, settle * 1000))
      ctx.metric(String(format: "toast.x%03.0f.peak", factor * 100), peak, unit: "ratio")
      ctx.metric(String(format: "toast.x%03.0f.in_place_ms", factor * 100), settle * 1000)
      result[factor] = (peak, settle, ends)
    }
    guard let today = result[1], let shorter = result[0.75] else { return }
    ctx.expect(today.peak > 1.05 && abs(shorter.peak - today.peak) < 0.02, "the toast keeps its bounce (same overshoot)",
               String(format: "peak %.3f vs %.3f", shorter.peak, today.peak))
    ctx.expect(abs(shorter.settle / today.settle - 0.75) < 0.12, "the toast is in place at × 0.75 of today's",
               String(format: "× %.2f (%.0f vs %.0f ms)", shorter.settle / today.settle, shorter.settle * 1000, today.settle * 1000))
    ctx.expect((today.ends + shorter.ends).allSatisfy { abs($0 - 1) < 0.001 }, "the toast ends in its place at both lengths")
  }

  // MARK: animations off, Reduce Motion

  static func offAndReduced(_ ctx: E2EContext) async throws {
    let (rig, track, _) = try await rig(ctx)
    let moves = try moves(rig, ctx)
    // The unscaled lengths: factor 1, animations on.
    Motion.factor = 1
    let today = await run(moves, rig: rig, track: track, pairs: 2, ctx)
    // Reduce Motion with the app at × 0.75: the unscaled lengths.
    Motion.factor = 0.75
    Motion.reduceMotionOverride = true
    let reduced = await run(moves, rig: rig, track: track, pairs: 2, ctx)
    Motion.reduceMotionOverride = false
    // "Allow Animations" off, at × 0.75 and at × 1: nothing moves through in-between frames, either way.
    rig.app.setBoolPreference(.enableAnimations, false)
    try await ctx.waitUntil("animations off", timeout: 2) { !AnimationPolicy.app.enabled }
    let off = await run(moves, rig: rig, track: track, pairs: 1, ctx)
    Motion.factor = 1
    let offToday = await run(moves, rig: rig, track: track, pairs: 1, ctx)
    rig.app.setBoolPreference(.enableAnimations, true)
    for move in moves {
      if let t = MotionMeasure.median(today[move.name]?.fits ?? []), let r = MotionMeasure.median(reduced[move.name]?.fits ?? []) {
        ctx.metric("motion.\(move.name).reduce_motion_ratio", r / t, unit: "ratio")
        ctx.expect(abs(r / t - 1) < 0.1, "\(move.name) with Reduce Motion is today's length",
                   String(format: "× %.2f (%.0f vs %.0f ms)", r / t, r * 1000, t * 1000))
      } else {
        ctx.expect(false, "\(move.name): fitted today and with Reduce Motion")
      }
      // Animations off: what's instant at × 1 is instant at × 0.75, and what animates anyway keeps its × 1 length.
      let offBetween = off[move.name]?.between ?? [], todayBetween = offToday[move.name]?.between ?? []
      ctx.log("\(move.name) animations off: frames in between \(offBetween) at × 0.75, \(todayBetween) at × 1")
      if todayBetween.allSatisfy({ $0 <= 1 }) {
        ctx.expect(offBetween.allSatisfy { $0 <= 1 }, "\(move.name) with animations off is instant, as today", "frames in between \(offBetween)")
      } else if let a = MotionMeasure.median(off[move.name]?.fits ?? []), let b = MotionMeasure.median(offToday[move.name]?.fits ?? []) {
        ctx.expect(abs(a / b - 1) < 0.1, "\(move.name) with animations off keeps today's length",
                   String(format: "× %.2f (%.0f vs %.0f ms)", a / b, a * 1000, b * 1000))
      } else {
        ctx.expect(false, "\(move.name) with animations off: measured at both")
      }
      let ends = [today, reduced, off, offToday].flatMap { $0[move.name]?.ends ?? [] }
      if let lo = ends.min(), let hi = ends.max() {
        ctx.expect(hi - lo < 1, "\(move.name) ends in the same place every way", String(format: "ends %.2f…%.2f", lo, hi))
      }
    }
  }
}
