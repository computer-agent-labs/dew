import AppKit
import DewCore

/// Real-world scale and heavy-web-app performance (requirement: "1000+ pages open", heavy web apps).
/// Run by `scripts/run-perf.sh --realworld` (Release, real engine, no --in-process-gpu), three launches on one profile:
///   perf-rw-seed        → fresh profile: 25 workspaces / 1,131 pages (sub-pages, locked, side), public URLs
///   perf-realworld      → cold launch restoring that session; sidebar scroll/drag in the 150-page and the largest
///                         workspace; workspace switching (first visit + 100 random); command bar with 10k history;
///                         live browsers bounded by the suspension policy
///   perf-realworld-web  → 22 heavy public web apps loaded live (load/FCP/LCP), footprint per process class at 5/10/20
///                         live apps, switch latency, in-page scroll smoothness, CPU, churn + responsiveness afterwards
/// A site that fails or times out is recorded with its status and never fails the run. Only public URLs are used.
///
/// Real-profile mode (`--rw-real-profile`, `run-perf.sh --realworld --profile <dir>`): perf-realworld (and optionally
/// perf-realworld-web) run on a private per-run copy of a real profile instead of the seed. The measured workspaces are
/// picked by size (the largest active one, and the active one closest to 150 pages), expectations use the profile's
/// own counts, the command bar uses its real history (no synthetic rows), and the run is private (`E2EPrivacy`): no
/// captures, and no titles, URLs or history text in any output — only counts, sizes and timings.
final class RealWorldSuites: E2ESuiteProvider {
  /// Real-profile mode, decided at launch (test names depend on it).
  static let realProfileMode = ProcessInfo.processInfo.arguments.contains { $0 == "--rw-real-profile" || $0.hasPrefix("--rw-real-profile=") }

  /// Check actual unloaded browser handles while accounting for state that URL-only suspension cannot restore (a page
  /// freed in place keeps its history, `TabRuntime.discard`).
  @MainActor static func checkSuspension(_ ctx: E2EContext, _ app: AppState, prefix: String) async {
    let runtime = app.runtime
    let candidates = runtime.suspensionCandidates
    let now = Date()
    let eligible = Set(SuspensionPolicy.tabsToSuspend(candidates, now: now))
    let before = runtime.loadedTabCount
    let protected = candidates.filter {
      $0.isVisible || $0.isPlayingAudio || $0.inMiniWindow || $0.isCapturingMedia ||
      $0.notificationsAlwaysAllowed || $0.hasPopup || $0.hasNonRestorableState || ($0.hasHistory && !$0.keepsHistoryWhenFreed) ||
      $0.isInPictureInPicture || $0.hasActiveDownload
    }
    runtime.runSuspensionPass(now: now)
    await ctx.sleep(0.2)
    let remaining = Set(runtime.suspensionCandidates.map(\.id))
    ctx.metric("\(prefix).eligible", Double(eligible.count), unit: "count")
    ctx.metric("\(prefix).protected", Double(protected.count), unit: "count")
    ctx.metric("\(prefix).applets_or_pending", Double(before - candidates.count), unit: "count")
    ctx.expect(remaining.isDisjoint(with: eligible), "all eligible browsers unloaded")
    ctx.expect(Set(protected.map(\.id)).isSubset(of: remaining), "protected browsers retained")
    ctx.expect(runtime.loadedTabCount <= before - eligible.count, "live browsers bounded by eligible unloads and protected state")
  }

  /// The workspaces the scale test measures, by metric tag: synthetic → the seeded "RW 02 150 pages" / "RW 01 Largest";
  /// real profile → the active workspace closest to 150 pages and the largest one (by page count; never by title).
  @MainActor static func measuredWorkspaces(_ d: any E2EShellDriving) -> [(tag: String, ws: E2EWorkspaceSnapshot)] {
    let all = d.e2eWorkspaces()
    guard realProfileMode else {
      return [("ws150", ws150), ("wsLargest", largest)].compactMap { tag, title in all.first { $0.title == title }.map { (tag, $0) } }
    }
    let regular = all.filter { !$0.isSpecial }
    guard let big = regular.max(by: { $0.tabs.count < $1.tabs.count }) else { return [] }
    let near150 = regular.filter { $0.id != big.id }.min { abs($0.tabs.count - 150) < abs($1.tabs.count - 150) }
    return [near150.map { ("ws150", $0) }, ("wsLargest", big)].compactMap { $0 }
  }

  /// The workspaces the scale phase restores and switches between.
  @MainActor static func scaleWorkspaces(_ d: any E2EShellDriving) -> [E2EWorkspaceSnapshot] {
    realProfileMode ? d.e2eWorkspaces().filter { !$0.isSpecial } : d.e2eWorkspaces().filter { $0.title.hasPrefix("RW ") }
  }

  struct SeedCounts { var tabs = 0, sub = 0, locked = 0, side = 0 }

  /// The scale profile's pages in `ws` (`perf-rw-seed`; the Workspaces sheet's speed test seeds its own sizes with it):
  /// `size` pages made by `page(i)`, every fourth a subpage of the page before it, of the others every 17th from the 5th
  /// locked, every 23rd from the 7th in Side. Returns its first unlocked Main page.
  @MainActor static func seedPages(_ app: AppState, in ws: Workspace, size: Int, counts: inout SeedCounts,
                                   page: (Int) -> (url: URL, title: String)) -> BrowserTab? {
    var lastTop: BrowserTab?
    var firstNormal: BrowserTab?
    for i in 0..<size {
      let (url, title) = page(i)
      let parent = (i % 4 == 3) ? lastTop : nil
      guard let t = app.actions.createTab(in: ws, url: url, switchToTab: false, parent: parent, placement: parent == nil ? .end : .nextToOpener,
                                          title: title) else { continue }
      counts.tabs += 1
      if parent != nil { counts.sub += 1; continue }
      if i % 17 == 5 { app.actions.toggleLock(t, notify: false); counts.locked += 1 }
      else if i % 23 == 7 { app.actions.toggleTabInSideView(t, userInitiated: false); counts.side += 1; continue }
      lastTop = t
      if firstNormal == nil, !t.locked { firstNormal = t }
    }
    return firstNormal
  }

  /// Real-profile mode: the profile's shape (counts only) → rw.* metrics, logged as one line of numbers.
  @MainActor static func recordRealProfileShape(_ ctx: E2EContext, _ app: AppState) async {
    let library = app.library
    let active = library.workspaces.filter { !$0.isSpecial }
    let all = library.workspaces + library.archivedWorkspaces
    let tabs = all.flatMap(\.tabs)
    let sizes = active.map(\.tabs.count).sorted(by: >)
    let items = (try? await app.history.itemCount()) ?? -1
    let visits = (try? await app.history.visitCount()) ?? -1
    let activePages = active.reduce(0) { $0 + $1.tabs.count }
    let archivedPages = library.archivedWorkspaces.reduce(0) { $0 + $1.tabs.count }
    var shape: [(String, Int)] = []
    shape.append(("rw.real_profile", 1))
    shape.append(("rw.workspaces", active.count))
    shape.append(("rw.special_workspaces", library.workspaces.count - active.count))
    shape.append(("rw.archived_workspaces", library.archivedWorkspaces.count))
    shape.append(("rw.pages", activePages))
    shape.append(("rw.archived_pages", archivedPages))
    shape.append(("rw.pages_total", tabs.count))
    shape.append(("rw.subpages", tabs.filter { $0.parent != nil }.count))
    shape.append(("rw.locked", tabs.filter { $0.locked }.count))
    shape.append(("rw.side", tabs.filter { $0.displayInSideView }.count))
    shape.append(("rw.history_items", items))
    shape.append(("rw.history_visits", visits))
    for (rank, size) in sizes.prefix(5).enumerated() { shape.append(("rw.ws_size_rank\(rank + 1)", size)) }
    for (name, value) in shape { ctx.metric(name, Double(value), unit: "count") }
    ctx.log("real profile shape: " + shape.map { "\($0.0.replacingOccurrences(of: "rw.", with: "")) \($0.1)" }.joined(separator: ", "))
  }

