#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Darwin
import DewCore
import DewEngine

/// What extensions on WebKit pages cost, for a before/after against a build without them: three launches a run
/// (`scripts/run-perf.sh --realworld --steps "perf-wkx-seed:seed,perf-wkx-launch:launch,perf-wkx:measure"`), on a fresh
/// profile with WebKit routing on and three Web Store extensions. The same suites build and run on a build whose WebKit
/// pages run no extensions: there the "with extensions" WebKit numbers are its WebKit pages with the extensions installed
/// in Chromium only. Timings, counts and sizes only: public sites are named by their index, never their address.
final class WebKitExtensionsPerfSuites: E2ESuiteProvider {
  static let extensions = [("ddkjiahejlhfcafbddmgiahcphecmpfh", "uBlock Origin Lite"),
                           ("gighmmpiobklfepjocnamgkkbiglidom", "AdBlock"),
                           ("eimadpbcbfnmbkopoojfekhnkhdbieeh", "Dark Reader")]
  /// Fixture pages loaded on WebKit (the fixtures' origin is a WebKit site here) and on Chromium (their other origin).
  static let fixturePages: [(String, [String: String])] = [("/perf/fcp.html", [:]), ("/perf/shell-static.html", [:]), ("/tab", ["n": "1"])]
  /// Four public sites, made WebKit sites for the run.
  static let publicSites = ["https://en.wikipedia.org/wiki/Web_browser", "https://developer.mozilla.org/en-US/docs/Web/HTML",
                            "https://github.com/explore", "https://www.apple.com/"]

