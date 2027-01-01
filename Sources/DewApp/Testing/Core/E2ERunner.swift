#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Launch milestones (epoch seconds) captured from `E2EHooks.install` onwards.
@MainActor
final class E2ELaunchTimeline {
  let processStart: Double = E2EProcess.startTime() ?? Date().timeIntervalSince1970
  var marks: [String: Double] = [:]
  func mark(_ name: String) { if marks[name] == nil { marks[name] = Date().timeIntervalSince1970 } }
  /// ms since process start.
  func relative() -> [String: Double] { marks.mapValues { (($0 - processStart) * 1000 * 10).rounded() / 10 } }
}

/// Runs the selected suites inside the app, writes `results.json` (+ artifacts) and exits with a status:
/// 0 = all ran tests passed, 1 = failures/errors, 2 = bad invocation, 3 = only env-blocked problems.
@MainActor
final class E2ERunner {
  let options: LaunchOptions
  let engine: any BrowserEngine
  let engineIsMock: Bool
  let outputDirectory: URL
  let fixtures: E2EFixtures?
  let environment = E2EEnvironment()
  let timeline: E2ELaunchTimeline
  weak var appDelegate: AppDelegate?
  var browserCounter = 0
  /// Clicks the page never saw (retried once by E2EContext.click).
  var lostClicks = 0
  private(set) var fixturesHealthy = false
  private var retained: [ObjectIdentifier: AnyObject] = [:]
  /// Interim UI hook (see Adapters/E2EShellAdapter.swift) when the app has not registered one.
  private var shellAdapter: E2EShellAdapter?
  private var results: [E2ETestResult] = []
  private var crashReports: [String] = []
  /// Crash reports a test caused on purpose (e.g. chrome://crash); excluded from the crash scan.
  var acknowledgedCrashReports = Set<String>()
  private let runStart = Date()
  private let runStartNs = e2eNowNs()
  private var finished = false

