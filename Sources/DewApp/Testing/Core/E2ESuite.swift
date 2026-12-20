#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import ObjectiveC

// MARK: - Suite definition API
//
// Suites are plain values built with a tiny DSL and registered by name. To add a suite (from any area),
// subclass `E2ESuiteProvider` anywhere in the app target and return suites from `suites()`; the runner
// discovers providers at runtime (objc_enumerateClasses), so the core never needs editing:
//
//   final class MySuites: E2ESuiteProvider {
//     override func suites() -> [E2ESuite] {
//       [E2ESuite("mysuite") { s in
//          s.test("does a thing", requires: [.realEngine, .fixtures]) { ctx in
//            let b = try await ctx.openBrowser(ctx.fixture("/nav/a.html"))
//            try await ctx.waitForJS(b.handle, "document.title === 'Nav A'")
//          }
//       }]
//     }
//   }

/// Preconditions checked before a test body runs. Unmet → `skipped` (`.foreground` in background mode: `env-blocked`).
enum E2ERequirement: String, Sendable, Hashable {
  /// Chromium engine (not the MockBrowserEngine fallback).
  case realEngine
  /// A running fixture server (`--fixtures-url`).
  case fixtures
  /// Shell hooks registered (`E2EDrivers.shell`).
  case shellDriver
  /// Command bar hooks registered (`E2EDrivers.commands`).
  case commandDriver
  /// Chromium GPU in-process so window captures include web content.
  case inProcessGPU
  /// The test's checks read pixels of window captures (`ctx.capture`). A private run (`--e2e-private`, real user data)
  /// never captures a window, so such a test is skipped there instead of failing on a nil image.
  case captures
  /// The test's results depend on the app being in front: it types into a page or a field, checks focus, the key window
  /// or the first responder, or reads what shows behind the window. Clicks, drags and scrolls alone don't need it (they
  /// reach an inactive app). Background mode doesn't run it (ENV), and there any other test's failure is a failure: an
  /// untagged test that fails there only because the app isn't in front needs the tag. Other runs bring the app to the
  /// front for every test (`ctx.shell()` / `ensureForeground`) and run it. A test that posts real input (an HID
  /// event, a cursor warp: `E2ERealInput`) needs it too: background mode refuses the post and fails the test.
  case foreground
}

typealias E2EBody = @MainActor @Sendable (E2EContext) async throws -> Void

struct E2ETestCase: Sendable {
  var name: String
  var tags: [String]
  var timeout: TimeInterval
  var requirements: Set<E2ERequirement>
  /// The test fails on purpose (to check what the runner does after a failure): failing is its pass.
  var expectsFailure = false
  var body: E2EBody
}

@MainActor
final class E2ESuite {
  let name: String
  /// Suites only run when named explicitly (not part of `all`), e.g. perf and relaunch phases.
  var explicitOnly = false
  /// Sort key for `all` (lower first). Stress suites use 100 so they never poison later suites.
  var order = 0
  var summary = ""
  private(set) var tests: [E2ETestCase] = []
  var setUp: (@MainActor @Sendable (E2ESuiteContext) async throws -> Void)?
  var tearDown: (@MainActor @Sendable (E2ESuiteContext) async -> Void)?

  init(_ name: String, explicitOnly: Bool = false, _ build: (E2ESuite) -> Void) {
    self.name = name
    self.explicitOnly = explicitOnly
    build(self)
  }

  func test(_ name: String, tags: [String] = [], timeout: TimeInterval = 60, requires: Set<E2ERequirement> = [],
            expectsFailure: Bool = false, _ body: @escaping E2EBody) {
    tests.append(E2ETestCase(name: name, tags: tags, timeout: timeout, requirements: requires, expectsFailure: expectsFailure, body: body))
  }
}

extension E2ESuite {
  /// Tests of other suites (`sources`, by name) once more in this one, each run inside `wrap`: the same checks in
  /// another setting (the password and autofill specs on WebKit pages). `requires`: what the setting needs besides
  /// the test's own (the app in front, for a page that takes a click only then). A name no source has is a failing test.
  func mirror(_ names: [String], from sources: [E2ESuite], requires extra: Set<E2ERequirement> = [],
              wrap: @escaping @MainActor @Sendable (E2EContext, E2EBody) async throws -> Void) {
    for name in names {
      guard let original = sources.lazy.flatMap(\.tests).first(where: { $0.name == name }) else {
        test(name) { ctx in try ctx.require(false, "no test named \"\(name)\" to mirror") }
        continue
      }
      let body = original.body
      tests.append(E2ETestCase(name: name, tags: original.tags, timeout: original.timeout, requirements: original.requirements.union(extra),
                               body: { ctx in try await wrap(ctx, body) }))
    }
  }
}

