#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import os

struct E2EFailure: Error, CustomStringConvertible { var description: String }
struct E2ESkip: Error, CustomStringConvertible { var description: String }
struct E2EEnvBlocked: Error, CustomStringConvertible { var description: String }

/// Monotonic clock in nanoseconds (mach absolute time via DispatchTime).
@inline(__always) func e2eNowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

let e2eSignposter = OSSignposter(subsystem: "com.dewbrowser.macos.e2e", category: .pointsOfInterest)
let e2eLog = Logger(subsystem: "com.dewbrowser.macos.e2e", category: "runner")

/// Per-suite shared state (suite-level setUp/tearDown can stash windows, probes, …).
@MainActor
final class E2ESuiteContext {
  let runner: E2ERunner
  let suite: String
  var storage: [String: Any] = [:]
  init(runner: E2ERunner, suite: String) { self.runner = runner; self.suite = suite }
}

/// The DSL handed to each test body.
@MainActor
final class E2EContext {
  let runner: E2ERunner
  let suiteContext: E2ESuiteContext
  let suite: String
  let test: String
  let startNs = e2eNowNs()
  let startedAt = Date()

  private(set) var assertions: [E2EAssertion] = []
  private(set) var steps: [E2EStepRecord] = []
  private(set) var metrics: [E2EMetric] = []
  private(set) var artifacts: [String] = []
  private(set) var logLines: [String] = []
  /// Cumulative fixed `sleep(_:)` duration and call count for this test (poll waits excluded).
  private var fixedSleepTracker = E2EFixedSleepTracker()
  var fixedSleepMs: Double { fixedSleepTracker.totalMs }
  var fixedSleepCount: Int { fixedSleepTracker.count }
  /// When set, every step re-checks that the app is active and this window is key.
  var guardWindow: NSWindow?
  /// A browser window this test leaves open on purpose (a relaunch's `persist-write`: open at quit, for the next launch
  /// to restore): the runner doesn't close it after the test (`E2ELeftoverWindows`).
  var keptOpenWindows: [AppState] = []
  /// Things to clean up when the test ends (browsers, windows, observers).
  private var cleanups: [@MainActor () async -> Void] = []
  /// Run after every `onCleanup` body, in the order they were added (`onLateCleanup`).
  private var lateCleanups: [@MainActor () async -> Void] = []
  /// The step running now (a step cut short by the test timeout never gets a record).
  private(set) var openStep: (name: String, startMs: Double)?
  /// Set when the test body returns or throws (the timeout doesn't cancel it).
  var bodyEndedMs: Double?
  /// Why this test's result can't count, found without stopping it (`blockEnvironment`): the runner ends it ENV whether
  /// its body passed or failed. The first reason is kept.
  private(set) var environmentBlock: String?

  init(runner: E2ERunner, suiteContext: E2ESuiteContext, test: String) {
    self.runner = runner
    self.suiteContext = suiteContext
    self.suite = suiteContext.suite
    self.test = test
  }

  var elapsedMs: Double { Double(e2eNowNs() - startNs) / 1e6 }
  var fixtures: E2EFixtures? { runner.fixtures }
  var env: E2EEnvironment { runner.environment }

  // MARK: Logging & artifacts

  func log(_ message: String) {
    let line = String(format: "%8.1fms ", elapsedMs) + message
    logLines.append(line)
    if E2EPrivacy.enabled {
      e2eLog.info("[\(self.suite, privacy: .public)/\(self.test, privacy: .public)] \(message, privacy: .private)")
    } else {
      e2eLog.info("[\(self.suite, privacy: .public)/\(self.test, privacy: .public)] \(message, privacy: .public)")
    }
  }

