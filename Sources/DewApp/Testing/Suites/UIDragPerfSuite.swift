import AppKit
import os
import QuartzCore
import DewCore
import DewEngine

/// UI-track drag diagnostics on the realworld profile (explicit only; run after `perf-rw-seed` on the same profile):
/// the same 12 real drags per workspace as `perf-realworld/sidebar at scale` (same seed, same gesture), with every
/// display frame tagged by drag phase — reveal (scroll the source row into view), press (mouse-down until the drag
/// starts), move (pointer travel + adjustments), drop (release until the list settled) — plus per-phase row-cell
/// layouts / configurations and list rebuild times, so hitches can be attributed to a phase.
final class UIDragPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiperf-drag", explicitOnly: true) { s in
      s.summary = "Sidebar drag frame pacing by phase in the realworld 150-page and largest workspaces (diagnostics)."
      s.test("drag phases: 150-page and largest workspace", timeout: 600, requires: [.shellDriver, .foreground]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        for title in [RealWorldSuites.ws150, RealWorldSuites.largest] {
          guard let ws = d.e2eWorkspaces().first(where: { $0.title == title }) else { ctx.log("no workspace \(title)"); continue }
          let tag = title == RealWorldSuites.ws150 ? "ws150" : "wsLargest"
          await d.e2eSelectWorkspace(id: ws.id)
          try await ctx.waitUntil("\(title) current", timeout: 5) { d.e2eCurrentWorkspaceID() == ws.id }
          await E2EInput.settle(0.8)
          let timer = E2EPhaseFrameTimer()
          timer.start(on: w.contentView!)
          @MainActor func pump() -> (Int, Int) {
            let d = DewEngineBootstrap.diagnostics(app.engine)
            return ((d["pumpWorkCount"] as? NSNumber)?.intValue ?? 0, (d["pumpScheduleCount"] as? NSNumber)?.intValue ?? 0)
          }
          timer.phase = "baseline"
          let p0 = pump(), t0 = CACurrentMediaTime()
          await E2EInput.settle(1.0)
          let p1 = pump(), t1 = CACurrentMediaTime()
          ctx.log("engine pump baseline: \(Int(Double(p1.0 - p0.0) / (t1 - t0))) DoWork/s, \(Int(Double(p1.1 - p0.1) / (t1 - t0))) schedules/s")
          let list = try ctx.unwrap(app.dragController.tabList, "tab list")
          list.recordTimings = true
          list.resetTimings()
          var rng = SeededRandom(seed: UInt64(ws.tabs.count))
          var harnessMs: [(Double, Double)] = []
          for _ in 0..<12 {
            let tabs = d.e2eWorkspaces().first { $0.id == ws.id }?.tabs.filter { $0.area == .main } ?? []
            guard tabs.count > 2 else { break }
            let src = tabs[Int(rng.next() % UInt64(tabs.count))]
            timer.phase = "reveal"
            await d.e2eRevealTab(id: src.id)
            let tv0 = CACurrentMediaTime()
            let visible = tabs.filter { $0.id != src.id && $0.parentID != src.id && d.e2eSidebarRowFrame(tabID: $0.id) != nil }
            let tv1 = CACurrentMediaTime()
            _ = d.e2eWorkspaces()
            let tv2 = CACurrentMediaTime()
            harnessMs.append(((tv1 - tv0) * 1000, (tv2 - tv1) * 1000))
            guard !visible.isEmpty else { continue }
            let dst = visible[Int(rng.next() % UInt64(visible.count))]
            try await ctx.phasedDrag(d, w, src.id, onto: dst.id, above: rng.next() % 2 == 0, timer: timer)
          }
          let p2 = pump(), t2 = CACurrentMediaTime()
          ctx.log("engine pump during drags: \(Int(Double(p2.0 - p1.0) / (t2 - t1))) DoWork/s, \(Int(Double(p2.1 - p1.1) / (t2 - t1))) schedules/s")
          timer.stop()
          list.recordTimings = false
          ctx.log("harness: visible-rows filter p50 \(String(format: "%.1f", harnessMs.map(\.0).percentile(0.5))) ms, e2eWorkspaces() p50 \(String(format: "%.1f", harnessMs.map(\.1).percentile(0.5))) ms")
          timer.record(into: ctx, prefix: "dragdiag.\(tag)")
          if let table = list.table {
            let r = table.rows(in: table.visibleRect)
            ctx.log("table: \(r.length) visible rows, \(table.subviews.count) row views, prepared rect \(table.preparedContentRect) visible \(table.visibleRect)")
            if r.length > 2, let rv = table.rowView(atRow: r.location + 2, makeIfNecessary: false), let l = rv.layer {
              ctx.log("row layer geometry: position.y \(l.position.y) frame.midY \(rv.frame.midY) superlayer flipped \(l.superlayer?.isGeometryFlipped ?? false) table flipped \(table.isFlipped)")
            }
          }
          ctx.metric("dragdiag.\(tag).rebuild_ms", samples: list.rebuildDurations, keepSamples: false)
        }
      }
    }]
  }
}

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

extension E2EContext {
  /// `drag(_:_:_:onto:above:indent:duration:quiet:)` with `indent: false, duration: 0.3` (the realworld drag), phase-tagged.
  fileprivate func phasedDrag(_ d: any E2EShellDriving, _ w: NSWindow, _ id: String, onto target: String, above: Bool,
                              timer: E2EPhaseFrameTimer) async throws {
    try await env.ensureForeground(w)
    let src = try unwrap(await rowFrame(d, id), "source row frame")
    timer.phase = "press"
    let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
    let dstGuess = d.e2eSidebarRowFrame(tabID: target) ?? src
    await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + (dstGuess.midY > src.midY ? 14 : -14)), duration: 0.06)
    let started = await poll(timeout: 1.0, interval: 0.01) { d.e2eDragProjection() != nil }
    if !started { await g.release(); try fail("drag did not start") }
    timer.phase = "move"
    for attempt in 0..<5 {
      guard let dst = d.e2eSidebarRowFrame(tabID: target) else { break }
      let y = above ? dst.maxY - dst.height * 0.25 : dst.minY + dst.height * 0.25
      await g.move(to: NSPoint(x: dst.minX + dst.width * 0.25, y: y), duration: attempt == 0 ? 0.3 : 0.08)
      await g.hover(0.05)
      if let p = d.e2eDragProjection(), p.anchorTabID == target, p.above == above, p.indent == false { break }
    }
    timer.phase = "drop"
    await g.release()
    _ = await poll(timeout: 1.5, interval: 0.01) { d.e2eDragProjection() == nil }
    await E2EInput.settle(0.05)
    timer.phase = "idle"
  }
}
