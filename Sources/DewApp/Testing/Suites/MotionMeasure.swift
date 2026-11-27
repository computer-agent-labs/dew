#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The motion-length specs' measuring (MotionLengthSuite.swift, MotionLengthSidebarSuite.swift): SwiftUI-free, so the
// AppKit twin (docs/app-ui.md), which builds the sidebar's spec, has it too.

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
