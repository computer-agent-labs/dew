#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import os
import QuartzCore
import DewCore
import DewEngine

// Shared with suites the AppKit twin compiles (docs/app-ui.md), apart from PumpPerfSuite.swift, which waits in the twin.

/// Measures one window: the pump's turns (diff of `-[DewEngineCore pumpStats]`), frame pacing, main-thread lag (a block
/// posted to the main queue every 10 ms), main-thread and process CPU.
@MainActor
final class PumpWindow {
  private let engine: any BrowserEngine
  private let start: [String: Any]
  private let t0 = e2eNowNs()
  private let cpu0 = E2EProcess.snapshot()
  private let mainCPU0 = PumpWindow.mainThreadCPUNs()
  private let frames = E2EFrameTimer()
  private let lag = MainLagProbe()

  init(engine: any BrowserEngine, window: NSWindow) {
    self.engine = engine
    start = DewEngineBootstrap.pumpStats(engine)
    if let view = window.contentView { frames.start(on: view) }
    lag.start()
  }

  func finish(_ ctx: E2EContext, prefix p: String) {
    let end = DewEngineBootstrap.pumpStats(engine)
    let wallNs = e2eNowNs() - t0
    let wall = Double(wallNs) / 1e9
    frames.stop()
    let lagMs = lag.stop()
    let cpu = E2EProcess.cpuPercent(from: cpu0, to: E2EProcess.snapshot(), wallNs: wallNs)
    let mainCPU = Double(PumpWindow.mainThreadCPUNs() &- mainCPU0) / Double(max(1, wallNs)) * 100

    func n(_ k: String) -> Double { Self.number(end[k]) - Self.number(start[k]) }
    func n(_ k: String, _ sub: String) -> Double { Self.number((end[k] as? [String: Any])?[sub]) - Self.number((start[k] as? [String: Any])?[sub]) }
    func hist(_ k: String) -> (bounds: [Double], counts: [Double], sum: Double, recentMax: Double) {
      let a = start[k] as? [String: Any] ?? [:], b = end[k] as? [String: Any] ?? [:]
      let bounds = (b["boundsMs"] as? [NSNumber] ?? []).map(\.doubleValue)
      let ca = (a["counts"] as? [NSNumber] ?? []).map(\.doubleValue), cb = (b["counts"] as? [NSNumber] ?? []).map(\.doubleValue)
      let counts = cb.enumerated().map { $0.element - (ca.indices.contains($0.offset) ? ca[$0.offset] : 0) }
      return (bounds, counts, Self.number(b["sumMs"]) - Self.number(a["sumMs"]), Self.number(b["recentMaxMs"]))
    }
    /// Count of samples at or above `ms` (a bucket bound).
    func atLeast(_ h: (bounds: [Double], counts: [Double], sum: Double, recentMax: Double), _ ms: Double) -> Double {
      guard let i = h.bounds.firstIndex(where: { $0 >= ms }) else { return 0 }
      return h.counts.dropFirst(i + 1).reduce(0, +)
    }

    let turns = n("turns"), full = n("full")
    let turn = hist("turn"), gap = hist("afterFullGap"), commit = hist("commitGap")
    let afterFull = gap.counts.reduce(0, +)
    ctx.metric(p + ".seconds", wall, unit: "s")
    ctx.metric(p + ".turns_per_s", turns / wall, unit: "/s")
    ctx.metric(p + ".duty_percent", turn.sum / (wall * 1000) * 100, unit: "%")
    ctx.metric(p + ".full_per_s", full / wall, unit: "/s")
    ctx.metric(p + ".full_share", turns > 0 ? full / turns : 0, unit: "ratio")
    ctx.metric(p + ".turn_max", turn.recentMax)
    ctx.metric(p + ".after_full", afterFull, unit: "count")
    if afterFull > 0 {
      ctx.metric(p + ".after_full_gap_mean", gap.sum / afterFull)
      ctx.metric(p + ".after_full_gap_max", gap.recentMax)
      ctx.metric(p + ".after_full_gap_ge30_share", atLeast(gap, 30) / afterFull, unit: "ratio")
      ctx.metric(p + ".after_full_watchdog_share", n("afterFullWakes", "watchdog") / afterFull, unit: "ratio")
      ctx.metric(p + ".after_full_quiet_share", n("afterFullQuiet") / afterFull, unit: "ratio")
      ctx.metric(p + ".after_full_then_full_share", n("afterFullThenFull") / afterFull, unit: "ratio")
      ctx.metric(p + ".after_full_waited_ms_per_s", gap.sum / wall, unit: "ms/s")
    }
    // The bound that follows activity (DewPumpBound.h): wakes and turn time by what woke the pump, and watchdog turns by
    // what they found. An "unexplained" one found work with neither a Chromium deadline nor a full slice before it: a
    // lower bound on missed wakes, since one another wake (the source, input) serviced first isn't counted.
    for reason in ["source", "self", "chromiumTimer", "watchdog"] {
      ctx.metric(p + ".wakes.\(reason)_per_s", n("wakes", reason) / wall, unit: "/s")
      ctx.metric(p + ".wakes.\(reason)_turn_ms", n("wakeTurnMs", reason))
    }
    for kind in ["empty", "deadline", "continuation"] {
      ctx.metric(p + ".watchdog_turns.\(kind)", n("watchdogTurns", kind), unit: "count")
    }
    ctx.metric(p + ".watchdog_turns.unexplained_at_least", n("watchdogTurns", "unexplained"), unit: "count")
    ctx.metric(p + ".commit_gap_max", commit.recentMax)
    ctx.metric(p + ".commit_gaps_over_33_per_s", atLeast(commit, 33) / wall, unit: "/s")
    ctx.metric(p + ".commit_gaps_over_16_per_s", atLeast(commit, 16.7) / wall, unit: "/s")
    ctx.metric(p + ".main_thread_cpu", mainCPU, unit: "%")
    ctx.metric(p + ".cpu_main_process", cpu.byClass["main"] ?? 0, unit: "%")
    ctx.metric(p + ".cpu_total", cpu.total, unit: "%")
    // The same work done faster shows a higher % over a shorter window: CPU time is what costs energy.
    ctx.metric(p + ".main_thread_cpu_ms", mainCPU / 100 * wall * 1000)
    ctx.metric(p + ".cpu_total_ms", cpu.total / 100 * wall * 1000)
    ctx.metric(p + ".lag", samples: lagMs, keepSamples: false)
    ctx.metric(p + ".lag_over_50_share", lagMs.isEmpty ? 0 : Double(lagMs.filter { $0 > 50 }.count) / Double(lagMs.count), unit: "ratio")
    frames.record(into: ctx, prefix: p + ".native")
    ctx.metric(p + ".native.frames_per_s", Double(frames.intervalsMs.count) / wall, unit: "/s")
    ctx.log("\(p): turns \(Int(turns)) (\(Int(full)) full), duty \(String(format: "%.0f", turn.sum / (wall * 10)))%, turn histogram \(turn.counts.map { Int($0) }) bounds \(turn.bounds); after full: gaps \(gap.counts.map { Int($0) }) bounds \(gap.bounds), wakes source \(Int(n("afterFullWakes", "source"))) self \(Int(n("afterFullWakes", "self"))) timer \(Int(n("afterFullWakes", "chromiumTimer"))) watchdog \(Int(n("afterFullWakes", "watchdog"))); commit gaps \(commit.counts.map { Int($0) }) bounds \(commit.bounds)")
  }