  init(options: LaunchOptions, appDelegate: AppDelegate, timeline: E2ELaunchTimeline) {
    self.options = options
    self.appDelegate = appDelegate
    self.engine = appDelegate.engine
    self.engineIsMock = appDelegate.engine is MockBrowserEngine
    self.timeline = timeline
    E2EPrivacy.configure(options)
    let pid = ProcessInfo.processInfo.processIdentifier
    self.outputDirectory = options.e2eOutput ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dew-e2e-\(pid)")
    self.fixtures = options.fixturesURL.map { E2EFixtures(baseURL: $0) }
    do {
      try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
      try "\(pid)\n".write(to: outputDirectory.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
    } catch {
      // Nobody could ever read our results: don't run tests headless-and-orphaned.
      FileHandle.standardError.write(Data("E2E: cannot write to --e2e-output (\(error)); exiting\n".utf8))
      exit(2)
    }
  }

  func retain(_ o: AnyObject) { retained[ObjectIdentifier(o)] = o }
  func release(_ o: AnyObject) { retained[ObjectIdentifier(o)] = nil }

  var spec: String { options.e2eSuite ?? "all" }
  /// `--e2e-foreground=only|skip` (run-e2e.sh `--foreground-tests`): only the tests that require `.foreground`, or only
  /// the others. Any other value runs everything, as before.
  var foregroundFilter: E2ERegistry.ForegroundFilter? {
    options.passthroughSwitches["e2e-foreground"].flatMap { $0 }.flatMap(E2ERegistry.ForegroundFilter.init(rawValue:))
  }
  private var activeShard: E2EShard?

  private func resolveShardConfig() -> (shard: E2EShard?, durations: [String: Double]?, error: String?) {
    let hasShard = options.passthroughSwitches.keys.contains("e2e-shard")
    let hasTimings = options.passthroughSwitches.keys.contains("e2e-shard-timings")
    guard hasShard else {
      if hasTimings { return (nil, nil, "--e2e-shard-timings requires --e2e-shard=i/N") }
      return (nil, nil, nil)
    }
    guard let raw = options.passthroughSwitches["e2e-shard"].flatMap({ $0 }),
          let shard = E2EShard(spec: raw) else {
      let shown = options.passthroughSwitches["e2e-shard"].flatMap({ $0 }) ?? ""
      return (nil, nil, "invalid --e2e-shard='\(shown)': expected 1-based i/N with 1 <= i <= N")
    }
    guard hasTimings else { return (shard, nil, nil) }
    guard let path = options.passthroughSwitches["e2e-shard-timings"].flatMap({ $0 }) else {
      return (nil, nil, "--e2e-shard-timings requires a file path")
    }
    do {
      let data = try Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
      let durations = try E2EShard.parseDurations(from: data)
      return (shard, durations, nil)
    } catch {
      return (nil, nil, "cannot load --e2e-shard-timings='\(path)': \(error.localizedDescription)")
    }
  }

  // MARK: Run

  func start() {
    Task { @MainActor in await self.run() }
  }

  private func run() async {
    timeline.mark("runnerStarted")
    let all = E2ERegistry.allSuites()
    if spec == "list" {
      writeCatalog(all)
      await finish(exitCode: 0)
      return
    }
    let shardConfig = resolveShardConfig()
    if let error = shardConfig.error {
      await finish(exitCode: 2, note: error)
      return
    }
    activeShard = shardConfig.shard
    let unfiltered = E2ERegistry.select(spec, from: all)
    let fgFiltered = E2ERegistry.select(spec, from: all, foreground: foregroundFilter)
    // `--e2e-foreground=only|skip` that leaves nothing of a selection that matched: nothing to run on that side, a pass.
    if let foregroundFilter, !unfiltered.allSatisfy({ $0.1.isEmpty }), fgFiltered.isEmpty {
      e2eLog.notice("--e2e-foreground=\(foregroundFilter.rawValue, privacy: .public): none of the tests '\(self.spec, privacy: .public)' selects is on that side; nothing to run")
      await finish(exitCode: 0)
      return
    }
    let selection = E2ERegistry.select(spec, from: all, foreground: foregroundFilter,
                                       shard: shardConfig.shard, shardDurations: shardConfig.durations)
    // `--e2e-shard=i/N` with `i > matched count`: valid partition with 0 tests in this shard, a pass.
    if let shard = shardConfig.shard, !fgFiltered.allSatisfy({ $0.1.isEmpty }), selection.isEmpty {
      e2eLog.notice("--e2e-shard=\(shard.description, privacy: .public): no tests assigned to this shard for '\(self.spec, privacy: .public)'; nothing to run")
      await finish(exitCode: 0)
      return
    }
    if selection.isEmpty || selection.allSatisfy({ $0.1.isEmpty }) {
      e2eLog.error("no tests match --e2e=\(self.spec, privacy: .public)")
      writeCatalog(all)
      await finish(exitCode: 2, note: "no tests match '\(spec)'; available: \(all.map(\.name).joined(separator: ", "))")
      return
    }
    if E2EDrivers.shell == nil, let delegate = appDelegate, delegate.appState != nil {
      let adapter = E2EShellAdapter(appDelegate: delegate)
      shellAdapter = adapter
      E2EDrivers.shell = adapter
      e2eLog.notice("using interim E2EShellAdapter over AppState")
    }
    if let fixtures {
      fixturesHealthy = await fixtures.loadConfig()
      if !fixturesHealthy { e2eLog.error("fixture server \(fixtures.baseURL, privacy: .public) unreachable") }
    }
    let total = selection.reduce(0) { $0 + $1.1.count }
    var index = 0
    for (suite, tests) in selection {
      let suiteCtx = E2ESuiteContext(runner: self, suite: suite.name)
      let crashSince = Date().addingTimeInterval(-1)
      let ghostSuiteBefore = environment.ghostKeyEvents.count
      var suiteBlock: (E2EStatus, String)?
      if let setUp = suite.setUp {
        switch await withTimeout(180, { try await setUp(suiteCtx) }) {
        case .finished: break
        case .timedOut: suiteBlock = (.error, "suite setUp timed out")
        case .threw(let e as E2ESkip): suiteBlock = (.skipped, "setUp: \(e.description)")
        case .threw(let e as E2EEnvBlocked): suiteBlock = (.envBlocked, "setUp: \(e.description)")
        case .threw(let e): suiteBlock = (.error, "setUp failed: \(e)")
        }
      }
      for test in tests {
        index += 1
        writeProgress(current: "\(suite.name)/\(test.name)", index: index, total: total, timeout: test.timeout)
        var r: E2ETestResult
        if suiteBlock == nil, let reason = E2EBackground.skipReason(test) {
          r = E2ETestResult(suite: suite.name, name: test.name, status: .envBlocked, reason: reason, startedAt: Date(), durationMs: 0,
                            assertions: [], steps: [], metrics: [], artifacts: [], log: [], tags: test.tags)
        } else if let (status, reason) = suiteBlock {
          r = E2ETestResult(suite: suite.name, name: test.name, status: status, reason: reason, startedAt: Date(), durationMs: 0,
                            assertions: [], steps: [], metrics: [], artifacts: [], log: [], tags: test.tags)
        } else {
          r = await runTest(test, suite: suite, suiteCtx: suiteCtx)
        }
        // Whatever the test's end (passed, failed, timed out, canceled), no key or button it or its cleanups left down
        // reaches the next.
        r.log += await E2EHeldModifiers.releaseLeftovers(after: "\(suite.name)/\(test.name)", outputDirectory: outputDirectory).map { "⚠︎ \($0)" }
        // A screen sampler that couldn't capture on its own connection (once a run): its captures can stall the app.
        r.log += E2EScreenSampler.takeNotes().map { "⚠︎ \($0)" }
        results.append(r)
        if E2EPrivacy.enabled {
          e2eLog.notice("\(r.status.rawValue, privacy: .public) \(suite.name, privacy: .public)/\(test.name, privacy: .public) \(Int(r.durationMs))ms \(r.reason ?? "", privacy: .private)")
        } else {
          e2eLog.notice("\(r.status.rawValue, privacy: .public) \(suite.name, privacy: .public)/\(test.name, privacy: .public) \(Int(r.durationMs))ms \(r.reason ?? "", privacy: .public)")
        }
        writeResults(complete: false)
      }
      if let tearDown = suite.tearDown {
        let cleanup = await withTimeout(60, { await tearDown(suiteCtx) })
        if case .finished = cleanup {} else {
          results.append(E2ETestResult(suite: suite.name, name: "suite cleanup", status: .error,
            reason: "suite cleanup did not finish within 60s", startedAt: Date(), durationMs: 0,
            assertions: [], steps: [], metrics: [], artifacts: [], log: [], tags: ["cleanup"]))
        }
      }
      scanCrashReports(suite: suite.name, since: crashSince)
      reportGhostKeys(suite: suite.name, since: ghostSuiteBefore)
      try? acknowledgedCrashReports.sorted().joined(separator: "\n").write(to: outputDirectory.appendingPathComponent("acknowledged-crashes.txt"), atomically: true, encoding: .utf8)
      writeResults(complete: false)
    }
    await finish(exitCode: exitCode())
  }

  private func requirementProblem(_ test: E2ETestCase) -> (E2EStatus, String)? {
    for req in test.requirements.sorted(by: { $0.rawValue < $1.rawValue }) {
      switch req {
      case .realEngine where engineIsMock: return (.skipped, "requires the Chromium engine (mock engine in use)")
      case .fixtures where fixtures == nil: return (.skipped, "requires --fixtures-url")
      case .fixtures where !fixturesHealthy: return (.error, "fixture server unreachable at \(fixtures!.baseURL)")
      case .shellDriver where E2EDrivers.shell == nil: return (.skipped, "UI hook E2EShellDriving not registered")
      case .commandDriver where E2EDrivers.commands == nil: return (.skipped, "hook E2ECommandDriving not registered")
      case .inProcessGPU where !options.inProcessGPU: return (.skipped, "requires --in-process-gpu for pixel captures")
      // Background mode (someone is using the Mac): a test whose results depend on the app being in front isn't run.
      case .foreground where E2EBackground.enabled:
        return (.envBlocked, "not run in background mode: needs the app in front (.foreground)")
      case .captures where E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures:
        return (.skipped, "pixel checks on window captures; a private run (--e2e-private) takes none without --e2e-private-captures")
      default: continue
      }
    }
    return nil
  }

  private func runTest(_ test: E2ETestCase, suite: E2ESuite, suiteCtx: E2ESuiteContext) async -> E2ETestResult {
    let started = Date()
    let t0 = e2eNowNs()
    if let (status, reason) = requirementProblem(test) {
      return E2ETestResult(suite: suite.name, name: test.name, status: status, reason: reason, startedAt: started, durationMs: 0,
                           assertions: [], steps: [], metrics: [], artifacts: [], log: [], tags: test.tags)
    }
    let ctx = E2EContext(runner: self, suiteContext: suiteCtx, test: test.name)
    // Foreground runs: macOS's Login Items alert about this app, which takes the pointer in the screen's top right, is
    // closed (`E2ELoginItemsAlert`), and every test starts with the real pointer at the same neutral spot (`parkRealPointer`).
    if !E2EBackground.enabled {
      let check = await E2ELoginItemsAlert.close()
      ctx.log(String(format: "Login Items alert check: %.0f ms", check.ms) + (check.note.map { ", \($0)" } ?? ", none showing"))
    }
    if let was = await E2EInput.parkRealPointer() { ctx.log("real pointer parked; it was at \(was)") }
    E2EScreenshotsAppearActive.refresh()
    let ghostBefore = environment.ghostKeyEvents.count
    let lostBefore = lostClicks
    let focusBefore = environment.focusIntervals.count
    let inactiveBefore = environment.ranInactive
    let keyFocusAsksBefore = E2EBackgroundKeyFocus.intercepted
    let droppedClassicBefore = Preferences.droppedClassicSidebarOns
    environment.noteBackgroundActive()   // active already as it starts (background mode)
    let coveredBefore = WindowInput.coveredSpots.count
    let windowsBefore = E2ELeftoverWindows.openAtStart()
    // A body the test before left running (a timeout) can post after its test ended: not this test's refusals.
    _ = E2ERealInput.takeRefusals()
    let transientsBefore = E2ELeftoverWindows.transients()
    // Not in an explicit suite: a relaunch phase (persist-write) leaves its window's layout on purpose for the next
    // launch to find, and the window saves it as it changes.
    let sidebarBefore = suite.explicitOnly ? nil : E2ELeftoverWindows.sidebar()
    // Not in an explicit suite either: a relaunch phase can leave a workspace for the next launch to find.
    let workspacesBefore = suite.explicitOnly ? nil : E2ELeftoverWorkspaces.snapshot()
    let signpost = e2eSignposter.beginInterval("test", id: e2eSignposter.makeSignpostID(), "\(suite.name, privacy: .public)/\(test.name, privacy: .public)")
    let outcome = await withTimeout(test.timeout, {
      self.displayEvidenceEvent("test-start", test: "\(suite.name)/\(test.name)")
      defer {
        ctx.bodyEndedMs = ctx.elapsedMs
        self.displayEvidenceEvent("test-end", test: "\(suite.name)/\(test.name)")
      }
      try await test.body(ctx)
    })
    let outcomeAtMs = ctx.bodyEndedMs ?? ctx.elapsedMs
    e2eSignposter.endInterval("test", signpost)
    // Before the cleanups too: they click and press keys, which a key the body left held would turn into ⌘-clicks.
    for line in await E2EHeldModifiers.releaseLeftovers(after: "\(suite.name)/\(test.name)", outputDirectory: outputDirectory) { ctx.log("⚠︎ \(line)") }
    let cleanupOutcome = await withTimeout(30, { await ctx.runCleanups() })
    if lostClicks > lostBefore { ctx.metric("input.lost_clicks", Double(lostClicks - lostBefore), unit: "count") }
    // Classic sidebar turned on with its switch hidden (tests start as an account without the flag): it stayed off, so
    // the test ran on the sidebar people have, whatever it meant to test.
    let droppedClassic = Preferences.droppedClassicSidebarOns - droppedClassicBefore
    if droppedClassic > 0 {
      ctx.expect(false, "Classic sidebar is turned on only with its switch shown (`classicSidebarOn`, `classicSidebarSwitchShown`)",
                 "\(droppedClassic) turned on while hidden, which did nothing")
    }
    // Background mode: one of Dew's panels took the Mac's keyboard from the app in front (E2EBackgroundKeyFocus): the
    // user's typing went to this run. A failure of the test it happened in, whatever the test checked.
    if E2EBackground.enabled {
      if E2EBackgroundKeyFocus.intercepted > keyFocusAsksBefore {
        ctx.metric("background.key_focus_asks", Double(E2EBackgroundKeyFocus.intercepted - keyFocusAsksBefore), unit: "count")
      }
      for leak in await E2EBackgroundKeyFocus.drainLeaks() {
        ctx.expect(false, "background mode: Dew's windows leave the Mac's keyboard with the app in front", leak)
      }
    }
    // Background mode: the test tried to post input through the window server, the Mac's one pointer and keyboard
    // (`E2ERealInput` refused it). A failure of the test, whatever it checked: a test that posts real input needs
    // `.foreground`, which background mode doesn't run.
    for refusal in E2ERealInput.takeRefusals() {
      ctx.expect(false, "background mode posts no real input (a test that posts it needs .foreground)", refusal)
    }
    let ghostKeys = environment.ghostKeyEvents.count - ghostBefore
    if ghostKeys > 0 {
      let classes = environment.ghostKeyEvents.suffix(ghostKeys).map(\.className)
      ctx.metric("ghost_key_events", Double(ghostKeys), unit: "count")
      ctx.log("⚠︎ engine-owned window became key \(ghostKeys)× (\(Set(classes).sorted().joined(separator: ","))) — reported once per suite")
    }
    var status: E2EStatus
    var reason: String?
    let anyFailed = ctx.assertions.contains { !$0.passed }
    switch outcome {
    case .finished: status = anyFailed ? .failed : .passed
    case .timedOut: status = .failed; reason = "timed out after \(Int(test.timeout))s"
    case .threw(let e as E2ESkip): status = anyFailed ? .failed : .skipped; reason = e.description
    case .threw(let e as E2EEnvBlocked): status = .envBlocked; reason = e.description
    case .threw(let e as E2EFailure): status = .failed; reason = e.description
    case .threw(let e): status = .error; reason = "\(type(of: e)): \(e)"
    }
    // Captures that stopped being what they claim (a 2x pixel run's window back at 1x, `PixelScreen.grabbed`): neither a
    // pass nor a failure on them says anything about the app.
    if let why = ctx.environmentBlock, [.passed, .failed, .error].contains(status) {
      status = .envBlocked
      reason = why
    }
    if status == .failed && reason == nil { reason = ctx.assertions.first { !$0.passed }.map { $0.description + ($0.detail.map { " — \($0)" } ?? "") } }
    // A test that fails on purpose (the runner's own checks): its failure is the pass.
    if test.expectsFailure {
      switch status {
      case .failed, .error: status = .passed; reason = "failed on purpose: \(reason ?? "")"
      case .passed: status = .failed; reason = "meant to fail, but passed"
      default: break
      }
    }
    // Results under a focus steal are unreliable (clicks activate instead of clicking, keys go elsewhere) — but only
    // for the input that was actually in flight: a failure becomes ENV only when the failing step sent real input (or
    // ran under the inactive-app guard) and the app was inactive around it. The evidence goes into the result.
    // Background mode with Dew the active app after all for part of the test: that part didn't run in the background.
    if E2EBackground.enabled {
      let activeMs = environment.backgroundActiveMs(from: t0, to: e2eNowNs())
      if activeMs > 0 {
        ctx.log(String(format: "⚠︎ background mode, but Dew was the active app for %.0f ms of this test (macOS gave it the front): that part didn't run in the background", activeMs))
        ctx.metric("background.active_ms", activeMs, unit: "ms")
      }
    }
    if environment.ranInactive > inactiveBefore {
      let alerts = Set(E2EEnvironment.systemAlertsOnScreen()).sorted().joined(separator: ",")
      ctx.log("⚠︎ ran while the app was inactive (frontmost \(environment.frontmostAppDescription); alerts: \(alerts.isEmpty ? "none" : alerts)) — --e2e-allow-inactive")
    }
    var focusEvidence: E2EFocusEvidence?
    let focusSignals = environment.focusIntervals.count > focusBefore || environment.focusIntervals.last?.endNs == nil && !environment.focusIntervals.isEmpty
      || environment.ranInactive > inactiveBefore || ctx.assertions.contains { $0.appActive == false }
    // Not in background mode, where the app is never active and the tests that need it in front aren't run: there a
    // failure is a failure (a test that fails only because the app isn't in front needs `.foreground`).
    if status == .failed || status == .error, focusSignals, !E2EBackground.enabled {
      let failAt = outcome.isTimeout ? test.timeout * 1000 : outcomeAtMs
      let evidence = focusAttribution(ctx, fallbackFailureMs: failAt)
      focusEvidence = evidence
      ctx.log("focus evidence: \(evidence.verdict)")
      // Dew behind at the failure because the test put it there (a test of what Dew does in the background): the
      // inactivity is the test's own, so the failure is too. Read from the failure the evidence is about.
      if evidence.behindOnPurpose { ctx.log("focus: Dew was behind on purpose (the test put it there): the failure stays the test's") }
      if evidence.neededForeground && evidence.focusLost && !evidence.behindOnPurpose {
        status = .envBlocked
        reason = "\(evidence.verdict); failure not attributable — \(reason ?? "")"
      }
    }
    // Background mode's pointer, for a failure that waited on a hover.
    if status == .failed || status == .error, E2EBackground.enabled {
      ctx.log("background pointer: \(E2EVirtualPointer.describe())")
    }
    // A hover that went to another app's window (`WindowInput.coveredSpots`): what it was for can't have happened.
    if status == .failed || status == .error, !E2EBackground.enabled, WindowInput.coveredSpots.count > coveredBefore {
      let spots = Array(WindowInput.coveredSpots.dropFirst(coveredBefore))
      let shown = spots.prefix(3).joined(separator: ", ") + (spots.count > 3 ? " (+\(spots.count - 3))" : "")
      ctx.log("⚠︎ the real pointer's spot belonged to another app's window: \(shown)")
      status = .envBlocked
      reason = "hover went to another app's window (\(shown)); failure not attributable — \(reason ?? "")"
    }
    // Cleanup failures are real failures even when the test body lost foreground focus.
    if case .finished = cleanupOutcome {} else {
      status = .error
      reason = "test cleanup did not finish within 30s" + (reason.map { "; body: \($0)" } ?? "")
    }
    if (status == .failed || status == .error), let w = ctx.guardWindow ?? NSApp.keyWindow {
      ctx.capture(w, "failure")
    }
    // After the failure's capture, which shows them.
    for line in await E2ELeftoverWindows.closeLeftovers(after: "\(suite.name)/\(test.name)", before: windowsBefore + ctx.keptOpenWindows.map(E2ELeftoverWindows.Window.init),
                                                        outputDirectory: outputDirectory) { ctx.log("⚠︎ \(line)") }
    for line in await E2ELeftoverWindows.closeTransients(after: "\(suite.name)/\(test.name)", before: transientsBefore,
                                                         outputDirectory: outputDirectory) { ctx.log("⚠︎ \(line)") }
    for line in E2ELeftoverWindows.restoreSidebar(after: "\(suite.name)/\(test.name)", before: sidebarBefore) { ctx.log("⚠︎ \(line)") }
    for line in E2ELeftoverWorkspaces.report(after: "\(suite.name)/\(test.name)", before: workspacesBefore) { ctx.log("⚠︎ \(line)") }
    return E2ETestResult(suite: suite.name, name: test.name, status: status, reason: reason, startedAt: started,
                         durationMs: Double(e2eNowNs() - t0) / 1e6,
                         fixedSleepMs: ctx.fixedSleepMs, fixedSleepCount: ctx.fixedSleepCount,
                         assertions: ctx.assertions, steps: ctx.steps, metrics: ctx.metrics,
                         artifacts: ctx.artifacts, log: ctx.logLines, tags: test.tags, focusEvidence: focusEvidence)
  }

  private func focusAttribution(_ ctx: E2EContext, fallbackFailureMs: Double) -> E2EFocusEvidence {
    func ms(_ ns: UInt64) -> Double { (Double(ns) - Double(ctx.startNs)) / 1e6 }
    let now = ctx.elapsedMs
    return E2EFocusAttribution.evaluate(
      assertions: ctx.assertions, steps: ctx.steps, openStep: ctx.openStep, fallbackFailureMs: fallbackFailureMs,
      inputs: E2EInput.dispatchLog.map { (ms($0.ns), $0.keyboard) },
      inactiveGuardRuns: environment.inactiveGuardRuns.map(ms),
      focusLosses: environment.focusIntervals.map { (ms($0.startNs), $0.endNs.map(ms) ?? now, $0.endNs == nil, $0.frontmost, $0.ownApp) },
      handedOff: Set(environment.focusIntervals.indices.filter { environment.focusIntervals[$0].handedOff }))
  }

  // MARK: Ghost-key summary (engine windows must never become key)

  private func reportGhostKeys(suite: String, since: Int) {
    let events = environment.ghostKeyEvents.dropFirst(since)
    guard !events.isEmpty, !engineIsMock else { return }
    let unexpected = events.filter { !$0.intentional }
    let flips = events.count - unexpected.count
    let classes = Dictionary(grouping: unexpected, by: \.className).map { "\($0.key)×\($0.value.count)" }.sorted()
    let ok = unexpected.isEmpty
    results.append(E2ETestResult(suite: suite, name: "no engine-owned window became key", status: ok ? .passed : .failed,
                                 reason: ok ? nil : "\(unexpected.count) unexpected ghost/engine window key events (\(classes.joined(separator: ", ")))",
                                 startedAt: Date(), durationMs: 0,
                                 assertions: [E2EAssertion(description: "engine-owned windows never become key outside activate()", passed: ok,
                                                           detail: ok ? nil : classes.joined(separator: ", "), atMs: 0)],
                                 steps: [], metrics: [.single("ghost_key_unexpected", Double(unexpected.count), unit: "count"),
                                                      .single("ghost_key_activation_flips", Double(flips), unit: "count")],
                                 artifacts: [],
                                 log: ["\(flips) key-window flips from activate() → makeChromeLastActive (each flip resigns our window's key status)"]
                                   + environment.ghostKeyDetails, tags: ["ghost-key"]))
  }

  /// Second copies of the app a test opens through LaunchServices (`open -n`), each by its own profile folder: a run
  /// that ends before a test's clean-up (a timeout's kill) would leave them up, so scripts/run-e2e.sh ends any process
  /// still naming one of these in --user-data-dir once the launch is over (started-copies.txt).
  func startedCopy(profile: URL) {
    let file = outputDirectory.appendingPathComponent("started-copies.txt")
    let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "") + profile.standardizedFileURL.path + "\n"
    try? lines.write(to: file, atomically: true, encoding: .utf8)
  }