  /// Popular sites for the scale profile (lazily restored: only each workspace's active page loads when visited).
  static let scaleSites: [String] = [
    "https://github.com/pulls", "https://github.com/notifications", "https://github.com/apple/swift/issues",
    "https://github.com/chromium/chromium", "https://mail.google.com/mail/u/0/#inbox", "https://calendar.google.com/calendar/r/week",
    "https://drive.google.com/drive/my-drive", "https://docs.google.com/document/u/0/", "https://www.notion.so/",
    "https://linear.app/", "https://www.figma.com/files/recents-and-sharing", "https://slack.com/",
    "https://discord.com/", "https://www.youtube.com/feed/subscriptions", "https://news.ycombinator.com/",
    "https://www.reddit.com/r/swift/", "https://stackoverflow.com/questions/tagged/swiftui", "https://developer.apple.com/documentation/swiftui",
    "https://developer.mozilla.org/en-US/docs/Web/API", "https://en.wikipedia.org/wiki/Special:Random", "https://www.nytimes.com/section/technology",
    "https://www.theverge.com/tech", "https://arstechnica.com/", "https://x.com/home", "https://www.linkedin.com/feed/",
    "https://www.amazon.com/gp/css/order-history", "https://www.airbnb.com/trips", "https://www.booking.com/", "https://maps.google.com/",
    "https://www.spotify.com/", "https://www.netflix.com/browse", "https://vercel.com/dashboard",
    "https://console.aws.amazon.com/", "https://console.cloud.google.com/", "https://dashboard.stripe.com/", "https://app.hubspot.com/",
    "https://trello.com/", "https://www.atlassian.com/software/jira", "https://www.dropbox.com/home", "https://www.canva.com/",
    "https://chatgpt.com/", "https://claude.ai/", "https://www.producthunt.com/", "https://medium.com/", "https://substack.com/inbox",
    "https://www.coursera.org/", "https://www.duolingo.com/learn", "https://www.bbc.com/news", "https://www.cnn.com/", "https://www.espn.com/",
    "https://www.imdb.com/", "https://www.zillow.com/", "https://www.etsy.com/", "https://www.ebay.com/", "https://www.walmart.com/",
    "https://www.target.com/", "https://www.wsj.com/", "https://www.bloomberg.com/", "https://www.ft.com/", "https://www.economist.com/",
    "https://www.nature.com/", "https://arxiv.org/list/cs.AI/recent", "https://scholar.google.com/", "https://www.kaggle.com/",
    "https://colab.research.google.com/", "https://huggingface.co/models", "https://pypi.org/", "https://www.npmjs.com/",
    "https://crates.io/", "https://pkg.go.dev/", "https://hub.docker.com/", "https://www.postgresql.org/docs/", "https://redis.io/docs/",
    "https://kubernetes.io/docs/home/", "https://www.terraform.io/", "https://grafana.com/", "https://sentry.io/", "https://www.datadoghq.com/",
    "https://www.twitch.tv/", "https://www.instagram.com/", "https://www.facebook.com/", "https://www.pinterest.com/",
    "https://www.quora.com/", "https://www.goodreads.com/", "https://www.apple.com/", "https://www.microsoft.com/", "https://www.google.com/search?q=dew+browser",
    "https://translate.google.com/", "https://photos.google.com/", "https://keep.google.com/", "https://www.icloud.com/", "https://outlook.office.com/mail/",
    "https://www.loom.com/", "https://miro.com/", "https://www.airtable.com/", "https://coda.io/", "https://asana.com/", "https://monday.com/",
    "https://clickup.com/", "https://www.intercom.com/", "https://www.zendesk.com/", "https://www.salesforce.com/", "https://www.shopify.com/",
    "https://wordpress.com/", "https://www.squarespace.com/",
  ]

  /// Heavy public web apps (no login), in load order. The first 5/10/20 that display are the footprint checkpoints.
  static let heavyApps: [(name: String, url: String)] = [
    ("youtube-watch", "https://www.youtube.com/watch?v=aqz-KE-bpKQ&mute=1"),
    ("google-maps", "https://www.google.com/maps/@37.7749,-122.4194,12z"),
    ("google-earth", "https://earth.google.com/web/"),
    ("vscode-dev", "https://vscode.dev/"),
    ("photopea", "https://www.photopea.com/"),
    ("excalidraw", "https://excalidraw.com/"),
    ("tldraw", "https://www.tldraw.com/"),
    ("figma-community", "https://www.figma.com/community"),
    ("github-large-pr", "https://github.com/microsoft/TypeScript/pull/51387/files"),
    ("github-large-file", "https://github.com/torvalds/linux/blob/master/MAINTAINERS"),
    ("notion-public", "https://notion.notion.site/Notion-Official-83715d7703ee4b8699b5e659a4712dd8"),
    ("google-sheet-public", "https://docs.google.com/spreadsheets/d/1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms/edit"),
    ("reddit", "https://www.reddit.com/r/programming/"),
    ("nytimes", "https://www.nytimes.com/"),
    ("cnn", "https://www.cnn.com/"),
    ("wikipedia-large", "https://en.wikipedia.org/wiki/United_States"),
    ("twitch", "https://www.twitch.tv/directory"),
    ("stackblitz", "https://stackblitz.com/edit/vitejs-vite"),
    ("codesandbox", "https://codesandbox.io/p/sandbox/react-new"),
    ("threejs-heavy", "https://threejs.org/examples/webgl_animation_skinning_morph.html"),
    ("bbc-news", "https://www.bbc.com/news"),
    ("amazon", "https://www.amazon.com/"),
  ]

  /// 25 workspaces, 1,130 seeded pages (+1 restore page in the largest). The largest (300) and the 150-page one are measured.
  static let workspaceSizes = [300, 150, 80, 60, 50, 50, 40, 40, 40, 30, 30, 30, 30, 25, 25, 25, 20, 20, 20, 15, 15, 10, 10, 10, 5]
  static let largest = "RW 01 Largest"
  static let ws150 = "RW 02 150 pages"
  static let restoreURL = "https://en.wikipedia.org/wiki/Web_browser"
  /// The launch footprint is sampled again this long after the first paint (rw.launch_settled.*).
  static let settledDelay: TimeInterval = 15
  /// Above the engine's own DevTools timeout (20 s), so a stuck evaluation is logged by the engine first.
  static let evaluateTimeout: TimeInterval = 25

  /// Evaluates `expression`; if it fails or times out, copies the engine log (Chromium/dew-engine.log, which records
  /// "DevTools Runtime.evaluate timed out" after 20 s) into this test's artifacts as engine-log-<label>.log.
  static func evaluateKeepingEngineLog(_ ctx: E2EContext, _ b: any BrowserHandle, _ expression: String, label: String) async -> JSONValue {
    let t0 = e2eNowNs()
    do {
      return try await ctx.js(b, expression, timeout: evaluateTimeout)
    } catch {
      let ms = Double(e2eNowNs() - t0) / 1e6
      let log = ctx.runner.options.dataDirectory.appendingPathComponent("Chromium/dew-engine.log")
      let name = "engine-log-\(E2EContext.slug(label)).log"
      if let data = try? Data(contentsOf: log), let url = ctx.attach(data, name: name) {
        ctx.log("\(label): JS evaluation failed after \(Int(ms)) ms (\(error)); engine log kept: \(url.path)")
      } else {
        ctx.log("\(label): JS evaluation failed after \(Int(ms)) ms (\(error)); engine log not found at \(log.path)")
      }
      return .null
    }
  }

  override func suites() -> [E2ESuite] { [seed(), scale(), web()] }

  // MARK: - Seed

  private func seed() -> E2ESuite {
    E2ESuite("perf-rw-seed", explicitOnly: true) { s in
      s.summary = "Scale profile: 25 workspaces, 1,131 pages (sub-pages, locked, side), public URLs, persisted."
      s.test("seed 25 workspaces / 1,131 pages", timeout: 600, requires: [.shellDriver]) { ctx in
        guard let d = E2EDrivers.shell, let app = (d as? E2EShellAdapter)?.app else { try ctx.skip("needs the AppState shell adapter") }
        await d.e2eWaitUntilReady()
        var counts = RealWorldSuites.SeedCounts()
        var siteIndex = 0
        var restore: (Workspace, BrowserTab)?
        let (_, ms) = await ctx.measure("rw.seed_build_ms", record: false) {
          for (w, size) in RealWorldSuites.workspaceSizes.enumerated() {
            let title = w == 0 ? RealWorldSuites.largest : (w == 1 ? RealWorldSuites.ws150 : String(format: "RW %02d", w + 1))
            let ws = app.actions.createWorkspace(title: title, icon: ["star", "folder", "briefcase", "book", "globe"][w % 5], goTo: false)
            let firstNormal = RealWorldSuites.seedPages(app, in: ws, size: size, counts: &counts) { _ in
              let base = RealWorldSuites.scaleSites[siteIndex % RealWorldSuites.scaleSites.count]
              siteIndex += 1
              let url = URL(string: base.contains("#") || base.contains("?") ? base : "\(base)?ref=rw\(siteIndex)")!
              return (url, url.host ?? "")
            }
            if w == 0, let t = app.actions.createTab(in: ws, url: URL(string: RealWorldSuites.restoreURL)!, switchToTab: false, placement: .end) {
              counts.tabs += 1
              restore = (ws, t)
            } else if let t = firstNormal {
              // Each workspace remembers an active page (loaded when the workspace is first visited).
              app.actions.goToWorkspace(ws, userInitiated: false)
              app.actions.goToTab(t, userInitiated: false)
            }
          }
          if let (ws, t) = restore {
            app.actions.goToWorkspace(ws, userInitiated: false)
            app.actions.goToTab(t, userInitiated: false)
          }
        }
        ctx.metric("rw.seed_build", ms)
        await ctx.sleep(1)
        await d.e2eFlushPersistence()
        let disk = await d.e2eReloadPersistedWorkspaces() ?? []
        let persistedTabs = disk.filter { $0.title.hasPrefix("RW ") }.reduce(0) { $0 + $1.tabs.count }
        ctx.metric("rw.workspaces", Double(d.e2eWorkspaces().filter { $0.title.hasPrefix("RW ") }.count), unit: "count")
        ctx.metric("rw.pages", Double(counts.tabs), unit: "count")
        ctx.metric("rw.subpages", Double(counts.sub), unit: "count")
        ctx.metric("rw.locked", Double(counts.locked), unit: "count")
        ctx.metric("rw.side", Double(counts.side), unit: "count")
        ctx.metric("rw.persisted_pages", Double(persistedTabs), unit: "count")
        ctx.expect(persistedTabs >= 1100, "≥1,100 pages persisted", "\(persistedTabs)")
        ctx.expect(disk.first { $0.title == RealWorldSuites.largest }?.primaryTabID == restore?.1.id.uuidString, "restore page is the persisted active page")
        ctx.checkTree(d, "after seeding")
      }
    }
  }

