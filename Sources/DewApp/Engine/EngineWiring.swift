import AppKit
import DewCore
import DewEngine

/// Owned by the Engine track: builds the BrowserEngine for this launch.
@MainActor
enum EngineWiring {
  /// Launch flags consumed by the engine harness / self-tests; never forwarded to Chromium.
  static let harnessOnlySwitches: Set<String> = ["engine-selftest", "fixtures-dir", "engine-perf", "harness-url", "no-sandbox-helpers", "real-media",
                                                  "engine-quit-test"]

  private static var liveEngine: (any BrowserEngine)?
  private static let introspection = EngineIntrospection()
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
    if switches["use-fake-device-for-media-stream"] != nil {
      // Chromium's fake capture devices + the out-of-process audio service stall every audio stream start for 2×10 s
      // ("Output device authorization timed out"); with the audio service in the browser process the same flags start
      // capture in <5 s and output in ~10 ms. Fake devices are a test-only configuration.
      let existing: String? = switches["disable-features"] ?? nil
      switches["disable-features"] = .some([existing, "AudioServiceOutOfProcess"].compactMap { $0 }.joined(separator: ","))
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
      // Safety net: Chromium must be shut down (CefShutdown) before the process exits, whoever owns quit. The app
      // delegate normally awaits `engine.shutdown()` (terminateLater); this synchronous pass is then a no-op.
      liveEngine = engine
      introspection.engine = engine
      E2EDrivers.engineIntrospection = introspection
      NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated {
          if let e = EngineWiring.liveEngine { DewEngineBootstrap.shutdownNow(e) }
        }
      }
      if case let .some(.some(spec)) = options.passthroughSwitches["engine-quit-test"] { scheduleQuitTest(spec, output: options.e2eOutput) }
      return engine
    }
    let reason = DewEngineBootstrap.lastStartFailure ?? "unknown"
    NSLog("Dew: Chromium engine failed to start (%@)", reason)
    // CEF_RESULT_CODE_NORMAL_EXIT_PROCESS_NOTIFIED: another instance owns this profile and was notified.
    if DewEngineBootstrap.lastExitCode == 24 { exit(0) }
    // Never fall back to the mock engine silently: the mock is only for --mock-engine.
    let automated = options.e2eSuite != nil || options.engineHarness || options.e2eOutput != nil
    if !automated {
      NSApp.setActivationPolicy(.regular)
      NSApp.activate(ignoringOtherApps: true)
      let alert = NSAlert()
      alert.alertStyle = .critical
      alert.messageText = "Dew couldn't start its web engine"
      alert.informativeText = "Chromium failed to initialize: \(reason)\n\nTry quitting other copies of Dew and opening it again. If this keeps happening, please contact Dew support."
      alert.addButton(withTitle: "Quit")
      alert.runModal()
    } else {
      FileHandle.standardError.write(Data("Dew: engine start failed: \(reason)\n".utf8))
    }
    exit(70)  // EX_SOFTWARE
  }

  /// `--engine-quit-test=<url>|<url>…`: opens the URLs as app tabs (the app's own URL handling), then exercises them
  /// (Document PiP, a script popup, DevTools — user-gesture JS), then quits through `NSApp.terminate` — the real quit
  /// path (app delegate → engine.shutdown(); willTerminate safety net). Tests/Fixtures/engine/run-quit-test.sh checks
  /// that no crash report was written for this pid.
  private static func scheduleQuitTest(_ spec: String, output: URL?) {
    let urls = spec.split(separator: "|").compactMap { URL(string: String($0)) }
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      if let output { try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: output.appendingPathComponent("app.pid"), atomically: true, encoding: .utf8) }
      NSApp.delegate?.application?(NSApp, open: urls)
      try? await Task.sleep(nanoseconds: 8_000_000_000)
      var exercised: [String] = []
      if let e = liveEngine {
        exercised = await DewEngineBootstrap.quitTestExercise(e, script: """
          (async () => { try { if (window.openDocPiP) await openDocPiP(); } catch (e) {}
            try { if (location.pathname.endsWith('popups.html')) window.open('basic2.html', 'q', 'width=400,height=300'); } catch (e) {}
            return document.visibilityState + ':' + (window.docPipWin ? 'pip' : '-'); })()
          """)
      }
      try? await Task.sleep(nanoseconds: 3_000_000_000)
      if let output, let e = liveEngine {
        let d = DewEngineBootstrap.diagnostics(e)
        try? "browsers=\(d["browsers"] ?? "?") liveCef=\(d["liveCefBrowsers"] ?? "?") ghosts=\(d["liveGhostCefWindows"] ?? "?") windows=\(NSApp.windows.count) fds=\(d["openFds"] ?? "?")\n\(exercised.joined(separator: " "))".write(to: output.appendingPathComponent("quit-test.txt"), atomically: true, encoding: .utf8)
      }
      NSApp.terminate(nil)
    }
  }
}

/// Exact engine-window identification for the E2E runner (E2EDrivers.engineIntrospection).
@MainActor
final class EngineIntrospection: E2EEngineIntrospecting {
  var engine: (any BrowserEngine)?
  func isEngineOwnedWindow(_ window: NSWindow) -> Bool { DewEngineBootstrap.isGhostWindow(window) }
  var ghostWindowCount: Int {
    guard let engine else { return 0 }
    return DewEngineBootstrap.diagnostics(engine)["liveGhostCefWindows"] as? Int ?? 0
  }
}
