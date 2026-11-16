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
        // The arm's rest bound reached the pump (DewPumpBound.h PumpRestBoundMs, read at install): 250 ms only for
        // DEW_PUMP_BOUND_REST=1 exactly, 33 ms otherwise and with the old bound (DEW_PUMP_BOUND_OLD=1).
        let env = ProcessInfo.processInfo.environment
        let restBound = env["DEW_PUMP_BOUND_OLD"] != "1" && env["DEW_PUMP_BOUND_REST"] == "1" ? 250 : 33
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
  private let queue = DispatchQueue(label: "com.dewbrowser.e2e.lag-probe")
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
