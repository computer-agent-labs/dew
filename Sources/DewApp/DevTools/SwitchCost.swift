import AppKit
import os

/// Where a workspace switch spends the main thread, measured before any work is staged behind a swipe chain. Each part
/// of a switch is timed in place, counted, and marked as an os_signpost interval
/// (subsystem com.dewbrowser.macos, category "switch") so a trace lines up with the numbers. Read by the swipe-chain perf
/// E2E; cheap enough to stay on (two clock reads per part).
@MainActor
enum SwitchCost {
  struct Stat {
    var count = 0
    var ms = 0.0
    var max = 0.0
  }

  nonisolated static let signposter = OSSignposter(subsystem: "com.dewbrowser.macos", category: "switch")
  private(set) static var stats: [String: Stat] = [:]

  static func add(_ name: String, ms: Double) {
    var stat = stats[name] ?? Stat()
    stat.count += 1
    stat.ms += ms
    stat.max = Swift.max(stat.max, ms)
    stats[name] = stat
  }

  static func count(_ name: String) { add(name, ms: 0) }

  @discardableResult
  static func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
    let state = signposter.beginInterval("part", id: signposter.makeSignpostID(), "\(name, privacy: .public)")
    let t0 = CACurrentMediaTime()
    defer {
      add(name, ms: (CACurrentMediaTime() - t0) * 1000)
      signposter.endInterval("part", state)
    }
    return try body()
  }

  /// A part timed across early returns: `let timing = SwitchCost.start("x"); defer { timing.finish() }`.
  struct Timing {
    let name: String
    let t0: CFTimeInterval
    let state: OSSignpostIntervalState
    @MainActor func finish() {
      SwitchCost.add(name, ms: (CACurrentMediaTime() - t0) * 1000)
      SwitchCost.signposter.endInterval("part", state)
    }
  }

  static func start(_ name: String) -> Timing {
    Timing(name: name, t0: CACurrentMediaTime(),
           state: signposter.beginInterval("part", id: signposter.makeSignpostID(), "\(name, privacy: .public)"))
  }

  /// The rest of this run-loop turn, from now: what the switch set off on the main thread before it next sleeps (the
  /// SwiftUI update, layout, the Core Animation commit and its observers), as `name`.
  static func untilEndOfTurn(_ name: String) {
    let t0 = CACurrentMediaTime()
    let state = signposter.beginInterval("turn", id: signposter.makeSignpostID(), "\(name, privacy: .public)")
    // After the Core Animation commit (2,000,000) and the after-commit engine sync (2,000,001).
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 3_000_000) { _, _ in
      MainActor.assumeIsolated {
        add(name, ms: (CACurrentMediaTime() - t0) * 1000)
        signposter.endInterval("turn", state)
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  static func reset() { stats = [:] }
}
