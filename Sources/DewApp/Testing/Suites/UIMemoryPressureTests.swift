#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Memory pressure frees hidden pages, those whose own renderers hold the most first. On a private copy of a real
/// profile the hidden pages are its own (warmed in its largest workspaces); elsewhere fixture pages, one with iframes
/// from another site. Results hold counts, sizes and timings only.
extension UISuites {
  func addMemoryPressureTests(_ s: E2ESuite) {
    s.test("memory: under pressure, hidden pages are freed with the most renderers of their own first, and those renderers exit; shown and typed-in pages stay",
           timeout: 300, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      try await MemoryPressureE2E.run(ctx)
    }
  }
}

@MainActor
enum MemoryPressureE2E {
  static func run(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let runtime = app.runtime
    let windows = try ctx.unwrap(app.services.windows, "windows")
    for other in windows.open where other !== app { other.window?.close() }
    let savedMinimum = runtime.pressureMinimumHidden
    // The app's own passes (macOS pressure, the 30 s budget check) stay out of the way: the test runs its own.
    runtime.automaticPressureRelief = false
    ctx.onCleanup {
      runtime.pressureMinimumHidden = savedMinimum
      runtime.automaticPressureRelief = true
    }
    let added = ClosedWindowCleanup(app)
    ctx.onCleanup { await added.run() }

    // Hidden pages: on a real profile 4 of each of its 3 largest workspaces and 10 of the one closest to 109 pages (where
    // the study found pages with dozens of iframe renderers); elsewhere fixture pages, one with 3 iframes from another
    // site (localhost, not 127.0.0.1: a renderer of their own).
    var hidden: [BrowserTab] = []
    let home: Workspace
    if E2EPrivacy.enabled {
      let regular = app.library.workspaces.filter { !$0.isSpecial && !$0.isPrivate && ClosedWindowMemory.warmable($0).count >= 4 }
      var spaces = Array(regular.sorted { $0.tabs.count > $1.tabs.count }.prefix(3)).map { ($0, 4) }
      if let near = regular.min(by: { abs($0.tabs.count - 109) < abs($1.tabs.count - 109) }) {
        spaces.removeAll { $0.0 === near }
        spaces.append((near, 10))
      }
      try ctx.require(spaces.count >= 3, "3 workspaces with pages")
      for (space, count) in spaces {
        await d.e2eSelectWorkspace(id: space.id.uuidString)
        for page in ClosedWindowMemory.warmable(space).prefix(count) {
          app.actions.goToTab(page)
          _ = await ctx.poll(timeout: 8) { runtime.browser(for: page).map { !$0.state.isLoading } ?? false }
          hidden.append(page)
        }
      }
      home = spaces[0].0
    } else {
      let tree = try await ctx.workspace(d, "Pressure", tree: [("frames", []), ("plain", []), ("other", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      home = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "workspace")
      for name in ["frames", "plain", "other"] {
        await d.e2eSelectTab(id: tree[name])
        let browser = try await ctx.readyBrowser(d, w, tree[name])
        hidden.append(try ctx.unwrap(app.library.tab(withID: UUID(uuidString: tree[name])!), "page"))
        if name == "frames" {
          let other = try ctx.fixture("/nav/b.html").absoluteString.replacingOccurrences(of: "127.0.0.1", with: "localhost")
          let base = ctx.jsString(other + "?f=")
          _ = try await ctx.js(browser, "(() => { for (const n of [1, 2, 3]) { const f = document.createElement('iframe'); f.src = \(base) + n; f.onload = () => { f.dataset.loaded = '1' }; document.body.append(f); } return true })()")
          _ = try await ctx.waitForJS(browser, "document.querySelectorAll('iframe[data-loaded]').length === 3", timeout: 10)
        }
      }
    }
    // A page typed into, then the page shown: everything else is hidden.
    let typedID = await d.e2eCreateTab(url: try ctx.fixture("/nav/a.html"), workspaceID: home.id.uuidString, parentID: nil, select: true)
    let typed = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: typedID)!), "typed-in page")
    added.tabs.append(typed)
    let typedBrowser = try await ctx.readyBrowser(d, w, typedID)
    _ = try await ctx.js(typedBrowser, "(() => { const i = document.createElement('input'); document.body.prepend(i); i.focus(); return true })()")
    try await ctx.waitUntil("the field has the focus", timeout: 5) { typed.liveState.isEditableFocused }
    try await ctx.env.ensureForeground(w)
    await E2EInput.type("draft", in: w)
    let shownID = await d.e2eCreateTab(url: try ctx.fixture("/nav/c.html"), workspaceID: home.id.uuidString, parentID: nil, select: true)
    let shown = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: shownID)!), "shown page")
    added.tabs.append(shown)
    _ = try await ctx.readyBrowser(d, w, shownID)
    try await ctx.waitUntil("the shown page on screen, the typed-in one hidden with its edits", timeout: 5) {
      let c = runtime.suspensionCandidates
      return c.contains { $0.id == shown.id && $0.isVisible } && c.contains { $0.id == typed.id && !$0.isVisible && $0.hasEdits }
    }

    // Before: what each hidden page's renderers hold, and the app's processes.
    runtime.pressureMinimumHidden = 0
    let census = ProcessCensus.current()
    let candidates = await runtime.pressureCandidates(census: census, level: .budget)
    let ranked = PressureRelief.pagesToFree(candidates, excessBytes: nil)
    let top = try ctx.unwrap(ranked.first.flatMap { id in candidates.first { $0.id == id } }, "a hidden page that may be freed")
    ctx.metric("pressure.hidden_pages", Double(hidden.count), unit: "count")
    ctx.metric("pressure.candidates", Double(candidates.count), unit: "count")
    ctx.metric("pressure.top_own_renderers", Double(top.ownRenderers), unit: "count")
    ctx.metric("pressure.top_own_mb", Double(top.reclaimableBytes) / 1_048_576, unit: "MB")
    ctx.metric("pressure.own_renderers_all", Double(candidates.reduce(0) { $0 + $1.ownRenderers }), unit: "count")
    ctx.metric("pressure.own_mb_all", Double(candidates.reduce(0) { $0 + $1.reclaimableBytes }) / 1_048_576, unit: "MB")
    ctx.metric("pressure.pages_with_3_or_more_own_renderers", Double(candidates.filter { $0.ownRenderers >= 3 }.count), unit: "count")
    ctx.metric("pressure.own_renderers_per_page", samples: candidates.map { Double($0.ownRenderers) }, unit: "count")
    ctx.expect(top.ownRenderers > 0, "the top page has renderers of its own")
    ctx.expect(!candidates.contains { $0.id == typed.id || $0.id == shown.id }, "the shown and the typed-in page aren't candidates")
    ClosedWindowMemory.sample(ctx, app, "pressure.before")
    let pidsByPage = await runtime.rendererProcessIDsByPage()

    // Just over a budget: freed down to 85 % of it, the pages whose own renderers hold the most first.
    let first = await runtime.relieveMemoryPressure(.budget, census: census, budget: census.footprintBytes - 1)
    ctx.metric("pressure.budget_freed", Double(first.freed.count), unit: "count")
    ctx.metric("pressure.budget_own_renderers", Double(first.renderers), unit: "count")
    ctx.expectEqual(first.freed.first, top.id, "the page whose own renderers hold the most goes first")
    ctx.expect(shown.isLoaded && typed.isLoaded, "the shown and the typed-in page stay")
    let freedTop = try ctx.unwrap(app.library.tab(withID: top.id), "the freed page")
    ctx.expect(!freedTop.isLoaded, "the top page is freed")
    ctx.expect(freedTop.liveState.isDiscarded == runtime.keepsHistoryWhenFreeing, "freed in place exactly when the engine can")
    let freedAt = Date()
    let live = await ClosedWindowMemory.liveRendererPIDs(app)
    let own = (pidsByPage[top.id] ?? []).subtracting(live)
    var exitTimes: [Double] = []
    var running = own
    _ = await ctx.poll(timeout: 60, interval: 0.25) {
      for pid in running where !ClosedWindowMemory.isRunning(pid) {
        running.remove(pid)
        exitTimes.append(Date().timeIntervalSince(freedAt))
      }
      return running.isEmpty
    }
    if !exitTimes.isEmpty { ctx.metric("pressure.top_renderers_exit_s", samples: exitTimes, unit: "s") }
    ctx.metric("pressure.top_renderers_running", Double(running.count), unit: "count")
    // Chromium may have put another loaded page's iframe in one of them since (it reuses a site's renderer): in use.
    running.subtract(await ClosedWindowMemory.liveRendererPIDs(app))
    if !running.isEmpty, let page = app.library.tab(withID: top.id) {
      // Still running: another loaded page of its site may hold it (a worker of the site). Freeing those must let it go.
      let site = { (tab: BrowserTab) -> String? in tab.url?.host()?.split(separator: ".").suffix(2).joined(separator: ".") }
      let sameSite = (app.library.workspaces.flatMap(\.tabs) + app.library.allFavorites)
        .filter { $0.isLoaded && site($0) != nil && site($0) == site(page) }
      ctx.metric("pressure.top_stragglers_same_site_loaded_pages", Double(sameSite.count), unit: "count")
      for tab in sameSite { runtime.unload(tab) }
      _ = await ctx.poll(timeout: 60, interval: 0.5) { running.allSatisfy { !ClosedWindowMemory.isRunning($0) } }
      running = running.filter(ClosedWindowMemory.isRunning)
    }
    ctx.expect(running.isEmpty, "the freed page's renderers exited (one a loaded page of its site still used, once that page went too)",
               "\(running.count) of \(own.count) running")

    // Critical: every hidden page that may be freed.
    let critical = await runtime.relieveMemoryPressure(.critical, census: ProcessCensus.current())
    ctx.metric("pressure.critical_freed", Double(critical.freed.count), unit: "count")
    ctx.metric("pressure.critical_own_renderers", Double(critical.renderers), unit: "count")
    ctx.expect(shown.isLoaded && typed.isLoaded, "critical: the shown and the typed-in page stay")
    let remaining = hidden.filter(\.isLoaded)
    let reasons = Dictionary(uniqueKeysWithValues: runtime.suspensionCandidates.map { ($0.id, SuspensionPolicy.pressureKeepReason($0, level: .critical)) })
    ctx.expect(remaining.allSatisfy { reasons[$0.id].flatMap { $0 } != nil }, "critical: every hidden page is freed but those kept for a reason",
               "\(remaining.count) left")
    await ctx.sleep(15)  // measurement window: the app's footprint 15 s after the critical pass
    ClosedWindowMemory.sample(ctx, app, "pressure.after15")
    await ClosedWindowMemory.expectNoZombie(ctx, "pressure")

    // A freed page opened again loads again (where it was when freed in place, else at its URL).
    if let page = app.library.tab(withID: top.id), let workspace = page.workspace {
      await d.e2eSelectWorkspace(id: workspace.id.uuidString)
      app.actions.goToTab(page)
      try await ctx.waitUntil("the freed page loads again", timeout: 20) {
        page.isLoaded && runtime.browser(for: page).map { $0.view.window === w } ?? false
      }
    }
  }
}