  /// Directory for this test's artifacts (created lazily).
  var artifactDirectory: URL {
    let dir = runner.outputDirectory.appendingPathComponent("artifacts", isDirectory: true)
      .appendingPathComponent(E2EContext.directoryName("\(suite)-\(test)"), isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  /// `allowedWhenPrivate`: the data holds nothing from the profile (e.g. public URLs the test chose); otherwise private
  /// runs (`E2EPrivacy`) drop the attachment.
  @discardableResult
  func attach(_ data: Data, name: String, allowedWhenPrivate: Bool = false) -> URL? {
    if E2EPrivacy.enabled && !allowedWhenPrivate {
      log("attachment \(name) not kept (private run)")
      return nil
    }
    // Pictures from a test whose captures stopped being what they claim (the failure shot aside): not kept.
    if name.hasSuffix(".png"), !name.hasPrefix("failure"), environmentBlock != nil {
      log("\(name) not kept (ENV)")
      return nil
    }
    let url = artifactDirectory.appendingPathComponent(name)
    do {
      try data.write(to: url)
      artifacts.append(url.path.replacingOccurrences(of: runner.outputDirectory.path + "/", with: ""))
      return url
    } catch {
      log("attach \(name) failed: \(error)")
      return nil
    }
  }

  /// Captures `window` (including web content when Chromium runs with --in-process-gpu) to a PNG artifact. `drawn`: the
  /// window as AppKit draws it in-process instead (`E2ECapture.drawnWindowImage`: native views only, no window server).
  @discardableResult
  func capture(_ window: NSWindow, _ name: String, drawn: Bool = false) -> CGImage? {
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures {
      log("capture \(name) suppressed (private run)")
      return nil
    }
    E2EScreenshotsAppearActive.refresh()   // a screenshot run drawing as in front: what came since redraws so first
    // The pixel stills (`pixel/…`) settle first: two equal grabs, caret hidden (`E2ESettledCapture`).
    if name != "failure" { PixelScreen.grabbed(window, name) }   // a 2x test's grab is at 2x
    var grabbed: CGImage?
    if drawn {
      grabbed = E2ECapture.drawnWindowImage(window)
    } else if name.hasPrefix("pixel/") {
      let shot = E2ESettledCapture.image(window, name: name)
      if !shot.settled { log("capture \(name): still changing after \(E2ESettledCapture.limit) s, the last grab kept") }
      grabbed = shot.image
    } else {
      grabbed = E2ECapture.windowImage(window)
    }
    guard let image = grabbed else { log("capture \(name): no image"); return nil }
    if let png = E2ECapture.pngData(image) { attach(png, name: E2EContext.slug(name) + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures) }
    if E2EAXDump.enabled, name.hasPrefix("pixel/") {
      attach(Data(E2EAXDump.text(of: window).utf8), name: E2EContext.slug(name) + ".ax.txt", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      if E2EAXDump.apiEnabled, let api = E2EAXDump.apiText(of: window) {
        attach(Data(api.utf8), name: E2EContext.slug(name) + ".axapi.txt", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      }
    }
    return image
  }

  /// Captures the whole of `screen` to a PNG artifact (`E2ECapture.screenImage`: other apps' windows are left out).
  @discardableResult
  func captureScreen(_ screen: NSScreen, _ name: String) -> CGImage? {
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures {
      log("capture \(name) suppressed (private run)")
      return nil
    }
    if let why = E2ECapture.screenCaptureSkipReason { log("capture \(name) skipped: \(why)"); return nil }
    guard let image = E2ECapture.screenImage(screen) else { log("capture \(name): no image"); return nil }
    if let png = E2ECapture.pngData(image) { attach(png, name: E2EContext.slug(name) + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures) }
    return image
  }

  /// Runs when the test ends, whatever its outcome; the last added runs first.
  func onCleanup(_ body: @escaping @MainActor () async -> Void) { cleanups.append(body) }

  /// Overrides a `UserDefaults.standard` key for this process only (`UserDefaults.argumentDomain`), restoring the prior
  /// process-local override during test cleanup. Unlike `UserDefaults.standard.set(_:forKey:)`, this never writes to
  /// the shared bundle persistent domain via `cfprefsd`, so concurrent E2E launches and parallel shards cannot clobber
  /// each other's defaults.
  func setProcessDefault(_ value: (any Sendable)?, forKey key: String) {
    var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    let hadPrevious = domain.keys.contains(key)
    let previous = domain[key]
    if let value {
      domain[key] = value
    } else {
      domain.removeValue(forKey: key)
    }
    UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    onCleanup {
      var restored = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
      if hadPrevious, let previous {
        restored[key] = previous
      } else {
        restored.removeValue(forKey: key)
      }
      UserDefaults.standard.setVolatileDomain(restored, forName: UserDefaults.argumentDomain)
    }
  }

  /// Reads the current process-local override set in `UserDefaults.argumentDomain`, if any.
  func processDefault(forKey key: String) -> Any? {
    UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key]
  }

  /// Runs when the test ends, after every `onCleanup` body (those undo what the test did in what it made: a workspace's
  /// deletion goes here, so they still find it), in the order added.
  func onLateCleanup(_ body: @escaping @MainActor () async -> Void) { lateCleanups.append(body) }

  func runCleanups() async {
    for c in cleanups.reversed() { await c() }
    cleanups.removeAll()
    for c in lateCleanups { await c() }
    lateCleanups.removeAll()
  }

  // MARK: Assertions

  @discardableResult
  func expect(_ condition: Bool, _ description: String, _ detail: @autoclosure () -> String? = nil) -> Bool {
    let d = condition ? nil : detail()
    // App-level focus only: our own windows taking key (mini-windows, engine windows) are product behavior, not ENV.
    let active: Bool? = condition ? nil : NSApp.isActive
    assertions.append(E2EAssertion(description: description, passed: condition, detail: d, atMs: elapsedMs, appActive: active,
                                   behindOnPurpose: condition ? nil : ActivationWatch.isBehindOnPurpose))
    if !condition { log("✗ \(description)\(d.map { " — \($0)" } ?? "")") }
    return condition
  }

  @discardableResult
  func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ description: String) -> Bool {
    expect(actual == expected, description, "expected \(expected), got \(actual)")
  }

  /// Fatal assertion: records and aborts the test when false.
  func require(_ condition: Bool, _ description: String, _ detail: @autoclosure () -> String? = nil) throws {
    let d = detail()
    if !expect(condition, description, d) { throw E2EFailure(description: description + (d.map { " — \($0)" } ?? "")) }
  }

  func unwrap<T>(_ value: T?, _ description: String) throws -> T {
    guard let value else { try require(false, description, "nil"); fatalError() }
    expect(true, description)
    return value
  }

  func fail(_ description: String) throws -> Never {
    expect(false, description)
    throw E2EFailure(description: description)
  }

  func skip(_ reason: String) throws -> Never { throw E2ESkip(description: reason) }

  /// Lets capture-only specs reuse ordinary staging helpers, whose timeouts and unwraps normally fail a test.
  func captureOnly(_ stage: () async throws -> Void) async throws {
    let first = assertions.count
    do {
      try await stage()
    } catch {
      assertions.removeSubrange(first...)
      try Task.checkCancellation()
      let reason = "Skipped capture: \(error)"
      log(reason)
      throw E2ESkip(description: reason)
    }
  }

  func envBlocked(_ reason: String) throws -> Never { throw E2EEnvBlocked(description: reason) }
  /// Ends the test ENV once it's over, whatever it checks, and keeps none of its pictures from here on (`attach`): for a
  /// check deep in a capture helper that can't throw (a 2x pixel run's window back at 1x, `PixelScreen.grabbed`).
  func blockEnvironment(_ reason: String) {
    guard environmentBlock == nil else { return }
    log("⚠︎ ENV: \(reason)")
    environmentBlock = reason
  }

  // MARK: Steps & waits

  @discardableResult
  func step<T>(_ name: String, _ body: () async throws -> T) async throws -> T {
    if let w = guardWindow { try env.checkForeground(w, context: "before step '\(name)'") }
    let s0 = elapsedMs
    let failuresBefore = assertions.filter { !$0.passed }.count
    let state = e2eSignposter.beginInterval("step", id: e2eSignposter.makeSignpostID(), "\(self.test, privacy: .public): \(name, privacy: .public)")
    log("▶ \(name)")
    let outer = openStep
    openStep = (name, s0)
    defer { openStep = outer }
    do {
      let r = try await body()
      e2eSignposter.endInterval("step", state)
      let ok = assertions.filter { !$0.passed }.count == failuresBefore
      steps.append(E2EStepRecord(name: name, startMs: s0, durationMs: elapsedMs - s0, passed: ok))
      return r
    } catch {
      e2eSignposter.endInterval("step", state)
      steps.append(E2EStepRecord(name: name, startMs: s0, durationMs: elapsedMs - s0, passed: false))
      throw error
    }
  }

  func sleep(_ seconds: TimeInterval) async {
    let t0 = e2eNowNs()
    try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1e9))
    fixedSleepTracker.record(elapsedMs: Double(e2eNowNs() - t0) / 1e6)
  }

