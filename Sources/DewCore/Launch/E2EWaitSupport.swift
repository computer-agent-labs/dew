#if DEW_E2E
import AppKit
import Foundation
import QuartzCore

/// Accumulates cumulative `ctx.sleep(...)` duration and call count for one E2E test.
public struct E2EFixedSleepTracker: Equatable, Sendable {
  /// Cumulative monotonic time spent in fixed sleeps, in milliseconds.
  public private(set) var totalMs: Double
  /// Number of fixed-sleep calls recorded.
  public private(set) var count: Int

  public init(totalMs: Double = 0, count: Int = 0) {
    self.totalMs = totalMs.isFinite && totalMs > 0 ? totalMs : 0
    self.count = max(0, count)
  }

  /// Records one fixed sleep of `elapsedMs` milliseconds (non-finite or negative values add 0 ms).
  public mutating func record(elapsedMs: Double) {
    count += 1
    if elapsedMs.isFinite && elapsedMs > 0 {
      totalMs += elapsedMs
    }
  }
}

/// Core Animation stillness checks for E2E waits (`waitUntilStill`, `settledFrame`).
///
/// Only finite, in-flight animations count as moving: infinite or repeating loops (`repeatCount == .infinity`,
/// `repeatDuration == .infinity`, or repeat counts/durations at or above `maxFiniteRepeat`), paused animations
/// (`speed <= 0`), and non-positive durations are ignored so waits never stall on loading rows, pulsing halos, or
/// progress bars. A finite animation counts as active while uncommitted (`beginTime == 0`) or before its end time in
/// the layer's local time, and as finished afterward: a completion-held one (`isRemovedOnCompletion == false`) stays
/// attached by design, and one removed on completion can stay attached past its end while the window's frames aren't
/// drawn (a background run's window on another display).
@MainActor
public enum E2EViewAnimation {
  /// Upper bound below which `repeatCount` and `repeatDuration` count as a finite transition rather than a loop.
  public static let maxFiniteRepeat: Double = 1000

  /// Whether `animation`'s own timing properties describe a finite transition rather than a repeating loop or pause.
  ///
  /// For completion-held animations (`isRemovedOnCompletion == false`), use `isActive(_:on:mediaTime:)` so held
  /// layers count as active while running and inactive once their end time has passed.
  public static func isFinite(_ animation: CAAnimation) -> Bool {
    let duration = animation.duration
    guard duration.isFinite, duration > 0 else { return false }
    let speed = Double(animation.speed)
    guard speed.isFinite, speed > 0 else { return false }
    let repeatCount = Double(animation.repeatCount)
    guard repeatCount.isFinite, repeatCount < maxFiniteRepeat else { return false }
    let repeatDuration = animation.repeatDuration
    guard repeatDuration.isFinite, repeatDuration < maxFiniteRepeat else { return false }
    return true
  }

  /// Active duration of a finite `animation` in its parent/layer time space, accounting for `repeatDuration`,
  /// `repeatCount` (`0` means 1 repeat), `autoreverses`, and `speed`. Returns `nil` when `animation` is not finite.
  public static func effectiveDuration(of animation: CAAnimation) -> CFTimeInterval? {
    guard isFinite(animation) else { return nil }
    let activeSpan: CFTimeInterval
    if animation.repeatDuration > 0 {
      activeSpan = animation.repeatDuration
    } else {
      let cycle = animation.duration * (animation.autoreverses ? 2.0 : 1.0)
      let repeats = Double(max(1.0, animation.repeatCount))
      activeSpan = cycle * repeats
    }
    let effective = activeSpan / Double(animation.speed)
    guard effective.isFinite, effective > 0 else { return nil }
    return effective
  }