/// Subclass to contribute suites; discovered through the Objective-C runtime (no central registration).
@MainActor
class E2ESuiteProvider: NSObject {
  required override init() { super.init() }
  func suites() -> [E2ESuite] { [] }
  /// Tests this area adds to another area's suite, at a place that suite names (`E2ESuite.addTests(at:)`): the private
  /// repository's tests in a public suite (`Private/`, docs/public-repo.md), in their place in its order.
  func addTests(to suite: E2ESuite, at place: String) {}
}

extension E2ESuite {
  /// Where other areas' tests go in this suite (`E2ESuiteProvider.addTests(to:at:)`); a build without them adds none.
  func addTests(at place: String) {
    for provider in E2ERegistry.providers() { provider.init().addTests(to: self, at: place) }
  }
}

@MainActor
enum E2ERegistry {
  /// Suites registered programmatically (in addition to discovered providers).
  static var extra: [E2ESuite] = []

  static func allSuites() -> [E2ESuite] {
    var suites = providers().flatMap { $0.init().suites() } + extra
    var seen = Set<String>()
    suites = suites.filter { seen.insert($0.name).inserted }
    return suites.sorted { ($0.order, $0.name) < ($1.order, $1.name) }
  }

  /// Subclasses of `E2ESuiteProvider` in the app image. `objc_enumerateClasses` filters inside the runtime, so no
  /// unrelated class is ever retained or messaged (iterating objc_copyClassList from Swift crashes on root classes).
  static func providers() -> [E2ESuiteProvider.Type] {
    objc_enumerateClasses(subclassing: E2ESuiteProvider.self).compactMap { $0 as? E2ESuiteProvider.Type }
      .sorted { NSStringFromClass($0) < NSStringFromClass($1) }
  }

  /// Which side of a run `--e2e-foreground=only|skip` keeps: the tests that require `.foreground`, or the others. A
  /// run that selects both kinds holds the Mac's screen for all of them; split, the untagged ones run as a background
  /// pass (`skip`) and only the tagged ones in front (`only`).
  enum ForegroundFilter: String, Sendable { case only, skip }

  /// `select`, then only the tests `foreground` keeps (nil keeps all), then optional deterministic shard partitioning
  /// (`--e2e-shard=i/N`). Suites left with no test are dropped.
  static func select(
    _ spec: String,
    from suites: [E2ESuite],
    foreground: ForegroundFilter?,
    shard: E2EShard? = nil,
    shardDurations: [String: Double]? = nil
  ) -> [(E2ESuite, [E2ETestCase])] {
    var selection = select(spec, from: suites)
    if let foreground {
      selection = selection.compactMap { suite, tests in
        let kept = tests.filter { $0.requirements.contains(.foreground) == (foreground == .only) }
        return kept.isEmpty ? nil : (suite, kept)
      }
    }
    if let shard {
      selection = shard.filter(selection, durations: shardDurations) { "\($0.name)/\($1.name)" }
    }
    return selection
  }

  /// Parses `--e2e=` selections: "all", "engine", "engine,selftest", "engine/popup*" (glob on test names), "list".
  static func select(_ spec: String, from suites: [E2ESuite]) -> [(E2ESuite, [E2ETestCase])] {
    var out: [(E2ESuite, [E2ETestCase])] = []
    for part in spec.split(separator: ",").map({ String($0).trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
      let pieces = part.split(separator: "/", maxSplits: 1).map(String.init)
      let suiteName = pieces[0]
      let filter = pieces.count > 1 ? pieces[1] : nil
      let matching = suiteName == "all" ? suites.filter { !$0.explicitOnly } : suites.filter { $0.name == suiteName || glob(suiteName, $0.name) }
      for s in matching {
        let tests = s.tests.filter { t in filter.map { glob($0, t.name) } ?? true }
        if let i = out.firstIndex(where: { $0.0 === s }) {
          out[i].1 += tests.filter { t in !out[i].1.contains { $0.name == t.name } }
        } else {
          out.append((s, tests))
        }
      }
    }
    return out
  }

  static func glob(_ pattern: String, _ text: String) -> Bool {
    fnmatch(pattern, text, 0) == 0
  }
}
