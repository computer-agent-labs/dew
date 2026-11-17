import AppKit
import DewCore

/// Minimal repros for engine/UI triage : after a 500-tab stress, new tabs must still load.
/// Each test grows one dimension until a NEW page fails to load or answer JS, and reports the threshold.
final class ReproSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("repro-tabload", explicitOnly: true) { s in
      s.summary = "Threshold N at which a new page stops loading: engine browsers kept alive; UI tabs displayed; 500 model tabs."
      let web: Set<E2ERequirement> = [.realEngine, .fixtures, .foreground]

      s.test("engine: live browsers until a new page stops loading (max 120)", timeout: 1800, requires: web) { ctx in
        let host = E2EBrowserWindow(title: "repro-engine")
        ctx.env.registerOwnWindow(host.window)
        ctx.onCleanup { host.close() }
        var alive: [E2EBrowser] = []
        ctx.onCleanup { for b in alive where b.probe.closed == 0 { b.handle.close(force: true) } }
        var loadMs: [Double] = []
        var threshold: Int?
        for i in 1...120 {
          let t0 = e2eNowNs()
          let b = try await ctx.openBrowser(nil, in: host, name: "r\(i)", foreground: i == 1)
          alive.last?.handle.setVisible(false)
          alive.append(b)
          let url = try ctx.fixture("/tab", ["n": "\(i)"])
          b.handle.load(url)
          let loaded = await ctx.poll(timeout: 30) { !b.state.isLoading && b.state.url?.query == "n=\(i)" }
          let js = loaded ? await ctx.poll(timeout: 5) { (try? await ctx.js(b.handle, "window.__result && window.__result.n").int) == i } : false
          let ms = Double(e2eNowNs() - t0) / 1e6
          loadMs.append(ms)
          if !loaded || !js {
            threshold = i
            let snap = E2EProcess.snapshot()
            ctx.log("browser #\(i) failed: loaded=\(loaded) js=\(js) state url=\(b.state.url?.absoluteString ?? "nil") isLoading=\(b.state.isLoading) error=\(String(describing: b.state.lastError)) after \(Int(ms)) ms; helpers=\(snap.helperCount) rss=\(snap.residentBytes / 1_048_576) MB windows=\(NSApp.windows.count)")
            break
          }
          if i % 25 == 0 {
            ctx.metric("repro.engine_load_p50_at_\(i)", Array(loadMs.suffix(25)).percentile(0.5))
            let snap = E2EProcess.snapshot()
            ctx.log("\(i) browsers ok; last 25 load p50 \(Int(Array(loadMs.suffix(25)).percentile(0.5))) ms; helpers=\(snap.helperCount) rss=\(snap.residentBytes / 1_048_576) MB windows=\(NSApp.windows.count)")
          }
        }
        ctx.metric("repro.engine_live_browsers_threshold", Double(threshold ?? 0), unit: "count (0 = none up to 120)")
        ctx.metric("repro.engine_create_load_ms", samples: loadMs, keepSamples: false)
        ctx.expect(threshold == nil, "new pages keep loading with up to 120 live browsers", "first failure at browser #\(threshold ?? 0)")
      }