  /// Whether `animation` attached to `layer` is an active, finite transition at `mediaTime`.
  ///
  /// Active while uncommitted (`beginTime == 0`) or while `layer.convertTime(mediaTime, from: nil)` is strictly less
  /// than `beginTime + effectiveDuration`. Removal on completion isn't relied on: Core Animation takes such an
  /// animation off only once the window's frames are drawn, so it can stay attached long after its end.
  public static func isActive(
    _ animation: CAAnimation,
    on layer: CALayer,
    mediaTime: CFTimeInterval = CACurrentMediaTime()
  ) -> Bool {
    guard let effective = effectiveDuration(of: animation) else { return false }
    let beginTime = animation.beginTime
    guard beginTime.isFinite else { return false }
    if beginTime == 0 { return true }
    let localNow = layer.convertTime(mediaTime, from: nil)
    guard localNow.isFinite else { return false }
    return localNow < beginTime + effective
  }

  /// Keys of active finite animations directly attached to `layer` at `mediaTime`.
  public static func activeFiniteAnimationKeys(
    on layer: CALayer,
    mediaTime: CFTimeInterval = CACurrentMediaTime()
  ) -> [String] {
    guard let keys = layer.animationKeys(), !keys.isEmpty else { return [] }
    return keys.filter { key in
      guard let animation = layer.animation(forKey: key) else { return false }
      return isActive(animation, on: layer, mediaTime: mediaTime)
    }
  }

  /// Whether `layer` itself has at least one active finite Core Animation at `mediaTime`.
  public static func hasFiniteAnimation(
    _ layer: CALayer,
    mediaTime: CFTimeInterval = CACurrentMediaTime()
  ) -> Bool {
    !activeFiniteAnimationKeys(on: layer, mediaTime: mediaTime).isEmpty
  }

  /// Whether `view`, any ancestor up to its window, or any visible descendant view, sublayer, or mask has an active
  /// finite Core Animation at `mediaTime`.
  public static func hasActiveAnimation(
    in view: NSView,
    mediaTime: CFTimeInterval = CACurrentMediaTime()
  ) -> Bool {
    !activeAnimationDescriptions(in: view, limit: 1, mediaTime: mediaTime).isEmpty
  }

  /// Short descriptions of active finite animations affecting `view` (its ancestors' own layers/masks, or its own
  /// layer, masks, visible sublayers, and visible descendant views), capped at `limit` entries for diagnostics.
  public static func activeAnimationDescriptions(
    in view: NSView,
    limit: Int = 5,
    mediaTime: CFTimeInterval = CACurrentMediaTime()
  ) -> [String] {
    guard limit > 0 else { return [] }
    var out: [String] = []
    var visitedLayers = Set<ObjectIdentifier>()

    @discardableResult
    func record(layer: CALayer, context: String) -> Bool {
      guard out.count < limit else { return false }
      let id = ObjectIdentifier(layer)
      guard visitedLayers.insert(id).inserted else { return false }
      for key in activeFiniteAnimationKeys(on: layer, mediaTime: mediaTime) {
        out.append("\(context).\(key)")
        if out.count >= limit { return true }
      }
      if let mask = layer.mask, !mask.isHidden {
        record(layer: mask, context: "\(context).mask")
      }
      return true
    }

    func walkLayerTree(_ layer: CALayer, context: String) {
      guard out.count < limit, !layer.isHidden else { return }
      guard record(layer: layer, context: context) else { return }
      for sublayer in layer.sublayers ?? [] {
        walkLayerTree(sublayer, context: String(describing: type(of: sublayer)))
        if out.count >= limit { return }
      }
    }

    // Check ancestors' own layers and masks (not unrelated siblings).
    var ancestor: NSView? = view.superview
    while let current = ancestor, out.count < limit {
      if let layer = current.layer {
        record(layer: layer, context: "ancestor(\(type(of: current)))")
      }
      ancestor = current.superview
    }
    if out.count >= limit { return out }

    // Check `view` and its visible subtree (both view hierarchy and standalone sublayers/masks).
    func walkView(_ current: NSView, checkHidden: Bool) {
      guard out.count < limit else { return }
      if checkHidden && current.isHidden { return }
      if let layer = current.layer {
        walkLayerTree(layer, context: String(describing: type(of: current)))
        if out.count >= limit { return }
      }
      for subview in current.subviews {
        walkView(subview, checkHidden: true)
        if out.count >= limit { return }
      }
    }
    walkView(view, checkHidden: false)
    return out
  }
}

