import AppKit
import DewCore
import DewEngine

/// Builds the BrowserEngine for this launch.
@MainActor
enum EngineWiring {
  /// Launch flags consumed by the engine harness / self-tests; never forwarded to Chromium.
  static let harnessOnlySwitches: Set<String> = ["e2e-background", "e2e-space", "engine-selftest", "fixtures-dir", "engine-perf", "harness-url", "no-sandbox-helpers", "real-media",
                                                  "engine-quit-test", "engine-webstore-test", "system-notifications",
                                                  PowerSourceOverride.launchSwitch, NewerEngineGuard.forceSwitch]

  private static var liveEngine: (any BrowserEngine)?
  /// Pages' tools for agents (WebMCP) were turned on at this launch (`dew tools`).
  private(set) static var webMCPAtLaunch = false
  /// This launch's cookie key (`CookieKeyChoice`), nil where it wasn't chosen (Chromium's default: the protection on).
  private(set) static var cookieKeyAtLaunch: CookieKeyChoice.Decision?
  private static let introspection = EngineIntrospection()
  /// Other browsers' native messaging hosts (1Password, Bitwarden, …) mirrored into the engine's user-data directory.
  private(set) static var nativeMessagingHosts: NativeMessagingHostSync?
  /// `afterFrameworkLoad`: run once the CEF framework is loaded, before CefInitialize (`DewEngineBootstrap.start`); with
  /// the mock engine (no framework), at once.
  static func makeEngine(_ options: LaunchOptions, afterFrameworkLoad: (@MainActor () -> Void)? = nil) -> any BrowserEngine {
    if options.mockEngine {
      afterFrameworkLoad?()
      return MockBrowserEngine()
    }
    var passthrough = options.passthroughSwitches
    #if !DEBUG
    // A published build always runs pages in Chromium's sandbox, whatever its arguments say.
    let (kept, dropped) = SandboxSwitches.keepingSandbox(passthrough)
    if !dropped.isEmpty { NSLog("Dew: ignored in a Release build: --%@", dropped.joined(separator: " --")) }
    passthrough = kept
    #endif
    var switches = passthrough.filter { !harnessOnlySwitches.contains($0.key) }
    if options.engineHarness, options.passthroughSwitches["engine-selftest"] != nil {
      // Self-tests share the screen with other apps: an occluded window must not throttle the page under test.
      switches["disable-backgrounding-occluded-windows"] = .some(nil)
      // Camera/mic tests use Chromium's fake capture devices (no TCC); the permission flow stays ours.
      if options.passthroughSwitches["real-media"] == nil {
        switches["use-fake-device-for-media-stream"] = .some(nil)
      }
      // Safe Browsing calls the `prompts` suite's flagged download dangerous, as if Google's server had (no network).
      switches["safebrowsing-manual-download-blacklist"] = .some(FixtureServer.flaggedDownloadSHA256)
    }
    // Chromium's own DNS client sends its queries straight to the network's DNS server. When that server is on the local
    // network (a home router, often by its IPv6 address), macOS counts every query as local-network access and shows
    // "Allow Dew to find devices on the local network?" at launch, taking the keyboard from whatever app is in
    // front, once per build identity. Dev copies and test runs resolve through macOS instead, like other apps.
    if options.isDevOrTestLaunch {
      let passed = switches["disable-features"].flatMap { $0 }.map { [$0] } ?? []
      switches["disable-features"] = .some((passed + ["AsyncDns"]).joined(separator: ","))
    }
    // Chromium connects the app and its Alerts helper to macOS notifications at launch, with no page open, and macOS
    // asks "Allow Dew to send notifications?" once per build identity. Dev copies and test runs show pages'
    // notifications in Chromium's own pop-ups instead and never ask; `--system-notifications` keeps macOS's, for testing them.
    if options.isDevOrTestLaunch, options.passthroughSwitches["system-notifications"] == nil {
      let passed = switches["disable-features"].flatMap { $0 }.map { [$0] } ?? []
      switches["disable-features"] = .some((passed + ["NativeNotifications", "SystemNotifications"]).joined(separator: ","))
    }
    // WebRTC tests connect two peers inside one page. Chromium would announce the Mac's address under an mDNS name
    // (multicast on every interface) and pair over the LAN address, and macOS asks "Allow Dew to find devices on the
    // local network?" on the test Mac. Test launches use no mDNS names and add a loopback network to a page's WebRTC
    // networks; the test pages signal 127.0.0.1 only (Tests/Fixtures/media/rtc-loopback.js). Real pages keep both, and
    // so do perf runs (scripts/run-perf.sh launches its `perf*` specs through --e2e): they measure the app as shipped.
    let perfRun = options.e2eSuite?.hasPrefix("perf") == true
    if (options.e2eSuite != nil || options.engineHarness) && !perfRun {
      switches["allow-loopback-in-peer-connection"] = .some(nil)
      let passed = switches["disable-features"].flatMap { $0 }.map { [$0] } ?? []
      switches["disable-features"] = .some((passed + ["WebRtcHideLocalIpsWithMdns"]).joined(separator: ","))
    }
    // Background E2E runs while someone uses the Mac: pages' sound stays off their speakers. The pages still play and
    // `isAudible` still follows them (`engine/media: audible state + mute` passes muted).
    if TestLaunch.isBackground { switches["mute-audio"] = .some(nil) }
    // Launch-time preferences (Advanced "High refresh rate (120 FPS)").
    // The open account's (its folder is chosen before the engine starts; `AccountDataWiring.open`).
    let defaults = AccountDataWiring.settings(options)
    // Dev instances and test runs take `dew` commands unless turned off (as `AppDelegate.openAccountData` registers later).
    if options.isDevOrTestLaunch { defaults.register(defaults: [Preferences.Keys.allowCommandLineControl: true]) }
    let preferences = Preferences(defaults: defaults)
    // "High refresh rate": "When plugged in" goes by the power source of now (`--power-source` stands in for it in
    // measurements), then switches live on an engine with patch 0027 (`HighRefreshRateWatch`).
    let forcedOnBattery = PowerSourceOverride.onBattery(switchValue: options.passthroughSwitches[PowerSourceOverride.launchSwitch].flatMap { $0 },
                                                        environment: ProcessInfo.processInfo.environment)
    let refreshRate = HighRefreshRateWatch.start(mode: preferences.highRefreshRate, forcedOnBattery: forcedOnBattery)
    var features = EnginePreferences.launchFeatures(preferences, onBattery: refreshRate.onBattery)
    // E2E runs and the harness turn the command line on after launch: they get pages' tools from the start.
    if options.e2eSuite != nil || options.engineHarness, !features.contains(EnginePreferences.webMCPFeature) {
      features.append(EnginePreferences.webMCPFeature)
    }
    webMCPAtLaunch = features.contains(EnginePreferences.webMCPFeature)
    if !features.isEmpty {
      let passed = switches["enable-features"].flatMap { $0 }.map { [$0] } ?? []
      switches["enable-features"] = .some((passed + features).joined(separator: ","))
    }
    // Chromium 158's cookie key protection, per data root (`CookieKeyChoice`): off where it would delete v10 cookies a
    // Dew before 158 wrote, and only where no profile holds a v11 one. Read before the marker is raised (below).
    let chromiumRoot = engineRoot(options)
    LaunchMarks.mark("engine.cookieKeyStart")
    let cookieKey = NewerEngineGuard.cookieKey(options, engineRoot: chromiumRoot)
    LaunchMarks.mark("engine.cookieKeyChosen")
    if let cookieKey {
      switches = CookieKeyChoice.applying(cookieKey, to: switches)
      NSLog("Dew: cookie key %@ (%@)", cookieKey.key, cookieKey.reason)
    }
    cookieKeyAtLaunch = cookieKey
    var engineOptions = EngineOptions(
      userDataDirectory: chromiumRoot,
      accountProfile: accountProfile(options),
      useMockKeychain: options.useMockKeychain,
      inProcessGPU: options.inProcessGPU,
      remoteDebuggingPort: options.remoteDebuggingPort,
      unpackedExtensions: options.unpackedExtensions,
      extraSwitches: switches,
      sandboxed: passthrough["no-sandbox-helpers"] == nil)
    engineOptions.liveMainFrameRate = true
    engineOptions.mainFrameFullRate = refreshRate.pagesAtFullRate
    // Chromium never brings Dew forward on its own: Dew's rules decide.
    DewEngineBootstrap.setAppActivationPolicy(mayActivate: { !AppActivation.suppressed },
                                              activate: { AppActivation.activate(ignoringOtherApps: true) })
    LaunchMarks.mark("engine.optionsMade")
    // Before Chromium can open (and upgrade) the data: Engine.json says this build's engine from here on, kept even if
    // the start crashes, hangs or fails; a failed write stops here. (The check, `NewerEngineGuard.checkBeforeStart`, ran
    // in main before anything touched the folder.)
    NewerEngineGuard.markBeforeStart(options, cookieKey: cookieKey?.record, cookieKeyRoot: cookieKey?.root)
    if let engine = DewEngineBootstrap.start(options: engineOptions, afterFrameworkLoad: afterFrameworkLoad) {
      LaunchMarks.mark("engine.bootstrapped")
      refreshRate.watchPowerSource()
      // Safety net: Chromium must be shut down (CefShutdown) before the process exits, whoever owns quit. The app
      // delegate normally awaits `engine.shutdown()` (terminateLater); this synchronous pass is then a no-op.
      liveEngine = engine
      introspection.engine = engine
      // A site's camera / microphone turned off for Dew in System Settings, or screen sharing without Screen Recording:
      // the permission guide takes the user there and the request goes on (a share, after "Quit & Reopen").
      DewEngineBootstrap.systemMediaAccessHandler = { kinds, site, done in
        PermissionGuide.shared.siteNeeds(kinds, site: site, done: done)  // taken back if the page closes first
      }
      E2EDrivers.engineIntrospection = introspection
      // After start: a second copy that loses the profile lock (exit 24 below) must not touch the folder.
      let hosts = NativeMessagingHostSync(chromiumUserDataDirectory: engineOptions.userDataDirectory)
      hosts.start()
      LaunchMarks.mark("engine.nativeHostsStarted")
      nativeMessagingHosts = hosts
      NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated {
          QuitMarks.mark("engine.safetyNetStart")
          if let e = EngineWiring.liveEngine { DewEngineBootstrap.shutdownNow(e) }
          QuitMarks.mark("engine.safetyNetDone")
        }
      }
      if case let .some(.some(spec)) = options.passthroughSwitches["engine-quit-test"] { scheduleQuitTest(spec, output: options.e2eOutput) }
      if options.passthroughSwitches["engine-webstore-test"] != nil { scheduleWebStoreTest(output: options.e2eOutput) }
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
      AppActivation.activate(ignoringOtherApps: true)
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

  /// Chromium's root (`root_cache_path`). Each account's data of its own: `Accounts/Chromium`, every account's website
  /// data, each account's profiles named after its folder (`AccountDataFolders.websiteDataDirectory`: Chromium makes
  /// profiles only directly in its root), with Chromium's Mac-wide files (Local State, GPU caches, components, logs).
  /// Otherwise the data folder's `Chromium`, as before.
  static func engineRoot(_ options: LaunchOptions) -> URL {
    if options.accountDirectory != nil {
      return AccountDataFolders(root: options.resolvedUserDataDirectory).websiteDataDirectory
    }
    return options.dataDirectory.appendingPathComponent("Chromium", isDirectory: true)
  }

  /// The open account's profiles (its folder's name), switched in place at an account switch
  /// (`BrowserEngine.closeAccountProfiles` and `openProfiles(ofAccount:)`). The engine self-test `accounts` uses two of its own.
  /// The engine harness opens no account's data (`main.swift`): `--account-data` there puts any suite on account A's
  /// profiles instead, as the app's are with account data (`run-selftest.sh profiles <out> --account-data`).
  static func accountProfile(_ options: LaunchOptions) -> String? {
    if let folder = options.accountDirectory { return folder.lastPathComponent }
    if options.engineHarness, options.accountData == true { return SelfTestAccounts.folderA }
    if options.engineHarness, case let .some(.some(suite)) = options.passthroughSwitches["engine-selftest"],
       suite.split(separator: ",").contains("accounts") {
      return SelfTestAccounts.folderA
    }
    return nil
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
        let snap = E2EProcess.snapshot()
        let perProcess = snap.processes.sorted { $0.footprintBytes > $1.footprintBytes }
          .map { "\($0.pid == getpid() ? "main" : $0.name):\($0.footprintBytes / 1_048_576)MB" }.joined(separator: " ")
        try? "total \(snap.footprintBytes / 1_048_576) MB footprint, main RSS \((snap.processes.first { $0.pid == getpid() }?.residentBytes ?? 0) / 1_048_576) MB: \(perProcess)"
          .write(to: output.appendingPathComponent("memory.txt"), atomically: true, encoding: .utf8)
        let d = DewEngineBootstrap.diagnostics(e)
        try? "browsers=\(d["browsers"] ?? "?") liveCef=\(d["liveCefBrowsers"] ?? "?") ghosts=\(d["liveGhostCefWindows"] ?? "?") windows=\(NSApp.windows.count) fds=\(d["openFds"] ?? "?")\n\(exercised.joined(separator: " "))".write(to: output.appendingPathComponent("quit-test.txt"), atomically: true, encoding: .utf8)
      }
      NSApp.terminate(nil)
    }
  }
}

