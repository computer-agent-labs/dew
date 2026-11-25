import AppKit
import DewCore
import DewEngine

// Boot sequence (owned by the host). The parts plug in via:
//   Engine  → EngineWiring.makeEngine / EngineHarness.run   (Sources/DewApp/Engine)
//   UI      → AppDelegate                                   (Sources/DewApp/*)
//   E2E     → E2EHooks.install                              (Sources/DewApp/Testing)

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

  /// While the first-launch glass intro plays (`GlassIntro`): every key and mouse press comes here first, before any
  /// window, and goes no further when this returns true. A click that also brings the app forward counts too.
  @MainActor var takesPress: ((NSEvent) -> Bool)?
  /// Sees every event but the quit key before it's dispatched; true: it goes no further (the sign-in card's intro
  /// skipping on a click or a key, `SignInIntro`).
  @MainActor var interceptsEvent: ((NSEvent) -> Bool)?

  private static let pictureInput: [NSEvent.EventType: PageComebacks.Input] = [
    .scrollWheel: .scroll, .keyDown: .key, .keyUp: .key, .leftMouseDown: .pointer, .leftMouseUp: .pointer,
    .leftMouseDragged: .pointer, .rightMouseDown: .pointer, .rightMouseUp: .pointer, .otherMouseDown: .pointer,
    .otherMouseUp: .pointer,
  ]

  private static let pointerInput: Set<NSEvent.EventType> = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
  private static let pressInput: Set<NSEvent.EventType> = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

  /// Input that's someone's: the person's, or an agent's that a `dew` command sent (`AgentInput`).
  private static let personOrAgentInput: Set<NSEvent.EventType> = [
    .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown,
    .otherMouseUp, .otherMouseDragged, .mouseMoved, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
  ]

  /// The event `sendEvent` is dispatching now (nil between events): what a hit test made for it may go by, as
  /// `ScrollHitMemory` does. `NSApp.currentEvent` stays the last event after it's dispatched, so code run between events
  /// (a `dew` command asking what's at a point) would read a scroll that has ended. Main thread only.
  nonisolated(unsafe) static private(set) var eventInDispatch: NSEvent?

  // Pointer action: new-workspace-click-outside
  override func sendEvent(_ event: NSEvent) {
    let outer = Self.eventInDispatch
    Self.eventInDispatch = event
    defer { Self.eventInDispatch = outer }
    // The message pump's bound (DewPumpBound.h): the paths below that return before `super.sendEvent` count too.
    Self.notePumpActivity(for: event)
    guard Self.personOrAgentInput.contains(event.type) else { return dispatchEvent(event) }
    // Whose it is decides what it may press (`AgentInput`): an agent's when a command is sending it now, or sent or
    // posted it earlier (`WindowInput.isAgents`: a key Chromium hands back); the person's otherwise, even while a command
    // runs or waits for them.
    MainActor.assumeIsolated {
      AgentInput.handling(byAgent: AgentInput.inCommand || WindowInput.isAgents(event)) { dispatchEvent(event) }
    }
  }

  private func dispatchEvent(_ event: NSEvent) {
    if [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
       MainActor.assumeIsolated({ takesPress?(event) }) == true { return }
    if event.type == .keyDown || event.type == .keyUp, MainActor.assumeIsolated({ dropsKeyEvent?(event) }) == true { return }
    if event.type == .keyDown, event.modifierFlags.contains(.command),
       event.commandKeyCharacter == "q",
       MainActor.assumeIsolated({ quitKeyDownFallback?(event) }) == true { return }
    if MainActor.assumeIsolated({ interceptsEvent?(event) }) == true { return }
    // The click that cancelled a new workspace from outside its settings does nothing else.
    if MainActor.assumeIsolated({ NewWorkspaceClickCancel.drops(event) }) { return }
    // The person scrolling, typing, clicking or dragging: no page picture until a second after (`PageComebacks`).
    if let input = Self.pictureInput[event.type] {
      MainActor.assumeIsolated {
        PageComebacks.noteInput(input, at: event.timestamp, window: event.window, location: event.locationInWindow)
      }
    }
    if event.type == .keyDown { MainActor.assumeIsolated { keyDownWillDispatch?(event) } }
    MainActor.assumeIsolated {
      // The person moving the pointer or clicking: a shell motion's cursor-rect hold ends, so its shape is right at once.
      if Self.pointerInput.contains(event.type) { (event.window as? MainWindow)?.endMotionCursorHold() }
      // A key press or a click can move the keyboard focus (Tab, ⌘L, a field): the root view's motion cache of who takes
      // it is asked again.
      if [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
        (event.window as? MainWindow)?.noteFocusInput()
      }
      // A click or a window drag meets the drag regions of what's on screen now (`MainWindow.releaseDragRegionHold`).
      if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
        (event.window as? MainWindow)?.releaseDragRegionHold()
      }
      if ShellPerfCounters.enabled {
        ShellPerfCounters.events[event.type.rawValue, default: 0] += 1
        if event.type == .cursorUpdate {
          let owner = event.trackingArea?.owner.map { String(describing: type(of: $0)) } ?? "cursor rect"
          ShellPerfCounters.cursorUpdateOwners[owner, default: 0] += 1
        }
      }
    }
    // An agent's press while Dew is behind another app: the window stays where it is (`AgentClickNoRaise`).
    let agentPress = MainActor.assumeIsolated {
      event.window.flatMap { window -> NSWindow? in
        Self.pressInput.contains(event.type) && AgentInput.keepsWindowBehind(appIsActive: NSApp.isActive) ? window : nil
      }
    }
    if let window = agentPress { MainActor.assumeIsolated { AgentClickNoRaise.willPress(event, in: window) } }
    super.sendEvent(event)
    if agentPress != nil { MainActor.assumeIsolated { AgentClickNoRaise.pressHandled() } }
    if event.type == .keyDown { MainActor.assumeIsolated { keyDownDispatched?(event) } }
    if event.type == .keyUp { MainActor.assumeIsolated { keyUpDispatched?(event) } }
  }
}

