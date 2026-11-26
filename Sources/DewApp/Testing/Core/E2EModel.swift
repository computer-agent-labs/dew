import Foundation

// Result model written to `<e2e-output>/results.json`.

enum E2EStatus: String, Codable, Sendable {
  case passed
  case failed
  /// Test could not run meaningfully (missing hook, mock engine, capability absent). Not a product failure.
  case skipped
  /// Environment prevented the test (app not active, another app/SecurityAgent frontmost). Not a product failure.
  case envBlocked = "env-blocked"
  /// Harness/test bug or timeout.
  case error
}

struct E2EAssertion: Codable, Sendable {
  var description: String
  var passed: Bool
  var detail: String?
  var atMs: Double
  /// Failed assertions: whether the app was active (frontmost) at that moment.
  var appActive: Bool? = nil
}

/// Why a failure was (or wasn't) attributed to a focus loss (`status` env-blocked only when the failing step sent real
/// input or ran under the inactive-app guard AND the app was inactive around it).
struct E2EFocusEvidence: Codable, Sendable {
  /// Where the test failed (first failed assertion, or the timeout / thrown error).
  var failureAtMs: Double
  /// The failing step, when the failure happened inside one.
  var step: String?
  /// Window examined: the failing step (or the stretch since the previous step), ±250 ms.
  var windowMs: [Double]
  /// Real input the window dispatched.
  var keyEvents: Int
  var mouseEvents: Int
  /// Per-step foreground guard passes while the app was inactive (`--e2e-allow-inactive`) in the window.
  var inactiveGuardRuns: Int
  /// App-inactive intervals overlapping the window ("1234–1650 ms → Finder (com.apple.finder, pid 1)"; "…" = still inactive).
  var focusLosses: [String]
  /// App active + window key when the first assertion failed (nil when the failure wasn't an assertion).
  var appActiveAtFailure: Bool?
  var neededForeground: Bool
  var focusLost: Bool
  /// "env-blocked: …" or "kept: …".
  var verdict: String
}

struct E2EStepRecord: Codable, Sendable {
  var name: String
  var startMs: Double
  var durationMs: Double
  var passed: Bool
}

struct E2EMetric: Codable, Sendable {
  var name: String
  var unit: String
  /// Single value, or summary of `samples` when present.
  var value: Double
  var samples: [Double]?
  var p50: Double?
  var p95: Double?
  var min: Double?
  var max: Double?
}

struct E2ETestResult: Codable, Sendable {
  var suite: String
  var name: String
  var status: E2EStatus
  var reason: String?
  var startedAt: Date
  var durationMs: Double
  var assertions: [E2EAssertion]
  var steps: [E2EStepRecord]
  var metrics: [E2EMetric]
  var artifacts: [String]
  var log: [String]
  var tags: [String]
  /// Present when the test failed while focus signals were seen (see `E2EFocusEvidence`).
  var focusEvidence: E2EFocusEvidence? = nil
}

struct E2EEnvironmentInfo: Codable, Sendable {
  var appVersion: String
  var engine: String
  var engineIsMock: Bool
  var macOS: String
  var arguments: [String]
  var pid: Int32
  var fixturesURL: String?
  var inProcessGPU: Bool
  var hardware: String
  /// What draws the New Page / empty workspace backdrop (`E2EBackdropPath`), printed in every run's first line.
  var backdrop: String? = nil
}

/// What drew the New Page / empty workspace backdrop in this app: today's SwiftUI Canvas
/// always draws through RenderBox; the AppKit twin sets this as it starts and each time it draws: `RenderBox`,
/// `public (DEW_TWIN_GRADIENT_PUBLIC=1)` (its Core Graphics path, asked for), or `fallback` (RenderBox unavailable).
enum E2EBackdropPath {
  nonisolated(unsafe) static var current = "RenderBox (SwiftUI)"
}

struct E2ERunResult: Codable, Sendable {
  var schema = 1
  var requested: String
  var startedAt: Date
  var finishedAt: Date?
  var durationMs: Double
  var environment: E2EEnvironmentInfo
  var tests: [E2ETestResult]
  var crashReports: [String]
  /// Launch milestones in ms since process start (kinfo_proc start time).
  var launch: [String: Double]
  var summary: [String: Int]
  var exitCode: Int32
  var complete: Bool
}

extension Array where Element == Double {
  /// Nearest-rank percentile (p in 0...1).
  func percentile(_ p: Double) -> Double {
    guard !isEmpty else { return .nan }
    let s = sorted()
    let rank = Swift.max(0, Swift.min(s.count - 1, Int((p * Double(s.count)).rounded(.up)) - 1))
    return s[rank]
  }
  var mean: Double { isEmpty ? .nan : reduce(0, +) / Double(count) }
}

extension E2EMetric {
  static func single(_ name: String, _ value: Double, unit: String) -> E2EMetric {
    E2EMetric(name: name, unit: unit, value: value, samples: nil, p50: nil, p95: nil, min: nil, max: nil)
  }
  static func samples(_ name: String, _ samples: [Double], unit: String, keepSamples: Bool = true) -> E2EMetric {
    let p50 = samples.percentile(0.5)
    return E2EMetric(name: name, unit: unit, value: p50, samples: keepSamples ? samples.map { ($0 * 1000).rounded() / 1000 } : nil,
                     p50: p50, p95: samples.percentile(0.95), min: samples.min(), max: samples.max())
  }
}
