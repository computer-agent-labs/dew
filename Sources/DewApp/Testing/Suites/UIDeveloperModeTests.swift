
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
                        ["Run this page without Dew", "Extension diagnostics", "Copy page report", "Replay intro", "Speed",
                         "Slow the whole clock"],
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

      try await ctx.step("Speed: Dew's moves or the whole clock, applied while set, shown in the menu, Normal when developer mode goes off") {
        ctx.onCleanup { app.setDeveloperSpeed(.normal) }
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
          // Long enough for the move at the speed set now (the whole clock's too).
          let wait = Motion.duration(1.2) * max(1, prefs.developerSpeedFactor)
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
        // Dew's moves only ("Slow the whole clock" off, its command flips it): `Motion` 4× longer, the window's clock as ever.
        env.run(DeveloperSpeed.wholeClockCommandID)
        ctx.expect(!prefs.developerSlowsWholeClock, "the checkbox off")
        env.run(DeveloperSpeed.fourTimesSlower.commandID)
        ctx.expectEqual(Motion.developerFactor, 4, "Dew's moves 4× longer")
        ctx.expectEqual(DeveloperWindowClock.rootLayer(of: w)?.speed, 1, "the window's clock as ever")
        try await ctx.waitUntil("the checkbox unchecked in the menu", timeout: 3) {
          developerMenu()?.items.first { $0.title == "Slow the whole clock" }?.state == .off
        }
        let slower = try await hideSidebar("sidebar-4x-slower")
        ctx.log("the sidebar hid in \(Int(normal * 1000)) ms at Normal, \(Int(slower * 1000)) ms at 4× slower (Dew's moves)")
        if normal > 0 { ctx.expect(slower > normal * 2.5, "4× slower: the sidebar's move plays longer", "\(normal) s → \(slower) s") }

        // The whole clock (checked again): the same move about 4× longer. The sidebar's move is Core Animation, slowed by
        // the window's clock, once (not also through `Motion`, which would be about 16×).
        env.run(DeveloperSpeed.wholeClockCommandID)
        ctx.expect(prefs.developerSlowsWholeClock, "the checkbox on")
        ctx.expectEqual(Motion.developerFactor, 1, "Dew's moves as designed: the window's clock slows them")
        ctx.expectEqual(DeveloperWindowClock.rootLayer(of: w)?.speed, 0.25, "the window's clock 4× slower")
        try await ctx.waitUntil("the checkbox checked in the menu", timeout: 3) {
          developerMenu()?.items.first { $0.title == "Slow the whole clock" }?.state == .on
        }
        let wholeClock = try await hideSidebar("sidebar-whole-clock-4x")
        ctx.log("the sidebar hid in \(Int(wholeClock * 1000)) ms with the whole clock 4× slower")
        if normal > 0 {
          ctx.expect(wholeClock > normal * 2.5 && wholeClock < normal * 10, "the whole clock 4× slower: the sidebar's move plays about 4× longer, once",
                     "\(normal) s → \(wholeClock) s")
        }
        // A second slowed: the window's clock is behind the media clock, and a delayed move waits on the window's.
        await ctx.sleep(1)
        UISuites.expectDelayedMoveOnLayerClock(ctx, in: w)
        try await ctx.waitUntil("the page slowed", timeout: 5) { app.services.developer.slowMotion.count >= 1 }
        ctx.expectEqual(app.services.developer.slowMotion.rate, 0.25, "the page's playback 4× slower")

        // The Developer menu's slider (2× faster to 100× slower): a factor between two choices, here 37×, the window's
        // clock with it as it's set, the setting beside the slider.
        let sliderItem = try ctx.unwrap(developerMenu()?.items.first { $0.view is SpeedMenuSlider }, "Speed's slider in the Developer menu")
        let slider = try ctx.unwrap(sliderItem.view?.subviews.compactMap { $0 as? NSSlider }.first, "its slider")
        @MainActor func shown() -> String? { sliderItem.view?.subviews.compactMap { $0 as? NSTextField }.last?.stringValue }
        @MainActor func slide(to factor: Double) {
          slider.doubleValue = DeveloperSpeed.sliderPosition(lengthFactor: factor)
          _ = slider.sendAction(slider.action, to: slider.target)
        }
        slide(to: 37)
        ctx.expectEqual(prefs.developerSpeedFactor, 37, "the slider's factor")
        ctx.expectEqual(DeveloperWindowClock.rootLayer(of: w)?.speed, Float(1.0 / 37), "the window's clock 37× slower")
        ctx.expectEqual(shown(), "37×", "the setting beside the slider")

        // Its left end, 2× faster, the whole clock: the window's clock and the page's playback at twice the rate, and the
        // sidebar's move about half as long.
        slide(to: 0.5)
        ctx.expectEqual(prefs.developerSpeed, .twiceFaster, "the slider's left end")
        ctx.expectEqual(DeveloperWindowClock.rootLayer(of: w)?.speed, 2, "the window's clock 2× faster")
        ctx.expectEqual(app.services.developer.slowMotion.rate, 2, "the page's playback 2× faster")
        ctx.expect(app.services.developer.slowMotion.count >= 1, "the page still at the clock's rate")
        ctx.expectEqual(shown(), "2× faster", "the setting beside the slider")
        let faster = try await hideSidebar("sidebar-whole-clock-2x-faster")
        ctx.log("the sidebar hid in \(Int(faster * 1000)) ms with the whole clock 2× faster")
        if normal > 0 { ctx.expect(faster > 0 && faster < normal * 0.75, "2× faster: the sidebar's move plays shorter", "\(normal) s → \(faster) s") }

        // The menu bar's own menu: the slider at a factor set from the command bar once the menu opens, the checkbox
        // checked, no speed submenus and no note.
        env.run(DeveloperSpeed.fourTimesSlower.commandID)
        ctx.expectEqual(developerMenu()?.items.first { $0.title == "Slow the whole clock" }?.state, .on, "the checkbox checked")
        ctx.expect(developerMenu()?.items.contains { $0.submenu != nil } == false, "no speed submenus")
        ctx.expectEqual(developerMenu()?.items.first?.title, "Run this page without Dew", "no note over the tools")
        let menuSlider = try ctx.unwrap(developerMenu()?.items.compactMap { $0.view as? SpeedMenuSlider }.first, "the slider")
        menuSlider.sync(stateColumn: true)
        ctx.expectEqual(menuSlider.subviews.compactMap { $0 as? NSSlider }.first?.doubleValue ?? -1,
                        DeveloperSpeed.sliderPosition(lengthFactor: 4), "the slider at 4×")
        _ = page
        // Developer mode off: both Normal, the window's clock and the page's back, nothing kept for next time.
        app.setBoolPreference(.developerMode, false)
        try await ctx.waitUntil("Normal", timeout: 3) { app.services.developer.slowMotion.count == 0 }
        ctx.expectEqual(Motion.developerFactor, 1, "Dew's moves as designed")
        ctx.expectEqual(DeveloperWindowClock.rootLayer(of: w)?.speed, 1, "the window's clock")
        ctx.expect(app.services.runtime.onBrowserAttached == nil, "nothing watches new pages")
        app.setBoolPreference(.developerMode, true)
        ctx.expectEqual(prefs.developerSpeed, .normal, "back on: Normal")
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

    // In front: the intro takes the focus and gives it back, and its glass covers the screen (captured whole).
    s.test("developer mode: Replay intro plays over a card of its own and leaves the account, setup and the played flag",
           timeout: 300, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem, "command system").env
      let prefs = app.preferences
      let (wasShown, wasOn) = (prefs.developerModeShown, prefs.developerMode)
      ctx.onCleanup {
        IntroReplayWindow.current?.end()
        NSApp.appearance = nil
        app.setDeveloperSpeed(.normal)
        prefs.developerModeShown = true
        app.setBoolPreference(.developerMode, wasOn)
        prefs.developerModeShown = wasShown
        app.services.developer.settingChanged()
      }
      let screen = try ctx.unwrap(w.screen ?? NSScreen.main, "the screen")
      @MainActor func developerMenu() -> NSMenu? { NSApp.mainMenu?.items.first { $0.submenu?.title == "Developer" }?.submenu }
      /// What the replay must leave as it was: signed in, setup done, the intro's played flag, the pages.
      @MainActor func untouched() -> String {
        let played = app.machineDefaults.object(forKey: FirstLaunchIntroStore.playedKey).map { "\($0)" } ?? "unset"
        let setup = OnboardingStateStore(userDataDirectory: app.services.dataDirectory).load().completed
        let pages = app.services.library.workspaces.map(\.tabs.count)
        return "signIn \(app.requiresSignIn) setup \(setup) played \(played) pages \(pages)"
      }
      @MainActor func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        let event = try ctx.unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                    isARepeat: false, keyCode: code), "a key")
        NSApp.sendEvent(event)
      }
      @MainActor func story() -> Double { IntroReplayWindow.current?.storyTime ?? -.infinity }
      @MainActor func skipButton() -> IntroSkipButton? {
        NSApp.windows.lazy.filter(\.isVisible).compactMap { $0.contentView as? IntroSkipButton }.first
      }
      /// A real click at `point` (screen points), as the mouse's: through the window server, to whichever window is there.
      @MainActor func click(at point: NSPoint, hovering: (@MainActor () -> Void)? = nil) async {
        let at = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
          E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left))
          await ctx.sleep(type == .mouseMoved ? 0.3 : 0.06)
          if type == .mouseMoved { hovering?() }
        }
      }
      ctx.expect(!app.requiresSignIn, "signed in")
      let before = untouched()

      try await ctx.step("developer mode off: no Developer menu, and the command does nothing") {
        prefs.developerModeShown = true
        app.setBoolPreference(.developerMode, false)
        app.services.developer.settingChanged()
        try await ctx.waitUntil("no Developer menu", timeout: 3) { developerMenu() == nil }
        ctx.captureScreen(screen, "developer/replay-intro-off-menu-bar")
        env.run(.developerReplayIntro)
        await ctx.sleep(1)
        ctx.expect(IntroReplayWindow.current == nil, "no replay")
        ctx.expect(!env.paletteCommands().contains { $0.id == .developerReplayIntro }, "no command-bar row")
      }

      app.setBoolPreference(.developerMode, true)
      app.services.developer.settingChanged()
      try await ctx.waitUntil("the Developer menu", timeout: 3) { developerMenu() != nil }
      ctx.expect(developerMenu()?.items.contains { $0.title == "Replay intro" } == true, "Replay intro in the Developer menu")
      ctx.expect(!env.paletteCommands().contains { $0.id == .developerReplayIntro }, "still no command-bar row")

      // The whole intro, light then dark: the ripple, the name, the welcome waiting, Get started (Return), the card at
      // rest, then Escape.
      for scheme in [ColorSchemeSetting.light, .dark] {
        try await ctx.step("the replay, \(scheme.rawValue)") {
          NSApp.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
          await ctx.sleep(0.5)
          env.run(.developerReplayIntro)
          let replay = try ctx.unwrap(IntroReplayWindow.current, "a replay")
          let card = replay.cardWindow
          try await ctx.waitUntil("the card's window shows", timeout: 3) { card.isVisible }
          ctx.expect(card !== w && card.contentView is SignInCard, "a card window of its own")
          try await ctx.waitUntil("Skip intro shows", timeout: 10) { skipButton()?.alphaValue == 1 }
          ctx.captureScreen(screen, "developer/replay-intro-\(scheme.rawValue)-0-skip")
          try await ctx.waitUntil("the glass plays", timeout: 10) { story() >= 1.2 }
          ctx.expect(NSApp.windows.contains { $0.isVisible && $0.level.rawValue > NSWindow.Level.screenSaver.rawValue },
                     "the glass over everything")
          ctx.captureScreen(screen, "developer/replay-intro-\(scheme.rawValue)-1-ripple")
          try await ctx.waitUntil("the name writes itself", timeout: 15) { story() >= 6.8 }
          ctx.captureScreen(screen, "developer/replay-intro-\(scheme.rawValue)-2-name")
          try await ctx.waitUntil("the welcome waits", timeout: 10) { story() >= IntroTiming.current.holdAt }
          await ctx.sleep(2.5)
          ctx.expectEqual(story(), IntroTiming.current.holdAt, "held at the welcome")
          ctx.expect(skipButton()?.takesClicks == false && skipButton()?.alphaValue == 0, "Skip intro is gone at the welcome")
          ctx.captureScreen(screen, "developer/replay-intro-\(scheme.rawValue)-3-welcome")
          try press(36, "\r", in: card)
          try await ctx.waitUntil("the card at rest, the windows back", timeout: 40) { replay.isAtRest }
          await ctx.sleep(1)
          ctx.captureScreen(screen, "developer/replay-intro-\(scheme.rawValue)-4-rest")
          ctx.expect(card.isKeyWindow, "the card has the focus at rest")
          try press(53, "\u{1b}", in: card)
          try await ctx.waitUntil("Escape closes it", timeout: 3) { IntroReplayWindow.current == nil }
          ctx.expect(!card.isVisible, "the card's window gone")
          try await ctx.waitUntil("the window it came from has the focus", timeout: 3) { w.isKeyWindow }
          ctx.expectEqual(untouched(), before, "nothing of the account, setup, played flag or pages changed")
        }
      }
      NSApp.appearance = nil

      for way in ["Skip intro", "Escape"] {
        try await ctx.step("\(way) goes to the welcome; a click elsewhere doesn't") {
          env.run(.developerReplayIntro)
          let replay = try ctx.unwrap(IntroReplayWindow.current, "a replay")
          try await ctx.waitUntil("Skip intro takes clicks", timeout: 10) { skipButton()?.takesClicks == true }
          let button = try ctx.unwrap(skipButton(), "Skip intro"), skipWindow = try ctx.unwrap(button.window, "its window")
          ctx.expect(abs(skipWindow.frame.maxX - (screen.frame.maxX - 40)) < 1 && abs(skipWindow.frame.minY - (screen.frame.minY + 40)) < 1,
                     "at the screen's bottom right", "\(skipWindow.frame) on \(screen.frame)")
          // On the glass beside the card, then on the card's window, still clear.
          await click(at: NSPoint(x: screen.frame.minX + 60, y: screen.frame.midY))
          await click(at: NSPoint(x: replay.cardWindow.frame.midX, y: replay.cardWindow.frame.minY + 60))
          await ctx.sleep(0.5)
          ctx.expect(button.takesClicks && story() < IntroTiming.current.holdAt, "a click elsewhere skips nothing")
          if way == "Escape" {
            try press(53, "\u{1b}", in: replay.cardWindow)
          } else {
            await click(at: NSPoint(x: skipWindow.frame.midX, y: skipWindow.frame.midY)) {
              ctx.captureScreen(screen, "developer/replay-intro-skip-hover")
            }
          }
          try await ctx.waitUntil("at the welcome", timeout: 1) { story() == IntroTiming.current.holdAt }
          try await ctx.waitUntil("Skip intro goes", timeout: 2) { button.alphaValue == 0 && !button.takesClicks }
          await ctx.sleep(1)
          ctx.expectEqual(story(), IntroTiming.current.holdAt, "it waits there for Get started")
          ctx.captureScreen(screen, "developer/replay-intro-skipped-\(way == "Escape" ? "escape" : "button")")
          try press(13, "w", .command, in: replay.cardWindow)
          try await ctx.waitUntil("it ends, the windows back", timeout: 30) { IntroReplayWindow.current == nil }
          ctx.expect(skipButton() == nil, "nothing of Skip intro is left")
          ctx.expectEqual(untouched(), before, "nothing changed")
        }
      }

      try await ctx.step("at Speed 4× slower its clock runs 4× slower, and ⌘W ends it at once") {
        app.setDeveloperSpeed(.fourTimesSlower)
        env.run(.developerReplayIntro)
        let replay = try ctx.unwrap(IntroReplayWindow.current, "a replay")
        // The card shows the story only once the ring starts (about 4 s in), 4× longer here.
        try await ctx.waitUntil("the story shows on the card", timeout: 40) { story() > 0.05 }
        let (s0, t0) = (story(), CACurrentMediaTime())
        await ctx.sleep(2)
        let rate = (story() - s0) / (CACurrentMediaTime() - t0)
        ctx.expect(rate > 0.2 && rate < 0.3, "a quarter of the clock", "\(rate)")
        try press(13, "w", .command, in: replay.cardWindow)
        ctx.expect(replay.cardWindow.alphaValue == 0, "the card out of sight at once")
        try await ctx.waitUntil("it ends, the windows back", timeout: 30) { IntroReplayWindow.current == nil }
        ctx.expect(w.isVisible, "the browser window still there")
        ctx.expectEqual(untouched(), before, "⌘W closed no page")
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
      // Speed set between two choices, the slider between its ends, the checkbox checked.
      ctx.onCleanup { app.setDeveloperSpeed(.normal) }
      app.setDeveloperSlowsWholeClock(true)
      app.setDeveloperSpeedFactor(37)
      @MainActor func developerMenu() -> NSMenu? { NSApp.mainMenu?.items.first { $0.submenu?.title == "Developer" }?.submenu }
      @MainActor func checkbox() -> NSMenuItem? { developerMenu()?.items.first { $0.title == "Slow the whole clock" } }
      try await ctx.waitUntil("the Developer menu, its checkbox checked", timeout: 3) { checkbox()?.state == .on }
      let menu = try ctx.unwrap(developerMenu(), "Developer menu")
      /// `menu` popped up as the menu bar's opens it, captured on screen as `name`, then closed; whether it showed.
      @MainActor func popUpAndCapture(_ menu: NSMenu, _ name: String) -> Bool {
        let shot = DeveloperMenuShot()
        shot.read = {
          shot.opened = E2EMenuWatch.hasMenuWindow()
          if let screen = w.screen { _ = ctx.captureScreen(screen, name) }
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
        return shot.opened
      }
      for scheme in [ColorSchemeSetting.light, .dark] {
        NSApp.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        await ctx.sleep(0.5)
        ctx.expect(popUpAndCapture(menu, "developer/menu-\(scheme.rawValue)"), "the menu showed (\(scheme.rawValue))")
      }
      NSApp.appearance = nil

      // The slider and its checkbox, in the menu: no note over the tools, the setting beside the slider, the checkbox
      // checked.
      ctx.expectEqual(menu.items.first?.title, "Run this page without Dew", "no note over the tools")
      let slider = try ctx.unwrap(menu.items.compactMap { $0.view as? SpeedMenuSlider }.first, "Speed's slider")
      @MainActor func labels() -> [String] { slider.subviews.compactMap { $0 as? NSTextField }.map(\.stringValue) }
      ctx.expectEqual(labels(), ["Speed", "37×"], "its title and the setting beside it")
      ctx.expectEqual(menu.items.first { $0.title == "Slow the whole clock" }?.state, .on, "the checkbox checked")

      // The slider moved with the menu open (its tracking under way), to 100×: the speed is set at once and shown beside
      // it, and the menu bar isn't built again, then or after (nothing in it but the slider shows the speed).
      let control = try ctx.unwrap(slider.subviews.compactMap { $0 as? NSSlider }.first, "the slider's control")
      let mainBefore = NSApp.mainMenu
      let drag = DeveloperMenuShot()
      var whileOpen: (sameMenuBar: Bool, shown: [String], factor: Double)?
      drag.read = {
        drag.opened = E2EMenuWatch.hasMenuWindow()
        control.doubleValue = DeveloperSpeed.sliderPosition(lengthFactor: 100)
        _ = control.sendAction(control.action, to: control.target)
      }
      drag.close = {
        whileOpen = (NSApp.mainMenu === mainBefore, labels(), prefs.developerSpeedFactor)
        menu.cancelTracking()
      }
      let slide = Timer(timeInterval: 0.6, repeats: false) { _ in MainActor.assumeIsolated { drag.read?() } }
      let check = Timer(timeInterval: 1.4, repeats: false) { _ in MainActor.assumeIsolated { drag.close?() } }
      RunLoop.main.add(slide, forMode: .common)
      RunLoop.main.add(check, forMode: .common)
      _ = menu.popUp(positioning: nil, at: NSPoint(x: w.frame.minX + 240, y: w.frame.maxY - 40), in: nil)
      slide.invalidate()
      check.invalidate()
      ctx.expect(drag.opened, "the menu showed for the drag")
      let seen = try ctx.unwrap(whileOpen, "read while the menu was open")
      ctx.expectEqual(seen.factor, 100, "the speed set as it's dragged")
      ctx.expectEqual(seen.shown, ["Speed", "100×"], "the setting beside the slider as it's dragged")
      ctx.expect(seen.sameMenuBar, "the menu bar not built again while the menu is open")
      await ctx.sleep(0.5)
      ctx.expect(NSApp.mainMenu === mainBefore, "nor once it closed")

      // The checkbox off: no item in the menu checked, so the menu draws no checkmark column, and "Speed" moves in with
      // the items' titles (captured for review, light).
      app.setDeveloperSlowsWholeClock(false)
      try await ctx.waitUntil("the checkbox unchecked", timeout: 3) { checkbox()?.state == .off }
      let unchecked = try ctx.unwrap(developerMenu(), "Developer menu")
      NSApp.appearance = NSAppearance(named: .aqua)
      await ctx.sleep(0.5)
      ctx.expect(popUpAndCapture(unchecked, "developer/menu-light-unchecked"), "the menu showed (unchecked)")
      NSApp.appearance = nil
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
    for down in [true, false] { E2ERealInput.post(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)) }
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
