#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// How long a Chromium page's first load takes to start: from the new page (`createTab`, shown) until its main-frame
/// navigation starts (`TabRuntime.onMainFrameNavigationStarting`, the request leaving the app), and until its document
/// loaded. Pages at the fixture server's other origin, 20 with WebKit routing off; then, with it on and no WebKit page
/// yet, Dew's CPU and wakeups over 20 s idle; then 20 with a WebKit page of the fixture's own origin opened first. Both
/// origins are on 127.0.0.1, one cookie site (cookies ignore ports), so that site has joined and its WebKit page is
/// open: each of these Chromium loads asks the site's cookie follow first. Then with "Use WebKit for
/// everything" and cookie jars of a person's size, no Chromium page open: 20 WebKit pages of a site with a cookie in
/// Chromium, 20 of one with none (on `localhost`: cookies ignore ports, so the fixture's other origin is the same site),
/// and 20 of the first site once it also has a Secure cookie (one that could be partitioned, so its copy is checked),
/// each as the site's first WebKit load of the run; then that site, joined and signed in (a session cookie in Chromium),
/// as in a later run: its first WebKit load of the run before the run's warm-up, and after it. Time to loaded (the first
/// of each apart). Logged for before / after comparisons; checks only that each page started. Its own suite, run only
/// when named (`uiperf-first-load`).
final class UIFirstLoadPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiperf-first-load", explicitOnly: true) { s in
      s.summary = "A page's first load: Chromium with WebKit routing off and on, and WebKit for everything with and without cookies (comparisons)."
      UISuites().addFirstLoadPerfTests(s)
    }]
  }
}

/// How a measured WebKit load starts: as the site's first WebKit load ever (its mark forgotten), or as its first of a
/// later run (WebKit lost its session cookies), before the run's warm-up or after it.
private enum FirstLoadStart { case join, newRun, newRunWarmedUp }

/// Start and load times of the pages a first-load run opens, by URL, as the app reports them.
@MainActor private final class FirstLoadTimes {
  var started: [URL: UInt64] = [:]
  var loaded: [UUID: UInt64] = [:]
}

extension UISuites {
  func addFirstLoadPerfTests(_ s: E2ESuite) {
    s.test("first load perf: a Chromium page, 20 with WebKit routing off, then 20 on with a WebKit page of the same cookie site open, time to its request and to loaded",
           timeout: 600, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: false)
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixtures")
      let times = FirstLoadTimes()
      let (earlierStart, earlierLoaded) = (app.runtime.onMainFrameNavigationStarting, app.runtime.onDocumentLoaded)
      app.runtime.onMainFrameNavigationStarting = { id, url in
        if times.started[url] == nil { times.started[url] = e2eNowNs() }
        earlierStart?(id, url)
      }
      app.runtime.onDocumentLoaded = { id in
        if times.loaded[id] == nil { times.loaded[id] = e2eNowNs() }
        earlierLoaded?(id)
      }
      ctx.onCleanup { (app.runtime.onMainFrameNavigationStarting, app.runtime.onDocumentLoaded) = (earlierStart, earlierLoaded) }
      let run = Int.random(in: 100_000...999_999)
      // A page of the other origin to start from: the workspace the measured pages open in.
      let (home, _) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/tab", query: ["n": "fl-home-\(run)"], alt: true)
      let workspace = try ctx.unwrap(home.workspace, "the workspace")

      @MainActor func measure(_ mode: String, count: Int, record: Bool) async throws {
        var toRequest: [Double] = [], toLoaded: [Double] = []
        for i in 0..<count {
          let url = fixtures.url("/tab", ["n": "fl-\(mode)-\(i)-\(record ? "m" : "w")-\(run)"], alt: true)
          let t0 = e2eNowNs()
          let tab = try ctx.unwrap(app.actions.createTab(in: workspace, url: url, switchToTab: true), "a new page")
          try await ctx.waitUntil("the page's load started", timeout: 15, poll: 0.002) { times.started[url] != nil }
          try await ctx.waitUntil("the page loaded", timeout: 15, poll: 0.002) { times.loaded[tab.id] != nil }
          ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .chromium, "a Chromium page")
          if record, let started = times.started[url], let loaded = times.loaded[tab.id] {
            toRequest.append(Double(started - t0) / 1e6)
            toLoaded.append(Double(loaded - t0) / 1e6)
          }
          app.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
          await ctx.sleep(0.3)
        }
        if record {
          ctx.metric("first-load.\(mode).to_request_ms", samples: toRequest)
          ctx.metric("first-load.\(mode).to_loaded_ms", samples: toLoaded)
        }
      }