// A `dew` link made before the command moved to Contents/Helpers reaches this executable (on a case-insensitive disk
// Contents/MacOS/dew is Contents/MacOS/Dew). It never starts Dew: it fixes the link where it can, says so, and fails.
if DewInstaller.startedAsOldTool(arguments: CommandLine.arguments) {
  // Bundle.main is the link's folder here: the app is three folders up from the executable the link resolves to.
  let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
  let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
  FileHandle.standardError.write(Data(DewInstaller.answerOldTool(app: app, path: path).utf8))
  exit(EX_CONFIG)
}
// The command's links from before it moved point at it again (where their folder can be written).
DewInstaller.repointOldLinks(app: Bundle.main.bundleURL, in: DewInstaller.defaultDirectories())

// The permission trial's copy reopened bare (macOS's own "Quit & Reopen"): again, with its trial arguments.
TrialRelaunch.reopenWithTrialArgumentsIfNeeded()
var launchOptions = LaunchOptions.parse(CommandLine.arguments).applyingBundleIdentity()
let app = DewApplication.shared

MainActor.assumeIsolated {
#if DEW_E2E
  E2EBackground.install()  // background test runs: keep every window on the test desktop (before any window exists)
#endif
  // Which panels may take the Mac's keyboard (`PanelKeyboard`): an agent's input isn't the person's, and a background
  // test run counts as Dew in front (its posted input is the test's "person"; the rule's own tests put Dew behind).
  PanelKeyboard.isAgentsEvent = { WindowInput.isAgents($0) }
  if TestLaunch.isBackground { PanelKeyboard.frontOverride = true }
  _ = PanelKeyboard.FrontApp.shared
  LaunchMarks.mark("main.start")
  let profile = launchOptions.resolvedUserDataDirectory
  try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
  // One Dew per profile (`ProfileLock`), before anything else touches it. A second copy (`open -n`, another copy of the
  // app) starts nothing: no engine, no clean-up, no logs, no run record. It shows the copy that owns the profile and
  // quits (links and files reach a running Dew through Apple Events, never a second process). A lock that can't be
  // taken at all isn't another copy: the app runs without it.
  // Only a copy that owns the profile reads its database beside the engine start (`LaunchPrefetch.starter`): without the
  // lock, Chromium's own check at CefInitialize is the only thing that stops a second copy, and it must not have run the
  // database's migrations by then (as before the early start).
  let ownsProfile: Bool
  switch ProfileLock.holdForLifetime(in: profile) {
  case .owned: ownsProfile = true
  case .heldElsewhere(let pid): SecondCopy.showOwnerAndQuit(ownerPID: pid)
  case .unavailable(let code):
    NSLog("Dew: the profile lock couldn't be taken (errno %d: %s); running without it", code, strerror(code))
    ownsProfile = false
  }
  if launchOptions.resetState, launchOptions.userDataDirectory != nil {
    // Everything but the lock this copy holds.
    for item in (try? FileManager.default.contentsOfDirectory(at: profile, includingPropertiesForKeys: nil)) ?? []
    where item.lastPathComponent != ProfileLock.fileName {
      try? FileManager.default.removeItem(at: item)
    }
  }
  // Data a newer Dew's engine upgraded (`EngineDataMarker`): an older build says so and quits before it touches anything
  // in the folder (its run record, the accounts' folders, the engine).
  NewerEngineGuard.checkBeforeStart(launchOptions)
  // In someone's own Dew the check loads the CEF framework (to read its version), so its time shows apart from the lock's.
  LaunchMarks.mark("main.engineGuardChecked")
  // Recorded before the engine starts: a crash while it starts is this run's too (AppDelegate.lookForPreviousRunCrashes).
  LaunchMarks.mark("main.lockTaken")
  if !launchOptions.engineHarness { AppDelegate.recordRun(options: launchOptions) }
  LaunchMarks.mark("main.runRecorded")
  // Whose data this launch opens (each account has its own): before the engine, whose
  // profile is in that folder.
  var accountData: AccountData?
  if !launchOptions.engineHarness {
    do { accountData = try AccountDataWiring.open(options: &launchOptions) } catch { AccountDataWiring.failed(error) }
  }
  LaunchMarks.mark("main.accountDataOpened")
  // A launch the intro will play in (as `SignInIntro.start` decides it): its glass starts compiling now, while the engine
  // loads (`GlassIntro.compileEarly`). Signed out (as a first launch is), the sign-in card's look plays.
  let arguments = CommandLine.arguments
  if !launchOptions.engineHarness, !FirstLaunchIntro.isAutomated(arguments: arguments),
     !FirstLaunchIntro.isHeldBack(devOrTest: launchOptions.isDevOrTestLaunch, background: AppActivation.suppressedAtLaunch,
                                  arguments: arguments),
     !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
     FirstLaunchIntroStore(defaults: AppDelegate.profileDefaults(launchOptions)).isFirstLaunch(
       setupCompleted: OnboardingStateStore(userDataDirectory: launchOptions.dataDirectory).load().completed) {
    GlassIntro.compileEarly(.signIn)
  }
  // While the engine starts (CefInitialize, on this thread): the database's open, the library's rows, the fonts and the
  // default browser's lookup, on another thread (`LaunchPrefetch`; not with DEW_LAUNCH_SERIAL=1). Started once the
  // engine's framework is loaded, never before: its load switches the process's malloc zone, and SQLite work running
  // across that switch can spin forever (LaunchPrefetch's notes).
  LaunchMarks.mark("engine.makeStart")
  let engine = EngineWiring.makeEngine(launchOptions, afterFrameworkLoad: LaunchPrefetch.starter(for: launchOptions, ownsProfile: ownsProfile))
  LaunchMarks.mark("engine.made")
  if launchOptions.engineHarness {
#if DEW_E2E
    EngineHarness.run(engine: engine, options: launchOptions)
#endif
  } else {
    let delegate = AppDelegate(engine: EngineWiring.withWebKit(engine, options: launchOptions), options: launchOptions, accountData: accountData)
    app.delegate = delegate
#if DEW_E2E
    E2EHooks.install(options: launchOptions, appDelegate: delegate)
#endif
  }
}
app.run()
