#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore
import DewEngine

/// The person's ways back to a page in a browser window left on another desktop take them there (`DesktopFollow`,
/// through the window's own bring-forward, `MainWindow.makeKeyAndOrderFront`): ⌥O and "Keep in" in a link's
/// mini-window, a modal asked for there, a page of a workspace another window shows, the Window menu, the Dock's menu,
/// a link from another app with previews off; and, with a page shown in the main window, Dew brought forward by another
/// app (`open -a`, its activation), whose switch the page's engine window must not keep macOS from. An agent's `dew go`
/// (with Dew in front or behind another app), a script's `select` and a page's own ask to be shown don't. The person
/// goes to another desktop (⌃→, one added in Mission Control when there's one only), the way in is set up there, the
/// path runs. "Open subpage?" Yes (`DesktopFollow` since it was added) runs first and last: a harness that can't see a
/// switch fails there, and so does a modifier key left down by a desktop change. Each path logs one `DESKTOP` line.
/// Needs "switch to a Space with open windows for the application", Accessibility and event posting: a test Mac's VM
/// (`--macos 26`); the Mac hosts have the switch off. `--e2e-desktop-cases=a,b` runs only those.
extension UISuites {
  func addDesktopFollowTests(_ s: E2ESuite) {
    // What keeps macOS from that switch, checked on any Mac (no desktop change): a window of Dew's that shows nothing but
    // floats onto the desktop showing, as a transient, stationary or all-desktops window does, counts as Dew's window
    // there. The page's engine window (alpha 0, the page's size, on the browser window) did. Every window of Dew's on
    // screen that shows nothing stays on its own desktop.
    s.test("desktop: no invisible window of Dew's floats onto the desktop showing, a page's engine window included",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let workspace = try ctx.unwrap(app.library.currentWorkspace, "the main window's workspace")
      let page = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/tab", ["n": "desktop-float"]), switchToTab: true),
                                "a page in the main window")
      ctx.onCleanup { app.actions.removeTab(page, canUndo: false) }
      try await ctx.waitUntil("the page's engine window on the main window", timeout: 15) {
        NSApp.windows.contains { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible && $0.parent === w }
      }
      await ctx.sleep(0.5)
      let floats: NSWindow.CollectionBehavior = [.transient, .stationary, .canJoinAllSpaces, .moveToActiveSpace]
      let invisible = NSApp.windows.filter { $0.isVisible && ($0.alphaValue == 0 || DewEngineBootstrap.isGhostWindow($0)) }
      @MainActor func describe(_ window: NSWindow) -> String {
        let ghost = DewEngineBootstrap.isGhostWindow(window) ? " (page's engine window)" : ""
        return "\(type(of: window))\(ghost) \(Int(window.frame.width))×\(Int(window.frame.height)) behavior 0x"
          + String(window.collectionBehavior.rawValue, radix: 16)
      }
      ctx.log("DESKTOP invisible windows on screen: \(invisible.map(describe).joined(separator: "; "))")
      ctx.expect(invisible.contains { DewEngineBootstrap.isGhostWindow($0) }, "the page's engine window is among them")
      let floating = invisible.filter { !$0.collectionBehavior.isDisjoint(with: floats) }
      ctx.expect(floating.isEmpty, "none floats onto the desktop showing", floating.map(describe).joined(separator: "; "))
      // A child takes its parent's level, and AppKit makes a window that's neither managed nor transient transient at any
      // level but normal: a browser window's engine windows stay at the normal level (picture in picture's float with it,
      // as they should).
      let raised = invisible.filter { DewEngineBootstrap.isGhostWindow($0) && $0.parent === w && $0.level != .normal }
      ctx.expect(raised.isEmpty, "the main window's engine windows are at the normal level", raised.map { "level \($0.level.rawValue)" }.joined(separator: "; "))
    }