  private static func number(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }

  private static let mainThread = pthread_mach_thread_np(pthread_self())   // first used on the main thread

  /// CPU time of the main thread (user + system).
  static func mainThreadCPUNs() -> UInt64 {
    let port = mainThread
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    func ns(_ t: time_value_t) -> UInt64 { UInt64(t.seconds) * 1_000_000_000 + UInt64(t.microseconds) * 1000 }
    return ns(info.user_time) + ns(info.system_time)
  }
}

/// A block posted to the main queue every 10 ms from a background queue; records how long each waited to run.
final class MainLagProbe: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.dewbrowser.macos.e2e.lag-probe")
  private let lock = NSLock()
  private var timer: DispatchSourceTimer?
  private var samples: [Double] = []
  private var running = false

  func start() {
    lock.withLock { samples.removeAll(); running = true }
    let t = DispatchSource.makeTimerSource(queue: queue)
    t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
    t.setEventHandler { [weak self] in
      let posted = DispatchTime.now().uptimeNanoseconds
      DispatchQueue.main.async { self?.add(Double(DispatchTime.now().uptimeNanoseconds - posted) / 1e6) }
    }
    timer = t
    t.resume()
  }

  private func add(_ ms: Double) { lock.withLock { if running { samples.append(ms) } } }

  func stop() -> [Double] {
    timer?.cancel()
    timer = nil
    return lock.withLock { running = false; return samples }
  }
}
