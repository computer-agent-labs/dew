#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The window growing from the setup card to the browser when setup ends (`MainWindowController.place`, 0.5 s), measured
/// per display frame (explicit only, timing: `perf-setup-growth`). Each trial runs setup as a new person does: the card,
/// Arc brought over (1,000 pages and 20,000 visits more than the fixture's own, or nothing: Start fresh), Welcome, then
/// Let's go. From that press to 150 ms after the window reaches its frame: the main thread's frames (debt, worst, hitches),
/// the sizes the window went through (how many, the longest wait between two), the main thread's CPU, and the shell's
/// layout counters. `DEW_E2E_RECORD_VIDEO=1` also films each test's first growth (frames for ffmpeg).
final class SetupGrowthPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-setup-growth", explicitOnly: true) { s in
      s.summary = "The window's growth from the setup card to the browser: frames, sizes and main-thread work, with and without an import."
      let needs: Set<E2ERequirement> = [.fixtures, .shellDriver]
      s.test("imported: 1,000 pages and 20,000 visits from Arc, Set Up with Dew on", timeout: 900, requires: needs) { ctx in
        try await SetupGrowth.run(ctx, .imported(dewAgent: true), trials: 5)
      }
      s.test("imported: 1,000 pages and 20,000 visits from Arc, Set Up with Dew off", timeout: 900, requires: needs) { ctx in
        try await SetupGrowth.run(ctx, .imported(dewAgent: false), trials: 5)
      }
      s.test("no import: Start fresh", timeout: 600, requires: needs) { ctx in
        try await SetupGrowth.run(ctx, .fresh, trials: 5)
      }
      // What a page that has drawn looks like through the growth (a red fixture page, current when setup ends): filmed
      // with `DEW_E2E_RECORD_VIDEO=1`, it shows whether the page stays drawn while the window grows.
      s.test("drawn page: Start fresh with a red page shown and no import", timeout: 300, requires: needs) { ctx in
        try await SetupGrowth.run(ctx, .freshWithPage, trials: 2)
      }
      // What the main thread runs through the growth (not a timing: `sample` stops the app to read its stacks).
      s.test("diagnose: a CPU sample of the growth after an import, Set Up with Dew on", timeout: 600, requires: needs) { ctx in
        try await SetupGrowth.run(ctx, .imported(dewAgent: true), trials: 1, samples: true)
      }
    }]
  }
}

@MainActor
enum SetupGrowth {
  enum Path {
    case imported(dewAgent: Bool)
    case fresh
    case freshWithPage

    var name: String {
      switch self {
      case .imported(let dewAgent): dewAgent ? "imported_dew_agent" : "imported_no_dew_agent"
      case .fresh: "fresh"
      case .freshWithPage: "fresh_page"
      }
    }
  }

  static let extraPages = 1_000
  static let extraVisits = 20_000

  struct Trial {
    var debt = 0.0, worst = 0.0, hitches = 0, frames = 0
    /// From the press to the first size off the card's, and to the window's frame (ms).
    var toStart = 0.0, toEnd = 0.0
    /// Sizes the window took on its way (the card's and the end's not counted), and the longest time between two (ms).
    var steps = 0, longestStep = 0.0
    var mainCPU: Double?
    var counters = ShellPerf.Counters()
    var idle = 0.0
  }

