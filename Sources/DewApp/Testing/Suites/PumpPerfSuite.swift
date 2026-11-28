#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore
import DewEngine

/// The main thread's CEF message pump under load, as it is today (explicit only; `scripts/run-perf.sh --realworld
/// --steps "perf-pump:pump"`): a baseline for pump work. Per round: the pump's turns (`-[DewEngineCore pumpStats]`: durations,
/// what woke them, the wait after a turn that used its whole 10 ms slice and what ended it), page load times, frame
/// pacing, main-thread lag, time between Core Animation commit points, CPU. Every number is a metric; tests only fail on
/// harness problems.
final class PumpPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-pump", explicitOnly: true) { s in
      s.summary = "Message pump turns, page loads, frames, lag and CPU: idle, 24 fixture pages at once, Magic colour timing, public heavy apps at once."
      let shell: Set<E2ERequirement> = [.shellDriver, .foreground, .realEngine]

      s.test("idle: one page shown, 3 × 8 s", timeout: 120, requires: shell.union([.fixtures])) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app state")
        let stats = DewEngineBootstrap.pumpStats(app.engine)
        try ctx.require(stats["turns"] != nil, "pump statistics available")
        // The arm's rest bound reached the pump (DewPumpBound.h PumpRestBoundMs, read at install): 33 ms with the old
        // bound or DEW_PUMP_BOUND_REST=0, 250 ms with DEW_PUMP_BOUND_REST=1, else 60000 ms when the CEF framework
        // carries patch 0022 (and 33 ms on stock CEF).
        let env = ProcessInfo.processInfo.environment
        let cefPlist = Bundle.main.privateFrameworksURL?
          .appendingPathComponent("Chromium Embedded Framework.framework/Resources/Info.plist")
        let patches = (cefPlist.flatMap { NSDictionary(contentsOf: $0)?["DewChromiumPatches"] as? [String] }) ?? []
        let hasPatch0022 = patches.contains("0022-external-message-pump-returns-when-idle")
        let restBound: Int
        if env["DEW_PUMP_BOUND_OLD"] == "1" || env["DEW_PUMP_BOUND_REST"] == "0" {
          restBound = 33
        } else if env["DEW_PUMP_BOUND_REST"] == "1" {
          restBound = 250
        } else {
          restBound = hasPatch0022 ? 60000 : 33
        }
        let reported = (stats["idleBoundMs"] as? NSNumber)?.intValue
        try ctx.require(reported == restBound, "the pump's rest bound is the arm's",
                        "idleBoundMs \(reported.map(String.init) ?? "missing"), expected \(restBound)")
        let ids = try await ctx.workspace(d, "Pump idle", tree: [("calm", [])])
        let calm = try ctx.unwrap(ids["calm"], "tab")
        await d.e2eSelectTab(id: calm)
        _ = try await ctx.readyBrowser(d, w, calm)
        await ctx.sleep(3)
        for _ in 0..<3 {
          let window = PumpWindow(engine: app.engine, window: w)
          await ctx.sleep(8)
          window.finish(ctx, prefix: "pump.idle")
        }
        await d.e2eDeleteWorkspace(id: ids.ws)
      }

      // Like opening many links in the background at once (Dew Agent opening its sources, a folder of pages): every page
      // gets its browser at the same moment, one more is shown.
      s.test("burst: 24 fixture pages open at once in the background, one shown (4 rounds)", timeout: 600, requires: shell.union([.fixtures])) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app state")
        for round in -1..<4 {   // round -1 warms up (processes, fixture server) and is recorded apart
          var urls = [try ctx.fixture("/tab", ["n": "calm-\(round)"]), try ctx.fixture("/perf/fcp.html", ["r": "\(round)"])]
          for i in 0..<24 {
            switch i % 3 {
            case 0: urls.append(try ctx.fixture("/stress/dom", ["n": "3000", "r": "\(round)-\(i)"]))
            case 1: urls.append(try ctx.fixture("/stress/iframes", ["n": "6", "cross": "1", "r": "\(round)-\(i)"]))
            default: urls.append(try ctx.fixture("/tab", ["n": "\(round)-\(i)"]))
            }
          }
          let burst = try await PumpBurst.prepare(ctx, d, w, app, title: "Pump burst \(round)", urls: urls)
          await ctx.sleep(1)
          try await burst.run(ctx, prefix: round < 0 ? "pump.warmup.burst" : "pump.burst", timeout: 40)
          await d.e2eDeleteWorkspace(id: burst.workspace)
          await ctx.sleep(2)
        }
      }

      // The worry: Magic colours updating late. A header colour change → the band shows it, with the page alone
      // and while 12 other pages reload in the background.
      s.test("magic: header colour change → top bar band, idle and while pages load (2 + 2 rounds × 4 changes)", timeout: 600,
             requires: shell.union([.fixtures])) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app state")
        let previous = app.preferences.colorScheme
        defer { app.colorScheme = previous }
        app.colorScheme = .magic
        // The top bar timing page, shown by selecting it (no click: it must not depend on the window being active).
        let ids = try await ctx.workspace(d, "Pump magic", tree: [("t", [])], urls: [try ctx.fixture("/theme/scroll.html", ["mutate": "0"])])
        let tabID = try ctx.unwrap(ids["t"], "tab")
        await d.e2eSelectTab(id: tabID)
        let browser = try await ctx.readyBrowser(d, w, tabID)
        let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
        try await ctx.waitUntil("the header's black", timeout: 8) { UISuites.isBlack(UISuites.band(tab)) }
        await ctx.sleep(1.5)
        let ws = ids.ws
        // Background pages in the same workspace (never shown), reloaded before each change in the loaded rounds.
        var loaders: [any BrowserHandle] = []
        let loaderURLs = try (0..<12).map { i in try ctx.fixture(i % 2 == 0 ? "/stress/dom" : "/stress/iframes", i % 2 == 0 ? ["n": "3000", "l": "\(i)"] : ["n": "6", "cross": "1", "l": "\(i)"]) }
        for id in await d.e2eCreateTabs(urls: loaderURLs, parents: Array(repeating: nil, count: loaderURLs.count), workspaceID: ws) {
          if let t = app.library.tab(withID: try ctx.unwrap(UUID(uuidString: id), "tab id")), let b = app.runtime.ensureBrowser(for: t, startsHidden: true) { loaders.append(b) }
        }
        _ = await ctx.poll(timeout: 20) { loaders.allSatisfy { !$0.state.isLoading && $0.state.url != nil } }
        await ctx.sleep(1.5)
        func rgba(_ hex: Int) -> RGBA { RGBA(r: Double(hex >> 16 & 0xff) / 255, g: Double(hex >> 8 & 0xff) / 255, b: Double(hex & 0xff) / 255) }
        let colours: [(css: String, rgba: RGBA)] = [("#0b2a6f", rgba(0x0b2a6f)), ("#6f0b2a", rgba(0x6f0b2a)),
                                                     ("#0b6f2a", rgba(0x0b6f2a)), ("#111111", rgba(0x111111))]
        var change = 0
        for round in 0..<4 {
          let loaded = round >= 2   // idle rounds first, then loaded
          let window = PumpWindow(engine: app.engine, window: w)
          var latencies: [Double] = []
          var missed = 0
          for _ in 0..<4 {
            change += 1
            let target = colours[change % colours.count]
            if loaded {
              for b in loaders { b.reload(ignoringCache: true) }
              await ctx.sleep(0.15)
            }
            let changedAt = try await ctx.js(browser, "(() => { document.getElementById('header').style.background = '\(target.css)'; return Date.now(); })()").double ?? 0
            var shownAt: Double?
            _ = await ctx.poll(timeout: 4, interval: 0.002) {
              if let c = UISuites.band(tab), abs(c.r - target.rgba.r) < 0.06, abs(c.g - target.rgba.g) < 0.06, abs(c.b - target.rgba.b) < 0.06 {
                shownAt = Date().timeIntervalSince1970 * 1000
                return true
              }
              return false
            }
            if let shownAt, changedAt > 0 { latencies.append(shownAt - changedAt) } else { missed += 1 }
            if loaded { _ = await ctx.poll(timeout: 15) { loaders.allSatisfy { !$0.state.isLoading } } }
            await ctx.sleep(1.3)   // past Magic's once-a-second capture limit
          }
          let prefix = "pump.magic.\(loaded ? "loaded" : "idle")"
          window.finish(ctx, prefix: prefix)
          ctx.metric(prefix + ".change_to_band", samples: latencies)
          ctx.metric(prefix + ".missed", Double(missed), unit: "count")
        }
        await d.e2eDeleteWorkspace(id: ws)
      }

      // Real sites through the network: 8 public heavy apps open at once in the background, one more shown.
      s.test("heavy: 8 public heavy apps open at once in the background, one shown (2 rounds)", timeout: 600, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app state")
        let names = ["wikipedia-large", "nytimes", "cnn", "bbc-news", "reddit", "amazon", "github-large-file", "twitch"]
        let sites = RealWorldSuites.heavyApps.filter { names.contains($0.name) }.compactMap { URL(string: $0.url) }
        try ctx.require(sites.count == names.count, "heavy apps listed", "\(sites.count)")
        for round in -1..<2 {   // round -1 warms the network caches up and is recorded apart
          let urls = [URL(string: "https://en.wikipedia.org/wiki/Main_Page")!, URL(string: RealWorldSuites.restoreURL)!] + sites
          let burst = try await PumpBurst.prepare(ctx, d, w, app, title: "Pump heavy \(round)", urls: urls)
          await ctx.sleep(1)
          try await burst.run(ctx, prefix: round < 0 ? "pump.warmup.heavy" : "pump.heavy", timeout: 45, fixturePages: false)
          await d.e2eDeleteWorkspace(id: burst.workspace)
          await ctx.sleep(3)
        }
      }
    }]
  }
}

