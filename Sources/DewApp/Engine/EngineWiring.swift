import AppKit
import DewCore
import DewEngine

/// Owned by the Engine track: builds the BrowserEngine for this launch.
@MainActor
enum EngineWiring {
  /// Launch flags consumed by the engine harness / self-tests; never forwarded to Chromium.
  static let harnessOnlySwitches: Set<String> = ["engine-selftest", "fixtures-dir", "engine-perf", "harness-url", "no-sandbox-helpers", "real-media"]

  private static var liveEngine: (any BrowserEngine)?
  private static var terminating = false

  /// `applicationShouldTerminate` for a live Chromium engine: tears Chromium down with the run loop still running
  /// (every browser closed and destroyed, then CefShutdown), then replies to AppKit. Quitting without this left Chrome
  /// `Browser` objects alive into profile teardown (SIGSEGV at quit). Returns `.terminateNow` for the mock engine.
  static func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let engine = liveEngine else { return .terminateNow }
    if terminating { return .terminateCancel }  // the pending reply below finishes the quit
    terminating = true
    Task { @MainActor in
      await engine.shutdown()
      liveEngine = nil
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  static func makeEngine(_ options: LaunchOptions) -> any BrowserEngine {
    if options.mockEngine { return MockBrowserEngine() }
    var switches = options.passthroughSwitches.filter { !harnessOnlySwitches.contains($0.key) }
    if options.engineHarness, options.passthroughSwitches["engine-selftest"] != nil {
      // Self-tests share the screen with other apps: an occluded window must not throttle the page under test.
      switches["disable-backgrounding-occluded-windows"] = .some(nil)
      // Camera/mic tests use Chromium's fake capture devices (no TCC); the permission flow stays ours.
      if options.passthroughSwitches["real-media"] == nil {
        switches["use-fake-device-for-media-stream"] = .some(nil)
      }
    }
    let engineOptions = EngineOptions(
      userDataDirectory: options.resolvedUserDataDirectory.appendingPathComponent("Chromium", isDirectory: true),
      useMockKeychain: options.useMockKeychain,
      inProcessGPU: options.inProcessGPU,
      remoteDebuggingPort: options.remoteDebuggingPort,
      unpackedExtensions: options.unpackedExtensions,
      extraSwitches: switches,
      sandboxed: options.passthroughSwitches["no-sandbox-helpers"] == nil)
    if let engine = DewEngineBootstrap.start(options: engineOptions) {
      // Safety net: Chromium must be shut down (CefShutdown) before the process exits, whoever owns quit.
      liveEngine = engine
      NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated {
          if let e = EngineWiring.liveEngine { DewEngineBootstrap.shutdownNow(e) }
        }
      }
      return engine
    }
    let reason = DewEngineBootstrap.lastStartFailure ?? "unknown"
    NSLog("Dew: Chromium engine failed to start (%@)", reason)
    // CEF_RESULT_CODE_NORMAL_EXIT_PROCESS_NOTIFIED: another instance owns this profile and was notified.
    if DewEngineBootstrap.lastExitCode == 24 { exit(0) }
    return MockBrowserEngine()
  }
}
