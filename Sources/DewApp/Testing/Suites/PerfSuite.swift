#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Performance measurements (driven by scripts/run-perf.sh: Release build, no --in-process-gpu, CEF source build paused,
/// ≥3 launches aggregated). Every number is a metric in results.json; tests only fail on harness problems, never on
/// thresholds. `perf-seed` prepares the profile each measured launch restores (cold launch → first page).
final class PerfSuites: E2ESuiteProvider {
  static let workspaceTitle = "E2E Perf"

  override func suites() -> [E2ESuite] { [seed(), perf()] }

  private func seed() -> E2ESuite {
    E2ESuite("perf-seed", explicitOnly: true) { s in
      s.summary = "Prepare the perf profile: workspace with an FCP probe tab (active) and 20 switch-probe tabs."
      s.test("seed profile", requires: [.shellDriver, .fixtures]) { ctx in
        guard let d = E2EDrivers.shell else { try ctx.skip("no shell driver") }
        await d.e2eWaitUntilReady()
        let ws = await d.e2eCreateWorkspace(title: PerfSuites.workspaceTitle)
        await d.e2eSelectWorkspace(id: ws)
        var urls = [try ctx.fixture("/perf/fcp.html")]
        for i in 0..<20 { urls.append(try ctx.fixture("/perf/switch.html", ["n": "\(i)"])) }
        let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: urls.count), workspaceID: ws)
        for extra in ctx.order(d, ws) where !ids.contains(extra) { await d.e2eCloseTab(id: extra) }
        await d.e2eSelectTab(id: ids[0])
        try await ctx.waitUntil("FCP tab active", timeout: 5) { d.e2eActiveTabID() == ids[0] }
        await d.e2eFlushPersistence()
        _ = await d.e2eReloadPersistedWorkspaces()
        ctx.log("seeded \(ids.count) tabs in \(PerfSuites.workspaceTitle)")
      }
    }
  }

  private func perf() -> E2ESuite {
    E2ESuite("perf", explicitOnly: true) { s in
      s.summary = "Cold launch → first page, warm switches ×200, create/close 200, memory at 1/10/50 tabs, sidebar 500 scroll+drag frames, idle CPU, command-bar keystroke latency."
      let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .foreground]

      s.test("launch: process start → window → first page (→ first contentful paint)", requires: [.shellDriver]) { ctx in
        guard let d = E2EDrivers.shell else { try ctx.skip("no shell driver") }
        await d.e2eWaitUntilReady()
        _ = await ctx.poll(timeout: 10) { ctx.runner.timeline.marks["firstPageDisplayed"] != nil }
        let rel = ctx.runner.timeline.relative()
        for key in ["hooksInstalled", "appStateReady", "didFinishLaunching", "firstWindowKey", "firstPageDisplayed"] {
          if let v = rel[key] { ctx.metric("launch.process_to_\(key)", v) } else { ctx.log("no \(key) mark") }
        }
        ctx.expect(rel["firstPageDisplayed"] != nil, "first page displayed after launch (restored active tab)")
        let processStart = ctx.runner.timeline.processStart
        if let t0 = ctx.runner.options.passthroughSwitches["e2e-launch-t0"].flatMap({ $0 }).flatMap(Double.init) {
          ctx.metric("launch.open_to_process_start", processStart * 1000 - t0)
          if let shown = ctx.runner.timeline.marks["firstPageDisplayed"] { ctx.metric("launch.open_to_firstPageDisplayed", shown * 1000 - t0) }
        }
        if !ctx.runner.engineIsMock, let id = d.e2eActiveTabID(), let b = d.e2eBrowser(tabID: id) {
          let fcp = try await ctx.waitForJS(b, "window.__result && window.__result['first-contentful-paint'] && window.__result['first-contentful-paint'].epoch", timeout: 15)
          if let epochMs = fcp.double {
            ctx.metric("launch.process_to_first_contentful_paint", epochMs - processStart * 1000)
            if let t0 = ctx.runner.options.passthroughSwitches["e2e-launch-t0"].flatMap({ $0 }).flatMap(Double.init) {
              ctx.metric("launch.open_to_first_contentful_paint", epochMs - t0)
            }
          }
        }
        let snap = E2EProcess.snapshot()
        ctx.metric("launch.footprint_mb", Double(snap.footprintBytes) / 1_048_576, unit: "MB")
        ctx.metric("launch.helpers", Double(snap.helperCount), unit: "count")
        ctx.recordFootprintByClass(snap, prefix: "launch")
      }

      s.test("memory: RSS + footprint of app and helpers at 1/10/50 displayed tabs", timeout: 300, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let ws = await d.e2eCreateWorkspace(title: "E2E Perf Memory")
        await d.e2eSelectWorkspace(id: ws)
        let urls = try (0..<50).map { try ctx.fixture("/tab", ["n": "\($0)"]) }
        let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: 50), workspaceID: ws)
        let base = E2EProcess.snapshot()
        ctx.metric("memory.footprint_mb_0", Double(base.footprintBytes) / 1_048_576, unit: "MB")
        ctx.recordFootprintByClass(base, prefix: "memory.at_0")
        var shown = 0
        var footprint1: Double?
        for level in [1, 10, 50] {
          while shown < level {
            await d.e2eSelectTab(id: ids[shown])
            _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, ids[shown]) }
            if let b = d.e2eBrowser(tabID: ids[shown]) { _ = await ctx.poll(timeout: 10) { !b.state.isLoading } }
            shown += 1
          }
          await ctx.sleep(2)
          let snap = E2EProcess.snapshot()
          ctx.metric("memory.footprint_mb_\(level)", Double(snap.footprintBytes) / 1_048_576, unit: "MB")
          ctx.recordFootprintByClass(snap, prefix: "memory.at_\(level)")
          ctx.metric("memory.helpers_\(level)", Double(snap.helperCount), unit: "count")
          if let live = d.e2eLiveBrowserCount() { ctx.metric("memory.live_browsers_\(level)", Double(live), unit: "count") }
          if level > 1, let f1 = footprint1 { ctx.metric("memory.footprint_mb_per_tab_1_to_\(level)", (Double(snap.footprintBytes) / 1_048_576 - f1) / Double(level - 1), unit: "MB") }
          if level == 1 { footprint1 = Double(snap.footprintBytes) / 1_048_576 }
          ctx.metric("memory.nswindows_\(level)", Double(NSApp.windows.count), unit: "count")
        }
        await d.e2eDeleteWorkspace(id: ws)
      }

      s.test("switch: 200 warm tab switches by row click", timeout: 240, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let ws = try ctx.unwrap(d.e2eWorkspaces().first { $0.title == PerfSuites.workspaceTitle }?.id, "perf workspace (run perf-seed first)")
        await d.e2eSelectWorkspace(id: ws)
        let ids = Array(ctx.order(d, ws).dropFirst())   // the 20 switch-probe tabs
        try ctx.require(ids.count >= 10, "switch tabs present", "\(ids.count)")
        for id in ids { await d.e2eSelectTab(id: id); _ = await ctx.poll(timeout: 3) { ctx.isDisplayed(d, w, id) } }   // warm up
        var rng = SeededRandom(seed: 0xC0FFEE)
        var selectMs: [Double] = [], displayMs: [Double] = [], pageMs: [Double] = []
        var previous = d.e2eActiveTabID()
        for _ in 0..<200 {
          var id = ids[Int(rng.next() % UInt64(ids.count))]
          if id == previous { id = ids[(ids.firstIndex(of: id)! + 1) % ids.count] }
          await d.e2eRevealTab(id: id)
          guard let f = d.e2eSidebarRowFrame(tabID: id) else { continue }
          let p = NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY)
          await E2EInput.move(to: p, in: w)
          if let e = E2EInput.mouseEvent(.leftMouseDown, at: p, in: w) { E2EInput.dispatch(e) }
          await E2EInput.settle(0.03)
          let t0 = e2eNowNs()
          let upEpoch = Date().timeIntervalSince1970 * 1000
          if let e = E2EInput.mouseEvent(.leftMouseUp, at: p, in: w, pressure: 0) { E2EInput.dispatch(e) }
          var selected: Double?
          let ok = await ctx.poll(timeout: 2, interval: 0.001) {
            if selected == nil, d.e2eActiveTabID() == id { selected = Double(e2eNowNs() - t0) / 1e6 }
            return ctx.isDisplayed(d, w, id)
          }
          if let selected { selectMs.append(selected) }
          if ok { displayMs.append(Double(e2eNowNs() - t0) / 1e6) }
          if !ctx.runner.engineIsMock, ok, let b = d.e2eBrowser(tabID: id) {
            // Optional measurement: poll without recording a failing assertion when the page reports nothing.
            var raf: Double?
            _ = await ctx.poll(timeout: 2, interval: 0.02) {
              raf = (try? await ctx.js(b, "(window.__result.shown||[]).filter(s => s.visibleEpoch >= \(upEpoch - 5)).map(s => s.rafEpoch)[0]"))?.double
              return raf != nil
            }
            if let raf { pageMs.append(raf - upEpoch) }
          }
          previous = id
        }
        ctx.metric("switch.mouseup_to_selected", samples: selectMs, keepSamples: false)
        ctx.metric("switch.mouseup_to_displayed", samples: displayMs, keepSamples: false)
        if !pageMs.isEmpty { ctx.metric("switch.mouseup_to_page_frame", samples: pageMs, keepSamples: false) }
        ctx.expect(displayMs.count >= 190, "≥190/200 switches displayed", "\(displayMs.count)")
      }

      s.test("tabs: create 200 and close 200", timeout: 240, requires: shell) { ctx in
        let (d, _) = try await ctx.shell()
        let ws = await d.e2eCreateWorkspace(title: "E2E Perf Create")
        await d.e2eSelectWorkspace(id: ws)
        let urls = try (0..<200).map { try ctx.fixture("/tab", ["n": "\($0)"]) }
        let (ids, createMs) = await ctx.measure("tabs.create_200_model_ms", record: false) {
          await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: 200), workspaceID: ws)
        }
        ctx.metric("tabs.create_200", createMs)
        let (_, laidOut) = try await ctx.measure("tabs.create_200_until_rows", record: false) {
          try await ctx.waitUntil("rows rendered", timeout: 10, poll: 0.001) { d.e2eTreeContext().renderedTabRows?.count ?? 0 >= 200 }
        }
        ctx.metric("tabs.create_200_then_rows_rendered", laidOut)
        if !ctx.runner.engineIsMock {
          // Engine cost: load each page once (the shell creates browsers lazily when a tab is displayed).
          var loadMs: [Double] = []
          for id in ids.prefix(50) {
            let t0 = e2eNowNs()
            await d.e2eSelectTab(id: id)
            if let b = d.e2eBrowser(tabID: id) { _ = await ctx.poll(timeout: 10) { !b.state.isLoading && b.state.url != nil } }
            loadMs.append(Double(e2eNowNs() - t0) / 1e6)
          }
          ctx.metric("tabs.select_and_load_first_50", samples: loadMs, keepSamples: false)
        }
        let (_, closeMs) = await ctx.measure("tabs.close_200", record: false) { await d.e2eCloseTabs(ids: ids) }
        ctx.metric("tabs.close_200", closeMs)
        ctx.expect(ctx.order(d, ws).allSatisfy { !ids.contains($0) }, "all 200 closed")
        await d.e2eDeleteWorkspace(id: ws)
      }

      s.test("sidebar: 500 tabs — scroll and drag frame times", timeout: 400, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let ws = await d.e2eCreateWorkspace(title: "E2E Perf 500")
        await d.e2eSelectWorkspace(id: ws)
        var urls: [URL] = [], parents: [Int?] = []
        for p in 0..<100 {
          urls.append(try ctx.fixture("/tab", ["n": "\(p * 5)"])); parents.append(nil)
          let pi = urls.count - 1
          for c in 1...4 { urls.append(try ctx.fixture("/tab", ["n": "\(p * 5 + c)"])); parents.append(pi) }
        }
        let (ids, createMs) = await ctx.measure("sidebar500.create_ms", record: false) { await d.e2eCreateTabs(urls: urls, parents: parents, workspaceID: ws) }
        ctx.metric("sidebar500.create", createMs)
        let scroll = try ctx.unwrap(d.e2eSidebarScrollView(), "sidebar scroll view")
        let at = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        let timer = E2EFrameTimer()
        timer.start(on: w.contentView!)
        for _ in 0..<2 {
          await E2EInput.smoothScroll(dy: -12000, at: at, in: w, duration: 2.0)
          await E2EInput.smoothScroll(dy: 12000, at: at, in: w, duration: 2.0)
        }
        timer.stop()
        timer.record(into: ctx, prefix: "sidebar500.scroll")
        let adapterApp = (d as? E2EShellAdapter)?.app
        adapterApp?.dragController.recordTimings = true
        var rng = SeededRandom(seed: 0x51DE)
        let dragTimer = E2EFrameTimer()
        dragTimer.start(on: w.contentView!)
        var drags = 0
        for _ in 0..<20 {
          let tabs = ctx.order(d, ws)
          let src = tabs[Int(rng.next() % UInt64(tabs.count))]
          await d.e2eRevealTab(id: src)
          let visible = tabs.filter { $0 != src && d.e2eSidebarRowFrame(tabID: $0) != nil && ctx.tab(d, $0)?.parentID != src }
          guard !visible.isEmpty else { continue }
          let dst = visible[Int(rng.next() % UInt64(visible.count))]
          if (try? await ctx.drag(d, w, src, onto: dst, above: rng.next() % 2 == 0, indent: rng.next() % 3 == 0, duration: 0.35, quiet: true)) != nil { drags += 1 }
        }
        dragTimer.stop()
        dragTimer.record(into: ctx, prefix: "sidebar500.drag")
        if let durations = adapterApp?.dragController.eventDurations, !durations.isEmpty {
          ctx.metric("sidebar500.drag_event_handling", samples: durations, keepSamples: false)
        }
        adapterApp?.dragController.recordTimings = false
        ctx.metric("sidebar500.drags", Double(drags), unit: "count")
        ctx.expect(E2ETabInvariants.check(d.e2eWorkspaces()).isEmpty, "invariants hold after the drags")
        _ = ids
        await d.e2eDeleteWorkspace(id: ws)
      }

      s.test("cpu: idle app with 50 tabs; hidden busy pages (real engine)", timeout: 200, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let ws = await d.e2eCreateWorkspace(title: "E2E Perf CPU")
        await d.e2eSelectWorkspace(id: ws)
        let busy = try (0..<10).map { try ctx.fixture("/stress/timers.html", ["n": "\($0)"]) }
        let calm = try (0..<40).map { try ctx.fixture("/tab", ["n": "\($0)"]) }
        let ids = await d.e2eCreateTabs(urls: busy + calm, parents: Array(repeating: nil, count: 50), workspaceID: ws)
        // Display each busy page once (creates its browser), end on a calm tab so the busy ones are hidden.
        for id in ids.prefix(10) + [ids[10]] {
          await d.e2eSelectTab(id: id)
          _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, id) }
        }
        await ctx.sleep(3)
        func cpuPercent(_ seconds: TimeInterval) async -> Double {
          let a = E2EProcess.snapshot()
          let t0 = e2eNowNs()
          await ctx.sleep(seconds)
          let b = E2EProcess.snapshot()
          let wall = Double(e2eNowNs() - t0)
          return Double(b.cpuNs &- a.cpuNs) / wall * 100
        }
        ctx.metric("cpu.idle_10_hidden_busy_percent", await cpuPercent(10), unit: "%")
        if !ctx.runner.engineIsMock {
          await d.e2eSelectTab(id: ids[0])   // one busy page visible
          _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, ids[0]) }
          await ctx.sleep(2)
          ctx.metric("cpu.one_visible_busy_percent", await cpuPercent(10), unit: "%")
        }
        await d.e2eDeleteWorkspace(id: ws)
      }

      s.test("command bar: keystroke → results latency with 10k history rows", timeout: 200, requires: shell.union([.commandDriver])) { ctx in
        let (d, w) = try await ctx.shell()
        let c = E2EDrivers.commands!
        await c.e2eSeedHistory(count: 10_000)
        await E2EInput.click(at: NSPoint(x: w.contentView!.bounds.midX, y: w.contentView!.bounds.midY), in: w)
        await E2EInput.press(.space, in: w)
        try await ctx.waitUntil("command bar open", timeout: 3) { c.e2eIsCommandBarOpen }
        var ms: [Double] = []
        for ch in "dew e2e history" {
          guard let key = E2EInput.Key.character(ch) else { continue }
          let v0 = c.e2eCommandBarResultsVersion
          let t0 = e2eNowNs()
          if let e = E2EInput.keyEvent(.keyDown, key: key, modifiers: [], in: w) { E2EInput.dispatch(e) }
          if await ctx.poll(timeout: 2, interval: 0.001, { c.e2eCommandBarResultsVersion > v0 }) { ms.append(Double(e2eNowNs() - t0) / 1e6) }
          if let e = E2EInput.keyEvent(.keyUp, key: key, modifiers: [], in: w) { E2EInput.dispatch(e) }
          await E2EInput.settle(0.05)
        }
        ctx.metric("commandbar.keystroke_to_results_10k", samples: ms)
        await E2EInput.press(.escape, in: w)
        _ = d
      }
    }
  }
}

extension E2EContext {
  /// memory metrics per process class (phys_footprint, MB) + process counts.
  func recordFootprintByClass(_ snap: E2EProcess.Snapshot, prefix: String) {
    let by = snap.footprintByClass()
    for cls in ["main", "gpu", "renderer", "utility", "other"] {
      let v = by[cls] ?? (0, 0)
      metric("\(prefix).\(cls)_footprint_mb", v.mb, unit: "MB")
      if cls != "main" { metric("\(prefix).\(cls)_processes", Double(v.count), unit: "count") }
    }
  }
}
