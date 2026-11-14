import Foundation
import QuartzCore

/// With `DEW_LAUNCH_MARKS=1`: time spent in a few of the sidebar's parts until the window's first layout ends, summed by
/// name, then printed as `twin.tally.<name> (<calls>×) took <ms> ms` (the launch lines: the sidebar's step was 82 to
/// 91 ms of the first layout, with nothing yet saying where). Parts nest (a row's layout holds its favicon's), so the
/// lines overlap; they say where the time is, not a sum. Off, each mark is one `Bool` check.
///
/// Here, beside `LaunchMarks`, so the list's table (TabListTable.swift, in both apps) can mark its parts too; only the
/// twin prints them; today's app stops them unprinted at its root's first layout (`LaunchMarks.rootLaidOut`).
enum TwinLaunchTally {
  // Main thread only (`begin` gives 0 elsewhere), so these need no lock.
  nonisolated(unsafe) private static var on = LaunchMarks.printing
  nonisolated(unsafe) private static var totals: [String: (ms: Double, calls: Int)] = [:]

  /// The start of a part (0 when not tallying, or off the main thread).
  static func begin() -> CFTimeInterval { on && Thread.isMainThread ? CACurrentMediaTime() : 0 }

  static func end(_ name: String, _ start: CFTimeInterval) {
    guard on, start > 0, Thread.isMainThread else { return }
    let ms = (CACurrentMediaTime() - start) * 1000
    let old = totals[name] ?? (0, 0)
    totals[name] = (old.ms + ms, old.calls + 1)
  }

  /// Tallying stops without printing (today's app, whose first layout says nothing of these parts).
  static func stop() {
    guard Thread.isMainThread else { return }
    on = false
    totals = [:]
  }

  /// Prints the parts, busiest first, once; tallying stops.
  @MainActor static func report() {
    guard on else { return }
    on = false
    for (name, total) in totals.sorted(by: { $0.value.ms > $1.value.ms }) {
      LaunchMarks.took("twin.tally.\(name) (\(total.calls)×)", ms: total.ms)
    }
    totals = [:]
  }
}