  override func suites() -> [E2ESuite] {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
    return [
      E2ESuite("perf-wkx-seed", explicitOnly: true) { s in
        s.summary = "Perf seed: WebKit routing on and three Web Store extensions installed (kept in the profile)"
        s.test("seed: WebKit routing on, uBlock Origin Lite, AdBlock and Dark Reader installed", timeout: 1500, requires: shell) { ctx in
          let app = try await Self.prepare(ctx)
          for (id, name) in Self.extensions { try await Self.install(ctx, id, name) }
          // Their WebKit side (copies, compiled rules) loads with the first WebKit page, and settles before the profile is
          // closed: without a page nothing compiles here, and the first measured launch would pay the first compile.
          _ = try await Self.openWebKitPage(ctx, app, "/perf/fcp.html")
          _ = await Self.settle(ctx, "seed", cap: 1200)
        }
      },
      E2ESuite("perf-wkx-launch", explicitOnly: true) { s in
        s.summary = "Perf: a cold launch with the extensions installed, to the first WebKit page loaded"
        s.test("launch: process start to the first WebKit page loaded and painted, with the extensions installed", timeout: 180, requires: shell) { ctx in
          let app = try await Self.prepare(ctx, settled: false)
          guard let d = E2EDrivers.shell else { try ctx.skip("no shell driver") }
          await d.e2eWaitUntilReady()
          let processStart = ctx.runner.timeline.processStart * 1000
          let (_, page) = try await Self.openWebKitPage(ctx, app, "/perf/fcp.html")
          let timing = try await Self.timing(ctx, page)
          if let load = timing.loadEnd { ctx.metric("launch.wkx.process_to_first_webkit_page_loaded", load - processStart) }
          if let fcp = timing.fcp { ctx.metric("launch.wkx.process_to_first_webkit_page_painted", fcp - processStart) }
          ctx.metric("launch.wkx.first_webkit_page_navigation_to_load", timing.navigationToLoad ?? -1)
          // What the launch costs until nothing compiles: every process's CPU since it started, and the time from the
          // process's start (the quiet 6 s that ends the wait left out).
          _ = await Self.settle(ctx, "launch")
          let settledAt = Date().timeIntervalSince1970 * 1000 - Self.quietTail * 1000
          Self.recordCPU(ctx, "compile.launch", PerfProcesses.usage(), since: [:])
          ctx.metric("compile.launch.wall_ms", settledAt - processStart)
        }
      },
      E2ESuite("perf-wkx", explicitOnly: true) { s in
        s.summary = "Perf: page loads, memory, idle CPU, tab switches and main-thread stalls with extensions on WebKit pages"

        s.test("loads: fixture pages on WebKit with and without the extensions, and on Chromium with them", timeout: 600, requires: shell) { ctx in
          let app = try await Self.prepare(ctx)
          let stalls = PerfStalls()
          stalls.start()
          let (_, webkit) = try await Self.openWebKitPage(ctx, app, "/perf/fcp.html")
          ctx.expectEqual(webkit.pageEngine, .webkit, "the fixtures' origin is a WebKit site")
          var with: [Double] = [], withFCP: [Double] = [], without: [Double] = [], withoutFCP: [Double] = []
          // With, without, then with again (the drift of a long launch falls on both sides).
          for round in 0..<3 {
            let on = round != 1
            if round == 1 { await Self.setExtensions(ctx, app, on: false) }
            if round == 2 { await Self.setExtensions(ctx, app, on: true) }
            for rep in 0..<3 {
              for (path, query) in Self.fixturePages {
                let t = try await Self.load(ctx, webkit, try ctx.fixture(path, query.merging(["r": "\(round)-\(rep)"]) { a, _ in a }))
                if on { t.navigationToLoad.map { with.append($0) }; t.navigationToFCP.map { withFCP.append($0) } }
                else { t.navigationToLoad.map { without.append($0) }; t.navigationToFCP.map { withoutFCP.append($0) } }
              }
            }
          }
          ctx.metric("load.webkit.fixture.with_extensions", samples: with)
          ctx.metric("load.webkit.fixture.without_extensions", samples: without)
          ctx.metric("fcp.webkit.fixture.with_extensions", samples: withFCP)
          ctx.metric("fcp.webkit.fixture.without_extensions", samples: withoutFCP)
          let f = try ctx.unwrap(ctx.fixtures, "fixtures")
          let (_, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, try Self.driver(), try Self.window(ctx), "/perf/fcp.html", alt: true)
          ctx.expectEqual(chromium.pageEngine, .chromium, "the fixtures' other origin is a Chromium site")
          var chromiumLoads: [Double] = [], chromiumFCP: [Double] = []
          for rep in 0..<3 {
            for (path, query) in Self.fixturePages {
              let t = try await Self.load(ctx, chromium, f.url(path, query.merging(["r": "c-\(rep)"]) { a, _ in a }, alt: true))
              t.navigationToLoad.map { chromiumLoads.append($0) }
              t.navigationToFCP.map { chromiumFCP.append($0) }
            }
          }
          ctx.metric("load.chromium.fixture.with_extensions", samples: chromiumLoads)
          ctx.metric("fcp.chromium.fixture.with_extensions", samples: chromiumFCP)
          stalls.stop()
          ctx.metric("stalls.loads.count_over_100ms", Double(stalls.count(over: 100)), unit: "count")
          ctx.metric("stalls.loads.longest", Double(stalls.longest))
        }

        s.test("loads: four public sites on WebKit with and without the extensions (network; sites by index only)", timeout: 600, requires: shell) { ctx in
          let app = try await Self.prepare(ctx)
          let d = try Self.driver()
          var with: [Double] = [], without: [Double] = []
          for round in 0..<2 {
            let on = round == 0
            await Self.setExtensions(ctx, app, on: on)
            for (index, site) in Self.publicSites.enumerated() {
              guard let url = URL(string: site) else { continue }
              // A page of its own for each site, closed after its two loads: a page that stops answering costs only its
              // own site, and isn't left open under the rows after this one.
              let (tab, webkit) = try await Self.openWebKitPage(ctx, app, "/perf/fcp.html")
              for _ in 0..<2 {
                let t = (try? await Self.load(ctx, webkit, url, timeout: 30)) ?? Timing()
                guard webkit.pageEngine == .webkit, let ms = t.navigationToLoad else {
                  ctx.log("PERF-WKX|public site \(index + 1): no load timing")
                  continue
                }
                ctx.log("PERF-WKX|public site \(index + 1), extensions \(on ? "on" : "off"): \(Int(ms)) ms")
                if on { with.append(ms) } else { without.append(ms) }
              }
              await d.e2eCloseTab(id: tab.id.uuidString)
            }
          }
          await Self.setExtensions(ctx, app, on: true)
          ctx.metric("load.webkit.public.with_extensions", samples: with)
          ctx.metric("load.webkit.public.without_extensions", samples: without)
        }

        s.test("compile: uBlock Origin Lite turned off, on, and installed again, the CPU and time until each settled", timeout: 1500, requires: shell) { ctx in
          let app = try await Self.prepare(ctx)
          let system = try ctx.unwrap(app.extensions, "the extensions system")
          let (id, name) = Self.extensions[0]
          // A WebKit page open, as when someone uses one: Dew's WebKit side runs the extensions while one is.
          let (_, webkit) = try await Self.openWebKitPage(ctx, app, "/perf/fcp.html")
          ctx.expectEqual(webkit.pageEngine, .webkit, "the fixtures' origin is a WebKit site")
          _ = await Self.settle(ctx, "the page")
          @MainActor func event(_ label: String, _ action: () async throws -> Void) async throws {
            let before = PerfProcesses.usage()
            let stalls = PerfStalls()
            stalls.start()
            try await action()
            await ctx.sleep(3)
            let took = await Self.settle(ctx, label, cap: 900) + 3 - Self.quietTail
            stalls.stop()
            Self.recordCPU(ctx, "compile.\(label)", PerfProcesses.usage(), since: before)
            ctx.metric("compile.\(label).wall_ms", took * 1000)
            ctx.metric("compile.\(label).stalls_over_100ms", Double(stalls.count(over: 100)), unit: "count")
          }
          try await event("toggle_off") {
            system.model.move(id, to: .disabled, from: app.currentWorkspaceID)
            await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
          }
          try await event("toggle_on") {
            system.model.move(id, to: .global, from: app.currentWorkspaceID)
            await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
          }
          let extensions = ctx.engine.extensions
          try await extensions.uninstall(id)
          await extensions.refresh()
          _ = await Self.settle(ctx, "uninstalled")
          try await event("install") { try await Self.install(ctx, id, name) }
        }

        s.test("memory: footprint with 1, 10 and 30 WebKit pages shown, by process class (WebKit's own included)", timeout: 600, requires: shell) { ctx in
          let app = try await Self.prepare(ctx)
          let d = try Self.driver()
          _ = app
          let ws = await d.e2eCreateWorkspace(title: "Perf WebKit memory")
          await d.e2eSelectWorkspace(id: ws)
          let urls = try (0..<30).map { try ctx.fixture("/tab", ["n": "\($0)"]) }
          let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: 30), workspaceID: ws)
          var shown = 0
          for level in [1, 10, 30] {
            while shown < level {
              await d.e2eSelectTab(id: ids[shown])
              if let b = d.e2eBrowser(tabID: ids[shown]) { _ = await ctx.poll(timeout: 10) { !b.state.isLoading } }
              shown += 1
            }
            await ctx.sleep(5)
            _ = await Self.settle(ctx, "\(level) pages")
            let usage = PerfProcesses.usage()
            ctx.metric("memory.wkx.footprint_mb_\(level)", usage.values.map(\.footprintMB).reduce(0, +), unit: "MB")
            for (cls, u) in usage {
              ctx.metric("memory.wkx.at_\(level).\(cls).mb", u.footprintMB, unit: "MB")
              ctx.metric("memory.wkx.at_\(level).\(cls).count", Double(u.count), unit: "count")
            }
          }
          await d.e2eDeleteWorkspace(id: ws)
        }

        s.test("idle: CPU time and wakeups over 60 s with 10 WebKit pages open, by process class", timeout: 300, requires: shell) { ctx in
          let app = try await Self.prepare(ctx)
          let d = try Self.driver()
          _ = app
          let ws = await d.e2eCreateWorkspace(title: "Perf WebKit idle")
          await d.e2eSelectWorkspace(id: ws)
          let urls = try (0..<10).map { try ctx.fixture("/tab", ["n": "idle-\($0)"]) }
          let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: 10), workspaceID: ws)
          for id in ids {
            await d.e2eSelectTab(id: id)
            if let b = d.e2eBrowser(tabID: id) { _ = await ctx.poll(timeout: 10) { !b.state.isLoading } }
          }
          await ctx.sleep(10)
          _ = await Self.settle(ctx, "idle")
          let before = PerfProcesses.usage()
          await ctx.sleep(60)
          let after = PerfProcesses.usage()
          var cpu = 0.0, wakeups = 0.0
          for (cls, a) in after {
            let b = before[cls] ?? PerfProcesses.Usage()
            let ms = Double(a.cpuNs &- min(a.cpuNs, b.cpuNs)) / 1_000_000
            let w = Double(a.wakeups &- min(a.wakeups, b.wakeups))
            cpu += ms; wakeups += w
            ctx.metric("idle.wkx.\(cls).cpu_ms_per_min", ms)
            ctx.metric("idle.wkx.\(cls).wakeups_per_min", w, unit: "count")
          }
          ctx.metric("idle.wkx.cpu_ms_per_min", cpu)
          ctx.metric("idle.wkx.wakeups_per_min", wakeups, unit: "count")
          await d.e2eDeleteWorkspace(id: ws)
        }

        s.test("pause and resume: uBlock Origin Lite off and back on for a site with 10 WebKit pages open, twice (the second once its first change compiled its session rules: what a pause costs from then on), the CPU and main-thread stalls meanwhile", timeout: 900, requires: shell) { ctx in
          let app = try await Self.prepare(ctx)
          let d = try Self.driver()
          let system = try ctx.unwrap(app.extensions, "the extensions system")
          let ws = await d.e2eCreateWorkspace(title: "Perf WebKit pause")
          await d.e2eSelectWorkspace(id: ws)
          let urls = try (0..<10).map { try ctx.fixture("/tab", ["n": "pause-\($0)"]) }
          let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: 10), workspaceID: ws)
          for id in ids {
            await d.e2eSelectTab(id: id)
            if let b = d.e2eBrowser(tabID: id) { _ = await ctx.poll(timeout: 10) { !b.state.isLoading } }
          }
          let hostname = try ctx.unwrap(try ctx.fixture("/").host(), "the fixtures' host")
          // The pop-up opens over a Chromium page in front, in every build: one without extensions on WebKit pages opens
          // an extension's pop-up only there. The fixtures under `localhost` aren't WebKit's (only 127.0.0.1 is).
          var frontURL = URLComponents(url: try ctx.fixture("/tab", ["n": "pause-front"]), resolvingAgainstBaseURL: false)
          frontURL?.host = "localhost"
          let front = await d.e2eCreateTabs(urls: [try ctx.unwrap(frontURL?.url, "the Chromium page's address")], parents: [nil], workspaceID: ws)
          let frontID = try ctx.unwrap(front.first, "the Chromium page's tab")
          await d.e2eSelectTab(id: frontID)
          if let b = d.e2eBrowser(tabID: frontID) { _ = await ctx.poll(timeout: 10) { !b.state.isLoading } }
          try ctx.require(d.e2eBrowser(tabID: frontID).map { !($0 is WebKitBrowserHandle) } ?? false, "the page in front is a Chromium page")
          await ctx.sleep(10)
          for (phase, level) in [("pause", 0), ("resume", 2), ("pause2", 0), ("resume2", 2)] {
            _ = await Self.settle(ctx, "before the \(phase)")
            let before = PerfProcesses.usage()
            let stalls = PerfStalls()
            stalls.start()
            let set = await Self.inPopup(ctx, system, Self.extensions[0].0, "chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname: '\(hostname)', level: \(level) })")
            ctx.log("PERF-WKX|\(phase): \(set)")
            // A pause that didn't happen measures nothing.
            try ctx.require(!set.hasPrefix("no "), "the pop-up opened and answered (\(set.prefix(40)))")
            // The change's compile (about 25 s on WebKit for uBO Lite), until it settled.
            await ctx.sleep(3)
            let took = await Self.settle(ctx, phase) + 3 - Self.quietTail
            stalls.stop()
            Self.recordCPU(ctx, "pause.wkx.\(phase)", PerfProcesses.usage(), since: before)
            ctx.metric("pause.wkx.\(phase).wall_ms", took * 1000)
            ctx.metric("pause.wkx.\(phase).stalls_over_100ms", Double(stalls.count(over: 100)), unit: "count")
            ctx.metric("pause.wkx.\(phase).stall_longest", stalls.longest)
          }
          await d.e2eDeleteWorkspace(id: ws)
        }

        s.test("switch: 100 switches between two WebKit pages, and the main-thread stalls during them", timeout: 300, requires: shell) { ctx in
          let app = try await Self.prepare(ctx)
          let d = try Self.driver()
          let w = try Self.window(ctx)
          _ = app
          let ws = await d.e2eCreateWorkspace(title: "Perf WebKit switch")
          await d.e2eSelectWorkspace(id: ws)
          let urls = try (0..<2).map { try ctx.fixture("/perf/switch.html", ["n": "\($0)"]) }
          let ids = await d.e2eCreateTabs(urls: urls, parents: [nil, nil], workspaceID: ws)
          for id in ids {
            await d.e2eSelectTab(id: id)
            if let b = d.e2eBrowser(tabID: id) { _ = await ctx.poll(timeout: 10) { !b.state.isLoading } }
          }
          await ctx.sleep(3)
          _ = await Self.settle(ctx, "switch")
          let stalls = PerfStalls()
          stalls.start()
          var times: [Double] = []
          for i in 0..<100 {
            let id = ids[i % 2]
            let t0 = CACurrentMediaTime()
            await d.e2eSelectTab(id: id)
            _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, id) }
            times.append((CACurrentMediaTime() - t0) * 1000)
          }
          stalls.stop()
          ctx.metric("switch.wkx.webkit_to_webkit", samples: times)
          ctx.metric("stalls.switch.count_over_100ms", Double(stalls.count(over: 100)), unit: "count")
          ctx.metric("stalls.switch.longest", Double(stalls.longest))
          await d.e2eDeleteWorkspace(id: ws)
        }
      },
    ]
  }

  // MARK: Helpers

  /// WebKit routing on, the fixtures' origin and the public sites as WebKit sites (each launch: the list lives in memory).
  /// Settled (`settle`) unless `settled` is false: a row starts with nothing compiling from the launch or a row before.
  @MainActor static func prepare(_ ctx: E2EContext, settled: Bool = true) async throws -> AppState {
    _ = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let base = try ctx.fixture("/")
    let host = try ctx.unwrap(base.host, "fixture host") + ":" + String(try ctx.unwrap(base.port, "fixture port"))
    DRMRouteMatcher.e2eHosts = Set([host] + publicSites.compactMap { URL(string: $0)?.host() })
    WebKitRoutingE2ESuites.setSwitch(app, true)
    if settled { _ = await settle(ctx, "row start") }
    return app
  }

  @MainActor static func driver() throws -> any E2EShellDriving {
    guard let d = E2EDrivers.shell else { throw E2ESkip(description: "no shell driver") }
    return d
  }

  @MainActor static func window(_ ctx: E2EContext) throws -> NSWindow {
    try ctx.unwrap(NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.className.contains("MainWindow") } ?? NSApp.mainWindow, "the main window")
  }

  @MainActor static func openWebKitPage(_ ctx: E2EContext, _ app: AppState, _ path: String) async throws -> (BrowserTab, any BrowserHandle) {
    try await WebKitRoutingE2ESuites.open(ctx, app, try driver(), try window(ctx), path)
  }

  /// Installed from the Chrome Web Store into Chromium (kept: the seed's profile is the measured launches').
  @MainActor static func install(_ ctx: E2EContext, _ id: String, _ name: String) async throws {
    let extensions = ctx.engine.extensions
    await extensions.refresh()
    if extensions.installed.contains(where: { $0.id == id }) { return }
    let version = WebStoreManifest.chromeVersion(fromEngineDescription: ctx.engine.versionDescription) ?? WebStoreManifest.fallbackChromeVersion
    guard case .manifest(let manifest) = await WebStoreManifest.fetch(id, chromeVersion: version) else {
      try ctx.skip("the Chrome Web Store doesn't answer from this Mac (\(name))")
    }
    let (installed, result) = await extensions.installFromWebStore(id, manifest: manifest, name: name)
    ctx.log("PERF-WKX|\(name): \(result)")
    guard installed else { try ctx.fail("\(name) didn't install: \(result)") }
    await extensions.refresh()
  }

  /// The three off or on, as Dew's menus do it (the model, then Chrome's state made to match), and until it settled.
  @MainActor static func setExtensions(_ ctx: E2EContext, _ app: AppState, on: Bool) async {
    guard let system = app.extensions else { return }
    for (id, _) in extensions { system.model.move(id, to: on ? .global : .disabled, from: app.currentWorkspaceID) }
    await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
    _ = await settle(ctx, on ? "extensions on" : "extensions off")
  }

  /// Whether Dew's WebKit side is compiling an extension's rules (set by the WebKit extension suites, in a build that has
  /// them; a build without has nothing of the kind).
  static var compiling: (@MainActor () -> Bool)?
  /// How long the app's CPU stays low before `settle` takes it as settled.
  static let quietTail = 6.0

  /// Until nothing compiles: Dew's WebKit side says none is under way (where it has one), and the app's own CPU stays
  /// under a tenth of a core for `quietTail` seconds (WebKit compiles extensions' rules on a queue in the app). The
  /// seconds it took, logged with `label`; at most `cap`.
  @MainActor static func settle(_ ctx: E2EContext, _ label: String, cap: Double = 600) async -> Double {
    let started = CACurrentMediaTime()
    var last = PerfProcesses.usage()["main"]?.cpuNs ?? 0
    var quietSince: Double?
    while CACurrentMediaTime() - started < cap {
      try? await Task.sleep(for: .seconds(2))
      let now = PerfProcesses.usage()["main"]?.cpuNs ?? 0
      let ms = Double(now &- min(now, last)) / 1_000_000
      last = now
      if ms < 200, compiling?() != true {
        let since = quietSince ?? (CACurrentMediaTime() - 2)
        quietSince = since
        if CACurrentMediaTime() - since >= quietTail { break }
      } else {
        quietSince = nil
      }
    }
    let took = CACurrentMediaTime() - started
    ctx.log("PERF-WKX|settled (\(label)) after \(Int(took)) s\(took >= cap ? ", at the cap" : "")")
    return took
  }

  /// CPU since `before` by process class, as `<prefix>.<class>.cpu_ms` and `<prefix>.cpu_ms` in all.
  @MainActor static func recordCPU(_ ctx: E2EContext, _ prefix: String, _ after: [String: PerfProcesses.Usage],
                                   since before: [String: PerfProcesses.Usage]) {
    var cpu = 0.0
    for (cls, a) in after {
      let b = before[cls] ?? PerfProcesses.Usage()
      let ms = Double(a.cpuNs &- min(a.cpuNs, b.cpuNs)) / 1_000_000
      cpu += ms
      ctx.metric("\(prefix).\(cls).cpu_ms", ms)
    }
    ctx.metric("\(prefix).cpu_ms", cpu)
  }

  /// `call` (a promise) run in extension `id`'s popup over the page in front: its answer as JSON text, or what went wrong.
  @MainActor static func inPopup(_ ctx: E2EContext, _ system: ExtensionsSystem, _ id: String, _ call: String) async -> String {
    if system.popup?.extensionID != id { system.togglePopup(id) }
    defer { if system.popup?.extensionID == id { system.closePopup() } }
    guard await ctx.poll(timeout: 20, { system.popup?.extensionID == id && system.popup?.handle != nil }), let handle = system.popup?.handle else { return "no popup" }
    _ = await ctx.poll(timeout: 20) { (try? await ctx.js(handle, "!!(window.chrome && chrome.runtime && chrome.runtime.sendMessage)"))?.truthy == true }
    _ = try? await ctx.js(handle, "(window.__perfAnswer = null, Promise.resolve(\(call)).then((r) => { window.__perfAnswer = JSON.stringify(r === undefined ? null : r); }, (e) => { window.__perfAnswer = 'error'; }), true)")
    var answer = "no answer"
    _ = await ctx.poll(timeout: 15) {
      if let a = (try? await ctx.js(handle, "window.__perfAnswer"))?.string { answer = a; return true }
      return false
    }
    return answer
  }

  struct Timing {
    /// Epoch ms.
    var loadEnd: Double?
    var fcp: Double?
    /// From navigation start, ms.
    var navigationToLoad: Double?
    var navigationToFCP: Double?
  }

  /// `page` to `url`, then its navigation timing (the Performance API in the page; no address or text read).
  @MainActor static func load(_ ctx: E2EContext, _ page: any BrowserHandle, _ url: URL, timeout: TimeInterval = 20) async throws -> Timing {
    _ = try? await pageJS(ctx, page, "(window.__perfOld = true, true)")
    page.load(url)
    try await ctx.waitUntil("the page loaded", timeout: timeout) {
      (try? await pageJS(ctx, page, "!window.__perfOld && document.readyState === 'complete'"))?.truthy == true
    }
    try? await Task.sleep(for: .milliseconds(300))
    return try await timing(ctx, page)
  }

  /// `expression` in `page`: on a WebKit page in Dew's own world, as the function's body (no `eval`), so a site whose
  /// Content Security Policy refuses `eval` is measured too; the document and its Performance timeline are the page's.
  @MainActor static func pageJS(_ ctx: E2EContext, _ page: any BrowserHandle, _ expression: String) async throws -> JSONValue {
    // Given up after 10 s, named: a call that never returns (a WebKit page's script call, say) stops the row otherwise
    // at its own timeout with nothing logged.
    let kind = page is WebKitBrowserHandle ? "a WebKit page's script call (Dew's world)" : "a Chromium page's script call"
    return try await bounded(10, "\(kind), \(expression.prefix(40))", ctx) {
      guard let webkit = page as? WebKitBrowserHandle else { return try await ctx.js(page, expression) }
      let value = try await webkit.webView.callAsyncJavaScript("const v = await (\n\(expression)\n); return v === undefined ? null : JSON.stringify(v);",
                                                             arguments: [:], in: nil, contentWorld: WebKitPageScripts.world)
      return (value as? String).map { JSONValue.parse($0) } ?? .null
    }
  }

  struct Hung: Error, CustomStringConvertible { let description: String }

  /// Whether a `bounded` call has answered (by its work or by its time limit).
  final class Answered { var done = false }

  /// `work`, or `Hung` after `seconds` (logged): the work itself is left to end on its own.
  @MainActor static func bounded<T>(_ seconds: Double, _ label: String, _ ctx: E2EContext,
                                    _ work: @escaping @MainActor () async throws -> T) async throws -> T {
    let once = Answered()
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
      Task { @MainActor in
        do {
          let value = try await work()
          if !once.done { once.done = true; continuation.resume(returning: value) }
        } catch {
          if !once.done { once.done = true; continuation.resume(throwing: error) }
        }
      }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(seconds))
        if !once.done {
          once.done = true
          ctx.log("PERF-WKX|hung over \(Int(seconds)) s: \(label)")
          continuation.resume(throwing: Hung(description: "hung: \(label)"))
        }
      }
    }
  }

  @MainActor static func timing(_ ctx: E2EContext, _ page: any BrowserHandle) async throws -> Timing {
    let raw = try await pageJS(ctx, page, """
      (() => { const n = performance.getEntriesByType('navigation')[0]; const p = performance.getEntriesByName('first-contentful-paint')[0];
        const origin = performance.timeOrigin;
        return JSON.stringify({ load: n && n.loadEventEnd > 0 ? n.loadEventEnd : null, fcp: p ? p.startTime : null, origin }); })()
      """).string ?? "{}"
    let j = JSONValue.parse(raw)
    let origin = j["origin"].double ?? 0
    return Timing(loadEnd: j["load"].double.map { origin + $0 }, fcp: j["fcp"].double.map { origin + $0 },
                  navigationToLoad: j["load"].double, navigationToFCP: j["fcp"].double)
  }
}