  /// Intentional renderer crashes: reports named "Dew Helper (Renderer)…" whose crash time falls in a window are
  /// ignored by both scans (scripts/run-e2e.sh reads acknowledged-crash-windows.txt). Nothing is ever deleted.
  private(set) var rendererCrashWindows: [(Date, Date)] = []
  func acknowledgeRendererCrashes(from: Date, to: Date) {
    rendererCrashWindows.append((from, to))
    let lines = rendererCrashWindows.map { "\(Int($0.0.timeIntervalSince1970)) \(Int($0.1.timeIntervalSince1970))" }.joined(separator: "\n")
    try? (lines + "\n").write(to: outputDirectory.appendingPathComponent("acknowledged-crash-windows.txt"), atomically: true, encoding: .utf8)
  }
  private func isAcknowledged(_ url: URL) -> Bool {
    // A renderer crash caused on purpose (chrome://crash → CrashIntentionally) is never a finding.
    if url.lastPathComponent.contains("Renderer"), let text = try? String(contentsOf: url, encoding: .utf8), text.contains("CrashIntentionally") { return true }
    guard url.lastPathComponent.contains("Renderer"),
          let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
    return rendererCrashWindows.contains { m >= $0.0 && m <= $0.1 }
  }

  // MARK: Crash reports

