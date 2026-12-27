#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Launch work the first picture and the first key don't need waits until the window's first frame is
/// committed (`LaunchAfterShow`; launch split 2026-11-15: ~82 ms ran after the show in the same turn). What stays in the
/// turn: activation, the person's own command shortcuts, links from other apps that came during the launch.
/// `DEW_AFTER_SHOW_SAME_TURN=1` (and `DEW_LAUNCH_FRAME_OLD=1`, the lane's ladder) runs everything in the turn, in the
/// old order, which these tests expect to see in that arm.
///
/// The input tests need their launch switches (`E2ELaunchInputs`) and skip without them; give them to the app through
/// run-e2e.sh's `--extra '<switches>'` (it takes no others). A URL starting with "/" is on the run's fixture server:
///   ui/after show: ⌘T*      --e2e-launch-new-tab --e2e-launch-type=dew
///   ui/after show: a key*   --e2e-launch-type=x
///   ui/after show: a link*  --e2e-launch-url=/nav/a.html
///   ui/after show: a report's link*  --e2e-launch-url=/mock-api/reports/DEW-7K2M
///   ui/after show: dew*     --e2e-launch-dew-open=/nav/b.html
/// "a restored web page*" needs a launch that restores a web page in front: `scripts/run-e2e.sh after-show-restored` (a
/// seed launch leaves one, then a launch restores it).
extension UISuites {
  func addLaunchAfterShowTests(_ s: E2ESuite) {
    /// The steps' names in the old order (in the turn, after the show).
    let oldOrder = ["updates", "commandLine", "pageTweaks", "localProjects", "userCommands", "activate", "scenarios",
                    "pendingURLs", "resumeImports", "permissionGuide"]
    let inTurn: Set<String> = ["userCommands", "activate", "pendingURLs"]

    /// A page with a browser at `url` (same host and path), in any window or a mini-window.
    @MainActor func page(at url: URL, _ app: AppState) -> BrowserTab? {
      app.runtime.tabIDsWithBrowsers.lazy.compactMap { app.runtime.anyTab(withID: $0) }
        .first { $0.url?.host == url.host && $0.url?.path == url.path }
    }

    s.test("after show: the launch's later steps waited for the window's first frame, ran once and did their part",
           timeout: 30, requires: [.shellDriver]) { ctx in
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let report = try ctx.unwrap(LaunchAfterShow.launch, "the launch's later steps ran")
      // The background services' steps (`LaunchAfterShow.service`) are `ui/services after first frame*`'s.
      let names = report.steps.map { $0.name.replacingOccurrences(of: " (in the turn)", with: "") }.filter { !$0.hasPrefix("services.") }
      ctx.log("steps: " + report.steps.map { "\($0.name) \(String(format: "%.1f", $0.ms)) ms" }.joined(separator: ", "))
      if let scheduled = report.scheduledAt, let ran = report.ranAt {
        ctx.log("ran \(String(format: "%.1f", (ran - scheduled) * 1000)) ms after the show's turn scheduled them (\(report.trigger?.rawValue ?? "?"))")
      }
      if LaunchAfterShow.sameTurn {
        ctx.expect(!report.deferred && report.trigger == .sameTurn, "kill switch: in the turn", report.trigger?.rawValue ?? "none")
        ctx.expectEqual(names, oldOrder, "kill switch: the old order")
      } else {
        ctx.expect(report.deferred && report.trigger == .commit, "after the first commit", report.trigger?.rawValue ?? "none")
        ctx.expectEqual(Set(names), Set(oldOrder), "every step ran, once")
        ctx.expectEqual(names.count, oldOrder.count, "no step twice")
        ctx.expectEqual(Array(names.prefix(inTurn.count)).sorted(), inTurn.sorted(), "activation, own shortcuts and links first, in the turn")
        ctx.expectEqual(names.filter { !inTurn.contains($0) }, oldOrder.filter { !inTurn.contains($0) }, "the others in their old order")
        ctx.expect(report.steps.filter { inTurn.contains($0.name.replacingOccurrences(of: " (in the turn)", with: "")) }
                     .allSatisfy { $0.name.hasSuffix("(in the turn)") }, "the kept ones are marked as run in the turn")
      }
      // What the moved steps are for.
      ctx.expect(delegate.dewCommands != nil, "the dew commands are made")
      if delegate.services?.defaults.bool(forKey: Preferences.Keys.allowCommandLineControl) == true {
        try await ctx.waitUntil("the dew socket listens", timeout: 5) { delegate.services?.commandLine?.isListening == true }
      }
      if AppUpdater.disabledReason() == nil { ctx.expect(delegate.updater != nil, "updates started") }
    }

    s.test("after show: ⌘T and text typed as the window first shows reach Lazy Search", timeout: 30,
           requires: [.shellDriver, .commandDriver, .foreground]) { ctx in
      guard let keys = E2ELaunchInputs.keys, keys.newTab else { try ctx.skip("needs --e2e-launch-new-tab --e2e-launch-type=<text>") }
      let (_, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      ctx.log("posted to window \(keys.windowNumber) (main \(w.windowNumber)); later steps had run: \(keys.afterShowHadRun)")
      ctx.log("key-downs: " + E2ELaunchInputs.keyDowns.map { "\($0.characters) → \($0.windowNumber) \($0.firstResponder) ran:\($0.afterShowHadRun)" }
        .joined(separator: "; "))
      ctx.expectEqual(keys.windowNumber, w.windowNumber, "posted to the main window")
      if !LaunchAfterShow.sameTurn { ctx.expect(!keys.afterShowHadRun, "posted before the later steps ran (as the window first shows)") }
      try await ctx.waitUntil("Lazy Search is open", timeout: 5) { c.e2eIsCommandBarOpen }
      try await ctx.waitUntil("its field has the text typed", timeout: 5) { c.e2eCommandBarText == keys.text }
      ctx.expectEqual(c.e2eCommandBarText, keys.text, "every key typed is in the field, in order")
    }

    s.test("after show: a key typed as the window first shows reaches the page's view in the main window", timeout: 30,
           requires: [.shellDriver, .foreground]) { ctx in
      guard let keys = E2ELaunchInputs.keys, !keys.newTab, let first = keys.text.first else {
        try ctx.skip("needs --e2e-launch-type=<text> (no --e2e-launch-new-tab)")
      }
      let (_, w) = try await ctx.shell()
      try await ctx.waitUntil("the key was dispatched", timeout: 5) { !E2ELaunchInputs.keyDowns.isEmpty }
      let down = try ctx.unwrap(E2ELaunchInputs.keyDowns.first, "first key-down")
      ctx.log("first key-down: \(down.characters) → window \(down.windowNumber), first responder \(down.firstResponder), later steps had run: \(down.afterShowHadRun)")
      ctx.expectEqual(down.characters, String(first), "the key typed")
      ctx.expectEqual(down.windowNumber, w.windowNumber, "to the main window")
      ctx.expect(w.isKeyWindow || E2EBackground.enabled, "the main window is key")
      ctx.expect(down.firstResponder != "none" && down.firstResponder != String(describing: type(of: w)),
                 "a view in the window has the keyboard (the page's, or a field)", down.firstResponder)
    }

    s.test("after show: a restored web page has the keyboard once the window is built, and takes a key", timeout: 30,
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      guard E2ELaunchInputs.keys == nil else { try ctx.skip("a launch with no key typed as it shows") }
      guard let id = E2ELaunchInputs.launchedOnWebPage else {
        try ctx.skip("needs a launch that restores a web page in front: scripts/run-e2e.sh after-show-restored")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
      let tab = try ctx.unwrap(app.runtime.anyTab(withID: id), "the restored page")
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "its browser")
      try await ctx.waitUntil("the window built", timeout: 5) { w.windowController is MainWindowController }
      let has = await ctx.poll(timeout: 3) { (w.firstResponder as? NSView)?.isDescendant(of: browser.view) == true }
      ctx.expect(has, "the page has the keyboard", w.firstResponder.map { String(describing: type(of: $0)) } ?? "none")
      // `q`: no shortcut of Dew's.
      await E2EInput.press("q", in: w)
      let typed = await ctx.poll(timeout: 3, interval: 0.1) {
        let log = (try? await ctx.js(browser, "JSON.stringify((window.__result && window.__result.keyLog || []).filter(function (k) { return k.type === 'keydown'; }).map(function (k) { return k.key; }))"))
        return log.flatMap { $0.string }.map { $0.contains("\"q\"") } ?? false
      }
      ctx.expect(typed, "a key typed then reaches the page")
    }

    s.test("after show: a link from another app during the launch opens, and the first window shows it", timeout: 40,
           requires: [.shellDriver, .fixtures]) { ctx in
      guard let url = E2ELaunchInputs.url else { try ctx.skip("needs --e2e-launch-url=<url or /fixture path>") }
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      ctx.expect(delegate.pendingURLs.isEmpty, "no link left waiting")
      try await ctx.waitUntil("a page at the link", timeout: 15) { page(at: url, app) != nil }
      let tab = try ctx.unwrap(page(at: url, app), "the link's page")
      let focused = app.focusedTab?.id == tab.id
      let inMini = d.e2eMiniWindow(tabID: tab.id.uuidString) != nil
      ctx.log("the link's page: focused in the main window \(focused), in a mini-window \(inMini)")
      ctx.expect(focused || inMini, "the link is what's in front (the main window's page, or its mini-window)")
    }

    s.test("after show: a report's link from another app as Dew launches opens no page or mini-window; Your reports opens on it once signed in",
           timeout: 40, requires: [.shellDriver, .fixtures]) { ctx in
      let backend = try E2EDew.backend(ctx)
      guard let url = E2ELaunchInputs.url, case .report(let code)? = DewOwnLink.parse(url, apiBase: backend.config.apiBase) else {
        try ctx.skip("needs --e2e-launch-url=/mock-api/reports/<code>")
      }
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup {
        env.modals.dismiss()
        OwnLinkWaiting.waiting = nil
      }
      ctx.expect(delegate.pendingURLs.isEmpty, "no link left waiting in the launch")
      let opened = { env.modals.modal == .reports(code: code) }
      try await ctx.waitUntil("the link waits for a sign-in, or opens its report", timeout: 15) {
        OwnLinkWaiting.waiting?.link == .report(code: code) || opened()
      }
      if !opened() {
        try await E2EDew.resetMock(ctx)
        _ = try await E2EDew.signIn(ctx, email: "launch-link@example.com", name: "Reporter")
      }
      try await ctx.waitUntil("Your reports on the link's report", timeout: 10) { opened() }
      // No page from another app (the launch makes one, in the main window or a mini-window, for any other link).
      let fromOtherApp = app.library.allTabs.filter { $0.url == url || $0.liveState.cameFromOtherApp }
      ctx.expect(fromOtherApp.isEmpty, "no page for the link", fromOtherApp.map { $0.url?.absoluteString ?? "" }.joined(separator: ", "))
      ctx.expect(fromOtherApp.allSatisfy { d.e2eMiniWindow(tabID: $0.id.uuidString) == nil }, "no mini-window for it")
    }

    s.test("after show: dew open, started as Dew launches, waits for the socket and opens the page", timeout: 60,
           requires: [.shellDriver, .fixtures]) { ctx in
      guard E2ELaunchInputs.dewOpen != nil else { try ctx.skip("needs --e2e-launch-dew-open=<url or /fixture path>") }
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      try await ctx.waitUntil("dew open is done", timeout: 45) { E2ELaunchInputs.dewOpen?.status != nil }
      let run = try ctx.unwrap(E2ELaunchInputs.dewOpen, "dew open")
      ctx.expectEqual(run.status, 0, "dew open succeeded (\(run.stderr))")
      try await ctx.waitUntil("a page at its address", timeout: 15) { page(at: run.url, app) != nil }
    }
  }
}

extension UISuites {
  /// `scripts/run-e2e.sh after-show-restored`'s first launch: a web page in front, restored by the launch after it.
  func afterShowRestoredSeed() -> E2ESuite {
    E2ESuite("after-show-restored-seed", explicitOnly: true) { s in
      s.summary = "A page that logs its keys left in front for the next launch to restore (scripts/run-e2e.sh after-show-restored)."
      s.test("after show: a web page in front for the next launch", timeout: 30, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let (d, _) = try await ctx.shell()
        let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
        let ws = try ctx.unwrap(app.currentWorkspace, "current workspace")
        let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/keys/index.html"), switchToTab: true), "the page")
        app.runtime.ensureBrowser(for: tab)
        try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
        try await ctx.waitUntil("it's the page in front", timeout: 5) { app.displayedPrimaryTab === tab }
        // Saved before the quit.
        await ctx.sleep(1)
      }
    }
  }
}