      s.test("ui: displayed tabs until a new tab stops loading (max 120)", timeout: 900, requires: web.union([.shellDriver])) { ctx in
        let (d, w) = try await ctx.shell()
        let ws = await d.e2eCreateWorkspace(title: "E2E Repro Tabs")
        await d.e2eSelectWorkspace(id: ws)
        var threshold: Int?
        var ms: [Double] = []
        for i in 1...120 {
          let t0 = e2eNowNs()
          let id = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "\(i)"]), workspaceID: ws, parentID: nil, select: true)
          let shown = await ctx.poll(timeout: 10) { ctx.isDisplayed(d, w, id) }
          var ok = false
          if shown, let b = d.e2eBrowser(tabID: id) {
            ok = await ctx.poll(timeout: 15) { (try? await ctx.js(b, "window.__result && window.__result.n").int) == i }
          }
          ms.append(Double(e2eNowNs() - t0) / 1e6)
          if !ok {
            threshold = i
            let snap = E2EProcess.snapshot()
            let b = d.e2eBrowser(tabID: id)
            ctx.log("tab #\(i) failed: displayed=\(shown) browser=\(b != nil) url=\(b?.state.url?.absoluteString ?? "nil") loading=\(b?.state.isLoading ?? false) live=\(d.e2eLiveBrowserCount() ?? -1) helpers=\(snap.helperCount) rss=\(snap.residentBytes / 1_048_576) MB windows=\(NSApp.windows.count)")
            break
          }
          if i % 20 == 0 { ctx.log("\(i) tabs ok; live browsers \(d.e2eLiveBrowserCount() ?? -1); helpers \(E2EProcess.snapshot().helperCount)") }
        }
        ctx.metric("repro.ui_displayed_tabs_threshold", Double(threshold ?? 0), unit: "count (0 = none up to 120)")
        ctx.metric("repro.ui_create_display_load_ms", samples: ms, keepSamples: false)
        ctx.expect(threshold == nil, "new tabs keep loading with up to 120 displayed tabs", "first failure at tab #\(threshold ?? 0)")
      }

      s.test("ui: 500 model tabs + 40 drags, then a new tab loads", timeout: 600, requires: web.union([.shellDriver])) { ctx in
        let (d, w) = try await ctx.shell()
        let ws = await d.e2eCreateWorkspace(title: "E2E Repro 500")
        await d.e2eSelectWorkspace(id: ws)
        let urls = try (0..<500).map { try ctx.fixture("/tab", ["n": "\($0)"]) }
        _ = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: 500), workspaceID: ws)
        // How many times a page of this workspace has taken the keyboard focus (`WorkspaceLiveState.pageFocusCount`). Each
        // bump makes the list slide back to the active page's row (`TabListTable.trackActiveTab`, a turn later, 0.2 s).
        @MainActor func focusCount() -> Int? { (d as? E2EShellAdapter)?.app?.library.currentWorkspace?.liveState.pageFocusCount }
        // The list's scroll and the focus count the same over two samples a turn apart: no reveal or slide still running,
        // and no focus that starts one. Not an assertion: says why when it gives up (unless `quiet`), then the test goes on.
        @MainActor func listSettled(_ why: String, timeout: TimeInterval = 1.5, quiet: Bool = false) async -> Bool {
          var last: (NSPoint, Int?)?
          var origin: NSPoint?
          let ok = await ctx.poll(timeout: timeout, interval: 0.03) {
            origin = d.e2eSidebarScrollView()?.contentView.bounds.origin
            let now = origin.map { ($0, focusCount()) }
            defer { last = now }
            guard let now, let prev = last else { return false }
            return now.0 == prev.0 && now.1 == prev.1
          }
          if !ok, !quiet { ctx.log("\(why): the list never settled in \(timeout) s (scroll at \(origin.map { "\($0)" } ?? "nil"), focus count \(focusCount() ?? -1))") }
          return ok
        }
        // After a close, the page shown in its place takes the keyboard focus (`AppState.focusDisplayedPage`, measured
        // ~0.4 s later) and the list then slides to its row (`TabListTable.trackActiveTab`). A drag set up before that
        // lands has its row slid away under the press ("drag not started"). Waits on the signals themselves:
        // the focus count bumped since `before` with the first responder inside the active page's view, then the active
        // page's row in view and the list still over two turns. Older waits (the first responder inside the page, then
        // one still pair of samples) were done ~0.1 s after the close (556 → 727 ms), before the ~0.4 s
        // focus pass and its slide; the first drag's row then slid away. Not assertions: each says why when it gives up.
        @MainActor func pageInItsPlaceFocused(since before: Int?, _ why: String) async {
          var responderName = "nil"
          let landed = await ctx.poll(timeout: 5) {
            responderName = (w.firstResponder).map { String(describing: type(of: $0)) } ?? "nil"
            guard let active = d.e2eActiveTabID(), ctx.isDisplayed(d, w, active), let page = d.e2ePageView(tabID: active),
                  let responder = w.firstResponder as? NSView, responder === page || responder.isDescendant(of: page) else { return false }
            guard let before, let now = focusCount() else { return true }
            return now != before
          }
          if !landed {
            ctx.log("\(why): focus never landed in 5 s (active \(d.e2eActiveTabID() ?? "nil"), first responder \(responderName), "
                    + "focus count \(before ?? -1) → \(focusCount() ?? -1))")
          }
          var settled = false
          let inView = await ctx.poll(timeout: 3) {
            guard let active = d.e2eActiveTabID(), d.e2eSidebarRowFrame(tabID: active) != nil else { return false }
            settled = await listSettled(why, timeout: 0.5, quiet: true)
            return settled && d.e2eActiveTabID().flatMap { d.e2eSidebarRowFrame(tabID: $0) } != nil
          }
          if !inView {
            let active = d.e2eActiveTabID()
            ctx.log("\(why): the active page's row never settled in view in 3 s (row at "
                    + "\(active.flatMap { d.e2eSidebarRowFrame(tabID: $0) }.map { "\($0)" } ?? "nil"), list still \(settled))")
          }
        }
        @MainActor func newTabLoads(_ label: String) async throws -> Bool {
          let id = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "9999"]), workspaceID: ws, parentID: nil, select: true)
          let shown = await ctx.poll(timeout: 10) { ctx.isDisplayed(d, w, id) }
          let ok = shown ? await ctx.poll(timeout: 15) { (try? await ctx.js(d.e2eBrowser(tabID: id)!, "window.__result && window.__result.n").int) == 9999 } : false
          ctx.log("\(label): new tab displayed=\(shown) answered=\(ok) live=\(d.e2eLiveBrowserCount() ?? -1) helpers=\(E2EProcess.snapshot().helperCount)")
          let before = focusCount()
          await d.e2eCloseTab(id: id)
          await pageInItsPlaceFocused(since: before, "\(label): after closing the new tab")
          return ok
        }
        ctx.expect(try await newTabLoads("after creating 500 model tabs"), "new tab loads after creating 500 model tabs")
        var rng = SeededRandom(seed: 0xBEEF)
        for i in 0..<40 {
          let tabs = ctx.order(d, ws)
          let src = tabs[Int(rng.next() % UInt64(tabs.count))]
          // Settled first (nothing sliding, no focus that starts a slide), then the reveal, then settled again; the drag
          // reads the row's frame and presses with no await between (`drag(onto:)`).
          _ = await listSettled("drag \(i): before revealing its row")
          await d.e2eRevealTab(id: src)
          _ = await listSettled("drag \(i): after revealing its row")
          let visible = tabs.filter { $0 != src && d.e2eSidebarRowFrame(tabID: $0) != nil }
          guard let dst = visible.randomElement() else { continue }
          _ = try? await ctx.drag(d, w, src, onto: dst, above: i % 2 == 0, indent: false, duration: 0.3, quiet: true)
        }
        ctx.expect(try await newTabLoads("after 40 drags"), "new tab loads after 40 drags among 500 tabs")
        for (i, id) in ctx.order(d, ws).prefix(60).enumerated() {
          await d.e2eSelectTab(id: id)
          _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, id) }
          if i % 20 == 19 { ctx.expect(try await newTabLoads("after displaying \(i + 1) of the 500"), "new tab loads after displaying \(i + 1) tabs") }
        }
        await d.e2eDeleteWorkspace(id: ws)
      }
    }]
  }
}
