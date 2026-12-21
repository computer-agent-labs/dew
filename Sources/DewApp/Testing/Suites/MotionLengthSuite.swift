
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Every animation 25 % shorter (`Motion`, 17 Nov 2026). Measured on screen, per display frame, against the same
/// build with `Motion.factor` at 1 (the unscaled lengths): each move is fitted to the spring or curve it runs on, and
/// the fitted length at × 0.75 is compared with the one at × 1. Also: the end states are the same at both lengths, and
/// with "Allow Animations" off (instant) nothing changes against × 1. With Reduce Motion on, the sidebar and Focus
/// crossfade where they show instead of moving (design rule M7), and the command bar's backdrop keeps its unscaled length.
/// Explicit only: `motion-length` (one spec per area: `motion-length/shell*`, …).
final class MotionLengthSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("motion-length", explicitOnly: true) { s in
      s.summary = "Animations at × 0.75 of the unscaled lengths: shell, ⌘K backdrop and toasts; same ends; animations off instant; Reduce Motion crossfades the shell in place."
      let needs: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]
      s.test("shell: sidebar, focus mode and ⌘K's backdrop play at × 0.75, to the same ends", timeout: 900, requires: needs) { ctx in
        try await MotionLengthChecks.shell(ctx)
      }
      s.test("toast: slides in at × 0.75 with the same bounce", timeout: 300, requires: needs) { ctx in
        try await MotionLengthChecks.toast(ctx)
      }
      s.test("animations off stays instant and Reduce Motion crossfades the shell in place", timeout: 600, requires: needs) { ctx in
        try await MotionLengthChecks.offAndReduced(ctx)
      }
    }]
  }
}

@MainActor
enum MotionLengthChecks {
  typealias Track = MotionMeasure.Track

  /// What a move does with Reduce Motion on.
  enum Reduced {
    /// Plays at its unscaled length (the command bar's backdrop, a fade already).
    case unscaled
    /// Crossfades where it shows, then takes its new place at once: nothing moves through in-between frames (the
    /// sidebar and Focus, design rule M7).
    case inPlace
  }

  struct Move {
    var name: String
    /// The designed response (s) of the spring it runs on.
    var token: Double
    var sample: @MainActor () -> Double?
    var act: @MainActor () async -> Void
    var reached: @MainActor () -> Bool
    var clearsFocus = true
    var reduced = Reduced.inPlace
  }