      try await measure("routing-off", count: 3, record: false)
      try await measure("routing-off", count: 20, record: true)
      // On, before any WebKit page: Dew idle, the shown Chromium page open.
      WebKitRoutingE2ESuites.setSwitch(app, true)
      await ctx.sleep(2)
      let routingNow = try ctx.unwrap(app.runtime.engine.routing, "routing")
      let idle0 = ShellPerfResources.tree()
      await ctx.sleep(20)
      let idle = ShellPerfResources.delta(idle0, ShellPerfResources.tree())
      ctx.expect(routingNow.webKit == nil, "no WebKit engine yet")
      ctx.metric("first-load.idle-no-webkit.cpu_ms_per_s", idle.totalCPUms / max(0.001, idle.seconds), unit: "ms")
      ctx.metric("first-load.idle-no-webkit.main_cpu_ms_per_s", (idle.cpuMs["main"] ?? 0) / max(0.001, idle.seconds), unit: "ms")
      ctx.metric("first-load.idle-no-webkit.wakeups_per_s",
                 idle.wakeups.filter { $0.key != "sampler" }.values.reduce(0, +) / max(0.001, idle.seconds), unit: "count")
      ctx.metric("first-load.idle-no-webkit.main_wakeups_per_s", (idle.wakeups["main"] ?? 0) / max(0.001, idle.seconds), unit: "count")
      // A WebKit page of the fixture's own origin (listed), left open: the measured pages' cookie site (both origins are
      // 127.0.0.1), so each of their loads asks the site's cookie follow.
      let (_, k) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "fl-webkit-\(run)"])
      ctx.expectEqual(k.pageEngine, .webkit, "the WebKit page")
      try await measure("routing-on", count: 3, record: false)
      try await measure("routing-on", count: 20, record: true)

      // "Use WebKit for everything", with cookie jars of a person's size (2,000 cookies over 400 sites in each engine) and
      // no Chromium page open: each load a site's first WebKit load of the run (its mark forgotten first, where there are
      // marks). A site with a cookie in Chromium, and one with none.
      let choice = try ctx.unwrap(app.defaultEngineChoice, "the engine choice")
      app.setDefaultEngineChoice(.webkit)
      ctx.onCleanup { app.setDefaultEngineChoice(choice) }
      let routing = try ctx.unwrap(app.runtime.engine.routing, "routing")
      let year = Date().addingTimeInterval(86_400 * 365)
      let jar = (0..<2_000).map { i in
        CookieRecord(domain: ".fl-seed-\(i % 400).example", name: "c\(i)", path: "/", value: "v", isSecure: true, sameSite: .lax,
                     expiresDate: year, partitionKey: nil)
      }
      for engine in [PageEngine.chromium, .webkit] { _ = await routing.importCookies(jar, profile: .shared, in: engine) }
      let withCookies = try ctx.unwrap(fixtures.url("/", alt: true).host, "the alt host")
      // Cookies ignore ports, and both fixture origins are on 127.0.0.1: the site with none is `localhost`, the same server.
      let without = "localhost"
      _ = await routing.importCookies([CookieRecord(domain: withCookies, name: "fl", path: "/", value: "v", isSecure: false, sameSite: .lax,
                                                    expiresDate: year, partitionKey: nil)], profile: .shared, in: .chromium)
      app.runtime.unload(home)

      @MainActor func measureWebKit(_ mode: String, alt: Bool, count: Int, start: FirstLoadStart = .join) async throws {
        let host = alt ? withCookies : without
        var toLoaded: [Double] = []
        for i in 0..<count {
          let site = SiteMatching.site(of: host)
          switch start {
          case .join: UISuites.firstLoadForget(app, site: site)
          case .newRun: await UISuites.firstLoadNewRun(app, site: site, warmUp: false)
          case .newRunWarmedUp: await UISuites.firstLoadNewRun(app, site: site, warmUp: true)
          }
          var parts = try ctx.unwrap(URLComponents(url: fixtures.url("/tab", ["n": "fl-\(mode)-\(i)-\(run)"], alt: alt),
                                                   resolvingAgainstBaseURL: false), "the page's address")
          parts.host = host
          let url = try ctx.unwrap(parts.url, "the page's address")
          let t0 = e2eNowNs()
          let tab = try ctx.unwrap(app.actions.createTab(in: workspace, url: url, switchToTab: true), "a new page")
          try await ctx.waitUntil("the page loaded", timeout: 15, poll: 0.002) { times.loaded[tab.id] != nil }
          ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "a WebKit page")
          if let loaded = times.loaded[tab.id] {
            let ms = Double(loaded - t0) / 1e6
            if i == 0 { ctx.metric("first-load.\(mode).first_ms", ms) } else { toLoaded.append(ms) }
          }
          app.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
          await ctx.sleep(0.3)
        }
        ctx.metric("first-load.\(mode).to_loaded_ms", samples: toLoaded)
      }
      try await measureWebKit("webkit-default.cookies", alt: true, count: 21)
      try await measureWebKit("webkit-default.no-cookies", alt: false, count: 21)
      _ = await routing.importCookies([CookieRecord(domain: withCookies, name: "fl_secure", path: "/", value: "v", isSecure: true,
                                                    sameSite: .lax, expiresDate: year, partitionKey: nil)], profile: .shared, in: .chromium)
      try await measureWebKit("webkit-default.secure-cookies", alt: true, count: 21)
      _ = await routing.importCookies([CookieRecord(domain: withCookies, name: "fl_session", path: "/", value: "v", isSecure: true,
                                                    sameSite: .lax, expiresDate: nil, partitionKey: nil)], profile: .shared, in: .chromium)
      try await measureWebKit("webkit-default.second-run.first-page", alt: true, count: 21, start: .newRun)
      try await measureWebKit("webkit-default.second-run", alt: true, count: 21, start: .newRunWarmedUp)
    }
  }
}