  private func scanCrashReports(suite: String, since: Date) {
    let reports = E2EEnvironment.crashReports(since: since)
    guard !reports.isEmpty else { return }
    let dir = outputDirectory.appendingPathComponent("crash", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var copied: [String] = []
    for r in reports where !crashReports.contains(r.lastPathComponent) && !acknowledgedCrashReports.contains(r.lastPathComponent) && !isAcknowledged(r) {
      if E2EPrivacy.enabled {
        copied.append(r.lastPathComponent + " (not copied: private run)")   // stays in ~/Library/Logs/DiagnosticReports
      } else {
        try? FileManager.default.copyItem(at: r, to: dir.appendingPathComponent(r.lastPathComponent))
        copied.append("crash/" + r.lastPathComponent)
      }
      crashReports.append(r.lastPathComponent)
    }
    guard !copied.isEmpty else { return }
    results.append(E2ETestResult(suite: suite, name: "no crash reports", status: .failed,
                                 reason: "\(copied.count) new Dew crash/hang report(s) during suite", startedAt: Date(), durationMs: 0,
                                 assertions: [E2EAssertion(description: "no new ~/Library/Logs/DiagnosticReports/Dew*", passed: false,
                                                           detail: copied.joined(separator: ", "), atMs: 0)],
                                 steps: [], metrics: [], artifacts: E2EPrivacy.enabled ? [] : copied, log: [], tags: ["crash"]))
  }

  // MARK: Output

  private func summary() -> [String: Int] {
    var s: [String: Int] = [:]
    for r in results { s[r.status.rawValue, default: 0] += 1 }
    s["total"] = results.count
    return s
  }

  private func exitCode() -> Int32 {
    if results.contains(where: { $0.status == .failed || $0.status == .error }) { return 1 }
    if results.contains(where: { $0.status == .envBlocked }) { return 3 }
    return 0
  }

  private func environmentInfo() -> E2EEnvironmentInfo {
    let bundle = Bundle.main
    let version = "\(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "?") (\(bundle.object(forInfoDictionaryKey: "CFBundleVersion") ?? "?"))"
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var model = [CChar](repeating: 0, count: max(1, size))
    sysctlbyname("hw.model", &model, &size, nil, 0)
    return E2EEnvironmentInfo(appVersion: version, engine: engine.versionDescription, engineIsMock: engineIsMock,
                              macOS: ProcessInfo.processInfo.operatingSystemVersionString, arguments: CommandLine.arguments,
                              pid: ProcessInfo.processInfo.processIdentifier, fixturesURL: fixtures?.baseURL.absoluteString,
                              inProcessGPU: options.inProcessGPU, hardware: cString(model), backdrop: E2EBackdropPath.current)
  }

  private func writeResults(complete: Bool, exitCode code: Int32? = nil) {
    var run = E2ERunResult(requested: spec, shard: activeShard?.description, startedAt: runStart, finishedAt: complete ? Date() : nil,
                           durationMs: Double(e2eNowNs() - runStartNs) / 1e6, environment: environmentInfo(), tests: results,
                           crashReports: crashReports, launch: timeline.relative(), summary: summary(), exitCode: code ?? exitCode(),
                           complete: complete)
    if E2EPrivacy.enabled { run = E2EPrivacy.scrub(run, library: appDelegate?.appState?.library) }
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    enc.dateEncodingStrategy = .iso8601
    enc.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
    if let data = try? enc.encode(run) {
      try? data.write(to: outputDirectory.appendingPathComponent("results.json"), options: .atomic)
    }
  }

  /// `progress.json`, read by run-e2e.sh: the test now running, its place in the run, and its own timeout (so the launch's
  /// limit can make room for a long test that starts late in the run).
  private func writeProgress(current: String, index: Int, total: Int, timeout: TimeInterval? = nil) {
    var obj: [String: Any] = ["current": current, "index": index, "total": total, "time": Date().timeIntervalSince1970]
    if let timeout { obj["timeout"] = timeout }
    if let data = try? JSONSerialization.data(withJSONObject: obj) {
      try? data.write(to: outputDirectory.appendingPathComponent("progress.json"), options: .atomic)
    }
  }

  private func writeCatalog(_ suites: [E2ESuite]) {
    let cat = suites.map { s -> [String: Any] in
      // foregroundFilter: this app takes `--e2e-foreground=only|skip` (the host's split runs check for it).
      // shardFilter: this app takes `--e2e-shard=i/N` (and optional `--e2e-shard-timings=PATH`).
      ["suite": s.name, "explicitOnly": s.explicitOnly, "summary": s.summary, "foregroundFilter": true, "shardFilter": true,
       "tests": s.tests.map { ["name": $0.name, "tags": $0.tags, "timeout": $0.timeout, "requires": $0.requirements.map(\.rawValue).sorted()] }]
    }
    if let data = try? JSONSerialization.data(withJSONObject: cat, options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: outputDirectory.appendingPathComponent("catalog.json"), options: .atomic)
    }
  }

