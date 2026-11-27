#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import os
import QuartzCore
import DewCore
import DewEngine

// Shared with suites the AppKit twin compiles (docs/app-ui.md), apart from UIDragPerfSuite.swift, which waits in the twin.

/// CADisplayLink frame intervals tagged with the phase current when the frame completed; also snapshots the
/// sidebar perf counters (row / root hosting-view layouts and their main-thread time) per phase.
@MainActor
final class E2EPhaseFrameTimer: NSObject {
  private var link: CADisplayLink?
  private var last: CFTimeInterval = 0
  private(set) var samples: [(phase: String, ms: Double)] = []
  private static let counterNames = ["main-thread cpu ms", "row layouts", "row layout ms", "row configures", "root layouts", "root layout ms"]
  private static func counters() -> [Double] {
    [mainThreadCPUms(), Double(SidebarCellCounters.layouts), SidebarCellCounters.layoutMs, Double(SidebarCellCounters.configures),
     Double(SidebarCellCounters.rootLayouts), SidebarCellCounters.rootLayoutMs]
  }

  /// CPU time of the calling (main) thread in ms — less sensitive to other processes than frame pacing.
  static func mainThreadCPUms() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
    let port = mach_thread_self()
    defer { mach_port_deallocate(mach_task_self_, port) }
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.user_time.seconds + info.system_time.seconds) * 1000 + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
  }
  private var perPhase: [String: [Double]] = [:]
  private var lastCounters: [Double] = []
  private var refreshMs = 1000.0 / 60.0
  private var interval: (String, OSSignpostIntervalState)?
  var phase = "idle" {
    didSet {
      e2eLog.info("DRAGPHASE \(self.phase, privacy: .public)")
      flushCounters(into: oldValue)
      if let (name, state) = interval { e2eSignposter.endInterval("dragPhase", state, "\(name, privacy: .public)") }
      interval = (phase, e2eSignposter.beginInterval("dragPhase", id: e2eSignposter.makeSignpostID(), "\(self.phase, privacy: .public)"))
    }
  }

  func start(on view: NSView) {
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
    refreshMs = 1000.0 / Double(max(30, (view.window?.screen ?? NSScreen.main)?.maximumFramesPerSecond ?? 60))
    lastCounters = Self.counters()
  }

  private func flushCounters(into phase: String) {
    let now = Self.counters()
    var acc = perPhase[phase] ?? Array(repeating: 0, count: now.count)
    for i in now.indices { acc[i] += now[i] - lastCounters[i] }
    perPhase[phase] = acc
    lastCounters = now
  }

  /// Each vsync callback as a signpost event, so a Time Profiler trace can attribute samples to hitch frames.
  static var emitTicks = ProcessInfo.processInfo.arguments.contains("--frame-ticks")

  @objc private func tick(_ link: CADisplayLink) {
    if Self.emitTicks { e2eSignposter.emitEvent("frameTick") }
    let now = CACurrentMediaTime()
    if last > 0 { samples.append((phase, (now - last) * 1000)) }
    last = now
  }

  func stop() {
    flushCounters(into: phase)
    if let (name, state) = interval { e2eSignposter.endInterval("dragPhase", state, "\(name, privacy: .public)") }
    interval = nil
    link?.invalidate()
    link = nil
  }

  func record(into ctx: E2EContext, prefix: String) {
    let all = samples.map(\.ms)
    let threshold = refreshMs * 1.5
    func summary(_ v: [Double]) -> String {
      let h = v.filter { $0 > threshold }.count
      return "frames \(v.count) hitches \(h) (\(String(format: "%.1f", v.isEmpty ? 0 : 100 * Double(h) / Double(v.count))) %) p50 \(String(format: "%.1f", v.percentile(0.5))) p95 \(String(format: "%.1f", v.percentile(0.95))) max \(String(format: "%.1f", v.max() ?? 0)) hitch-ms \(Int(v.filter { $0 > threshold }.reduce(0, +)))"
    }
    ctx.log("\(prefix) all: \(summary(all))")
    ctx.metric("\(prefix).frame_ms", samples: all, keepSamples: false)
    ctx.metric("\(prefix).hitch_ratio", all.isEmpty ? 0 : Double(all.filter { $0 > threshold }.count) / Double(all.count), unit: "ratio")
    for phase in ["baseline", "reveal", "press", "move", "drop", "idle"] {
      let v = samples.filter { $0.phase == phase }.map(\.ms)
      guard !v.isEmpty else { continue }
      let c = perPhase[phase] ?? []
      let counters = zip(Self.counterNames, c).map { "\($0) \(Int($1.rounded()))" }.joined(separator: ", ")
      ctx.log("\(prefix) \(phase): \(summary(v)); \(counters)")
      ctx.metric("\(prefix).\(phase).hitches", Double(v.filter { $0 > threshold }.count), unit: "count")
    }
  }
}
