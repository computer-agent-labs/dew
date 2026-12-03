
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Developer mode (`DeveloperTools`): its switch in Settings › Advanced, the
/// Developer menu and command-bar section only while it's on, and each tool on a real page: Run this page without Dew
/// (its toast, and `window.dew` gone then back), the extension diagnostics and the page report with what the page sees
/// and its console, read when copied. Captures in light and dark for review.
extension UISuites {
  func addDeveloperModeTests(_ s: E2ESuite) {
    s.test("developer mode: the switch, then the Developer menu, the command bar's section and each tool on a page", timeout: 240,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = system.env
      let prefs = app.preferences
      let (wasShown, wasOn) = (prefs.developerModeShown, prefs.developerMode)
      ctx.onCleanup {
        env.modals.dismiss()
        prefs.developerModeShown = true
        app.setBoolPreference(.developerMode, wasOn)
        prefs.developerModeShown = wasShown
        app.services.developer.settingChanged()
      }
      @MainActor func allSubviews(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { allSubviews($0) }
      }
      func developerMenu() -> NSMenu? { NSApp.mainMenu?.items.first { $0.submenu?.title == "Developer" }?.submenu }
      /// The window as it looks in front (a background run's window isn't key, and the toasts draw only in the key
      /// window), for its captures.
      @MainActor func captureShell(_ name: String) async throws {
        let wasKey = app.isKeyWindow
        app.isKeyWindow = true
        app.toasts.isHovered = true  // a toast that goes by itself stays for the picture
        defer { app.isKeyWindow = wasKey; app.toasts.isHovered = false }
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, name)
      }

      try await ctx.step("off: no switch without the flag, no menu, no section") {
        prefs.developerModeShown = false
        app.services.developer.settingChanged()
        ctx.expect(!prefs.developerMode, "hidden: off")
        try await ctx.waitUntil("no Developer menu", timeout: 3) { developerMenu() == nil }
        ctx.expect(env.paletteCommands().allSatisfy { $0.row.category != .developer }, "no Developer rows")
      }

      try await ctx.step("the switch in Settings › Advanced, then on") {
        prefs.developerModeShown = true
        app.setBoolPreference(.developerMode, false)
        // Opened at the switch (the Developer group is the last on Advanced).
        env.settingsScrollTarget = "settings.developer-mode"
        env.modals.present(.accountPreferences(.advanced))
        await ctx.sleep(1)
        ctx.expect(env.settingsScrollTarget == nil, "the page scrolled to the switch")
        try await captureShell("developer/settings-switch-off")
        app.setBoolPreference(.developerMode, true)
        await ctx.sleep(0.5)
        try await captureShell("developer/settings-switch-on")
        env.modals.dismiss()
        try await ctx.waitUntil("the Developer menu", timeout: 3) { developerMenu() != nil }
        ctx.expectEqual(developerMenu()?.items.filter { !$0.isSeparatorItem }.map(\.title),
                        ["Run this page without Dew", "Extension diagnostics", "Copy page report", "Animation speed", "Slow motion"],
                        "the menu's items")
      }

      let page = try ctx.fixture("/tab", ["n": "dev"])
      let t = try await ctx.workspace(d, "Developer", tree: [("p", [])], urls: [page])
      try await ctx.clickRow(d, w, t["p"])
      let b = try await ctx.readyBrowser(d, w, t["p"])
      let tab = try ctx.unwrap(app.findTab(UUID(uuidString: t["p"])!), "the page")

      try await ctx.step("the command bar's Developer section") {
        env.run(.lazySearchCommands)
        try await ctx.waitUntil("the command bar", timeout: 3) { c.e2eIsCommandBarOpen }
        system.currentLazySearchModel?.searchText = "developer"
        try await ctx.waitUntil("its rows", timeout: 5) { c.e2eCommandBarResults().contains { $0.title == "Run this page without Dew" } }
        let titles = c.e2eCommandBarResults().map(\.title)
        ctx.expect(titles.contains("Extension diagnostics") && titles.contains("Copy page report") && !titles.contains("Request log"),
                   "the section's rows, after Advanced's", titles.joined(separator: ", "))
        try await captureShell("developer/command-bar")
        env.modals.dismiss()
        await ctx.sleep(0.4)
      }

      let brokenLinkProbe = """
        (() => {
          const a = document.createElement('a');
          a.setAttribute('href', 'https://example.com%5C/path');
          let seen = null;
          a.addEventListener('click', e => { e.preventDefault(); seen = a.getAttribute('href'); });
          document.body.appendChild(a);
          a.click();
          a.remove();
          return seen;
        })()
        """

      try await ctx.step("Run this page without Dew: no window.dew after the reload, a toast says so, then back") {
        ctx.expectEqual(try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.js(b, "typeof window.dew") }.string, "object", "Dew's bridge before")
        ctx.expectEqual(try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.js(b, brokenLinkProbe) }.string, "https://example.com/path", "broken link repaired before")
        env.run(.developerRunWithoutDew)
        try await ctx.waitUntil("the page runs without Dew", timeout: 5) { tab.liveState.runsWithoutDewSite != nil }
        try await ctx.waitUntil("reloaded", timeout: 15) { !b.state.isLoading && b.state.mainContentLoadedAt != nil }
        _ = try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.waitForJS(b, "window.__ready === true", timeout: 10) }
        ctx.expectEqual(try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.js(b, "typeof window.dew") }.string, "undefined", "no bridge")
        ctx.expectEqual(try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.js(b, brokenLinkProbe) }.string, "https://example.com%5C/path", "broken link stays broken without Dew")
        try await ctx.waitUntil("its toast", timeout: 3) { app.toasts.toasts.contains { $0.id == DeveloperNoDewNotice.toastID(tab.id) } }
        // The menu's title is read as it opens (AppKit validates its items then: `NSMenu.update`), not on every page switch.
        developerMenu()?.update()
        ctx.expectEqual(developerMenu()?.items.first?.title, "Run this page with Dew again", "the menu says what it does now")
        try await captureShell("developer/run-without-dew-toast")
      }

      @MainActor func toolWindow(_ prefix: String) -> NSWindow? {
        app.services.developer.windows.values.map(\.window).first { $0.isVisible && $0.title.hasPrefix(prefix) }
      }
      @MainActor func captureTool(_ window: NSWindow, _ name: String) async {
        for look in [NSAppearance.Name.aqua, .darkAqua] {
          window.appearance = NSAppearance(named: look)
          await ctx.sleep(0.5)
          ctx.capture(window, "\(name)-\(look == .aqua ? "light" : "dark")")
        }
        window.appearance = nil
      }

      try await ctx.step("Extension diagnostics: each extension with its worker") {
        env.run(.developerExtensions)
        try await ctx.waitUntil("its window", timeout: 5) { toolWindow("Extension diagnostics") != nil }
        let window = toolWindow("Extension diagnostics")!
        try await ctx.waitUntil("read", timeout: 15) {
          allSubviews(window.contentView).compactMap { $0 as? NSTextField }.contains { $0.stringValue.hasSuffix(" extension") || $0.stringValue.hasSuffix(" extensions") } == true
        }
        let detail = allSubviews(window.contentView).compactMap { $0 as? NSTextView }.first
        try await ctx.waitUntil("the picked extension's detail, shown beside the list", timeout: 5) {
          (detail?.string.contains("Service worker:") ?? false) && (detail?.enclosingScrollView?.frame.width ?? 0) > 200
        }
        await ctx.sleep(0.5)
        await captureTool(window, "developer/extensions")
        window.close()
      }

      try await ctx.step("Copy page report: one text block on the clipboard, no address past the host") {
        // A console error from before the copy: read then, from what the page's renderer kept (nothing recorded it).
        _ = try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.js(b, "(console.error('dev-report-console at ' + location.href), true)") }
        NSPasteboard.general.clearContents()
        env.run(.developerCopyPageReport)
        try await ctx.waitUntil("copied", timeout: 15) { NSPasteboard.general.string(forType: .string)?.hasPrefix("Dew page report") == true }
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        ctx.expect(text.contains("running without Dew"), "the page ran without Dew")
        ctx.expect(!text.contains("/tab?"), "no path or query")
        ctx.expect(text.contains("error") && text.contains("dev-report-console at http://"), "the page's console error, its address cut to the host")
        // What the page sees, in the bundle (no fingerprint window of its own).
        for line in ["## What this page sees", "User agent and client hints: match", "navigator.webdriver: false", "Dew globals: none"] {
          ctx.expect(text.contains(line), "the bundle says \(line)")
        }
        if let data = text.data(using: .utf8) { ctx.attach(data, name: "developer-page-report.txt", allowedWhenPrivate: true) }
        try await ctx.waitUntil("its toast", timeout: 3) { app.toasts.toasts.contains { $0.id == "developer.pageReport" } }
        app.toasts.isHovered = true
        try await captureShell("developer/page-report-toast")
      }

      try await ctx.step("Run this page with Dew again: the bridge and broken-link repair are back") {
        env.run(.developerRunWithoutDew)
        try await ctx.waitUntil("off", timeout: 5) { tab.liveState.runsWithoutDewSite == nil }
        _ = try await DeveloperMode.$bypassesNoDewGate.withValue(true) {
          try await ctx.waitForJS(b, "window.__ready === true && typeof window.dew === 'object'", timeout: 15)
        }
        ctx.expectEqual(try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.js(b, brokenLinkProbe) }.string, "https://example.com/path", "broken link repaired again")
        try await ctx.waitUntil("the toast goes", timeout: 3) { !app.toasts.toasts.contains { $0.id == DeveloperNoDewNotice.toastID(tab.id) } }
      }

      try await ctx.step("Run this page without Dew: hidden window.print() is not held") {
        let wsID = d.e2eCurrentWorkspaceID()
        let printTabID = await d.e2eCreateTab(url: page, workspaceID: wsID, parentID: nil, select: true)
        ctx.onCleanup { await d.e2eCloseTab(id: printTabID) }
        let printBrowser = try await ctx.readyBrowser(d, w, printTabID)
        let printTab = try ctx.unwrap(app.findTab(UUID(uuidString: printTabID)!), "the print page")
        env.run(.developerRunWithoutDew)
        try await ctx.waitUntil("print tab runs without Dew", timeout: 5) { printTab.liveState.runsWithoutDewSite != nil }
        try await ctx.waitUntil("print tab reloaded", timeout: 15) { !printBrowser.state.isLoading && printBrowser.state.mainContentLoadedAt != nil }
        _ = try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.waitForJS(printBrowser, "window.__ready === true", timeout: 10) }
        // Hide the no-Dew tab behind another tab, then invoke print(): without Dew, Blink must not hold it.
        try await ctx.clickRow(d, w, t["p"])
        _ = try await DeveloperMode.$bypassesNoDewGate.withValue(true) {
          try await ctx.waitForJS(printBrowser, "document.visibilityState === 'hidden'", timeout: 5)
        }
        _ = try await DeveloperMode.$bypassesNoDewGate.withValue(true) {
          try await ctx.js(printBrowser, "(() => { window.addEventListener('beforeprint', () => { document.title = 'dev-beforeprint'; }); setTimeout(() => print(), 0); return true; })()", userGesture: true)
        }
        try await ctx.waitUntil("beforeprint fired while hidden without Dew", timeout: 6) {
          printBrowser.state.title == "dev-beforeprint"
        }
        await d.e2eCloseTab(id: printTabID)
      }

      try await ctx.step("Animation speed and Slow motion: applied while set, noted in the menu, Normal when developer mode goes off") {
        ctx.onCleanup {
          app.setDeveloperSpeed(.animationSpeed, .normal)
          app.setDeveloperSpeed(.slowMotion, .normal)
        }
        let page = try ctx.unwrap(app.services.runtime.browser(for: tab), "the page's browser")
        /// The sidebar hiding, at the speed set now: how long its own edge moves, as shown each turn
        /// (`RootAnimationScope.shown`: its layers' presentation, its slide included), so neither a toast leaving nor the
        /// page drawing itself again at its new width counts. A strip for review beside it. The sidebar comes back
        /// after.
        @MainActor func hideSidebar(_ name: String) async throws -> TimeInterval {
          @MainActor func edge() -> CGFloat? {
            E2EViewFrames.tagged("sidebar", in: w, pastLeftEdge: true).map { RootAnimationScope.shown($0.frame, of: $0.view).minX }
          }
          let sampler = E2ECapture.isAvailable && ctx.runner.options.inProcessGPU
            ? E2EScreenSampler(window: w, rect: try ctx.unwrap(w.contentView, "content").bounds, keepsImages: true, grid: 8) : nil
          await ctx.sleep(0.2)
          let t0 = ProcessInfo.processInfo.systemUptime
          env.run(.toggleLeftPanel)
          // Long enough for the move at the speeds set now (Slow motion's too).
          let wait = Motion.duration(1.2) * prefs.developerSlowMotion.lengthFactor
          var edges: [(time: TimeInterval, x: CGFloat)] = []
          while ProcessInfo.processInfo.systemUptime - t0 < wait {
            if let x = edge() { edges.append((ProcessInfo.processInfo.systemUptime - t0, x)) }
            await ctx.sleep(0.004)
          }
          let samples = (sampler?.stop() ?? []).filter { $0.time >= t0 }
          env.run(.toggleLeftPanel)
          await ctx.sleep(wait)
          guard let last = edges.last else { return 0 }
          let settled = edges.last { abs($0.x - last.x) > 1 }?.time ?? 0
          // A strip for review: up to 10 frames spread over the move.
          let moving = samples.filter { $0.time - t0 <= settled + 0.05 }
          let step = max(1, moving.count / 10)
          for (i, sample) in moving.enumerated() where i % step == 0 {
            guard let image = sample.image, let png = E2ECapture.pngData(image) else { continue }
            ctx.attach(png, name: String(format: "developer-%@-%02d-%.0fms.png", name, i / step, (sample.time - t0) * 1000))
          }
          return settled
        }

        let normal = try await hideSidebar("sidebar-normal")
        env.run(DeveloperSpeed.Control.animationSpeed.commandID(.fourTimesSlower))
        ctx.expectEqual(Motion.developerFactor, 4, "Dew's moves 4× longer")
        try await ctx.waitUntil("the menu's note", timeout: 3) { developerMenu()?.items.first?.title == "Animations 4× slower" }
        let slower = try await hideSidebar("sidebar-4x-slower")
        ctx.log("the sidebar hid in \(Int(normal * 1000)) ms at Normal, \(Int(slower * 1000)) ms at 4× slower")
        if normal > 0 { ctx.expect(slower > normal * 2.5, "4× slower: the sidebar's move plays longer", "\(normal) s → \(slower) s") }

        // Slow motion alone (Animation speed back at Normal): the same move about 4× longer. The sidebar's move is Core
        // Animation, slowed by the window's clock, once (not also through `Motion`, which would be about 16×).
        env.run(DeveloperSpeed.Control.animationSpeed.commandID(.normal))
        env.run(DeveloperSpeed.Control.slowMotion.commandID(.fourTimesSlower))
        ctx.expectEqual(DeveloperWindowClock.rootLayer(of: w)?.speed, 0.25, "the window's clock 4× slower")
        let slowMotion = try await hideSidebar("sidebar-slow-motion-4x")
        ctx.log("the sidebar hid in \(Int(slowMotion * 1000)) ms with Slow motion 4× slower")
        if normal > 0 {
          ctx.expect(slowMotion > normal * 2.5 && slowMotion < normal * 10, "Slow motion 4× slower: the sidebar's move plays about 4× longer, once",
                     "\(normal) s → \(slowMotion) s")
        }
        env.run(DeveloperSpeed.Control.animationSpeed.commandID(.fourTimesSlower))

        env.run(DeveloperSpeed.Control.slowMotion.commandID(.fourTimesSlower))
        ctx.expectEqual(DeveloperWindowClock.rootLayer(of: w)?.speed, 0.25, "the window's clock")
        // A second slowed: the window's clock is behind the media clock, and a delayed move waits on the window's.
        await ctx.sleep(1)
        UISuites.expectDelayedMoveOnLayerClock(ctx, in: w)
        try await ctx.waitUntil("the page slowed", timeout: 5) { app.services.developer.slowMotion.count >= 1 }
        try await ctx.waitUntil("both in the note", timeout: 3) {
          developerMenu()?.items.first?.title == "Animations 4× slower · Slow motion 4× slower"
        }
        // The menu bar's own menu: each speed's submenu holds its five speeds, the one in use checked.
        for control in DeveloperSpeed.Control.allCases {
          let submenu = developerMenu()?.items.first { $0.title == control.title }?.submenu
          ctx.expectEqual(submenu?.items.map(\.title), DeveloperSpeed.allCases.map(\.title), "\(control.title)'s submenu in the menu bar")
          ctx.expectEqual(submenu?.items.filter { $0.state == .on }.map(\.title), ["4× slower"], "\(control.title): the speed in use checked")
        }
        _ = page
        // Developer mode off: both Normal, the window's clock and the page's back, nothing kept for next time.
        app.setBoolPreference(.developerMode, false)
        try await ctx.waitUntil("Normal", timeout: 3) { app.services.developer.slowMotion.count == 0 }
        ctx.expectEqual(Motion.developerFactor, 1, "Dew's moves as designed")
        ctx.expectEqual(DeveloperWindowClock.rootLayer(of: w)?.speed, 1, "the window's clock")
        ctx.expect(app.services.runtime.onBrowserAttached == nil, "nothing watches new pages")
        app.setBoolPreference(.developerMode, true)
        ctx.expectEqual(prefs.developerSlowMotion, .normal, "back on: Normal")
        try await ctx.waitUntil("no note at Normal", timeout: 3) { developerMenu()?.items.first?.title == "Run this page without Dew" }
      }
      try await ctx.step("a private page: the page report doesn't read it") {
        let ws = app.actions.createPrivateWorkspace()
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws.id.uuidString) }
        let privateTab = try ctx.unwrap(app.actions.createTab(in: ws, url: URL(string: BrowserTab.newPageURLPrefix)!, switchToTab: true), "a private page")
        app.runtime.navigate(privateTab, to: try ctx.fixture("/tab", ["n": "private"]))
        try await ctx.waitUntil("the private page", timeout: 15) { privateTab.liveState.loadState == .loaded(nil) && app.activeTabID == privateTab.id }
        NSPasteboard.general.clearContents()
        env.run(.developerCopyPageReport)
        try await ctx.waitUntil("copied", timeout: 15) { NSPasteboard.general.string(forType: .string)?.hasPrefix("Dew page report") == true }
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        ctx.expect(text.contains("Page: a private page") && text.contains(DeveloperPageReport.privateNote), "the report says so")
        ctx.expect(!text.contains("n=private"), "nothing of the private page's address")
      }
    }

    s.test("developer mode: the Developer menu on screen", timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let prefs = app.preferences
      let (wasShown, wasOn) = (prefs.developerModeShown, prefs.developerMode)
      ctx.onCleanup {
        prefs.developerModeShown = true
        app.setBoolPreference(.developerMode, wasOn)
        prefs.developerModeShown = wasShown
        app.services.developer.settingChanged()
      }
      prefs.developerModeShown = true
      app.setBoolPreference(.developerMode, true)
      // Its speeds set, so the note shows over the tools and the two submenus.
      ctx.onCleanup {
        app.setDeveloperSpeed(.animationSpeed, .normal)
        app.setDeveloperSpeed(.slowMotion, .normal)
      }
      app.setDeveloperSpeed(.animationSpeed, .fourTimesSlower)
      app.setDeveloperSpeed(.slowMotion, .twiceSlower)
      try await ctx.waitUntil("the Developer menu", timeout: 3) {
        NSApp.mainMenu?.items.first { $0.submenu?.title == "Developer" }?.submenu?.items.first?.title == "Animations 4× slower · Slow motion 2× slower"
      }
      let menu = try ctx.unwrap(NSApp.mainMenu?.items.first { $0.submenu?.title == "Developer" }?.submenu, "Developer menu")
      for scheme in [ColorSchemeSetting.light, .dark] {
        NSApp.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        await ctx.sleep(0.5)
        let shot = DeveloperMenuShot()
        shot.read = {
          shot.opened = E2EMenuWatch.hasMenuWindow()
          if let screen = w.screen { _ = ctx.captureScreen(screen, "developer/menu-\(scheme.rawValue)") }
          menu.cancelTracking()
        }
        shot.close = { menu.cancelTracking() }
        let read = Timer(timeInterval: 0.6, repeats: false) { _ in MainActor.assumeIsolated { shot.read?() } }
        let safety = Timer(timeInterval: 5, repeats: false) { _ in MainActor.assumeIsolated { shot.close?() } }
        RunLoop.main.add(read, forMode: .common)
        RunLoop.main.add(safety, forMode: .common)
        _ = menu.popUp(positioning: nil, at: NSPoint(x: w.frame.minX + 240, y: w.frame.maxY - 40), in: nil)
        read.invalidate()
        safety.invalidate()
        ctx.expect(shot.opened, "the menu showed (\(scheme.rawValue))")
      }
      NSApp.appearance = nil

      // Each speed's submenu opens from the Developer menu as a person's keys open it (↓ to its item, → opens it; the
      // same submenu a hover opens), shows its five speeds on screen with the one in use checked, and is captured open.
      for control in DeveloperSpeed.Control.allCases {
        let parent = try ctx.unwrap(menu.items.first { $0.title == control.title }, "\(control.title)'s item")
        let submenu = try ctx.unwrap(parent.submenu, "\(control.title)'s submenu")
        ctx.expectEqual(submenu.items.map(\.title), DeveloperSpeed.allCases.map(\.title), "\(control.title)'s speeds in the menu bar's menu")
        let open = DeveloperSubmenuOpen(target: parent, in: menu)
        open.done = {
          open.windows = E2EMenuWatch.menuWindows()
          if let screen = w.screen { _ = ctx.captureScreen(screen, "developer/menu-\(control.rawValue)-open") }
          menu.cancelTracking()
        }
        open.start()
        let safety = Timer(timeInterval: 8, repeats: false) { _ in MainActor.assumeIsolated { open.cancel() } }
        RunLoop.main.add(safety, forMode: .common)
        _ = menu.popUp(positioning: nil, at: NSPoint(x: w.frame.minX + 240, y: w.frame.maxY - 40), in: nil)
        safety.invalidate()
        open.stop()
        ctx.log("\(control.title): highlighted \(open.highlighted ?? "nothing"), menu windows \(open.windows)")
        ctx.expect(open.highlighted == control.title, "the keys reached \(control.title)", open.highlighted ?? "nothing highlighted")
        ctx.expect(open.windows.count >= 2, "\(control.title)'s submenu showed beside the menu", open.windows.joined(separator: "; "))
        ctx.expectEqual(submenu.items.filter { $0.state == .on }.map(\.title), [app.developerSpeed(control).title], "the speed in use checked")
      }
    }
  }
}

