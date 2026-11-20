#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// What a page's own cards (`PageCards`) cost against one list per window, measured the same way on either build: memory
/// at 10/50/200 pages, page and workspace switches with SwitchCost's parts, a pop-up's open, close and follow, idle CPU.
/// Every number is a metric; tests fail only on harness problems. Run alone (exclusive), Release, production GPU mode
/// (`--no-capture`), alternating the two builds' apps.
final class PageCardsPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] { [suite()] }

  private func suite() -> E2ESuite {
    E2ESuite("perf-page-cards", explicitOnly: true) { s in
      s.summary = "Page cards cost: memory and views at 10/50/200 pages (loaded, freed), switches, pop-up open/close and follow, idle CPU."
      let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

      s.test("memory: main and total footprint, views, at 10/50/200 loaded pages, then freed", timeout: 900, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let ws = await d.e2eCreateWorkspace(title: "E2E Cards Memory")
        await d.e2eSelectWorkspace(id: ws)
        let urls = try (0..<200).map { try ctx.fixture("/tab", ["n": "\($0)"]) }
        let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: 200), workspaceID: ws)
        await ctx.sleep(2)
        Self.record(ctx, app, "at_0")
        var shown = 0
        for level in [10, 50, 200] {
          while shown < level {
            await d.e2eSelectTab(id: ids[shown])
            _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, ids[shown]) }
            if let b = d.e2eBrowser(tabID: ids[shown]) { _ = await ctx.poll(timeout: 10) { !b.state.isLoading } }
            shown += 1
          }
          await ctx.sleep(3)
          Self.record(ctx, app, "loaded_\(level)")
        }
        // Freed as the automatic passes free them (in place when the engine can: the browser object stays).
        await d.e2eSelectTab(id: ids[0])
        _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, ids[0]) }
        var freed = 0
        for id in ids.dropFirst() {
          if let tab = UUID(uuidString: id).flatMap(app.library.tab(withID:)), app.runtime.freeHiddenPage(tab) { freed += 1 }
        }
        ctx.metric("memory.freed_pages", Double(freed), unit: "count")
        await ctx.sleep(5)
        Self.record(ctx, app, "freed_199")
        await d.e2eDeleteWorkspace(id: ws)
      }

      s.test("switch: 200 page switches and 60 workspace switches (driver), with SwitchCost parts", timeout: 300, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let wsA = await d.e2eCreateWorkspace(title: "E2E Cards Switch A")
        let wsB = await d.e2eCreateWorkspace(title: "E2E Cards Switch B")
        let a = await d.e2eCreateTabs(urls: try (0..<20).map { try ctx.fixture("/tab", ["n": "a\($0)"]) }, parents: Array(repeating: nil, count: 20), workspaceID: wsA)
        let b = await d.e2eCreateTabs(urls: try (0..<5).map { try ctx.fixture("/tab", ["n": "b\($0)"]) }, parents: Array(repeating: nil, count: 5), workspaceID: wsB)
        await d.e2eSelectWorkspace(id: wsB)
        await d.e2eSelectTab(id: b[0])
        _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, b[0]) }
        await d.e2eSelectWorkspace(id: wsA)
        for id in a { await d.e2eSelectTab(id: id); _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, id) } }   // warm up
        await ctx.sleep(1)
        SwitchCost.reset()
        var rng = SeededRandom(seed: 0xC0FFEE)
        var pageMs: [Double] = []
        var previous = d.e2eActiveTabID()
        for _ in 0..<200 {
          var id = a[Int(rng.next() % UInt64(a.count))]
          if id == previous { id = a[(a.firstIndex(of: id)! + 1) % a.count] }
          // Timed from the real action: the driver's select waits a fixed 0.15 s, a floor that hid any difference.
          let t0 = e2eNowNs()
          app.goToTab(UUID(uuidString: id)!)
          if await ctx.poll(timeout: 2, interval: 0.001, { ctx.isDisplayed(d, w, id) }) { pageMs.append(Double(e2eNowNs() - t0) / 1e6) }
          previous = id
          await E2EInput.settle(0.02)
        }
        ctx.metric("switch.page_to_displayed", samples: pageMs)
        Self.parts(ctx, "switch.page")
        SwitchCost.reset()
        var wsMs: [Double] = []
        for i in 0..<60 {
          let (target, page) = i % 2 == 0 ? (wsB, b[0]) : (wsA, previous ?? a[0])
          let t0 = e2eNowNs()
          app.goToWorkspace(UUID(uuidString: target)!)
          if await ctx.poll(timeout: 2, interval: 0.001, { ctx.isDisplayed(d, w, page) }) { wsMs.append(Double(e2eNowNs() - t0) / 1e6) }
          await E2EInput.settle(0.05)
        }
        ctx.metric("switch.workspace_to_displayed", samples: wsMs)
        Self.parts(ctx, "switch.workspace")
        await d.e2eDeleteWorkspace(id: wsA)
        await d.e2eDeleteWorkspace(id: wsB)
      }

      s.test("popup: open and close ×20; switch away and back with one up ×20", timeout: 300, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let ws = await d.e2eCreateWorkspace(title: "E2E Cards Popup")
        await d.e2eSelectWorkspace(id: ws)
        let ids = await d.e2eCreateTabs(urls: [try ctx.fixture("/tab", ["n": "opener"]), try ctx.fixture("/tab", ["n": "other"])],
                                        parents: [nil, nil], workspaceID: ws)
        let (opener, other) = (ids[0], ids[1])
        await d.e2eSelectTab(id: other)
        _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, other) }
        await d.e2eSelectTab(id: opener)
        _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, opener) }
        let page = try ctx.unwrap(d.e2eBrowser(tabID: opener), "opener")
        _ = await ctx.poll(timeout: 10) { !page.state.isLoading }
        let child = try ctx.fixture("/popup/child.html", ["via": "study"])
        var openHosted: [Double] = [], openLoaded: [Double] = [], closeMs: [Double] = []
        var away: [Double] = [], back: [Double] = []
        for i in 0..<40 {
          let t0 = e2eNowNs()
          _ = try await ctx.js(page, "(window.open(\(ctx.jsString(child.absoluteString)), 'study\(i)', 'popup,width=500,height=600'), 1)", userGesture: true)
          var popup: (any BrowserHandle)?
          let hosted = await ctx.poll(timeout: 4, interval: 0.001) {
            guard let id = d.e2ePresentedPopupTabID(), let p = d.e2eBrowser(tabID: id) else { return false }
            popup = p
            return p.view.window === w
          }
          guard hosted, let popup else { ctx.log("popup \(i) not hosted"); continue }
          openHosted.append(Double(e2eNowNs() - t0) / 1e6)
          if await ctx.poll(timeout: 5, interval: 0.005, { !popup.state.isLoading && popup.state.url != nil }) {
            openLoaded.append(Double(e2eNowNs() - t0) / 1e6)
          }
          if i >= 20 {
            // Follow the page: another page shown, then the page again with its pop-up back over it.
            let t1 = e2eNowNs()
            app.goToTab(UUID(uuidString: other)!)
            if await ctx.poll(timeout: 2, interval: 0.001, { ctx.isDisplayed(d, w, other) && popup.view.window == nil }) {
              away.append(Double(e2eNowNs() - t1) / 1e6)
            }
            let t2 = e2eNowNs()
            app.goToTab(UUID(uuidString: opener)!)
            if await ctx.poll(timeout: 2, interval: 0.001, { ctx.isDisplayed(d, w, opener) && popup.view.window === w }) {
              back.append(Double(e2eNowNs() - t2) / 1e6)
            } else {
              ctx.log("popup \(i) not back over its page")
            }
          }
          let t3 = e2eNowNs()
          _ = try? await ctx.js(popup, "(window.close(), 1)")
          if await ctx.poll(timeout: 4, interval: 0.001, { d.e2ePresentedPopupTabID() == nil && popup.view.window == nil }) {
            closeMs.append(Double(e2eNowNs() - t3) / 1e6)
          }
          await ctx.sleep(0.1)
        }
        ctx.metric("popup.open_to_hosted", samples: openHosted)
        ctx.metric("popup.open_to_loaded", samples: openLoaded)
        ctx.metric("popup.close_to_gone", samples: closeMs)
        ctx.metric("popup.switch_away_hidden", samples: away)
        ctx.metric("popup.switch_back_shown", samples: back)
        await d.e2eDeleteWorkspace(id: ws)
      }

      s.test("cpu: idle with 50 pages (10 hidden busy), without and with a pop-up up", timeout: 240, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let ws = await d.e2eCreateWorkspace(title: "E2E Cards CPU")
        await d.e2eSelectWorkspace(id: ws)
        let busy = try (0..<10).map { try ctx.fixture("/stress/timers.html", ["n": "\($0)"]) }
        let calm = try (0..<40).map { try ctx.fixture("/tab", ["n": "\($0)"]) }
        let ids = await d.e2eCreateTabs(urls: busy + calm, parents: Array(repeating: nil, count: 50), workspaceID: ws)
        for id in ids.prefix(10) + [ids[10]] {
          await d.e2eSelectTab(id: id)
          _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, id) }
        }
        await ctx.sleep(3)
        ctx.metric("cpu.idle_main_percent", await Self.cpuPercent(ctx, 10, mainOnly: true), unit: "%")
        ctx.metric("cpu.idle_total_percent", await Self.cpuPercent(ctx, 10, mainOnly: false), unit: "%")
        let page = try ctx.unwrap(d.e2eBrowser(tabID: ids[10]), "shown page")
        _ = await ctx.poll(timeout: 10) { !page.state.isLoading }
        let child = try ctx.fixture("/popup/child.html", ["via": "study-cpu"])
        _ = try await ctx.js(page, "(window.open(\(ctx.jsString(child.absoluteString)), 'cpu', 'popup,width=500,height=600'), 1)", userGesture: true)
        let up = await ctx.poll(timeout: 5) { d.e2ePresentedPopupTabID().flatMap(d.e2eBrowser(tabID:))?.view.window === w }
        ctx.expect(up, "the pop-up is up")
        await ctx.sleep(3)
        ctx.metric("cpu.popup_main_percent", await Self.cpuPercent(ctx, 10, mainOnly: true), unit: "%")
        ctx.metric("cpu.popup_total_percent", await Self.cpuPercent(ctx, 10, mainOnly: false), unit: "%")
        if let id = d.e2ePresentedPopupTabID(), let popup = d.e2eBrowser(tabID: id) { _ = try? await ctx.js(popup, "(window.close(), 1)") }
        await d.e2eDeleteWorkspace(id: ws)
      }
    }
  }

  @MainActor private static func record(_ ctx: E2EContext, _ app: AppState, _ label: String) {
    let snap = E2EProcess.snapshot()
    let byClass = snap.footprintByClass()
    ctx.metric("memory.\(label).main_mb", byClass["main"]?.mb ?? 0, unit: "MB")
    ctx.metric("memory.\(label).total_mb", Double(snap.footprintBytes) / 1_048_576, unit: "MB")
    ctx.metric("memory.\(label).renderers", Double(byClass["renderer"]?.count ?? 0), unit: "count")
    ctx.metric("memory.\(label).malloc_mb", Double(Self.mallocInUse()) / 1_048_576, unit: "MB")
    ctx.metric("memory.\(label).live_browsers", Double(E2EDrivers.shell?.e2eLiveBrowserCount() ?? -1), unit: "count")
    ctx.metric("memory.\(label).views_in_windows", Double(NSApp.windows.reduce(0) { $0 + Self.viewCount($1.contentView?.superview ?? $1.contentView) }), unit: "count")
    _ = app
  }

  @MainActor private static func parts(_ ctx: E2EContext, _ prefix: String) {
    for name in ["refresh.apply", "pane.show", "engine.syncVisibility", "engine.syncVisibility.afterCommit", "engine.activate"] {
      guard let stat = SwitchCost.stats[name], stat.count > 0 else { continue }
      ctx.metric("\(prefix).part.\(name).mean", stat.ms / Double(stat.count))
      ctx.metric("\(prefix).part.\(name).max", stat.max)
    }
    ctx.metric("\(prefix).pane_attaches", Double(SwitchCost.stats["pane.attach"]?.count ?? 0), unit: "count")
  }

  static func viewCount(_ view: NSView?) -> Int {
    guard let view else { return 0 }
    return 1 + view.subviews.reduce(0) { $0 + viewCount($1) }
  }

  static func mallocInUse() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats.size_in_use
  }

  static func mainFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? info.phys_footprint : 0
  }

  @MainActor static func cpuPercent(_ ctx: E2EContext, _ seconds: TimeInterval, mainOnly: Bool) async -> Double {
    func cpu(_ snap: E2EProcess.Snapshot) -> UInt64 {
      mainOnly ? snap.processes.filter { $0.pid == getpid() }.reduce(0) { $0 + $1.cpuNs } : snap.cpuNs
    }
    let a = E2EProcess.snapshot()
    let t0 = e2eNowNs()
    await ctx.sleep(seconds)
    let b = E2EProcess.snapshot()
    return Double(cpu(b) &- cpu(a)) / Double(e2eNowNs() - t0) * 100
  }
}
