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
                        ["Run this page without Dew", "Extension diagnostics", "Copy page report"], "the menu's items")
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

      try await ctx.step("Run this page without Dew: no window.dew after the reload, a toast says so, then back") {
        ctx.expectEqual(try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.js(b, "typeof window.dew") }.string, "object", "Dew's bridge before")
        env.run(.developerRunWithoutDew)
        try await ctx.waitUntil("the page runs without Dew", timeout: 5) { tab.liveState.runsWithoutDewSite != nil }
        try await ctx.waitUntil("reloaded", timeout: 15) { !b.state.isLoading && b.state.mainContentLoadedAt != nil }
        _ = try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.waitForJS(b, "window.__ready === true", timeout: 10) }
        ctx.expectEqual(try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await ctx.js(b, "typeof window.dew") }.string, "undefined", "no bridge")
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

      try await ctx.step("Run this page with Dew again: the bridge is back") {
        env.run(.developerRunWithoutDew)
        try await ctx.waitUntil("off", timeout: 5) { tab.liveState.runsWithoutDewSite == nil }
        _ = try await DeveloperMode.$bypassesNoDewGate.withValue(true) {
          try await ctx.waitForJS(b, "window.__ready === true && typeof window.dew === 'object'", timeout: 15)
        }
        try await ctx.waitUntil("the toast goes", timeout: 3) { !app.toasts.toasts.contains { $0.id == DeveloperNoDewNotice.toastID(tab.id) } }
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
      try await ctx.waitUntil("the Developer menu", timeout: 3) { NSApp.mainMenu?.items.contains { $0.submenu?.title == "Developer" } == true }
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
    }
  }
}

/// The menu's capture, run from timers while it tracks (as the Edit menu test's).
private final class DeveloperMenuShot: @unchecked Sendable {
  var opened = false
  var read: (@MainActor () -> Void)?
  var close: (@MainActor () -> Void)?
}
