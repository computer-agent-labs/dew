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
  /// Returns true for a key event that must not be dispatched: Chromium re-dispatching a key the page already got
  /// (`KeyboardMonitor.dropsChromiumRedispatch`).
  @MainActor var dropsKeyEvent: ((NSEvent) -> Bool)?

  /// AppKit can consume a key equivalent during a full-screen transition before it reaches a window.
  /// Give missed quit key-downs the same pipeline path before that happens.
  @MainActor var quitKeyDownFallback: ((NSEvent) -> Bool)?

  /// Called around a key-down's dispatch: a menu key equivalent that opens the command bar focuses its field before the
  /// next key is read (`KeyboardMonitor.keyDownDispatched`).
  @MainActor var keyDownWillDispatch: ((NSEvent) -> Void)?
  @MainActor var keyDownDispatched: ((NSEvent) -> Void)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown || event.type == .keyUp, MainActor.assumeIsolated({ dropsKeyEvent?(event) }) == true { return }
    if event.type == .keyDown, event.modifierFlags.contains(.command),
       event.charactersIgnoringModifiers?.lowercased() == "q",
       MainActor.assumeIsolated({ quitKeyDownFallback?(event) }) == true { return }
    if event.type == .keyDown { MainActor.assumeIsolated { keyDownWillDispatch?(event) } }
    super.sendEvent(event)
    if event.type == .keyDown { MainActor.assumeIsolated { keyDownDispatched?(event) } }
    if event.type == .keyUp { MainActor.assumeIsolated { keyUpDispatched?(event) } }
  }
}

let launchOptions = LaunchOptions.parse(CommandLine.arguments).applyingBundleIdentity()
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
