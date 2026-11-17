import AppKit
import DewCore
import DewEngine
import Observation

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
        // How many times a page of this workspace has taken the keyboard focus (`WorkspaceLiveState.pageFocusCount`).
        @MainActor func focusCount() -> Int? { (d as? E2EShellAdapter)?.app?.library.currentWorkspace?.liveState.pageFocusCount }
        // Every write to what `TabListTable.trackActiveTab` watches: the workspace's main and side pages, the pane with the
        // keyboard and the focus count. Each write, the same value too (Observation tells of every set: `goToTab` sets
        // `focusedOn = .primary` whatever it was), slides the list back to the active page's row a turn later, for 0.2 s.
        // An earlier wait watched the focus count alone, and only over its own two samples.
        let triggers = (d as? E2EShellAdapter)?.app?.library.currentWorkspace.flatMap { $0.id.uuidString == ws ? ActiveRowTriggers($0) : nil }
        ctx.onCleanup { triggers?.stop() }
        if triggers == nil { ctx.log("the list's slide triggers can't be watched (no shell adapter, or another workspace current): the waits see the scroll only") }
        // Whether page `id`'s own browser says it has the keyboard focus (DewBrowser's `firstResponderInside`). It turns true
        // in the same call that reports the focus to `TabRuntime.focusChanged`, which bumps `pageFocusCount` and so starts
        // the slide; the window's first responder alone can be inside the page's views before that report. nil
        // where the engine has no such flag (then the first responder is checked alone).
        @MainActor func engineSaysFocused(_ id: String) -> Bool? {
          guard let b = d.e2eBrowser(tabID: id) else { return false }
          return (DewEngineBootstrap.diagnostics(b)["firstResponderInside"] as? NSNumber)?.boolValue
        }
        // The slide's room: it starts a turn after a write and runs 0.2 s (`scrollRowToVisible(animated:)`).
        let slideRoom: TimeInterval = 0.3
        @MainActor func scrollOrigin() -> NSPoint? { d.e2eSidebarScrollView()?.contentView.bounds.origin }
        // The list's scroll and the focus count the same over two samples a turn apart, and no write to the list's
        // active-page inputs for `slideRoom`: no reveal or slide still running, and none about to start. Not an assertion:
        // says why when it gives up (unless `quiet`), then the test goes on.
        @MainActor func listSettled(_ why: String, timeout: TimeInterval = 1.5, quiet: Bool = false) async -> Bool {
          var last: (NSPoint, Int?)?
          var origin: NSPoint?
          let ok = await ctx.poll(timeout: timeout, interval: 0.03) {
            origin = scrollOrigin()
            let now = origin.map { ($0, focusCount()) }
            defer { last = now }
            guard let now, let prev = last else { return false }
            return now.0 == prev.0 && now.1 == prev.1 && (triggers?.quietFor ?? .infinity) >= slideRoom
          }
          if !ok, !quiet {
            ctx.log("\(why): the list never settled in \(timeout) s (scroll at \(origin.map { "\($0)" } ?? "nil"), focus count "
                    + "\(focusCount() ?? -1), last slide trigger \(triggers.map { "\(Int($0.quietFor * 1000)) ms ago" } ?? "unseen"))")
          }
          return ok
        }
        // After a close, the page shown in its place takes the keyboard focus and the list slides to its row
        // (`TabListTable.trackActiveTab`). A drag set up before that slide is over has its row slid away under the
        // press. The focus comes late: `AppState.focusDisplayedPage` asks for it 50 ms after the close's
        // refresh, and a page whose views aren't in place yet takes it only once they are (DewBrowser `_wantsFocus`,
        // `focusContent` again after the reparent): ~0.4 s after the close, where the first drag's row then
        // slid away (`source row frame` nil ~0.42 s after the close, 5 of 6 runs). Earlier waits took the first
        // responder inside the active page's views and a focus count above the one before the close, and were done
        // ~0.1-0.2 s after it, before that report.
        // Waits on that page by id: `successor`, the active page right after the close (`removeTab` picks it in the call),
        // shown, with its own browser saying it has the focus (`engineSaysFocused`, the report that bumps the count), the
        // first responder inside its views, and the focus count above `before`. Then its row in view, the list still and
        // no slide trigger for `slideRoom` (`listSettled`). Not assertions: each says why when it gives up. Logs how long
        // each took and the slide triggers since the close, so a run shows where the close's focus and slide landed.
        @MainActor func pageInItsPlaceFocused(since before: Int?, successor: String?, closedAt: UInt64, _ why: String) async {
          var responderName = "nil"
          var engineFocus: Bool?
          var focusedAt: UInt64?
          let landed = await ctx.poll(timeout: 5) {
            responderName = (w.firstResponder).map { String(describing: type(of: $0)) } ?? "nil"
            guard let active = d.e2eActiveTabID(), successor == nil || active == successor, ctx.isDisplayed(d, w, active) else { return false }
            engineFocus = engineSaysFocused(active)
            guard engineFocus != false, let page = d.e2ePageView(tabID: active),
                  let responder = w.firstResponder as? NSView, responder === page || responder.isDescendant(of: page) else { return false }
            if let before, let now = focusCount(), now <= before { return false }
            focusedAt = e2eNowNs()
            return true
          }
          if !landed {
            ctx.log("\(why): focus never landed in 5 s (active \(d.e2eActiveTabID() ?? "nil"), successor \(successor ?? "nil"), its "
                    + "browser says focused \(engineFocus.map { "\($0)" } ?? "n/a"), first responder \(responderName), focus count "
                    + "\(before ?? -1) → \(focusCount() ?? -1); slide triggers since the close: \(triggers?.describe(since: closedAt) ?? "unseen"))")
          }
          var settled = false
          let inView = await ctx.poll(timeout: 3) {
            guard let active = d.e2eActiveTabID(), d.e2eSidebarRowFrame(tabID: active) != nil else { return false }
            settled = await listSettled(why, timeout: 1.0, quiet: true)
            return settled && d.e2eActiveTabID().flatMap { d.e2eSidebarRowFrame(tabID: $0) } != nil
          }
          let ms = { (t: UInt64?) in t.map { "\(Int(Double($0 &- closedAt) / 1e6)) ms" } ?? "never" }
          if !inView {
            let active = d.e2eActiveTabID()
            ctx.log("\(why): the active page's row never settled in view in 3 s (row at "
                    + "\(active.flatMap { d.e2eSidebarRowFrame(tabID: $0) }.map { "\($0)" } ?? "nil"), list still \(settled))")
          }
          ctx.log("\(why): focus in the page shown after \(ms(focusedAt)), list still after \(ms(inView ? e2eNowNs() : nil)) "
                  + "(focus count \(before ?? -1) → \(focusCount() ?? -1); slide triggers since the close: "
                  + "\(triggers?.describe(since: closedAt) ?? "unseen"))")
        }
        // Row `id` revealed (not animated, `e2eRevealTab`) and held: its frame there and the same over three samples a
        // frame apart, with no slide trigger and no scroll between them. A row that moves anyway is revealed again (at
        // most 3 times), and the log says what moved it; then the drag reads the frame and asserts on it as before.
        @MainActor func revealHeld(_ id: String, _ why: String) async {
          let started = e2eNowNs()
          for attempt in 1...3 {
            await d.e2eRevealTab(id: id)
            _ = await listSettled("\(why): after revealing its row")
            let (f0, o0, t0, c0) = (d.e2eSidebarRowFrame(tabID: id), scrollOrigin(), triggers?.count, focusCount())
            var f = f0
            var held = f0 != nil
            for _ in 0..<2 where held {
              await ctx.sleep(0.02)
              f = d.e2eSidebarRowFrame(tabID: id)
              held = f == f0 && scrollOrigin() == o0 && triggers?.count == t0
            }
            if held { return }
            ctx.log("\(why): its row didn't hold after the reveal (try \(attempt)): frame \(f0.map { "\($0)" } ?? "nil") → "
                    + "\(f.map { "\($0)" } ?? "nil"), scroll \(o0.map { "\($0)" } ?? "nil") → \(scrollOrigin().map { "\($0)" } ?? "nil"), "
                    + "slide triggers \(t0 ?? -1) → \(triggers?.count ?? -1), focus count \(c0 ?? -1) → \(focusCount() ?? -1), "
                    + "active \(d.e2eActiveTabID() ?? "nil"); slide triggers since the first reveal: "
                    + "\(triggers?.describe(since: started) ?? "unseen")")
          }
          ctx.log("\(why): gave up holding its row after 3 reveals; the drag reads its frame as it is now "
                  + "(\(d.e2eSidebarRowFrame(tabID: id).map { "\($0)" } ?? "out of view"))")
        }
        @MainActor func newTabLoads(_ label: String) async throws -> Bool {
          let id = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "9999"]), workspaceID: ws, parentID: nil, select: true)
          let shown = await ctx.poll(timeout: 10) { ctx.isDisplayed(d, w, id) }
          let ok = shown ? await ctx.poll(timeout: 15) { (try? await ctx.js(d.e2eBrowser(tabID: id)!, "window.__result && window.__result.n").int) == 9999 } : false
          ctx.log("\(label): new tab displayed=\(shown) answered=\(ok) live=\(d.e2eLiveBrowserCount() ?? -1) helpers=\(E2EProcess.snapshot().helperCount)")
          let before = focusCount()
          let closedAt = e2eNowNs()
          await d.e2eCloseTab(id: id)
          // The page that takes its place: the main pane's page now (the window shows it after its refresh).
          let successor = d.e2eActiveTabID()
          await pageInItsPlaceFocused(since: before, successor: successor, closedAt: closedAt, "\(label): after closing the new tab")
          return ok
        }
        ctx.expect(try await newTabLoads("after creating 500 model tabs"), "new tab loads after creating 500 model tabs")
        var rng = SeededRandom(seed: 0xBEEF)
        for i in 0..<40 {
          let tabs = ctx.order(d, ws)
          let src = tabs[Int(rng.next() % UInt64(tabs.count))]
          // Settled first (nothing sliding, nothing written that starts a slide), then the reveal, held; the drag reads the
          // row's frame and presses with no await between (`drag(onto:)`).
          _ = await listSettled("drag \(i): before revealing its row")
          await revealHeld(src, "drag \(i)")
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

/// Counts the writes to what `TabListTable.trackActiveTab` watches in a workspace (its main and side pages, `focusedOn`,
/// `pageFocusCount`), each of which slides the list back to the active page's row, and when the last one was. Noted a turn
/// after the write, as the list's own slide starts. Re-armed after each, as the list does. Keeps the last few with what
/// each changed ("same" for a set to the value it had), for the waits' logs.
@MainActor
private final class ActiveRowTriggers {
  private typealias Inputs = (main: UUID?, side: UUID?, focusedOn: FocusedPane, focusCount: Int)
  private weak var workspace: Workspace?
  private var stopped = false
  private(set) var count = 0
  private var lastNs = e2eNowNs()
  private var seen: Inputs?
  private var events: [(ns: UInt64, what: String)] = []

  init(_ workspace: Workspace) {
    self.workspace = workspace
    track()
  }

  /// Seconds since the last write.
  var quietFor: TimeInterval { Double(e2eNowNs() &- lastNs) / 1e9 }

  func stop() { stopped = true }

  /// The writes noted since `ns`, each with its time after `ns` and what it changed ("none" when there were none).
  func describe(since ns: UInt64) -> String {
    let after = events.filter { $0.ns >= ns }
    guard !after.isEmpty else { return "none" }
    return after.map { "+\(Int(Double($0.ns &- ns) / 1e6)) ms \($0.what)" }.joined(separator: ", ")
  }

  private func track() {
    guard !stopped, let ws = workspace else { return }
    seen = withObservationTracking {
      (main: ws.primaryTab?.id, side: ws.secondaryTab?.id, focusedOn: ws.liveState.focusedOn, focusCount: ws.liveState.pageFocusCount)
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, !self.stopped else { return }
          self.count += 1
          self.lastNs = e2eNowNs()
          let old = self.seen
          self.track()
          self.note(from: old, to: self.seen)
        }
      }
    }
  }

  private func note(from old: Inputs?, to new: Inputs?) {
    var what: [String] = []
    if let old, let new {
      if old.main != new.main { what.append("main page") }
      if old.side != new.side { what.append("side page") }
      if old.focusedOn != new.focusedOn { what.append("focusedOn \(new.focusedOn)") }
      if old.focusCount != new.focusCount { what.append("focus count \(old.focusCount) → \(new.focusCount)") }
    }
    events.append((lastNs, what.isEmpty ? "same" : what.joined(separator: " + ")))
    if events.count > 32 { events.removeFirst(events.count - 32) }
  }
}
