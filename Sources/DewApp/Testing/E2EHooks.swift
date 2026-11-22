import AppKit
import DewCore

/// Installs the in-app E2E runner when `--e2e=<suite>` is passed.
///
///   --e2e=<spec>            suites to run: "selftest", "engine", "ui", "perf", "all", "engine,selftest",
///                           "engine/popup*" (glob on test names), or "list" (writes catalog.json and exits)
///   --e2e-output=<dir>      results.json, progress.json, done, pid, artifacts/ (PNGs), crash/
///   --fixtures-url=<url>    base URL of scripts/fixture-server.mjs
///   --e2e-delivery=send     inject input with NSApp.sendEvent instead of postEvent (diagnostics only)
///   --e2e-exit-timeout=<s>  hard exit deadline after the run (default 20 s)
///
/// Without `--e2e` this is a no-op (zero cost in normal launches).
@MainActor
enum E2EHooks {
  private static var runner: E2ERunner?

  /// The screen sampler's capture helper (`E2ECaptureHelper`): a process started as `Dew --e2e-capture-helper` becomes
  /// the helper here and never returns. First thing in `main.swift`.
  nonisolated static func runCaptureHelperIfAsked() {
    E2ECaptureHelper.runIfAsked(CommandLine.arguments)
  }
  private static var probeTimer: Timer?

  /// Marks "appStateReady" and "firstPageDisplayed" (the active tab's page view is on screen in the main window) by
  /// polling every 4 ms from launch (common run-loop modes; stops after 30 s). Cheap enough not to skew the launch.
  private static func startLaunchProbe(appDelegate: AppDelegate, timeline: E2ELaunchTimeline) {
    let started = Date()
    let timer = Timer(timeInterval: 0.004, repeats: true) { _ in
      MainActor.assumeIsolated {
        if Date().timeIntervalSince(started) > 30 { probeTimer?.invalidate(); return }
        guard let app = appDelegate.appState else { return }
        timeline.mark("appStateReady")
        guard let window = appDelegate.mainWindowController?.window, window.isVisible,
              let tab = app.library.currentWorkspace?.primaryTab, let view = app.runtime.browser(for: tab)?.view,
              view.window === window, !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 0 else { return }
        timeline.mark("firstPageDisplayed")
        probeTimer?.invalidate()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    probeTimer = timer
  }
  private static var observers: [NSObjectProtocol] = []

  static func install(options: LaunchOptions, appDelegate: AppDelegate) {
    guard options.e2eSuite != nil else { return }
    // All dev builds share one bundle id: after any of them crashed or was killed, AppKit asks "reopen windows?" at the
    // next launch — a modal that blocks the runner until the launch times out. E2E launches never restore windows
    // (same as passing `-ApplePersistenceIgnoreState YES`, which Chromium would read as a switch + a URL).
    // Nor does AppKit add Edit › Start Dictation… (fn-D): a test's plain D sent to a window that has just closed reached
    // the menu bar, matched it and left DictationIM's empty window holding the keyboard for every later suite
    // (a test Mac, 2026-11-16, the ⌥⌘N pick test's "D twice").
    UserDefaults.standard.setVolatileDomain(
      UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        .merging(["ApplePersistenceIgnoreState": true, "NSDisabledDictationMenuItem": true]) { _, new in new },
      forName: UserDefaults.argumentDomain)
    let timeline = E2ELaunchTimeline()
    timeline.mark("hooksInstalled")
    if options.passthroughSwitches["e2e-delivery"].flatMap({ $0 }) == "send" { E2EInput.delivery = .send }
    E2EInput.logDispatches()
    E2EScreenshotsAppearActive.install()   // only with --e2e-screenshots-appear-active
    let runner = E2ERunner(options: options, appDelegate: appDelegate, timeline: timeline)
    runner.environment.allowInactive = options.passthroughSwitches.keys.contains("e2e-allow-inactive") || E2EBackground.enabled
    self.runner = runner
    let nc = NotificationCenter.default
    observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
      let window = note.object as? NSWindow
      MainActor.assumeIsolated {
        guard let w = window, !runner.environment.isEngineOwned(w) else { return }
        timeline.mark("firstWindowKey")
      }
    })
    startLaunchProbe(appDelegate: appDelegate, timeline: timeline)
    // Input that reaches Dew while it launches (`E2ELaunchInputs`; only with its switches).
    observers.append(nc.addObserver(forName: NSApplication.willFinishLaunchingNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { E2ELaunchInputs.atWillFinishLaunching(options: options, appDelegate: appDelegate) }
    })
    observers.append(nc.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        timeline.mark("didFinishLaunching")
        E2ELaunchInputs.atDidFinishLaunching(options: options, appDelegate: appDelegate)
        if let key = NSApp.keyWindow, !runner.environment.isEngineOwned(key) { timeline.mark("firstWindowKey") }
        // Let the shell finish its first layout pass before driving it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { runner.start() } }
      }
    })
  }
}