  /// A poll's interval: not counted as a fixed sleep.
  private func pollSleep(_ seconds: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1e9))
  }

  /// Polls `condition` until true; throws a failure (recorded as an assertion) on timeout.
  func waitUntil(_ description: String, timeout: TimeInterval = 10, poll: TimeInterval = 0.02,
                 _ condition: () async throws -> Bool) async throws {
    let deadline = e2eNowNs() + UInt64(timeout * 1e9)
    var lastError: Error?
    while true {
      do {
        if try await condition() { expect(true, description); return }
      } catch let e as E2EEnvBlocked { throw e } catch { lastError = error }
      if e2eNowNs() >= deadline { break }
      await pollSleep(poll)
    }
    try fail("timed out after \(timeout)s waiting for: \(description)\(lastError.map { " (last error: \($0))" } ?? "")")
  }

  /// Waits until `view` exists and has no active finite Core Animations on itself, its ancestors, or its visible
  /// descendants (ignoring infinite/repeating loops and finished completion-held layers).
  func waitUntilStill(
    _ description: String,
    timeout: TimeInterval = 5,
    poll: TimeInterval = 0.02,
    _ view: () -> NSView?
  ) async throws {
    do {
      try await E2EWait.untilStill(description, timeout: timeout, poll: poll, now: { e2eNowNs() },
                                   sleep: { await self.pollSleep($0) }, view)
      expect(true, description)
    } catch let error as E2EWaitTimeout {
      try fail(error.description)
    }
  }

  /// Waits until `window`'s content view exists and has no active finite Core Animations.
  func waitUntilStill(
    _ description: String,
    in window: NSWindow,
    timeout: TimeInterval = 5,
    poll: TimeInterval = 0.02
  ) async throws {
    try await waitUntilStill(description, timeout: timeout, poll: poll) { window.contentView }
  }

  /// Waits until `view` has no active finite Core Animations.
  func waitUntilStill(
    _ description: String,
    view: NSView,
    timeout: TimeInterval = 5,
    poll: TimeInterval = 0.02
  ) async throws {
    try await waitUntilStill(description, timeout: timeout, poll: poll) { view }
  }

  /// Waits until `sample` returns the same non-nil `Equatable` value `consecutiveReads` times in a row, `interval`
  /// apart (default 3 reads, 50 ms apart = 100 ms of stability), returning that stabilized value.
  @discardableResult
  func waitUntilSteady<T: Equatable>(
    _ description: String,
    timeout: TimeInterval = 5,
    interval: TimeInterval = 0.05,
    consecutiveReads: Int = 3,
    _ sample: () async throws -> T?
  ) async throws -> T {
    do {
      let value = try await E2EWait.untilSteady(
        description,
        timeout: timeout,
        interval: interval,
        consecutiveReads: consecutiveReads,
        now: { e2eNowNs() },
        sleep: { await self.pollSleep($0) },
        rethrowIf: { $0 is E2EEnvBlocked },
        sample
      )
      expect(true, description)
      return value
    } catch let error as E2EWaitTimeout {
      try fail(error.description)
    }
  }

  /// Like `waitUntil` but returns false instead of failing.
  func poll(timeout: TimeInterval, interval: TimeInterval = 0.02, _ condition: () async -> Bool) async -> Bool {
    let deadline = e2eNowNs() + UInt64(timeout * 1e9)
    repeat {
      if await condition() { return true }
      await pollSleep(interval)
    } while e2eNowNs() < deadline
    return await condition()
  }

  // MARK: Metrics

  func metric(_ name: String, _ value: Double, unit: String = "ms") {
    metrics.append(.single(name, value, unit: unit))
    log("◆ \(name) = \(String(format: "%.2f", value)) \(unit)")
  }

  func metric(_ name: String, samples: [Double], unit: String = "ms", keepSamples: Bool = true) {
    let m = E2EMetric.samples(name, samples, unit: unit, keepSamples: keepSamples)
    metrics.append(m)
    log("◆ \(name) n=\(samples.count) p50=\(String(format: "%.2f", m.p50 ?? .nan)) p95=\(String(format: "%.2f", m.p95 ?? .nan)) max=\(String(format: "%.2f", m.max ?? .nan)) \(unit)")
  }

  /// Times `body` (monotonic, ms) and emits an os_signpost interval with the same name.
  @discardableResult
  func measure<T>(_ name: String, record: Bool = true, _ body: () async throws -> T) async rethrows -> (T, Double) {
    let state = e2eSignposter.beginInterval("measure", id: e2eSignposter.makeSignpostID(), "\(name, privacy: .public)")
    let t0 = e2eNowNs()
    let r = try await body()
    let ms = Double(e2eNowNs() - t0) / 1e6
    e2eSignposter.endInterval("measure", state)
    if record { metric(name, ms) }
    return (r, ms)
  }

  func mark(_ name: String) {
    e2eSignposter.emitEvent("mark", "\(name, privacy: .public)")
    log("⚑ \(name)")
  }

  // MARK: Fixtures

  func fixture(_ path: String, _ query: [String: String] = [:]) throws -> URL {
    guard let f = fixtures else { try skip("no fixture server (--fixtures-url)") }
    return f.url(path, query)
  }

  static func slug(_ s: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
    return String(s.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
  }

  /// `slug(name)` as a folder name macOS takes: a file name is at most 255 bytes, and a test's whole name can be longer
  /// (every capture of such a test failed to save: "the file name … is invalid"). A longer one keeps its first part and
  /// ends with a hash of the whole, so two long names that start alike still get folders of their own.
  static func directoryName(_ name: String, maxBytes: Int = 200) -> String {
    let full = slug(name)
    guard full.utf8.count > maxBytes else { return full }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325   // FNV-1a: the same folder for the same name in every run
    for byte in full.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    let suffix = "-" + String(hash, radix: 16)
    var head = Substring(full)
    while head.utf8.count + suffix.utf8.count > maxBytes { head = head.dropLast() }
    return String(head) + suffix
  }
}
