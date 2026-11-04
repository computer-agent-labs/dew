import AppKit
import DewCore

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
    let t0 = e2eNowNs()
    let id = await d.e2eCreateTab(url: URL(string: url)!, workspaceID: workspace.id.uuidString, parentID: nil, select: true)
    let page = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "Speedometer page")
    ctx.onCleanup { if !page.liveState.pendingDeletion { app.actions.removeTab(page, userInitiated: false, canUndo: false, showLockWarning: false) } }
    try await ctx.waitUntil("the Speedometer page's browser", timeout: 10) { app.runtime.browser(for: page) != nil }
    let browser = try ctx.unwrap(app.runtime.browser(for: page), "browser")
    try await ctx.waitForJS(browser, "!!document.getElementById('result-number')", timeout: 60)
    // The page starts by itself (?startAutomatically, 10 iterations) and, when done, writes the score (or "Error") into
    // #result-number and marks #summary valid or invalid (it starts out "valid" and empty). Polled slowly so the probe
    // costs the benchmark nothing measurable.
    let probe = """
      (() => { const s = document.getElementById('summary'); const c = globalThis.benchmarkClient;
        const w = document.getElementById('screen-size-warning');
        return { state: s ? s.className : '', score: document.getElementById('result-number').textContent,
                 delta: document.getElementById('confidence-number').textContent,
                 screenTooSmall: !!w && w.style.display !== 'none',
                 iterations: c && c._measuredValuesList ? c._measuredValuesList.map(v => v.score) : null } })()
      """
    var result: JSONValue = .null
    let finished = await ctx.poll(timeout: 840, interval: 5) {
      result = (try? await ctx.js(browser, probe, timeout: 10)) ?? .null
      return !(result["score"].string ?? "").isEmpty
    }
    if result["screenTooSmall"].bool == true { ctx.log("Speedometer says the window is smaller than its test area") }
    ctx.metric("sm.thermal_end", Double(ProcessInfo.processInfo.thermalState.rawValue), unit: "0 nominal…3 critical")
    ctx.metric("sm.duration_s", Double(e2eNowNs() - t0) / 1e9, unit: "s")
    try ctx.require(finished, "Speedometer finished", result["state"].string ?? "no result")
    try ctx.require(result["state"].string == "valid", "Speedometer's result is valid", result["score"].string ?? "")
    let score = try ctx.unwrap(Double(result["score"].string ?? ""), "score")
    ctx.metric("sm.score", score, unit: "score")
    let delta = (result["delta"].string ?? "").replacingOccurrences(of: "±", with: "").trimmingCharacters(in: .whitespaces)
    if let delta = Double(delta) { ctx.metric("sm.score_delta", delta, unit: "score") }
    if case .array(let values) = result["iterations"] {
      ctx.metric("sm.iteration_score", samples: values.compactMap(\.double), unit: "score")
    }
    ctx.log("Speedometer 3.1: \(score) ± \(delta)")
  }
}