  // MARK: Exit

  /// Set by a test (quit-clean suite): after results are written the app quits through the real ⌘Q path instead of
  /// the runner's exit; scripts/run-e2e.sh times the exit and checks for crash reports of this pid.
  private(set) var realQuitRequested = false
  /// How the real quit comes: ⌘Q, a quit Apple event from another process, as macOS sends it as the Mac logs out
  /// (`kAEQuitReason`) or as the Dock and scripts do (no reason): the quit-logout and quit-event suites; or the close
  /// light of the last browser window, which closes the mini-windows too and AppKit then quits (quit-close-light).
  /// `systemClose`: the window's own close request (`performClose`), as the system's close button in full screen and a
  /// script's `close window` send it (quit-system-close).
  /// `terminate`: `NSApp.terminate` from inside the app, as Sparkle's installer quits for Restart to update.
  enum RealQuit { case commandQ, appleEvent(reason: OSType?), closeLight, systemClose, terminate }
  private var realQuit = RealQuit.commandQ
  func requestRealQuit(_ how: RealQuit = .commandQ) {
    realQuitRequested = true
    realQuit = how
  }

  /// Set by a test (a crash phase: `dew-agent-crash-write`): after results are written the app neither quits nor saves
  /// anything more. It keeps running as it is, its work going, and writes `kill-requested`; scripts/run-e2e.sh then
  /// SIGKILLs this pid, as a crash or a force quit ends Dew, and the next launch on the profile finds what that left.
  /// Only in a launch the script started to end in the kill (`--e2e-kill-expected`, its spec's `PHASE_KILL`): a name
  /// pattern that picks a crash suite up with others (`dew-agent-*`) runs them as one ordinary launch.
  private(set) var killRequested = false
  var killExpected: Bool { options.passthroughSwitches.keys.contains("e2e-kill-expected") }
  func requestKill() { killRequested = killExpected }