    s.test("desktop: the person's ways back to a page take them to its window's desktop; an agent's don't",
           timeout: 1200, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let dew = Bundle.main.bundleURL.path
      let switches = CFPreferencesCopyAppValue("workspaces-auto-swoosh" as CFString, "com.apple.dock" as CFString) as? Bool != false
      guard switches else { try ctx.envBlocked("\"switch to a Space with open windows for the application\" is off here") }
      guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { try ctx.envBlocked("no Accessibility or event posting here") }
      let home = try ctx.unwrap(DesktopSpaces.desktops(of: w).first, "the main window's desktop")
      if DesktopSpaces.other(than: home) == nil { MissionControlDesktops.addDesktop() }
      let away = try ctx.unwrap(DesktopSpaces.other(than: home), "a second desktop (added in Mission Control)")
      ctx.log("DESKTOP setup: home \(home), away \(away), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

      let only = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--e2e-desktop-cases=") }
        .map { Set($0.dropFirst("--e2e-desktop-cases=".count).split(separator: ",").map(String.init)) }
      func runs(_ key: String) -> Bool { only?.contains(key) ?? true }

      var results: [(String, String)] = []
      var voids: [String] = []

      /// Modifier keys the window server has down, for the whole session and the HID state.
      @MainActor func held() -> String {
        let mask: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
        let session = CGEventSource.flagsState(.combinedSessionState).intersection(mask)
        let hid = CGEventSource.flagsState(.hidSystemState).intersection(mask)
        func name(_ f: CGEventFlags) -> String {
          var out: [String] = []
          if f.contains(.maskControl) { out.append("ctrl") }
          if f.contains(.maskAlternate) { out.append("opt") }
          if f.contains(.maskCommand) { out.append("cmd") }
          if f.contains(.maskShift) { out.append("shift") }
          return out.isEmpty ? "none" : out.joined(separator: "+")
        }
        return session.isEmpty && hid.isEmpty ? "none" : "session \(name(session)), hid \(name(hid))"
      }
      /// After a desktop change: a held modifier voids the case.
      @MainActor func modsClear(_ label: String, _ when: String) -> Bool {
        let h = held()
        ctx.log("DESKTOP \(label): modifiers after \(when): \(h)")
        if h != "none" { voids.append("\(label) (\(when): \(h))") }
        return h == "none"
      }

      /// The display and Dew's windows back home, Dew active, the main window key.
      @MainActor func backHome() async {
        if w.isMiniaturized { w.deminiaturize(nil) }
        if DesktopSpaces.desktops(of: w) != [home] { DesktopSpaces.move(w, to: home) }
        if DesktopSpaces.active() != home { await MissionControlDesktops.step(toward: home, from: DesktopSpaces.active(), ctx) }
        windows.activate(app)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        _ = await ctx.poll(timeout: 3) { NSApp.isActive && w.isKeyWindow && w.isOnActiveSpace }
        _ = modsClear("reset", "back home")
        await ctx.sleep(0.5)
      }
      ctx.onCleanup { await backHome() }

      /// The person goes to the other desktop (⌃→), the main window left home.
      @MainActor func goAway(_ label: String) async throws -> Bool {
        await backHome()
        await MissionControlDesktops.step(toward: away, from: home, ctx)
        try await ctx.waitUntil("\(label): the display on the other desktop", timeout: 5) { DesktopSpaces.active() == away }
        try ctx.require(!w.isOnActiveSpace, "\(label): the main window off the desktop showing")
        return modsClear(label, "⌃→")
      }

      /// Another app's window in front on the desktop showing.
      @MainActor func cover(_ label: String) async throws -> CoverWindow {
        let area = try ctx.unwrap(NSScreen.screens.first, "primary display").visibleFrame
        let window = try await CoverWindow(ctx, NSRect(x: area.minX + 80, y: area.minY + 80, width: 700, height: 500))
        ctx.onCleanup { window.close() }
        try await ctx.waitUntil("\(label): the other app in front", timeout: 8) {
          !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
        }
        return window
      }

      /// A link from the other app (Launch Services): its mini-window on the desktop showing, key, Dew active.
      @MainActor func linkMini(_ label: String) async throws -> (NSWindow, BrowserTab, any BrowserHandle) {
        let url = try ctx.fixture("/popup/links.html", ["via": "desktop-\(label)-\(UUID().uuidString.prefix(8))"])
        try UISuites.launchServicesOpen(["-a", dew, url.absoluteString])
        try await ctx.waitUntil("\(label): its mini-window opens", timeout: 8) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "\(label): its page")
        ctx.onCleanup {
          for child in tab.workspace?.tabs.filter({ $0.liveState.opener === tab }) ?? [] { app.actions.removeTab(child, canUndo: false) }
          app.actions.removeTab(tab, canUndo: false)
        }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "\(label): its mini-window")
        ctx.env.registerOwnWindow(mini)
        try await ctx.waitUntil("\(label): Dew active with the mini-window key", timeout: 5) { NSApp.isActive && mini.isKeyWindow }
        try ctx.require(mini.isOnActiveSpace && !w.isOnActiveSpace, "\(label): the mini-window here, the main window on its own desktop")
        let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "\(label): its page's browser")
        _ = try await ctx.waitForJS(b, "document.readyState === 'complete' && !!document.getElementById('blank-opener')", timeout: 10)
        await ctx.sleep(0.4)
        return (mini, tab, b)
      }

      /// Where the person is after the path ran: the window's desktop (switched), still theirs with the window there
      /// (didn't switch), or the window brought to theirs.
      @MainActor func outcome(_ label: String, _ target: NSWindow, wait: TimeInterval = 3) async -> String {
        _ = await ctx.poll(timeout: wait, interval: 0.05) { DesktopSpaces.active() == home && target.isOnActiveSpace }
        await ctx.sleep(0.4)
        let now = DesktopSpaces.active(), on = DesktopSpaces.desktops(of: target)
        let verdict = now == home ? "switched" : on.contains(now) ? "window came to the person's desktop" : "didn't switch"
        if let screen = NSScreen.screens.first { ctx.captureScreen(screen, "desktop-\(label)") }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        ctx.log("DESKTOP \(label): \(verdict) | showing \(now == home ? "home" : now == away ? "away" : "\(now)"), window on \(on), "
                  + "Dew active \(NSApp.isActive), window key \(target.isKeyWindow), front app \(front), "
                  + "children \(target.childWindows?.count ?? 0)")
        _ = modsClear(label, "the path")
        ctx.log("DESKTOP \(label) trace: \(DesktopFollow.traceForTests.suffix(8).joined(separator: " | "))")
        results.append((label, verdict))
        return verdict
      }

      /// "Open subpage?" Yes in a link's mini-window: through `DesktopFollow`.
      @MainActor func control(_ label: String) async throws {
        guard try await goAway(label) else { return }
        let c = try await cover(label)
        defer { c.close() }
        let (mini, tab, b) = try await linkMini(label)
        await E2EInput.click(at: try await ctx.windowPoint(for: "#blank-opener", handle: b), in: mini, modifiers: [])
        try await ctx.waitUntil("\(label): \"Open subpage?\" asked", timeout: 4) {
          app.effects.miniWindows.prompt(for: tab.id)?.request?.title == "Open subpage?"
        }
        await E2EInput.press(.returnKey, in: mini)
        _ = await outcome(label, w)
      }

      /// A second browser window on the desktop showing, Dew active, it key: a workspace of its own.
      @MainActor func secondWindow(_ label: String) async throws -> (AppState, NSWindow) {
        let elsewhere = app.actions.createWorkspace(title: "Elsewhere \(Int.random(in: 100...999))", icon: "🗂️", goTo: false)
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: elsewhere.id.uuidString) }
        let area = try ctx.unwrap(NSScreen.screens.first, "primary display").visibleFrame
        let other = windows.openWindow(showing: elsewhere, frame: NSRect(x: area.minX + 60, y: area.minY + 40, width: 900, height: 640))
        let w2 = try ctx.unwrap(other.window, "\(label): the second window")
        ctx.env.registerOwnWindow(w2)
        ctx.onCleanup { if !other.isClosed { w2.close() } }
        windows.activate(other)
        NSApp.activate(ignoringOtherApps: true)
        w2.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(label): the second window here, key", timeout: 5) {
          NSApp.isActive && w2.isKeyWindow && w2.isOnActiveSpace && windows.active === other
        }
        return (other, w2)
      }

      @MainActor func expectSwitch(_ label: String, _ verdict: String) {
        ctx.expect(verdict == "switched", "\(label): the person is taken to the main window's desktop", verdict)
      }

      /// The main window's page engine windows, shown, on its desktop and not on the person's: attached while the window
      /// was away, they stay with it.
      @MainActor func enginesWithWindow(_ label: String) {
        let engines = NSApp.windows.filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible && $0.parent === w }
        let on = DesktopSpaces.desktops(of: w), at = engines.map { DesktopSpaces.desktops(of: $0) }
        ctx.log("DESKTOP \(label): main window on \(on), its engine windows on \(at), showing \(DesktopSpaces.active())")
        ctx.expect(!engines.isEmpty && at.allSatisfy { $0 == on } && engines.allSatisfy { !$0.isOnActiveSpace || w.isOnActiveSpace },
                   "\(label): the page's engine window is on the main window's desktop", "window on \(on), engine windows on \(at)")
      }

      // Positive control, first.
      if runs("control") { try await control("control-start") }

      // ⌥O in a link's mini-window: the page back in the main window (`returnFromMiniWindow`).
      if runs("opt-o"), try await goAway("opt-o") {
        let c = try await cover("opt-o")
        defer { c.close() }
        let (mini, tab, _) = try await linkMini("opt-o")
        await E2EInput.press("o", modifiers: .option, in: mini)
        try await ctx.waitUntil("opt-o: the page back in the main window", timeout: 4) { !app.effects.miniWindows.isOpen(tab) }
        expectSwitch("opt-o", await outcome("opt-o", w))
      }

      // "Keep in <workspace>" on a link's mini-window, clicked.
      if runs("keep-in"), try await goAway("keep-in") {
        let c = try await cover("keep-in")
        defer { c.close() }
        let (mini, tab, _) = try await linkMini("keep-in")
        let keep = try await ctx.visibleControl("miniWindow.openIn.\(tab.id.uuidString)", in: mini, "Keep in")
        await E2EInput.click(at: NSPoint(x: keep.midX, y: keep.midY), in: mini)
        try await ctx.waitUntil("keep-in: the page back in the main window", timeout: 4) { !app.effects.miniWindows.isOpen(tab) }
        expectSwitch("keep-in", await outcome("keep-in", w))
      }

      // A modal asked for in the mini-window but shown in the browser window (Settings, the command bar): the window with
      // it (`bringWindowForwardFromMiniWindow`).
      if runs("modal-from-mini"), try await goAway("modal-from-mini") {
        let c = try await cover("modal-from-mini")
        defer { c.close() }
        let (_, tab, _) = try await linkMini("modal-from-mini")
        app.bringWindowForwardFromMiniWindow()
        expectSwitch("modal-from-mini", await outcome("modal-from-mini", w))
        app.effects.closeMiniWindow(tab)
      }

      // A page of the workspace the main window shows, picked in a window on the person's desktop (the command bar's
      // switch to a page, a workspace switch): that window comes forward (`libraryWindowStateDidChange`).
      if runs("other-window"), try await goAway("other-window") {
        let (other, w2) = try await secondWindow("other-window")
        let target = try ctx.unwrap(app.mainPaneTab, "other-window: the main window's page")
        other.goToTab(target.id)
        expectSwitch("other-window", await outcome("other-window", w))
        // Closed: a Dew window left on that desktop is what a Dock click there shows, with no switch.
        w2.close()
      }

      // The Window menu's item for the main window, Dew in front on the person's desktop.
      if runs("window-menu"), try await goAway("window-menu") {
        let (_, w2) = try await secondWindow("window-menu")
        let menu = try ctx.unwrap(NSApp.windowsMenu, "window-menu: the Window menu")
        menu.update()
        let index = try ctx.unwrap(menu.items.firstIndex { ($0.target as AnyObject?) === w }, "window-menu: the main window's item")
        menu.performActionForItem(at: index)
        expectSwitch("window-menu", await outcome("window-menu", w))
        w2.close()
      }

      // A link from another app with Settings › Pages & Links' previews off: it shows in the main window.
      if runs("link-main"), try await goAway("link-main") {
        let mode = app.library.linkPreviewMode
        app.library.linkPreviewMode = .never
        defer { app.library.linkPreviewMode = mode }
        let c = try await cover("link-main")
        defer { c.close() }
        let url = try ctx.fixture("/popup/links.html", ["via": "desktop-link-main-\(UUID().uuidString.prefix(8))"])
        try UISuites.launchServicesOpen(["-a", dew, url.absoluteString])
        try await ctx.waitUntil("link-main: its page made", timeout: 8) { app.library.allTabs.contains { $0.url == url } }
        if let tab = app.library.allTabs.first(where: { $0.url == url }) { ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) } }
        expectSwitch("link-main", await outcome("link-main", w, wait: 4))
        ctx.expect(app.mainPaneTab?.url == url, "link-main: the link's page shows in the main window")
      }

      // The Dock: the icon (macOS goes there itself) and the window picked in its menu, through the Dock's Accessibility.
      @MainActor func dockItem() -> AXUIElement? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let name = NSRunningApplication.current.localizedName ?? ""
        @MainActor func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
          var v: AnyObject?
          return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
        }
        @MainActor func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
          if depth > 4 { return nil }
          if attr(e, kAXSubroleAttribute) as? String == "AXApplicationDockItem", attr(e, kAXTitleAttribute) as? String == name { return e }
          for child in attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { if let f = find(child, depth + 1) { return f } }
          return nil
        }
        return find(AXUIElementCreateApplication(dock.processIdentifier), 0)
      }
      if runs("dock-click"), try await goAway("dock-click") {
        let c = try await cover("dock-click")
        defer { c.close() }
        let item = try ctx.unwrap(dockItem(), "dock-click: Dew's Dock item")
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        expectSwitch("dock-click", await outcome("dock-click", w))
      }
      if runs("dock-menu"), try await goAway("dock-menu") {
        let c = try await cover("dock-menu")
        defer { c.close() }
        let item = try ctx.unwrap(dockItem(), "dock-menu: Dew's Dock item")
        AXUIElementPerformAction(item, "AXShowMenu" as CFString)
        @MainActor func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
          var v: AnyObject?
          return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
        }
        @MainActor func shownMenus() -> [AXUIElement] {
          (attr(item, kAXChildrenAttribute) as? [AXUIElement] ?? []).filter { attr($0, kAXRoleAttribute) as? String == kAXMenuRole as String }
        }
        // The Dock asks Dew for its items as it shows the menu: Dew's main thread free first (an AX call to the Dock blocks
        // it, and the Dock then marks Dew not responding), then sparse looks until the items are in.
        await ctx.sleep(1)
        _ = await ctx.poll(timeout: 3, interval: 0.3) { shownMenus().contains { !(attr($0, kAXChildrenAttribute) as? [AXUIElement] ?? []).isEmpty } }
        let menus = shownMenus()
        let entries = menus.flatMap { attr($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        let titles = entries.map { attr($0, kAXTitleAttribute) as? String ?? "" }
        guard let pick = entries.first(where: { (attr($0, kAXTitleAttribute) as? String).map { !$0.isEmpty && $0 == w.title } == true }) else {
          for m in menus { AXUIElementPerformAction(m, kAXCancelAction as CFString) }
          throw E2EFailure(description: "dock-menu: no item titled \"\(w.title)\" in \(titles)")
        }
        AXUIElementPerformAction(pick, kAXPressAction as CFString)
        expectSwitch("dock-menu", await outcome("dock-menu", w))
      }

      // Dew brought forward from the other desktop by another app, the main window showing a page (its engine window
      // rides on the main window, as in everyday use): `open -a` with nothing to open (Launch Services, as Spotlight,
      // Raycast or a terminal; it also reaches `BrowserWindows.reopen`), and the app in front handing Dew the front and
      // activating it, as a launcher's "switch to" does (no reopen: macOS's own switch alone). macOS goes to the main
      // window's desktop, as for any app.
      @MainActor func pageShown(_ label: String) async throws -> BrowserTab {
        let workspace = try ctx.unwrap(app.library.currentWorkspace, "\(label): the main window's workspace")
        let page = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/tab", ["n": "desktop-\(label)"]), switchToTab: true),
                                  "\(label): a page in the main window")
        try await ctx.waitUntil("\(label): the page's engine window on the main window", timeout: 15) {
          NSApp.windows.contains { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible && $0.parent === w }
        }
        await ctx.sleep(0.5)
        return page
      }
      for (key, trigger) in [("open-a", "open -a"), ("app-activate", "the other app")] {
        guard runs(key) else { continue }
        let page = try await pageShown(key)
        defer { app.actions.removeTab(page, canUndo: false) }
        guard try await goAway(key) else { continue }
        let c = try await cover(key)
        defer { c.close() }
        if key == "open-a" { try UISuites.launchServicesOpen(["-a", dew]) } else { c.activate(pid: ProcessInfo.processInfo.processIdentifier) }
        try await ctx.waitUntil("\(key): \(trigger) brings Dew forward", timeout: 5) { NSApp.isActive }
        expectSwitch(key, await outcome(key, w))
      }

      // An agent's `dew go` to a page of the main window's workspace, another window active on the person's desktop: the
      // main window isn't pulled there, nor the person to it. With Dew behind another app, and with Dew in front.
      if runs("agent-go"), try await goAway("agent-go-behind") {
        let (_, w2) = try await secondWindow("agent-go-behind")
        defer { w2.close() }
        let c = try await cover("agent-go-behind")
        defer { c.close() }
        let target = try ctx.unwrap(app.mainPaneTab, "agent-go-behind: the main window's page")
        let (dewArgs, _) = try await self.dewTool(ctx, delegate)
        let r = await dewArgs(["go", target.id.uuidString])
        ctx.log("DESKTOP agent-go-behind: exit \(r.status) \(r.stderr)")
        let verdict = await outcome("agent-go-behind", w, wait: 2.5)
        ctx.expect(verdict == "didn't switch", "agent-go-behind: the person stays, the main window stays on its desktop", verdict)
        ctx.expect(!NSApp.isActive, "agent-go-behind: Dew stays behind the other app")
      }
      if runs("agent-go"), try await goAway("agent-go-front") {
        let (_, w2) = try await secondWindow("agent-go-front")
        defer { w2.close() }
        let target = try ctx.unwrap(app.mainPaneTab, "agent-go-front: the main window's page")
        let (dewArgs, _) = try await self.dewTool(ctx, delegate)
        let r = await dewArgs(["go", target.id.uuidString])
        ctx.log("DESKTOP agent-go-front: exit \(r.status) \(r.stderr)")
        let verdict = await outcome("agent-go-front", w, wait: 2.5)
        ctx.expect(verdict == "didn't switch", "agent-go-front: the person stays, the main window stays on its desktop", verdict)
      }
      // A script's `select` of that page (another app's Apple event, as Raycast sends): the same, with Dew in front.
      if runs("applescript"), try await goAway("applescript-front") {
        let (_, w2) = try await secondWindow("applescript-front")
        defer { w2.close() }
        let target = try ctx.unwrap(app.mainPaneTab, "applescript-front: the main window's page")
        let r = await UISuites.appleScript("select (first tab whose id is \"\(target.id.uuidString)\")")
        ctx.log("DESKTOP applescript-front: exit \(r.status) \(r.err)")
        try ctx.require(r.ok, "applescript-front: the script ran", r.err)
        let verdict = await outcome("applescript-front", w, wait: 2.5)
        ctx.expect(verdict == "didn't switch", "applescript-front: the person stays, the main window stays on its desktop", verdict)
      }
      // A page of the main window's workspace, loaded behind its page, asks to be shown: the engine's `.pageFocus`, as it
      // passes up the page's `window.focus()` and an extension's `tabs.update` (handed to Dew here as the engine does:
      // Blink raises a page for `window.focus()` only in a notification's click or from its opener, which the engine's
      // notifications self-test drives). It's shown in its window, and nothing more. Another window in front with Dew
      // active, and Dew behind another app.
      for behind in [false, true] {
        let label = behind ? "page-focus-behind" : "page-focus-front"
        guard runs("page-focus"), try await goAway(label) else { continue }
        let (other, w2) = try await secondWindow(label)
        defer { if !other.isClosed { w2.close() } }
        let shown = try ctx.unwrap(app.mainPaneTab, "\(label): the main window's page")
        let workspace = try ctx.unwrap(shown.workspace, "\(label): the main window's workspace")
        let asker = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/tab", ["n": label]), switchToTab: false),
                                   "\(label): a page behind it")
        defer { app.actions.removeTab(asker, canUndo: false) }
        let page = try ctx.unwrap(app.runtime.ensureBrowser(for: asker, startsHidden: true), "\(label): its browser")
        let c = behind ? try await cover(label) : nil
        defer { c?.close() }
        let asked = DesktopFollow.traceForTests.count
        page.delegate?.browser(page, requestsActivation: .pageFocus)
        let arrived = await ctx.poll(timeout: 3) {
          DesktopFollow.traceForTests.dropFirst(asked).contains { $0.contains("\(asker.id) asked to be shown") }
        }
        ctx.expect(arrived, "\(label): the page's ask reached Dew")
        let verdict = await outcome(label, w, wait: 2.5)
        ctx.expect(verdict == "didn't switch", "\(label): the person stays, the main window stays on its desktop", verdict)
        ctx.expect(workspace.primaryTab === asker, "\(label): the page is shown in its window")
        ctx.expect(!w.isKeyWindow && windows.active === other, "\(label): the main window isn't brought forward or made the active one")
        if behind {
          ctx.expect(!NSApp.isActive, "\(label): Dew stays behind the other app")
        } else {
          ctx.expect(NSApp.isActive && w2.isKeyWindow, "\(label): the window in front keeps the keyboard")
        }
        // The page shown in the window away from the person: its engine window, attached then, stays on that desktop, so
        // Dew brought forward from here still takes the person there once no window of Dew's is left on this desktop (the
        // second window moved to the main window's: closed instead, with Dew behind, Dew has no key window to go to).
        enginesWithWindow(label)
        if let c, runs("app-activate") {
          DesktopSpaces.move(w2, to: home)
          let gone = await ctx.poll(timeout: 3) { !NSApp.windows.contains { $0.isVisible && $0.isOnActiveSpace } }
          await ctx.sleep(0.5)
          let here = NSApp.windows.filter { $0.isVisible && $0.isOnActiveSpace }
          ctx.log("DESKTOP \(label)-activate: Dew's windows on this desktop before: \(gone ? "none" : here.map { "\(type(of: $0)) \(Int($0.frame.width))×\(Int($0.frame.height)) alpha \($0.alphaValue) behavior 0x\(String($0.collectionBehavior.rawValue, radix: 16))" }.joined(separator: "; "))")
          c.activate(pid: ProcessInfo.processInfo.processIdentifier)
          let active = await ctx.poll(timeout: 5) { NSApp.isActive }
          ctx.expect(active, "\(label)-activate: the other app brings Dew forward")
          expectSwitch("\(label)-activate", await outcome("\(label)-activate", w))
        }
        app.actions.setPrimary(shown, in: workspace)
      }

      // Positive control, last: the harness still sees a switch.
      if runs("control") { try await control("control-end") }

      ctx.log("DESKTOP summary: " + results.map { "\($0.0)=\($0.1)" }.joined(separator: "; "))
      for (label, verdict) in results where label.hasPrefix("control") { expectSwitch(label, verdict) }
      ctx.expect(voids.isEmpty, "no modifier key left down by a desktop change", voids.joined(separator: "; "))
    }
  }
}
