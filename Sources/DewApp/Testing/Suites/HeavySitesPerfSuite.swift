#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// perf-realworld-web's 22 heavy public web apps (RealWorldSuites.heavyApps, network) one after another with at most
/// four open at once, on a fresh profile, explicit only: `scripts/run-perf.sh --realworld --steps "perf-heavy-sites:hs"`.
/// For a Mac where all 22 open at once would reach memory pressure and the perf guard would stop the launch (a 24 GB
/// MacBook Air with other apps open). Each site: load/FCP/LCP as the page reports them, and the CPU of every process
/// class from opening it until it has loaded and settled; with four open: the footprint per process class.
final class HeavySitesPerfSuites: E2ESuiteProvider {
  static let keepOpen = 4

  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-heavy-sites", explicitOnly: true) { s in
      s.summary = "22 heavy public web apps, at most 4 open: load/FCP/LCP, CPU while loading, footprint with 4 open (network)."
      s.test("heavy sites one by one, at most 4 open: load/FCP/LCP, CPU while loading, footprint", timeout: 1500,
             requires: [.shellDriver, .foreground, .realEngine]) { ctx in
        try await Self.measure(ctx)
      }
    }]
  }

  @MainActor static func measure(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
    var open: [String] = [], rows: [[String: Any]] = []
    var cpuTotal: [Double] = [], cpuByClass: [String: [Double]] = [:], footprints: [Double] = []
    var lastFull: E2EProcess.Snapshot?
    let start = e2eNowNs()
    for site in RealWorldSuites.heavyApps {
      if open.count == keepOpen, let tab = app.library.tab(withID: UUID(uuidString: open.removeFirst())!) {
        app.actions.removeTab(tab, userInitiated: false, canUndo: false, showLockWarning: false)
        await ctx.sleep(1)
      }
      let before = E2EProcess.snapshot(), t0 = e2eNowNs()
      let id = await d.e2eCreateTab(url: URL(string: site.url)!, workspaceID: workspace.id.uuidString, parentID: nil, select: true)
      open.append(id)
      var row: [String: Any] = ["name": site.name, "url": site.url]
      if site.name.hasPrefix("youtube") {   // muted as soon as the browser exists (before autoplay starts)
        _ = await ctx.poll(timeout: 5, interval: 0.005) { d.e2eBrowser(tabID: id) != nil }
        d.e2eBrowser(tabID: id)?.setAudioMuted(true)
      }
      let shown = await ctx.poll(timeout: 10) { ctx.isDisplayed(d, w, id) }
      guard shown, let b = d.e2eBrowser(tabID: id) else { row["status"] = "not_displayed"; rows.append(row); continue }
      let loaded = await ctx.poll(timeout: 30, interval: 0.05) { !b.state.isLoading && b.state.url != nil }
      row["wallCreateToLoadedMs"] = (Double(e2eNowNs() - t0) / 1e5).rounded() / 10
      await ctx.sleep(2)   // settle: late scripts, LCP candidates
      let cpu = E2EProcess.cpuPercent(from: before, to: E2EProcess.snapshot(), wallNs: e2eNowNs() - t0)
      row["cpuPercent"] = (cpu.total * 10).rounded() / 10
      cpuTotal.append(cpu.total)
      for (cls, v) in cpu.byClass { cpuByClass[cls, default: []].append(v) }
      if let e = b.state.lastError { row["status"] = "network_error_\(e.code)" } else { row["status"] = loaded ? "document_complete_unverified" : "incomplete" }
      let perf = await RealWorldSuites.evaluateKeepingEngineLog(ctx, b, RealWorldSuites.pageMetricsJS, label: site.name)
      if b.state.lastError == nil, loaded { row["status"] = RealWorldSuites.surfaceStatus(site: site, sample: perf) }
      for key in ["ttfb", "dcl", "load", "fcp", "lcp", "transferKB", "resources", "domNodes", "jsHeapMB"] {
        if let v = perf[key].double, v >= 0 { row[key] = (v * 10).rounded() / 10 }
      }
      if row["status"] as? String == "public_surface_observed" {
        for key in ["fcp", "lcp", "load"] { if let v = row[key] as? Double { ctx.metric("hs.site.\(site.name).\(key)", v) } }
      }
      if open.count == keepOpen {
        let snap = E2EProcess.snapshot()
        footprints.append(Double(snap.footprintBytes) / 1_048_576)
        lastFull = snap
      }
      rows.append(row)
      ctx.log("\(site.name): \(row["status"] ?? "?") load=\(row["load"] ?? "-") fcp=\(row["fcp"] ?? "-") lcp=\(row["lcp"] ?? "-") cpu=\(row["cpuPercent"] ?? "-")%")
    }
    ctx.attachJSON(["sites": rows], name: "realworld-sites.json", allowedWhenPrivate: true)   // public URLs chosen by the test
    ctx.metric("hs.all_sites_s", Double(e2eNowNs() - start) / 1e9, unit: "s")
    ctx.metric("hs.public_surfaces_observed", Double(rows.filter { ($0["status"] as? String) == "public_surface_observed" }.count),
               unit: "of \(rows.count)")
    ctx.metric("hs.cpu_while_loading_percent", samples: cpuTotal, unit: "%")
    for (cls, values) in cpuByClass { ctx.metric("hs.cpu_while_loading.\(cls)_percent", samples: values, unit: "%") }
    ctx.metric("hs.footprint_mb_4_open", samples: footprints, unit: "MB")
    if let lastFull { ctx.recordFootprintByClass(lastFull, prefix: "hs.at_4_open") }
  }
}