  private func quitForReal(code: Int32) async {
    let epochMs = Int(Date().timeIntervalSince1970 * 1000)
    try? "\(epochMs)\n".write(to: outputDirectory.appendingPathComponent("quit-requested"), atomically: true, encoding: .utf8)
    // Which quit suite: the script names its checks after it.
    try? "\(spec)\n".write(to: outputDirectory.appendingPathComponent("quit-suite"), atomically: true, encoding: .utf8)
    Thread.detachNewThread { Thread.sleep(forTimeInterval: 60); _exit(98) }   // never hang the caller forever
    if case .appleEvent(let reason) = realQuit { return sendQuitAppleEvent(reason: reason) }
    if case .closeLight = realQuit {
      try? "close light\n".write(to: outputDirectory.appendingPathComponent("quit-close-light-sent"), atomically: true, encoding: .utf8)
      // What the close light calls (`TrafficLightsView`): the last window closes everything, then AppKit quits.
      guard let windows = appDelegate?.services?.windows, let app = windows.open.first(where: { !$0.isClosed }) else { exit(code) }
      windows.close(app)
      return
    }
    if case .terminate = realQuit {
      try? "terminate\n".write(to: outputDirectory.appendingPathComponent("quit-terminate-sent"), atomically: true, encoding: .utf8)
      NSApp.terminate(nil)
      return
    }
    if case .systemClose = realQuit {
      try? "system close\n".write(to: outputDirectory.appendingPathComponent("quit-system-close-sent"), atomically: true, encoding: .utf8)
      // What the system's close button sends: the window's close request, not Dew's own close.
      guard let window = appDelegate?.services?.windows.open.first(where: { !$0.isClosed })?.window else { exit(code) }
      window.performClose(nil)
      return
    }
    guard let w = appDelegate?.mainWindowController?.window ?? NSApp.keyWindow else { exit(code) }
    try? await environment.ensureForeground(w)
    let monitor = appDelegate?.commandSystem?.monitor
    let observedBefore = monitor?.observedKeyDowns ?? 0
    let missedBefore = monitor?.missedByMonitors ?? 0
    if options.passthroughSwitches.keys.contains("e2e-quit-fullscreen-exit"), w.styleMask.contains(.fullScreen) {
      w.toggleFullScreen(nil)
    }
    // Quit guard: the first ⌘Q shows "Quitting Dew?", a second within 1 s quits (double tap).
    await E2EInput.press("q", modifiers: .command, in: w)
    await E2EInput.settle(0.15)
    await E2EInput.press("q", modifiers: .command, in: w)
    // Preserve event-path evidence if AppKit drops input during a full-screen transition.
    let dispatch: [String: Any] = [
      "observedKeyDowns": (monitor?.observedKeyDowns ?? 0) - observedBefore,
      "fallbackEvents": (monitor?.missedByMonitors ?? 0) - missedBefore,
      "appActive": NSApp.isActive, "mainWindowKey": w.isKeyWindow,
      "fullScreen": w.styleMask.contains(.fullScreen),
      "quitConfirmationVisible": monitor?.pipeline.env.modals.modal == .quitting,
    ]
    if let data = try? JSONSerialization.data(withJSONObject: dispatch, options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: outputDirectory.appendingPathComponent("quit-dispatch.json"))
    }
    // The app now terminates through NSApplication.terminate → applicationWillTerminate → engine shutdown.
  }

  /// Sends this app a quit Apple event from another process (osascript, so the reply comes as it would to loginwindow:
  /// from inside the app, waiting for it would block the run loop the quit needs). The child writes the reply's error,
  /// or the send's, to `quit-event-reply.json`; scripts/run-e2e.sh checks it once the app has exited.
  private func sendQuitAppleEvent(reason: OSType?) {
    let script = outputDirectory.appendingPathComponent("quit-event.js")
    let reply = outputDirectory.appendingPathComponent("quit-event-reply.json")
    try? Self.quitEventScript.write(to: script, atomically: true, encoding: .utf8)
    try? "\(reason.map(PowerOffQuit.describe) ?? "none")\n".write(to: outputDirectory.appendingPathComponent("quit-event-sent"),
                                                                 atomically: true, encoding: .utf8)
    FileManager.default.createFile(atPath: reply.path, contents: nil)
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    child.arguments = ["-l", "JavaScript", script.path, "\(ProcessInfo.processInfo.processIdentifier)", "\(reason ?? 0)"]
    child.standardOutput = try? FileHandle(forWritingTo: reply)
    child.standardError = FileHandle.nullDevice
    do { try child.run() } catch { try? "{\"launchError\": \"\(error)\"}".write(to: reply, atomically: true, encoding: .utf8) }
  }

  private static let quitEventScript = """
    ObjC.import('Foundation');
    function run(argv) {
      const pid = Number(argv[0]), reason = Number(argv[1]);
      const target = $.NSAppleEventDescriptor.descriptorWithProcessIdentifier(pid);
      // aevt/quit; kAutoGenerateReturnID, kAnyTransactionID; the reason in kAEQuitReason ('why?').
      const event = $.NSAppleEventDescriptor.appleEventWithEventClassEventIDTargetDescriptorReturnIDTransactionID(
        0x61657674, 0x71756974, target, -1, 0);
      if (reason) event.setAttributeDescriptorForKeyword($.NSAppleEventDescriptor.descriptorWithTypeCode(reason), 0x7768793F);
      const started = Date.now(), error = Ref();
      const reply = event.sendEventWithOptionsTimeoutError(3, 30, error);   // waitForReply
      const result = {reason, replyMs: Date.now() - started, replyError: null, sendError: null};
      if (reply && !reply.isNil()) {
        const number = reply.paramDescriptorForKeyword(0x6572726E);   // keyErrorNumber
        result.replyError = number && !number.isNil() ? number.int32Value : 0;
      } else {
        result.sendError = error[0] && !error[0].isNil() ? Number(error[0].code) : 'no reply';
      }
      return JSON.stringify(result);
    }
    """

  private func displayEvidenceEvent(_ event: String, test: String) {
    guard CommandLine.arguments.contains("--e2e-display-evidence") else { return }
    let file = outputDirectory.appendingPathComponent("display-tests.tsv")
    let prefix = "--e2e-front-display="
    let expected = CommandLine.arguments.first { $0.hasPrefix(prefix) }
      .flatMap { UUID(uuidString: String($0.dropFirst(prefix.count))) }
    var key = NSApp.keyWindow == nil ? "none" : "other"
    if let expected, let number = NSApp.keyWindow?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
       number.uint32Value == CGMainDisplayID(),
       let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
       UUID(uuidString: CFUUIDCreateString(nil, uuid) as String) == expected {
      key = "primary"
    }
    let line = "\(e2eNowNs())\t\(event)\t\(test)\t\(NSApp.isActive)\t\(environment.focusIntervals.count)\t\(key)\n"
    if let handle = try? FileHandle(forWritingTo: file) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data(line.utf8))
    } else {
      try? line.write(to: file, atomically: true, encoding: .utf8)
    }
  }

  private func finish(exitCode code: Int32, note: String? = nil) async {
    guard !finished else { return }
    finished = true
    E2EHiddenDisplay.current?.finish()
    displayEvidenceEvent("finish", test: "-")
    if let note { e2eLog.error("\(note, privacy: .public)") }
    writeResults(complete: true, exitCode: code)
    try? "\(code)\n".write(to: outputDirectory.appendingPathComponent("done"), atomically: true, encoding: .utf8)
    if killRequested {
      // No applicationWillTerminate, no engine shutdown, no browser closed: nothing a quit would do. The script kills
      // this pid within a second of the marker; if it never does, the launch ends on its own and the script says so.
      let notKilled = outputDirectory.appendingPathComponent("kill-not-received")
      Thread.detachNewThread {
        Thread.sleep(forTimeInterval: 30)
        try? "no SIGKILL 30 s after kill-requested\n".write(to: notKilled, atomically: true, encoding: .utf8)
        _exit(4)
      }
      let epochMs = Int(Date().timeIntervalSince1970 * 1000)
      try? "\(epochMs)\n".write(to: outputDirectory.appendingPathComponent("kill-requested"), atomically: true, encoding: .utf8)
      return
    }
    if realQuitRequested {
      for (_, o) in retained { (o as? E2EBrowser)?.handle.close(force: true) }
      retained.removeAll()
      await quitForReal(code: code)
      return
    }
    // Hard deadline: never hang the caller if Chromium teardown stalls.
    let deadline = options.passthroughSwitches["e2e-exit-timeout"].flatMap { $0 }.flatMap(Double.init) ?? 20
    let forcedExitMarker = outputDirectory.appendingPathComponent("shutdown-forced")
    Thread.detachNewThread {
      Thread.sleep(forTimeInterval: deadline)
      try? "watchdog\n".write(to: forcedExitMarker, atomically: true, encoding: .utf8)
      _exit(4)
    }
    for (_, o) in retained { (o as? E2EBrowser)?.handle.close(force: true) }
    retained.removeAll()
    // Quit like the app does (flush state) without the ⌘Q guard: NSApp.terminate would consult
    // applicationShouldTerminate with whatever NSApp.currentEvent happens to be.
    appDelegate?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
    if !engineIsMock {
      let outcome = await withTimeout(deadline - 2, { await self.engine.shutdown() })
      guard case .finished = outcome else {
        try? "engine shutdown timed out\n".write(to: forcedExitMarker, atomically: true, encoding: .utf8)
        exit(4)
      }
    }
    exit(code)
  }
}

