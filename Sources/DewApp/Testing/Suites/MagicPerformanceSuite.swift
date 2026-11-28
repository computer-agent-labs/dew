#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

private final class Geometry { var worstGap: CGFloat = 0; var samples = 0 }

/// Explicit-only before/after measurements on a private full-profile copy, in production GPU mode.
/// Metrics contain counts/timings only. The fixture phases isolate the cost of Magic from real-site/network noise.
final class MagicPerformanceSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-magic", explicitOnly: true) { s in
      let requirements: Set<E2ERequirement> = [.shellDriver, .foreground, .realEngine]
      s.test("real profile: visible page idle CPU, memory and frame pacing", timeout: 90, requires: requirements) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let previous = app.preferences.colorScheme
        defer { app.colorScheme = previous }
        app.colorScheme = .magic
        ctx.metric("magic.profile.saved_pages", Double((app.library.workspaces + app.library.archivedWorkspaces).reduce(0) { $0 + $1.tabs.count }), unit: "count")
        if let id = d.e2eActiveTabID(), let browser = d.e2eBrowser(tabID: id) {
          _ = await ctx.poll(timeout: 25) { !browser.state.isLoading }
          await ctx.sleep(3)
          try await Self.measure(ctx, browser: browser, window: w, prefix: "magic.real_idle", seconds: 15)
        } else {
          try ctx.skip("restored active page has no browser")
        }
      }

      s.test("sampling: idle, DOM churn and rapid theme changes keep the viewport stable", timeout: 160,
             requires: requirements.union([.fixtures])) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let previous = app.preferences.colorScheme
        defer { app.colorScheme = previous }
        app.colorScheme = .magic
        let ids = try await ctx.workspace(d, "Magic performance", tree: [("t", [])], urls: [try ctx.fixture("/theme/none.html")])
        let id = try ctx.unwrap(ids["t"], "fixture page")
        await d.e2eSelectTab(id: id)
        let browser = try await ctx.readyBrowser(d, w, id)
        try await ctx.waitUntil("initial top sample", timeout: 10) { browser.state.pageTopColor != nil }
        await ctx.sleep(2)
        try await Self.measure(ctx, browser: browser, window: w, prefix: "magic.fixture_idle", seconds: 12, maxCaptures: 0)

        // Updating text and an arbitrary attribute below the top strip must not trigger expensive captures.
        _ = try await ctx.js(browser, """
          (() => {
          window.__dewMagicChurn = setInterval(() => {
            const p = document.querySelector('p');
            p.textContent = String(performance.now());
            p.dataset.tick = String(performance.now());
          }, 16); return true;
          })()
          """)
        ctx.onCleanup { _ = try? await browser.evaluateJavaScript("clearInterval(window.__dewMagicChurn); clearInterval(window.__dewMagicTheme)") }
        try await Self.measure(ctx, browser: browser, window: w, prefix: "magic.dom_churn", seconds: 12, maxCaptures: 0)
        _ = try await ctx.js(browser, "(clearInterval(window.__dewMagicChurn), true)")

        _ = try await ctx.js(browser, """
          (() => {
          let tick = 0;
          window.__dewMagicTheme = setInterval(() => {
            // Distinct hues avoid aliasing a two-colour toggle with the observer's 250 ms cadence.
            document.getElementById('band').style.background = `hsl(${(++tick * 17) % 360} 75% 45%)`;
          }, 80); return true;
          })()
          """)
        let baseline = ctx.runner.options.passthroughSwitches["magic-perf-baseline"] != nil
        let twoHz = ctx.runner.options.passthroughSwitches["magic-perf-two-hz"] != nil
        try await Self.measure(ctx, browser: browser, window: w, prefix: "magic.theme_churn", seconds: 12,
                               maxCaptures: twoHz ? 26 : 13, requireCaptures: !baseline)
        _ = try await ctx.js(browser, "(clearInterval(window.__dewMagicTheme), true)")

        // The same churn as gradients (the unified top bar's band then draws a gradient after every capture).
        _ = try await ctx.js(browser, """
          (() => {
          let tick = 0;
          window.__dewMagicGradient = setInterval(() => {
            const h = (++tick * 17) % 360;
            document.getElementById('band').style.background =
              `linear-gradient(90deg, hsl(${h} 70% 32%), hsl(${(h + 50) % 360} 70% 18%))`;
          }, 80); return true;
          })()
          """)
        ctx.onCleanup { _ = try? await browser.evaluateJavaScript("clearInterval(window.__dewMagicGradient)") }
        try await Self.measure(ctx, browser: browser, window: w, prefix: "magic.gradient_churn", seconds: 12,
                               maxCaptures: twoHz ? 26 : 13, requireCaptures: !baseline)
        _ = try await ctx.js(browser, "(clearInterval(window.__dewMagicGradient), true)")

        // Scrolling a long page (never back to its top) while its content keeps changing, like a feed: what passes under
        // the top edge isn't the page's top.
        _ = try await ctx.js(browser, """
          (() => {
          const feed = document.createElement('div');
          for (let i = 0; i < 60; i++) {
            const item = document.createElement('div');
            item.style.cssText = `height:120px;margin:12px;background:hsl(${i * 37 % 360} 60% 85%)`;
            item.textContent = 'item ' + i;
            feed.appendChild(item);
          }
          document.body.appendChild(feed);
          scrollTo(0, 400);
          let t = 0;
          window.__dewMagicScroll = setInterval(() => {
            t++;
            scrollTo(0, 400 + Math.round(600 * (1 + Math.sin(t / 20))));
            feed.children[t % 60].textContent = 'item ' + t;
          }, 16); return true;
          })()
          """)
        ctx.onCleanup { _ = try? await browser.evaluateJavaScript("clearInterval(window.__dewMagicScroll)") }
        await ctx.sleep(1.5)
        try await Self.measure(ctx, browser: browser, window: w, prefix: "magic.scroll_churn", seconds: 12)
        _ = try await ctx.js(browser, "(clearInterval(window.__dewMagicScroll), scrollTo(0, 0), true)")

        // Away from the top and back again and again, the top unchanged (reading down a page and going back up): nothing
        // to measure each time the page is back at its top.
        _ = try await ctx.js(browser, """
          (() => { let t = 0; window.__dewMagicReturn = setInterval(() => { t++; scrollTo(0, t % 2 ? 900 : 0); }, 700); return true; })()
          """)
        ctx.onCleanup { _ = try? await browser.evaluateJavaScript("clearInterval(window.__dewMagicReturn)") }
        await ctx.sleep(1.5)
        try await Self.measure(ctx, browser: browser, window: w, prefix: "magic.return_churn", seconds: 12)
        _ = try await ctx.js(browser, "(clearInterval(window.__dewMagicReturn), scrollTo(0, 0), true)")
      }
    }]
  }

  @MainActor private static func measure(_ ctx: E2EContext, browser: any BrowserHandle, window: NSWindow,
                                        prefix: String, seconds: Double, maxCaptures: Int? = nil,
                                        requireCaptures: Bool = false) async throws {
    _ = try await ctx.js(browser, probeStart)
    ctx.onCleanup { _ = try? await browser.evaluateJavaScript("window.__dewMagicPerfProbe?.stop()") }
    let before = E2EProcess.snapshot()
    let start = e2eNowNs()
    let stats = DewEngineBootstrap.diagnostics(browser)
    let captureStart = (stats["topColorSampleCount"] as? NSNumber)?.intValue ?? -1
    let reportStart = (stats["pageColorReportCount"] as? NSNumber)?.intValue ?? -1
    try ctx.require(captureStart >= 0 && reportStart >= 0, "sampling diagnostics are available")
    let frames = E2EFrameTimer()
    frames.start(on: window.contentView!)
    defer { frames.stop() }
    let geometry = Geometry()
    let container = try ctx.unwrap(browser.view.superview, "page container")
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
      MainActor.assumeIsolated {
        geometry.worstGap = max(geometry.worstGap, container.bounds.width - browser.view.frame.maxX,
                               container.bounds.height - browser.view.frame.maxY)
        geometry.samples += 1
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    await ctx.sleep(seconds)
    let after = E2EProcess.snapshot()
    let elapsed = e2eNowNs() - start
    frames.stop()
    frames.record(into: ctx, prefix: prefix + ".native")
    let cpu = E2EProcess.cpuPercent(from: before, to: after, wallNs: elapsed)
    ctx.metric(prefix + ".cpu_total", cpu.total, unit: "%")
    for (kind, value) in cpu.byClass { ctx.metric(prefix + ".cpu_" + kind, value, unit: "%") }
    ctx.metric(prefix + ".footprint_mb", Double(after.footprintBytes) / 1_048_576, unit: "MB")
    ctx.metric(prefix + ".footprint_growth_mb", (Double(after.footprintBytes) - Double(before.footprintBytes)) / 1_048_576, unit: "MB")
    let latest = DewEngineBootstrap.diagnostics(browser)
    let captures = ((latest["topColorSampleCount"] as? NSNumber)?.intValue ?? captureStart) - captureStart
    let reports = ((latest["pageColorReportCount"] as? NSNumber)?.intValue ?? reportStart) - reportStart
    ctx.metric(prefix + ".captures", Double(captures), unit: "count")
    // Off-main decode + analysis per capture, and the top bar band's column measurement within it.
    for (key, name) in [("topStripAnalysisMicros", "analysis_us_per_capture"), ("topEdgeMeasureMicros", "edge_measure_us_per_capture")] {
      if captures > 0, let start = (stats[key] as? NSNumber)?.doubleValue, let end = (latest[key] as? NSNumber)?.doubleValue {
        ctx.metric(prefix + "." + name, (end - start) / Double(captures), unit: "us")
      }
    }
    ctx.metric(prefix + ".reports", Double(reports), unit: "count")
    ctx.metric(prefix + ".largest_blank_strip", Double(geometry.worstGap), unit: "pt")
    let page = try await ctx.js(browser, "window.__dewMagicPerfProbe.finish()")
    for key in ["frames", "frame_p95", "frame_max", "hitches", "viewport_changes", "resize_events", "long_tasks", "long_task_ms"] {
      if let value = page[key].double { ctx.metric(prefix + ".page_" + key, value, unit: key.hasSuffix("ms") || key.hasPrefix("frame_") ? "ms" : "count") }
    }
    ctx.expect(geometry.samples > 10, "geometry sampled throughout workload")
    ctx.expect(geometry.worstGap <= 0.5, "page covers its card throughout workload", "\(geometry.worstGap) pt")
    ctx.expect(page["frames"].int ?? 0 > 10, "page continued rendering animation frames")
    // Real sites can resize themselves. Fixture phases have no intentional viewport changes.
    if maxCaptures != nil {
      ctx.expect(page["viewport_changes"].int == 0 && page["resize_events"].int == 0,
                 "sampling never resizes the web viewport")
    }
    if let maxCaptures { ctx.expect(captures <= maxCaptures, "captures stay within the workload's limit", "\(captures) / \(maxCaptures)") }
    if requireCaptures { ctx.expect(captures > 0, "theme changes exercised the native sampler") }
  }

  private static let probeStart = """
    (() => {
      window.__dewMagicPerfProbe?.stop();
      const p = { intervals: [], viewport_changes: 0, resize_events: 0, long_tasks: 0, long_task_ms: 0 };
      let raf = 0, last = 0, active = true;
      const width = innerWidth, height = innerHeight;
      const resized = () => { p.resize_events++; };
      addEventListener('resize', resized);
      let observer;
      try { observer = new PerformanceObserver(list => {
        for (const e of list.getEntries()) { p.long_tasks++; p.long_task_ms += e.duration; }
      }); observer.observe({type:'longtask'}); } catch (_) {}
      const frame = time => {
        if (!active) return;
        if (last) p.intervals.push(time - last);
        last = time;
        if (innerWidth !== width || innerHeight !== height) p.viewport_changes++;
        raf = requestAnimationFrame(frame);
      };
      p.stop = () => { active = false; cancelAnimationFrame(raf); removeEventListener('resize', resized); observer?.disconnect(); };
      p.finish = () => {
        p.stop(); const v = p.intervals.sort((a,b) => a-b);
        const median = v[Math.floor(v.length * .5)] || 0;
        return { frames:v.length, frame_p95:v[Math.floor(v.length * .95)] || 0, frame_max:v[v.length-1] || 0,
          hitches:v.filter(x => x > median * 1.5).length, viewport_changes:p.viewport_changes,
          resize_events:p.resize_events, long_tasks:p.long_tasks, long_task_ms:p.long_task_ms };
      };
      window.__dewMagicPerfProbe = p;
      raf = requestAnimationFrame(frame);
      return true;
    })()
    """
}