/// Main-thread gaps over 50 ms while sampling (a 10 ms timer).
@MainActor final class PerfStalls {
  private var timer: Timer?
  private var last = CACurrentMediaTime()
  private(set) var gaps: [Double] = []
  func start() {
    last = CACurrentMediaTime()
    let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let now = CACurrentMediaTime()
        let gap = (now - self.last) * 1000
        if gap > 50 { self.gaps.append(gap) }
        self.last = now
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }
  func stop() { timer?.invalidate(); timer = nil }
  func count(over ms: Double) -> Int { gaps.filter { $0 > ms }.count }
  var longest: Double { gaps.max() ?? 0 }
}

/// Footprint, CPU time and wakeups of the app, its Chromium helpers (its child processes) and WebKit's processes it's
/// responsible for (XPC services, not its children), by class.
enum PerfProcesses {
  struct Usage {
    var footprintMB = 0.0
    var cpuNs: UInt64 = 0
    var wakeups: UInt64 = 0
    var count = 0
  }

  private typealias Responsible = @convention(c) (pid_t) -> pid_t
  private static let responsible: Responsible? = {
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(f, to: Responsible.self)
  }()

  static func usage() -> [String: Usage] {
    let me = getpid()
    var classes: [Int32: String] = [:]
    for p in E2EProcess.snapshot().processes {
      classes[p.pid] = p.pid == me ? "main" : p.type == "gpu-process" ? "gpu" : p.type == "renderer" ? "renderer"
        : p.type == "utility" ? "utility" : "other"
    }
    let n = proc_listallpids(nil, 0)
    var pids = [pid_t](repeating: 0, count: Int(max(n, 0)) + 64)
    let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    for pid in pids.prefix(Int(max(got, 0))) where pid > 0 && classes[pid] == nil {
      var name = [CChar](repeating: 0, count: 256)
      proc_name(pid, &name, UInt32(name.count))
      let n = cString(name)
      guard n.hasPrefix("com.apple.WebKit."), responsible?(pid) == me else { continue }
      classes[pid] = n.contains("WebContent") ? "webkit_content" : n.contains("Networking") ? "webkit_network"
        : n.contains("GPU") ? "webkit_gpu" : "webkit_other"
    }
    var out: [String: Usage] = [:]
    // rusage's CPU times are mach ticks (125/3 ns each on Apple silicon, 1 on Intel), not nanoseconds.
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    for (pid, cls) in classes {
      var info = rusage_info_v4()
      let ok = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
      }
      guard ok == 0 else { continue }
      var u = out[cls] ?? Usage()
      u.footprintMB += Double(info.ri_phys_footprint) / 1_048_576
      u.cpuNs &+= (info.ri_user_time &+ info.ri_system_time) &* UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
      u.wakeups &+= info.ri_pkg_idle_wkups &+ info.ri_interrupt_wkups
      u.count += 1
      out[cls] = u
    }
    return out
  }
}