extension EngineWiring {
  static func waitFor(_ seconds: Double, _ cond: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
      if cond() { return true }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return cond()
  }

  /// `--engine-webstore-test`: a real Chrome Web Store install through the app UI. Opens uBlock Origin Lite's store
  /// page as an app tab, presses "Add to Dew" (the store's "Add to Chrome", renamed by the engine; user-gesture JS),
  /// expects the Dew install prompt (ExtensionsSystem.pendingInstall + its modal), approves it as the prompt's Add
  /// button would, and waits for the extension to be listed by the engine and the ExtensionsSystem model; writes
  /// webstore-test.json and quits.
  static func scheduleWebStoreTest(output: URL?) {
    let uBOL = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    Task { @MainActor in
      var r: [String: Any] = ["pid": Int(ProcessInfo.processInfo.processIdentifier)]
      func finish() {
        if let output, let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
          try? data.write(to: output.appendingPathComponent("webstore-test.json"))
          try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: output.appendingPathComponent("app.pid"), atomically: true, encoding: .utf8)
        }
        NSApp.terminate(nil)
      }
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      guard let engine = liveEngine, let app = (NSApp.delegate as? AppDelegate)?.appState, let ext = app.extensions else {
        r["error"] = "no engine / app state / ExtensionsSystem"; finish(); return
      }
      NSApp.delegate?.application?(NSApp, open: [URL(string: "https://chromewebstore.google.com/detail/\(uBOL)")!])
      var hook: String?
      let th = Date()
      while Date().timeIntervalSince(th) < 30, hook != "true" {
        try? await Task.sleep(nanoseconds: 500_000_000)
        hook = await DewEngineBootstrap.evaluateInPage(engine, host: "chromewebstore.google.com", script:
          "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)")
      }
      r["hookInstalled"] = hook ?? "nil"
      // The label on its own (the click takes either): a change in the store's markup shows here, not as a broken install.
      var label: String?
      let tl = Date()
      while Date().timeIntervalSince(tl) < 10, label == nil || label == "\"\"" {
        label = await DewEngineBootstrap.evaluateInPage(engine, host: "chromewebstore.google.com", script:
          "[...document.querySelectorAll('button')].map(b => (b.innerText || '').trim()).find(t => /^Add to /.test(t)) || ''")
        if label == nil || label == "\"\"" { try? await Task.sleep(nanoseconds: 250_000_000) }
      }
      r["label"] = label ?? "nil"
      var click: String?
      let t0 = Date()
      while Date().timeIntervalSince(t0) < 30, click == nil || click?.hasPrefix("\"no-button") == true || click?.hasPrefix("err") == true {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        click = await DewEngineBootstrap.evaluateInPage(engine, host: "chromewebstore.google.com", script: """
          (() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''));
                   if (!b) return 'no-button'; b.click(); return 'clicked'; })()
          """)
      }
      r["click"] = click ?? "nil"
      let prompted = await waitFor(15) { ext.pendingInstall != nil }
      r["promptShown"] = prompted
      r["modals"] = app.modals.stack.map(\.id)
      if let req = ext.pendingInstall {
        r["prompt"] = ["id": req.extensionID, "name": req.name, "permissions": req.permissions, "iconBytes": req.iconPNG?.count ?? 0]
        let t1 = Date()
        req.respond(install: true)
        let listed = await waitFor(90) { ext.controller.installed.contains { $0.id == uBOL } }
        let inModel = await waitFor(10) { ext.model.installed.contains { $0.id == uBOL } }
        r["installedByEngine"] = listed
        r["installedInExtensionsModel"] = inModel
        r["installMs"] = Int(Date().timeIntervalSince(t1) * 1000)
        r["installed"] = ext.controller.installed.map { "\($0.name)@\($0.version) enabled=\($0.isEnabled)" }
      }
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      r["windows"] = NSApp.windows.filter(\.isVisible).map { "\($0.className) \(Int($0.frame.width))x\(Int($0.frame.height)) alpha=\($0.alphaValue)" }
      finish()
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
