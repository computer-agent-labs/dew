import AppKit
import DewCore
import DewEngine

// Boot sequence (owned by the host). Tracks plug in via:
//   Engine track  → EngineWiring.makeEngine / EngineHarness.run   (Sources/DewApp/Engine)
//   UI track      → AppDelegate                                   (Sources/DewApp/*)
//   E2E track     → E2EHooks.install                              (Sources/DewApp/Testing)

@objc(DewApplication)
final class DewApplication: DewEngineApplication {
  /// Called after a key-up was dispatched (a missed one still releases the keyboard pipeline's hold state; see
  /// `KeyboardMonitor.keyUpDispatched`).
  @MainActor var keyUpDispatched: ((NSEvent) -> Void)?

  override func sendEvent(_ event: NSEvent) {
    super.sendEvent(event)
    if event.type == .keyUp { MainActor.assumeIsolated { keyUpDispatched?(event) } }
  }
}

let launchOptions = LaunchOptions.parse(CommandLine.arguments)
let app = DewApplication.shared

MainActor.assumeIsolated {
  E2EBackground.install()  // background test runs: keep every window on the test desktop (before any window exists)
  if launchOptions.resetState, launchOptions.userDataDirectory != nil {
    try? FileManager.default.removeItem(at: launchOptions.resolvedUserDataDirectory)
  }
  try? FileManager.default.createDirectory(at: launchOptions.resolvedUserDataDirectory, withIntermediateDirectories: true)

  let engine = EngineWiring.makeEngine(launchOptions)
  if launchOptions.engineHarness {
    EngineHarness.run(engine: engine, options: launchOptions)
  } else {
    let delegate = AppDelegate(engine: engine, options: launchOptions)
    app.delegate = delegate
    E2EHooks.install(options: launchOptions, appDelegate: delegate)
  }
}
app.run()