  // MARK: - Scale

  private func scale() -> E2ESuite {
    E2ESuite("perf-realworld", explicitOnly: true) { s in
      let real = RealWorldSuites.realProfileMode
      s.summary = real
        ? "Real profile (private copy): cold launch with restore; sidebar in the largest and the ~150-page workspace; first visit + 100 workspace switches; command bar with the real history; suspension bound."
        : "Cold launch restoring 25 workspaces / 1,131 pages; sidebar at 150 and 301 pages; 100 workspace switches; command bar; suspension bound."
      let shell: Set<E2ERequirement> = [.shellDriver, .foreground]

      s.test(real ? "launch: restore the real profile → window key → first page painted" : "launch: restore 1,131 pages → window key → first page painted",
             timeout: 180, requires: [.shellDriver]) { ctx in
        guard let d = E2EDrivers.shell else { try ctx.skip("no shell") }
        await d.e2eWaitUntilReady()
        _ = await ctx.poll(timeout: 20) { ctx.runner.timeline.marks["firstPageDisplayed"] != nil }
        let rel = ctx.runner.timeline.relative()
        for key in ["appStateReady", "didFinishLaunching", "firstWindowKey", "firstPageDisplayed"] { if let v = rel[key] { ctx.metric("rw.launch.process_to_\(key)", v) } }
        let processStart = ctx.runner.timeline.processStart
        let t0 = ctx.runner.options.passthroughSwitches["e2e-launch-t0"].flatMap({ $0 }).flatMap(Double.init)
        if let t0 { ctx.metric("rw.launch.open_to_process_start", processStart * 1000 - t0) }
        let pages = RealWorldSuites.scaleWorkspaces(d).reduce(0) { $0 + $1.tabs.count }
        ctx.metric("rw.launch.restored_pages", Double(pages), unit: "count")
        if !real { ctx.expect(pages >= 1100, "≥1,100 pages restored", "\(pages)") }   // else checked against the database below
        var fcpEpochMs = 0.0
        if real, let id = d.e2eActiveTabID(), d.e2eBrowser(tabID: id) == nil {
          ctx.log("the restored active page has no browser (a new page): no first contentful paint to measure")
        }
        if let id = d.e2eActiveTabID(), let b = d.e2eBrowser(tabID: id) {
          let fcpJS = "(function(){const e=performance.getEntriesByName('first-contentful-paint')[0]; return e ? performance.timeOrigin + e.startTime : 0})()"
          var epoch = 0.0
          _ = await ctx.poll(timeout: 30, interval: 0.1) { epoch = (try? await ctx.js(b, fcpJS, timeout: 3))?.double ?? 0; return epoch > 0 }
          fcpEpochMs = epoch
          if epoch > 0 {
            ctx.metric("rw.launch.process_to_first_contentful_paint", epoch - processStart * 1000)
            if let t0 { ctx.metric("rw.launch.open_to_first_contentful_paint", epoch - t0) }
          } else { ctx.log("restored page did not paint within 30 s (network?)") }
          if !real { ctx.log("restored page: \(b.state.url?.host() ?? "?")") }
        }
        ctx.metric("rw.launch.live_browsers", Double(d.e2eLiveBrowserCount() ?? -1), unit: "count")
        // t≈0 sample (right after the first paint): keeps the historical rw.launch.* names.
        let snap = E2EProcess.snapshot()
        ctx.metric("rw.launch.footprint_mb", Double(snap.footprintBytes) / 1_048_576, unit: "MB")
        ctx.recordFootprintByClass(snap, prefix: "rw.launch")
        // Settled sample ≥ 15 s after the first paint (the GPU process peaks for 1–2 s after the first frame and
        // settles within 10–15 s) → rw.launch_settled.*.
        let firstPaint = max(ctx.runner.timeline.marks["firstPageDisplayed"] ?? 0, fcpEpochMs / 1000)
        let reference = firstPaint > 0 ? firstPaint : Date().timeIntervalSince1970
        let wait = reference + RealWorldSuites.settledDelay - Date().timeIntervalSince1970
        if wait > 0 { await ctx.sleep(wait) }
        let settled = E2EProcess.snapshot()
        ctx.metric("rw.launch_settled.seconds_after_first_paint", Date().timeIntervalSince1970 - reference, unit: "s")
        ctx.metric("rw.launch_settled.footprint_mb", Double(settled.footprintBytes) / 1_048_576, unit: "MB")
        ctx.recordFootprintByClass(settled, prefix: "rw.launch_settled")
        ctx.metric("rw.launch_settled.live_browsers", Double(d.e2eLiveBrowserCount() ?? -1), unit: "count")
        let gpu0 = snap.footprintByClass()["gpu"]?.mb ?? -1, gpu1 = settled.footprintByClass()["gpu"]?.mb ?? -1
        ctx.log("launch footprint: t≈0 \(Int(Double(snap.footprintBytes) / 1_048_576)) MB (gpu \(Int(gpu0))) → +\(Int(Date().timeIntervalSince1970 - reference)) s \(Int(Double(settled.footprintBytes) / 1_048_576)) MB (gpu \(Int(gpu1)))")
        if real, let app = (d as? E2EShellAdapter)?.app {
          // After the launch samples: the profile's shape, and every persisted page restored (the copy's own counts).
          await RealWorldSuites.recordRealProfileShape(ctx, app)
          let disk = await d.e2eReloadPersistedWorkspaces() ?? []
          let persisted = disk.filter { !$0.isSpecial }.reduce(0) { $0 + $1.tabs.count }
          ctx.metric("rw.persisted_pages", Double(persisted), unit: "count")
          ctx.expect(persisted > 0 && pages == persisted, "every persisted page restored", "restored \(pages) of \(persisted)")
          ctx.checkTree(d, "after restoring the real profile")
        }
      }

      s.test(real ? "sidebar at scale: ~150-page and largest real workspace — scroll + drag frame times, invariants"
                   : "sidebar at scale: 150-page and largest workspace — scroll + drag frame times, invariants", timeout: 600, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let measured = RealWorldSuites.measuredWorkspaces(d)
        if measured.count < 2 { ctx.log("measured workspaces found: \(measured.map(\.tag))") }
        // Real-profile mode: the drags reorder pages in the private copy only (deleted after the run); conservation
        // and the tree invariants are checked after every drag / workspace, as in the synthetic run.
        for (tag, ws) in measured {
          ctx.metric("rw.\(tag).pages", Double(ws.tabs.count), unit: "count")
          await d.e2eSelectWorkspace(id: ws.id)
          try await ctx.waitUntil("\(tag) workspace current", timeout: 5) { d.e2eCurrentWorkspaceID() == ws.id }
          await E2EInput.settle(0.8)
          ctx.metric("rw.\(tag).rendered_rows", Double(d.e2eTreeContext().renderedTabRows?.count ?? -1), unit: "count")
          let scroll = try ctx.unwrap(d.e2eSidebarScrollView(), "sidebar scroll view")
          let at = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
          let timer = E2EFrameTimer()
          timer.start(on: w.contentView!)
          for _ in 0..<2 {
            await E2EInput.smoothScroll(dy: -9000, at: at, in: w, duration: 1.5)
            await E2EInput.smoothScroll(dy: 9000, at: at, in: w, duration: 1.5)
          }
          timer.stop()
          timer.record(into: ctx, prefix: "rw.\(tag).scroll")
          var rng = SeededRandom(seed: UInt64(ws.tabs.count))
          let dragTimer = E2EFrameTimer()
          dragTimer.start(on: w.contentView!)
          var done = 0
          for _ in 0..<12 {
            // Pages with a sidebar row (sub-pages of a collapsed page have none — real profiles have collapsed pages).
            let rendered = Set(d.e2eTreeContext().renderedTabRows ?? [])
            let tabs = d.e2eWorkspaces().first { $0.id == ws.id }?.tabs.filter { $0.area == .main && (rendered.isEmpty || rendered.contains($0.id)) } ?? []
            guard tabs.count > 2 else { break }
            let src = tabs[Int(rng.next() % UInt64(tabs.count))]
            await d.e2eRevealTab(id: src.id)
            let visible = tabs.filter { $0.id != src.id && $0.parentID != src.id && d.e2eSidebarRowFrame(tabID: $0.id) != nil }
            guard !visible.isEmpty else { continue }
            let dst = visible[Int(rng.next() % UInt64(visible.count))]
            let before = d.e2eWorkspaces()
            if (try? await ctx.drag(d, w, src.id, onto: dst.id, above: rng.next() % 2 == 0, indent: false, duration: 0.3, quiet: true)) != nil {
              done += 1
              let p = E2ETabInvariants.conservation(before: before, after: d.e2eWorkspaces())
              ctx.expect(p.isEmpty, "\(tag) drag: no page lost or duplicated", p.joined(separator: "; "))
            }
          }
          dragTimer.stop()
          dragTimer.record(into: ctx, prefix: "rw.\(tag).drag")
          ctx.metric("rw.\(tag).drags", Double(done), unit: "count")
          ctx.checkTree(d, "after drags in the \(tag) workspace")
        }
      }

      s.test("workspace switching at scale: first visit of every workspace + 100 random switches", timeout: 900, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        let spaces = RealWorldSuites.scaleWorkspaces(d)
        if real {
          try ctx.require(spaces.count >= 2, "at least 2 active workspaces", "\(spaces.count)")
          ctx.metric("rw.switch_workspaces", Double(spaces.count), unit: "count")
        } else {
          try ctx.require(spaces.count >= 25, "25 scale workspaces present", "\(spaces.count)")
        }
        var first: [Double] = [], warm: [Double] = []
        var viaTile = 0, viaAction = 0, misclicks = 0, maxLive = 0
        let content = w.contentView!.bounds
        let adapter = d as? E2EShellAdapter
        var scrolledIntoView = 0
        /// Like a user: a tile outside the visible part of the scrolling workspace column (27 tiles don't fit) is
        /// scrolled into view with the wheel before it is clicked. (Clicking its laid-out frame — inside the window but
        /// clipped, under the pinned tiles — was counted as a misclick.)
        @MainActor func revealTile(_ ws: E2EWorkspaceSnapshot) async {
          scrolledIntoView += await ctx.revealInWorkspaceColumn(d, w) { d.e2eWorkspaceTileFrame(workspaceID: ws.id) }.steps
        }
        var hiddenInWindow = 0
        @MainActor func switchTo(_ ws: E2EWorkspaceSnapshot) async -> Double? {
          // Evidence for the old misclicks: the laid-out tile centre is inside the window, but the tile isn't
          // (fully) in the visible part of the column.
          if let full = d.e2eWorkspaceTileFrame(workspaceID: ws.id), let viewport = adapter?.e2eWorkspaceListViewport(),
             content.insetBy(dx: 2, dy: 2).contains(NSPoint(x: full.midX, y: full.midY)), !viewport.contains(NSPoint(x: full.midX, y: full.midY)) {
            hiddenInWindow += 1
            if hiddenInWindow <= 3 {
              let p = NSPoint(x: full.midX, y: full.midY)
              let hit = w.contentView?.superview?.hitTest(p).map { String(NSStringFromClass(type(of: $0)).prefix(50)) } ?? "nil"
              let label = real ? "#\(ws.index + 1)" : ws.title
              ctx.log("tile \(label) centre \(p) outside the column's visible part \(viewport) (would hit \(hit)); scrolling it into view")
            }
          }
          await revealTile(ws)
          let t0 = e2eNowNs()
          var clicked = false
          let tileFrame = adapter.map { $0.e2eVisibleWorkspaceTileFrame(workspaceID: ws.id) } ?? d.e2eWorkspaceTileFrame(workspaceID: ws.id)
          if let tile = tileFrame, content.insetBy(dx: 2, dy: 2).contains(NSPoint(x: tile.midX, y: tile.midY)) {
            await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w, holdFor: 0.02)
            clicked = await ctx.poll(timeout: 1.5, interval: 0.002) { d.e2eCurrentWorkspaceID() == ws.id }
            if clicked { viaTile += 1 } else { misclicks += 1 }
          }
          let start = clicked ? t0 : e2eNowNs()
          if !clicked { await d.e2eSelectWorkspace(id: ws.id); viaAction += 1 }
          let ok = await ctx.poll(timeout: 10, interval: 0.002) {
            guard d.e2eCurrentWorkspaceID() == ws.id else { return false }
            guard let active = d.e2eActiveTabID() else { return true }
            return ctx.isDisplayed(d, w, active)
          }
          maxLive = max(maxLive, d.e2eLiveBrowserCount() ?? 0)
          return ok ? Double(e2eNowNs() - start) / 1e6 : nil
        }
        for ws in spaces where ws.id != d.e2eCurrentWorkspaceID() { if let ms = await switchTo(ws) { first.append(ms) } }
        var rng = SeededRandom(seed: 0x5A5A)
        var attempts = 0
        while warm.count < 100 && attempts < 140 {
          attempts += 1
          let ws = spaces[Int(rng.next() % UInt64(spaces.count))]
          guard ws.id != d.e2eCurrentWorkspaceID() else { continue }
          if let ms = await switchTo(ws) { warm.append(ms) }
        }
        ctx.metric("rw.workspace_switch_first_visit", samples: first, keepSamples: false)
        ctx.metric("rw.workspace_switch", samples: warm, keepSamples: false)
        ctx.metric("rw.workspace_switch_via_tile_click", Double(viaTile), unit: "count")
        ctx.metric("rw.workspace_switch_via_action", Double(viaAction), unit: "count")
        ctx.metric("rw.workspace_switch_tile_misclicks", Double(misclicks), unit: "count")
        ctx.metric("rw.workspace_tile_scrolls", Double(scrolledIntoView), unit: "count")
        ctx.metric("rw.workspace_tiles_clipped_in_window", Double(hiddenInWindow), unit: "count")
        ctx.metric("rw.live_browsers_max_during_switching", Double(maxLive), unit: "count")
        ctx.expect(warm.count >= 95, "≥95 of 100 workspace switches displayed", "\(warm.count)")
        // Protected pages and applets may legitimately exceed the ten recent unprotected pages.
        let before = d.e2eLiveBrowserCount() ?? -1
        if let app = (d as? E2EShellAdapter)?.app {
          await Self.checkSuspension(ctx, app, prefix: "rw.suspension")
        }
        await ctx.sleep(2)
        let after = d.e2eLiveBrowserCount() ?? -1
        ctx.metric("rw.live_browsers_before_suspension_pass", Double(before), unit: "count")
        ctx.metric("rw.live_browsers_after_suspension_pass", Double(after), unit: "count")
        let snap = E2EProcess.snapshot()
        ctx.metric("rw.after_switching.footprint_mb", Double(snap.footprintBytes) / 1_048_576, unit: "MB")
        ctx.recordFootprintByClass(snap, prefix: "rw.after_switching")
      }

      s.test(real ? "command bar: keystroke → results with the real profile's open pages and history"
                   : "command bar: keystroke → results with 1,131 open pages + 10k history rows", timeout: 300, requires: shell.union([.commandDriver])) { ctx in
        let (d, w) = try await ctx.shell()
        let c = E2EDrivers.commands!
        if real, let app = (d as? E2EShellAdapter)?.app {
          // The profile's own history (no synthetic rows): measured once the search index has loaded it.
          let loaded = await ctx.poll(timeout: 60, interval: 0.1) { app.historyIndex.isLoaded }
          ctx.expect(loaded, "history index loaded")
          ctx.metric("rw.commandbar.history_entries", Double(app.historyIndex.entries.count), unit: "count")
          ctx.metric("rw.commandbar.open_pages", Double(RealWorldSuites.scaleWorkspaces(d).reduce(0) { $0 + $1.tabs.count }), unit: "count")
        } else {
          await c.e2eSeedHistory(count: 10_000)
        }
        // Space must reach Dew, not the page. A click in the middle of the current page put the caret into it when
        // that page had an editable area there (real profiles), and Space then typed into the page: the window's
        // chrome takes the keyboard focus instead, before every Space (closing the bar hands focus back to the page).
        // A profile with single-key shortcuts turned off gets them on for this test (restored after).
        let commandSettings = E2ECommandDriver.system?.env.settings
        let savedCommandSettings = commandSettings?.settings
        if let commandSettings, !commandSettings.settings.enableSingleKeyShortcuts {
          ctx.log("single-key shortcuts are off in this profile: on for the test")
          commandSettings.settings.enableSingleKeyShortcuts = true
        }
        defer { if let commandSettings, let savedCommandSettings, commandSettings.settings != savedCommandSettings { commandSettings.settings = savedCommandSettings } }
        var open: [Double] = []
        var ms: [Double] = []
        for word in ["github pull", "notion docs", "wikipedia"] {
          w.makeFirstResponder(nil)
          await E2EInput.settle(0.05)
          let t0 = e2eNowNs()
          await E2EInput.press(.space, in: w)
          if await ctx.poll(timeout: 3, interval: 0.001, { c.e2eIsCommandBarOpen }) { open.append(Double(e2eNowNs() - t0) / 1e6) } else { continue }
          for ch in word {
            guard let key = E2EInput.Key.character(ch) else { continue }
            let v0 = c.e2eCommandBarResultsVersion, t1 = e2eNowNs()
            if let e = E2EInput.keyEvent(.keyDown, key: key, modifiers: [], in: w) { E2EInput.dispatch(e) }
            if await ctx.poll(timeout: 2, interval: 0.001, { c.e2eCommandBarResultsVersion > v0 }) { ms.append(Double(e2eNowNs() - t1) / 1e6) }
            if let e = E2EInput.keyEvent(.keyUp, key: key, modifiers: [], in: w) { E2EInput.dispatch(e) }
            await E2EInput.settle(0.05)
          }
          await E2EInput.press(.escape, in: w)
          _ = await ctx.poll(timeout: 2) { !c.e2eIsCommandBarOpen }
        }
        ctx.metric("rw.commandbar.open", samples: open)
        ctx.metric("rw.commandbar.keystroke_to_results", samples: ms, keepSamples: false)
        ctx.expect(ms.count >= 20, "command bar answered keystrokes", "\(ms.count)")
      }

      // ⌘T with a letter queued right behind it (what a busy app sees), from the shown page: when the bar's field had the
      // keyboard, when that letter was in it, when the run loop first reached a Core Animation commit point with the card
      // laid out, all from the key's event time; then ⌘T alone: the empty card's commit point, and when the card's region
      // of the window first showed it as the window server has it ("on_screen", captures from a background thread).
      // Three variants, alternating: the field focusing itself on SwiftUI's next pass ("layout_later"), ⌘T's handler
      // laying the card out and focusing its field ("layout_now"), both hiding the page left behind in the handler; and
      // layout_now with that hide after the window's first commit ("hide_after"); the safety net's holding and Modern's
      // reserved ⌘T stay on in all. Last, a frame strip of ⌘T in layout_now and hide_after (Traditional; not in private
      // runs).
      s.test(real ? "command bar: ⌘T → field has the keyboard → first letter → commit point, with the real profile"
                   : "command bar: ⌘T → field has the keyboard → first letter → commit point, 1,131 open pages", timeout: 300,
             requires: shell.union([.commandDriver])) { ctx in
        let (d, w) = try await ctx.shell()
        let c = E2EDrivers.commands!
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let current = d.e2eWorkspaces().first { $0.id == d.e2eCurrentWorkspaceID() }
        let page = try ctx.unwrap(current?.primaryTabID ?? current?.tabs.first?.id, "the shown page")
        let savedMode = system.env.settings.settings.shortcutMappingMode
        defer {
          system.env.setMappingMode(savedMode)
          system.monitor.focusesCommandBarInHandler = true
          AppState.defersEngineUntilCommitted = true
        }
        func ms(_ from: TimeInterval, _ to: TimeInterval?) -> Double? { to.map { ($0 - from) * 1000 } }
        @MainActor func setVariant(_ variant: String) {
          system.monitor.focusesCommandBarInHandler = variant != "layout_later"
          AppState.defersEngineUntilCommitted = variant == "hide_after"
        }
        // The card's region: the field's row and the results below it, from an opening ahead of the rounds.
        await d.e2eSelectTab(id: page)
        _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, page) }
        await E2EInput.press("t", modifiers: .command, in: w)
        _ = await ctx.poll(timeout: 3) { CommandBarFieldRegistry.field?.window === w && c.e2eIsCommandBarOpen }
        let fieldRect = try ctx.unwrap(CommandBarFieldRegistry.field.map { $0.convert($0.bounds, to: nil) }, "the bar's field")
        // The field's row and the first rows under it: inside the card.
        let cardBottom = max(0, fieldRect.minY - 40)
        let cardRegion = NSRect(x: fieldRect.minX, y: cardBottom, width: fieldRect.width, height: fieldRect.maxY - cardBottom)
        if !E2ECapture.isAvailable { ctx.log("no window captures: on_screen isn't measured") }
        await E2EInput.press(.escape, in: w)
        _ = await ctx.poll(timeout: 2) { !c.e2eIsCommandBarOpen }
        for mapping in [ShortcutMappingMode.traditional, .modern] {
          system.env.setMappingMode(mapping)
          var samples: [String: [Double]] = [:]
          var notDirect = 0, failed: [String] = []
          var sampleIntervals: [Double] = []
          for round in 0..<18 {
            let mode = ["layout_later", "layout_now", "hide_after"][round % 3]
            setVariant(mode)
            let inHandler = mode != "layout_later"
            await d.e2eSelectTab(id: page)
            _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, page) }
            await ctx.sleep(0.4)
            for event in CommandTrackSuites.keyEvents("t", modifiers: .command, in: w) + CommandTrackSuites.keyEvents("h", in: w) {
              E2EInput.dispatch(event)
            }
            let done = await ctx.poll(timeout: 3, interval: 0.005) {
              guard let o = system.monitor.lastCommandBarOpening, o.session == system.env.modals.modalID else { return false }
              return o.focused != nil && o.firstEdit != nil && o.commitPoint != nil && c.e2eCommandBarText == "h"
            }
            if done, let o = system.monitor.lastCommandBarOpening {
              for (name, value) in [("focus", ms(o.keyTimestamp, o.focused)), ("first_letter", ms(o.keyTimestamp, o.firstEdit)),
                                    ("commit_point", ms(o.keyTimestamp, o.commitPoint)),
                                    ("handler", ms(o.handlerStarted, o.handlerReturned))] {
                if let value { samples["\(mode).\(name)", default: []].append(value) }
              }
              if inHandler, !o.focusedInHandler || o.heldForField > 0 { notDirect += 1 }
            } else {
              failed.append("\(mode) round \(round): bar has \"\(c.e2eCommandBarText)\"")
            }
            await E2EInput.press(.escape, in: w)
            _ = await ctx.poll(timeout: 2) { !c.e2eIsCommandBarOpen }