/// Error thrown by `E2EWait` helpers when the wait deadline expires.
public struct E2EWaitTimeout: Error, Equatable, CustomStringConvertible, Sendable {
  public let description: String
  public init(_ description: String) { self.description = description }
}

/// Core polling primitives backing `E2EContext.waitUntilStill` and `E2EContext.waitUntilSteady`.
@MainActor
public enum E2EWait {
  public typealias Clock = () -> UInt64
  public typealias Sleeper = (TimeInterval) async -> Void

  /// Waits until `view()` is non-nil and has no active finite Core Animations on itself, its ancestors, or its visible
  /// descendants (ignoring infinite/repeating loops and finished completion-held layers).
  public static func untilStill(
    _ description: String,
    timeout: TimeInterval = 5,
    poll: TimeInterval = 0.02,
    now: Clock,
    sleep: Sleeper,
    mediaTime: () -> CFTimeInterval = CACurrentMediaTime,
    _ view: () -> NSView?
  ) async throws {
    let clampedTimeout = max(0, timeout)
    let clampedPoll = max(0.001, poll)
    let deadline = now() &+ UInt64(clampedTimeout * 1e9)
    var lastView: NSView?

    while true {
      let current = view()
      lastView = current
      if let current, !E2EViewAnimation.hasActiveAnimation(in: current, mediaTime: mediaTime()) {
        return
      }
      if now() >= deadline { break }
      await sleep(clampedPoll)
    }

    let detail: String
    if let lastView {
      let active = E2EViewAnimation.activeAnimationDescriptions(in: lastView, mediaTime: mediaTime())
      detail = active.isEmpty
        ? "view animation did not settle"
        : "active finite animations: \(active.joined(separator: ", "))"
    } else {
      detail = "view was nil"
    }
    throw E2EWaitTimeout("timed out after \(timeout)s waiting for: \(description) (\(detail))")
  }

  /// Waits until `sample()` returns the same non-nil `Equatable` value `consecutiveReads` times in a row, `interval`
  /// apart (default 3 reads, 50 ms apart = 100 ms of stability), returning that stabilized value.
  @discardableResult
  public static func untilSteady<T: Equatable>(
    _ description: String,
    timeout: TimeInterval = 5,
    interval: TimeInterval = 0.05,
    consecutiveReads: Int = 3,
    now: Clock,
    sleep: Sleeper,
    rethrowIf: ((Error) -> Bool)? = nil,
    _ sample: () async throws -> T?
  ) async throws -> T {
    let clampedTimeout = max(0, timeout)
    let clampedInterval = max(0.001, interval)
    let required = max(1, consecutiveReads)
    let deadline = now() &+ UInt64(clampedTimeout * 1e9)
    var last: T?
    var stableCount = 0
    var changes = 0
    var lastError: Error?

    while true {
      do {
        let sampled = try await sample()
        lastError = nil
        if let value = sampled {
          if value == last {
            stableCount += 1
          } else {
            if last != nil { changes += 1 }
            last = value
            stableCount = 1
          }
          if stableCount >= required {
            return value
          }
        } else {
          if last != nil { changes += 1 }
          last = nil
          stableCount = 0
        }
      } catch {
        if rethrowIf?(error) == true { throw error }
        lastError = error
        last = nil
        stableCount = 0
      }
      if now() >= deadline { break }
      await sleep(clampedInterval)
    }

    let detail: String
    if let lastError {
      detail = "last error: \(lastError)"
    } else if let last {
      detail = "value kept changing (\(changes) change(s), last: \(last), stable \(stableCount)/\(required))"
    } else {
      detail = "last sample was nil"
    }
    throw E2EWaitTimeout("timed out after \(timeout)s waiting for: \(description) (\(detail))")
  }
}
#endif
