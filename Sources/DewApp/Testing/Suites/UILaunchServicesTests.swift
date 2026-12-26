#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Background services the window doesn't show start after its first frame is committed
/// (`LaunchAfterShow.service`; launch split 2026-11-15: services made → window controller start ~79 ms, all in the
/// launch's turn): sync's build and the backend's start, Hindsight's watch, the services' timers and watches, the crash
/// look, the Dock icon. They're queued before the window's own later steps, in their old order.
/// `DEW_SERVICES_SAME_TURN=1` (and `DEW_AFTER_SHOW_SAME_TURN=1` or `DEW_LAUNCH_FRAME_OLD=1`, the lane's ladder) starts
/// them in place, before the window is made, which this test expects to see in that arm.
extension UISuites {
  func addLaunchServicesTests(_ s: E2ESuite) {
    s.test("cold external link: the mini-window is ordered before command and backend setup",
           timeout: 30, requires: [.fixtures, .realEngine, .foreground]) { ctx in
      // Launch a second process without E2E switches so it takes the shipped cold-link path.
      let root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-cold-link-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let stderr = root.appendingPathComponent("launch.stderr")
      let appURL = Bundle.main.bundleURL.standardizedFileURL
      let existingPIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
      func launchedCopy() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
          $0.bundleURL?.standardizedFileURL == appURL && !existingPIDs.contains($0.processIdentifier)
        }
      }
      ctx.onCleanup {
        if let copy = launchedCopy() {
          copy.terminate()
          try? await ctx.waitUntil("cold-link copy quits", timeout: 5) { copy.isTerminated }
          if !copy.isTerminated { copy.forceTerminate() }
        }
        try? FileManager.default.removeItem(at: root)
      }
      let page = try ctx.fixture("/theme/blue.html")
      let open = Process()
      open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      open.arguments = ["-n", appURL.path, "--env", "DEW_LAUNCH_MARKS=1", "--stderr", stderr.path,
                        "--args", "--skip-onboarding", "--disable-updates", "--use-mock-keychain",
                        "--passwords-test-store", "--user-data-dir=\(root.appendingPathComponent("profile").path)",
                        "--settings-in-profile", page.absoluteString]
      try open.run()
      var marks = ""
      try await ctx.waitUntil("the cold-link copy completes launch", timeout: 15) {
        marks = (try? String(contentsOf: stderr, encoding: .utf8)) ?? ""
        return marks.contains("dew launch: app.didFinishLaunchingEnd ")
      }
      let order = ["link.earlyHeadStart", "link.miniWindowOrdered", "link.miniWindowPumped", "commands.made", "backend.installed",
                   "services.started", "link.miniWindowConfirmed", "link.miniWindowAdopted"]
      ctx.expect(LaunchMarkLines.containsInOrder(order, in: marks), "the same mini-window is shown early and accepted after wiring")
      ctx.attach(Data(marks.utf8), name: "cold-link-launch.stderr")
    }

    s.test("cold external link: a sign-in gate tears down the preview and a missing preview reopens",
           requires: [.shellDriver, .fixtures]) { ctx in
      let app = try ctx.unwrap(E2EDew.app, "app")
      let miniWindows = app.effects.miniWindows
      let oldBackend = app.backend
      let oldGate = app.enforcesAccountGate
      let oldSkipped = app.services.signInSkipped
      let oldMainPaneHold = app.deferMainPaneUntilExternalLink
      var tabs: [BrowserTab] = []
      defer {
        app.backend = oldBackend
        app.enforcesAccountGate = oldGate
        app.services.signInSkipped = oldSkipped
        app.deferMainPaneUntilExternalLink = oldMainPaneHold
        app.actions.keepingRecentlyClosed {
          for tab in tabs {
            miniWindows.close(tabID: tab.id)
            if app.library.tab(withID: tab.id) != nil { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
          }
        }
      }

      @MainActor func makePreview() throws -> (BrowserTab, MiniWindow) {
        app.backend = nil
        app.deferMainPaneUntilExternalLink = true
        let url = try ctx.fixture("/theme/blue.html", ["launch": UUID().uuidString])
        let tab = try ctx.unwrap(app.actions.createTab(in: app.actions.workspaceForLoosePages(), url: url), "launch tab")
        tabs.append(tab)
        tab.liveState.launchLinkOriginalURL = url
        miniWindows.open(tab: tab, app: app, index: 0, external: true, ordersFront: false,
                         deferSwiftUIChrome: true, linkHeadStart: true)
        let preview = try ctx.unwrap(miniWindows.window(for: tab.id) as? MiniWindow, "provisional window")
        return (tab, preview)
      }

      let (rejectedTab, rejectedWindow) = try makePreview()
      _ = try ctx.unwrap(app.runtime.ensureBrowser(for: rejectedTab), "provisional browser")
      // The stored session no longer clears the sign-in gate once the backend is available.
      let signedOut = DewBackend(config: .mock(api: URL(string: "http://127.0.0.1:9/mock-api")!),
                                 tokenStore: MemoryDewTokenStore(), defaults: app.machineDefaults)
      app.backend = signedOut
      app.enforcesAccountGate = true
      app.services.signInSkipped = false
      try ctx.require(app.requiresSignIn, "sign-in gate is active")
      ctx.expect(!miniWindows.confirmLinkHeadStart(tab: rejectedTab, app: app, window: rejectedWindow),
                 "the sign-in gate rejects the provisional window")
      let rejected = AppDelegate.reconcileExternalLinkHeadStart(tab: rejectedTab, wasNew: true, app: app,
                                                                window: rejectedWindow, closePopOut: false) {
        ctx.expect(false, "a gated preview must not reopen")
        return nil
      }
      guard case .heldForAccount = rejected else { try ctx.fail("the link waits at the account gate") }
      ctx.expect(rejectedWindow.isClosed && miniWindows.tabs.isEmpty, "the preview closes and leaves the registry")
      ctx.expect(app.runtime.browser(for: rejectedTab) == nil && app.findTab(rejectedTab.id) == nil,
                 "the browser unloads and the newly created tab is removed")
      ctx.expect(rejectedTab.liveState.launchLinkOriginalURL == nil && !app.deferMainPaneUntilExternalLink,
                 "the rejected preview releases its launch state")

      app.enforcesAccountGate = false
      let (reopeningTab, goneWindow) = try makePreview()
      let browser = try ctx.unwrap(app.runtime.ensureBrowser(for: reopeningTab), "browser to keep")
      miniWindows.close(tabID: reopeningTab.id)
      app.backend = signedOut
      ctx.expect(!miniWindows.confirmLinkHeadStart(tab: reopeningTab, app: app, window: goneWindow),
                 "a closed preview cannot be confirmed")
      let reopened = AppDelegate.reconcileExternalLinkHeadStart(tab: reopeningTab, wasNew: true, app: app,
                                                                window: goneWindow, closePopOut: false) {
        miniWindows.open(tab: reopeningTab, app: app, index: 0, external: true, ordersFront: false, deferSwiftUIChrome: true)
        return miniWindows.window(for: reopeningTab.id)
      }
      guard case .ready(let replacement?) = reopened else { try ctx.fail("the missing preview opens a replacement") }
      ctx.expect(replacement !== goneWindow && miniWindows.window(for: reopeningTab.id) === replacement,
                 "the new window owns the same tab")
      ctx.expect(browser === app.runtime.browser(for: reopeningTab), "the replacement keeps the browser")
    }

    /// The services' steps, in the order they started before.
    var order = ["services.sync", "services.backend", "services.analytics", "services.creditWaits", "services.hindsight",
                 "services.suspension", "services.developer", "services.flightRecorder", "services.memoryWatch", "services.keyColors",
                 "services.agentSweep", "services.connectivity",
                 "services.historyIndex", "services.fonts", "services.crashLook",
                 "services.dockIcon", "services.missionControl"]
    if QuickSearchHotKey.isEnabled { order.append("services.quickSearchHotKey") }
    /// The window's steps kept in the turn (they run before the commit, so they're reported first).
    let windowInTurn: Set<String> = ["userCommands", "activate", "pendingURLs"]

    // In front: the order checked is a launch that shows its window in front; a background launch defers differently.
    s.test("services after first frame: the background services started, once, in their old order, and did their part",
           timeout: 30, requires: [.shellDriver, .foreground]) { ctx in
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let services = try ctx.unwrap(delegate.services, "services")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let report = try ctx.unwrap(LaunchAfterShow.launch, "the launch's later steps ran")
      ctx.log("steps: " + report.steps.map { "\($0.name) \(String(format: "%.1f", $0.ms)) ms" }.joined(separator: ", "))
      let plain = report.steps.map {
        $0.name.replacingOccurrences(of: " (in place)", with: "").replacingOccurrences(of: " (in the turn)", with: "")
      }
      let started = plain.filter { $0.hasPrefix("services.") }
      ctx.expectEqual(started, order, "every service started once, in the old order")
      let serviceSteps = report.steps.filter { $0.name.hasPrefix("services.") }
      if LaunchAfterShow.servicesSameTurn {
        ctx.expect(serviceSteps.allSatisfy { $0.name.hasSuffix(" (in place)") }, "kill switch: they started in place")
        ctx.expectEqual(Array(plain.prefix(order.count)), order, "kill switch: before any of the window's steps")
      } else {
        ctx.expect(report.deferred && report.trigger == .commit, "after the first commit", report.trigger?.rawValue ?? "none")
        ctx.expect(serviceSteps.allSatisfy { !$0.name.contains("(in") }, "none started in the launch's turn")
        // After the window's in-turn steps (run before the commit), before its other later steps (queued after them).
        let windowSteps = plain.filter { !$0.hasPrefix("services.") }
        let firstService = plain.firstIndex(of: order[0]) ?? -1
        let lastService = plain.lastIndex(of: order[order.count - 1]) ?? -1
        let inTurnIndices = plain.indices.filter { windowInTurn.contains(plain[$0]) }
        let laterIndices = plain.indices.filter { !plain[$0].hasPrefix("services.") && !windowInTurn.contains(plain[$0]) }
        ctx.expect(inTurnIndices.allSatisfy { $0 < firstService }, "after the window's in-turn steps", windowSteps.joined(separator: ","))
        ctx.expect(laterIndices.allSatisfy { $0 > lastService }, "before the window's other later steps", windowSteps.joined(separator: ","))
      }
      // What each one is for.
      ctx.expect(app.backend?.sync != nil && services.liveSync != nil, "sync: built (sync and live sync)")
      ctx.expect(app.backend?.isStarted == true, "backend: started (check-in, reports, models)")
      ctx.expect(services.hindsight?.started == true, "Hindsight: started (watching, or its offer clock)")
      let parts = services.backgroundStarted
      ctx.expect(parts.suspension, "the suspension pass is scheduled")
      ctx.expect(parts.flightRecorder, "the flight recorder started (or is off)")
      ctx.expect(parts.memoryWatch, "the memory watch started")
      ctx.expect(parts.connectivity, "the connection watch started")
      ctx.expect(delegate.crashLookStarted, "the previous run's crash look started")
      ctx.expect(AppIconController.shared.followsMacMode, "the Dock icon has the pick and follows the Mac's mode")
      if QuickSearchHotKey.isEnabled {
        ctx.expect(delegate.quickSearchHotKey != nil, "the global Quick Search hotkey started")
      }
    }

    // Quit hides Dew; the deactivation can come after Chromium shut down, where reading the keyboard layout for the hot
    // key ran Chromium's pasteboard hook with no main-thread task runner left (a crash). The test app has no hot key of
    // its own (`QuickSearchHotKey.isEnabled`): one is made here, on "Search from anywhere"'s keys.
    s.test("quit: the Quick Search hot key, stopped as quit begins, isn't registered again when Dew leaves the front",
           requires: [.shellDriver]) { ctx in
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let settings = system.env.settings
      let before = settings.settings
      var on = before
      on.searchFromAnyApp = true
      settings.restore(on)
      ctx.onCleanup { settings.restore(before) }
      try ctx.require(system.env.shortcuts.searchFromAnyAppShortcut != nil, "Search from anywhere has keys")
      let hotKey = QuickSearchHotKey(store: { system.env.shortcuts }, runInApp: { _ in }) {}
      ctx.onCleanup { hotKey.stop() }
      let center = NotificationCenter.default
      // Delivered in the post's own turn (posted on the main thread, observed on the main queue).
      center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
      ctx.expect(hotKey.isRegistered, "before quit: Dew leaving the front registers the hot key")
      center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
      ctx.expect(!hotKey.isRegistered, "before quit: Dew in front lets it go")
      center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
      hotKey.stop()
      ctx.expect(hotKey.isStopped && !hotKey.isRegistered, "quit began: the hot key is let go")
      center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
      ctx.expect(!hotKey.isRegistered, "after quit began: Dew leaving the front registers nothing")
    }
  }
}