            // ⌘T alone: how soon the empty card reaches a commit point, and the screen.
            await d.e2eSelectTab(id: page)
            _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, page) }
            await ctx.sleep(0.4)
            let sampler = E2EScreenSampler(window: w, rect: cardRegion)
            await ctx.sleep(0.05)
            for event in CommandTrackSuites.keyEvents("t", modifiers: .command, in: w) { E2EInput.dispatch(event) }
            let alone = await ctx.poll(timeout: 3, interval: 0.005) {
              guard let o = system.monitor.lastCommandBarOpening, o.session == system.env.modals.modalID else { return false }
              return o.focused != nil && o.commitPoint != nil
            }
            await ctx.sleep(0.3)
            let screen = sampler?.stop() ?? []
            if screen.count > 1 { sampleIntervals.append((screen.last!.time - screen.first!.time) * 1000 / Double(screen.count - 1)) }
            if alone, let o = system.monitor.lastCommandBarOpening {
              let onScreen = E2EScreenSampler.firstChange(in: screen, before: o.keyTimestamp)
              for (name, value) in [("alone.focus", ms(o.keyTimestamp, o.focused)), ("alone.commit_point", ms(o.keyTimestamp, o.commitPoint)),
                                    ("alone.on_screen", ms(o.keyTimestamp, onScreen))] {
                if let value { samples["\(mode).\(name)", default: []].append(value) }
              }
              if sampler != nil, onScreen == nil {
                failed.append("\(mode) round \(round), ⌘T alone: the card's region never changed on screen (\(screen.count) captures)")
              }
            } else {
              failed.append("\(mode) round \(round), ⌘T alone: no opening measured")
            }
            await E2EInput.press(.escape, in: w)
            _ = await ctx.poll(timeout: 2) { !c.e2eIsCommandBarOpen }
          }
          for (name, values) in samples.sorted(by: { $0.key < $1.key }) {
            ctx.metric("rw.commandbar.cmd_t.\(mapping).\(name)", samples: values)
          }
          ctx.log("\(mapping): window captures every \(sampleIntervals.sorted().dropFirst(sampleIntervals.count / 2).first.map { String(format: "%.1f", $0) } ?? "-") ms (median)")
          ctx.expect(failed.isEmpty, "\(mapping): every ⌘T opening measured, the letter in the bar", failed.joined(separator: " | "))
          ctx.expectEqual(notDirect, 0, "\(mapping): ⌘T's handler focused the field, nothing waited for it")
        }

        // Frame strips: the whole window as the window server had it, ⌘T to 200 ms.
        guard !E2EPrivacy.enabled else { return }
        system.env.setMappingMode(.traditional)
        for variant in ["layout_now", "hide_after"] {
          setVariant(variant)
          await d.e2eSelectTab(id: page)
          _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, page) }
          await ctx.sleep(0.4)
          let content = try ctx.unwrap(w.contentView, "content view")
          let sampler = E2EScreenSampler(window: w, rect: content.convert(content.bounds, to: nil), keepsImages: true)
          await ctx.sleep(0.05)
          for event in CommandTrackSuites.keyEvents("t", modifiers: .command, in: w) { E2EInput.dispatch(event) }
          _ = await ctx.poll(timeout: 3) { c.e2eIsCommandBarOpen }
          await ctx.sleep(0.25)
          let frames = sampler?.stop() ?? []
          if let key = system.monitor.lastCommandBarOpening?.keyTimestamp {
            // The sampler kept the frames that changed; the strip starts with the last one before ⌘T.
            let kept = frames.filter { $0.image != nil }
            let start = kept.lastIndex { $0.time < key } ?? 0
            for frame in kept[start...] where frame.time - key <= 0.2 {
              if let image = frame.image.flatMap({ Self.scaled($0, width: 800) }), let png = E2ECapture.pngData(image) {
                ctx.attach(png, name: "cmd-t-\(variant)-\(String(format: "%03.0f", max(0, (frame.time - key) * 1000)))ms.png")
              }
            }
          }
          await E2EInput.press(.escape, in: w)
          _ = await ctx.poll(timeout: 2) { !c.e2eIsCommandBarOpen }
        }
      }
    }
  }

  // MARK: - Heavy web apps

  private func web() -> E2ESuite {
    E2ESuite("perf-realworld-web", explicitOnly: true) { s in
      s.summary = "22 public targets on top of the saved-page profile; observed surfaces and login/challenge/unverified outcomes: load/FCP/LCP, footprint at 5/10/20, switching, scrolling, CPU, churn."
      let shell: Set<E2ERequirement> = [.shellDriver, .foreground]

      s.test("public targets: observe surfaces (load/FCP/LCP), footprint at 5/10/20, switching, scrolling, CPU", timeout: 1800, requires: shell) { ctx in
        let (d, w) = try await ctx.shell()
        guard let app = (d as? E2EShellAdapter)?.app else { try ctx.skip("needs the AppState shell adapter") }
        // Measure the ordinary suspension policy; saved or requested targets are not proof of live documents.
        let wsID = await d.e2eCreateWorkspace(title: "RWH Heavy apps")
        await d.e2eSelectWorkspace(id: wsID)
        let base = E2EProcess.snapshot()
        ctx.metric("rw.heavy.footprint_mb_0_targets", Double(base.footprintBytes) / 1_048_576, unit: "MB")
        ctx.recordFootprintByClass(base, prefix: "rw.heavy.at_0")
        var siteRows: [[String: Any]] = []
        var live: [(name: String, id: String)] = []
        for site in RealWorldSuites.heavyApps {
          let t0 = e2eNowNs()
          let id = await d.e2eCreateTab(url: URL(string: site.url)!, workspaceID: wsID, parentID: nil, select: true)
          var row: [String: Any] = ["name": site.name, "url": site.url]
          if site.name.hasPrefix("youtube") {   // mute as soon as the browser exists (before autoplay starts)
            _ = await ctx.poll(timeout: 5, interval: 0.005) { d.e2eBrowser(tabID: id) != nil }
            d.e2eBrowser(tabID: id)?.setAudioMuted(true)
          }
          let shown = await ctx.poll(timeout: 10) { ctx.isDisplayed(d, w, id) }
          guard shown, let b = d.e2eBrowser(tabID: id) else { row["status"] = "not_displayed"; siteRows.append(row); continue }
          let loaded = await ctx.poll(timeout: 30, interval: 0.05) { !b.state.isLoading && b.state.url != nil }
          row["wallCreateToLoadedMs"] = (Double(e2eNowNs() - t0) / 1e5).rounded() / 10
          if let e = b.state.lastError { row["status"] = "network_error_\(e.code)" }
          else { row["status"] = loaded ? "document_complete_unverified" : "incomplete" }
          row["finalHost"] = b.state.url?.host() ?? ""
          let perf = await RealWorldSuites.evaluateKeepingEngineLog(ctx, b, RealWorldSuites.pageMetricsJS, label: site.name)
          if b.state.lastError == nil, loaded {
            row["status"] = RealWorldSuites.surfaceStatus(site: site, sample: perf)
          }
          for key in ["ttfb", "dcl", "load", "fp", "fcp", "lcp", "firstVisible", "transferKB", "resources", "domNodes", "jsHeapMB"] {
            if let v = perf[key].double, v >= 0 { row[key] = (v * 10).rounded() / 10 }
          }
          if let v = perf["initialVisibility"].string { row["initialVisibility"] = v }
          if perf == .null { row["perfAPI"] = "unavailable (JS evaluation failed or timed out; engine log kept)" }
          if row["status"] as? String == "public_surface_observed" {
            for key in ["fcp", "lcp", "load"] { if let v = row[key] as? Double { ctx.metric("rw.heavy.site.\(site.name).\(key)", v) } }
          }
          _ = try? await ctx.js(b, RealWorldSuites.switchProbeJS, timeout: 5)
          siteRows.append(row)
          live.append((site.name, id))
          ctx.log("\(site.name): \(row["status"] ?? "?") fcp=\(row["fcp"] ?? "-") lcp=\(row["lcp"] ?? "-") load=\(row["load"] ?? "-")")
          if [5, 10, 20].contains(live.count) {
            await ctx.sleep(3)
            let snap = E2EProcess.snapshot()
            ctx.metric("rw.heavy.footprint_mb_\(live.count)_targets", Double(snap.footprintBytes) / 1_048_576, unit: "MB")
            ctx.recordFootprintByClass(snap, prefix: "rw.heavy.at_\(live.count)")
            ctx.metric("rw.heavy.live_browsers_\(live.count)_targets", Double(d.e2eLiveBrowserCount() ?? -1), unit: "count")
          }
        }
        ctx.attachJSON(["sites": siteRows], name: "realworld-sites.json", allowedWhenPrivate: true)   // public URLs chosen by the test
        ctx.metric("rw.heavy.sites_displayed", Double(live.count), unit: "of \(siteRows.count)")
        ctx.metric("rw.heavy.public_surfaces_observed", Double(siteRows.filter { ($0["status"] as? String) == "public_surface_observed" }.count), unit: "of \(siteRows.count)")
        for outcome in Set(siteRows.compactMap { $0["status"] as? String }) {
          ctx.metric("rw.heavy.outcome.\(outcome)", Double(siteRows.filter { $0["status"] as? String == outcome }.count), unit: "count")
        }
        let all = E2EProcess.snapshot()
        ctx.metric("rw.heavy.footprint_mb_all_targets", Double(all.footprintBytes) / 1_048_576, unit: "MB")
        ctx.recordFootprintByClass(all, prefix: "rw.heavy.at_all")

        // Switch latency between live heavy apps (sidebar row clicks), incl. the page's first frame once visible.
        var sel: [Double] = [], disp: [Double] = [], frame: [Double] = []
        var rng = SeededRandom(seed: 0xA11CE)
        for _ in 0..<40 where live.count > 1 {
          let target = live[Int(rng.next() % UInt64(live.count))].id
          guard target != d.e2eActiveTabID() else { continue }
          await d.e2eRevealTab(id: target)
          guard let f = d.e2eSidebarRowFrame(tabID: target) else { continue }
          let p = NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY)
          await E2EInput.move(to: p, in: w)
          if let e = E2EInput.mouseEvent(.leftMouseDown, at: p, in: w) { E2EInput.dispatch(e) }
          await E2EInput.settle(0.03)
          let t0 = e2eNowNs(), upEpoch = Date().timeIntervalSince1970 * 1000
          if let e = E2EInput.mouseEvent(.leftMouseUp, at: p, in: w, pressure: 0) { E2EInput.dispatch(e) }
          var s: Double?
          let ok = await ctx.poll(timeout: 3, interval: 0.001) {
            if s == nil, d.e2eActiveTabID() == target { s = Double(e2eNowNs() - t0) / 1e6 }
            return ctx.isDisplayed(d, w, target)
          }
          if let s { sel.append(s) }
          if ok { disp.append(Double(e2eNowNs() - t0) / 1e6) }
          if ok, let b = d.e2eBrowser(tabID: target) {
            var raf: Double?
            _ = await ctx.poll(timeout: 2, interval: 0.02) {
              raf = (try? await ctx.js(b, "(window.__rw_shown||[]).filter(s => s.visibleEpoch >= \(upEpoch - 5)).map(s => s.rafEpoch)[0]", timeout: 2))?.double
              return raf != nil
            }
            if let raf { frame.append(raf - upEpoch) }
          }
        }
        ctx.metric("rw.heavy.switch_mouseup_to_selected", samples: sel, keepSamples: false)
        ctx.metric("rw.heavy.switch_mouseup_to_displayed", samples: disp, keepSamples: false)
        if !frame.isEmpty { ctx.metric("rw.heavy.switch_mouseup_to_page_frame", samples: frame, keepSamples: false) }

        // In-page scroll smoothness on three heavy pages: rAF intervals in the page while real wheel events scroll it.
        for name in ["wikipedia-large", "reddit", "github-large-pr"] {
          guard let id = live.first(where: { $0.name == name })?.id else { continue }
          await d.e2eSelectTab(id: id)
          guard await ctx.poll(timeout: 5, { ctx.isDisplayed(d, w, id) }), let b = d.e2eBrowser(tabID: id) else { continue }
          await ctx.sleep(1)
          let start = "(window.scrollTo(0,0), window.__rw_frames=[], (function(){let last=performance.now();function f(t){window.__rw_frames.push(t-last);last=t;if(window.__rw_frames.length<5000)requestAnimationFrame(f)}requestAnimationFrame(f)})(), true)"
          _ = try? await ctx.js(b, start)
          let v = b.view
          let at = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
          await E2EInput.move(to: at, in: w)
          await E2EInput.smoothScroll(dy: -8000, at: at, in: w, duration: 3.0)
          await E2EInput.smoothScroll(dy: 4000, at: at, in: w, duration: 1.5)
          var method = "wheel"
          var scrolled = (try? await ctx.js(b, "Math.max(scrollY, document.scrollingElement ? document.scrollingElement.scrollTop : 0)"))?.double ?? 0
          if scrolled < 200 {
            // The page scrolls an inner element or ignored the wheel: drive a scripted scroll of the same length instead.
            method = "scripted"
            _ = try? await ctx.js(b, start)
            _ = try? await ctx.js(b, "(async()=>{const el=[...document.querySelectorAll('*')].find(e=>e.scrollHeight>e.clientHeight+500&&/(auto|scroll)/.test(getComputedStyle(e).overflowY))||document.scrollingElement;const t0=performance.now();await new Promise(r=>{function f(t){const p=Math.min(1,(t-t0)/4500);el.scrollTop=8000*Math.sin(p*Math.PI/2)*(p<0.67?1:1.5-0.75*p);if(p<1)requestAnimationFrame(f);else r()}requestAnimationFrame(f)});return true})()", timeout: 10)
            scrolled = 8000
          }
          let frames = ((try? await ctx.js(b, "(window.__rw_frames||[]).slice(2)", timeout: 5))?.array ?? []).compactMap(\.double)
          if !frames.isEmpty {
            ctx.metric("rw.heavy.scroll.\(name).frame_ms", samples: frames, keepSamples: false)
            let refresh = 1000.0 / Double(max(30, w.screen?.maximumFramesPerSecond ?? 60))
            ctx.metric("rw.heavy.scroll.\(name).hitch_ratio", Double(frames.filter { $0 > refresh * 1.5 }.count) / Double(frames.count), unit: "ratio")
          }
          ctx.log("\(name): \(method) scroll to y≈\(Int(scrolled)), \(frames.count) page frames")
        }

        // CPU (all processes) with every app hidden but one: a static page visible, then a busy WebGL page visible.
        for (name, label) in [("wikipedia-large", "static_page_visible"), ("threejs-heavy", "webgl_page_visible")] {
          guard let id = live.first(where: { $0.name == name })?.id else { continue }
          await d.e2eSelectTab(id: id); await ctx.sleep(4)
          let a = E2EProcess.snapshot(); let t0 = e2eNowNs()
          await ctx.sleep(10)
          let cpu = E2EProcess.cpuPercent(from: a, to: E2EProcess.snapshot(), wallNs: e2eNowNs() - t0)
          let prefix = "rw.heavy.cpu_\(live.count - 1)_hidden_\(label)"
          ctx.metric("\(prefix)_percent", cpu.total, unit: "%")
          for (cls, v) in cpu.byClass.sorted(by: { $0.key < $1.key }) { ctx.metric("\(prefix).\(cls)_percent", v, unit: "%") }
          ctx.log("\(label): busiest processes \(cpu.top.map { "\($0.type.isEmpty ? "main" : $0.type) \(String(format: "%.1f", $0.percent))%" }.joined(separator: ", "))")
        }
        // Ordinary suspension remains enabled; protected documents must survive its pass.
        app.preferences.enableAutomaticPageSuspension = true
        let liveBefore = d.e2eLiveBrowserCount() ?? -1
        await Self.checkSuspension(ctx, app, prefix: "rw.heavy.suspension")
        await ctx.sleep(4)
        let liveAfter = d.e2eLiveBrowserCount() ?? -1
        ctx.metric("rw.heavy.live_before_suspension_pass", Double(liveBefore), unit: "count")
        ctx.metric("rw.heavy.live_after_suspension_pass", Double(liveAfter), unit: "count")
        let after = E2EProcess.snapshot()
        ctx.metric("rw.heavy.footprint_mb_after_suspension_pass", Double(after.footprintBytes) / 1_048_576, unit: "MB")
        ctx.recordFootprintByClass(after, prefix: "rw.heavy.after_suspension")
      }

      s.test("churn: 300 open/switch/close operations ≈ 25 min of use (suspension pass every simulated minute), then everything still responds",
             timeout: 1500, requires: shell.union([.fixtures])) { ctx in
        let (d, w) = try await ctx.shell()
        let app = (d as? E2EShellAdapter)?.app
        let seconds = ctx.runner.options.passthroughSwitches["e2e-rw-churn-seconds"].flatMap { $0 }.flatMap(Double.init) ?? 900
        // One operation ≈ 5 s of real use → 300 operations ≈ 25 min. The app's suspension timer fires every 60 s, so the
        // pass runs every 12 operations (one simulated minute); opened pages load fully before the next operation.
        let targetOps = 300, opsPerMinute = 12
        let wsID = await d.e2eCreateWorkspace(title: "RWH Churn")
        await d.e2eSelectWorkspace(id: wsID)
        var rng = SeededRandom(seed: 0xC4A2)
        var opens = 0, closes = 0, switches = 0, failures = 0, maxLive = 0, maxLiveAfterPass = 0, passes = 0
        var open: [String] = []
        var probeMs: [Double] = [], openMs: [Double] = [], loadMs: [Double] = [], switchMs: [Double] = []
        let deadline = Date().addingTimeInterval(seconds)
        let started = e2eNowNs()
        @MainActor func probe() async throws {
          // Responsiveness: a new local page is created, displayed and answers JS.
          let n = 90_000 + opens + closes + switches
          let t0 = e2eNowNs()
          let url = try ctx.fixture("/tab", ["n": "\(n)"])
          let id = await d.e2eCreateTab(url: url, workspaceID: wsID, parentID: nil, select: true)
          let ok = await ctx.poll(timeout: 15, interval: 0.01) {
            guard let b = d.e2eBrowser(tabID: id) else { return false }
            return ((try? await ctx.js(b, "window.__result && window.__result.n", timeout: 3))?.int) == n
          }
          if ok { probeMs.append(Double(e2eNowNs() - t0) / 1e6) } else { failures += 1 }
          await d.e2eCloseTab(id: id)
        }
        while Date() < deadline && opens + closes + switches < targetOps {
          let r = rng.next() % 10
          if r < 4 || open.count < 3 {
            let heavy = rng.next() % 3 == 0
            let url = try heavy ? URL(string: RealWorldSuites.heavyApps[Int(rng.next() % UInt64(RealWorldSuites.heavyApps.count))].url)!
                                : ctx.fixture("/tab", ["n": "\(opens)"])
            let t0 = e2eNowNs()
            let id = await d.e2eCreateTab(url: url, workspaceID: wsID, parentID: nil, select: true)
            open.append(id); opens += 1
            if await ctx.poll(timeout: 8, { ctx.isDisplayed(d, w, id) }) { openMs.append(Double(e2eNowNs() - t0) / 1e6) }
            if let b = d.e2eBrowser(tabID: id) {
              b.setAudioMuted(true)
              if await ctx.poll(timeout: 15, interval: 0.02, { !b.state.isLoading && b.state.url != nil }) { loadMs.append(Double(e2eNowNs() - t0) / 1e6) }
            }
          } else if r < 7, let id = open.randomElement() {
            let t0 = e2eNowNs()
            await d.e2eSelectTab(id: id); switches += 1
            if await ctx.poll(timeout: 5, interval: 0.002, { ctx.isDisplayed(d, w, id) }) { switchMs.append(Double(e2eNowNs() - t0) / 1e6) }
          } else if open.count > 3 {
            await d.e2eCloseTab(id: open.remove(at: Int(rng.next() % UInt64(open.count)))); closes += 1
          }
          maxLive = max(maxLive, d.e2eLiveBrowserCount() ?? 0)
          let ops = opens + closes + switches
          if ops % opsPerMinute == 0 {
            if let app { await Self.checkSuspension(ctx, app, prefix: "rw.churn.suspension") }
            passes += 1
            await ctx.sleep(0.2)
            maxLiveAfterPass = max(maxLiveAfterPass, d.e2eLiveBrowserCount() ?? 0)
          }
          if ops % 30 == 0 { try await probe() }
        }
        ctx.metric("rw.churn.operations", Double(opens + closes + switches), unit: "count")
        ctx.metric("rw.churn.simulated_minutes", Double((opens + closes + switches) / opsPerMinute), unit: "min")
        ctx.metric("rw.churn.wall_seconds", Double(e2eNowNs() - started) / 1e9, unit: "s")
        ctx.metric("rw.churn.opens", Double(opens), unit: "count")
        ctx.metric("rw.churn.closes", Double(closes), unit: "count")
        ctx.metric("rw.churn.switches", Double(switches), unit: "count")
        ctx.metric("rw.churn.suspension_passes", Double(passes), unit: "count")
        ctx.metric("rw.churn.open_to_displayed", samples: openMs, keepSamples: false)
        ctx.metric("rw.churn.open_to_loaded", samples: loadMs, keepSamples: false)
        ctx.metric("rw.churn.switch_to_displayed", samples: switchMs, keepSamples: false)
        ctx.metric("rw.churn.probe_page_load_and_js", samples: probeMs)
        ctx.metric("rw.churn.probe_failures", Double(failures), unit: "count")
        ctx.metric("rw.churn.live_browsers_max", Double(maxLive), unit: "count")
        ctx.metric("rw.churn.live_browsers_max_after_pass", Double(maxLiveAfterPass), unit: "count")
        ctx.expect(passes > 0, "churn exercised automatic suspension")
        // After the churn: switching and a fresh page still respond like before.
        var after: [Double] = []
        let lastOpen = Array(open.suffix(15))
        for id in lastOpen {
          let t0 = e2eNowNs()
          await d.e2eSelectTab(id: id)
          if await ctx.poll(timeout: 5, interval: 0.002, { ctx.isDisplayed(d, w, id) }) { after.append(Double(e2eNowNs() - t0) / 1e6) }
        }
        ctx.metric("rw.churn.after.switch_to_displayed", samples: after)
        let probesBefore = probeMs.count
        try await probe()
        if probeMs.count > probesBefore, let p = probeMs.last { ctx.metric("rw.churn.after.probe_page_load_and_js", p) }
        ctx.metric("rw.churn.after.live_browsers", Double(d.e2eLiveBrowserCount() ?? -1), unit: "count")
        let snap = E2EProcess.snapshot()
        ctx.metric("rw.churn.after.footprint_mb", Double(snap.footprintBytes) / 1_048_576, unit: "MB")
        ctx.recordFootprintByClass(snap, prefix: "rw.churn.after")
        ctx.expectEqual(failures, 0, "a new page loads and answers JS throughout and after the churn")
        ctx.expect(after.count >= lastOpen.count - 1, "pages still switch after the churn", "\(after.count)/\(lastOpen.count)")
      }
    }
  }

  /// Conservative structural evidence only, never authenticated functionality or a complete app-ready claim.
  static func surfaceStatus(site: (name: String, url: String), sample: JSONValue) -> String {
    guard sample["ready"].string == "complete" else { return "incomplete" }
    let host = sample["host"].string ?? ""
    if ["accounts.google.com", "accounts.youtube.com"].contains(host) || sample["password"] == .bool(true) { return "login_wall" }
    if ["consent.google.com", "consent.youtube.com"].contains(host) { return "consent_wall" }
    if sample["challenge"] == .bool(true) { return "challenge_detected" }
    guard let expected = URL(string: site.url)?.host(), host == expected else { return "unexpected_origin" }
    let selector: String?
    switch site.name {
    case "photopea", "excalidraw", "tldraw", "threejs-heavy": selector = "visibleCanvas"
    case "google-sheet-public": selector = "spreadsheet"
    case "vscode-dev": selector = "editorWorkbench"
    case "youtube-watch": selector = "youtubeWatch"
    case "github-large-pr", "github-large-file", "wikipedia-large": selector = "mainSurface"
    default: selector = nil
    }
    if let selector, sample[selector] == .bool(true) { return "public_surface_observed" }
    return "landing_or_unverified"
  }

  /// Performance API summary of the current document (ms from navigation start).
  static let pageMetricsJS = """
  (async () => {
    const nav = performance.getEntriesByType('navigation')[0] || {};
    const fcp = performance.getEntriesByName('first-contentful-paint')[0];
    const fp = performance.getEntriesByName('first-paint')[0];
    let vis = []; try { vis = performance.getEntriesByType('visibility-state'); } catch (e) {}
    const firstVisible = vis.find(v => v.name === 'visible');
    const lcp = await new Promise(r => { let last = null; try { new PerformanceObserver(l => { const e = l.getEntries(); if (e.length) last = e[e.length - 1].startTime; }).observe({type: 'largest-contentful-paint', buffered: true}); } catch (e) {} setTimeout(() => r(last), 400); });
    const visible = selector => [...document.querySelectorAll(selector)].some(e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0; });
    return {ready: document.readyState, host: location.hostname,
            password: visible('input[type=password]'), challenge: visible('iframe[src*="captcha"],#challenge-form'),
            visibleCanvas: visible('canvas'), spreadsheet: visible('[role=grid],.grid-container'),
            editorWorkbench: visible('.monaco-workbench'), youtubeWatch: visible('ytd-watch-flexy video'), mainSurface: visible('main,#mw-content-text'),
            ttfb: nav.responseStart || null, dcl: nav.domContentLoadedEventEnd || null, load: nav.loadEventEnd || null,
            fp: fp ? fp.startTime : null, fcp: fcp ? fcp.startTime : null, lcp: lcp,
            initialVisibility: vis.length ? vis[0].name : null, firstVisible: firstVisible ? firstVisible.startTime : null, transferKB: nav.transferSize ? nav.transferSize / 1024 : null,
            resources: performance.getEntriesByType('resource').length, domNodes: document.getElementsByTagName('*').length,
            jsHeapMB: performance.memory ? performance.memory.usedJSHeapSize / 1048576 : null};
  })()
  """

  /// Records the epoch of each visibility→visible transition and the first animation frame after it.
  static let switchProbeJS = """
  (function(){ if (window.__rw_probe) return true; window.__rw_probe = true; window.__rw_shown = [];
    document.addEventListener('visibilitychange', function () { if (document.visibilityState === 'visible') { const t = performance.timeOrigin + performance.now();
      requestAnimationFrame(function () { window.__rw_shown.push({visibleEpoch: t, rafEpoch: performance.timeOrigin + performance.now()}); if (window.__rw_shown.length > 50) window.__rw_shown.shift(); }); } });
    return true; })()
  """
}