  /// What each move measures, with the rig.
  static func moves(_ rig: ShellPerf.Rig, _ ctx: E2EContext) throws -> [Move] {
    let w = rig.w, app = rig.app, env = rig.env
    let list = try ctx.unwrap(MotionMeasure.find(TabListNSTableView.self, in: w.contentView)?.enclosingScrollView, "the sidebar's list")
    let sidebarX: @MainActor () -> Double? = { MotionMeasure.onScreenMinX(of: list) }
    let backdropAlpha: @MainActor () -> Double? = { MotionMeasure.backdropOpacity(in: w) }
    return [
      Move(name: "sidebar.hide", token: MotionMeasure.fastSnapResponse, sample: sidebarX, act: { rig.press(.toggleLeftPanel) },
           reached: { !app.layout.showLeftPanel }),
      Move(name: "sidebar.show", token: MotionMeasure.fastSnapResponse, sample: sidebarX, act: { rig.press(.toggleLeftPanel) },
           reached: { app.layout.showLeftPanel }),
      Move(name: "focus.on", token: MotionMeasure.slowSmoothResponse, sample: sidebarX, act: { rig.press(.focusMode) },
           reached: { app.focus.focusMode }),
      Move(name: "focus.off", token: MotionMeasure.slowSmoothResponse, sample: sidebarX, act: { rig.press(.focusMode) },
           reached: { !app.focus.focusMode }),
      // ⌘K over the page: the floating command bar, over its backdrop. ⌘T's search is drawn in its New Page, with none.
      Move(name: "cmdK.open", token: MotionMeasure.slowSmoothResponse, sample: backdropAlpha,
           act: { rig.pressKey(.character("k")!, .command) }, reached: { env.floatingLazySearchShown }, reduced: .unscaled),
      Move(name: "cmdK.close", token: MotionMeasure.fastSnapResponse, sample: backdropAlpha, act: { rig.pressKey(.escape) },
           reached: { env.modals.modal == nil }, clearsFocus: false, reduced: .unscaled),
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
        // Wait at least the spring's settle window (scaled by Motion.factor) and until samples stop moving, up to 1.2 s.
        let minWait = AnimationPolicy.app.enabled ? max(0.25, move.token * Motion.factor * 2.2) : 0.15
        let deadline = input + 1.2
        while CACurrentMediaTime() < deadline {
          let elapsed = CACurrentMediaTime() - input
          if ok && elapsed >= minWait {
            let pts = track.points
            if pts.count >= 6 {
              let tail = pts.suffix(6)
              let span = (tail.map(\.v).max() ?? 0) - (tail.map(\.v).min() ?? 0)
              if span < 0.001 && CACurrentMediaTime() >= ShellPerfCounters.motionUntil { break }
            }
          }
          await ctx.sleep(0.02)
        }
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
    // One ⌘K before measuring: the backdrop's view is made at the first showing, after the first fade's frames would
    // have been sampled (a first opening measured 1 frame and "ended" at 0).
    rig.w.makeFirstResponder(nil)
    rig.pressKey(.character("k")!, .command)
    _ = await ctx.poll(timeout: 3) { rig.env.floatingLazySearchShown }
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
      ctx.expect(abs(s / t - 0.75) < slack, "\(move.name) plays at × 0.75 of the unscaled length",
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
      MotionMeasure.toastSlide.armed = false
      MotionMeasure.toastSlide.samples = []
    }
    w.makeFirstResponder(nil)
    app.toasts.clearAll()
    try await ctx.waitUntil("no toast up", timeout: 5) { app.toasts.visibleToasts.isEmpty }
    await ctx.sleep(0.3)
    var result: [Double: (peak: Double, settle: Double, ends: [Double])] = [:]
    for factor in [1.0, 0.75] {
      Motion.factor = factor
      var peaks: [Double] = [], settles: [Double] = [], ends: [Double] = []
      for _ in 0..<3 {
        MotionMeasure.toastSlide.samples = []
        MotionMeasure.toastSlide.armed = true
        let posted = CACurrentMediaTime()
        let id = "motion-length.check"
        app.toasts.post(Toast(id: id, title: "Motion check", text: "", icon: "checkmark.circle.fill", iconColorRole: .success))
        let toastDeadline = posted + 1.2
        while CACurrentMediaTime() < toastDeadline {
          let s = MotionMeasure.toastSlide.samples
          if CACurrentMediaTime() - posted >= 0.4 * factor && s.count >= 6 && s.suffix(6).allSatisfy({ abs($0.value - 1) < 0.001 }) { break }
          await ctx.sleep(0.02)
        }
        MotionMeasure.toastSlide.armed = false
        let samples = MotionMeasure.toastSlide.samples
        app.toasts.dismiss(id: id)
        try await ctx.waitUntil("the toast went", timeout: 5) { app.toasts.visibleToasts.isEmpty }
        await ctx.sleep(0.3)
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
    ctx.expect(abs(shorter.settle / today.settle - 0.75) < 0.12, "the toast is in place at × 0.75 of the unscaled time",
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
    // Reduce Motion with the app at × 0.75: the shell crossfades in place, the backdrop at its unscaled length.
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
      switch move.reduced {
      case .inPlace:
        let between = reduced[move.name]?.between ?? []
        ctx.expect(!between.isEmpty && between.allSatisfy { $0 <= 1 }, "\(move.name) with Reduce Motion crossfades in place, moving through no frames",
                   "frames in between \(between)")
      case .unscaled:
        if let t = MotionMeasure.median(today[move.name]?.fits ?? []), let r = MotionMeasure.median(reduced[move.name]?.fits ?? []) {
          ctx.metric("motion.\(move.name).reduce_motion_ratio", r / t, unit: "ratio")
          ctx.expect(abs(r / t - 1) < 0.1, "\(move.name) with Reduce Motion is the unscaled length",
                     String(format: "× %.2f (%.0f vs %.0f ms)", r / t, r * 1000, t * 1000))
        } else {
          ctx.expect(false, "\(move.name): fitted today and with Reduce Motion")
        }
      }
      // Animations off: what's instant at × 1 is instant at × 0.75, and what animates anyway keeps its × 1 length.
      let offBetween = off[move.name]?.between ?? [], todayBetween = offToday[move.name]?.between ?? []
      ctx.log("\(move.name) animations off: frames in between \(offBetween) at × 0.75, \(todayBetween) at × 1")
      if todayBetween.allSatisfy({ $0 <= 1 }) {
        ctx.expect(offBetween.allSatisfy { $0 <= 1 }, "\(move.name) with animations off is instant, as today", "frames in between \(offBetween)")
      } else if let a = MotionMeasure.median(off[move.name]?.fits ?? []), let b = MotionMeasure.median(offToday[move.name]?.fits ?? []) {
        ctx.expect(abs(a / b - 1) < 0.1, "\(move.name) with animations off keeps the unscaled length",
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

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

// What the motion-length specs read of the app's curves.
extension MotionMeasure {
  /// `fastSnap`'s and `slowSmooth`'s responses as designed (s).
  static var fastSnapResponse: Double { Animation.fastSnapResponse }
  static var slowSmoothResponse: Double { Animation.slowSmoothResponse }

  /// The command bar's backdrop opacity on screen now (the render server's, mid-fade); nil before the layer is made.
  static func backdropOpacity(in w: NSWindow) -> Double? {
    find(ModalLayer.self, in: w.contentView?.superview).map { Double($0.e2eBackdropOpacity) }
  }

  /// `view`'s left edge in its window as drawn now. The app sets a view's frame to its end at once and moves its layer on
  /// the render server (`LayerMotion`, additive), so the frame alone never moves: add each layer's offset on screen up to
  /// the window. A position is in the frame already, so only its presentation against its model counts; a transform's
  /// or sublayer transform's translation is in no frame, so all of it as drawn counts. The sidebar slides out that way:
  /// its frame stays where it shows and its sublayer transform carries it past the edge.
  static func onScreenMinX(of view: NSView) -> Double {
    var x = Double(view.convert(view.bounds, to: nil).minX)
    var layer = view.layer
    while let l = layer {
      let shown = l.presentation() ?? l
      x += Double(shown.position.x - l.position.x) + Double(shown.transform.m41)
      if let parent = l.superlayer { x += Double((parent.presentation() ?? parent).sublayerTransform.m41) }
      layer = l.superlayer
    }
    return x
  }

  /// The toast stack's slide-in, a value per frame (0 → 1, past 1 with its bounce) while armed.
  static var toastSlide: MotionProbeLog { ToastSlideProbe.log }
}

/// The rig for `motion-length-raw` (MotionLengthRawSuite.swift): a small layer's position run 0 → 100 pt with
/// `LayerMotion` on the curve through `Motion.scaled`, not gated (as the raw places are), read from the render server
/// once a frame.
@MainActor
final class MotionRawProbeRig: NSObject {
  private let view = NSView(frame: NSRect(x: 2, y: 2, width: 8, height: 8))
  private let dot = CALayer()
  private let log = MotionProbeLog()
  private var link: CADisplayLink?

  init(in content: NSView) {
    super.init()
    view.wantsLayer = true
    dot.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    view.layer?.addSublayer(dot)
    content.addSubview(view)
  }

  func remove() {
    link?.invalidate()
    link = nil
    log.armed = false
    view.removeFromSuperview()
  }

  /// One run of `curve` through `Motion.scaled` (raw, `gated: false`): the samples from 0 to 1.
  func run(_ curve: MotionRawCurve, _ ctx: E2EContext) async -> [(t: CFTimeInterval, v: Double)] {
    let animation: Animation = switch curve {
    case .ease: .easeOut(duration: 0.35)
    case .bouncy: .spring(response: 0.3, dampingFraction: 0.5)
    }
    LayerMotion.set(dot, "position.x", to: CGFloat(0), animation: nil, gated: false)
    await ctx.sleep(0.3)
    log.samples = []
    log.armed = true
    if link == nil {
      let link = view.displayLink(target: self, selector: #selector(tick(_:)))
      link.add(to: .main, forMode: .common)
      self.link = link
    }
    log.note(0)
    LayerMotion.set(dot, "position.x", to: CGFloat(100), animation: Motion.scaled(animation), gated: false)
    await ctx.sleep(1.4)
    log.armed = false
    return log.samples.map { (t: $0.t, v: $0.value) }
  }

  @objc private func tick(_ link: CADisplayLink) {
    log.note(Double((dot.presentation() ?? dot).position.x) / 100)
  }
}