  static func run(_ ctx: E2EContext, _ path: Path, trials: Int, samples: Bool = false) async throws {
    try await E2EDew.resetMock(ctx)
    let backend = try E2EDew.backend(ctx)
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap(E2EDew.app, "app")
    let content = try ctx.unwrap(w.contentView, "the window's content")
    // Dew Agent answers late, as a real one does: the growth sees the panel and the question going out, not an answer.
    try await E2EDew.mock(ctx, "POST", "/__mock/dew-agent", body: ["mode": "ok", "delayMs": 4_000, "answer": NSNull(), "transcript": NSNull()])
    try await E2EDew.signIn(ctx, email: "setup-growth@example.com", name: "Sam Rivera")
    E2EDew.resetAISettings(backend.dewAgentSettings)
    ShellPerfCounters.enabled = true
    let browserFrame = w.frame
    ctx.onCleanup {
      ShellPerfCounters.enabled = false
      E2EDew.stopDewAgent?(app)
      withAppAnimation(.fastSnap) { app.rightPanel.showing = false }
      app.onboarding = nil
      backend.account.logOut()
      await DewAccountSuites.waitForWindowToSettle(w, ctx)
      if w.frame != browserFrame { w.setFrame(browserFrame, display: true) }
    }
    ctx.log("growth to \(Int(browserFrame.width)) × \(Int(browserFrame.height)) pt, \(path.name), \(trials) trials")
    if case .freshWithPage = path {
      let ws = try ctx.unwrap(app.currentWorkspace, "the workspace")
      let page = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/theme/red.html"), switchToTab: true,
                                                      displayInSideView: false), "the red page")
      ctx.onCleanup { app.closeTab(page.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false) }
      // Loaded and drawn in the browser before setup covers it.
      await ctx.sleep(3)
      ctx.capture(w, "growth-red-page-before-setup")
    }
    var results: [Trial] = []
    for n in 0..<trials {
      let restore = DewAccountSuites.SetupRestore(app: app)
      let keychain = E2EScriptedKeychain(answers: Array(repeating: FixtureChromeHome.safeStoragePassword, count: 4))
      let imports: Bool
      if case .imported = path { imports = true } else { imports = false }
      let setup = try DewAccountSuites.makeSetup(app, dock: DewAccountSuites.RecordingDock(), keychain: keychain, ctx,
                                                 extraPages: imports ? extraPages : 0, extraVisits: imports ? extraVisits : 0)
      app.onboarding = setup
      try await DewAccountSuites.waitForSetupCard(w, app, ctx)
      try await ctx.waitUntil("the browsers found", timeout: 10) { !setup.sources.isEmpty }
      switch path {
      case .imported(let dewAgent):
        setup.chooseSource(.arc)
        try await ctx.waitUntil("Arc picked and counted", timeout: 20) {
          setup.selectedBrowser == .arc && setup.importFlow?.scanning == false && setup.importFlow?.scan != nil
        }
        setup.bringItOver()
        try await ctx.waitUntil("Arc's pages in", timeout: 120) { setup.model.importStage == .done && setup.importFlow?.stage != .importing }
        if n == 0 { ctx.log("imported: \(setup.importSummary?.tabs ?? 0) pages, \(setup.importSummary?.visits ?? 0) visits") }
        // As on a fresh profile, where the empty Home gives way to what came over (`replaceEmptyStarterWorkspace`): the
        // window opens on the imported workspace with the most pages. This profile's own workspaces stay.
        let imported = app.library.workspaces.filter { ws in !restore.workspaces.contains { $0 === ws } }.max { $0.tabs.count < $1.tabs.count }
        if let imported, app.currentWorkspace !== imported {
          app.actions.goToWorkspace(imported, userInitiated: false)
          try await ctx.waitUntil("the imported workspace current", timeout: 5) { app.currentWorkspace === imported }
        }
        if n == 0 {
          ctx.log("current: \(app.currentWorkspace?.tabs.count ?? 0) pages, active page: \(app.activeTabID != nil), shown: \(app.displayedPrimaryTab?.url?.host() ?? "none")")
        }
        setup.model.go(to: .welcome)
        _ = try await ctx.visibleControl("setup.welcomeTitle", in: w, "Welcome")
        setup.setUpWithDew = dewAgent
        if dewAgent { ctx.expect(setup.offersSetup, "Set Up with Dew offered after the import") }
      case .fresh, .freshWithPage:
        setup.startFresh()
        setup.model.go(to: .welcome)
        _ = try await ctx.visibleControl("setup.welcomeTitle", in: w, "Welcome")
      }
      // The part of the screen the window grows into. In front with screen capture: a screen recording of it (this app's
      // windows only) at the display's rate, since a window capture can pair the window's new content with its old frame
      // mid-resize, a jump the screen never shows. In front without it: window captures of that part, up to 60 a second,
      // of the window and whatever is above it, other apps' windows included. In background mode: window captures of the
      // window alone over that part (`part:`), up to 60 a second. Started before the wait below, so the recording's own
      // start (ScreenCaptureKit's list and stream, a fraction of a second in) is over before the press. The filmed trial
      // stays in the results: it's the cold one, unlike the rest, so leaving it out would move a filmed run's numbers more
      // than the film does. Compare timings from runs without films.
      let shown = w.frame
      let film = n == 0 && E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("growth-video-\(path.name)"),
                        fps: 60, seconds: 12, part: NSRect(x: browserFrame.minX - shown.minX, y: browserFrame.minY - shown.minY,
                                                           width: browserFrame.width, height: browserFrame.height),
                        region: browserFrame)
        : nil
      if n == 0, E2EVideoRecorder.isRequested, film == nil { ctx.log("FILM growth-\(path.name): no video: window capture unavailable") }
      if let film {
        // A trial that fails before the growth's end still leaves a film that plays (its list and marks); after the
        // trial's own `finish` this one does nothing.
        ctx.onCleanup { [name = path.name] in
          if let frames = try? await film.finish(), frames > 0 { ctx.log("FILM growth-\(name): \(frames) frames, finished as the test ended") }
        }
      }
      // Welcome's own entrance, and what the import left running, given the time a person takes to read the page.
      await ctx.sleep(2)
      let card = w.frame
      var sizes: [(time: CFTimeInterval, size: CGSize)] = []
      var panelAt: CFTimeInterval?
      let timer = E2EFrameTimer()
      timer.onTick = {
        sizes.append(($0, w.frame.size))
        if panelAt == nil, app.rightPanel.showing { panelAt = $0 }
      }
      timer.start(on: content, capacity: 600)
      var sampler: Process?
      let samplePath = ctx.artifactDirectory.appendingPathComponent("growth-sample-\(path.name).txt")
      if samples {
        // `sample` stops the app while it reads its images (a few seconds, saying nothing on its output), then samples:
        // the press comes 5 s in, so that stop isn't in the growth and the growth is in its 12 s.
        try? FileManager.default.createDirectory(at: ctx.artifactDirectory, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "12", "1", "-mayDie", "-file", samplePath.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); sampler = p } catch { ctx.log("sample failed: \(error)") }
        await ctx.sleep(5)
      }
      await ctx.sleep(0.25)
      let c0 = ShellPerf.Counters.now()
      let cpu0 = ShellPerfResources.threadCPUms()
      let ticks0 = ShellPerfResources.cpuTicks()
      film?.mark("Let's go pressed")
      let press = CACurrentMediaTime()
      setup.model.complete()
      let pressReturned = CACurrentMediaTime()
      try await ctx.waitUntil("the window back at the browser's frame", timeout: 10, poll: 0.01) { w.frame == browserFrame }
      let reached = CACurrentMediaTime()
      film?.mark("the window at the browser's frame")
      await ctx.sleep(0.15)
      let end = CACurrentMediaTime()
      var t = Trial()
      t.mainCPU = cpu0.flatMap { a in ShellPerfResources.threadCPUms().map { $0 - a } }
      t.counters = ShellPerf.Counters.now() - c0
      t.idle = ShellPerfResources.idleFraction(ticks0, ShellPerfResources.cpuTicks()) ?? 0
      timer.stop()
      let frames = timer.intervals(from: press, to: end)
      t.frames = frames.count
      t.debt = timer.debt(frames)
      t.worst = frames.max() ?? 0
      t.hitches = frames.filter { $0 > timer.refreshMs * 1.5 }.count
      let moving = sizes.filter { $0.time >= press && $0.size != card.size }
      let start = moving.first?.time ?? reached
      t.toStart = (start - press) * 1000
      t.toEnd = (reached - press) * 1000
      var last: (time: CFTimeInterval, size: CGSize)? = sizes.last { $0.time < start }
      for sample in moving {
        if sample.size != last?.size {
          if let last { t.longestStep = max(t.longestStep, (sample.time - last.time) * 1000) }
          if sample.size != browserFrame.size { t.steps += 1 }
          last = sample
        }
        if sample.size == browserFrame.size { break }
      }
      results.append(t)
      ctx.log(String(format: "trial %d: the press itself ran %.0f ms on the main thread", n + 1, (pressReturned - press) * 1000))
      if let panelAt { ctx.log(String(format: "trial %d: Dew Agent's panel showing %.0f ms after the press", n + 1, (panelAt - press) * 1000)) }
      ctx.log(String(format: "trial %d %@: debt %.0f ms, worst %.0f ms, %d hitches in %d frames; started %.0f ms, reached %.0f ms; %d sizes on the way, longest %.0f ms between two; main CPU %@; root layouts %d (%.1f ms), row layouts %d (%.1f ms), page resizes %d, table rebuilds %d (%.1f ms); idle %.0f %%",
                     n + 1, path.name, t.debt, t.worst, t.hitches, t.frames, t.toStart, t.toEnd, t.steps, t.longestStep,
                     t.mainCPU.map { String(format: "%.0f ms", $0) } ?? "N/A", t.counters.rootLayouts, t.counters.rootLayoutMs,
                     t.counters.rowLayouts, t.counters.rowLayoutMs, t.counters.pageResizes, t.counters.tableRebuilds,
                     t.counters.tableRebuildMs, t.idle * 100))
      if let film {
        // What follows the growth too (the pages setup opens after it, the sidebar following them).
        await ctx.sleep(1.5)
        let frames = try await film.finish()
        ctx.log("FILM growth-\(path.name): \(frames) frames")
      }
      if case .freshWithPage = path {
        await ctx.sleep(1)
        ctx.capture(w, "growth-red-page-after-\(n + 1)")
      }
      if let sampler {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
          DispatchQueue.global().async { sampler.waitUntilExit(); c.resume() }
        }
        ctx.log("sample: \(samplePath.lastPathComponent)")
      }

      // Back to the browser as it was, for the next trial.
      E2EDew.stopDewAgent?(app)
      await ctx.sleep(0.3)
      withAppAnimation(.fastSnap) { app.rightPanel.showing = false }
      await restore.restore()
      await DewAccountSuites.waitForWindowToSettle(w, ctx)
      await ctx.sleep(1)
    }
    let p = "growth.\(path.name)"
    ctx.metric("\(p).debt_ms", samples: results.map(\.debt))
    ctx.metric("\(p).worst_frame_ms", samples: results.map(\.worst))
    ctx.metric("\(p).hitches", samples: results.map { Double($0.hitches) }, unit: "count")
    ctx.metric("\(p).sizes", samples: results.map { Double($0.steps) }, unit: "count")
    ctx.metric("\(p).longest_step_ms", samples: results.map(\.longestStep))
    ctx.metric("\(p).to_start_ms", samples: results.map(\.toStart))
    ctx.metric("\(p).to_end_ms", samples: results.map(\.toEnd))
    ctx.metric("\(p).main_cpu_ms", samples: results.compactMap(\.mainCPU))
    ctx.metric("\(p).root_layout_ms", samples: results.map(\.counters.rootLayoutMs))
    ctx.metric("\(p).row_layouts", samples: results.map { Double($0.counters.rowLayouts) }, unit: "count")
    ctx.metric("\(p).page_resizes", samples: results.map { Double($0.counters.pageResizes) }, unit: "count")
  }
}