extension E2EProcess {
  /// CPU % (of one core) between two snapshots: total, per process class, and the five busiest processes.
  static func cpuPercent(from a: Snapshot, to b: Snapshot, wallNs: UInt64, mainPID: Int32 = getpid())
    -> (total: Double, byClass: [String: Double], top: [(pid: Int32, type: String, percent: Double)]) {
    let before = Dictionary(a.processes.map { ($0.pid, $0.cpuNs) }, uniquingKeysWith: { x, _ in x })
    var byClass: [String: Double] = [:], per: [(pid: Int32, type: String, percent: Double)] = []
    for p in b.processes {
      let delta = Double(p.cpuNs &- (before[p.pid] ?? 0)) / Double(max(1, wallNs)) * 100   // new processes: all their CPU
      let cls = p.pid == mainPID ? "main" : (p.type == "gpu-process" ? "gpu" : (p.type == "renderer" || p.type == "utility" ? p.type : "other"))
      byClass[cls, default: 0] += delta
      per.append((p.pid, p.type, delta))
    }
    return (byClass.values.reduce(0, +), byClass, Array(per.sorted { $0.percent > $1.percent }.prefix(5)))
  }
}

extension E2EContext {
  func attachJSON(_ object: Any, name: String, allowedWhenPrivate: Bool = false) {
    if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
      attach(data, name: name, allowedWhenPrivate: allowedWhenPrivate)
    }
  }
}

extension RealWorldSuites {
  /// `image` drawn `width` pixels wide (a frame strip's frames).
  static func scaled(_ image: CGImage, width: Int) -> CGImage? {
    let height = Int((Double(image.height) * Double(width) / Double(image.width)).rounded())
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}
