#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Speedometer 3.1 (browserbench.org, needs the network) in a page of the first window, explicit only, one run per
/// launch: `scripts/run-perf.sh --realworld --steps "perf-speedometer:sm" --app <app>`. Used for engine builds A/B: the
/// score and its ± as the page shows them, each
/// iteration's score, and the thermal state before and after (a fanless Mac slows down when hot, so a run that ends hot
/// is suspect).
final class SpeedometerSuites: E2ESuiteProvider {
  static let url = "https://browserbench.org/Speedometer3.1/?startAutomatically"

  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-speedometer", explicitOnly: true) { s in
      s.summary = "Speedometer 3.1 (network): score ± and each iteration, thermal state before and after."
      s.test("speedometer 3.1", timeout: 900, requires: [.shellDriver, .foreground, .realEngine]) { ctx in
        try await Self.measure(ctx)
      }
    }]
  }

  @MainActor static func measure(_ ctx: E2EContext) async throws {
    let (d, _) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    ctx.metric("sm.thermal_start", Double(ProcessInfo.processInfo.thermalState.rawValue), unit: "0 nominal…3 critical")
    let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
    // The pump while the benchmark runs (two reads of -[DewEngineCore pumpStats]): how much of it is
    // full 10 ms slices and how often a backlog waited for the 33 ms watchdog.
    let pump0 = DewEngineBootstrap.pumpStats(app.engine)
    // CPU over the run per process class and on the app's main thread: energy, not score.
    let procs0 = E2EProcess.snapshot(), main0 = PumpWindow.mainThreadCPUNs()
    let t0 = e2eNowNs()
    let id = await d.e2eCreateTab(url: URL(string: url)!, workspaceID: workspace.id.uuidString, parentID: nil, select: true)
    let page = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "Speedometer page")
    ctx.onCleanup { if !page.liveState.pendingDeletion { app.actions.removeTab(page, userInitiated: false, canUndo: false, showLockWarning: false) } }
    try await ctx.waitUntil("the Speedometer page's browser", timeout: 10) { app.runtime.browser(for: page) != nil }
    let browser = try ctx.unwrap(app.runtime.browser(for: page), "browser")
    try await ctx.waitForJS(browser, "!!document.getElementById('result-number')", timeout: 60)
    // What this launch's speed arm really ran: the passwords script defines window.__dewPasswords,
    // the helper's media observer marks AudioNode.prototype.connect.__dewTap (helper_app.mm).
    let arm = (try? await ctx.js(browser, "({ passwords: typeof window.__dewPasswords === 'object', "
      + "media: !!(window.AudioNode && AudioNode.prototype.connect && AudioNode.prototype.connect.__dewTap), "
      + "w: innerWidth, h: innerHeight, dpr: devicePixelRatio })", timeout: 10)) ?? .null
    ctx.metric("sm.arm.passwords_script", arm["passwords"].bool == true ? 1 : 0, unit: "bool")
    ctx.metric("sm.arm.media_observer", arm["media"].bool == true ? 1 : 0, unit: "bool")
    ctx.metric("sm.viewport_w", arm["w"].double ?? 0, unit: "pt")
    ctx.metric("sm.viewport_h", arm["h"].double ?? 0, unit: "pt")
    // The page starts by itself (?startAutomatically, 10 iterations) and, when done, writes the score (or "Error") into
    // #result-number and marks #summary valid or invalid (it starts out "valid" and empty). Polled slowly so the probe
    // costs the benchmark nothing measurable.
    let probe = """
      (() => { const s = document.getElementById('summary'); const c = globalThis.benchmarkClient;
        const w = document.getElementById('screen-size-warning');
        return { state: s ? s.className : '', score: document.getElementById('result-number').textContent,
                 delta: document.getElementById('confidence-number').textContent,
                 screenTooSmall: !!w && w.style.display !== 'none',
                 iterations: c && c._measuredValuesList ? c._measuredValuesList.map(v => v.score) : null,
                 suites: c && c._measuredValuesList ? c._measuredValuesList.map(v => Object.fromEntries(
                   Object.entries(v.tests || {}).map(([k, t]) => [k, t && t.total]))) : null } })()
      """
    var result: JSONValue = .null
    let finished = await ctx.poll(timeout: 840, interval: 5) {
      result = (try? await ctx.js(browser, probe, timeout: 10)) ?? .null
      return !(result["score"].string ?? "").isEmpty
    }
    if result["screenTooSmall"].bool == true { ctx.log("Speedometer says the window is smaller than its test area") }
    ctx.metric("sm.thermal_end", Double(ProcessInfo.processInfo.thermalState.rawValue), unit: "0 nominal…3 critical")
    let wallNs = e2eNowNs() - t0
    ctx.metric("sm.duration_s", Double(wallNs) / 1e9, unit: "s")
    Self.recordPump(ctx, from: pump0, to: DewEngineBootstrap.pumpStats(app.engine), wallNs: wallNs)
    Self.recordCPU(ctx, from: procs0, to: E2EProcess.snapshot(), mainThreadNs: PumpWindow.mainThreadCPUNs() &- main0)
    let diag = DewEngineBootstrap.diagnostics(browser)
    ctx.metric("sm.arm.top_captures", (diag["topColorSampleCount"] as? NSNumber)?.doubleValue ?? -1, unit: "count")
    try ctx.require(finished, "Speedometer finished", result["state"].string ?? "no result")
    try ctx.require(result["state"].string == "valid", "Speedometer's result is valid", result["score"].string ?? "")
    let score = try ctx.unwrap(Double(result["score"].string ?? ""), "score")
    ctx.metric("sm.score", score, unit: "score")
    let delta = (result["delta"].string ?? "").replacingOccurrences(of: "±", with: "").trimmingCharacters(in: .whitespaces)
    if let delta = Double(delta) { ctx.metric("sm.score_delta", delta, unit: "score") }
    if case .array(let values) = result["iterations"] {
      ctx.metric("sm.iteration_score", samples: values.compactMap(\.double), unit: "score")
    }
    // Each suite's time (ms) per iteration: DOM-heavy suites (TodoMVC, editors) show page-script cost, JS-heavy ones don't.
    if case .array(let iterations) = result["suites"] {
      var bySuite: [String: [Double]] = [:]
      for case .object(let suites) in iterations {
        for (name, total) in suites { if let ms = total.double { bySuite[name, default: []].append(ms) } }
      }
      for (name, samples) in bySuite.sorted(by: { $0.key < $1.key }) {
        let key = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        ctx.metric("sm.suite." + String(key), samples: samples, unit: "ms")
      }
    }
    ctx.log("Speedometer 3.1: \(score) ± \(delta)")
  }

  private static func recordCPU(_ ctx: E2EContext, from a: E2EProcess.Snapshot, to b: E2EProcess.Snapshot, mainThreadNs: UInt64) {
    let before = Dictionary(a.processes.map { ($0.pid, $0.cpuNs) }, uniquingKeysWith: { x, _ in x })
    var byClass: [String: Double] = [:]
    for p in b.processes {
      let cls = p.pid == getpid() ? "main" : p.type == "gpu-process" ? "gpu" : p.type == "renderer" ? "renderer"
        : p.type == "utility" ? "utility" : "other"
      byClass[cls, default: 0] += Double(p.cpuNs &- (before[p.pid] ?? 0)) / 1e9
    }
    for (cls, s) in byClass.sorted(by: { $0.key < $1.key }) { ctx.metric("sm.cpu_s." + cls, s, unit: "s") }
    ctx.metric("sm.cpu_s.main_thread", Double(mainThreadNs) / 1e9, unit: "s")
  }

  @MainActor private static func recordPump(_ ctx: E2EContext, from a: [String: Any], to b: [String: Any], wallNs: UInt64) {
    func n(_ d: [String: Any], _ k: String, _ sub: String? = nil) -> Double {
      let v = sub.map { (d[k] as? [String: Any])?[$0] } ?? d[k]
      return (v as? NSNumber)?.doubleValue ?? 0
    }
    let wall = Double(wallNs) / 1e9
    let turns = n(b, "turns") - n(a, "turns"), full = n(b, "full") - n(a, "full")
    let turnMs = n(b, "turn", "sumMs") - n(a, "turn", "sumMs")
    let afterFull = n(b, "afterFullGap", "count") - n(a, "afterFullGap", "count")
    let afterFullWatchdog = n(b, "afterFullWakes", "watchdog") - n(a, "afterFullWakes", "watchdog")
    ctx.metric("sm.pump.turns_per_s", turns / max(wall, 0.001), unit: "/s")
    ctx.metric("sm.pump.duty_percent", turnMs / max(wall * 1000, 1) * 100, unit: "%")
    ctx.metric("sm.pump.work_s", turnMs / 1000, unit: "s")
    ctx.metric("sm.pump.turns", turns, unit: "count")
    ctx.metric("sm.pump.full_share", turns > 0 ? full / turns : 0, unit: "ratio")
    ctx.metric("sm.pump.after_full_watchdog_share", afterFull > 0 ? afterFullWatchdog / afterFull : 0, unit: "ratio")
    ctx.metric("sm.pump.after_full_gap_mean",
               afterFull > 0 ? (n(b, "afterFullGap", "sumMs") - n(a, "afterFullGap", "sumMs")) / afterFull : 0)
    ctx.metric("sm.pump.turn_max", n(b, "turn", "recentMaxMs"))
  }
}
