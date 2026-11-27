#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Every animation 25 % shorter (`Motion`): the animations that skip `AnimationPolicy` on purpose (they animate with
/// "Allow Animations" off too: the agent's pointer, Lazy Search's presses, the permission guide, setup's pages, …) take
/// `Motion.scaled(_:)`. Measured on screen in the window, per frame: a timed curve and a bouncy spring played the way
/// those places play them, at `Motion.factor` 1 (the unscaled lengths) and 0.75, with Reduce Motion, and with
/// animations off (the unscaled lengths both: what animates then is as at × 1). Explicit only: `motion-length-raw`.
final class MotionLengthRawSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("motion-length-raw", explicitOnly: true) { s in
      s.summary = "Animations outside the policy (Motion.scaled) at × 0.75 of today's on screen; Reduce Motion and animations off as today."
      s.test("raw: a 0.35 s ease-out and a bouncy spring play at × 0.75, same ends; today's with Reduce Motion or animations off",
             timeout: 300, requires: [.shellDriver, .foreground]) { ctx in
        try await MotionLengthRawChecks.raw(ctx)
      }
    }]
  }
}

private struct Way { var name: String; var factor: Double; var reduce: Bool; var animationsOn: Bool }

@MainActor
enum MotionLengthRawChecks {
  static func raw(_ ctx: E2EContext) async throws {
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    MotionMeasure.takeMotion(ctx)
    let animations = app.preferences.enableAnimations
    let content = try ctx.unwrap(w.contentView, "content view")
    // The probe (MotionLengthRawSuite+SwiftUI.swift today, MotionLengthSuite+Twin.swift in the AppKit twin).
    let probe = MotionRawProbeRig(in: content)
    ctx.onCleanup {
      probe.remove()
      app.setBoolPreference(.enableAnimations, animations)
    }
    await ctx.sleep(0.3)

    /// One run of `curve` (as the raw places write it, through `Motion.scaled`): the samples from 0 to 1.
    func run(_ curve: MotionRawCurve) async -> [(t: CFTimeInterval, v: Double)] {
      await probe.run(curve, ctx)
    }

    let ease = MotionRawCurve.ease      // the agent pointer's box leaving: easeOut 0.35 s
    let bouncy = MotionRawCurve.bouncy  // its press coming back: spring 0.3, damping 0.5
    let ways = [Way(name: "today", factor: 1, reduce: false, animationsOn: true),
                Way(name: "x075", factor: 0.75, reduce: false, animationsOn: true),
                Way(name: "reduce", factor: 0.75, reduce: true, animationsOn: true),
                Way(name: "off", factor: 0.75, reduce: false, animationsOn: false)]
    var spans: [String: [Double]] = [:], peaks: [String: [Double]] = [:], ends: [Double] = []
    // A run of each first, not counted: the probe's view is new, and its first animation was seen to start late.
    Motion.factor = 1
    app.setBoolPreference(.enableAnimations, true)
    try await ctx.waitUntil("animations on", timeout: 2) { AnimationPolicy.app.enabled }
    _ = await run(ease)
    _ = await run(bouncy)
    for way in ways {
      Motion.factor = way.factor
      Motion.reduceMotionOverride = way.reduce
      app.setBoolPreference(.enableAnimations, way.animationsOn)
      try await ctx.waitUntil("animations \(way.animationsOn)", timeout: 2) { AnimationPolicy.app.enabled == way.animationsOn }
      for _ in 0..<3 {
        let e = await run(ease)
        if let span = MotionMeasure.span(e) { spans[way.name, default: []].append(span.seconds) }
        let b = await run(bouncy)
        if let peak = b.map(\.v).max() { peaks[way.name, default: []].append(peak) }
        // In place: from its first frame to the one from which it stays within 1 % of 1.
        if let start = b.first?.t, let last = b.lastIndex(where: { abs($0.v - 1) > 0.01 }) {
          spans["\(way.name).spring", default: []].append(b[min(last + 1, b.count - 1)].t - start)
        }
        ends += [e.last?.v, b.last?.v].compactMap { $0 }
      }
    }
    Motion.reduceMotionOverride = false
    app.setBoolPreference(.enableAnimations, animations)
    for (key, values) in spans.sorted(by: { $0.key < $1.key }) {
      ctx.log("\(key): \(values.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ")) ms")
    }
    ctx.log("peaks: \(peaks.mapValues { $0.map { String(format: "%.3f", $0) } })")
    func ratio(_ a: String, _ b: String) -> Double? {
      guard let x = MotionMeasure.median(spans[a] ?? []), let y = MotionMeasure.median(spans[b] ?? []), y > 0 else { return nil }
      return x / y
    }
    for (way, expected) in [("x075", 0.75), ("reduce", 1.0), ("off", 1.0)] {
      for kind in ["", ".spring"] {
        guard let r = ratio(way + kind, "today" + kind) else {
          ctx.expect(false, "\(way)\(kind): measured")
          continue
        }
        ctx.metric("motion.raw.\(way)\(kind).ratio", r, unit: "ratio")
        ctx.expect(abs(r - expected) < 0.1, "raw \(kind.isEmpty ? "ease-out" : "spring") \(way): × \(expected) of today's",
                   String(format: "× %.2f", r))
      }
      if let p = MotionMeasure.median(peaks[way] ?? []), let t = MotionMeasure.median(peaks["today"] ?? []) {
        ctx.expect(abs(p - t) < 0.02, "raw spring \(way): the same bounce", String(format: "peak %.3f vs %.3f", p, t))
      }
    }
    ctx.expect(ends.allSatisfy { abs($0 - 1) < 0.001 }, "every run ends in the same place")
  }
}

/// The two raw curves the spec plays (the app builds its `Animation` from them).
enum MotionRawCurve {
  /// `.easeOut(duration: 0.35)`: the agent pointer's box leaving.
  case ease
  /// `.spring(response: 0.3, dampingFraction: 0.5)`: its press coming back.
  case bouncy
}