// MARK: - Timeout helper

/// The narrow ENV rule: a failure is attributed to the environment only when the failing step depended on
/// the foreground (it sent real key / mouse input, or the per-step guard let it run while the app was inactive) AND the
/// app was inactive around it (a resign-active interval overlapping the step, a guard pass while inactive, or the app
/// inactive when the assertion failed). Times are ms since the test started. A resign-active blip over before the
/// frontmost app was sampled, with the app itself frontmost by then, isn't a focus loss: nothing is known to have taken
/// the front, and it gave it back within `selfBlipMs` (guide-show: 34 ms "→ Dew" on an otherwise idle host). Nor is a
/// stretch Dew gave the front away itself (`handedOff`: indices into `focusLosses`), up to another app taking it: the
/// failure is then Dew's or the test's, as with `behindOnPurpose`.
enum E2EFocusAttribution {
  static let margin: Double = 250
  /// The frontmost app is sampled 200 ms after the app resigns active (E2EEnvironment.appResigned).
  static let selfBlipMs: Double = 200

  static func evaluate(assertions: [E2EAssertion], steps: [E2EStepRecord], openStep: (name: String, startMs: Double)?,
                       fallbackFailureMs: Double, inputs: [(atMs: Double, keyboard: Bool)], inactiveGuardRuns: [Double],
                       focusLosses: [(startMs: Double, endMs: Double, ongoing: Bool, frontmost: String, ownApp: Bool)],
                       handedOff: Set<Int> = []) -> E2EFocusEvidence {
    let failed = assertions.first { !$0.passed }
    let failAt = failed?.atMs ?? fallbackFailureMs
    var stepName: String?
    var start: Double
    if let step = steps.first(where: { !$0.passed && $0.startMs <= failAt + 1 && failAt <= $0.startMs + $0.durationMs + 1 }) {
      stepName = step.name
      start = step.startMs
    } else if let openStep, openStep.startMs <= failAt {
      stepName = openStep.name
      start = openStep.startMs
    } else {
      // Outside steps: the stretch since the previous step ended.
      start = steps.map { $0.startMs + $0.durationMs }.filter { $0 <= failAt }.max() ?? 0
    }
    let lo = max(0, start - margin), hi = failAt + margin
    let window = inputs.filter { (lo...hi).contains($0.atMs) }
    let keys = window.filter(\.keyboard).count
    let guardTimes = inactiveGuardRuns.filter { (lo...hi).contains($0) }
    let guards = guardTimes.count
    let handOffs = focusLosses.indices.filter(handedOff.contains).map { focusLosses[$0] }
    func inHandOff(_ t: Double) -> Bool { handOffs.contains { $0.startMs <= t && t <= $0.endMs } }
    let around = focusLosses.indices.filter { focusLosses[$0].startMs <= hi && focusLosses[$0].endMs >= lo }
    func selfBlip(_ l: (startMs: Double, endMs: Double, ongoing: Bool, frontmost: String, ownApp: Bool)) -> Bool {
      l.ownApp && !l.ongoing && l.endMs - l.startMs < selfBlipMs
    }
    let losses = around.filter { !selfBlip(focusLosses[$0]) && !handedOff.contains($0) }
    let lossText = around.map { i in
      let l = focusLosses[i]
      return String(format: "%.0f–%@ ms → %@", l.startMs, l.ongoing ? "…" : String(format: "%.0f", l.endMs), l.frontmost)
        + (selfBlip(l) ? " (not counted: in front again before the check)" : handedOff.contains(i) ? " (not counted: Dew gave it the front)" : "")
    }
    let needed = !window.isEmpty || guards > 0
    let lost = !losses.isEmpty || guardTimes.contains { !inHandOff($0) } || failed?.appActive == false && !inHandOff(failAt)
    let place = stepName.map { "step '\($0)'" } ?? String(format: "%.0f–%.0f ms", start, failAt)
    let input = "\(keys) key / \(window.count - keys) mouse events, \(guards) inactive guard passes"
    let focus = losses.isEmpty ? (failed?.appActive == false ? "app inactive at the failure" : "no focus loss in it")
        + (lossText.isEmpty ? "" : "; app inactive " + lossText.joined(separator: "; "))
      : "app inactive " + lossText.joined(separator: "; ")
    let behindOnPurpose = failed?.behindOnPurpose == true
    let verdict = needed && lost && !behindOnPurpose
      ? "env-blocked: \(place) sent \(input); \(focus)"
      : needed && lost ? "kept: \(place) sent \(input); \(focus), behind because the test put it there"
      : "kept: \(place) — \(needed ? input : "no real input / guard passes") and \(lost || !lossText.isEmpty ? focus : "no focus loss around it")"
    return E2EFocusEvidence(failureAtMs: failAt, step: stepName, windowMs: [lo, hi], keyEvents: keys, mouseEvents: window.count - keys,
                            inactiveGuardRuns: guards, focusLosses: lossText, appActiveAtFailure: failed?.appActive, neededForeground: needed,
                            focusLost: lost, behindOnPurpose: behindOnPurpose, verdict: verdict)
  }
}

enum E2EOutcome {
  case finished, threw(Error), timedOut
  var isTimeout: Bool { if case .timedOut = self { return true }; return false }
}

@MainActor
private final class E2EOnce {
  var done = false
  var timer: Task<Void, Never>?
  var work: Task<Void, Never>?
  func claim() -> Bool { if done { return false }; done = true; return true }
}

/// Races `body` against a timer. A body that never returns is abandoned (tests must not rely on cancellation).
@MainActor
func withTimeout(_ seconds: TimeInterval, _ body: @escaping @MainActor @Sendable () async throws -> Void) async -> E2EOutcome {
  await withCheckedContinuation { (cont: CheckedContinuation<E2EOutcome, Never>) in
    let once = E2EOnce()
    once.work = Task { @MainActor in
      do {
        try await body()
        if once.claim() { once.timer?.cancel(); cont.resume(returning: .finished) }
      } catch {
        if once.claim() { once.timer?.cancel(); cont.resume(returning: .threw(error)) }
      }
    }
    once.timer = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(max(0.01, seconds) * 1e9))
      if once.claim() { once.work?.cancel(); cont.resume(returning: .timedOut) }
    }
  }
}