/// The menu's capture, run from timers while it tracks (as the Edit menu test's).
private final class DeveloperMenuShot: @unchecked Sendable {
  var opened = false
  var read: (@MainActor () -> Void)?
  var close: (@MainActor () -> Void)?
}

/// Opens a menu's submenu by the keyboard while the menu tracks: ↓ (posted to the system, as the person's) until `target`
/// is highlighted, then →; `done` a moment later, with the submenu up. Run from timers in the menu's own run loop. Also
/// the page menu's Profile captures (`UIWorkspaceProfileTests`).
@MainActor
final class DeveloperSubmenuOpen {
  private let target: NSMenuItem
  private let menu: NSMenu
  private var timer: Timer?
  private var steps = 0
  private var opened = false
  var highlighted: String?
  var windows: [String] = []
  var done: (@MainActor () -> Void)?

  init(target: NSMenuItem, in menu: NSMenu) { self.target = target; self.menu = menu }

  func start() {
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func stop() { timer?.invalidate(); timer = nil }

  /// Closes the menu (and its submenu) if it's still up.
  func cancel() { menu.cancelTracking() }

  private func tick() {
    steps += 1
    // The menu takes a moment to come up.
    guard steps > 2 else { return }
    if opened {
      stop()
      done?()
      return
    }
    highlighted = menu.highlightedItem?.title
    if menu.highlightedItem === target {
      Self.key(124)  // →
      opened = true
    } else if steps < 30 {
      Self.key(125)  // ↓
    } else {
      stop()
      done?()
    }
  }

  private static func key(_ code: CGKeyCode) {
    for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)?.post(tap: .cghidEventTap) }
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

// Developer mode's Slow motion check, its layer-clock part (UIDeveloperModeTests): a slowed window's layer clock falls
// behind the media clock the longer it's slowed, so a delayed `LayerMotion` move must start its delay on its layer's
// clock (`Animation.caAnimation(keyPath:in:)`). On the media clock it would also wait that lag, played slowed.
extension UISuites {
  @MainActor
  static func expectDelayedMoveOnLayerClock(_ ctx: E2EContext, in window: NSWindow) {
    guard let host = window.contentView?.layer else {
      ctx.expect(false, "a layer-backed window")
      return
    }
    let probe = CALayer()
    probe.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
    probe.opacity = 0
    host.addSublayer(probe)
    defer { probe.removeFromSuperlayer() }
    let delay = 0.3
    LayerMotion.set(probe, "opacity", to: 1, animation: Animation.easeOut(duration: 0.2).delay(delay), gated: false)
    let media = CACurrentMediaTime()
    let now = probe.convertTime(media, from: nil)
    let begins = (probe.animationKeys() ?? []).compactMap { probe.animation(forKey: $0)?.beginTime }.max() ?? 0
    let wait = begins - now
    ctx.expect(wait >= 0 && wait <= delay + 0.05, "a delayed move starts its delay on the layer's clock",
               "it starts in \(wait) s of the layer's time; the layer's clock is \(media - now) s behind the media clock")
  }
}