/// One burst: `urls[0]` shown first (settled), then `urls[1]` shown and every other page given its browser at once.
@MainActor
struct PumpBurst {
  let workspace: String
  let window: NSWindow
  let app: AppState
  let shown: String
  let hidden: [BrowserTab]
  let d: any E2EShellDriving

  static func prepare(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ app: AppState, title: String, urls: [URL]) async throws -> PumpBurst {
    let ws = await d.e2eCreateWorkspace(title: "E2E \(title)")
    await d.e2eSelectWorkspace(id: ws)
    let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: urls.count), workspaceID: ws)
    try ctx.require(ids.count == urls.count, "created \(urls.count) pages", "\(ids.count)")
    await d.e2eSelectTab(id: ids[0])
    _ = try await ctx.readyBrowser(d, w, ids[0], fixtureReady: false, timeout: 30)
    let hidden = try ids.dropFirst(2).map { try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: $0), "tab id")), "tab") }
    try ctx.require(hidden.allSatisfy { app.runtime.browser(for: $0) == nil } && d.e2eBrowser(tabID: ids[1]) == nil,
                    "the burst's pages have no browser yet")
    await ctx.sleep(1.5)
    return PumpBurst(workspace: ws, window: w, app: app, shown: ids[1], hidden: hidden, d: d)
  }

  func run(_ ctx: E2EContext, prefix: String, timeout: TimeInterval, fixturePages: Bool = true) async throws {
    let startEpoch = Date().timeIntervalSince1970 * 1000
    let t0 = e2eNowNs()
    // Creating the browsers blocks the main thread (≈20 ms each) whatever the pump does: measured on its own, and the
    // window starts once they exist.
    let browsers = hidden.compactMap { app.runtime.ensureBrowser(for: $0, startsHidden: true) }
    let created = e2eNowNs()
    ctx.metric(prefix + ".create_browsers", Double(created - t0) / 1e6)
    let measuring = PumpWindow(engine: app.engine, window: window)
    ctx.metric(prefix + ".window_setup", Double(e2eNowNs() - created) / 1e6)
    let selectEpoch = Date().timeIntervalSince1970 * 1000
    await d.e2eSelectTab(id: shown)
    var shownBrowser: (any BrowserHandle)?
    var allLoadedMs: Double?
    _ = await ctx.poll(timeout: timeout, interval: 0.005) {
      if shownBrowser == nil { shownBrowser = d.e2eBrowser(tabID: shown) }
      guard let s = shownBrowser else { return false }
      let all = ([s] + browsers).allSatisfy { !$0.state.isLoading && $0.state.url != nil }
      if all { allLoadedMs = Double(e2eNowNs() - t0) / 1e6 }
      return all
    }
    measuring.finish(ctx, prefix: prefix)
    if let allLoadedMs { ctx.metric(prefix + ".all_loaded", allLoadedMs) } else { ctx.log("\(prefix): not all pages loaded within \(timeout) s") }
    ctx.metric(prefix + ".pages_loaded", Double((browsers + [shownBrowser].compactMap { $0 }).filter { !$0.state.isLoading }.count), unit: "of \(browsers.count + 1)")
    // Each page's own timings (epoch, so the browser's creation counts): load event, and the shown page's first paint.
    let timingJS = """
      (() => { const n = performance.getEntriesByType('navigation')[0]; const f = performance.getEntriesByName('first-contentful-paint')[0];
        return { origin: performance.timeOrigin, load: n && n.loadEventEnd > 0 ? n.loadEventEnd : -1, dcl: n ? n.domContentLoadedEventEnd : -1,
                 fcp: f ? f.startTime : -1 }; })()
      """
    var loads: [Double] = [], navToLoad: [Double] = [], navStart: [Double] = []
    for b in browsers {
      let r = (try? await ctx.js(b, timingJS, timeout: 5)) ?? .null
      if let origin = r["origin"].double, let load = r["load"].double, load > 0 {
        loads.append(origin + load - startEpoch)
        navToLoad.append(load)
        navStart.append(origin - startEpoch)
      }
    }
    ctx.metric(prefix + ".bg_open_to_load", samples: loads, keepSamples: false)
    ctx.metric(prefix + ".bg_nav_to_load", samples: navToLoad, keepSamples: false)
    ctx.metric(prefix + ".bg_open_to_nav_start", samples: navStart, keepSamples: false)
    if let s = shownBrowser {
      if fixturePages { _ = await ctx.poll(timeout: 5) { (try? await ctx.js(s, "window.__ready === true", timeout: 2))?.bool == true } }
      let r = (try? await ctx.js(s, timingJS, timeout: 5)) ?? .null
      if let origin = r["origin"].double {
        // From the click on it, and from the burst's start (the background browsers' creation included).
        if let fcp = r["fcp"].double, fcp > 0 {
          ctx.metric(prefix + ".shown_select_to_fcp", origin + fcp - selectEpoch)
          ctx.metric(prefix + ".shown_burst_to_fcp", origin + fcp - startEpoch)
          ctx.metric(prefix + ".shown_nav_to_fcp", fcp)
        }
        if let load = r["load"].double, load > 0 {
          ctx.metric(prefix + ".shown_select_to_load", origin + load - selectEpoch)
          ctx.metric(prefix + ".shown_burst_to_load", origin + load - startEpoch)
        }
      }
    }
  }
}


