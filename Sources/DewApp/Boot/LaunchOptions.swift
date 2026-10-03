import Foundation

/// Command-line options understood by Dew (owned by the host; add flags via the host).
struct LaunchOptions: Sendable {
  /// Use Chromium's mock keychain (dev/test; avoids blocking Keychain prompts).
  var useMockKeychain = false
  /// Run Chromium's GPU thread in-process so window captures include web content (E2E only).
  var inProcessGPU = false
  /// Expose CDP on 127.0.0.1:<port> (tests only).
  var remoteDebuggingPort: Int?
  /// Root directory for all app data (defaults to ~/Library/Application Support/Dew).
  var userDataDirectory: URL?
  /// Use the in-memory MockBrowserEngine instead of Chromium.
  var mockEngine = false
  /// Launch the bare engine harness window instead of the Dew UI.
  var engineHarness = false
  /// Run an E2E suite (`--e2e=<suite>`), writing results to `--e2e-output=<dir>`, then quit.
  var e2eSuite: String?
  var e2eOutput: URL?
  /// Base URL of the local fixture server for E2E (`--fixtures-url=http://127.0.0.1:8765`).
  var fixturesURL: URL?
  /// Unpacked extensions to load at startup (`--load-extension=a,b`).
  var unpackedExtensions: [URL] = []
  /// Start with an empty profile (deletes the user data directory first; only honoured with --user-data-dir).
  var resetState = false
  /// Dew backend to use instead of the production one (E2E mock:
  /// `--dew-api=http://127.0.0.1:8765/mock-api --dew-files=http://127.0.0.1:8765/mock-files`).
  var dewAPIBase: URL?
  var dewFilesBase: URL?
  /// Remaining unrecognised `--switch[=value]` arguments, forwarded to Chromium.
  var passthroughSwitches: [String: String?] = [:]

  static func parse(_ arguments: [String]) -> LaunchOptions {
    var o = LaunchOptions()
    for arg in arguments.dropFirst() where arg.hasPrefix("--") {
      let body = arg.dropFirst(2)
      if body.isEmpty { break } // Standard end-of-options delimiter.
      let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
      guard let name = parts.first, !name.isEmpty else { continue }
      let value = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
      switch name {
      case "use-mock-keychain": o.useMockKeychain = true
      case "in-process-gpu": o.inProcessGPU = true
      case "remote-debugging-port": o.remoteDebuggingPort = value.flatMap(Int.init)
      case "user-data-dir": o.userDataDirectory = value.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
      case "mock-engine": o.mockEngine = true
      case "engine-harness": o.engineHarness = true
      case "e2e": o.e2eSuite = value ?? "all"
      case "e2e-output": o.e2eOutput = value.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
      case "fixtures-url": o.fixturesURL = value.flatMap(URL.init(string:))
      case "load-extension": o.unpackedExtensions += (value ?? "").split(separator: ",").map { URL(fileURLWithPath: String($0)) }
      case "reset-state": o.resetState = true
      case "dew-api": o.dewAPIBase = value.flatMap(URL.init(string:))
      case "dew-files": o.dewFilesBase = value.flatMap(URL.init(string:))
      case "NSDocumentRevisionsDebugMode", "ApplePersistenceIgnoreState": break
      default: o.passthroughSwitches[name] = value
      }
    }
    return o
  }

  var resolvedUserDataDirectory: URL {
    if let userDataDirectory { return userDataDirectory }
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return base.appendingPathComponent("Dew", isDirectory: true)
  }
}
